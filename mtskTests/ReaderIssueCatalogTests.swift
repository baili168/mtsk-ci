import XCTest
@testable import mtsk

@MainActor
final class ReaderIssueCatalogTests: XCTestCase {
    private let chapters = (0..<3).map { index in
        ChapterItem(sourceID: "catalog-offline", title: "第\(index + 1)章", url: "https://fixture.invalid/chapter/\(index)", index: index)
    }

    private func reader(seed: [ChapterItem], loader: @escaping ReaderChapterListLoader,
                        resultLoader: ReaderChapterListResultLoader? = nil,
                        contentRunner: DeniedRunner = DeniedRunner(),
                        expectBlockingIssue: Bool = true,
                        loadStore: Bool = true,
                        initialCatalogNeedsRefresh: Bool = false) async throws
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
        let runner = contentRunner
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
            repository: sources, logger: AppLogger(), xbsDecoder: XBSDecoder())
        let report = try await importer.execute(rawJSON: #"{"bookSourceName":"catalog-offline","bookSourceUrl":"https://fixture.invalid"}"#)
        XCTAssertEqual(report.importedCount, 1)
        let store = ReaderStore(bookID: "catalog-offline::https://fixture.invalid/book", bookTitle: "离线目录",
            chapterListURL: "https://fixture.invalid/toc", chapter: chapters[1], chapters: seed,
            chapterListLoader: loader,
            chapterListResultLoader: resultLoader,
            initialCatalogNeedsRefresh: initialCatalogNeedsRefresh,
            searchBooksUseCase: SearchBooksUseCase(environment: .current, sourceRepository: sources, runner: runner,
                deduplicator: SearchResultDeduplicator()),
            fetchBookDetailUseCase: FetchBookDetailUseCase(sourceRepository: sources, runner: runner),
            fetchChapterListUseCase: FetchChapterListUseCase(sourceRepository: sources, cacheRepository: cache, runner: runner),
            fetchChapterContentUseCase: FetchChapterContentUseCase(environment: .current, sourceRepository: sources,
                cacheRepository: cache, runner: runner, contentCleaner: ContentCleaner()),
            saveReadingProgressUseCase: SaveReadingProgressUseCase(progressRepository: progress, coverStore: CoverStore()),
            progressRepository: progress, restoreSavedProgress: false, commitPreparedSourceSwitchUseCase: NoSwitch())
        if loadStore { await store.load() }
        if expectBlockingIssue {
            XCTAssertNil(store.content)
            XCTAssertTrue(store.hasBlockingIssue)
            XCTAssertTrue(store.issue?.actions.contains(.openLogin) == true)
            XCTAssertTrue(store.issue?.actions.contains(.openCatalog) == true)
            XCTAssertTrue(store.issue?.actions.contains(.reloadCatalog) == true)
        } else if loadStore {
            XCTAssertNotNil(store.content)
        }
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
        let truncated = ChapterListCacheEntry(sourceID: "source", chapterListURL: "https://fixture.invalid/toc",
            chapters: chapters, fetchedAt: Date(), tocHtml: nil, catalogState: .truncated)
        XCTAssertFalse(truncated.isUsableCompleteCatalog)
    }

    func testPageBudgetsMarkRootAndVolumeTruncationAndBoundOpeningHead() {
        for maxPage in [1, 1_000, 3_000, 10_000] {
            XCTAssertTrue(ChapterListPageBudget.reachedMaxPage(page: maxPage, maxPages: maxPage, hasNextPage: true),
                          "root and volume must report truncation at configured maxPage=\(maxPage)")
            XCTAssertFalse(ChapterListPageBudget.reachedMaxPage(page: maxPage - 1, maxPages: maxPage, hasNextPage: true))
        }
        XCTAssertFalse(ChapterListPageBudget.reachedMaxPage(page: 3000, maxPages: 3000, hasNextPage: false))
        XCTAssertTrue(ChapterListPageBudget.reachedHeadLimit(totalChapters: 12, headLimit: 12))
        XCTAssertFalse(ChapterListPageBudget.reachedHeadLimit(totalChapters: 11, headLimit: 12))
        XCTAssertNil(FetchChapterListUseCase.openingHeadLimit(for: nil))
        let target = ReaderCatalogSessionStore.Target(chapterURL: nil, chapterIndex: 500, followingCount: 2)
        XCTAssertEqual(FetchChapterListUseCase.openingHeadLimit(for: target), 64,
                       "opening head is capped for a distant progress target")
    }

    func testReaderTailFetchesMoreAndUsesRelocatedCurrentChapter() async throws {
        var calls = 0
        let (store, runner, _) = try await reader(seed: [chapters[1]], loader: { _, _ in [self.chapters[1]] },
            resultLoader: { _, _, target in
                calls += 1
                if calls == 1 {
                    if target == nil { XCTFail("reader opening must pass an explicit target") }
                    XCTAssertEqual(FetchChapterListUseCase.openingHeadLimit(for: target), 12,
                                   "main reader opening must propagate its prefix head limit")
                }
                if calls == 1 {
                    return ReaderChapterListLoadResult(chapters: [self.chapters[1]], report: SourceRunReport(
                        sourceID: "catalog-offline", sourceName: "catalog-offline", actionID: "chapterList",
                        success: true, runtimeEngine: "test", requestURL: nil, message: "partial=max-page", elapsedMs: 1))
                }
                let inserted = ChapterItem(sourceID: "catalog-offline", title: "序章", url: "https://fixture.invalid/chapter/intro", index: 0)
                let expanded = [inserted, self.chapters[1], self.chapters[2]]
                return ReaderChapterListLoadResult(chapters: expanded, report: SourceRunReport(
                    sourceID: "catalog-offline", sourceName: "catalog-offline", actionID: "chapterList",
                    success: true, runtimeEngine: "test", requestURL: nil, message: "complete", elapsedMs: 1))
            }, contentRunner: DeniedRunner(denyContent: false), expectBlockingIssue: false,
            loadStore: false, initialCatalogNeedsRefresh: true)
        let browsed = await store.browseCatalog(forceRefresh: false)
        XCTAssertTrue(browsed)
        XCTAssertEqual(store.catalogState, .truncated)
        _ = await store.goToNextChapter(from: 0)
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(store.chapters.count, 3)
        XCTAssertEqual(store.currentChapter.id, chapters[2].id,
                       "must continue after the relocated current chapter")
        XCTAssertEqual(store.chapterIndex, 2)
        XCTAssertEqual(store.catalogState, .complete)
    }

    func testForcedReaderCatalogRefreshDoesNotPassOpeningTarget() async throws {
        var observedTarget: ReaderCatalogSessionStore.Target?
        let (store, _, _) = try await reader(seed: [chapters[1]], loader: { _, _ in self.chapters },
            resultLoader: { forceRefresh, _, target in
                XCTAssertTrue(forceRefresh)
                observedTarget = target
                return ReaderChapterListLoadResult(chapters: self.chapters, report: SourceRunReport(
                    sourceID: "catalog-offline", sourceName: "catalog-offline", actionID: "chapterList",
                    success: true, runtimeEngine: "test", requestURL: nil, message: "complete", elapsedMs: 1))
            })
        let refreshed = await store.browseCatalog(forceRefresh: true)
        XCTAssertTrue(refreshed)
        XCTAssertNil(observedTarget, "forced full refresh must not become prefix-only")
        XCTAssertEqual(store.catalogState, .complete)
    }

    func testOpeningHeadLimitReportIsPartialAndRefusesCacheCompletion() {
        let report = SourceRunReport(sourceID: "source", sourceName: "source", actionID: "chapterList",
            success: true, runtimeEngine: "test", requestURL: nil,
            message: "legado.chapterList chapters=12 pages=1, partial=opening-head-limit", elapsedMs: 1)
        XCTAssertTrue(report.isPartialChapterList)
        let entry = ChapterListCacheEntry(sourceID: "source", chapterListURL: "https://fixture.invalid/toc",
            chapters: chapters, fetchedAt: Date(), tocHtml: nil, catalogState: .truncated)
        XCTAssertFalse(entry.isUsableCompleteCatalog,
                       "head-limited prefix must not be persisted or accepted as complete cache")
    }

    func testReaderOpeningCatalogRejectsHeadLimitedCacheRow() async throws {
        let name = "catalog-cache-partial-\(UUID()).sqlite"
        let root = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: root.appendingPathComponent(name + suffix))
            }
        }
        let db = Database(filename: name)
        let sources = SQLiteSourceRepository(database: db)
        let cache = SQLiteCacheRepository(database: db)
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
            repository: sources, logger: AppLogger(), xbsDecoder: XBSDecoder())
        _ = try await importer.execute(rawJSON: #"{"bookSourceName":"partial-cache","bookSourceUrl":"https://fixture.invalid"}"#)
        let toc = "https://fixture.invalid/toc"
        let context = ["tocUrl": toc, "chapterListUrl": toc, "bookUrl": "https://fixture.invalid/book", "url": "https://fixture.invalid/book"]
        let scope = FetchChapterListUseCase.bookContextScope(context)
        let partialChapters = (0..<3).map { index in
            ChapterItem(sourceID: "partial-cache", title: "第\(index + 1)章",
                url: "https://fixture.invalid/chapter/partial-\(index)", index: index)
        }
        try await cache.saveChapterList(ChapterListCacheEntry(sourceID: "partial-cache", chapterListURL: toc,
            chapters: partialChapters, fetchedAt: Date(), tocHtml: nil, contextScope: scope, catalogState: .truncated))
        let useCase = FetchChapterListUseCase(sourceRepository: sources, cacheRepository: cache, runner: DeniedRunner())
        let opening = try await useCase.readerOpeningCatalog(sourceID: "partial-cache", chapterListURL: toc, bookContext: context)
        XCTAssertTrue(opening.isEmpty, "head-limited cache must not be accepted as complete opening catalog")
        let bookID = "partial-cache::https://fixture.invalid/book"
        let bound = await useCase.bindShelfCatalog(bookID: bookID, sourceID: "partial-cache", chapterListURL: toc,
            bookContext: context, expectedChapterURL: partialChapters[0].url)
        XCTAssertFalse(bound, "A truncated row must not become a shelf summary")
        let summary = try await cache.fetchBookshelfCatalogSummary(bookID: bookID)
        XCTAssertNil(summary)
        let stored = try await cache.fetchChapterList(sourceID: "partial-cache", chapterListURL: toc)
        XCTAssertEqual(stored?.catalogState, .truncated, "partial row must remain non-complete")
    }
}

