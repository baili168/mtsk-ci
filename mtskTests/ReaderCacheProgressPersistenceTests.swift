import Foundation
import XCTest
@testable import mtsk

@MainActor
final class ReaderCacheProgressPersistenceTests: XCTestCase {
    private func databaseFixture(_ label: String) throws -> String {
        let filename = "reader-persistence-\(label)-\(UUID().uuidString).sqlite"
        let root = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: root.appendingPathComponent(filename + suffix))
            }
        }
        return filename
    }

    private func importSource(database: Database, alias: String = "cache-source") async throws -> SQLiteSourceRepository {
        let repository = SQLiteSourceRepository(database: database)
        let importer = ImportSourcesUseCase(
            validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
            repository: repository, logger: AppLogger(), xbsDecoder: XBSDecoder())
        let raw = try JSONSerialization.data(withJSONObject: [
            "bookSourceName": alias,
            "bookSourceUrl": "https://cache.example",
            "searchUrl": "https://cache.example/search?key={{key}}"
        ])
        let report = try await importer.execute(rawData: raw, fileExtension: "json")
        XCTAssertEqual(report.importedCount, 1)
        return repository
    }

    func testProgressSurvivesDatabaseActorReopenWithLocator() async throws {
        let filename = try databaseFixture("progress")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let locator = ReaderLocator(
            bookID: "cache-source::https://cache.example/book",
            sourceID: "cache-source",
            chapterID: "chapter-2",
            chapterURL: "https://cache.example/chapter/2",
            chapterTitle: "第二章",
            chapterIndex: 2,
            paragraphIndex: 4,
            textOffset: 88,
            scrollOffset: 12.5,
            pageIndex: 7,
            totalPages: 20,
            progressPercent: 0.35,
            fontSize: 18,
            lineHeight: 26,
            screenSize: ReaderScreenSize(width: 390, height: 844),
            readingMode: .paged,
            updatedAt: date)
        let entry = ReadingProgressEntry(
            bookID: locator.bookID,
            bookTitle: "持久化测试",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: locator.chapterURL,
            chapterTitle: locator.chapterTitle,
            offset: 7,
            createdAt: date,
            updatedAt: date,
            locator: locator)
        do {
            let database = Database(filename: filename)
            let first = SQLiteProgressRepository(database: database)
            try await first.save(entry)
        }

        let reopened = Database(filename: filename)
        let second = SQLiteProgressRepository(database: reopened)
        let restored = try await second.fetch(bookID: entry.bookID)
        XCTAssertEqual(restored?.offset, 7)
        XCTAssertEqual(restored?.locator?.chapterID, "chapter-2")
        XCTAssertEqual(restored?.locator?.textOffset, 88)
        XCTAssertEqual(restored?.locator?.pageIndex, 7)
        XCTAssertEqual(restored?.locator?.progressPercent, 0.35)
    }

    func testProgressAndActiveShelfGroupRollbackTogetherAndRetrySucceeds() async throws {
        let filename = try databaseFixture("shelf-group-atomic")
        let groupID = "p1-group-\(UUID().uuidString)"
        let database = Database(filename: filename)
        let progress = SQLiteProgressRepository(database: database, activeGroup: { groupID })
        let entry = ReadingProgressEntry(
            bookID: "atomic::https://fixture.invalid/book",
            bookTitle: "Atomic shelf group",
            author: "Fixture",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://fixture.invalid/chapter/1",
            chapterTitle: "第一章",
            offset: 5,
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            isInBookshelf: true)
        try await database.execute("""
            CREATE TRIGGER reject_shelf_group_write
            BEFORE INSERT ON book_extra
            WHEN NEW.book_id = '\(entry.bookID)'
            BEGIN SELECT RAISE(ABORT, 'fixture rejects first shelf-group write'); END;
            """)

        do {
            try await progress.save(entry)
            XCTFail("Progress save must fail when its active shelf-group write fails")
        } catch { }
        let afterRejectedSave = try await progress.fetch(bookID: entry.bookID)
        XCTAssertNil(afterRejectedSave,
                     "The progress upsert must roll back with the failed shelf-group write")

        try await database.execute("DROP TRIGGER reject_shelf_group_write;")
        try await progress.save(entry)
        let saved = try await progress.fetch(bookID: entry.bookID)
        let savedProgress = try XCTUnwrap(saved)
        XCTAssertTrue(savedProgress.isInBookshelf)
        let groupRows = try await database.query("SELECT group_id FROM book_extra WHERE book_id = ?;",
                                                  bindings: [.text(entry.bookID)])
        XCTAssertEqual(groupRows.first?.optionalString("group_id"), groupID)
    }

    func testRejectedAutosaveDoesNotCreateMembershipButExplicitAddKeepsNewerPosition() async throws {
        let active = "active"
        let filename = try databaseFixture("shelf-intent")
        let db = Database(filename: filename)
        let repo = SQLiteProgressRepository(database: db, activeGroup: { active })
        let key = "shelf::https://fixture.invalid/intent"
        func position(_ page: Int, onShelf: Bool) -> ReadingProgressEntry {
            ReadingProgressEntry(bookID: key, bookTitle: "测试", author: "", coverURL: "", coverLocalPath: "",
                chapterURL: "chapter-\(page)", chapterTitle: "第\(page)章", offset: Double(page),
                createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: Double(page)),
                isInBookshelf: onShelf)
        }
        try await repo.save(position(8, onShelf: false))
        let stale = position(2, onShelf: true)
        try await repo.save(stale)
        let extras = try await db.query("SELECT * FROM book_extra;")
        let trial = try await repo.fetch(bookID: key)
        XCTAssertTrue(extras.isEmpty)
        XCTAssertEqual(trial?.isInBookshelf, false)

        try await repo.save(stale, intent: .addToCurrentShelf)
        let added = try await repo.fetchBookshelfProgress(limit: 1)
        XCTAssertEqual(added.first?.entry.offset, 8)
        XCTAssertEqual(added.first?.groupID, active)
        try await repo.saveToBookshelf(stale, groupID: "chosen")
        try await repo.save(position(9, onShelf: false))
        let reopened = SQLiteProgressRepository(database: Database(filename: filename))
        let saved = try await reopened.fetchBookshelfProgress(limit: 1)
        XCTAssertEqual(saved.first?.entry.chapterURL, "chapter-9")
        XCTAssertEqual(saved.first?.groupID, "chosen")
    }

    func testRemovalKeepsNewerProgressNotesAndBookmarksAndRollsBackOnGroupFailure() async throws {
        let filename = try databaseFixture("shelf-remove")
        let db = Database(filename: filename)
        let repo = SQLiteProgressRepository(database: db)
        let key = "shelf::https://fixture.invalid/keep"
        let newest = ReadingProgressEntry(bookID: key, bookTitle: "测试", author: "", coverURL: "", coverLocalPath: "",
            chapterURL: "chapter-7", chapterTitle: "第七章", offset: 7, createdAt: .distantPast, updatedAt: Date())
        try await repo.saveToBookshelf(newest, groupID: "chosen")
        try await db.execute("INSERT INTO bookmarks(id, book_id, chapter_url, created_at, updated_at) VALUES ('mark', ?, 'chapter-7', 1, 1);", bindings: [.text(key)])
        try await db.execute("INSERT INTO book_annotations(id, book_id, note_text, created_at, updated_at) VALUES ('note', ?, '保留', 1, 1);", bindings: [.text(key)])
        try await db.execute("CREATE TRIGGER reject_leave BEFORE UPDATE OF group_id ON book_extra BEGIN SELECT RAISE(ABORT, 'reject'); END;")
        let older = ReadingProgressEntry(bookID: key, bookTitle: "测试", author: "", coverURL: "", coverLocalPath: "",
            chapterURL: "chapter-1", chapterTitle: "第一章", offset: 1, createdAt: .distantPast, updatedAt: .distantPast, isInBookshelf: false)
        do {
            try await repo.save(older, intent: .removeKeepingProgress)
            XCTFail("group failure must abort membership removal")
        } catch ReaderError.storageFailure { }
        let before = try await repo.fetchBookshelfProgress(limit: 1)
        XCTAssertEqual(before.first?.groupID, "chosen")
        try await db.execute("DROP TRIGGER reject_leave;")
        try await repo.save(older, intent: .removeKeepingProgress)
        let reopened = Database(filename: filename)
        let progress = try await SQLiteProgressRepository(database: reopened).fetch(bookID: key)
        XCTAssertEqual(progress?.isInBookshelf, false)
        XCTAssertEqual(progress?.chapterURL, newest.chapterURL)
        XCTAssertEqual(progress?.offset, 7)
        let rows = try await reopened.query("""
            SELECT b.id, a.note_text FROM bookmarks b JOIN book_annotations a ON a.book_id = b.book_id
            JOIN book_extra e ON e.book_id = b.book_id WHERE b.book_id = ? AND e.group_id IS NULL;
            """, bindings: [.text(key)])
        XCTAssertEqual(rows.first?.string("id"), "mark")
        XCTAssertEqual(rows.first?.string("note_text"), "保留")
    }

    func testDetailDetachRollsBackAndSourceRemovalRunsOnlyAfterCommittedMembershipChange() async throws {
        let db = Database(filename: try databaseFixture("detail-detach"))
        let repo = SQLiteProgressRepository(database: db)
        let key = "source::https://fixture.invalid/novel"
        let entry = ReadingProgressEntry(bookID: key, bookTitle: "测试", author: "", coverURL: "", coverLocalPath: "",
            chapterURL: "chapter", chapterTitle: "章节", offset: 18, createdAt: .distantPast, updatedAt: Date())
        try await repo.saveToBookshelf(entry, groupID: "chosen")
        try await db.execute("INSERT INTO bookmarks(id, book_id, chapter_url, created_at, updated_at) VALUES ('b', ?, 'chapter', 1, 1);", bindings: [.text(key)])
        try await db.execute("INSERT INTO book_annotations(id, book_id, note_text, created_at, updated_at) VALUES ('n', ?, '笔记', 1, 1);", bindings: [.text(key)])
        let events = ShelfRemovalEvents()
        let remove = RemoveBookFromBookshelfUseCase(repository: SQLiteBookshelfRemovalRepository(database: db),
            prepareSourceRemoval: { id, _ in { @MainActor in events.ids.append(id) } })
        try await db.execute("CREATE TRIGGER reject_detach BEFORE UPDATE OF group_id ON book_extra BEGIN SELECT RAISE(ABORT, 'reject'); END;")
        do {
            _ = try await remove.detach(bookID: key, catalogURL: nil, progress: repo)
            XCTFail("An error clearing the group must abort detachment")
        } catch ReaderError.storageFailure { }
        let before = try await repo.fetchBookshelfProgress(limit: 1)
        XCTAssertEqual(before.first?.groupID, "chosen")
        XCTAssertTrue(events.ids.isEmpty)
        try await db.execute("DROP TRIGGER reject_detach;")
        let offShelf = try await remove.detach(bookID: key, catalogURL: nil, progress: repo)
        let second = try await remove.detach(bookID: key, catalogURL: nil, progress: repo)
        XCTAssertEqual(offShelf?.isInBookshelf, false)
        XCTAssertNil(second)
        XCTAssertEqual(events.ids, [key])
        let rows = try await db.query("SELECT b.id FROM bookmarks b JOIN book_annotations a ON a.book_id=b.book_id WHERE b.book_id=? AND a.note_text='笔记';", bindings: [.text(key)])
        XCTAssertEqual(rows.first?.string("id"), "b")
        let tombstones = try await db.query("SELECT book_id FROM read_aloud_tombstones WHERE book_id = ?;", bindings: [.text(key)])
        XCTAssertTrue(tombstones.isEmpty)
    }

    @MainActor private final class ShelfRemovalEvents { var ids: [String] = [] }

    func testSwitchCleanupRequiresTwoDistinctPersistedShelfRowsAndSchedulesCloudPush() async throws {
        let db = Database(filename: try databaseFixture("switch-cleanup"))
        let repo = SQLiteProgressRepository(database: db)
        let changes = DataChangeSpy()
        let migration = SQLiteSourceSwitchMigrationRepository(database: db, didChange: { changes.count += 1 })
        let old = "A::book", target = "B::book"
        func entry(_ key: String) -> ReadingProgressEntry {
            ReadingProgressEntry(bookID: key, bookTitle: "测试", author: "", coverURL: "", coverLocalPath: "",
                chapterURL: "chapter", chapterTitle: "章节", offset: 11, createdAt: .distantPast, updatedAt: Date())
        }
        try await repo.saveToBookshelf(entry(old), groupID: "keep")
        try await repo.saveToBookshelf(entry(target), groupID: "other")
        _ = try await repo.detachFromShelf(bookID: target)
        try await migration.deleteReplacedShelfEntry(bookID: old, replacedBy: target)
        XCTAssertEqual(changes.count, 1)
        let kept = try await repo.fetchBookshelfProgress(limit: 5)
        XCTAssertEqual(kept.first?.groupID, "keep")
        _ = try await repo.removeTrialFootprints(bookIDs: [target])
        try await migration.deleteReplacedShelfEntry(bookID: old, replacedBy: target)
        let stillHere = try await repo.fetch(bookID: old)
        XCTAssertEqual(stillHere?.offset, 11)
        try await repo.saveToBookshelf(entry(target), groupID: "other")
        try await migration.deleteReplacedShelfEntry(bookID: old, replacedBy: target)
        XCTAssertEqual(changes.count, 3)
        let left = try await repo.fetchBookshelf(limit: 5)
        XCTAssertEqual(left.map(\.bookID), [target])
    }

    @MainActor private final class DataChangeSpy { var count = 0 }

    func testLocalDeletionIsScopedAtomicAndDoesNotRestoreBookmarksOnSameFileReimport() async throws {
        let filename = try databaseFixture("local-remove")
        let db = Database(filename: filename)
        let removal = SQLiteBookshelfRemovalRepository(database: db)
        let local = "local-book::" + String(repeating: "a", count: 64)
        let online = "online::book"
        for key in [local, online] {
            try await db.execute("INSERT INTO bookmarks(id, book_id, chapter_url, created_at, updated_at) VALUES (?1, ?1, 'chapter', 1, 1);", bindings: [.text(key)])
            try await db.execute("INSERT INTO book_annotations(id, book_id, note_text, created_at, updated_at) VALUES (?1, ?1, 'note', 1, 1);", bindings: [.text(key)])
        }
        try await db.execute("CREATE TRIGGER reject_cleanup BEFORE INSERT ON read_aloud_tombstones BEGIN SELECT RAISE(ABORT, 'fixture'); END;")
        do {
            try await removal.removeLocalReadingData(bookID: local)
            XCTFail("All reading data must roll back together")
        } catch ReaderError.storageFailure { }
        let prior = try await db.query("SELECT b.book_id FROM bookmarks b JOIN book_annotations a ON a.book_id=b.book_id;")
        XCTAssertEqual(prior.count, 2)
        try await db.execute("DROP TRIGGER reject_cleanup;")
        try await removal.removeLocalReadingData(bookID: local)
        try await removal.removeLocalReadingData(bookID: local)
        let reopened = Database(filename: filename)
        let marks = try await SQLiteBookmarkRepository(database: reopened).fetch(bookID: local)
        let notes = try await reopened.query("SELECT book_id FROM book_annotations;")
        let others = try await SQLiteBookmarkRepository(database: reopened).fetch(bookID: online)
        let retired = try await reopened.query("SELECT book_id FROM read_aloud_tombstones;")
        XCTAssertTrue(marks.isEmpty)
        XCTAssertEqual(notes.map { $0.string("book_id") }, [online])
        XCTAssertEqual(others.count, 1)
        XCTAssertEqual(retired.map { $0.string("book_id") }, [local])
    }

    func testChapterAndCatalogCachesSurviveDatabaseActorReopenIncludingCatalogState() async throws {
        let filename = try databaseFixture("cache")
        let now = Date(timeIntervalSince1970: 1_700_000_100)
        let chapterURL = "https://cache.example/chapter/1"
        let chapter = ChapterCacheEntry(
            sourceID: "cache-source", chapterURL: chapterURL, bookURL: "https://cache.example/book",
            title: "第一章", rawContent: "原始正文", cleanContent: "清洁正文",
            fetchedAt: now, preservesSourceParagraphs: true)
        do {
            let database = Database(filename: filename)
            _ = try await importSource(database: database)
            let cache = SQLiteCacheRepository(database: database)
            try await cache.save(chapter)
            let catalog = ChapterListCacheEntry(
            sourceID: "cache-source", chapterListURL: "https://cache.example/toc",
            chapters: [ChapterItem(sourceID: "cache-source", title: "第一章", url: chapterURL, index: 0)],
            fetchedAt: now, tocHtml: "<ol>目录</ol>", contextScope: "book-scope",
            catalogState: .truncated)
            try await cache.saveChapterList(catalog)
        }

        let reopened = Database(filename: filename)
        let second = SQLiteCacheRepository(database: reopened)
        let restoredChapter = try await second.fetch(
            sourceID: "cache-source", chapterURL: chapterURL, bookURL: "https://cache.example/book")
        let restoredCatalog = try await second.fetchChapterList(
            sourceID: "cache-source", chapterListURL: "https://cache.example/toc")
        XCTAssertEqual(restoredChapter?.rawContent, "原始正文")
        XCTAssertEqual(restoredChapter?.cleanContent, "清洁正文")
        XCTAssertEqual(restoredChapter?.preservesSourceParagraphs, true)
        XCTAssertEqual(restoredCatalog?.tocHtml, "<ol>目录</ol>")
        XCTAssertEqual(restoredCatalog?.contextScope, "book-scope")
        XCTAssertEqual(restoredCatalog?.catalogState, .truncated)
    }

    func testSourceUpsertInvalidatesChapterAndCatalogCachesAfterDatabaseReopen() async throws {
        let filename = try databaseFixture("invalidation")
        let chapterURL = "https://cache.example/chapter/invalidation"
        do {
            let database = Database(filename: filename)
            let repository = try await importSource(database: database, alias: "mutable-source")
            let cache = SQLiteCacheRepository(database: database)
            try await cache.save(ChapterCacheEntry(
            sourceID: "mutable-source", chapterURL: chapterURL, title: "旧正文",
            rawContent: "old", cleanContent: "old", fetchedAt: Date()))
            try await cache.saveChapterList(ChapterListCacheEntry(
            sourceID: "mutable-source", chapterListURL: "https://cache.example/toc",
            chapters: [ChapterItem(sourceID: "mutable-source", title: "旧章", url: chapterURL, index: 0)],
            fetchedAt: Date(), tocHtml: nil, catalogState: .complete))
            let cachedChapter = try await cache.fetch(sourceID: "mutable-source", chapterURL: chapterURL)
            let cachedCatalog = try await cache.fetchChapterList(sourceID: "mutable-source", chapterListURL: "https://cache.example/toc")
            XCTAssertNotNil(cachedChapter)
            XCTAssertNotNil(cachedCatalog)

            let originalSource = try await repository.fetchSource(alias: "mutable-source")
            let original = try XCTUnwrap(originalSource)
        let changedJSON = "{\"bookSourceName\":\"mutable-source-new\",\"bookSourceUrl\":\"https://cache.example\",\"searchUrl\":\"https://cache.example/new?key={{key}}\"}"
        let changedBook = try LegadoSourceAdapter.decodeBookSource(fromRawJSON: changedJSON)
        let changed = StoredSource(alias: original.alias, rawJSON: changedJSON, importedAt: original.importedAt,
            updatedAt: original.updatedAt.addingTimeInterval(10), source: changedBook,
            normalized: SourceNormalizer().normalize(alias: original.alias, source: changedBook))
            _ = try await repository.upsert(changed)
        }

        let reopened = Database(filename: filename)
        let second = SQLiteCacheRepository(database: reopened)
        let invalidatedChapter = try await second.fetch(sourceID: "mutable-source", chapterURL: chapterURL)
        let invalidatedCatalog = try await second.fetchChapterList(sourceID: "mutable-source", chapterListURL: "https://cache.example/toc")
        XCTAssertNil(invalidatedChapter)
        XCTAssertNil(invalidatedCatalog)
    }

    func testDeleteAndReimportSameSourceIdentityCannotServeOldRuleCache() async throws {
        let filename = try databaseFixture("delete-reimport-cache")
        let chapterURL = "https://cache.example/chapter/reimport"
        let bookURL = "https://cache.example/book/reimport"
        let database = Database(filename: filename)
        let repository = try await importSource(database: database, alias: "reimport-cache")
        let cache = SQLiteCacheRepository(database: database)
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current),
            normalizer: SourceNormalizer(), repository: repository, logger: AppLogger(), xbsDecoder: XBSDecoder())
        try await cache.save(ChapterCacheEntry(sourceID: "reimport-cache", chapterURL: chapterURL, bookURL: bookURL,
            title: "旧规则正文", rawContent: "old-rule-body", cleanContent: "old-rule-body", fetchedAt: Date()))
        try await cache.saveChapterList(ChapterListCacheEntry(sourceID: "reimport-cache",
            chapterListURL: "https://cache.example/toc/reimport",
            chapters: [ChapterItem(sourceID: "reimport-cache", title: "旧规则目录", url: chapterURL, index: 0)],
            fetchedAt: Date(), tocHtml: nil, catalogState: .complete))
        let fileStore = ChapterContentFileStore()
        let fileRows = try await database.query(
            "SELECT file_path FROM chapter_cache WHERE source_id = ? AND chapter_url = ?;",
            bindings: [.text("reimport-cache"), .text(chapterURL)]
        )
        let filePath = try XCTUnwrap(fileRows.first?.string("file_path"))
        XCTAssertTrue(fileStore.exists(filePath: filePath))

        try await repository.deleteSource("reimport-cache")
        let bodyAfterDelete = try await cache.fetch(sourceID: "reimport-cache", chapterURL: chapterURL, bookURL: bookURL)
        let catalogAfterDelete = try await cache.fetchChapterList(sourceID: "reimport-cache", chapterListURL: "https://cache.example/toc/reimport")
        XCTAssertNil(bodyAfterDelete)
        XCTAssertNil(catalogAfterDelete)
        XCTAssertFalse(fileStore.exists(filePath: filePath), "Committed source deletion should remove disposable content payload")

        let changed = try JSONSerialization.data(withJSONObject: [
            "bookSourceName": "reimport-cache",
            "bookSourceUrl": "https://cache.example",
            "searchUrl": "https://cache.example/new-rules?key={{key}}"
        ])
        let result = try await importer.execute(rawData: changed, fileExtension: "json")
        XCTAssertEqual(result.importedCount, 1)
        let reopened = Database(filename: filename)
        let reopenedCache = SQLiteCacheRepository(database: reopened)
        let bodyAfterReimport = try await reopenedCache.fetch(sourceID: "reimport-cache", chapterURL: chapterURL, bookURL: bookURL)
        let catalogAfterReimport = try await reopenedCache.fetchChapterList(sourceID: "reimport-cache", chapterListURL: "https://cache.example/toc/reimport")
        XCTAssertNil(bodyAfterReimport)
        XCTAssertNil(catalogAfterReimport)
    }

    func testBatchDeletingSourcesInvalidatesOnlyTheirChapterCaches() async throws {
        let filename = try databaseFixture("batch-delete-cache")
        let database = Database(filename: filename)
        let repository = SQLiteSourceRepository(database: database)
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current),
            normalizer: SourceNormalizer(), repository: repository, logger: AppLogger(), xbsDecoder: XBSDecoder())
        for alias in ["delete-a", "keep-b"] {
            let raw = try JSONSerialization.data(withJSONObject: [
                "bookSourceName": alias, "bookSourceUrl": "https://\(alias).example"
            ])
            _ = try await importer.execute(rawData: raw, fileExtension: "json")
        }
        let cache = SQLiteCacheRepository(database: database)
        for alias in ["delete-a", "keep-b"] {
            try await cache.save(ChapterCacheEntry(sourceID: alias, chapterURL: "https://\(alias).example/chapter",
                title: alias, rawContent: "body-\(alias)", cleanContent: "body-\(alias)", fetchedAt: Date()))
        }

        try await repository.deleteSources(["delete-a"])

        let removed = try await cache.fetch(sourceID: "delete-a", chapterURL: "https://delete-a.example/chapter")
        let retained = try await cache.fetch(sourceID: "keep-b", chapterURL: "https://keep-b.example/chapter")
        XCTAssertNil(removed)
        XCTAssertEqual(retained?.cleanContent, "body-keep-b")
    }

    func testLateSummaryCannotRepublishSupersededCatalogOrShadowDirectRow() async throws {
        let db = Database(filename: try databaseFixture("summary-generation"))
        let cache = SQLiteCacheRepository(database: db)
        let otherWriter = SQLiteCacheRepository(database: db)
        let progress = SQLiteProgressRepository(database: db)
        let direct = "https://fixture.invalid/detail"
        let oldURL = "https://fixture.invalid/old-toc"
        let id = "alpha::" + direct
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let chapters = (0..<4).map { ChapterItem(sourceID: "alpha", title: "第\($0)章",
            url: "https://fixture.invalid/chapter/\($0)", index: $0) }
        let book = ReadingProgressEntry(bookID: id, bookTitle: "书架", author: "", coverURL: "", coverLocalPath: "",
            chapterURL: chapters[0].url, chapterTitle: chapters[0].title, offset: 0, createdAt: now, updatedAt: now)
        try await progress.save(book)
        let shelf = FetchBookshelfUseCase(progressRepository: progress, coverStore: CoverStore(), cacheRepository: cache)
        try await cache.saveChapterList(.init(sourceID: "alpha", chapterListURL: oldURL,
            chapters: Array(chapters.prefix(2)), fetchedAt: now, tocHtml: nil))
        let oldItem = await shelf.itemForResuming(book)
        XCTAssertEqual(oldItem.cachedChapterCount, 2)
        let snapshot = try await cache.fetchBookshelfCatalogSummary(bookID: id)
        let old = try XCTUnwrap(snapshot)
        let revision = await cache.catalogGeneration(for: "alpha")
        // Pause the producer after reading its input; another repository wins.
        try await otherWriter.saveChapterList(.init(sourceID: "alpha", chapterListURL: direct,
            chapters: chapters, fetchedAt: now.addingTimeInterval(1), tocHtml: nil))
        let invalidated = try await cache.fetchBookshelfCatalogSummary(bookID: id)
        XCTAssertNil(invalidated)
        do {
            try await cache.saveBookshelfCatalogSummary(old, expecting: revision)
            XCTFail("The old producer must not resurrect its summary")
        } catch ReaderError.storageFailure { }
        // Even a pre-upgrade stale pointer must not win over a newer direct TOC.
        try await db.execute("""
            INSERT INTO bookshelf_catalog_summary(book_id,source_id,cache_chapter_list_url,cache_fetched_at,chapter_count)
            VALUES (?, 'alpha', ?, ?, 2);
            """, bindings: [.text(id), .text(oldURL), .double(old.cacheFetchedAt)])
        let selected = await shelf.cachedChapters(for: oldItem)
        XCTAssertEqual(selected?.count, 4)
        let newItem = await shelf.itemForResuming(book)
        XCTAssertEqual(newItem.cachedChapterCount, 4)
    }

    func testShelfIgnoresTruncatedRowsAndRejectsMissingOrStaleSummaryTargets() async throws {
        let db = Database(filename: try databaseFixture("partial-summary"))
        let cache = SQLiteCacheRepository(database: db)
        let progress = SQLiteProgressRepository(database: db)
        let shelf = FetchBookshelfUseCase(progressRepository: progress, coverStore: CoverStore(), cacheRepository: cache)
        let direct = "https://fixture.invalid/detail"
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let chapter = ChapterItem(sourceID: "beta", title: "第一章", url: "https://fixture.invalid/chapter/1", index: 0)
        let book = ReadingProgressEntry(bookID: "beta::" + direct, bookTitle: "书架", author: "", coverURL: "", coverLocalPath: "",
            chapterURL: chapter.url, chapterTitle: chapter.title, offset: 0, createdAt: now, updatedAt: now)
        try await cache.saveChapterList(.init(sourceID: "beta", chapterListURL: direct, chapters: [chapter],
            fetchedAt: now, tocHtml: nil, catalogState: .truncated))
        let item = await shelf.itemForResuming(book)
        let selected = await shelf.cachedChapters(for: item)
        XCTAssertNil(item.cachedChapterCount)
        XCTAssertNil(selected)
        let summary = BookshelfCatalogSummary(bookID: book.bookID, sourceID: "beta", cacheChapterListURL: direct,
            cacheFetchedAt: now.timeIntervalSince1970, chapterCount: 1, latestChapterTitle: chapter.title, catalogURL: direct)
        for state in [ChapterCatalogState.truncated, .complete] {
            if state == .complete {
                try await cache.saveChapterList(.init(sourceID: "beta", chapterListURL: direct, chapters: [chapter],
                    fetchedAt: now.addingTimeInterval(1), tocHtml: nil))
            }
            let revision = await cache.catalogGeneration(for: "beta")
            do {
                try await cache.saveBookshelfCatalogSummary(summary, expecting: revision)
                XCTFail("Partial or superseded target must not be bound")
            } catch ReaderError.storageFailure { }
        }
        let stored = try await cache.fetchBookshelfCatalogSummary(bookID: book.bookID)
        XCTAssertNil(stored)
    }

    func testLargeBatchDeleteCollectsCachePathsWithinSQLiteBindingLimit() async throws {
        let filename = try databaseFixture("large-batch-delete")
        let database = Database(filename: filename)
        let repository = SQLiteSourceRepository(database: database)
        let aliases = (0..<1_100).map { "bulk-delete-\($0)" }
        let statements = aliases.map { alias in
            SQLiteStatement(
                """
                INSERT INTO sources (id, alias, source_name, source_url, enable, weight,
                                     raw_json, normalized_json, created_at, updated_at)
                VALUES (?, ?, ?, ?, 1, 0, '{}', '{}', 1, 1);
                """,
                bindings: [.text(alias), .text(alias), .text(alias), .text("https://\(alias).example")]
            )
        }
        try await database.executeTransaction(statements)

        try await repository.deleteSources(aliases)

        let remaining = try await database.query("SELECT COUNT(*) AS count FROM sources;")
        XCTAssertEqual(remaining.first?.integer("count"), 0)
    }
}
