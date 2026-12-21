import XCTest

/// Exercises the nested full-screen reader from the real catalog on iOS 16.
/// The second chapter alone rejects access; every other chapter is local data.
@MainActor
final class ReaderIssueCatalogUITests: XCTestCase {
    private func tap(_ element: XCUIElement) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            element.exists && element.isEnabled && element.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 22), .completed, element.description)
        element.tap()
    }

    // The catalog that opened the reader remains installed underneath it on
    // iOS 16. Only accept a hittable control from the foreground presentation.
    private func tapInReaderCatalog(_ id: String, in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["catalog.segment.bookmarks"].firstMatch.waitForExistence(timeout: 12), app.debugDescription)
        let candidates = app.descendants(matching: .any).matching(identifier: id)
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            candidates.allElementsBoundByIndex.contains { $0.isEnabled && $0.isHittable }
        }, object: nil)
        guard XCTWaiter.wait(for: [ready], timeout: 12) == .completed,
              let control = candidates.allElementsBoundByIndex.first(where: { $0.isEnabled && $0.isHittable }) else {
            XCTFail("Missing foreground control \(id): \(app.debugDescription)")
            return
        }
        control.tap()
    }

    private func openBlockedReader(_ extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-reading-fixture",
                               "-ui-test-reader-blocked-body",
                               "-search_filterSourceT", "all", "-search_filterResultT", "0",
                               "-app.skin", "refined", "-app.theme", "builtin.refined"] + extra
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "blocked-reader-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        tap(app.buttons["root.search.button"].firstMatch)
        let field = app.textFields["search.keyword.field"].firstMatch
        tap(field)
        field.typeText("C15\n")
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
        let message = app.staticTexts["reader.error.message"].firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 25), app.debugDescription)
        XCTAssertTrue(message.label.contains("需要阅读令牌"), message.label)
        return app
    }

    func testAllSevenActionsAfterBlockedBodyWithOnlyAChapterSeed() {
        let app = openBlockedReader(["-ui-test-reader-single-seed"])
        defer { app.terminate() }
        let issue = app.staticTexts["reader.error.message"].firstMatch
        tap(app.buttons["reader.error.retry"].firstMatch)
        let retried = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "重试后仍需要阅读令牌")).firstMatch
        XCTAssertTrue(retried.waitForExistence(timeout: 12), app.debugDescription)

        tap(app.buttons["reader.error.switch_source"].firstMatch)
        tap(app.buttons["reader.panel.close"].firstMatch)
        XCTAssertTrue(issue.waitForExistence(timeout: 8))

        tap(app.buttons["打开登录"].firstMatch)
        let close = app.buttons["source.login.close"].firstMatch
        XCTAssertTrue(app.buttons["清除登录状态"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        tap(close)
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))

        tap(app.buttons["打开目录"].firstMatch)
        let last = app.descendants(matching: .any)["chapter.row.2"].firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(issue.waitForNonExistence(timeout: 8))
        tapInReaderCatalog("chapter.list.back.button", in: app)
        XCTAssertTrue(retried.waitForExistence(timeout: 8))

        tap(app.buttons["重试目录"].firstMatch)
        let feedback = app.staticTexts["reader.catalog.feedback"].firstMatch
        XCTAssertTrue(feedback.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(feedback.label.contains("目录已刷新"), feedback.label)
        XCTAssertTrue(last.exists)
        tapInReaderCatalog("chapter.list.back.button", in: app)
        XCTAssertTrue(retried.waitForExistence(timeout: 8))

        tap(app.buttons["复制诊断"].firstMatch)
        XCTAssertTrue(app.staticTexts["已复制诊断"].firstMatch.waitForExistence(timeout: 5))
        tap(app.buttons["reader.error.back"].firstMatch)
        XCTAssertTrue(issue.waitForNonExistence(timeout: 10))
        XCTAssertTrue(last.waitForExistence(timeout: 12))
    }

    func testNoLoginEntryExplainsFailureAndLoadedCatalogAllowsAnotherChapter() {
        let app = openBlockedReader(["-ui-test-reader-no-login"])
        defer { app.terminate() }
        tap(app.buttons["打开登录"].firstMatch)
        XCTAssertTrue(app.staticTexts["当前书源没有可用的登录入口"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        tap(app.buttons["source.login.close"].firstMatch)
        tap(app.buttons["打开目录"].firstMatch)
        tapInReaderCatalog("chapter.row.1", in: app)
        let feedback = app.staticTexts["reader.catalog.feedback"].firstMatch
        XCTAssertTrue(feedback.waitForExistence(timeout: 15))
        XCTAssertTrue(feedback.label.contains("需要阅读令牌"), feedback.label)
        tapInReaderCatalog("chapter.row.0", in: app)
        let canvas = app.descendants(matching: .any)["reader.canvas.left"].firstMatch
        let opened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            canvas.exists && (canvas.label + (canvas.value as? String ?? "")).contains("C15 第一章正文")
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [opened], timeout: 30), .completed, app.debugDescription)
        XCTAssertFalse(app.buttons["reader.error.back"].exists)
    }
}
