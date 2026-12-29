import Foundation
import Testing
@testable import mtsk

@MainActor
struct BackupConsistencyTests {
    @Test func snapshotBuilderReusesItsOwningControllerLease() async throws {
        try await withFixture { _, model, _ in
            let token = try #require(model.backupOperationCoordinator.acquire())
            defer { model.backupOperationCoordinator.release(token) }
            let builder = BackupSnapshotBuilder(makeViewModel: { model })
            do {
                _ = try await builder.build(localBooks: [], forICloud: true)
                Issue.record("A nested snapshot that has not inherited the controller's lease must be rejected")
            } catch ReaderError.storageFailure { }
            let artifact = try await builder.build(localBooks: [], forICloud: true, operationClaim: token)
            #expect(!artifact.data.isEmpty)
        }
    }

    @Test func readingLayoutSettingsRoundTripThroughTheExplicitWhitelist() async throws {
        try await withFixture { _, model, defaults in
            let values: [String: Any] = [
                "tr_turnPageType": 2,
                "reader.typeset.style": 1,
                "reader.theme.previousIndex": 3,
                "reader.theme.preferredNightIndex": 4,
                "reader.layout.presetID": "custom",
                "reader.layout.topMargin": 19.5,
                "reader.layout.bottomMargin": 21.5,
                "reader.layout.marginsAreExtraSpace.v1": true,
                "reader.layout.widgetLeft": 11.0,
                "reader.layout.widgetRight": 12.0,
                "reader.layout.widgetBottom": 13.0,
                "reader.layout.widgetTitleLeft": 14.0,
                "reader.layout.widgetTitleTop": 15.0,
                "reader.typography.fontWeight": 2.0,
                "reader.typography.wordSpacing": 1.5,
                "reader.typography.paragraphSpacing": 6.0,
                "reader.typography.titleWordSpacing": 1.0,
                "reader.typography.titleLineSpacing": 2.0,
                "reader.typography.titleParagraphSpacing": 3.0,
                "reader.typography.titleFontWeight": 4.0,
                "reader.typography.titleFontSizeOffset": 5.0,
                "reader.typography.titleAlignment": 1,
                "reader.padding.horizontal": 17.0,
                "reader.padding.vertical": 18.0,
                "reader.header.fontSize": 13.0,
                "reader.header.fontWeight": 1.0
            ]
            for (key, value) in values { defaults.set(value, forKey: key) }
            // A similarly named private/local grant key must never enter the whitelist.
            defaults.set("not-a-reading-option", forKey: "reader.layout.privateToken")
            let exported = try await model.exportBackupData(forICloud: true)
            let package = try model.decodeValidatedICloudBackup(from: exported.data)
            let keys = Set(package.settings.map(\.key))
            #expect(Set(values.keys).isSubset(of: keys))
            #expect(!keys.contains("reader.layout.privateToken"))
            for key in values.keys { defaults.removeObject(forKey: key) }
            try await model.restoreICloudBackup(package: package)
            for (key, value) in values {
                let actual = try #require(defaults.object(forKey: key))
                #expect(NSDictionary(dictionary: [key: actual]).isEqual(to: [key: value]), "Setting was not restored: \(key)")
            }
            #expect(defaults.string(forKey: "reader.layout.privateToken") == "not-a-reading-option")
        }
    }

    @Test func searchLimitIsCheckedBeforePublishingWithoutChangingHistory() async throws {
        try await withFixture { _, model, defaults in
            let save = SaveSearchHistoryUseCase(defaults: defaults)
            let fetch = FetchSearchHistoryUseCase(defaults: defaults)
            let exact = String(repeating: "书", count: 682) + "ab" // 2,048 UTF-8 bytes
            save.save(keyword: exact)
            let data = try await model.exportBackupData(forICloud: true).data
            let decoded = try model.decodeValidatedICloudBackup(from: data)
            #expect(decoded.searchHistory == [exact])

            let over = exact + "x"
            save.save(keyword: over)
            for cloud in [true, false] {
                do {
                    _ = try await model.exportBackupData(forICloud: cloud)
                    Issue.record("An unrestorable snapshot should never be published")
                } catch ReaderError.storageFailure(let reason) {
                    #expect(reason.contains("搜索历史"))
                }
            }
            #expect(fetch.execute().map(\.keyword) == [over, exact])
            // A separate shelf backup does not carry search history.
            _ = try await model.exportBackupData(category: .bookshelf)
        }
    }

