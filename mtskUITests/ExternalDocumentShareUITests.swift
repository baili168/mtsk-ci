import XCTest

/// A separate installed app owns the file. Only the system share sheet may
/// bring the reader to the foreground; no injected URL or test import route.
@MainActor
final class ExternalDocumentShareUITests: XCTestCase {
    func testNativeXBSFromSystemShare() { exercise("xbs", expectedName: "交接测试原生") }
    func testJSONFromSystemShare() { exercise("json", expectedName: "交接测试阅读") }

    private func exercise(_ ext: String, expectedName: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        let sender = XCUIApplication(bundleIdentifier: "com.baili.tests.ShareSender")
        defer { sender.terminate(); app.terminate() }
        // Register the app and finish first launch, then terminate it. The next
        // launch must come from iOS, without any simulator fixture arguments.
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation"]
        app.launchInSimplifiedChinese()
        XCTAssertTrue(app.buttons["root.drawer.button"].firstMatch.waitForExistence(timeout: 25), app.debugDescription)
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))

        for cold in [true, false] {
            XCTContext.runActivity(named: "System share \(ext) · \(cold ? "cold" : "background")") { _ in
                sender.launchInSimplifiedChinese()
                let send = sender.buttons["sender.\(ext)"].firstMatch
                XCTAssertTrue(send.waitForExistence(timeout: 15), sender.debugDescription)
                if cold {
                    XCTAssertEqual(app.state, .notRunning)
                } else {
                    XCTAssertTrue(app.state == .runningBackground || app.state == .runningBackgroundSuspended,
                                  "Reader must remain running for warm handoff: \(app.state)")
                }
                send.tap()
                guard chooseReader(in: sender) else { return }
                guard app.wait(for: .runningForeground, timeout: 30) else {
                    XCTFail("System did not open the reader: \(sender.debugDescription)")
                    return
                }
                let summary = app.staticTexts["source.import.preview.summary"].firstMatch
                XCTAssertTrue(summary.waitForExistence(timeout: 30), app.debugDescription)
                let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", expectedName)).firstMatch
                XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
                let cancel = app.buttons["source.import.preview.cancel"].firstMatch
                XCTAssertTrue(cancel.waitForExistence(timeout: 10), app.debugDescription)
                cancel.tap()
                XCTAssertTrue(summary.waitForNonExistence(timeout: 15), app.debugDescription)
                XCTAssertEqual(app.state, .runningForeground)
            }
        }
    }

    private func chooseReader(in sender: XCUIApplication) -> Bool {
        // Share targets can be cells, buttons or nested labels. Never match
        // launcher icons outside the sender's accessibility hierarchy.
        let elements = sender.descendants(matching: .any)
        let destination = elements.matching(NSPredicate(format:
            "label CONTAINS %@ OR label CONTAINS %@ OR identifier CONTAINS %@", "红笺", "紅箋", "com.baili.yy")).firstMatch
        let more = elements.matching(NSPredicate(format: "label IN %@", ["更多", "更多…", "More", "More…"])).firstMatch
        if !destination.waitForExistence(timeout: 6) {
            // On the clean 16.2 simulator the two app cells are the only
            // installed document handler and More. XCTest masks BOTH labels.
            // Still require the reader process to foreground and show this file.
            let masked = sender.otherElements["ActivityListView"].descendants(matching: .cell)
                .matching(NSPredicate(format: "label == %@", "XCElementSnapshotPrivilegedValuePlaceholder"))
            if masked.count == 2, masked.element(boundBy: 0).isHittable {
                let screenshot = XCTAttachment(screenshot: sender.screenshot())
                screenshot.name = "System document destinations"
                screenshot.lifetime = .keepAlways
                add(screenshot)
                masked.element(boundBy: 0).tap()
                return true
            }
            // Slide only the system's app carousel, not the actions below it.
            let appIcon = elements.matching(NSPredicate(format: "label IN %@",
                ["AirDrop", "隔空投送", "Messages", "信息", "Mail", "邮件"])).firstMatch
            for _ in 0..<3 {
                if destination.exists || (more.exists && more.isHittable) { break }
                guard appIcon.exists && appIcon.isHittable else { break }
                let window = sender.windows.firstMatch
                let y = (appIcon.frame.midY - window.frame.minY) / window.frame.height
                guard y > 0 && y < 1 else { break }
                window.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: y))
                    .press(forDuration: 0.1, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: y)))
            }
            if !destination.exists && more.exists && more.isHittable { more.tap() }
        }
        guard destination.waitForExistence(timeout: 8) else {
            XCTFail("Missing 红笺 in the system share sheet. Sender hierarchy:\n\(sender.debugDescription)\nSpringBoard:\n\(XCUIApplication(bundleIdentifier: "com.apple.springboard").debugDescription)")
            return false
        }
        destination.tap()
        return true
    }
}
