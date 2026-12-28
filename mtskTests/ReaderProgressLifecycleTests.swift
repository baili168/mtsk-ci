import XCTest
@testable import mtsk

@MainActor
final class ReaderProgressLifecycleTests: XCTestCase {
    func testExplicitRemovalSurvivesNextAutosaveEvenWhenAutoAddIsEnabled() async throws {
        let (store, progress, _) = try await makeReader()
        let defaults = UserDefaults.standard
        let old = defaults.object(forKey: "bs_autoAddOnRead")
        defer { defaults.set(old, forKey: "bs_autoAddOnRead") }
        defaults.set(true, forKey: "bs_autoAddOnRead")
        try await store.addToBookshelf()
        let onShelf = try await progress.fetch(bookID: store.bookID)
        XCTAssertEqual(onShelf?.isInBookshelf, true)
        try await store.removeFromBookshelf()
        XCTAssertFalse(store.isPersistedBookshelfEntry)
        let offShelf = try await progress.fetch(bookID: store.bookID)
        XCTAssertEqual(offShelf?.isInBookshelf, false)
        await store.persist(offset: 4)
        let afterSave = try await progress.fetch(bookID: store.bookID)
        XCTAssertEqual(afterSave?.isInBookshelf, false)
        XCTAssertEqual(afterSave?.offset, 4)
        try await store.addToBookshelf()
        let readded = try await progress.fetch(bookID: store.bookID)
        XCTAssertEqual(readded?.isInBookshelf, true)
    }

    func testFlushCancelsPendingDebounceAndPersistsCapturedVisiblePage() async throws {
        let (store, progress, chapter) = try await makeReader()
        let expectedGeneration = store.currentGeneration
        let pending = update(page: 1)
        let visible = update(page: 6)

        store.scheduleProgressSave(chapterID: chapter.id, chapterURL: chapter.url,
            chapterTitle: chapter.title, chapterIndex: chapter.index, sourceID: chapter.sourceID, update: pending)
        store.scheduleProgressSave(chapterID: chapter.id, chapterURL: chapter.url,
            chapterTitle: chapter.title, chapterIndex: chapter.index, sourceID: chapter.sourceID, update: update(page: 2))
        let didSave = await store.flushProgressSave(chapterID: chapter.id, chapterURL: chapter.url,
            chapterTitle: chapter.title, chapterIndex: chapter.index, sourceID: chapter.sourceID,
            expectedGeneration: expectedGeneration, update: visible)

        XCTAssertTrue(didSave)
        let fetched = try await progress.fetch(bookID: store.bookID)
        let entry = try XCTUnwrap(fetched)
        XCTAssertEqual(entry.locator?.pageIndex, visible.pageIndex)
        XCTAssertEqual(entry.offset, Double(visible.pageIndex))
    }

    func testFlushRejectsCapturedChapterAfterNavigationGenerationChanges() async throws {
        let (store, progress, chapter) = try await makeReader()
        let expectedGeneration = store.currentGeneration
        let next = ChapterItem(sourceID: chapter.sourceID, title: "第二章", url: "https://fixture.invalid/chapter/2", index: 1)
        let navigated = await store.jumpToChapter(next)
        XCTAssertTrue(navigated)
        XCTAssertNotEqual(store.currentGeneration, expectedGeneration)

        let didSave = await store.flushProgressSave(chapterID: chapter.id, chapterURL: chapter.url,
            chapterTitle: chapter.title, chapterIndex: chapter.index, sourceID: chapter.sourceID,
            expectedGeneration: expectedGeneration, update: update(page: 5))

        XCTAssertFalse(didSave)
        let fetched = try await progress.fetch(bookID: store.bookID)
        XCTAssertNil(fetched, "stale captured chapter must not be persisted")
    }

    func testAwaitedFlushBeforeChapterTransitionKeepsPreviousChapterProgress() async throws {
        let (store, progress, chapter) = try await makeReader()
        let expectedGeneration = store.currentGeneration
        let visible = update(page: 4)
        store.scheduleProgressSave(chapterID: chapter.id, chapterURL: chapter.url,
            chapterTitle: chapter.title, chapterIndex: chapter.index, sourceID: chapter.sourceID, update: update(page: 1))
        store.scheduleProgressSave(chapterID: chapter.id, chapterURL: chapter.url,
            chapterTitle: chapter.title, chapterIndex: chapter.index, sourceID: chapter.sourceID, update: update(page: 2))

        let didSave = await store.flushProgressSave(chapterID: chapter.id, chapterURL: chapter.url,
            chapterTitle: chapter.title, chapterIndex: chapter.index, sourceID: chapter.sourceID,
            expectedGeneration: expectedGeneration, update: visible)
        XCTAssertTrue(didSave)
        let next = ChapterItem(sourceID: chapter.sourceID, title: "第二章", url: "https://fixture.invalid/chapter/2", index: 1)
        let navigated = await store.jumpToChapter(next)
        XCTAssertTrue(navigated)

        let fetched = try await progress.fetch(bookID: store.bookID)
        let entry = try XCTUnwrap(fetched)
        XCTAssertEqual(entry.chapterURL, chapter.url)
        XCTAssertEqual(entry.locator?.pageIndex, visible.pageIndex)
    }

