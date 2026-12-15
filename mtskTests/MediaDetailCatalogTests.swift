import Foundation
import XCTest
@testable import mtsk

@MainActor
final class MediaDetailCatalogTests: XCTestCase {
    func testVideoWithoutLatestChapterMetadataPreloadsRealEpisodesAndSharesThemWithPicker() async throws {
        try await withModel { model, runner, _ in
            await model.load()
            let list = try XCTUnwrap(model.chapterListViewModel, "Video details need the same observed catalog as text details")
            let loaded = await list.ensureLoaded()
            XCTAssertNil(model.detail?.lastChapterTitle, "The source deliberately has no latest-chapter metadata")
            XCTAssertEqual(loaded.map(\.title), ["第1集", "第2集", "第3集"])
            let countBefore = await runner.catalogCalls
            switch await model.loadMediaCatalog() {
            case .success(let picker): XCTAssertEqual(picker, loaded)
            case .failure(let error): XCTFail(error.message)
            }
            let countAfter = await runner.catalogCalls
            XCTAssertEqual(countAfter, countBefore, "Opening the picker must reuse the detail catalog")
        }
    }

    func testVideoLaunchPreservesSavedEpisodeAndExplicitEpisodeOverridesIt() async throws {
        try await withModel { model, runner, progress in
            let chapters = await runner.episodes
            let saved = chapters[1]
            try await progress.save(ReadingProgressEntry(bookID: model.bookID, bookTitle: "视频测试",
                author: "", coverURL: "", coverLocalPath: "", chapterURL: saved.url,
                chapterTitle: saved.title, offset: 0, createdAt: Date(), updatedAt: Date(), isInBookshelf: true))
            await model.load()
            _ = await model.chapterListViewModel?.ensureLoaded()
            let resumeCandidate = await model.makeVideoPlayerViewModel(webFallback: nil)
            let resumed = try XCTUnwrap(resumeCandidate)
            XCTAssertEqual(resumed.currentChapter.url, saved.url)
            let selectionCandidate = await model.makeVideoPlayerViewModel(webFallback: nil, startingAt: chapters[2])
            let selected = try XCTUnwrap(selectionCandidate)
            XCTAssertEqual(selected.currentChapter.url, chapters[2].url)
            resumed.stop()
            selected.stop()
        }
    }

    func testVideoCatalogFailureIsObservableAndForceRetryCanRecover() async throws {
        try await withModel { model, runner, _ in
            await runner.setFailCatalog(true)
            await model.load()
            let list = try XCTUnwrap(model.chapterListViewModel)
            _ = await list.ensureLoaded()
            XCTAssertTrue(list.chapters.isEmpty)
            XCTAssertNotNil(list.errorMessage)
            await runner.setFailCatalog(false)
            await list.load(forceRefresh: true)
            XCTAssertEqual(list.chapters.count, 3)
            XCTAssertNil(list.errorMessage)
        }
    }

    func testExplicitVideoPickKeepsItsRuleVariablesAndSkipsUnplayableRows() async throws {
        try await withModel { model, runner, _ in
            await model.load()
            let episodes = await runner.episodes
            _ = await model.chapterListViewModel?.ensureLoaded()
            let pick = episodes[1].withRuleVariables(["line": "second"])
            let before = await runner.catalogCalls
            let candidate = await model.makeVideoPlayerViewModel(webFallback: nil, startingAt: pick)
            let selected = try XCTUnwrap(candidate)
            XCTAssertEqual(selected.currentChapter, pick)
            let after = await runner.catalogCalls
            XCTAssertEqual(before, after)
            let invalid = [ChapterItem(sourceID: pick.sourceID, title: "卷", url: "vol", index: 3, isVolume: true),
                           ChapterItem(sourceID: pick.sourceID, title: "空", url: " ", index: 4),
                           ChapterItem(sourceID: "other", title: "异源", url: pick.url, index: 5)]
            XCTAssertEqual(VideoPlayerViewModel.playableEpisodes(invalid + episodes, sourceID: pick.sourceID), episodes)
            for chapter in invalid {
                selected.select(chapter)
                XCTAssertEqual(selected.currentChapter, pick)
            }
        }
    }

