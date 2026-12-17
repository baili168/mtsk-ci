import XCTest

@MainActor
final class SourceFeedsUITests: XCTestCase {
    func testSourceRowSwipeExposesFiveActionsAtOneLevel() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-source-feeds"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "source-swipe-actions-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }

        func button(_ id: String) -> XCUIElement {
            let element = app.buttons[id].firstMatch
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                element.exists && element.isEnabled && element.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 18), .completed, "\(id): \(app.debugDescription)")
            return element
        }

        button("root.drawer.button").tap()
        button("drawer.siteManager").tap()
        button("source.import.button").tap()
        let field = app.textViews["source.urlimport.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 12), app.debugDescription)
        field.tap()
        field.typeText("https://feed.invalid/one")
        button("source.urlimport.confirm.button").tap()
        button("source.import.confirmSelected.button").tap()

        let row = app.cells["source.manager.row.订阅甲"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), app.debugDescription)
        row.swipeLeft()
        for title in ["更新", "分享", "管理", "删除"] {
            XCTAssertTrue(button(title).exists, "左滑应直接显示‘\(title)’，不再需要点‘更多’")
        }
        let pin = app.buttons.matching(NSPredicate(format: "label IN %@", ["置顶", "取消置顶"])).firstMatch
        XCTAssertTrue(pin.exists && pin.isHittable, "置顶及取消置顶应直接显示在同一层")
        // The header's own menu remains; only the row-level "更多" shortcut is removed.
        XCTAssertTrue(app.buttons["source.more.button"].exists)

        // The management action still opens the existing update-address sheet,
        // not the source detail or a rule editor.
        button("管理").tap()
        button("source.feed.close").tap()
        XCTAssertTrue(row.waitForExistence(timeout: 12), "Closing management must return to the same row")
        row.swipeLeft()
        let delete = button("删除")
        delete.tap()
        let confirmation = app.alerts.firstMatch
        XCTAssertTrue(confirmation.waitForExistence(timeout: 12), "Delete still requires explicit confirmation")
        confirmation.buttons["取消"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 12), "Cancelling must preserve the installed source")
    }

    func testBothTabsUseSameImportAndCancelKeepsSelectedTab() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "feed-tabs-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }
        func button(_ id: String) -> XCUIElement {
            let result = app.buttons[id].firstMatch
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                result.exists && result.isEnabled && result.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 15), .completed, id)
            return result
        }
        button("root.drawer.button").tap()
        button("drawer.siteManager").tap()
        let first = button("source.import.button")
        let title = first.label
        let target = first.frame
        for tab in ["我的书源", "书源订阅"] {
            if tab == "书源订阅" { button(tab).tap() }
            let entry = button("source.import.button")
            XCTAssertEqual(entry.label, title)
            XCTAssertEqual(entry.frame, target, "两个标签应保留相同的导入按钮位置和尺寸")
            let screenshot = XCTAttachment(screenshot: entry.screenshot())
            screenshot.name = "\(tab) 导入图标"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            entry.tap()
            XCTAssertTrue(app.textViews["source.urlimport.field"].firstMatch.waitForExistence(timeout: 10))
            button("source.import.cancel.button").tap()
            XCTAssertTrue(button(tab == "书源订阅" ? "source.feeds.add" : "source.import.empty.button").exists)
        }
        button("source.manager.back.button").tap()
        XCTAssertTrue(app.buttons["root.drawer.button"].firstMatch.waitForExistence(timeout: 12))
    }

    func testImportDisabledPreviewRenameAddMissingAndEnableOneMember() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-source-feeds"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "feed-name-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }
        func wait(_ condition: @escaping () -> Bool, _ reason: String) {
            let check = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in condition() }, object: nil)
            if XCTWaiter.wait(for: [check], timeout: 16) != .completed { XCTFail("\(reason): \(app.debugDescription)") }
        }
        func tap(_ id: String) {
            let element = app.buttons[id].firstMatch
            wait({ element.exists && element.isEnabled && element.isHittable }, id)
            element.tap()
        }
        tap("root.drawer.button")
        tap("drawer.siteManager")
        tap("source.import.button")
        let field = app.textViews["source.urlimport.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 12))
        field.tap()
        field.typeText("https://feed.invalid/mixed")
        tap("source.urlimport.confirm.button")
        let count = app.staticTexts["source.import.preview.disabledCount"].firstMatch
        wait({ count.exists && count.label.contains("1 个关闭") }, "导入预览应显示关闭数")
        let item = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "乙样例")).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 10), app.debugDescription)
        item.tap()
        wait({ count.label.contains("0 个关闭") }, "取消勾选应重算关闭数")
        tap("source.import.confirmSelected.button")
        XCTAssertTrue(app.cells["source.manager.row.甲样例"].firstMatch.waitForExistence(timeout: 15))
        tap("书源订阅")
        tap("source.subscription.open")
        tap("source.feed.name.edit")
        let input = app.textFields["source.feed.name.field"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("My Feed")
        let done = app.buttons["source.feed.keyboardDone"].firstMatch
        if done.exists && done.isHittable { tap("source.feed.keyboardDone") }
        tap("source.feed.name.save")
        let title = app.staticTexts["source.feed.name.title"].firstMatch
        wait({ title.exists && title.label == "My Feed" }, "保存订阅名")
        tap("source.feed.close")
        tap("source.subscription.open")
        wait({ title.exists && title.label == "My Feed" }, "重新进入名称不变")
        let more = app.buttons["source.feed.additions"].firstMatch
        if !more.exists || !more.isHittable { app.swipeUp() }
        tap("source.feed.additions")
        wait({ count.exists && count.label.contains("1 个关闭") }, "补源预览应保留发布方关闭设置")
        XCTAssertTrue(app.staticTexts["source.import.preview.summary"].firstMatch.label.contains("共 1 个书源"))
        tap("source.import.confirmSelected.button")
        tap("乙样例")
        let toggle = app.switches["source.feed.member.enabled"].firstMatch
        wait({ toggle.exists && toggle.value as? String == "0" }, "补充项应默认关闭")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        wait({ toggle.isEnabled && toggle.value as? String == "1" }, "手动开启只影响该成员")
        tap("source.feed.back")
        tap("source.feed.name.edit")
        tap("source.feed.name.reset")
        wait({ title.exists && title.label == "feed.invalid" }, "恢复多源订阅自动名")
    }

    func testSubscriptionSwitchDoesNotDisableSourcesAndSwipeCheckIsStillAvailable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-source-feeds"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "feed-switch-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }

        func ready(_ element: XCUIElement, _ name: String) -> XCUIElement {
            let predicate = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                element.exists && element.isEnabled && element.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [predicate], timeout: 18), .completed, name)
            return element
        }
        func button(_ id: String) { ready(app.buttons[id].firstMatch, id).tap() }
        let toggle = app.switches["source.subscription.enabled"].firstMatch
        func expectSwitch(_ value: String) {
            let predicate = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                toggle.exists && toggle.isEnabled && (toggle.value as? String) == value
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [predicate], timeout: 15), .completed, "订阅开关应为 \(value)")
        }

        button("root.drawer.button")
        button("drawer.siteManager")
        button("source.import.button")
        let field = ready(app.textViews["source.urlimport.field"].firstMatch, "书源链接")
        field.tap()
        field.typeText("https://feed.invalid/one")
        button("source.urlimport.confirm.button")
        button("source.import.confirmSelected.button")
        let installed = app.cells["source.manager.row.订阅甲"].firstMatch
        XCTAssertTrue(installed.waitForExistence(timeout: 15))
        button("书源订阅")
        expectSwitch("1")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        expectSwitch("0")
        XCTAssertFalse(app.buttons["source.feed.close"].exists, "切换不应打开订阅详情")

        button("source.subscription.open")
        button("订阅甲")
        XCTAssertTrue(app.buttons["source.feed.edit"].firstMatch.waitForExistence(timeout: 15))
        button("source.feed.back")
        button("source.feed.close")
        expectSwitch("0")
        let entry = ready(app.buttons["source.subscription.open"].firstMatch, "订阅行")
        let swipeAction = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "source.subscription.update", "检查")).firstMatch
        XCTAssertFalse(swipeAction.exists && swipeAction.isHittable)
        entry.swipeLeft()
        ready(swipeAction, "左滑检查").tap()
        let status = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "已是最新")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.buttons["source.feed.close"].exists, "检查应只刷新列表，不打开订阅详情")
        expectSwitch("0")
        button("我的书源")
        XCTAssertTrue(installed.waitForExistence(timeout: 15))
        for name in ["订阅甲", "订阅乙"] {
            let row = app.cells["source.manager.row.\(name)"].firstMatch
            let title = row.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 10))
            XCTAssertFalse(title.label.contains("禁用中"), "切换订阅不应停用已安装书源")
        }
        button("书源订阅")
        expectSwitch("0")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)).tap()
        expectSwitch("1")
    }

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
        XCTAssertTrue(app.descendants(matching: .any)["2 个书源"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons.matching(identifier: "source.subscription.open").count, 1)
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
        // Both feeds start unchecked. Pulling the empty filtered list must still
        // inspect the hidden subscriptions, without applying either set of rules.
        button("可更新")
        let empty = app.descendants(matching: .any)["source.feeds.noMatches"].firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 12), app.debugDescription)
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.46, dy: 0.43))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.46, dy: 0.91))
        start.press(forDuration: 0.12, thenDragTo: end)
        let match = app.buttons["source.subscription.open"].firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 18), app.debugDescription)
        XCTAssertTrue(empty.waitForNonExistence(timeout: 8))
        XCTAssertEqual(app.buttons.matching(identifier: "source.subscription.open").count, 1)
        XCTAssertFalse(app.buttons["source.feed.close"].exists, "下拉检查不能跳转到详情")
        button("全部")
        let latest = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "已是最新")).firstMatch
        XCTAssertTrue(latest.waitForExistence(timeout: 12), "原订阅乙也应完成检查")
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
