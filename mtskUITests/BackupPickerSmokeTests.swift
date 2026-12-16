import XCTest

final class BackupPickerSmokeTests: XCTestCase {
    @MainActor
    func testLocalBackupCreateExportCancelAndRestorePreview() {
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
        if cancel.exists && cancel.isHittable {
            cancel.tap()
        } else {
            // iOS 26 can use an icon-only close control. The sheet also supports standard drag dismissal.
            let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.07))
            top.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92)))
        }
        XCTAssertTrue(save.waitForNonExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(export.waitForExistence(timeout: 8), "Export cancellation must keep the local snapshot")
        tap("local.backup.restore")
        tap("local.backup.cancelRestore")
        XCTAssertTrue(app.buttons["local.backup.cancelRestore"].waitForNonExistence(timeout: 8))
        tap("local.backup.restore")
        tap("local.backup.confirm")
        XCTAssertTrue(app.buttons["local.backup.confirm"].waitForNonExistence(timeout: 30))
        XCTAssertTrue(export.waitForExistence(timeout: 8))
        let result = app.staticTexts["local.backup.message"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15))
        XCTAssertTrue(result.label.contains("恢复完成"), result.label)
        XCTAssertEqual(app.state, .runningForeground)
    }
}
