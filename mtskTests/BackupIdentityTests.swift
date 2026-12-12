import Foundation
import XCTest
@testable import mtsk

@MainActor
final class BackupIdentityTests: XCTestCase {
    private func source(_ alias: String, url: String, time: TimeInterval, native: Bool = false) throws -> StoredSource {
        let raw: String
        if native { raw = "{\"sourceName\":\"\(alias)\",\"sourceUrl\":\"\(url)\",\"searchBook\":{}}" }
        else { raw = "{\"bookSourceName\":\"\(alias)\",\"bookSourceUrl\":\"\(url)\"}" }
        let value = try LegadoSourceAdapter.decodeBookSource(fromRawJSON: raw)
        return StoredSource(alias: alias, rawJSON: raw, importedAt: Date(timeIntervalSince1970: time),
            updatedAt: Date(timeIntervalSince1970: time), source: value,
            normalized: SourceNormalizer().normalize(alias: alias, source: value))
    }

    private func progress(_ alias: String, time: TimeInterval = 20) -> ReadingProgressEntry {
        let book = alias + "::https://books.example/detail"
        let date = Date(timeIntervalSince1970: time)
        let locator = ReaderLocator(bookID: book, sourceID: alias, chapterID: book + "::chapter",
            chapterURL: "https://books.example/chapter", chapterTitle: "Chapter", chapterIndex: 1,
            paragraphIndex: 2, textOffset: 30, scrollOffset: 4, pageIndex: 5, totalPages: 10,
            progressPercent: 0.5, fontSize: 20, lineHeight: 26, screenSize: .zero, readingMode: .paged, updatedAt: date)
        return ReadingProgressEntry(bookID: book, bookTitle: "Book", author: "", coverURL: "", coverLocalPath: "",
            chapterURL: locator.chapterURL, chapterTitle: locator.chapterTitle, offset: 5,
            createdAt: date, updatedAt: date, locator: locator)
    }

    func testMappedReferencesDatesAndOpaqueFields() throws {
        let p = progress("remote")
        let date = p.updatedAt
        let note = BookAnnotationEntry(id: "note", bookID: p.bookID, sourceID: "remote",
            chapterID: p.locator!.chapterID, chapterURL: p.chapterURL, chapterIndex: 1,
            utf16Location: 2, utf16Length: 3, quoteText: "remote::do not replace", createdAt: date, updatedAt: date)
        let data = BackupBookData(comicProgress: [ComicReaderLocator(bookID: p.bookID, sourceID: "remote",
            chapterID: p.locator!.chapterID, chapterURL: p.chapterURL, chapterTitle: "Chapter", chapterIndex: 1,
            pageIndex: 2, pageCount: 9, progressInPage: 0.4, mode: "scroll", updatedAt: date)],
            bookmarks: [BookmarkEntry(bookID: p.bookID, bookTitle: "Book", chapterURL: p.chapterURL,
                chapterTitle: "Chapter", pageIndex: 2, createdAt: date, updatedAt: date)],
            bookExtras: [BookExtraEntry(bookID: p.bookID, groupID: "g", lastCheckTime: date, extraJSON: "remote::opaque")],
            annotations: [note])
        let original = BackupPackage(version: BackupConstants.version, exportedAt: date, sources: [],
            readingProgress: [p], searchHistory: [], settings: [], bookData: data, localBookAnnotations: [note])
        let map = BackupRestoreIdentityMap(aliases: ["remote": "local"])
        let result = try map.package(original)
        XCTAssertEqual(result.readingProgress[0].bookID, "local::https://books.example/detail")
        XCTAssertEqual(result.readingProgress[0].locator?.sourceID, "local")
        XCTAssertTrue(result.readingProgress[0].locator!.chapterID.hasPrefix("local::"))
        XCTAssertEqual(result.readingProgress[0].updatedAt, date)
        XCTAssertEqual(result.bookData?.bookmarks[0].createdAt, date)
        XCTAssertEqual(result.bookData?.annotations[0].sourceID, "local")
        XCTAssertEqual(result.bookData?.annotations[0].quoteText, note.quoteText)
        XCTAssertEqual(result.bookData?.comicProgress[0].sourceID, "local")
        XCTAssertEqual(result.bookData?.bookExtras[0].extraJSON, "remote::opaque")
        XCTAssertEqual(result.localBookAnnotations, [note], "TXT remapping is owned by the local-book restore layer")
        XCTAssertEqual(map.reference("legacy-without-a-source-prefix"), "legacy-without-a-source-prefix")
        XCTAssertEqual(map.reference("local-book::remote::id"), "local-book::remote::id")
        XCTAssertEqual(try map.decisions(["bookshelf::\(p.bookID)": .keepLocal])["bookshelf::local::https://books.example/detail"], .keepLocal)
    }

    func testRealURLIdentityKeepsLocalAliasAndComparesItsTime() async throws {
        try await withFixture { db, repo, model in
            let local = try self.source("local", url: "https://same.example", time: 100)
            _ = try await repo.upsert(local)
            try await db.execute("UPDATE sources SET updated_at=100 WHERE alias='local';")
            let original = self.progress("local", time: 100)
            try await SQLiteProgressRepository(database: db).save(original)
            let remote = try self.source("remote", url: "https://same.example", time: 10)
            let incoming = self.progress("remote", time: 10)
            let package = BackupPackage(version: BackupConstants.version, exportedAt: Date(), sources: [remote],
                readingProgress: [incoming], searchHistory: [], settings: [])
            try await model.restoreICloudBackup(package: package)
            let saved = try await repo.fetchAllForBackup()
            XCTAssertEqual(saved.map(\.alias), ["local"])
            XCTAssertEqual(saved[0].updatedAt, Date(timeIntervalSince1970: 100))
            let progress = SQLiteProgressRepository(database: db)
            let current = try await progress.fetch(bookID: original.bookID)
            XCTAssertEqual(current, original)
            let stale = try await progress.fetch(bookID: incoming.bookID)
            XCTAssertNil(stale)
            try await model.restoreICloudBackup(package: package, strategy: .remoteWins)
            let replaced = try await repo.fetchAllForBackup()
            XCTAssertEqual(replaced.map(\.alias), ["local"])
            XCTAssertEqual(replaced[0].source.sourceName, "remote")
            XCTAssertEqual(replaced[0].updatedAt, Date(timeIntervalSince1970: 10))
        }
    }