    @Test func oldShelfEntryAndNotesSurviveTenThousandNewerTrialReads() async throws {
        try await withFixture { db, model, _ in
            try await db.execute("""
                WITH RECURSIVE ids(n) AS (VALUES(0) UNION ALL SELECT n+1 FROM ids WHERE n < 10000)
                INSERT INTO reading_progress (id, book_id, chapter_url, chapter_title, offset, in_bookshelf, created_at, updated_at)
                SELECT 'b'||n, 'b'||n, 'chapter', 'title', 0, n=0, 1, n+1 FROM ids;
                """)
            let notes = SQLiteBookAnnotationRepository(database: db)
            let note = BookAnnotationEntry(bookID: "b0", utf16Location: 0, utf16Length: 1, quoteText: "书")
            try await notes.save(note)
            let bookmarks = SQLiteBookmarkRepository(database: db)
            let now = Date()
            try await bookmarks.save(BookmarkEntry(bookID: "b0", bookTitle: "Book", chapterURL: "chapter",
                                                chapterTitle: "title", pageIndex: 1, createdAt: now, updatedAt: now))
            let data = try await model.exportBackupData(forICloud: true).data
            let snapshot = try model.decodeValidatedICloudBackup(from: data)
            #expect(snapshot.readingProgress.map(\.bookID) == ["b0"])
            #expect(snapshot.bookData?.annotations.map(\.id) == [note.id])
            #expect(snapshot.bookData?.bookmarks.map(\.bookID) == ["b0"])

            // A newer local progress must stay, but should not suppress the missing annotation.
            try await notes.remove(id: note.id)
            try await bookmarks.remove(bookID: "b0", chapterURL: "chapter")
            try await db.execute("UPDATE reading_progress SET updated_at = 1.5, offset = 9 WHERE id = 'b0';")
            let progress = SQLiteProgressRepository(database: db)
            let restore = BackupPackage(version: snapshot.version, exportedAt: snapshot.exportedAt,
                                        sources: [], readingProgress: snapshot.readingProgress, searchHistory: [],
                                        settings: [], bookData: snapshot.bookData)
            try await model.restoreICloudBackup(package: restore)
            let restored = try await notes.fetch(bookID: "b0")
            let current = try await progress.fetch(bookID: "b0")
            let retainedBookmarks = try await bookmarks.fetch(bookID: "b0")
            #expect(retainedBookmarks.isEmpty) // Newer local book keeps its own bookmarks.
            #expect(restored.map(\.id) == [note.id])
            #expect(current?.offset == 9)
            let dates = try await progress.progressDates(for: (0...1000).map { "b\($0)" } + ["not-found"])
            #expect(dates.count == 1001)
            #expect(dates["b0"] == Date(timeIntervalSince1970: 1.5))
            #expect(dates["b1000"] == Date(timeIntervalSince1970: 1001))
            let exact = try await progress.backupProgress(inBookshelf: true, maximum: 1)
            #expect(exact.map(\.bookID) == ["b0"])
            do {
                _ = try await progress.backupProgress(inBookshelf: false, maximum: 1)
                Issue.record("Exceeding the limit must not silently truncate history")
            } catch ReaderError.storageFailure(let reason) {
                #expect(reason.contains("上限"))
            }
        }
    }

