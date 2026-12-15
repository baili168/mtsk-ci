import XCTest

@MainActor
final class AboutDiagnosticsUITests: XCTestCase {
    private func openDrawerItem(_ item: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-reading-fixture"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "about-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        let drawer = app.buttons["root.drawer.button"].firstMatch
        XCTAssertTrue(drawer.waitForExistence(timeout: 30))
        drawer.tap()
        let destination = app.buttons["drawer.\(item)"].firstMatch
        XCTAssertTrue(destination.waitForExistence(timeout: 15))
        destination.tap()
        return app
    }

    func testAboutContainsVersionAndOnlyThreeLegalActions() {
        let app = openDrawerItem("about")
        defer { app.terminate() }
        let list = app.descendants(matching: .any)["about.list"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["about.version"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(list.buttons.allElementsBoundByIndex.map(\.identifier), ["about.privacy", "about.terms", "about.disclaimer"])
        let disclaimer = list.buttons["about.disclaimer"].firstMatch
        disclaimer.tap()
        let done = app.buttons["about.disclaimer.done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
        XCTAssertTrue(disclaimer.waitForExistence(timeout: 10))
    }

    func testSettingsCanPreviewAndCancelWithoutSharing() {
        let app = openDrawerItem("settings")
        defer { app.terminate() }
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 20))
        let export = app.buttons["settings.diagnostics.export"].firstMatch
        for _ in 0..<6 {
            if export.exists && export.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(export.waitForExistence(timeout: 10))
        for _ in 0..<2 {
            export.tap()
            let cancel = app.buttons["diagnostics.cancel"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 25))
            XCTAssertTrue(app.buttons["diagnostics.confirm"].firstMatch.exists)
            cancel.tap()
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                export.exists && export.isHittable && export.isEnabled && !cancel.exists
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed)
        }
    }
}
