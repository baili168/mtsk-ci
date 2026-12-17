import XCTest
@testable import mtsk

final class ChapterCatalogOrderTests: XCTestCase {
    private func chapter(_ title: String, _ index: Int) -> ChapterItem {
        ChapterItem(sourceID: "site", title: title, url: "https://catalog.invalid/\(index)", index: index)
    }

    func testLowConfidenceMixedSiteOrderIsPreserved() {
        // Real source output can interleave collection notices with chapter
        // pairs. Keep its order instead of inferring ascending/descending from
        // only the chapter-number tokens.
        let raw = [chapter("第2章 借贷成功", 0), chapter("第1章 借贷系统", 1),
                   chapter("欢迎收藏", 2), chapter("第4章 人死债销", 3),
                   chapter("第3章 匆匆二十年", 4), chapter("第5章 新的目标", 5),
                   chapter("第6章 再次借贷", 6), chapter("第7章 行星级", 7)]
        XCTAssertEqual(ChapterListOrderNormalizer.normalize(raw).map(\.url), raw.map(\.url))
        XCTAssertEqual(ReaderCatalogOrder.normalize(raw).map(\.url), raw.map(\.url))
    }

    func testUnambiguouslyDescendingNumberedCatalogIsNormalized() {
        let raw = (1...8).reversed().enumerated().map { offset, value in
            chapter("第\(value)章", offset)
        }
        XCTAssertEqual(ChapterListOrderNormalizer.normalize(raw).map(\.title), (1...8).map { "第\($0)章" })
    }
}
