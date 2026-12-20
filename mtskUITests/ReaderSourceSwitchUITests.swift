import XCTest

@MainActor
final class ReaderSourceSwitchUITests: XCTestCase {
    func testExternalPreviewPreservesSearchDetailAndReader() {
        let app = openSecondChapterReader(showChapterTitle: false, sharing: true)
        defer { app.terminate() }
        shareAndReturn(in: app, confirm: true)
        waitForBody("C15 第二章正文", in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["reader.back.button"].firstMatch.waitForExistence(timeout: 15))
    }

    private func shareAndReturn(in app: XCUIApplication, confirm: Bool = false) {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        app.activate()
        let summary = app.staticTexts["source.import.preview.summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 20), app.debugDescription)
        tap(app.buttons[confirm ? "source.import.confirmSelected.button" : "source.import.preview.cancel"].firstMatch)
        XCTAssertTrue(summary.waitForNonExistence(timeout: 20))
    }

    func testSwitchKeepsSecondChapterWhenNewCatalogAddsPreface() {
        let app = openSecondChapterAndSwitch(missing: false)
        defer { app.terminate() }
        waitForSwitchedBody("C15 新书源第二章正文", in: app)
        XCTAssertFalse(app.buttons["sourceswitch.candidate.c15-reading-flow-candidate"].firstMatch.exists)
    }

    func testSwitchThenReadOnlyNewChapterSurvivesExitAndSearchRelaunch() {
        let app = openSecondChapterAndSwitch(missing: false, latest: true)
        defer { app.terminate() }
        waitForSwitchedBody("C15 新书源第二章正文", in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        tapReaderToolbarItem("reader.catalog.button", x: 53, in: app)
        XCTAssertTrue(app.buttons["catalog.segment.bookmarks"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        // The covered catalog also has B's latest row after the handoff. iOS 16
        // exposes both UIKit tables even when the outer SwiftUI view is hidden.
        let last = app.descendants(matching: .any).matching(identifier: "chapter.row.4")
        func foregroundLastChapter() -> XCUIElement? {
            last.allElementsBoundByIndex.first { $0.isEnabled && $0.isHittable && $0.label.contains("第四章 新篇") }
        }
        func waitForLastChapter() -> XCUIElement? {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in foregroundLastChapter() != nil }, object: nil)
            guard XCTWaiter.wait(for: [ready], timeout: 25) == .completed else {
                XCTFail("Expected B's last chapter in the foreground: \(app.debugDescription)")
                return nil
            }
            return foregroundLastChapter()
        }
        guard let latest = waitForLastChapter() else { return }
        latest.tap()
        waitForBody("C15 独有末章正文", in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["reader.back.button"].firstMatch.waitForExistence(timeout: 12))
        let window = app.windows.firstMatch
        XCTAssertEqual(window.frame.size, CGSize(width: 390, height: 844))
        window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 28, dy: 69)).tap()
        XCTAssertTrue(app.descendants(matching: .any)["reader.canvas.left"].firstMatch.waitForNonExistence(timeout: 15))
        XCTAssertNotNil(waitForLastChapter(), "The original catalog must adopt B's extra chapter")
        tap(app.buttons["chapter.list.back.button"].firstMatch)
        func verifyDetail() {
            let progress = app.descendants(matching: .any)["detail.readingProgress"].firstMatch
            let source = app.buttons["detail.switchSource.button"].firstMatch
            let expected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                progress.exists && progress.label.contains("第四章 新篇") && source.exists && source.label.contains("换源候选书源")
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 25), .completed, app.debugDescription)
        }
        verifyDetail()
        app.terminate()
        app.launchInSimplifiedChinese()
        tap(app.buttons["root.search.button"].firstMatch)
        let field = app.textFields["search.keyword.field"].firstMatch
        tap(field)
        field.typeText("C15\n")
        let result = app.buttons["search.result.C15 确定性测试书"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 25))
        result.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.50)).tap()
        verifyDetail()
        tap(app.buttons["detail.startReading.button"].firstMatch)
        waitForBody("C15 独有末章正文", in: app)
    }

    func testMissingChapterLeavesCurrentBodyAvailable() {
        let app = openSecondChapterAndSwitch(missing: true)
        defer { app.terminate() }
        let failure = app.staticTexts["reader.sourceSwitch.failure"].firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 40))
        XCTAssertTrue(failure.label.contains("已保留原书源和进度"), failure.label)
        tap(app.buttons["reader.panel.close"].firstMatch)
        waitForBody("C15 第二章正文", in: app)
    }

    func testTurningOffChapterTitleHidesHeadingAndReclaimsItsSpace() {
        let app = openSecondChapterReader(showChapterTitle: true)
        defer { app.terminate() }

        let heading = app.descendants(matching: .any)["reader.page.heading"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 20), "Fixture starts with chapter title enabled")
        let canvas = app.descendants(matching: .any)["reader.canvas.left"].firstMatch
        let originalTop = canvas.frame.minY

        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        tapReaderToolbarItem("reader.settings.button", x: 242, in: app)
        tap(app.buttons["排版"].firstMatch)

        let toggle = app.switches["reader.pageInfo.showChapterTitle"].firstMatch
        let panel = app.scrollViews["reader.panel.content"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 20))
        XCTAssertEqual(toggle.value as? String, "1")
        // The switch spans the whole row in the accessibility tree. Target the thumb.
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        if panel.exists {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22)).tap()
        }
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !panel.exists && !heading.exists && canvas.exists && canvas.frame.minY < originalTop
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 25), .completed,
                       "Turning off ‘显示章节标题’ should remove the large heading and move the body up")
        waitForBody("C15 第二章正文", in: app)
        XCTAssertFalse((canvas.label + (canvas.value as? String ?? "")).contains("第二章 继续"),
                       "The disabled heading must not remain in the first-page body")
    }

    private func tap(_ item: XCUIElement) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            item.exists && item.isEnabled && item.isHittable
        }, object: nil)
        // Cold relaunches on the iOS 16.2 simulator can take longer than 25 s
        // before the target screen is interactive.
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 45), .completed, item.description)
        item.tap()
    }

    private func waitForBody(_ text: String, in app: XCUIApplication) {
        let canvas = app.descendants(matching: .any)["reader.canvas.left"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            canvas.exists && (canvas.label + (canvas.value as? String ?? "")).contains(text)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 40), .completed, text)
    }

    private func waitForSwitchedBody(_ text: String, in app: XCUIApplication) {
        let canvas = app.descendants(matching: .any)["reader.canvas.left"].firstMatch
        let failure = app.staticTexts["reader.sourceSwitch.failure"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let body = canvas.label + (canvas.value as? String ?? "")
            return body.contains(text) || failure.exists
        }, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: 40)
        if failure.exists {
            XCTFail("Source switch rejected the candidate: \(failure.label)")
            return
        }
        guard result == .completed else {
            let visibleText = app.staticTexts.allElementsBoundByIndex
                .map { $0.label }
                .filter { !$0.isEmpty }
                .joined(separator: " | ")
            XCTFail("Switched chapter body did not appear. Visible text: \(visibleText)")
            return
        }
        let body = canvas.label + (canvas.value as? String ?? "")
        XCTAssertTrue(body.contains(text), text)
    }

    private func tapReaderToolbarItem(_ id: String, x: CGFloat, in app: XCUIApplication) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 25))
        XCTAssertTrue(button.isEnabled)

        let window = app.windows.firstMatch
        let bounds = window.frame
        let accessibilityFrame = button.frame
        print("\(id) AX frame=\(accessibilityFrame), window=\(bounds)")

        // Like reader.back.button in SearchDetailFlowSmokeTests, iOS 16.2 can
        // retain a hidden toolbar's stale AX activation frame after a full-screen
        // reader is revealed. These centers are for iPhone 14 portrait, ink toolbar.
        XCTAssertEqual(bounds.size, CGSize(width: 390, height: 844))
        window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: x, dy: 782))
            .tap()
    }

    private func openSecondChapterAndSwitch(missing: Bool, latest: Bool = false) -> XCUIApplication {
        let app = openSecondChapterReader(showChapterTitle: false, usesSourceSwitchFixture: true,
                                          missingChapter: missing, latest: latest)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        tapReaderToolbarItem("reader.sourceSwitch.button", x: 337, in: app)
            let candidate = app.buttons["sourceswitch.candidate.c15-reading-flow-candidate"].firstMatch
            if candidate.exists, candidate.frame.isEmpty { app.swipeUp() }
            tap(candidate)
        return app
    }

    private func openSecondChapterReader(showChapterTitle: Bool, usesSourceSwitchFixture: Bool = false,
                                          missingChapter: Bool = false, sharing: Bool = false, latest: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-reading-fixture",
                               "-reader.tapZones", "2,2,3,2,1,3,3,3,3",
                               "-search_filterSourceT", "all", "-search_filterResultT", "0",
                               "-app.skin", "refined", "-app.theme", "builtin.refined"]
        if usesSourceSwitchFixture {
            app.launchArguments += ["-ui-test-reading-source-candidate", "-ui-test-switch-reordered"]
        }
        if missingChapter { app.launchArguments.append("-ui-test-switch-missing") }
        if latest { app.launchArguments.append("-ui-test-switch-latest") }
        if sharing { app.launchArguments.append("-ui-test-home-share-json") }
        // NSArgumentDomain would mask subsequent writes from the real settings UI.
        app.launchEnvironment["MTSK_UI_READER_LAYOUT"] = "{\"tr_showCpTitle\":\(showChapterTitle),\"tr_turnPageType\":0}"
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "switch-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        tap(app.buttons["root.search.button"].firstMatch)
        let field = app.textFields["search.keyword.field"].firstMatch
        tap(field)
        field.typeText("C15\n")
        // The center of a merged search row can hit the source picker.
        let result = app.buttons["search.result.C15 确定性测试书"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 25))
        if sharing {
            shareAndReturn(in: app)
            XCTAssertTrue(result.waitForExistence(timeout: 15))
        }
        result.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.50)).tap()
        XCTAssertTrue(app.buttons["detail.back.button"].firstMatch.waitForExistence(timeout: 25))
        if sharing {
            shareAndReturn(in: app)
            XCTAssertTrue(app.buttons["detail.back.button"].firstMatch.waitForExistence(timeout: 15))
        }
        let catalog = app.buttons["detail.catalog.button"].firstMatch
        let safe = app.windows.firstMatch.frame.insetBy(dx: 0, dy: 70)
        for _ in 0..<8 {
            if catalog.isHittable && safe.contains(CGPoint(x: catalog.frame.midX, y: catalog.frame.midY)) { break }
            app.swipeUp()
        }
        tap(catalog)
        tap(app.descendants(matching: .any)["chapter.row.1"].firstMatch)
        waitForBody("C15 第二章正文", in: app)
        return app
    }
}