    func testCategoryShelfNotesFollowTheActualSourceAlias() async throws {
        try await withFixture { _, repo, model in
            _ = try await repo.upsert(try self.source("local", url: "https://same.example", time: 100))
            let remote = try self.source("remote", url: "https://same.example", time: 10)
            let incoming = self.progress("remote", time: 20)
            let note = BookAnnotationEntry(id: "category-note", bookID: incoming.bookID, sourceID: "remote",
                chapterID: incoming.locator!.chapterID, chapterURL: incoming.chapterURL,
                chapterIndex: 1, utf16Location: 0, utf16Length: 1, quoteText: "A")
            let package = BackupPackage(version: BackupConstants.version, exportedAt: Date(), category: .bookshelf,
                sources: [remote], readingProgress: [incoming], searchHistory: [], settings: [],
                bookData: BackupBookData(annotations: [note]))
            try await model.restoreICloudBackup(package: package)
            let map = BackupRestoreIdentityMap(aliases: ["remote": "local"])
            let expected = try map.package(package)
            XCTAssertEqual(expected.bookData?.annotations.first?.bookID, "local::https://books.example/detail")
            // The next assertion checks the actual post-category annotation pass, not just the map helper.
            let exported = try await model.exportBackupData(category: .bookshelf, forICloud: true)
            let restored = try model.decodeValidatedICloudBackup(from: exported.data)
            XCTAssertEqual(restored.bookData?.annotations.first?.bookID, "local::https://books.example/detail")
            XCTAssertEqual(restored.bookData?.annotations.first?.sourceID, "local")
        }
    }

    func testDifferentSourceWithSameAliasDoesNotOverwriteLocalAndCategoryPoliciesStayExplicit() async throws {
        try await withFixture { db, repo, model in
            let local = try self.source("name", url: "https://local.example", time: 100)
            _ = try await repo.upsert(local)
            let remote = try self.source("name", url: "https://other.example", time: 200)
            let package = BackupPackage(version: BackupConstants.version, exportedAt: Date(), category: .sources,
                sources: [remote], readingProgress: [], searchHistory: [], settings: [])
            try await model.restoreICloudBackup(package: package, strategy: .localWins)
            let rows = try await repo.fetchAllForBackup()
            XCTAssertEqual(Set(rows.map { $0.source.sourceUrl }), ["https://local.example", "https://other.example"])
            XCTAssertEqual(Set(rows.map(\.alias)).count, 2)
            let original = try XCTUnwrap(rows.first { $0.alias == "name" })
            XCTAssertEqual(original.source.sourceUrl, "https://local.example")
            let newer = try self.source("backup-renamed", url: "https://other.example", time: 300)
            let selected = BackupPackage(version: BackupConstants.version, exportedAt: Date(), category: .sources,
                sources: [newer], readingProgress: [], searchHistory: [], settings: [])
            try await model.restoreICloudBackup(package: selected, strategy: .remoteWins,
                recordDecisions: ["source::backup-renamed": .keepLocal])
            let kept = try await repo.fetchAllForBackup()
            XCTAssertFalse(kept.contains { $0.source.sourceName == "backup-renamed" })
            try await model.restoreICloudBackup(package: selected, strategy: .localWins,
                recordDecisions: ["source::backup-renamed": .useRemote])
            let forced = try await repo.fetchAllForBackup()
            XCTAssertTrue(forced.contains { $0.source.sourceName == "backup-renamed" })
        }
    }

    private func withFixture(_ body: (Database, SQLiteSourceRepository, MeViewModel) async throws -> Void) async throws {
        let id = "backup-identity-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        defer { defaults.removePersistentDomain(forName: id) }
        let db = Database(filename: id + ".sqlite")
        let sources = SQLiteSourceRepository(database: db)
        let runner = IdentityOfflineRunner()
        let cache = SQLiteCacheRepository(database: db)
        let gate = PremiumGate(entitlements: EntitlementStore(client: StoreKitPremiumClient(), buildPolicy: .selfSigned), defaults: defaults)
        let model = MeViewModel(sourceRepository: sources, cacheRepository: cache,
            progressRepository: SQLiteProgressRepository(database: db), coverStore: CoverStore(),
            fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: defaults), saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
            fetchBookDetailUseCase: FetchBookDetailUseCase(sourceRepository: sources, runner: runner),
            fetchChapterListUseCase: FetchChapterListUseCase(sourceRepository: sources, cacheRepository: cache, runner: runner),
            fetchChapterContentUseCase: FetchChapterContentUseCase(environment: .current, sourceRepository: sources, cacheRepository: cache, runner: runner, contentCleaner: ContentCleaner()),
            userDefaults: defaults, bookDataStore: BackupBookDataStore(comicProgress: SQLiteComicReadingProgressRepository(database: db),
                bookmarks: SQLiteBookmarkRepository(database: db), bookExtras: SQLiteBookExtraRepository(database: db), annotations: SQLiteBookAnnotationRepository(database: db)), premiumGate: gate)
        try await body(db, sources, model)
    }
}

private struct IdentityOfflineRunner: SourceActionRunning {
    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?, extraFilters: [String: String], actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
}
