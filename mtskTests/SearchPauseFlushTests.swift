import Foundation
import XCTest
@testable import mtsk

@MainActor
final class SearchPauseFlushTests: XCTestCase {
    /// Opening a detail result uses the fast pause path. The pending progress
    /// snapshot must survive that pause and be applied before the resume
    /// continuation decides which sources are unfinished; otherwise a completed
    /// source can be re-queried and its results disappear.
    func testFastPauseKeepsPendingSnapshotAndResumeFlushesItWithoutLossOrDuplicate() async throws {
        let suite = "search-pause-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let repository = SearchPauseRepository(sources: [try Self.source("源A"), try Self.source("源B"), try Self.source("源C")])
        let runner = SearchPauseRunner()
        let useCase = SearchBooksUseCase(
            environment: .current,
            sourceRepository: repository,
            runner: runner,
            deduplicator: SearchResultDeduplicator(),
            appLogger: nil,
            progressRepository: nil,
            userDefaults: defaults
        )
        let viewModel = SearchViewModel(
            searchBooksUseCase: useCase,
            fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: defaults),
            saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
            userDefaults: defaults,
            progressUpdateInterval: 60,
            logger: AppLogger()
        )
        viewModel.keyword = "测试"
        viewModel.scope = .all

        let searchTask = Task { await viewModel.search(force: true) }
        defer { searchTask.cancel() }
        try await eventually { viewModel.isSearching }
        // The first source completes immediately and flushes its tick. The
        // second is held until we observe that flush, then returns inside the
        // injected 60s throttle window. The third never returns, so the search
        // cannot finish and cannot perform a final flush behind our back.
        try await eventually { viewModel.results.count == 1 }
        var readyForPending = await runner.hasCompleted("源B")
        var heldStarted = await runner.hasHeldSourceStarted()
        let readyDeadline = ProcessInfo.processInfo.systemUptime + 5
        while !(readyForPending && heldStarted), ProcessInfo.processInfo.systemUptime < readyDeadline {
            try await Task.sleep(nanoseconds: 10_000_000)
            readyForPending = await runner.hasCompleted("源B")
            heldStarted = await runner.hasHeldSourceStarted()
        }
        readyForPending = readyForPending && heldStarted
        XCTAssertTrue(readyForPending, "second source did not complete while the held source keeps the session open")
        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(viewModel.results.count, 1, "Second progress tick should be pending, not flushed")

        viewModel.pauseSearch(reason: "openDetail", flushPending: false)
        XCTAssertEqual(viewModel.results.count, 1, "Fast pause must not apply the pending snapshot on the tap path")

        viewModel.resumeSessionFromPause()
        try await eventually { viewModel.results.count == 2 }
        XCTAssertEqual(Set(viewModel.results.map(\.searchResultID)).count, 2, "Resume must not duplicate results")
        XCTAssertEqual(viewModel.reports.count, 2)
    }

    private static func source(_ name: String) throws -> StoredSource {
        let url = "https://\(name.lowercased()).example"
        let raw = #"{"bookSourceName":"\#(name)","bookSourceUrl":"\#(url)","searchUrl":"\#(url)/search?q={{key}}","ruleSearch":{"bookList":"","name":"","bookUrl":""}}"#
        let source = try LegadoSourceAdapter.decodeBookSource(fromRawJSON: raw)
        return StoredSource(
            alias: name,
            rawJSON: raw,
            importedAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1),
            source: source,
            normalized: SourceNormalizer().normalize(alias: name, source: source)
        )
    }

    private static func item(name: String, detail: String) -> SearchBookItem {
        SearchBookItem(
            sourceID: "源A",
            sourceName: "源A",
            sourceType: "text",
            weight: 1,
            bookName: name,
            author: "作者",
            detailUrl: detail,
            url: detail,
            cover: nil,
            desc: nil,
            category: nil,
            status: nil,
            lastChapterTitle: nil,
            wordCount: nil
        )
    }

    private static func report(sourceID: String) -> SourceRunReport {
        SourceRunReport(
            sourceID: sourceID,
            sourceName: sourceID,
            actionID: "searchBook",
            success: true,
            runtimeEngine: "http",
            requestURL: nil,
            message: nil,
            elapsedMs: 1
        )
    }

    private func eventually(_ predicate: () -> Bool, timeout: TimeInterval = 5) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !predicate(), ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(predicate(), "condition not reached before timeout")
    }
}

private actor SearchPauseRepository: SourceRepositoryProtocol {
    let sources: [StoredSource]
    init(sources: [StoredSource]) { self.sources = sources }
    func upsert(_ storedSource: StoredSource) async throws -> Bool { true }
    func fetchAll() async throws -> [StoredSource] { sources }
    func fetchEnabled() async throws -> [StoredSource] { sources }
    func fetchEnabledForExecution() async throws -> [StoredSource] { sources }
    func fetchSource(alias: String) async throws -> StoredSource? { sources.first { $0.alias == alias } }
    func resolveExecutionSource(alias: String) async throws -> StoredSource? { sources.first { $0.alias == alias } }
    func disableSource(_ alias: String) async throws {}
    func deleteSource(_ alias: String) async throws {}
}

private actor SearchPauseRunner: SourceActionRunning {
    private var callCount = 0
    private var heldStarted = false
    private var completedAliases = Set<String>()

    func hasCompleted(_ alias: String) -> Bool { completedAliases.contains(alias) }
    func hasHeldSourceStarted() -> Bool { heldStarted }

    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        callCount += 1
        let call = callCount
        if source.alias == "源C" {
            heldStarted = true
            // Keep the session open; cancellation from the pause is expected.
            try await Task.sleep(nanoseconds: 60_000_000_000)
        }
        try Task.checkCancellation()
        let item = SearchBookItem(
            sourceID: source.alias, sourceName: source.sourceName, sourceType: source.sourceType,
            weight: source.weight, bookName: "测试\(call)", author: "作者\(call)",
            detailUrl: "https://example.test/\(call)", url: "https://example.test/\(call)",
            cover: nil, desc: nil, category: nil, status: nil, lastChapterTitle: nil, wordCount: nil
        )
        completedAliases.insert(source.alias)
        return ([item], SourceRunReport(
            sourceID: source.alias, sourceName: source.sourceName, actionID: "searchBook",
            success: true, runtimeEngine: "http", requestURL: nil, message: nil, elapsedMs: 1
        ))
    }

    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?, extraFilters: [String: String], actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        throw ReaderError.invalidRequestInfo
    }

    func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) {
        throw ReaderError.invalidRequestInfo
    }

    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) {
        throw ReaderError.invalidRequestInfo
    }

    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) {
        throw ReaderError.invalidRequestInfo
    }

    func runChapterReviews(source: NormalizedBookSource, chapterURL: String, title: String?, nextChapterURL: String?) async throws -> ([LegadoChapterReviewItem], SourceRunReport) {
        throw ReaderError.invalidRequestInfo
    }
}