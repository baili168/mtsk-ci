import Combine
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
        controller.pageInfoVisibility.showChapterTitle = false
        XCTAssertTrue(heading.isHidden, "Clear the old heading even before a reused page lays out again")
        XCTAssertTrue(heading.frame.isEmpty)
        controller.view.layoutIfNeeded()
        XCTAssertLessThan(controller.textViewL.frame.minY, frame.minY)
        controller.pageInfoVisibility.showChapterTitle = true
        show(1, header: title, block: nil)
        XCTAssertFalse(controller.titleLabel.isHidden)
        XCTAssertTrue(heading.isHidden)
        controller.pageInfoVisibility.showChapterTitle = false
        controller.view.layoutIfNeeded()
        XCTAssertTrue(controller.titleLabel.isHidden)
        let withoutTitle = controller.textViewL.frame
        show(0, header: title, block: block)
        XCTAssertTrue(controller.titleLabel.isHidden)
        XCTAssertTrue(heading.isHidden)
        XCTAssertEqual(controller.textViewL.frame, withoutTitle)
        controller.pageInfoVisibility.showChapterTitle = true
        show(0, header: title, block: nil)
        XCTAssertFalse(controller.titleLabel.isHidden)
    }

    @MainActor
    func testTitlePreferenceDefaultsOffAndRespectsSavedChoice() async throws {
        let suite = "reader-title-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = ReaderPreferencesStore(defaults: defaults)
        XCTAssertFalse(preferences.showChapterTitle)
        preferences.showChapterTitle = true
        XCTAssertTrue(ReaderPreferencesStore(defaults: defaults).showChapterTitle)
        preferences.showChapterTitle = false
        XCTAssertFalse(ReaderPreferencesStore(defaults: defaults).showChapterTitle)
    }

    @MainActor
    func testGlobalTitleSwitchUpdatesAlreadyOpenReaders() async throws {
        let suite = "reader-title-sync-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "tr_showCpTitle")
        let reader = ReaderPreferencesStore(defaults: defaults)
        XCTAssertTrue(reader.showChapterTitle)
        let hidden = expectation(description: "Global switch disabled")
        let subscription = reader.$showChapterTitle.dropFirst().filter { !$0 }.prefix(1).sink { _ in hidden.fulfill() }
        defaults.set(false, forKey: "tr_showCpTitle")
        await fulfillment(of: [hidden], timeout: 3)
        subscription.cancel()
        XCTAssertFalse(reader.showChapterTitle)
        XCTAssertFalse(defaults.bool(forKey: "tr_showCpTitle"))
    }

    @MainActor
    func testPageAndAdjacentCacheSkipPackedHeadingsWithoutChangingOffsets() async throws {
        let host = MTSKReaderEngineHostViewController()
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.pageInfoVisibility.showChapterTitle = false
        let item = ChapterItem(sourceID: "local", title: "第二章 🌙", url: "2", index: 1)
        let next = ReaderAdjacentChapterPageCandidate(id: "2", bookID: "book", chapter: item,
            chapterIndex: 1, contentRevision: "second", sourceID: "local", finalURL: nil,
            cleanContent: "", contentTitle: "第二章", nativeDisplayText: "第二章 🌙\n第二段。")
        host.updateContent(text: "第一章 陆隐\n第一段。", contentRevision: "first", contentTitle: "第一章", chapterTitle: "第一章 陆隐",
                           chapterIndex: 0, chapterID: "1", sourceID: "local", totalChapterCount: 2,
                           adjacentCandidates: [next])
        let container = try XCTUnwrap(host.children.compactMap { $0 as? MTSKReadPageContainer }.first)
        let current = try XCTUnwrap(container.currentChapterPageModels.first)
        XCTAssertNil(current.titleBlock)
        XCTAssertEqual(current.attributedString.string, "第一段。")
        XCTAssertEqual(current.sourceUTF16Range.location, "第一章 陆隐\n".utf16.count)
        for enabled in [false, true, false] {
            host.pageInfoVisibility.showChapterTitle = enabled
            host.view.layoutIfNeeded()
            let adjacent = try XCTUnwrap(host.adjacentPages(chapterIndex: 1).first)
            XCTAssertEqual(adjacent.titleBlock?.text, enabled ? next.contentTitle : nil)
            XCTAssertEqual(adjacent.attributedString.string, "第二段。")
            XCTAssertEqual(adjacent.sourceUTF16Range.location, "第二章 🌙\n".utf16.count)
        }
    }

    @MainActor
    func testScrollBodyUsesOriginalRangeAndHonorsHiddenHeading() async throws {
        let host = MTSKReaderEngineHostViewController()
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.turnPageType = 3
        host.pageInfoVisibility.showChapterTitle = false
        let opening = "\u{FEFF}第一章 起点\r\n\r\n"
        host.updateContent(text: opening + "第一句。\n第一章 起点\n后文。", contentTitle: "第一章", chapterTitle: "第一章 起点", chapterIndex: 0)
        let scroll = try XCTUnwrap(host.children.compactMap { $0 as? MTSKReadScrollContainer }.first)
        let slice = try XCTUnwrap(scroll.chapters.first?.slices.first)
        XCTAssertEqual(slice.sourceUTF16Range.location, opening.utf16.count)
        XCTAssertEqual(slice.attributedString.string, "第一句。\n第一章 起点\n后文。")
        let row = scroll.tableView(scroll.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
        let cell = try XCTUnwrap(row as? MTSKReadScrollCell)
        XCTAssertTrue(cell.chapterHeaderLabel.isHidden)
        cell.layoutIfNeeded()
        XCTAssertEqual(cell.textView.frame.minY, 0)
        XCTAssertEqual(scroll.tableView(scroll.tableView, heightForRowAt: IndexPath(row: 0, section: 0)),
                       scroll.chapters.first?.heights.first)
    }
}
