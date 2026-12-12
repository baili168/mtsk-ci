import Foundation

/// Finger-following page-turn decisions (pure, unit-tested).
///
/// The view owns the pixels (drag offset, animation); this policy owns the
/// release semantics: commit threshold, fling prediction, and what happens
/// when no neighbor page is rendered yet.
enum ReaderPageTurnPolicy {
    enum ReleaseOutcome: Equatable {
        /// A neighbor page is rendered: animate it in from the drag offset.
        case commitForward
        case commitBackward
        /// No neighbor rendered (chapter edge, pagination pending): fall back
        /// to the legacy turn path (sync-ensure, indicator, chapter load).
        /// Never silently swallows a chapter-crossing swipe.
        case legacyForward
        case legacyBackward
        /// Snap the dragged content back; touch nothing else.
        case cancel
    }

    /// Matches the tap detector: below this the gesture is still a tap.
    static let tapSlop: CGFloat = 10
    /// Above this ratio the gesture is vertical-dominant and must never
    /// become a page turn on release. The view locks this for the whole
    /// gesture; previews and release share the same verdict.
    static let directionLockRatio: CGFloat = 1.5
    /// Commit distance; enforces turning page only when dragged past halfway (50%).
    static func commitThreshold(containerWidth: CGFloat) -> CGFloat {
        max(24, max(containerWidth, 1) * 0.5)
    }
    /// Overscroll rubber-banding when nothing can turn that way.
    static let resistanceFactor: CGFloat = 0.25
    static let resistanceCap: CGFloat = 48
    /// Consecutive taps closer than this skip the page-curl animation so a fast
    /// reader is not stuck behind several overlapping 0.35s transitions. Slow
    /// taps keep the animation.
    static let rapidTapInterval: TimeInterval = 0.35

    static func shouldAnimateTap(now: TimeInterval, lastTap: TimeInterval?) -> Bool {
        guard let lastTap else { return true }
        return now - lastTap >= rapidTapInterval
    }

    /// Vertical-dominant drags are never page turns, even if the horizontal
    /// component alone would cross the commit threshold (e.g. dx=40, dy=200).
    static func isVerticalDominant(width: CGFloat, height: CGFloat) -> Bool {
        let ax = abs(width)
        let ay = abs(height)
        guard max(ax, ay) > tapSlop else { return false }
        return ay > ax * directionLockRatio
    }

    static func isVerticalDominant(translation: CGSize) -> Bool {
        isVerticalDominant(width: translation.width, height: translation.height)
    }

    static func decide(
        translation: CGFloat,
        predictedEndTranslation: CGFloat,
        containerWidth: CGFloat,
        hasForwardCandidate: Bool,
        hasBackwardCandidate: Bool
    ) -> ReleaseOutcome {
        let threshold = commitThreshold(containerWidth: containerWidth)
        if translation <= -threshold {
            return hasForwardCandidate ? .commitForward : .legacyForward
        }
        if translation >= threshold {
            return hasBackwardCandidate ? .commitBackward : .legacyBackward
        }
        return .cancel
    }

    /// Late-delivered page-appear callbacks must never move the visible
    /// selection. Appear closures capture their descriptor by value, so a
    /// transient view (e.g. page 0 rendered while selectedPageID was nil)
    /// can outlive the state that made it active (e.g. moveToLastPage after
    /// a backward chapter switch). Re-validate against live state at
    /// delivery time instead of trusting the captured flag.
    static func shouldDeliverPageAppear(
        appearingPageID: ReaderPageID,
        selectedPageID: ReaderPageID?,
        currentChapterID: String,
        currentPageIndex: Int
    ) -> Bool {
        if let selectedPageID {
            return appearingPageID == selectedPageID
        }
        return appearingPageID.chapterID == currentChapterID
            && appearingPageID.pageIndex == currentPageIndex
    }

    /// Visual offset while dragging. Real candidates track the finger 1:1;
    /// missing neighbors get rubber-banded feedback instead of a dead stop.
    static func dragPreviewOffset(
        translation: CGFloat,
        hasCandidateInDragDirection: Bool
    ) -> CGFloat {
        guard !hasCandidateInDragDirection else { return translation }
        let capped = min(abs(translation), resistanceCap / resistanceFactor)
        return (translation >= 0 ? 1 : -1) * capped * resistanceFactor
    }
}
