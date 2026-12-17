import XCTest

final class ThemeSwitchSmokeTests: XCTestCase {
    // One launch: cross both the classic/ink boundary and two themes sharing .refined.
    @MainActor
    func testThemeChangesKeepNavigationDrawerAndSheetsInteractive() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-skin-state"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "theme-switch-\(UUID().uuidString).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }

        func ready(_ element: XCUIElement, _ context: String) {
            let expectation = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in element.exists && element.isEnabled && element.isHittable }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 25), .completed, "\(context): \(app.debugDescription)")
        }
        func tap(_ element: XCUIElement, _ context: String) {
            ready(element, context)
            element.tap()
        }
        func button(_ id: String) { tap(app.buttons[id].firstMatch, id) }
        func back() { tap(app.navigationBars.buttons.firstMatch, "系统返回按钮") }
        func confirmSwitch() {
            tap(app.alerts.buttons["切换"].firstMatch, "主题确认框")
            let dismissed = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in !app.alerts.firstMatch.exists }, object: nil
            )
            XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 8), .completed)
        }
        func rootState() -> String? {
            let probe = app.descendants(matching: .any)["app.skin.state"].firstMatch
            XCTAssertTrue(probe.waitForExistence(timeout: 8))
            return probe.value as? String
        }

        let picker = app.descendants(matching: .any)["app.skin.picker"].firstMatch
        ready(app.buttons["root.drawer.button"].firstMatch, "书架首页")
        let original = rootState()
        XCTAssertNotNil(original)
        for (id, title) in [("refined", "新版"), ("dengxia", "灯下"), ("classic", "经典（香色风格）")] {
            button("root.drawer.button")
            button("drawer.settings")
            if id == "refined" {
                ready(picker, "设置中的主题菜单")
                // The label and trailing menu form a single accessibility
                // element on 16.2; the middle of the row is not a menu target.
                picker.coordinate(withNormalizedOffset: CGVector(dx: 0.86, dy: 0.5)).tap()
                tap(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch, title)
                confirmSwitch()
            } else {
                button("app.theme.installed")
                let row = app.buttons["theme.row.builtin.\(id)"].firstMatch
                ready(row, title)
                XCTAssertFalse(app.buttons["theme.row.builtin.blackhole"].exists)
                XCTAssertFalse(app.buttons["theme.row.builtin.yelan"].exists)
                tap(row, title)
                confirmSwitch()
                ready(row, "切换后主题管理页仍可交互")
                XCTAssertTrue(row.isSelected)
                back()
            }
            ready(picker, "切换后设置页仍可交互")
            XCTAssertEqual(picker.value as? String, title)
            back()
            ready(app.buttons["root.drawer.button"].firstMatch, "切换后可返回书架")
            XCTAssertEqual(rootState(), original, "根视图模型、导航和播放对象应保持不变")
            XCTAssertTrue(app.descendants(matching: .any)["home.mode.picker"].firstMatch.waitForExistence(timeout: 5))

            // Confirm that a horizontal pan still reaches the drawer, and its clear mask can close it.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.09, dy: 0.72))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.72))
            start.press(forDuration: 0.1, thenDragTo: end)
            ready(app.buttons["drawer.siteManager"].firstMatch, "切换后抽屉手势可用")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            button("root.drawer.button")
            button("drawer.siteManager")
            button("source.import.button")
            button("source.import.cancel.button")
            button("source.manager.back.button")
            ready(app.buttons["root.drawer.button"].firstMatch, "书源弹窗已关闭且返回书架")
            XCTAssertEqual(app.state, .runningForeground)
        }
    }
}
