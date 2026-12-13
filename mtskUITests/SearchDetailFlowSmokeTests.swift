import XCTest

/// Deterministic search result -> detail -> catalogue -> reader flow for the
/// three built-in themes, plus a scroll/select-middle regression.
@MainActor
final class SearchDetailFlowSmokeTests: XCTestCase {
    private struct ThemeCase {
        let name: String
        let skin: String
        let themeID: String
        let pickerTitle: String
    }

    private static let themeCases: [ThemeCase] = [
        ThemeCase(name: "classic", skin: "classic", themeID: "builtin.classic", pickerTitle: "经典（香色风格）"),
        ThemeCase(name: "refined", skin: "refined", themeID: "builtin.refined", pickerTitle: "新版"),
        ThemeCase(name: "dengxia", skin: "refined", themeID: "builtin.dengxia", pickerTitle: "灯下")
    ]

    @MainActor
    func testClassicThemeSearchDetailCatalogReaderRoundTrip() {
        runFullFlow(themeCase(named: "classic"))
    }

    @MainActor
    func testRefinedThemeSearchDetailCatalogReaderRoundTrip() {
        runFullFlow(themeCase(named: "refined"))
    }

    @MainActor
    func testDengxiaThemeSearchDetailCatalogReaderRoundTrip() {
        runFullFlow(themeCase(named: "dengxia"))
    }

    /// The slow second source keeps the search session running. The quick
    /// result must still open immediately; cancellation/merge work must not
    /// run inside the same main-queue transaction as the navigation push.
    @MainActor
    func testResultTapWhileSearchIsStillRunningOpensDetail() {
        let app = launch(theme: themeCase(named: "refined"),
                         extraArguments: ["-ui-test-search-running"],
                         database: "search-detail-running-\(UUID()).sqlite")
        defer { app.terminate() }

        search(app)
        let result = app.buttons["search.result.C15 确定性测试书"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15), "Quick result did not render while slow source was running")
        XCTAssertTrue(app.staticTexts["search.progress.summary"].firstMatch.waitForExistence(timeout: 8),
                      "Search should still be running when the result is tapped")

        result.tap()
        XCTAssertTrue(app.buttons["detail.back.button"].firstMatch.waitForExistence(timeout: 12),
                      "Detail was blocked by an in-flight search")
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor
    func testSearchResultsScrollAndSelectMiddleResult() {
        let app = launch(theme: themeCase(named: "refined"),
                         extraArguments: ["-ui-test-search-many-results"],
                         database: "search-detail-scroll-\(UUID()).sqlite")
        defer { app.terminate() }

        search(app)

        let targetTitle = "C15 滚动结果 20"
        let first = app.buttons["search.result.C15 确定性测试书"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15), "First deterministic result did not render")
        let target = app.buttons["search.result.\(targetTitle)"].firstMatch

        var revealed = false
        for _ in 0..<24 {
            if target.exists && target.isHittable { revealed = true; break }
            app.swipeUp()
        }
        XCTAssertTrue(revealed, "Could not scroll the multi-result search list to \(targetTitle)")
        target.tap()

        let detailBack = app.buttons["detail.back.button"].firstMatch
        XCTAssertTrue(detailBack.waitForExistence(timeout: 12), "Detail did not open from result 20")
        let detailTitle = app.staticTexts[targetTitle].firstMatch
        XCTAssertTrue(detailTitle.waitForExistence(timeout: 8), "Detail showed the wrong book after selecting \(targetTitle)")
        XCTAssertTrue(detailTitle.isHittable)
        XCTAssertEqual(app.state, .runningForeground)

