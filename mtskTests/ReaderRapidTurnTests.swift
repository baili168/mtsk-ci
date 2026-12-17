import XCTest
import UIKit
@testable import mtsk

@MainActor
final class ReaderRapidTurnTests: XCTestCase {
    private func pages(_ chapter: Int, count: Int) -> [MTSKPageViewModel] {
        (0..<count).map { index in
            MTSKPageViewModel(chapterIndex: chapter, chapterTitle: "章\(chapter)", chapterID: "\(chapter)",
                pageIndex: index, totalPages: count,
                attributedString: NSAttributedString(string: "正文 \(chapter)-\(index)"),
                sourceUTF16Range: NSRange(location: index * 100, length: 10))
        }
    }

    private func makeReader(_ mode: Int = 0) async throws -> MTSKReadPageContainer {
        let reader = MTSKReadPageContainer.create(turnPageType: mode)
        reader.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        reader.view.layoutIfNeeded()
        reader.setChapterPages(models: pages(0, count: 10), chapterIndex: 0, initialPageIndex: 0)
        try await settle(reader)
        return reader
    }

    private func settle(_ reader: MTSKReadPageContainer) async throws {
        let deadline = Date().addingTimeInterval(4)
        while !reader.canAdvanceAutomatically && Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        XCTAssertTrue(reader.canAdvanceAutomatically)
    }

    /// Hold a real container between delegate callbacks so all taps land during
    /// one transition, independent of simulator animation speed or Reduce Motion.
    private func burst(_ reader: MTSKReadPageContainer, turns: [Int], seek: Int? = nil) async throws {
        reader.pageViewController(reader, willTransitionTo: [])
        for direction in turns {
            if direction > 0 { reader.gotoNextPage(animated: true) }
            else { reader.gotoPreviousPage(animated: true) }
        }
        if let seek { reader.gotoPage(at: seek, animated: false) }
        reader.pageViewController(reader, didFinishAnimating: false, previousViewControllers: [], transitionCompleted: false)
        try await settle(reader)
    }

    private func assertPosition(_ reader: MTSKReadPageContainer, chapter: Int, page: Int) throws {
        let visible = try XCTUnwrap(reader.currentVisiblePageVC?.pageModel)
        XCTAssertEqual(reader.currentChapterIndex, chapter)
        XCTAssertEqual(reader.currentPageIndex, page)
        XCTAssertEqual(visible.attributedString.string, "正文 \(chapter)-\(page)")
        XCTAssertEqual(visible.sourceUTF16Range.location, page * 100)
    }

    func testRepeatedTurnsAreNotCollapsedToOneAndCanReverse() async throws {
        for mode in [0, 1, 2, 4, 5, 6] {
            let reader = try await makeReader(mode)
            try await burst(reader, turns: [1,1,1,1,1])
            try assertPosition(reader, chapter: 0, page: 5)
            try await burst(reader, turns: [-1,-1,-1,1])
            try assertPosition(reader, chapter: 0, page: 3)
            try await burst(reader, turns: [1,-1])
            try assertPosition(reader, chapter: 0, page: 3)
        }
    }

    func testExplicitSeekWinsOverEarlierTaps() async throws {
        let reader = try await makeReader()
        try await burst(reader, turns: [1,1,1], seek: 7)
        try assertPosition(reader, chapter: 0, page: 7)
    }

    func testColdCurlAndModeChangesHaveOneHostTapEvenWhilePagerCannotReceiveTouches() throws {
        let host = MTSKReaderEngineHostViewController()
        host.turnPageType = 1 // The bridge supplies the persisted mode before loading the host view.
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        for mode in [1, 0, 2, 4, 5, 6, 3, 1] {
            host.turnPageType = mode
            host.view.layoutIfNeeded()
            let pagers = host.children.compactMap { $0 as? MTSKReadPageContainer }
            let taps = (host.view.gestureRecognizers ?? []).compactMap { $0 as? UITapGestureRecognizer }
            XCTAssertEqual(host.children.count, 1, "Stale reader after switching to \(mode)")
            if mode == 3 {
                XCTAssertTrue(pagers.isEmpty)
                XCTAssertTrue(taps.isEmpty)
                continue
            }
            let pager = try XCTUnwrap(pagers.first)
            let tap = try XCTUnwrap(taps.first)
            XCTAssertEqual(taps.count, 1)
            XCTAssertTrue(tap.delegate === pager && tap.isEnabled && pager.gestureRecognizerShouldBegin(tap))
            XCTAssertFalse(pager.gestureRecognizers.contains { $0 is UITapGestureRecognizer && $0.isEnabled })
            pager.view.isUserInteractionEnabled = false
            let target = host.view.hitTest(CGPoint(x: 330, y: 420), with: nil)
            XCTAssertTrue(target === tap.view)
            pager.view.isUserInteractionEnabled = true
        }
    }

    func testPreparedBoundaryCarriesRemainingTurnsInBothDirections() async throws {
        let reader = try await makeReader()
        reader.setAdjacentPages([1: pages(1, count: 6)])
        try await burst(reader, turns: Array(repeating: 1, count: 12))
        try assertPosition(reader, chapter: 1, page: 2)
        try await burst(reader, turns: [-1,-1,-1,-1])
        try assertPosition(reader, chapter: 0, page: 8)
    }

    func testScrollTapsMoveTwiceThenReverse() throws {
        let reader = MTSKReadScrollContainer()
        reader.view.frame = CGRect(x: 0, y: 0, width: 390, height: 600)
        reader.view.setNeedsLayout()
        reader.view.layoutIfNeeded()
        let slices = pages(0, count: 12).map { MTSKTextSlice(attributedString: $0.attributedString, sourceUTF16Range: $0.sourceUTF16Range) }
        reader.setChapters([.init(chapterIndex: 0, chapterTitle: "正文", slices: slices, heights: Array(repeating: 600, count: slices.count))])
        let table = reader.tableView
        table.layoutIfNeeded()
        let origin = table.contentOffset.y
        let distance = max(44, table.bounds.height - table.adjustedContentInset.top - table.adjustedContentInset.bottom - 44)
        reader.performTapAction(.next)
        reader.performTapAction(.next)
        XCTAssertEqual(table.contentOffset.y, origin + distance * 2, accuracy: 1)
        reader.performTapAction(.previous)
        XCTAssertEqual(table.contentOffset.y, origin + distance, accuracy: 1)
    }
}