private struct NoSwitch: CommitPreparedSourceSwitchUseCaseProtocol {
    func execute(request: SourceSwitchCommitRequest) async throws -> SourceSwitchCommitResult { throw ReaderError.invalidRequestInfo }
    func discardReplacedShelfEntry(bookID: String, replacedBy targetID: String) async throws {}
}

private actor DeniedRunner: SourceActionRunning {
    private(set) var calls: [String] = []
    private let denyContent: Bool

    init(denyContent: Bool = true) {
        self.denyContent = denyContent
    }

    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) {
        calls.append(inputURL)
        if !denyContent {
            let text = "这是目录重定位测试使用的章节正文。为了保证正文可读性判断通过，内容需要足够长，并且包含正常的句子。这里继续补充测试文字，用于验证尾端继续加载时当前章节会按照身份重新定位而不是沿用旧索引。测试正文再增加一些普通段落，确保长度稳定超过阅读器可读阈值，并覆盖目录追加后的章节身份重定位与正文加载路径。"
            return (ChapterContentModel(sourceID: source.id, title: chapterTitle, rawContent: text,
                cleanContent: text, nextPageUrl: nil, finalURL: inputURL), SourceRunReport(sourceID: source.id,
                sourceName: source.sourceName, actionID: "chapterContent", success: true,
                runtimeEngine: "fixture", requestURL: inputURL, message: nil, elapsedMs: 1))
        }
        throw ReaderError.sourceAccessDenied(SourceAccessFailure(kind: .authentication, statusCode: 401, message: "需要阅读令牌"))
    }
    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?, extraFilters: [String: String], actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
}
