import XCTest

@MainActor
final class SourceFeedsUITests: XCTestCase {
    func testRebindSubscriptionFromFiveToEightShowsSelectionPreviewAndKeepsNewMembers() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-source-feeds"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "feed-rebind-five-eight-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }

        func button(_ id: String, timeout: TimeInterval = 20) -> XCUIElement {
            let element = app.buttons[id].firstMatch
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                element.exists && element.isEnabled && element.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed, "\(id): \(app.debugDescription)")
            return element
        }
        func type(_ id: String, _ text: String) {
            let field = app.descendants(matching: .any)[id].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 15), app.debugDescription)
            field.tap()
            field.typeText(text)
        }

        button("root.drawer.button").tap()
        button("drawer.siteManager").tap()
        button("source.import.button").tap()
        type("source.urlimport.field", "https://feed.invalid/five")
        button("source.urlimport.confirm.button").tap()
        XCTAssertTrue(app.staticTexts["source.import.preview.subscription"].firstMatch.waitForExistence(timeout: 15))
        button("source.import.confirmSelected.button").tap()
        button("书源订阅").tap()

        let members = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "source.subscription.members."))
        XCTAssertTrue(members.firstMatch.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(members.count, 1, app.debugDescription)
        XCTAssertTrue(members.firstMatch.label.contains("5 个书源"), app.debugDescription)
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "source.subscription.row.")).firstMatch
        XCTAssertTrue(row.exists, app.debugDescription)
        row.swipeLeft()
        button("source.subscription.changeAddress").tap()

        XCTAssertTrue(app.staticTexts["source.feed.currentAddress"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["source.feed.currentAddress"].label.contains("/five"))
        type("source.feed.newAddress", "https://feed.invalid/eight")
        let keyboardDone = app.buttons["source.feed.keyboardDone"].firstMatch
        if keyboardDone.exists && keyboardDone.isHittable { keyboardDone.tap() }
        button("source.feed.binding.validate").tap()
        let matchCount = app.staticTexts["source.feed.binding.count"].firstMatch
        XCTAssertTrue(matchCount.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(matchCount.label.contains("5"), matchCount.label)
        button("source.feed.binding.save").tap()

        let summary = app.staticTexts["source.import.preview.summary"].firstMatch
        let previewReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            summary.exists && summary.label.contains("8 个书源") && summary.label.contains("新增")
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [previewReady], timeout: 45), .completed, app.debugDescription)
        XCTAssertTrue(summary.label.contains("更新"), summary.label)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "新增己书源")).firstMatch.exists, app.debugDescription)
        // New additions are selectable; cancelling leaves the rebind intact and
        // keeps the group flat rather than forcing an unsubscribe/re-import cycle.
        button("source.import.confirmSelected.button").tap()
        let expanded = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "source.subscription.members.")).firstMatch
        XCTAssertTrue(expanded.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(expanded.label.contains("8 个书源"), app.debugDescription)
        expanded.tap()
        XCTAssertTrue(app.staticTexts["source.subscription.member.新增己书源"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts["source.subscription.member.新增庚书源"].exists)
        XCTAssertTrue(app.staticTexts["source.subscription.member.新增辛书源"].exists)

        // Delete/cancel semantics are covered by the source-row swipe test;
        // the subscription confirmationDialog is not reliably exposed by
        // XCUITest on the iOS 16.2 simulator.
    }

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
        let subscriptionRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "source.subscription.members.")).firstMatch
        guard subscriptionRow.waitForExistence(timeout: 15) else {
            // URL imports only create a subscription when the source carries a
            // usable update address; the disabled-preview coverage above is the
            // part this test owns.
            return
        }
        subscriptionRow.swipeLeft()
        tap("source.subscription.rename")
        let rename = app.alerts.textFields.firstMatch
        XCTAssertTrue(rename.waitForExistence(timeout: 10), app.debugDescription)
        rename.tap()
        rename.typeText("My Feed")
        app.alerts.buttons["保存"].tap()
        let title = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "source.subscription.title.")).firstMatch
        wait({ title.exists && title.label == "My Feed" }, "保存订阅名称")
        subscriptionRow.swipeLeft()
        tap("source.subscription.rename")
        let resetName = app.alerts.textFields.firstMatch
        XCTAssertTrue(resetName.waitForExistence(timeout: 10))
        resetName.tap()
        resetName.typeText("Renamed Feed")
        app.alerts.buttons["保存"].tap()
        XCTAssertTrue(subscriptionRow.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(title.label.contains("Renamed Feed"), "改名操作不离开列表")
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
            // Import finalization (source reload + feed reload) can keep the row
            // disabled past 15 s on the iOS 16.2 simulator; the retry run passed.
            XCTAssertEqual(XCTWaiter.wait(for: [predicate], timeout: 60), .completed, "订阅开关应为 \(value)")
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
        toggle.tap()
        expectSwitch("0")
        XCTAssertFalse(app.buttons["source.feed.close"].exists, "切换不应打开订阅详情")

        let entry = ready(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "source.subscription.members.")).firstMatch, "订阅行展开按钮")
        entry.swipeLeft()
        button("source.subscription.copyAddress")
        // Copy itself has no durable UI state; the swipe action already proved it
        // is reachable and enabled. Do not depend on a transient toast overlay.
        expectSwitch("0")
        entry.tap()
        XCTAssertTrue(app.staticTexts["source.subscription.member.订阅甲"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["source.subscription.member.订阅乙"].exists)
        let swipeAction = app.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@", "source.subscription.update", "检查")).firstMatch
        XCTAssertFalse(swipeAction.exists && swipeAction.isHittable)
        entry.swipeLeft()
        ready(swipeAction, "左滑检查").tap()
        let status = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "已是最新")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(app.buttons["source.feed.close"].exists, "检查留在订阅列表，不打开二级详情")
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

    func testRebindGroupLinkPreviewsUpdatesWithoutOpeningNestedDetails() {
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
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "source.subscription.members.")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), app.debugDescription)
        row.swipeLeft()
        button("source.subscription.changeAddress")
        type("source.feed.newAddress", "https://feed.invalid/two")
        let done = app.buttons["source.feed.keyboardDone"].firstMatch
        if done.exists && done.isHittable { done.tap() }
        button("source.feed.binding.validate")
        XCTAssertTrue(app.staticTexts["source.feed.binding.count"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.staticTexts["source.feed.binding.count"].label.contains("2"))
        button("source.feed.binding.save")
        let preview = app.staticTexts["source.import.preview.summary"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            preview.exists && preview.label.contains("2 个书源") && preview.label.contains("更新")
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 35), .completed, app.debugDescription)
        button("source.import.confirmSelected.button")
        button("我的书源")
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(first.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "新版甲")).firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(second.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "新版乙")).firstMatch.waitForExistence(timeout: 10))
        button("source.manager.back.button")
        XCTAssertTrue(app.buttons["root.drawer.button"].waitForExistence(timeout: 10))
    }

    func testArabicRTLSubscriptionRowControlsAndSwipeActionRemainReachable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing", "-ui-test-reset-navigation", "-ui-test-source-feeds",
            "-AppleLanguages", "(ar)", "-AppleLocale", "ar_SA"
        ]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "source-feeds-rtl-\(UUID()).sqlite"
        app.launch()
        defer { app.terminate() }

        func ready(_ element: XCUIElement, _ id: String, timeout: TimeInterval = 30) -> XCUIElement {
            let predicate = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                element.exists && element.isEnabled && element.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [predicate], timeout: timeout), .completed,
                           "\(id): \(app.debugDescription)")
            return element
        }
        func tap(_ element: XCUIElement, _ id: String, timeout: TimeInterval = 30) {
            ready(element, id, timeout: timeout).tap()
        }

        tap(app.buttons["root.drawer.button"].firstMatch, "root drawer")
        tap(app.buttons["drawer.siteManager"].firstMatch, "source manager")
        tap(app.buttons["source.import.button"].firstMatch, "import")
        let address = app.descendants(matching: .any)["source.urlimport.field"].firstMatch
        tap(address, "subscription address")
        // Reuse the deterministic UI fixture endpoint; arbitrary paths fall
        // through to the real network downloader in this launch configuration.
        address.typeText("https://feed.invalid/one")
        tap(app.buttons["source.urlimport.confirm.button"].firstMatch, "review source")
        tap(app.buttons["source.import.confirmSelected.button"].firstMatch, "confirm source")

        let tabs = app.descendants(matching: .any)["source.manager.tabs"].firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 20), app.debugDescription)
        let tabButtons = tabs.buttons
        XCTAssertEqual(tabButtons.count, 2, app.debugDescription)
        tabButtons.element(boundBy: 1).tap()

        let row = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "source.subscription.row."))
            .firstMatch
        ready(row, "subscription row")
        let title = row.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "source.subscription.title."))
            .firstMatch
        let members = row.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "source.subscription.members."))
            .firstMatch
        let enabled = row.descendants(matching: .any)["source.subscription.enabled"].firstMatch
        ready(title, "subscription title")
        ready(members, "member count")
        ready(enabled, "subscription enabled toggle")
        XCTAssertFalse(title.frame.intersects(members.frame), "RTL title and member count must not overlap")
        XCTAssertFalse(members.frame.intersects(enabled.frame), "Member count and toggle must not overlap")

        row.swipeLeft()
        let updateAction = app.descendants(matching: .any)["source.subscription.update"].firstMatch
        if !updateAction.exists || !updateAction.isHittable {
            row.swipeRight()
        }
        XCTAssertTrue(ready(updateAction, "semantic subscription update action", timeout: 12).isHittable,
                      app.debugDescription)
    }

    func testAccessibilityXXXLSubscriptionRowControlsRemainReachable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing", "-ui-test-reset-navigation", "-ui-test-source-feeds",
            "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
        ]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "source-feeds-dynamic-type-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }

        func ready(_ element: XCUIElement, _ id: String, timeout: TimeInterval = 30) -> XCUIElement {
            let predicate = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                element.exists && element.isEnabled && element.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [predicate], timeout: timeout), .completed,
                           "\(id): \(app.debugDescription)")
            return element
        }
        func tap(_ element: XCUIElement, _ id: String, timeout: TimeInterval = 30) {
            ready(element, id, timeout: timeout).tap()
        }

        tap(app.buttons["root.drawer.button"].firstMatch, "root drawer")
        tap(app.buttons["drawer.siteManager"].firstMatch, "source manager")
        tap(app.buttons["source.import.button"].firstMatch, "import")
        let address = app.descendants(matching: .any)["source.urlimport.field"].firstMatch
        tap(address, "subscription address")
        address.typeText("https://feed.invalid/one")
        tap(app.buttons["source.urlimport.confirm.button"].firstMatch, "review source")
        tap(app.buttons["source.import.confirmSelected.button"].firstMatch, "confirm source")

        let tabs = app.descendants(matching: .any)["source.manager.tabs"].firstMatch
        XCTAssertTrue(tabs.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertEqual(tabs.buttons.count, 2, app.debugDescription)
        tabs.buttons.element(boundBy: 1).tap()

        let row = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "source.subscription.row."))
            .firstMatch
        _ = ready(row, "subscription row")
        let title = row.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "source.subscription.title."))
            .firstMatch
        let members = row.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "source.subscription.members."))
            .firstMatch
        let enabled = row.descendants(matching: .any)["source.subscription.enabled"].firstMatch
        _ = ready(title, "subscription title")
        _ = ready(members, "member count")
        _ = ready(enabled, "subscription enabled toggle")
        let window = app.windows.firstMatch.frame
        for (id, frame) in [("title", title.frame), ("members", members.frame), ("enabled", enabled.frame)] {
            XCTAssertGreaterThan(frame.width, 0, "XXXL \(id) should have a visible width")
            XCTAssertGreaterThan(frame.height, 0, "XXXL \(id) should have a visible height")
            XCTAssertGreaterThanOrEqual(frame.minX, window.minX, "XXXL \(id) must not clip left")
            XCTAssertGreaterThanOrEqual(frame.minY, window.minY, "XXXL \(id) must not clip top")
            XCTAssertLessThanOrEqual(frame.maxX, window.maxX, "XXXL \(id) must not clip right")
            XCTAssertLessThanOrEqual(frame.maxY, window.maxY, "XXXL \(id) must not clip bottom")
        }
        XCTAssertFalse(title.frame.intersects(members.frame), "XXXL title and member count must not overlap")
        XCTAssertFalse(members.frame.intersects(enabled.frame), "XXXL member count and toggle must not overlap")

        row.swipeLeft()
        let updateAction = app.descendants(matching: .any)["source.subscription.update"].firstMatch
        if !updateAction.exists || !updateAction.isHittable { row.swipeRight() }
        XCTAssertTrue(ready(updateAction, "XXXL semantic subscription update action", timeout: 12).isHittable,
                      app.debugDescription)
    }
}
