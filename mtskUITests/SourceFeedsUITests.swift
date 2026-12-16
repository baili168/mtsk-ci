import XCTest

@MainActor
final class SourceFeedsUITests: XCTestCase {
    func testLinkImportAndRebindOnlyOneMemberWithoutChangingItsSibling() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-source-feeds"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "feed-flow-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }
        func tap(_ element: XCUIElement, _ name: String) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                element.exists && element.isEnabled && element.isHittable
            }, object: nil)
            guard XCTWaiter.wait(for: [ready], timeout: 18) == .completed else {
                XCTFail("\(name): \(app.debugDescription)")
                return
            }
            element.tap()
        }
        func button(_ id: String) { tap(app.buttons[id].firstMatch, id) }
        func type(_ id: String, _ text: String) {
            let field = app.descendants(matching: .any)[id].firstMatch
            tap(field, id)
            field.typeText(text)
        }
        button("root.drawer.button")
        button("drawer.siteManager")
        button("source.import.button")
        type("source.urlimport.field", "https://feed.invalid/one")
        button("source.urlimport.confirm.button")
        XCTAssertTrue(app.staticTexts["source.import.preview.subscription"].waitForExistence(timeout: 15))
        button("source.import.confirmSelected.button")
        let first = app.cells["source.manager.row.订阅甲"].firstMatch
        let second = app.cells["source.manager.row.订阅乙"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        XCTAssertTrue(second.waitForExistence(timeout: 10))
        button("书源订阅")
        button("source.subscription.open")
        button("订阅甲")
        button("source.feed.edit")
        type("source.feed.address", "https://feed.invalid/two")
        let keyboardDone = app.buttons["source.feed.keyboardDone"].firstMatch
        if keyboardDone.exists && keyboardDone.isHittable {
            button("source.feed.keyboardDone")
        } else if app.keyboards.firstMatch.exists {
            app.textFields["source.feed.address"].firstMatch.typeText("\n")
        }
        button("source.feed.validate")
        button("source.feed.save")
        button("我的书源")
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(first.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "订阅甲")).firstMatch.exists)
        first.swipeLeft()
        button("更新")
        let apply = app.buttons["source.feed.apply"].firstMatch
        XCTAssertTrue(apply.waitForExistence(timeout: 20))
        if !apply.isHittable { app.swipeUp() }
        tap(apply, "apply single update")
        let done = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !apply.exists && app.staticTexts["source.feed.message"].firstMatch.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 15), .completed)
        button("source.feed.close")
        XCTAssertTrue(first.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "新版甲")).firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(second.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "订阅乙")).firstMatch.exists)
        button("source.manager.back.button")
        XCTAssertTrue(app.buttons["root.drawer.button"].waitForExistence(timeout: 10))
    }
}
