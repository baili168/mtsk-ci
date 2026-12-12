import XCTest

final class BackupPickerSmokeTests: XCTestCase {
    @MainActor
    func testFolderPickerOpensAgainAfterCancellation() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "folder-picker-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }
        for id in ["root.drawer.button", "drawer.cloudBackup"] {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 12), id)
            button.tap()
        }
        let choose = app.buttons["folder.backup.choose"].firstMatch
        let cancel = app.buttons.matching(NSPredicate(format: "label IN %@", ["取消", "Cancel", "关闭", "Close"])).firstMatch
        for _ in 0..<2 {
            let available = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                choose.exists && choose.isHittable && choose.isEnabled
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 12), .completed)
            choose.tap()
            guard cancel.waitForExistence(timeout: 20) else {
                print(app.debugDescription)
                XCTFail("No system document picker after tapping folder.backup.choose")
                return
            }
            cancel.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 8))
        }
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
    }
}