    private func withModel(_ body: (BookDetailViewModel, MediaCatalogRunner, SQLiteProgressRepository) async throws -> Void) async throws {
        let filename = "media-catalog-\(UUID()).sqlite"
        let container = DependencyContainer(databaseFilename: filename)
        // ChapterListInFlightStore is process-wide and keys by source/URL. A
        // fixed fixture identity would let one test join another test's failed
        // in-flight catalog; every fixture therefore gets a unique source.
        let unique = UUID().uuidString.prefix(8)
        let alias = "视频测试源-\(unique)"
        let sourceURL = "https://media-catalog-\(unique).example"
        let detailURL = sourceURL + "/detail/1"
        let raw = #"{"bookSourceName":"\#(alias)","bookSourceUrl":"\#(sourceURL)","bookSourceType":4,"ruleToc":{"chapterList":"a","chapterName":"text","chapterUrl":"href"}}"#
        _ = try await container.importSourcesUseCase.execute(rawJSON: raw)
        let runner = MediaCatalogRunner(alias: alias, sourceName: alias, sourceURL: sourceURL)
        let fetchDetail = FetchBookDetailUseCase(sourceRepository: container.sourceRepository, runner: runner)
        let fetchCatalog = FetchChapterListUseCase(sourceRepository: container.sourceRepository,
            cacheRepository: container.cacheRepository, runner: runner)
        let item = SearchBookItem(sourceID: alias, sourceName: alias, sourceType: "video",
            weight: 0, bookName: "视频测试", author: nil, detailUrl: detailURL,
            url: detailURL, cover: nil, desc: nil, category: nil,
            status: nil, lastChapterTitle: nil, wordCount: nil)
        let model = BookDetailViewModel(item: item, searchBooksUseCase: container.searchBooksUseCase,
            fetchBookDetailUseCase: fetchDetail, fetchChapterListUseCase: fetchCatalog,
            fetchChapterContentUseCase: container.fetchChapterContentUseCase,
            saveReadingProgressUseCase: container.saveReadingProgressUseCase,
            progressRepository: container.progressRepository, bookExtraRepository: container.bookExtraRepository,
            removeBookFromBookshelfUseCase: container.removeBookFromBookshelfUseCase,
            sourceRepository: container.sourceRepository,
            commitPreparedSourceSwitchUseCase: container.commitPreparedSourceSwitchUseCase)
        try await body(model, runner, container.progressRepository)
    }
}

private actor MediaCatalogRunner: SourceActionRunning {
    private(set) var catalogCalls = 0
    private var failCatalog = false
    private let alias: String
    private let sourceName: String
    private let sourceURL: String
    var episodes: [ChapterItem] {
        (1...3).map { ChapterItem(sourceID: alias, title: "第\($0)集",
            url: sourceURL + "/episode/\($0)", bookUrl: sourceURL + "/detail/1", index: $0 - 1) }
    }
    init(alias: String, sourceName: String, sourceURL: String) {
        self.alias = alias
        self.sourceName = sourceName
        self.sourceURL = sourceURL
    }
    func setFailCatalog(_ value: Bool) { failCatalog = value }
    private func report(_ action: String) -> SourceRunReport {
        SourceRunReport(sourceID: alias, sourceName: sourceName, actionID: action,
            success: true, runtimeEngine: "fixture", requestURL: nil, message: nil, elapsedMs: 0)
    }
    func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) {
        (BookDetailModel(sourceID: source.alias, sourceName: source.sourceName, title: "视频测试",
            chapterListUrl: inputURL, url: inputURL), report("bookDetail"))
    }
    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) {
        catalogCalls += 1
        if failCatalog { throw ReaderError.parserFailure("测试目录暂时失败") }
        return (episodes, report("chapterList"))
    }
    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?, extraFilters: [String: String], actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
}
