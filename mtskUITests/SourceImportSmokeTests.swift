import XCTest

final class SourceImportSmokeTests: XCTestCase {
    @MainActor
    func testCancelSlowBatchAndReturnWithoutWaitingForNetwork() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-slow-source"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "batch-cancel-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }
        func tap(_ id: String) {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 12), id)
            button.tap()
        }
        tap("root.drawer.button")
        tap("drawer.siteManager")
        tap("source.import.button")
        let editor = app.textViews["source.urlimport.field"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        editor.typeText("https://slow.invalid/1\nhttps://slow.invalid/2")
        tap("source.urlimport.confirm.button")
        XCTAssertTrue(app.staticTexts["source.import.progress"].waitForExistence(timeout: 8))
        tap("source.import.cancel.button")
        XCTAssertTrue(editor.waitForNonExistence(timeout: 5))
        tap("source.manager.back.button")
        tap("root.drawer.button")
        tap("drawer.siteManager")
        tap("source.import.button")
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertTrue(editor.isEnabled)
        XCTAssertFalse(app.staticTexts["source.import.progress"].exists)
        XCTAssertFalse(app.staticTexts["source.import.error"].exists)

        if app.buttons["source.urlimport.clear.button"].exists { tap("source.urlimport.clear.button") }
        editor.tap()
        editor.typeText("https://preview.invalid/1\nhttps://preview.invalid/2")
        tap("source.urlimport.confirm.button")
        tap("source.import.preview.cancel")
        XCTAssertTrue(app.buttons["source.import.preview.cancel"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["source.import.empty.button"].waitForExistence(timeout: 5))
        tap("source.manager.back.button")
        XCTAssertTrue(app.buttons["root.drawer.button"].waitForExistence(timeout: 8))
    }

    @MainActor
    func testSiteImportFromHeaderAndEmptyState() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "mtsk-source-import-\(UUID().uuidString).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }

        func tapButton(_ identifier: String) {
            let button = app.buttons[identifier].firstMatch
            let ready = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in button.exists && button.isHittable && button.isEnabled },
                object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 8), .completed, identifier)
            button.tap()
        }

        tapButton("root.drawer.button")
        tapButton("drawer.siteManager")
        tapButton("source.import.button")
        let fileButton = app.buttons["source.import.file.button"]
        XCTAssertTrue(fileButton.waitForExistence(timeout: 5))
        XCTAssertTrue(fileButton.isEnabled)
        tapButton("source.import.scan.button")
        XCTAssertTrue(app.buttons["source.qr.photo"].waitForExistence(timeout: 8))
        tapButton("source.qr.cancel")
        tapButton("source.import.cancel.button")

        tapButton("source.import.empty.button")
        let field = app.textViews["source.urlimport.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("invalid") // No HTTP request: exercise the URL validation error inside the sheet.
        tapButton("source.urlimport.confirm.button")
        let error = app.staticTexts["source.import.error"]
        XCTAssertTrue(error.waitForExistence(timeout: 5))
        XCTAssertTrue(error.label.contains("http"))
        tapButton("source.import.cancel.button")
        tapButton("source.import.button")
        XCTAssertTrue(fileButton.waitForExistence(timeout: 5))
        XCTAssertFalse(error.exists)
        XCTAssertEqual(app.state, .runningForeground)
    }
}
