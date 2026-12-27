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
        let defaults = UserDefaults.standard
        let previousGroups = defaults.object(forKey: BookshelfCustomGroups.storageKey)
        let previousActiveShelf = defaults.object(forKey: BookshelfCustomGroups.activeShelfStorageKey)
        defer {
            if let previousGroups {
                defaults.set(previousGroups, forKey: BookshelfCustomGroups.storageKey)
            } else {
                defaults.removeObject(forKey: BookshelfCustomGroups.storageKey)
            }
            if let previousActiveShelf {
                defaults.set(previousActiveShelf, forKey: BookshelfCustomGroups.activeShelfStorageKey)
            } else {
                defaults.removeObject(forKey: BookshelfCustomGroups.activeShelfStorageKey)
            }
        }
        let encodedGroups = try JSONEncoder().encode([BookshelfCustomGroup(id: groupID, name: "P1 atomic test")])
        defaults.set(String(decoding: encodedGroups, as: UTF8.self), forKey: BookshelfCustomGroups.storageKey)
        defaults.set(BookshelfShelfSelection.custom(groupID).rawValue, forKey: BookshelfCustomGroups.activeShelfStorageKey)

        let database = Database(filename: filename)
        let progress = SQLiteProgressRepository(database: database)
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
