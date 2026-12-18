import XCTest

/// A separate installed app owns the file. Only the system share sheet may
/// bring the reader to the foreground; no injected URL or test import route.
@MainActor
final class ExternalDocumentShareUITests: XCTestCase {
    func testNativeXBSFromSystemShare() { exercise("xbs", expectedName: "交接测试原生") }
    func testJSONFromSystemShare() { exercise("json", expectedName: "交接测试阅读") }

    func testFilesAppSharesDocumentsOnColdAndWarmOpen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let sender = XCUIApplication(bundleIdentifier: "com.baili.tests.ShareSender")
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        defer { files.terminate(); sender.terminate(); app.terminate() }
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation"]
        app.launchInSimplifiedChinese()
        XCTAssertTrue(app.buttons["root.drawer.button"].waitForExistence(timeout: 25))
        app.terminate()
        sender.launchArguments = ["-seed-files"]
        sender.launchInSimplifiedChinese()
        XCTAssertTrue(sender.staticTexts["sender.files.ready"].waitForExistence(timeout: 15), sender.debugDescription)
        sender.terminate()

        func labeled(_ names: [String]) -> XCUIElement {
            files.descendants(matching: .any).matching(NSPredicate(format: "label IN %@", names)).firstMatch
        }
        func item(_ prefix: String) -> XCUIElement {
            files.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH[c] %@", prefix)).firstMatch
        }
        func switchFilesToListIfNeeded() {
            let toolbar = files.buttons["DOC.itemCollectionMenuButton.Ellipsis"].firstMatch
            guard toolbar.waitForExistence(timeout: 5) else { return }
            toolbar.tap()
            let list = files.buttons["列表"].firstMatch
            if list.waitForExistence(timeout: 5), list.isHittable { list.tap() }
        }
        func isShareSenderFolder() -> Bool {
            files.descendants(matching: .any).matching(NSPredicate(format: "identifier CONTAINS %@", "Title: ShareSender")).firstMatch.exists
                || files.buttons["ShareSender, 操作菜单"].firstMatch.exists
        }
        files.launchInSimplifiedChinese()
        let welcome = labeled(["继续", "Continue"])
        if welcome.waitForExistence(timeout: 3), welcome.isHittable { welcome.tap() }
        let browse = files.tabBars.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "浏览"])).firstMatch
        if browse.waitForExistence(timeout: 5) { browse.tap() }
        // The system Files app can return from a shared document in a sidebar or
        // a different folder. Re-enter ShareSender before every attempt instead
        // of relying on the previous iteration's collection view state.
        func enterShareSenderFolder() -> Bool {
            files.activate()
            if isShareSenderFolder() { return true }
            if browse.exists && browse.isHittable { browse.tap() }
            let device = labeled(["On My iPhone", "我的 iPhone", "我的iPhone"])
            if device.waitForExistence(timeout: 5), device.isHittable { device.tap() }
            let folder = item("ShareSender")
            guard folder.waitForExistence(timeout: 10) else { return false }
            folder.tap()
            return isShareSenderFolder() || item("HJJson").waitForExistence(timeout: 10)
        }
        switchFilesToListIfNeeded()
        for (prefix, name) in [("HJJson", "文件交接阅读"), ("HJNative", "文件交接原生")] {
            XCTContext.runActivity(named: "Files > On My iPhone > ShareSender > share \(prefix)") { _ in
                if prefix == "HJJson" {
                    XCTAssertEqual(app.state, .notRunning)
                } else {
                    XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
                }
                XCTAssertTrue(enterShareSenderFolder(), files.debugDescription)
                let document = item(prefix)
                XCTAssertTrue(document.waitForExistence(timeout: 15), files.debugDescription)
                document.press(forDuration: 1.2)
                let contextShare = labeled(["共享", "共享…", "分享", "分享…", "Share", "Share…", "Share..."])
                XCTAssertTrue(contextShare.waitForExistence(timeout: 10), files.debugDescription)
                contextShare.tap()
                let share = labeled(["Share", "Share…", "Share...", "共享", "共享…", "分享", "分享…"])
                let shareReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    share.exists && share.isEnabled && share.isHittable
                }, object: nil)
                // iOS 16.2 either opens the activity sheet directly (the context
                // menu item itself carries the share action) or shows a second
                // share row. Tap only when a distinct, enabled row exists.
                if XCTWaiter.wait(for: [shareReady], timeout: 4) == .completed {
                    share.tap()
                }
                guard chooseReaderFromFiles() else { return }
                XCTAssertTrue(app.wait(for: .runningForeground, timeout: 25), files.debugDescription)
                let summary = app.staticTexts["source.import.preview.summary"].firstMatch
                let source = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
                guard summary.waitForExistence(timeout: 30), source.waitForExistence(timeout: 10) else {
                    let failed = XCTAttachment(screenshot: app.screenshot())
                    failed.name = "Missing Files preview: \(prefix)"
                    failed.lifetime = .keepAlways
                    add(failed)
                    XCTFail("Expected \(name) after Files share: \(app.debugDescription)")
                    return
                }
                let preview = XCTAttachment(screenshot: app.screenshot())
                preview.name = "Files handoff preview: \(prefix)"
                preview.lifetime = .keepAlways
                add(preview)
                app.buttons["source.import.preview.cancel"].firstMatch.tap()
                XCTAssertTrue(summary.waitForNonExistence(timeout: 15), app.debugDescription)
            }
        }
    }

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

    /// Files can host the activity sheet itself or hand it to SpringBoard.
    /// Prefer a labelled 红笺 destination; otherwise tap the leftmost app cell of
    /// the top row (the reader is the only installed document handler).
    private func chooseReaderFromFiles() -> Bool {
        let files = XCUIApplication(bundleIdentifier: "com.apple.DocumentsApp")
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        func labelledTarget(in app: XCUIApplication) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format:
                "label CONTAINS %@ OR label CONTAINS %@ OR identifier CONTAINS %@",
                "红笺", "紅箋", "com.baili.yy")).firstMatch
        }
        for app in [files, springboard] {
            let target = labelledTarget(in: app)
            if target.waitForExistence(timeout: 6), target.isHittable {
                target.tap()
                return true
            }
        }
        for app in [files, springboard] {
            let list = app.otherElements["ActivityListView"].firstMatch
            guard list.waitForExistence(timeout: 6) else { continue }
            let cells = list.descendants(matching: .cell)
            var candidates: [(x: CGFloat, element: XCUIElement)] = []
            for index in 0..<min(cells.count, 8) {
                let cell = cells.element(boundBy: index)
                guard cell.exists, cell.isHittable else { continue }
                let frame = cell.frame
                guard frame.width > 30, frame.height > 30, frame.minY > 40 else { continue }
                candidates.append((frame.minX, cell))
            }
            if let first = candidates.sorted(by: { $0.x < $1.x }).first {
                first.element.tap()
                return true
            }
        }
        let attachment = XCTAttachment(screenshot: files.screenshot())
        attachment.name = "Files share sheet missing reader"
        attachment.lifetime = .keepAlways
        add(attachment)
        XCTFail("Missing 红笺 in the Files share sheet.\nFiles:\n\(files.debugDescription)")
        return false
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
