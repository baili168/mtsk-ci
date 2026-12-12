import XCTest
@testable import mtsk

/// ReaderPageTurnPolicy: release semantics for finger-following turns.
/// Thresholds mirror the legacy swipe behavior; only the decision table is new.
final class ReaderPageTurnPolicyTests: XCTestCase {
    func testRapidTapsSkipTheCurlAnimation() {
        XCTAssertTrue(ReaderPageTurnPolicy.shouldAnimateTap(now: 100, lastTap: nil))
        XCTAssertTrue(ReaderPageTurnPolicy.shouldAnimateTap(now: 100.5, lastTap: 100))
        XCTAssertFalse(ReaderPageTurnPolicy.shouldAnimateTap(now: 100.1, lastTap: 100))
        XCTAssertFalse(ReaderPageTurnPolicy.shouldAnimateTap(now: 100.34, lastTap: 100))
        XCTAssertTrue(ReaderPageTurnPolicy.shouldAnimateTap(now: 100.36, lastTap: 100))
    }

    func testThresholdScalesWithWidth() {
        XCTAssertEqual(ReaderPageTurnPolicy.commitThreshold(containerWidth: 375), 187.5, accuracy: 0.001)
        XCTAssertEqual(ReaderPageTurnPolicy.commitThreshold(containerWidth: 200), 100, accuracy: 0.001)
        XCTAssertEqual(ReaderPageTurnPolicy.commitThreshold(containerWidth: 0), 24, accuracy: 0.001)
    }

    func testPastThresholdCommitsWhenCandidateExists() {
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -200, predictedEndTranslation: -200, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .commitForward
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: 200, predictedEndTranslation: 200, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .commitBackward
        )
    }

    func testPastThresholdFallsBackWithoutCandidate() {
        // Chapter edge: never swallow the swipe, the legacy path (chapter
        // load, indicator) still owns it.
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -200, predictedEndTranslation: -200, containerWidth: 375,
                hasForwardCandidate: false, hasBackwardCandidate: true
            ),
            .legacyForward
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: 200, predictedEndTranslation: 200, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: false
            ),
            .legacyBackward
        )
    }

    func testShortDragCancels() {
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -10, predictedEndTranslation: -12, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .cancel
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -100, predictedEndTranslation: -100, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .cancel
        )
    }

    func testFlingDoesNotBypassThresholdWhenUnderHalfway() {
        // 用户需求：过一半才翻页，不到就弹回来。滑动不到一半时即使有甩动预测速度也必须弹回取消。
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: -20, predictedEndTranslation: -250, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .cancel
        )
        XCTAssertEqual(
            ReaderPageTurnPolicy.decide(
                translation: 20, predictedEndTranslation: 250, containerWidth: 375,
                hasForwardCandidate: true, hasBackwardCandidate: true
            ),
            .cancel
        )
    }

    func testPreviewTracksFingerWithCandidate() {
        XCTAssertEqual(
            ReaderPageTurnPolicy.dragPreviewOffset(translation: -150, hasCandidateInDragDirection: true),
            -150,
            accuracy: 0.001
        )
    }

    func testPreviewRubberBandsWithoutCandidate() {
        let small = ReaderPageTurnPolicy.dragPreviewOffset(translation: -40, hasCandidateInDragDirection: false)
        XCTAssertEqual(small, -10, accuracy: 0.001)
        let capped = ReaderPageTurnPolicy.dragPreviewOffset(translation: -1000, hasCandidateInDragDirection: false)
        XCTAssertEqual(capped, -48, accuracy: 0.001)
        let positive = ReaderPageTurnPolicy.dragPreviewOffset(translation: 40, hasCandidateInDragDirection: false)
        XCTAssertEqual(positive, 10, accuracy: 0.001)
    }

    func testVerticalDominantDragIsNeverATurn() {
        // PR1: dx=40 alone would cross the 375pt threshold (30), but dy=200
        // locks the whole gesture as vertical: preview and release agree.
        XCTAssertTrue(ReaderPageTurnPolicy.isVerticalDominant(width: 40, height: 200))
        XCTAssertTrue(ReaderPageTurnPolicy.isVerticalDominant(width: -40, height: 200))
        XCTAssertTrue(
            ReaderPageTurnPolicy.isVerticalDominant(
                translation: CGSize(width: 40, height: 200)
            )
        )
    }

    func testHorizontalDragIsNotVertical() {
        XCTAssertFalse(ReaderPageTurnPolicy.isVerticalDominant(width: -120, height: 20))
        XCTAssertFalse(ReaderPageTurnPolicy.isVerticalDominant(width: 120, height: -20))
        XCTAssertFalse(ReaderPageTurnPolicy.isVerticalDominant(width: 0, height: 0))
        XCTAssertFalse(ReaderPageTurnPolicy.isVerticalDominant(width: 5, height: 5))
    }

    func testStaleAppearAfterMoveToLastPageIsSuppressed() {
        // PR1 regression: backward chapter switch. The transient page-0 view
        // (rendered while selectedPageID was nil) outlives moveToLastPage;
        // its late appear must not yank the selection back to page 0.
        XCTAssertFalse(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch5", pageIndex: 0),
                selectedPageID: ReaderPageID(chapterID: "ch5", pageIndex: 14),
                currentChapterID: "ch5",
                currentPageIndex: 14
            )
        )
    }

    func testAppearDeliversForCurrentlyActivePage() {
        // Initial appear before pagination settles: no selection yet, page 0
        // is current.
        XCTAssertTrue(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch5", pageIndex: 0),
                selectedPageID: nil,
                currentChapterID: "ch5",
                currentPageIndex: 0
            )
        )
        // The selected page's own appear after a committed turn.
        XCTAssertTrue(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch5", pageIndex: 14),
                selectedPageID: ReaderPageID(chapterID: "ch5", pageIndex: 14),
                currentChapterID: "ch5",
                currentPageIndex: 14
            )
        )
    }

    func testAppearSuppressedForSupersededTurn() {
        // Two fast turns: the first target's late appear must not win over
        // the second committed selection.
        XCTAssertFalse(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch5", pageIndex: 3),
                selectedPageID: ReaderPageID(chapterID: "ch5", pageIndex: 4),
                currentChapterID: "ch5",
                currentPageIndex: 4
            )
        )
        // Appear from another chapter's view while unselected.
        XCTAssertFalse(
            ReaderPageTurnPolicy.shouldDeliverPageAppear(
                appearingPageID: ReaderPageID(chapterID: "ch6", pageIndex: 0),
                selectedPageID: nil,
                currentChapterID: "ch5",
                currentPageIndex: 0
            )
        )
    }
}
