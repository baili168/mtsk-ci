import XCTest

/// Covers the path that used to feel frozen: search results 鈫?book detail 鈫?/// catalogue 鈫?reader, then repeatedly back to the result list. The fixture
/// source serves deterministic `data:` pages, so every wait below is a UI
/// assertion rather than a network timing assumption.
///
/// Each theme is a separate launch with a unique database. The old test tapped
/// the first result, waited for the detail, then started repeating the loop
/// without ever tapping the initial `detailBack`; the result element was still
/// covered by the detail page and the loop could re-tap the wrong surface.
@MainActor
final class SearchDetailFlowSmokeTests: XCTestCase {
    private struct ThemeCase {
        let name: String
        let skin: String
        let themeID: String
        let pickerTitle: String
    }

    private static let themeCases: [ThemeCase] = [
        ThemeCase(name: "classic", skin: "classic", themeID: "builtin.classic", pickerTitle: "缁忓吀锛堥鑹查鏍硷級"),
        ThemeCase(name: "refined", skin: "refined", themeID: "builtin.refined", pickerTitle: "鏂扮増"),
        ThemeCase(name: "dengxia", skin: "refined", themeID: "builtin.dengxia", pickerTitle: "鐏笅")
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

    /// 32 deterministic hits force a real multi-screen scroll. Selecting book 20
    /// (not the customary first row) proves scrolling and route pairing both
    /// survive without always exercising the same topmost result.
    @MainActor
    func testSearchResultsScrollAndSelectMiddleResult() {
        let app = launch(theme: themeCase(named: "refined"),
                         extraArguments: ["-ui-test-search-many-results"],
                         database: "search-detail-scroll-\(UUID()).sqlite")
        defer { app.terminate() }

        search(app)

        let targetTitle = "C15 婊氬姩缁撴灉 20"
        let first = app.buttons["search.result.C15 纭畾鎬ф祴璇曚功"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15), "First deterministic result did not render")
        let target = app.buttons["search.result.\(targetTitle)"].firstMatch

        var revealed = false
        for _ in 0..<24 {
            if target.exists && target.isHittable {
                revealed = true
                break
            }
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
        // The list may restore at its previous scroll offset. Find result 20
        // again instead of assuming the top row is hittable.
        let restored = app.buttons["search.result.\(targetTitle)"].firstMatch
        var backToList = false
        for _ in 0..<12 {
            if restored.exists && restored.isHittable { backToList = true; break }
            app.swipeUp()
        }
        XCTAssertTrue(backToList, "Search list did not restore after closing result 20")
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: - Flow

    private func runFullFlow(_ theme: ThemeCase) {
        let app = launch(theme: theme, extraArguments: [], database: "search-detail-\(theme.name)-\(UUID()).sqlite")
        defer { app.terminate() }

        verifyTheme(app, expectedPickerTitle: theme.pickerTitle)
        search(app)

        let result = app.buttons["search.result.C15 纭畾鎬ф祴璇曚功"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15), "Deterministic search result did not render")
        XCTAssertTrue(result.isHittable)

        openDetail(app, result: result)
        tapDetailBack(app)
        waitForResult(app)

        // Repeated open/close catches a navigation destination that accumulates
        // work per push and eventually stops responding.
        for iteration in 0..<3 {
            openDetail(app, result: result)
            tapDetailBack(app)
            waitForResult(app)
            XCTAssertEqual(app.state, .runningForeground, "App left foreground at iteration \(iteration)")
        }

        openDetail(app, result: result)
        openCatalogAndRead(app)
        tapCatalogBack(app)
        tapDetailBack(app)
        waitForResult(app)
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func launch(theme: ThemeCase, extraArguments: [String], database: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = [
            "-ui-testing",
            "-ui-test-reset-navigation",
            "-ui-test-reading-fixture",
            // Keep navigation assertions independent from the bookshelf cover
            // transition; the animation has its own visual coverage.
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
        XCTAssertTrue(app.buttons["search.result.C15 纭畾鎬ф祴璇曚功"].firstMatch.waitForExistence(timeout: 12),
                      "search list after detail back")
    }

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

        // Reader chrome starts hidden. Tap the explicit interaction surface at
        // the centre to reveal it, then use a screen coordinate for the back
        // control so an off-screen accessibility frame cannot make hittability
        // queries fail before the toolbar is laid out.
        let surface = app.descendants(matching: .any)["reader.interaction.surface"].firstMatch
        if surface.waitForExistence(timeout: 5) {
            surface.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        } else {
            content.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.11)).tap()
    }

    private func tapCatalogBack(_ app: XCUIApplication) {
        tap(app.buttons["chapter.list.back.button"], "catalogue back")
        wait(app.buttons["detail.startReading.button"].firstMatch, "detail after catalogue back")
    }

    // MARK: - Element helpers

    private func wait(
        _ element: XCUIElement,
        _ context: String,
        timeout: TimeInterval = 12
    ) {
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
