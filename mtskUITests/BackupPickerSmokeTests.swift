import XCTest

final class BackupPickerSmokeTests: XCTestCase {
    @MainActor
    func testLocalBackupExportToFilesThenPickPreviewCancelAndRestore() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "local-backup-ui-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }
        func tap(_ id: String) {
            let button = app.buttons[id].firstMatch
            let available = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                button.exists && button.isHittable && button.isEnabled
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 20), .completed, id)
            button.tap()
        }
        tap("root.drawer.button")
        tap("drawer.cloudBackup")
        XCTAssertTrue(app.buttons["local.backup.import"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["local.backup.legacy"].exists)
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel", "关闭", "Close"])).firstMatch
        for _ in 0..<2 {
            tap("local.backup.import")
            XCTAssertTrue(cancel.waitForExistence(timeout: 20))
            cancel.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 8))
        }
        tap("local.backup.create")
        let export = app.buttons["local.backup.export"].firstMatch
        XCTAssertTrue(export.waitForExistence(timeout: 45))
        tap("local.backup.export")
        let save = app.buttons.matching(NSPredicate(format: "label IN %@", ["存储", "保存", "Save", "移动", "Move"])).firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 20), app.debugDescription)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(export.waitForExistence(timeout: 8), "Export must keep the local snapshot")
        // Simulate a fresh installation. Only the sandbox test record is removed,
        // not the user-selected copy in the system Files provider.
        tap("local.backup.delete")
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 12))
        alert.buttons["删除"].firstMatch.tap()
        let empty = app.staticTexts["local.backup.empty"].firstMatch
        XCTAssertTrue(empty.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertFalse(export.exists)
        // The iOS 16.2 runner has a clean Files provider. Depending on display
        // preferences the extension may be hidden or followed by size and date.
        func openExternalCopy() {
            tap("local.backup.import")
            let copy = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH[c] %@", "mtsk-")).firstMatch
            if !copy.waitForExistence(timeout: 8) {
                let browse = app.buttons.matching(NSPredicate(format: "label IN %@", ["浏览", "Browse"])).firstMatch
                if browse.exists && browse.isHittable { browse.tap() }
                let local = app.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", ["我的iPhone", "我的 iPhone", "On My iPhone"])).firstMatch
                if !copy.exists && local.exists && local.isHittable { local.tap() }
            }
            XCTAssertTrue(copy.waitForExistence(timeout: 20), app.debugDescription)
            copy.tap()
            XCTAssertTrue(app.buttons["local.backup.cancelRestore"].waitForExistence(timeout: 30), app.debugDescription)
        }
        openExternalCopy()
        tap("local.backup.cancelRestore")
        // UIKit can retain a stale AX snapshot of the old preview during a
        // transition. Require a usable list and no actionable confirmation.
        let listReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let select = app.buttons["local.backup.import"].firstMatch
            let confirm = app.buttons["local.backup.confirm"].firstMatch
            return empty.exists && select.exists && select.isEnabled && select.isHittable &&
                (!confirm.exists || !confirm.isHittable)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [listReady], timeout: 20), .completed, app.debugDescription)
        openExternalCopy()
        tap("local.backup.confirm")
        XCTAssertTrue(app.buttons["local.backup.confirm"].waitForNonExistence(timeout: 30))
        XCTAssertTrue(empty.waitForExistence(timeout: 8))
        let result = app.staticTexts["local.backup.message"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        XCTAssertTrue(result.label.contains("恢复完成"), result.label)
        XCTAssertEqual(app.state, .runningForeground)
    }
}
