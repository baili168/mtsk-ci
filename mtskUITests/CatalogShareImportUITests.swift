import XCTest

@MainActor
final class CatalogShareImportUITests: XCTestCase {
    func testSharedXBSCanCancelAndConfirmOverFullScreenCatalog() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-reading-fixture",
                               "-ui-test-share-xbs-in-catalog", "-search_filterSourceT", "all",
                               "-search_filterResultT", "0", "-app.skin", "refined", "-app.theme", "builtin.refined"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "catalog-share-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }
        func tap(_ item: XCUIElement) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                item.exists && item.isHittable && item.isEnabled
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 25), .completed, item.description)
            item.tap()
        }
        tap(app.buttons["root.search.button"].firstMatch)
        let field = app.textFields["search.keyword.field"].firstMatch
        tap(field)
        field.typeText("C15\n")
        let result = app.buttons["search.result.C15 确定性测试书"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 25))
        result.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        let catalog = app.buttons["detail.catalog.button"].firstMatch
        XCTAssertTrue(catalog.waitForExistence(timeout: 25))
        let safe = app.windows.firstMatch.frame.insetBy(dx: 0, dy: 70)
        for _ in 0..<8 {
            if catalog.isHittable && safe.contains(CGPoint(x: catalog.frame.midX, y: catalog.frame.midY)) { break }
            app.swipeUp()
        }
        tap(catalog)
        let row = app.descendants(matching: .any)["chapter.row.1"].firstMatch
        let summary = app.staticTexts["source.import.preview.summary"].firstMatch
        // A simulator fixture supplies an encrypted local file to the normal URL handler on foregrounding.
        for attempt in 0..<3 {
            XCTAssertTrue(row.waitForExistence(timeout: 20))
            XCUIDevice.shared.press(.home)
            XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
            app.activate()
            XCTAssertTrue(summary.waitForExistence(timeout: 30), app.debugDescription)
            XCTAssertTrue(summary.label.contains(attempt < 2 ? "1 个新增" : "0 个新增"), summary.label)
            tap(app.buttons[attempt == 1 ? "source.import.confirmSelected.button" : "source.import.preview.cancel"].firstMatch)
            XCTAssertTrue(summary.waitForNonExistence(timeout: 20))
        }
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        tap(app.buttons["chapter.list.back.button"].firstMatch)
        XCTAssertTrue(row.waitForNonExistence(timeout: 15))
        XCTAssertTrue(app.buttons["detail.back.button"].firstMatch.waitForExistence(timeout: 15))
    }
}
