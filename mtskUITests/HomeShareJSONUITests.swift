import XCTest

@MainActor
final class HomeShareJSONUITests: XCTestCase {
    func testShareDoesNotReplaceManualImportDraft() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-home-share-json"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "draft-share-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }
        func tap(_ id: String) {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 20), id)
            button.tap()
        }
        tap("root.drawer.button")
        tap("drawer.siteManager")
        tap("source.import.button")
        let draft = app.textViews["source.urlimport.field"].firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        draft.tap()
        draft.typeText("keep-this-draft")
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        app.activate()
        tap("source.import.preview.cancel")
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        XCTAssertEqual(draft.value as? String, "keep-this-draft")
        tap("source.import.cancel.button")
        tap("source.manager.back.button")
        XCTAssertTrue(app.buttons["root.drawer.button"].waitForExistence(timeout: 10))
    }

    func testForegroundShareOnShelfCanCancelConfirmAndShareAgain() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-home-share-json"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "home-share-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }
        let home = app.buttons["root.drawer.button"].firstMatch
        let summary = app.staticTexts["source.import.preview.summary"].firstMatch
        for n in 0..<3 {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in home.exists && home.isHittable }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
            app.activate()
            XCTAssertTrue(summary.waitForExistence(timeout: 25), app.debugDescription)
            XCTAssertTrue(summary.label.contains(n < 2 ? "1 个新增" : "0 个新增"), summary.label)
            app.buttons[n == 1 ? "source.import.confirmSelected.button" : "source.import.preview.cancel"].firstMatch.tap()
            XCTAssertTrue(summary.waitForNonExistence(timeout: 15))
        }
        XCTAssertTrue(home.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["source.manager.back.button"].exists)
    }
}
