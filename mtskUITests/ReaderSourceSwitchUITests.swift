import XCTest

@MainActor
final class ReaderSourceSwitchUITests: XCTestCase {
    func testSwitchKeepsSecondChapterWhenNewCatalogAddsPreface() {
        let app = openSecondChapterAndSwitch(missing: false)
        defer { app.terminate() }
        waitForBody("C15 新书源第二章正文", in: app)
        XCTAssertFalse(app.buttons["sourceswitch.candidate.c15-reading-flow-candidate"].firstMatch.exists)
    }

    func testMissingChapterLeavesCurrentBodyAvailable() {
        let app = openSecondChapterAndSwitch(missing: true)
        defer { app.terminate() }
        let failure = app.staticTexts["reader.sourceSwitch.failure"].firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 40))
        XCTAssertTrue(failure.label.contains("已保留原书源和进度"), failure.label)
        tap(app.buttons["reader.panel.close"].firstMatch)
        waitForBody("C15 第二章正文", in: app)
    }

    private func tap(_ item: XCUIElement) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            item.exists && item.isEnabled && item.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 25), .completed, item.description)
        item.tap()
    }

    private func waitForBody(_ text: String, in app: XCUIApplication) {
        let canvas = app.descendants(matching: .any)["reader.canvas.left"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            canvas.exists && (canvas.label + (canvas.value as? String ?? "")).contains(text)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 40), .completed, text)
    }

    private func openSecondChapterAndSwitch(missing: Bool) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-reading-fixture",
                               "-ui-test-reading-source-candidate", "-ui-test-switch-reordered",
                               "-reader.tapZones", "2,2,3,2,1,3,3,3,3", "-bookshelf.openAnimation", "NO",
                               "-search_filterSourceT", "all", "-search_filterResultT", "0",
                               "-app.skin", "refined", "-app.theme", "builtin.refined"]
        if missing { app.launchArguments.append("-ui-test-switch-missing") }
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "switch-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        tap(app.buttons["root.search.button"].firstMatch)
        let field = app.textFields["search.keyword.field"].firstMatch
        tap(field)
        field.typeText("C15\n")
        // The center of a merged search row can hit the source picker.
        let result = app.buttons["search.result.C15 确定性测试书"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 25))
        result.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.50)).tap()
        XCTAssertTrue(app.buttons["detail.back.button"].firstMatch.waitForExistence(timeout: 25))
        let catalog = app.buttons["detail.catalog.button"].firstMatch
        let safe = app.windows.firstMatch.frame.insetBy(dx: 0, dy: 70)
        for _ in 0..<8 {
            if catalog.isHittable && safe.contains(CGPoint(x: catalog.frame.midX, y: catalog.frame.midY)) { break }
            app.swipeUp()
        }
        tap(catalog)
        tap(app.descendants(matching: .any)["chapter.row.1"].firstMatch)
        waitForBody("C15 第二章正文", in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        // The detail catalog remains in the navigation tree under the reader, so do not query by
        // the shared visible title "换源"; it can match the covered detail-page button first.
        tap(app.buttons["reader.sourceSwitch.button"].firstMatch)
        tap(app.buttons["sourceswitch.candidate.c15-reading-flow-candidate"].firstMatch)
        return app
    }
}