    @Test func fullBackupRetainsDetachedBookDataWithoutReclassifyingItAsAShelfBook() async throws {
        let longID = "source::https://fixture.invalid/" + String(repeating: "chapter/", count: 180)
        let longPackage = try BackupPackage(version: BackupConstants.version, exportedAt: Date(), sources: [],
            readingProgress: [], searchHistory: [], settings: [],
            bookData: BackupBookData(bookExtras: [BookExtraEntry(bookID: longID)]),
            retainedBookIDs: [longID]).validated(environment: .current)
        #expect(longPackage.retainedBookIDs == [longID], "Shelf-local identities may exceed CloudKit CKRecord-name size")
        try await withFixture { db, model, _ in
            let id = "source::https://backup.example/novel"
            let bookmarks = SQLiteBookmarkRepository(database: db)
            let annotations = SQLiteBookAnnotationRepository(database: db)
            let listening = SQLiteReadAloudProgressRepository(database: db)
            let extras = SQLiteBookExtraRepository(database: db)
            try await db.execute("""
                INSERT INTO reading_progress(id, book_id, chapter_url, chapter_title, offset, in_bookshelf, created_at, updated_at)
                VALUES (?, ?, 'chapter', '第一章', 0, 0, 1, 2);
                """, bindings: [.text(id), .text(id)])
            let bookmark = BookmarkEntry(bookID: id, bookTitle: "已清足迹", chapterURL: "chapter",
                                         chapterTitle: "第一章", pageIndex: 1)
            try await bookmarks.save(bookmark)
            let note = BookAnnotationEntry(bookID: id, utf16Location: 0, utf16Length: 1, quoteText: "旧笔记")
            try await annotations.save(note)
            let listeningPosition = ReadAloudProgressEntry(bookID: id, sourceID: "source", chapterID: "ch2",
                chapterURL: "chapter-2", chapterTitle: "第二章", chapterIndex: 2, textOffset: 41,
                anchorText: "句子", updatedAt: Date(timeIntervalSince1970: 3))
            try await listening.save(listeningPosition)
            try await extras.save(BookExtraEntry(bookID: id, customIntro: "保留的资料"))
            let localOnly = "local-book::" + String(repeating: "a", count: 64)
            try await annotations.save(BookAnnotationEntry(bookID: localOnly, utf16Location: 0, utf16Length: 1,
                                                            quoteText: "本地旧笔记"))
            let artifact = try await model.exportBackupData(forICloud: true)
            let package = try model.decodeValidatedICloudBackup(from: artifact.data)
            #expect(!artifact.isEmptyForAutomaticICloudBackup,
                    "Detached data-only notes, bookmarks and listening progress are still backup-worthy")
            #expect(!package.readingProgress.map(\.bookID).contains(id), "Detached trial must remain absent from bookshelf backup rows")
            #expect(package.retainedBookIDs == [localOnly, id].sorted())
            #expect(package.bookData?.bookmarks.map(\.id) == [bookmark.id])
            #expect(package.bookData?.readAloudProgress == [listeningPosition])
            #expect(package.bookData?.annotations.map(\.id).contains(note.id) == true)
            #expect(package.bookData?.annotations.contains(where: { $0.bookID == localOnly }) == true,
                    "Without local archive inputs, retained local notes still travel in the full package")
            #expect(package.retainedBookIDs?.contains(localOnly) == true)
            #expect(package.bookData?.bookExtras.contains(where: { $0.customIntro == "保留的资料" }) == true)
            var legacyObject = try #require(JSONSerialization.jsonObject(with: artifact.data) as? [String: Any])
            var legacyBookData = try #require(legacyObject["bookData"] as? [String: Any])
            legacyBookData.removeValue(forKey: "readAloudProgress")
            legacyObject["bookData"] = legacyBookData
            let legacyPackage = try model.decodeValidatedICloudBackup(from: JSONSerialization.data(withJSONObject: legacyObject))
            #expect(legacyPackage.bookData?.readAloudProgress.isEmpty == true,
                    "Backups written before this field must remain readable")
            try await bookmarks.remove(id: bookmark.id)
            try await annotations.remove(id: note.id)
            try await listening.retire(bookID: id)
            try await listening.remove(bookID: id)
            try await extras.remove(bookID: id)
            #expect(try await listening.fetch(bookID: id) == nil,
                    "Retired listening progress must not leak into exports before an explicit restore")
            try await model.restoreICloudBackup(package: package)
            #expect(try await listening.fetch(bookID: id) == nil,
                    "A newer local tombstone must win under keep-newer policy")
            try await model.restoreICloudBackup(package: package, strategy: .remoteWins)
            let progress = try await SQLiteProgressRepository(database: db).fetch(bookID: id)
            #expect(try await bookmarks.fetch(bookID: id).map(\.id) == [bookmark.id],
                    "A full restore can restore retained annotations without fabricating a shelf row")
            #expect(try await annotations.fetch(bookID: id).map(\.id) == [note.id])
            #expect(try await listening.fetch(bookID: id) == listeningPosition)
            #expect(try await extras.fetch(bookID: id)?.customIntro == "保留的资料")
            #expect(progress?.isInBookshelf == false)

            let newerListening = ReadAloudProgressEntry(bookID: id, sourceID: "source", chapterID: "ch9",
                chapterURL: "chapter-9", chapterTitle: "新本机位置", chapterIndex: 9, textOffset: 99,
                anchorText: "新位置", updatedAt: Date(timeIntervalSince1970: 9))
            try await listening.save(newerListening)
            try await model.restoreICloudBackup(package: package, strategy: .localWins)
            #expect(try await listening.fetch(bookID: id) == newerListening,
                    "Keep-local restore must not roll back an independently saved listening checkpoint")
            let clean = try await model.exportBackupData(category: .bookshelf, forICloud: true)
            let shelf = try model.decodeValidatedICloudBackup(from: clean.data)
            #expect(shelf.retainedBookIDs == nil)
            #expect(shelf.bookData?.bookmarks.isEmpty != false, "Shelf category retains its original member-only contract")
        }
    }

    @Test func autoBackupTreatsSubscriptionOnlyStateAsBackupWorthwhile() async throws {
        try await withFixture { db, model, _ in
            let feedID = UUID().uuidString
            try await db.withTransaction { db in
                try db.ensureSourceSubscriptions()
                try db.execute("INSERT INTO source_feeds(id, address, kind, enabled) VALUES (?, ?, 'direct', 1);",
                               bindings: [.text(feedID), .text("https://feeds.example/subscription.json")])
                try db.execute("INSERT INTO source_feed_files(id, feed_id, remote_key, address) VALUES (?, ?, 'main', ?);",
                               bindings: [.text(UUID().uuidString), .text(feedID),
                                          .text("https://feeds.example/sources.json")])
            }

            let artifact = try await model.exportBackupData(forICloud: true)
            let package = try model.decodeValidatedICloudBackup(from: artifact.data)
            #expect(package.sources.isEmpty)
            #expect(package.readingProgress.isEmpty)
            #expect(package.subscriptions?.count == 1)
            #expect(!artifact.isEmptyForAutomaticICloudBackup,
                    "An unsubscribed-to-source feed with no downloaded members is still valuable state")
        }
    }

    @Test func fullBackupKeepsLocalTextAnchorsInTheDedicatedRestoreSection() async throws {
        try await withFixture { db, model, _ in
            let book = LocalBook(id: String(repeating: "c", count: 64), title: "本地 TXT", author: "",
                format: .txt, chapters: [], navigation: [], coverPath: nil, importedAt: Date(timeIntervalSince1970: 5))
            let bookID = LocalBookReadAloudSource.bookID(for: book)
            let annotation = BookAnnotationEntry(bookID: bookID, chapterURL: "file://chapter/1",
                chapterTitle: "第一章", utf16Location: 8, utf16Length: 2, quoteText: "本地锚点")
            let repository = SQLiteBookAnnotationRepository(database: db)
            try await repository.save(annotation)
            let bookmark = BookmarkEntry(bookID: bookID, bookTitle: "本地 TXT", chapterURL: "file://chapter/1",
                                         chapterTitle: "第一章", pageIndex: 4)
            try await SQLiteBookmarkRepository(database: db).save(bookmark)
            try await SQLiteBookExtraRepository(database: db).save(BookExtraEntry(bookID: bookID, customIntro: "本地资料"))
            let listening = ReadAloudProgressEntry(bookID: bookID, chapterURL: "file://chapter/1", textOffset: 15,
                                                   updatedAt: Date(timeIntervalSince1970: 6))
            try await SQLiteReadAloudProgressRepository(database: db).save(listening)

            // ICloudBackupController's include-originals toggle scopes only the ZIP
            // archive; local notes and reading-sidecar data remain in the data package.
            let artifact = try await model.exportBackupData(localBooks: [book])
            let package = try model.decodeValidatedICloudBackup(from: artifact.data)
            let localNoteIDs = package.localBookAnnotations?.map(\.id) ?? []
            let aggregateNoteIDs = package.bookData?.annotations.map(\.id) ?? []
            #expect(localNoteIDs == [annotation.id])
            #expect(!aggregateNoteIDs.contains(annotation.id),
                    "A local TXT anchor must not fall into the online/general annotation restore path")
            #expect(package.bookData?.bookmarks.map(\.id) == [bookmark.id])
            #expect(package.bookData?.bookExtras.contains(where: { $0.customIntro == "本地资料" }) == true)
            #expect(package.bookData?.readAloudProgress == [listening])
            try await repository.remove(id: annotation.id)
            try await model.restoreICloudBackup(package: package, localBooks: [book])
            let restored = try await repository.fetch(bookID: bookID)
            #expect(restored.map(\.id) == [annotation.id])
        }
    }

    @Test func autoBackupDoesNotTreatAnUnprogressedLocalBookAsAnEmptyDevice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("backup-local-library-\(UUID())", isDirectory: true)
        let input = FileManager.default.temporaryDirectory.appendingPathComponent("backup-local-input-\(UUID()).txt")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: input)
        }
        try Data("第一章\n本地正文".utf8).write(to: input)
        let library = LocalBookLibrary(rootURL: root)
        try await library.importFile(input)

        try await withFixture(localBookLibrary: library) { _, model, _ in
            let isEmpty = await model.isLocalBackupDataEmpty()
            #expect(!isEmpty,
                    "A local-only reader library must prevent auto-sync's empty-device guard from skipping")
        }
    }

    @Test func restoreMergesGroupIDsAndKeepsLocalNamesAndOrdinaryPreferencesRestore() async throws {
        try await withFixture { _, model, defaults in
            let local = "[{\"id\":\"new-local\",\"name\":\"本机新分组\"},{\"id\":\"shared\",\"name\":\"本机名称\"}]"
            let remote = "[{\"id\":\"shared\",\"name\":\"旧名称\"},{\"id\":\"backup-only\",\"name\":\"备份分组\"}]"
            defaults.set(local, forKey: BookshelfCustomGroups.storageKey)
            defaults.set(1, forKey: "tr_turnPageType")
            let settings = [BackupSettingRecord(key: BookshelfCustomGroups.storageKey, kind: .string, value: remote),
                            BackupSettingRecord(key: "tr_turnPageType", kind: .int, value: "3")]
            let package = BackupPackage(version: BackupConstants.version, exportedAt: Date(), sources: [],
                readingProgress: [], searchHistory: [], settings: settings)
            try await model.restoreICloudBackup(package: package)
            let groups = try BookshelfCustomGroups(json: defaults.string(forKey: BookshelfCustomGroups.storageKey) ?? "").groups
            #expect(groups.map(\.id) == ["new-local", "shared", "backup-only"])
            #expect(groups.first { $0.id == "shared" }?.name == "本机名称")
            #expect(defaults.integer(forKey: "tr_turnPageType") == 3)
            #expect(BookshelfCustomGroups.resolvedGroupID("new-local", validGroupIDs: Set(groups.map(\.id))) == "new-local")
            try await model.restoreICloudBackup(package: package)
            #expect(try BookshelfCustomGroups(json: defaults.string(forKey: BookshelfCustomGroups.storageKey) ?? "").groups == groups)
        }
    }

    private func withFixture(localBookLibrary: LocalBookLibrary? = nil,
                             _ body: @MainActor (Database, MeViewModel, UserDefaults) async throws -> Void) async throws {
        let id = "BackupConsistency-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: id))
        let filename = id + ".sqlite"
        let root = try #require(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: id)
            for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(at: root.appendingPathComponent(filename + suffix)) }
        }
        let database = Database(filename: filename)
        let sources = SQLiteSourceRepository(database: database)
        let cache = SQLiteCacheRepository(database: database)
        let runner = OfflineRunner()
        let store = BackupBookDataStore(comicProgress: SQLiteComicReadingProgressRepository(database: database),
                                        readAloudProgress: SQLiteReadAloudProgressRepository(database: database),
                                        bookmarks: SQLiteBookmarkRepository(database: database),
                                        bookExtras: SQLiteBookExtraRepository(database: database),
                                        annotations: SQLiteBookAnnotationRepository(database: database))
        let gate = PremiumGate(entitlements: EntitlementStore(client: StoreKitPremiumClient(), buildPolicy: .selfSigned),
                               defaults: defaults)
        let model = MeViewModel(
            sourceRepository: sources, cacheRepository: cache, progressRepository: SQLiteProgressRepository(database: database),
            coverStore: CoverStore(), fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: defaults),
            saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
            fetchBookDetailUseCase: FetchBookDetailUseCase(sourceRepository: sources, runner: runner),
            fetchChapterListUseCase: FetchChapterListUseCase(sourceRepository: sources, cacheRepository: cache, runner: runner),
            fetchChapterContentUseCase: FetchChapterContentUseCase(environment: .current, sourceRepository: sources,
                                                                    cacheRepository: cache, runner: runner, contentCleaner: ContentCleaner()),
            userDefaults: defaults, bookDataStore: store, premiumGate: gate, localBookLibrary: localBookLibrary
        )
        try await body(database, model, defaults)
    }
}

private struct OfflineRunner: SourceActionRunning {
    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?, extraFilters: [String: String], actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
}
