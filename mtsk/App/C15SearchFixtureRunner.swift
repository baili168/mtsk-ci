#if DEBUG
import Foundation

/// Controlled latency for search UI tests, with real source parsing and details.
/// No public network black hole is needed to keep a source in flight.
struct C15SearchFixtureRunner: SourceActionRunning {
    let base: any SourceActionRunning

    static var isEnabled: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains(C15ReadingFlowFixture.argument)
            && (arguments.contains("-ui-test-search-running")
                || arguments.contains("-ui-test-search-multi-source-finish"))
    }

    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        if page > 1 {
            let report = SourceRunReport(sourceID: source.alias, sourceName: source.sourceName,
                actionID: "searchBook", success: true, runtimeEngine: "fixture",
                requestURL: nil, message: nil, elapsedMs: 0)
            guard page == 2,
                  keyword == "夜无疆",
                  ProcessInfo.processInfo.arguments.contains("-ui-test-search-multi-source-finish") else {
                return ([], report)
            }
            let detailURL = C15ReadingFlowFixture.searchPageTwoDetailURL
            let item = SearchBookItem(
                sourceID: source.alias,
                sourceName: source.sourceName,
                sourceType: source.sourceType,
                weight: source.weight,
                bookName: "C15 第二页结果",
                author: C15ReadingFlowFixture.author,
                detailUrl: detailURL,
                url: detailURL,
                cover: C15ReadingFlowFixture.searchFixtureCoverURL,
                desc: "用于验证重复提交并往返详情后仍可加载下一页。",
                category: nil,
                status: nil,
                lastChapterTitle: nil,
                wordCount: nil
            )
            return ([item], report)
        }
        if source.alias == "c15-slow-search" {
            try await Task.sleep(nanoseconds: 8_000_000_000)
        }
        return try await base.runSearch(source: source, keyword: keyword, page: page)
    }

    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?,
                      filterValue: String?, extraFilters: [String: String],
                      actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        try await base.runBookWorld(source: source, category: category, filterKey: filterKey,
            filterValue: filterValue, extraFilters: extraFilters, actionOverride: actionOverride, pageIndex: pageIndex)
    }

    func runBookDetail(source: NormalizedBookSource, inputURL: String,
                       book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) {
        try await base.runBookDetail(source: source, inputURL: inputURL, book: book)
    }

    func runChapterList(source: NormalizedBookSource, inputURL: String,
                        book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) {
        try await base.runChapterList(source: source, inputURL: inputURL, book: book, runPreUpdateJs: runPreUpdateJs)
    }

    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int,
                           nextChapterURL: String?, chapterTitle: String?,
                           book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) {
        try await base.runChapterContent(source: source, inputURL: inputURL, maxPageCount: maxPageCount,
            nextChapterURL: nextChapterURL, chapterTitle: chapterTitle, book: book)
    }
}
#endif
