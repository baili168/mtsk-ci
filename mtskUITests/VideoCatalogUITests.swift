import XCTest

@MainActor
final class VideoCatalogUITests: XCTestCase {
    func testFullCatalogStartsSelectedEpisode() {
        let app = openVideoDetail()
        defer { app.terminate() }
        scrollAndTap("detail.catalog.button", in: app)
        let second = app.descendants(matching: .any)["chapter.row.1"].firstMatch
        XCTAssertTrue(second.waitForExistence(timeout: 25))
        second.tap()
        verifyPlaying(index: 1, in: app)
    }

    func testPreviewStartsThirdEpisode() {
        let app = openVideoDetail()
        defer { app.terminate() }
        scrollAndTap("detail.episode.2", in: app)
        verifyPlaying(index: 2, in: app)
    }

    func testPlayButtonStillStartsFirstEpisode() {
        let app = openVideoDetail()
        defer { app.terminate() }
        scrollAndTap("detail.startReading.button", in: app)
        verifyPlaying(index: 0, in: app)
    }

    private func openVideoDetail() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-reading-fixture",
                               "-ui-test-video-catalog", "-search_filterSourceT", "all", "-search_filterResultT", "0"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "video-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        let entry = app.buttons["root.search.button"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 30))
        entry.tap()
        let field = app.textFields["search.keyword.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 25))
        field.tap()
        field.typeText("C15\n")
        let row = app.buttons["search.result.C15 确定性测试书"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["detail.back.button"].firstMatch.waitForExistence(timeout: 25))
        return app
    }

    private func scrollAndTap(_ identifier: String, in app: XCUIApplication) {
        let button = app.buttons[identifier].firstMatch
        let area = app.windows.firstMatch.frame.insetBy(dx: 0, dy: 48)
        for _ in 0..<8 {
            if button.waitForExistence(timeout: 2), button.isHittable,
               area.contains(CGPoint(x: button.frame.midX, y: button.frame.midY)) {
                button.tap()
                return
            }
            app.swipeUp()
        }
        XCTFail("Missing video action: \(identifier)")
    }

    private func verifyPlaying(index: Int, in app: XCUIApplication) {
        let playing = app.staticTexts["video.currentEpisode"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            playing.exists && (playing.value as? String) == "\(index):playing"
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed,
                       "AVPlayer did not advance on episode index \(index)")
    }
}
