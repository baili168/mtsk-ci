import XCTest

@MainActor
final class SourceDetailNavigationUITests: XCTestCase {
    func testReturnToSourceListByButtonAndEdgeSwipeThenReopen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-reading-fixture",
                               "-ui-test-search-multi-source-finish"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "source-navigation-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }

        func ready(_ element: XCUIElement, _ name: String) {
            let displayed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                element.exists && element.isHittable && element.isEnabled
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [displayed], timeout: 20), .completed, name)
        }
        func tap(_ name: String) {
            let button = app.buttons[name].firstMatch
            ready(button, name)
            button.tap()
        }
        tap("root.drawer.button")
        tap("drawer.siteManager")
        let manager = app.buttons["source.manager.back.button"].firstMatch
        let back = app.buttons["source.detail.back.button"].firstMatch
        let debugger = app.buttons["source.detail.debugger"].firstMatch
        for (index, alias) in ["c15-reading-flow", "c15-multi-search-1", "c15-reading-flow"].enumerated() {
            let row = app.cells["source.manager.row.\(alias)"].firstMatch
            ready(row, alias)
            // Stay clear of the enable switch at the trailing edge.
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.5)).tap()
            ready(back, "Return control must be available inside the detail")
            ready(debugger, "Source detail must finish loading")
            if index == 1 {
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.025, dy: 0.55))
                let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.55))
                from.press(forDuration: 0.1, thenDragTo: to)
            } else {
                back.tap()
            }
            ready(manager, "Manager must be interactive after closing detail")
            ready(row, "Previously selected source remains accessible")
            XCTAssertFalse(back.exists)
        }
        manager.tap()
        ready(app.buttons["root.drawer.button"].firstMatch, "Return to shelf")
        XCTAssertEqual(app.state, .runningForeground)
    }
}
