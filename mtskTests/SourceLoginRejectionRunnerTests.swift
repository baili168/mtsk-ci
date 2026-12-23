import XCTest
@testable import mtsk

@MainActor
final class SourceLoginRejectionRunnerTests: XCTestCase {
    func testSuccessfulSearchReportMarksOnly401AliasRejected() async throws {
        let store = SourceLoginRejectionStore()
        let runner = SourceLoginRejectionObservingRunner(
            base: ReportReturningSourceRunner(statusByAlias: ["unauthorized": 401, "forbidden": 403, "server-error": 500, "other": 200]),
            rejections: store
        )

        for alias in ["unauthorized", "forbidden", "server-error", "other"] {
            let (items, report) = try await runner.runSearch(source: Self.source(alias: alias), keyword: "fixture", page: 1)
            XCTAssertEqual(items.count, 1)
            XCTAssertEqual(report.responseStatusCode, ["unauthorized": 401, "forbidden": 403, "server-error": 500, "other": 200][alias])
        }

        XCTAssertTrue(store.isRejected(alias: "unauthorized"))
        XCTAssertFalse(store.isRejected(alias: "forbidden"))
        XCTAssertFalse(store.isRejected(alias: "server-error"))
        XCTAssertFalse(store.isRejected(alias: "other"))
    }

    private static func source(alias: String) throws -> NormalizedBookSource {
        let raw = "{\"bookSourceName\":\"\(alias)\",\"bookSourceUrl\":\"https://\(alias).example\"}"
        let decoded = try LegadoSourceAdapter.decodeBookSource(fromRawJSON: raw)
        return SourceNormalizer().normalize(alias: alias, source: decoded)
    }
}

private struct ReportReturningSourceRunner: SourceActionRunning {
    let statusByAlias: [String: Int]

    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        let item = SearchBookItem(sourceID: source.alias, sourceName: source.sourceName, sourceType: "text", weight: 0,
            bookName: keyword, author: "Author", detailUrl: "https://example.invalid/book", url: "https://example.invalid/book",
            cover: nil, desc: nil, category: nil, status: nil, lastChapterTitle: nil, wordCount: nil)
        var report = SourceRunReport(sourceID: source.alias, sourceName: source.sourceName, actionID: "searchBook", success: true,
            runtimeEngine: "fixture", requestURL: nil, message: nil, elapsedMs: 1)
        report.responseStatusCode = statusByAlias[source.alias]
        return ([item], report)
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
