import XCTest
import UIKit
@testable import mtsk

final class ReaderZoneTapTests: XCTestCase {
    @MainActor
    func testOnlyReaderZoneTapIsAllowedToBegin() throws {
        // Exercise the real recognizer installed by each paged reading mode, not a test-only recognizer.
        for mode in [0, 1, 2, MTSKReadPageContainer.paperTurnPageType,
                     MTSKReadPageContainer.lightWipeTurnPageType, MTSKReadPageContainer.waterRippleTurnPageType] {
            let container = MTSKReadPageContainer.create(turnPageType: mode)
            container.loadViewIfNeeded()
            let taps = (container.view.gestureRecognizers ?? []).compactMap { $0 as? UITapGestureRecognizer }
            let zoneTap = try XCTUnwrap(taps.first { $0.delegate === container && container.gestureRecognizerShouldBegin($0) },
                                        "Reader tap missing or disabled for mode \(mode)")
            XCTAssertTrue(zoneTap.isEnabled, "Reader tap disabled for mode \(mode)")
            XCTAssertFalse(container.gestureRecognizerShouldBegin(UITapGestureRecognizer()),
                           "Unrelated taps must not be enabled in mode \(mode)")
        }
    }
}
