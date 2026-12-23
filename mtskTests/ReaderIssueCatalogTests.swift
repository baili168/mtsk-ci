import XCTest
@testable import mtsk

@MainActor
final class ReaderIssueCatalogTests: XCTestCase {
    private let chapters = (0..<3).map { index in
        ChapterItem(sourceID: "catalog-offline", title: "第\(index + 1)章", url: "https://fixture.invalid/chapter/\(index)", index: index)
    }

    private func reader(seed: [ChapterItem], loader: @escaping ReaderChapterListLoader) async throws
        -> (ReaderStore, DeniedRunner, SQLiteProgressRepository) {
        let name = "catalog-issue-\(UUID()).sqlite"
        let root = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: root.appendingPathComponent(name + suffix)) }
        }
        let db = Database(filename: name)
        let sources = SQLiteSourceRepository(database: db)
        let progress = SQLiteProgressRepository(database: db)
        let cache = SQLiteCacheRepository(database: db)
        let runner = DeniedRunner()
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
            repository: sources, logger: AppLogger(), xbsDecoder: XBSDecoder())
        let report = try await importer.execute(rawJSON: #"{"bookSourceName":"catalog-offline","bookSourceUrl":"https://fixture.invalid"}"#)
        XCTAssertEqual(report.importedCount, 1)
        let store = ReaderStore(bookID: "catalog-offline::https://fixture.invalid/book", bookTitle: "离线目录",
            chapterListURL: "https://fixture.invalid/toc", chapter: chapters[1], chapters: seed,
            chapterListLoader: loader,
            searchBooksUseCase: SearchBooksUseCase(environment: .current, sourceRepository: sources, runner: runner,
                deduplicator: SearchResultDeduplicator()),
            fetchBookDetailUseCase: FetchBookDetailUseCase(sourceRepository: sources, runner: runner),
            fetchChapterListUseCase: FetchChapterListUseCase(sourceRepository: sources, cacheRepository: cache, runner: runner),
            fetchChapterContentUseCase: FetchChapterContentUseCase(environment: .current, sourceRepository: sources,
                cacheRepository: cache, runner: runner, contentCleaner: ContentCleaner()),
            saveReadingProgressUseCase: SaveReadingProgressUseCase(progressRepository: progress, coverStore: CoverStore()),
            progressRepository: progress, restoreSavedProgress: false, commitPreparedSourceSwitchUseCase: NoSwitch())
        await store.load()
        XCTAssertNil(store.content)
        XCTAssertTrue(store.hasBlockingIssue)
        XCTAssertTrue(store.issue?.actions.contains(.openLogin) == true)
        XCTAssertTrue(store.issue?.actions.contains(.openCatalog) == true)
        XCTAssertTrue(store.issue?.actions.contains(.reloadCatalog) == true)
        return (store, runner, progress)
    }

    func testSingleSeedCanBrowseEvenIfRefreshedCatalogNoLongerContainsOriginalChapter() async throws {
        let changed = [chapters[0], chapters[2]]
        let (store, runner, progress) = try await reader(seed: [chapters[1]]) { force, _ in
            XCTAssertFalse(force)
            return changed
        }
        XCTAssertTrue(store.needsCatalogForBrowsing)
        let original = try XCTUnwrap(store.issue)
        let browsed = await store.browseCatalog(forceRefresh: false)
        XCTAssertTrue(browsed)
        XCTAssertEqual(store.chapters, changed)
        XCTAssertEqual(store.currentChapter.id, chapters[1].id)
        XCTAssertEqual(store.issue?.id, original.id)
        XCTAssertNil(store.content)
        let calls = await runner.calls
        XCTAssertEqual(calls, [chapters[1].url])
        await store.flushPendingProgressSave()
        let saved = try await progress.fetch(bookID: store.bookID)
        XCTAssertNil(saved, "No page was ever displayed")
    }

    func testExistingCatalogOpensLocallyAndFailedRefreshPreservesLoginAndBodyRetry() async throws {
        let (store, runner, _) = try await reader(seed: chapters) { force, _ in
            XCTAssertTrue(force, "Do not fetch to browse a complete catalog")
            throw ReaderError.storageFailure("离线目录失败")
        }
        let issue = try XCTUnwrap(store.issue)
        let opened = await store.browseCatalog(forceRefresh: false)
        XCTAssertTrue(opened)
        let reload = await store.reloadCatalog()
        XCTAssertFalse(reload)
        XCTAssertEqual(store.chapters, chapters)
        XCTAssertEqual(store.issue?.id, issue.id)
        XCTAssertTrue(store.catalogNotice?.contains("离线目录失败") == true)
        let retried = await store.retryLastFailedOperation()
        XCTAssertFalse(retried)
        let calls = await runner.calls
        XCTAssertEqual(calls, [chapters[1].url, chapters[1].url])
        XCTAssertTrue(store.issue?.actions.contains(.openLogin) == true)
    }

    func testCatalogRetryDoesNotRetryTheBodyOrSuppressExplicitRowSelection() async throws {
        let full = chapters
        let (store, runner, _) = try await reader(seed: [chapters[1]]) { force, _ in
            XCTAssertTrue(force)
            return full
        }
        let reload = await store.reloadCatalog()
        XCTAssertTrue(reload)
        XCTAssertEqual(store.chapters, chapters)
        let before = await runner.calls
        XCTAssertEqual(before.count, 1)
        let selected = await store.jumpToChapter(chapters[1])
        XCTAssertFalse(selected)
        let after = await runner.calls
        XCTAssertEqual(after.count, 2)
        XCTAssertTrue(store.hasBlockingIssue)
    }

    func testChapterCatalogStateIsCodableAndLegacyCacheDefaultsComplete() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let partial = try encoder.encode(ChapterCatalogState.truncated)
        XCTAssertEqual(try decoder.decode(ChapterCatalogState.self, from: partial), .truncated)
        XCTAssertTrue(ChapterCatalogState.truncated.mayHaveMoreChapters)
        XCTAssertFalse(ChapterCatalogState.complete.mayHaveMoreChapters)

        let entry = ChapterListCacheEntry(
            sourceID: "source",
            chapterListURL: "https://fixture.invalid/toc",
            chapters: chapters,
            fetchedAt: Date(),
            tocHtml: nil
        )
        let legacy = try encoder.encode(entry)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        object.removeValue(forKey: "catalogState")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try decoder.decode(ChapterListCacheEntry.self, from: legacyData)
        XCTAssertEqual(decoded.catalogState, .complete)
    }
}

private struct NoSwitch: CommitPreparedSourceSwitchUseCaseProtocol {
    func execute(request: SourceSwitchCommitRequest) async throws -> SourceSwitchCommitResult { throw ReaderError.invalidRequestInfo }
    func discardReplacedShelfEntry(bookID: String) async throws {}
}

private actor DeniedRunner: SourceActionRunning {
    private(set) var calls: [String] = []
    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) {
        calls.append(inputURL)
        throw ReaderError.sourceAccessDenied(SourceAccessFailure(kind: .authentication, statusCode: 401, message: "需要阅读令牌"))
    }
    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?, extraFilters: [String: String], actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
}