    private func makeReader() async throws -> (ReaderStore, SQLiteProgressRepository, ChapterItem) {
        let filename = "reader-progress-lifecycle-\(UUID().uuidString).sqlite"
        let root = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: root.appendingPathComponent(filename + suffix))
            }
        }
        let db = Database(filename: filename)
        let sources = SQLiteSourceRepository(database: db)
        let progress = SQLiteProgressRepository(database: db)
        let cache = SQLiteCacheRepository(database: db)
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
            repository: sources, logger: AppLogger(), xbsDecoder: XBSDecoder())
        _ = try await importer.execute(rawJSON: #"{"bookSourceName":"progress-fixture","bookSourceUrl":"https://fixture.invalid"}"#)
        let chapter = ChapterItem(sourceID: "progress-fixture", title: "第一章", url: "https://fixture.invalid/chapter/1", index: 0)
        let runner = ProgressFixtureRunner()
        let store = ReaderStore(bookID: "progress-fixture::https://fixture.invalid/book", bookTitle: "测试书",
            chapterListURL: "https://fixture.invalid/toc", chapter: chapter,
            chapters: [chapter, ChapterItem(sourceID: chapter.sourceID, title: "第二章", url: "https://fixture.invalid/chapter/2", index: 1)],
            searchBooksUseCase: SearchBooksUseCase(environment: .current, sourceRepository: sources, runner: runner,
                deduplicator: SearchResultDeduplicator()),
            fetchBookDetailUseCase: FetchBookDetailUseCase(sourceRepository: sources, runner: runner),
            fetchChapterListUseCase: FetchChapterListUseCase(sourceRepository: sources, cacheRepository: cache, runner: runner),
            fetchChapterContentUseCase: FetchChapterContentUseCase(environment: .current, sourceRepository: sources,
                cacheRepository: cache, runner: runner, contentCleaner: ContentCleaner()),
            saveReadingProgressUseCase: SaveReadingProgressUseCase(progressRepository: progress, coverStore: CoverStore()),
            progressRepository: progress, restoreSavedProgress: false, commitPreparedSourceSwitchUseCase: ProgressNoSwitch())
        await store.load()
        XCTAssertNotNil(store.content)
        return (store, progress, chapter)
    }

    private func update(page: Int) -> ReaderProgressUpdate {
        ReaderProgressUpdate(pageIndex: page, totalPages: 10, paragraphIndex: page, textOffset: page * 100,
            scrollOffset: Double(page), progressPercent: ReaderProgressUpdate.progressPercent(pageIndex: page, totalPages: 10),
            fontSize: 18, lineHeight: 24, screenSize: .zero, readingMode: .paged)
    }
}

private struct ProgressNoSwitch: CommitPreparedSourceSwitchUseCaseProtocol {
    func execute(request: SourceSwitchCommitRequest) async throws -> SourceSwitchCommitResult { throw ReaderError.invalidRequestInfo }
    func discardReplacedShelfEntry(bookID: String, replacedBy targetID: String) async throws {}
}

private actor ProgressFixtureRunner: SourceActionRunning {
    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) {
        let text = "这是用于进度持久化测试的章节正文。为了满足正文可读性判断，内容需要包含足够多的文字，确保生命周期保存测试能够真正进入阅读状态并验证最新一页是否落盘。这里继续补充测试正文内容，避免因为正文过短而被阅读器当成错误页。测试正文继续增加一些普通句子，让内容长度稳定超过阅读器的可读阈值，并覆盖最终页、章节切换和旧代次保存等关键路径。"
        return (ChapterContentModel(sourceID: source.id, title: chapterTitle, rawContent: text,
            cleanContent: text, nextPageUrl: nil, finalURL: inputURL), SourceRunReport(sourceID: source.id,
            sourceName: source.sourceName, actionID: "chapterContent", success: true, runtimeEngine: "fixture",
            requestURL: inputURL, message: nil, elapsedMs: 1))
    }
    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?, extraFilters: [String: String], actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
}
