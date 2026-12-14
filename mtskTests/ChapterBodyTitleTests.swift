import UIKit
import XCTest
@testable import mtsk

final class ChapterBodyTitleTests: XCTestCase {
    func testLegadoHeadingIsSeparateFromTheBodyAndPreservesMedia() {
        let html = "<h1>第1章 起风</h1><p>正文。</p><p><img src=\"https://example.org/a.png\"></p>"
        let text = LegadoHtmlFormatter.formatKeepImg(html)
        let content = ChapterContentModel(sourceID: "legado", title: "第1章 起风", rawContent: html,
                                          cleanContent: text, nextPageUrl: nil, finalURL: nil)
        XCTAssertEqual(FetchChapterContentUseCase.displayBody(content, chapterTitle: "第1章"),
                       "　　正文。\n　　<img src=\"https://example.org/a.png\">")
        XCTAssertEqual(content.title, "第1章 起风")
        XCTAssertEqual(content.rawContent, html)
        XCTAssertEqual(content.cleanContent, text)
    }

    func testXBSHeadingInsideSelectedHTMLAndNormalFirstParagraph() {
        let title = "第二章 山路"
        let html = "<div><h1>第二章 山路</h1><p>雨停了。</p><p>路还很长。</p></div>"
        let text = XBSHTMLStripper.removeHtml(html)
        let clean = ContentProcessor().processCleanContent(text)
        XCTAssertEqual(ContentCleaner.removingRepeatedChapterTitle(from: clean, titles: [title]), "雨停了。\n路还很长。")
        let normal = XBSHTMLStripper.removeHtml("<p>雨停了。</p><p>路还很长。</p>")
        XCTAssertEqual(ContentCleaner.removingRepeatedChapterTitle(from: normal, titles: [title]), normal)
    }

    func testCatalogTitleFallbackAndCachedSourceTitleWithAttachment() {
        let cached = "\u{FEFF}\r\n　　第 1 章\u{200B}起风\r\n第1章 起风\r\n\r\n　　原段落🌙\r\n后段。"
        for title in [nil, "第1章 起风data:image/svg+xml;base64,PHN2Zy8+"] as [String?] {
            let content = ChapterContentModel(sourceID: "cache", title: title, rawContent: "", cleanContent: cached,
                                              nextPageUrl: nil, finalURL: nil)
            let catalog = title == nil ? "第1章 起风" : "目录别名"
            XCTAssertEqual(FetchChapterContentUseCase.displayBody(content, chapterTitle: catalog), "　　原段落🌙\r\n后段。")
        }
    }

    func testNumberedContinuationHeadingsDoNotRemoveOtherLines() {
        let text = "第一章 归途（1/3）\n前文。\n第一章 归途\n第一章 归途 (2 / 3)\n中段。\n第一章 归途 第3/3页\n末段。"
        let expected = "前文。\n第一章 归途\n中段。\n末段。"
        let titles = ["第一章 归途（1/3）"]
        XCTAssertEqual(ContentCleaner.removingRepeatedChapterTitle(from: text, titles: titles), expected)
        XCTAssertEqual(ContentCleaner.removingRepeatedChapterTitle(from: expected, titles: titles), expected)
    }

    func testPreservesProseDifferentHeadingsAndTitleOnlyChapters() {
        let title = "第1章 归途"
        for text in ["", title, "\n\(title)\n\n", "\(title)是他写下的第一行。\n正文。", "第1章 归途（下）\n正文。",
                     "第1章 另一幕\n正文。", "\n　　正文。\n\(title)\n末段。", "\(title)<img src='x'>\n正文。"] {
            XCTAssertEqual(ContentCleaner.removingRepeatedChapterTitle(from: text, titles: [title]), text)
        }
        let unknown = "\(title)\n正文。"
        XCTAssertEqual(ContentCleaner.removingRepeatedChapterTitle(from: unknown, titles: ["", "　"]), unknown)
    }

    @MainActor
    func testPagedHeaderFollowsActualHeadingAndUserSettingOnReuse() throws {
        let controller = MTSKReadPageViewController()
        controller.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let heading = try XCTUnwrap(controller.view.subviews.first { $0.accessibilityIdentifier == "reader.page.heading" })
        let title = "第一章 归途"
        let block = try XCTUnwrap(MTSKChapterTitleBlock.make(title: title, bodyFontSize: 18, width: 330))
        let body = NSAttributedString(string: "段落内容。")
        func show(_ index: Int, header: String, block: MTSKChapterTitleBlock?) {
            controller.pageModel = MTSKPageViewModel(chapterIndex: 0, chapterTitle: header, pageIndex: index,
                                                      totalPages: 2, attributedString: body, titleBlock: block)
            controller.view.layoutIfNeeded()
        }
        show(0, header: title, block: block)
        XCTAssertTrue(controller.titleLabel.isHidden)
        XCTAssertFalse(heading.isHidden)
        let frame = controller.textViewL.frame
        show(0, header: "另一页眉", block: block)
        XCTAssertFalse(controller.titleLabel.isHidden)
        XCTAssertEqual(controller.textViewL.frame, frame)
        show(1, header: title, block: nil)
        XCTAssertFalse(controller.titleLabel.isHidden)
        XCTAssertTrue(heading.isHidden)
        controller.pageInfoVisibility.showChapterTitle = false
        controller.view.layoutIfNeeded()
        XCTAssertTrue(controller.titleLabel.isHidden)
        show(0, header: title, block: block)
        XCTAssertTrue(controller.titleLabel.isHidden)
        XCTAssertFalse(heading.isHidden)
        controller.pageInfoVisibility.showChapterTitle = true
        show(0, header: title, block: nil)
        XCTAssertFalse(controller.titleLabel.isHidden)
    }
}
