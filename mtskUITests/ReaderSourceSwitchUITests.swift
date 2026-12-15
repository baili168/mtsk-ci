import XCTest

@MainActor
final class ReaderSourceSwitchUITests: XCTestCase {
    func testSwitchKeepsSecondChapterWhenNewCatalogAddsPreface() {
        let app = openSecondChapterAndSwitch(missing: false)
        defer { app.terminate() }
        waitForSwitchedBody("C15 新书源第二章正文", in: app)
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

    private func waitForSwitchedBody(_ text: String, in app: XCUIApplication) {
        let canvas = app.descendants(matching: .any)["reader.canvas.left"].firstMatch
        let failure = app.staticTexts["reader.sourceSwitch.failure"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let body = canvas.label + (canvas.value as? String ?? "")
            return body.contains(text) || failure.exists
        }, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: 40)
        if failure.exists {
            XCTFail("Source switch rejected the candidate: \(failure.label)")
            return
        }
        guard result == .completed else {
            let visibleText = app.staticTexts.allElementsBoundByIndex
                .map { $0.label }
                .filter { !$0.isEmpty }
                .joined(separator: " | ")
            XCTFail("Switched chapter body did not appear. Visible text: \(visibleText)")
            return
        }
        let body = canvas.label + (canvas.value as? String ?? "")
        XCTAssertTrue(body.contains(text), text)
    }

    private func tapReaderSourceSwitch(in app: XCUIApplication) {
        let button = app.buttons["reader.sourceSwitch.button"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 25))
        XCTAssertTrue(button.isEnabled)

        let window = app.windows.firstMatch
        let bounds = window.frame
        let accessibilityFrame = button.frame
        print("reader.sourceSwitch.button AX frame=\(accessibilityFrame), window=\(bounds)")

        // Like reader.back.button in SearchDetailFlowSmokeTests, iOS 16.2 can
        // retain a hidden toolbar's stale AX activation frame after a full-screen
        // reader is revealed. The test fixture pins iPhone 14 portrait and the
        // fourth ink toolbar item is visibly centered at this bottom-bar point.
        XCTAssertEqual(bounds.size, CGSize(width: 390, height: 844))
        window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 337, dy: 782))
            .tap()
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
        tapReaderSourceSwitch(in: app)
        tap(app.buttons["sourceswitch.candidate.c15-reading-flow-candidate"].firstMatch)
        return app
    }
}
