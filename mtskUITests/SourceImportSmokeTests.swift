import XCTest

final class SourceImportSmokeTests: XCTestCase {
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
        let field = app.descendants(matching: .any)["source.urlimport.field"].firstMatch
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