        detailBack.tap()
        let restored = app.buttons["search.result.\(targetTitle)"].firstMatch
        var backToList = false
        for _ in 0..<12 {
            if restored.exists && restored.isHittable { backToList = true; break }
            app.swipeUp()
        }
        XCTAssertTrue(backToList, "Search list did not restore after closing result 20")
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func runFullFlow(_ theme: ThemeCase) {
        let app = launch(theme: theme, extraArguments: [], database: "search-detail-\(theme.name)-\(UUID()).sqlite")
        defer { app.terminate() }

        verifyTheme(app, expectedPickerTitle: theme.pickerTitle)
        search(app)

        let result = app.buttons["search.result.C15 确定性测试书"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15), "Deterministic search result did not render")
        XCTAssertTrue(result.isHittable)

        openDetail(app, result: result)
        tapDetailBack(app)
        waitForResult(app)

        for iteration in 0..<3 {
            openDetail(app, result: result)
            tapDetailBack(app)
            waitForResult(app)
            XCTAssertEqual(app.state, .runningForeground, "App left foreground at iteration \(iteration)")
        }

        openDetail(app, result: result)
        openCatalogAndRead(app)
    }

    private func launch(theme: ThemeCase, extraArguments: [String], database: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-test-reset-navigation",
            "-ui-test-reading-fixture",
            "-bookshelf.openAnimation", "NO",
            "-app.skin", theme.skin,
            "-app.theme", theme.themeID
        ] + extraArguments
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = database
        app.launchInSimplifiedChinese()
        return app
    }

    private func themeCase(named name: String) -> ThemeCase {
        guard let value = Self.themeCases.first(where: { $0.name == name }) else {
            fatalError("Missing theme case \(name)")
        }
        return value
    }

    private func verifyTheme(_ app: XCUIApplication, expectedPickerTitle: String) {
        tap(app.buttons["root.drawer.button"], "root drawer")
        tap(app.buttons["drawer.settings"], "settings entry")
        let picker = app.descendants(matching: .any)["app.skin.picker"].firstMatch
        wait(picker, "theme picker")
        XCTAssertEqual(picker.value as? String, expectedPickerTitle,
                       "Launch arguments did not apply \(expectedPickerTitle)")
        tap(app.navigationBars.buttons.firstMatch, "settings back")
        wait(app.buttons["root.drawer.button"], "root after settings")
    }

    private func search(_ app: XCUIApplication) {
        tap(app.buttons["root.search.button"], "search entry")
        let field = app.textFields["search.keyword.field"].firstMatch
        wait(field, "search field")
        field.tap()
        field.typeText("C15\n")
    }

    private func openDetail(_ app: XCUIApplication, result: XCUIElement) {
        wait(result, "search result before opening")
        result.tap()
        wait(app.buttons["detail.back.button"].firstMatch, "detail after result tap")
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func tapDetailBack(_ app: XCUIApplication) {
        tap(app.buttons["detail.back.button"], "detail back")
    }

    private func waitForResult(_ app: XCUIApplication) {
        wait(app.buttons["search.result.C15 确定性测试书"].firstMatch, "search list after detail back")
    }

    /// Open the catalogue, select the first chapter, and prove the reader shows
    /// its content. Returning from the reader is covered by the detail round
    /// trips above; keeping this terminal avoids fragile hidden-chrome taps.
    private func openCatalogAndRead(_ app: XCUIApplication) {
        let catalog = app.buttons["detail.catalog.button"].firstMatch
        var swipes = 0
        while !catalog.isHittable && swipes < 8 {
            app.swipeUp()
            swipes += 1
        }
        tap(catalog, "detail catalogue entry")

        let row = app.descendants(matching: .any)["chapter.row.0"].firstMatch
        wait(row, "first chapter row")
        row.tap()

        let content = app.descendants(matching: .any)["reader.content"].firstMatch
        wait(content, "reader content", timeout: 25)
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func wait(_ element: XCUIElement, _ context: String, timeout: TimeInterval = 12) {
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in element.exists && element.isHittable },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: timeout), .completed, context)
    }

    private func tap(_ element: XCUIElement, _ context: String) {
        wait(element, context)
        element.tap()
    }
}
