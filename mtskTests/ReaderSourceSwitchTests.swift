import XCTest
@testable import mtsk

final class ReaderSourceSwitchTests: XCTestCase {
    private let bookID = "new::https://books.invalid/book"
    private func chapter(_ title: String, _ url: String, _ index: Int, volume: Bool = false) -> ChapterItem {
        ChapterItem(sourceID: "new", title: title, url: url, detailUrl: "https://books.invalid/toc", index: index, isVolume: volume)
    }

    private func map(_ title: String, _ candidates: [ChapterItem], index: Int = 1, url: String = "old") -> ChapterMappingResult? {
        let original = ChapterItem(sourceID: "old", title: title, url: url, detailUrl: "https://books.invalid/toc", index: index)
        return SwitchBookSourceUseCase.mapChapter(currentChapter: original, currentChapterIndex: index,
            currentOffset: 4, candidateChapters: candidates, bookID: bookID)
    }

    func testSharedTocAndChangedOrderDoNotOverrideChapterTitle() throws {
        let result = try XCTUnwrap(map("第二章 继续", [chapter("序言", "intro", 0), chapter("第一章 起点", "a", 1),
                                                   chapter("第二章 继续", "b", 2)]))
        XCTAssertEqual(result.index, 2)
        XCTAssertEqual(result.method, .titleMatch)
        XCTAssertEqual(result.suggestedOffset, 4)
    }

    func testSameNumberInAnotherVolumeDoesNotBeatExactTitle() throws {
        let candidates = [chapter("第一卷", "v", 0, volume: true), chapter("第12章 北上", "a", 1),
                          chapter("第二卷", "v2", 2, volume: true), chapter("第十二章 南归", "b", 3)]
        XCTAssertEqual(try XCTUnwrap(map("第12章 南归", candidates)).index, 3)
        XCTAssertTrue(try XCTUnwrap(map("第12章 失踪", candidates)).isFallbackToFirstChapter)
        XCTAssertTrue(try XCTUnwrap(map("第12章 南归", Array(candidates.prefix(2)))).isFallbackToFirstChapter)
    }

    func testRelativeIdsAndPageParametersCannotStealMatch() throws {
        for (old, other) in [("1", "1"), ("https://books.invalid/read?page=2", "https://books.invalid/read?page=1")] {
            let r = try XCTUnwrap(map("第八章", [chapter("第一章", other, 0), chapter("第三章", "c", 1),
                                                 chapter("第8章", "d", 2)], url: old))
            XCTAssertEqual(r.index, 2)
            XCTAssertFalse(r.isFallbackToFirstChapter)
        }
    }

    func testUnusableCatalogAndMissingChapterNeverRetainPageNumber() throws {
        let invalid = [chapter("卷一", "v", 0, volume: true), chapter("第一章", " ", 1), chapter("下一页", "next", 2)]
        XCTAssertNil(map("第一章", invalid))
        XCTAssertNil(map("第一章", []))
        let result = try XCTUnwrap(map("第一章", invalid + [chapter("第十一章", "ok", 3)]))
        XCTAssertTrue(result.isFallbackToFirstChapter)
        XCTAssertEqual(result.suggestedOffset, 0)
    }

    func testContentPrecheckRejectsAccessMessagesAndEmptyText() {
        func accepts(_ text: String, _ code: Int) -> Bool {
            var report = SourceRunReport(sourceID: "new", sourceName: "fixture", actionID: "chapterContent",
                success: true, runtimeEngine: "fixture", requestURL: nil, message: nil, elapsedMs: 0)
            report.responseStatusCode = code
            let content = ChapterContentModel(sourceID: "new", title: nil, rawContent: text,
                cleanContent: text, nextPageUrl: nil, finalURL: nil)
            return SwitchBookSourceUseCase.hasReadableBody(content, report: report)
        }
        XCTAssertFalse(accepts("登录后阅读", 401))
        XCTAssertFalse(accepts("不可用", 403))
        XCTAssertFalse(accepts(" \n", 200))
        XCTAssertTrue(accepts("可阅读的正文", 200))
    }
}
