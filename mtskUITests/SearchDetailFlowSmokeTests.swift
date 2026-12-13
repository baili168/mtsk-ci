import XCTest

/// Covers the path that used to feel frozen: search results → book detail →
/// reading, then repeatedly back to the result list. The fixture source serves
/// deterministic `data:` pages, so every wait below is a UI assertion rather
/// than a network timing assumption.
final class SearchDetailFlowSmokeTests: XCTestCase {
    @MainActor
    func testSearchResultOpensDetailAndReaderWithoutBlockingTheApp() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reading-fixture"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "mtsk-reading-flow-search-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }

        app.launch()
        let searchButton = app.buttons["root.search.button"].firstMatch
        XCTAssertTrue(searchButton.waitForExistence(timeout: 10), "Root search entry did not appear")
        searchButton.tap()

        let field = app.textFields["search.keyword.field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8), "Search field did not open")
        field.tap()
        field.typeText("C15\n")

        let result = app.buttons["search.result.C15 确定性测试书"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15), "Deterministic search result did not render")
        XCTAssertTrue(result.isHittable)
        result.tap()

        let detailBack = app.buttons["detail.back.button"].firstMatch
        XCTAssertTrue(detailBack.waitForExistence(timeout: 12), "Book detail did not open")
        XCTAssertEqual(app.state, .runningForeground)

        // Repeated open/close catches a navigation destination that accumulates
        // work per push and eventually stops responding.
        for iteration in 0..<3 {
            XCTAssertTrue(result.waitForExistence(timeout: 8), "Search list did not come back at \(iteration)")
            result.tap()
            XCTAssertTrue(detailBack.waitForExistence(timeout: 12), "Detail did not reopen at \(iteration)")
            XCTAssertEqual(app.state, .runningForeground)
            detailBack.tap()
            XCTAssertTrue(result.waitForExistence(timeout: 8), "Search list did not recover at \(iteration)")
        }

        result.tap()
        XCTAssertTrue(detailBack.waitForExistence(timeout: 12))
        let startReading = app.buttons["detail.startReading.button"].firstMatch
        XCTAssertTrue(startReading.waitForExistence(timeout: 8), "Start-reading action missing")
        startReading.tap()

        let readerContent = app.descendants(matching: .any)["reader.content"].firstMatch
        XCTAssertTrue(readerContent.waitForExistence(timeout: 20), "Reader did not present the deterministic chapter")
        XCTAssertEqual(app.state, .runningForeground)

        let readerBack = app.buttons["reader.back.button"].firstMatch
        if readerBack.waitForExistence(timeout: 5) {
            readerBack.tap()
        }
    }
}