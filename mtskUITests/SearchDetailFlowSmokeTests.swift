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
    private static let standardReaderTapZones = "2,2,3,2,1,3,3,3,3"

    @MainActor
    func testThemeClassicSearchDetailCatalogReaderRoundTrip() {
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

    /// Multi-source completion and resubmitting a completed query exercise the
    /// reported recovery path before opening by tapping the cover itself.
    @MainActor
    func testCompletedMultiSourceResultsSurviveResearchAndCoverTapOpensDetail() {
        let app = launch(theme: themeCase(named: "refined"),
                         extraArguments: ["-ui-test-search-multi-source-finish", "-ui-test-search-focus-race",
                                         "-ui-test-search-submission-signal"],
                         database: "search-detail-multi-finish-\(UUID()).sqlite")
        defer { app.terminate() }

        search(app, keyword: "夜无疆")
        let result = app.buttons["search.result.夜无疆"].firstMatch
        let otherResult = app.buttons["search.result.他书也能打开"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 15), "Initial streamed result did not render")
        XCTAssertTrue(otherResult.waitForExistence(timeout: 5), "A second independent book must be selectable")
        XCTAssertTrue(app.staticTexts["search.progress.summary"].firstMatch.waitForExistence(timeout: 8),
                      "Expected several source searches to still be running")

        let progress = app.staticTexts["search.progress.summary"].firstMatch
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !progress.exists }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 35), .completed,
                       "Multi-source search did not finish")
        XCTAssertTrue(result.waitForExistence(timeout: 5), "Results disappeared when all sources finished")
        XCTAssertTrue(result.isHittable)

        // Focusing the submitted query must keep its completed results visible.
        // Submit again without clearing or changing the user's query.
        let field = app.textFields["search.keyword.field"].firstMatch
        field.tap()
        XCTAssertTrue(result.exists, "Focus alone must not hide completed results")
        let submissionCount = currentSearchSubmissionCount(app)
        field.typeText("\n")
        waitForSearchSubmission(app, after: submissionCount)
        XCTAssertTrue(result.waitForExistence(timeout: 5), "Result did not return after submitting the completed query")
        XCTAssertTrue(result.isHittable)

        // First open a different book, then the matching book, then repeat the
        // first. Every coordinate lands inside the 73pt-wide cover region.
        for title in ["他书也能打开", "夜无疆", "他书也能打开"] {
            let row = app.buttons["search.result.\(title)"].firstMatch
            wait(row, "cover before opening \(title)")
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.50)).tap()
            wait(app.buttons["detail.back.button"].firstMatch, "detail after cover tap \(title)", timeout: 15)
            XCTAssertTrue(app.staticTexts[title].firstMatch.exists, "Wrong detail after cover tap")
            tapDetailBack(app)
            wait(row, "same search result after detail return")
        }
        // A final search-page control proves the app still processes interaction.
        tap(app.buttons["search.back.button"], "leave completed search")
        wait(app.buttons["root.search.button"], "root after search round trips")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// Keep navigation independent of the persistence assertions above: even an
    /// old build that hides completed rows must be exercised after resubmission.
    @MainActor
    func testCoverNavigationAfterCompletedQueryResubmission() {
        let app = launch(theme: themeCase(named: "refined"),
                         extraArguments: ["-ui-test-search-multi-source-finish", "-ui-test-search-manual-pagination",
                                         "-ui-test-search-submission-signal"],
                         database: "search-cover-resubmit-\(UUID()).sqlite")
        defer { app.terminate() }
        search(app, keyword: "夜无疆")
        let target = app.buttons["search.result.他书也能打开"].firstMatch
        wait(target, "streamed alternative book")
        let finished = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in !app.staticTexts["search.progress.summary"].firstMatch.exists },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 35), .completed)
        let field = app.textFields["search.keyword.field"].firstMatch
        field.tap()
        let submissionCount = currentSearchSubmissionCount(app)
        field.typeText("\n")
        waitForSearchSubmission(app, after: submissionCount)
        wait(target, "alternative result after repeat submission")
        target.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.50)).tap()
        wait(app.buttons["detail.back.button"].firstMatch, "detail after resubmitting a finished search")
        tapDetailBack(app)
        wait(target, "search restored after detail pop")

        // This fixture's page two contains a separate deterministic title. The
        // query was resubmitted before the detail round trip; preserving the
        // original session is required for this explicit pagination request.
        let loadMore = app.buttons["search.loadMore.button"].firstMatch
        tap(loadMore, "load next page after detail return")
        let pageTwoResult = app.buttons["search.result.C15 第二页结果"].firstMatch
        wait(pageTwoResult, "independent second-page result", timeout: 20)
        pageTwoResult.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.50)).tap()
        wait(app.buttons["detail.back.button"].firstMatch, "detail opened from restored page two")
        XCTAssertTrue(app.staticTexts["C15 第二页结果"].firstMatch.exists)
        tapDetailBack(app)
        wait(pageTwoResult, "second-page result after detail pop")
    }

    /// A slow second source keeps the search session running. The quick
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

        result.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.50)).tap()
        wait(app.buttons["detail.back.button"].firstMatch, "detail while another source is pending")
        tapDetailBack(app)
        waitForResult(app)
        result.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.50)).tap()
        wait(app.buttons["detail.back.button"].firstMatch, "second cover tap after resume")
        tapDetailBack(app)
        waitForResult(app)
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
        let app = launch(theme: theme,
                         extraArguments: ["-reader.tapZones", Self.standardReaderTapZones],
                         database: "search-detail-\(theme.name)-\(UUID()).sqlite")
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
            "-search_filterResultT", "0",
            "-search_filterSourceT", "all",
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

    private func currentSearchSubmissionCount(_ app: XCUIApplication) -> Int {
        let signal = app.descendants(matching: .any)["search.submission.signal"].firstMatch
        XCTAssertTrue(signal.waitForExistence(timeout: 8), "Search submission signal should be present in this fixture")
        guard let count = Int(signal.label) else {
            XCTFail("Expected an integer submission count, got \(signal.label)")
            return -1
        }
        return count
    }

    private func waitForSearchSubmission(_ app: XCUIApplication, after count: Int) {
        let signal = app.descendants(matching: .any)["search.submission.signal"].firstMatch
        let expectedValue = String(count + 1)
        let submitted = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", expectedValue),
            object: signal
        )
        XCTAssertEqual(XCTWaiter.wait(for: [submitted], timeout: 8), .completed,
                       "Explicit re-submission did not reach SearchView.performSearch()")
    }

    private func search(_ app: XCUIApplication, keyword: String = "C15") {
        tap(app.buttons["root.search.button"], "search entry")
        let field = app.textFields["search.keyword.field"].firstMatch
        wait(field, "search field")
        field.tap()
        field.typeText(keyword + "\n")
    }

    private func openDetail(_ app: XCUIApplication, result: XCUIElement) {
        wait(result, "search result before opening")
        result.tap()
        wait(app.buttons["detail.back.button"].firstMatch, "detail after result tap")
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func tapDetailBack(_ app: XCUIApplication) {
        let back = app.buttons["detail.back.button"].firstMatch
        wait(back, "detail back", timeout: 25)
        back.tap()
    }

    private func waitForResult(_ app: XCUIApplication) {
        wait(app.buttons["search.result.C15 确定性测试书"].firstMatch, "search list after detail back")
    }

    /// Exercise the complete push/pop chain, including showing reader chrome
    /// before using its back control and opening another result afterwards.
    private func openCatalogAndRead(_ app: XCUIApplication) {
        let catalog = app.buttons["detail.catalog.button"].firstMatch
        var swipes = 0
        // A partially visible card can have its center under the home indicator.
        // Scroll until the center is safely inside the window, then tap once.
        let visibleArea = app.windows.firstMatch.frame.insetBy(dx: 0, dy: 70)
        while swipes < 8 && (!catalog.isHittable || !visibleArea.contains(CGPoint(x: catalog.frame.midX, y: catalog.frame.midY))) {
            app.swipeUp()
            swipes += 1
        }
        tap(catalog, "detail catalogue entry")

        let row = app.descendants(matching: .any)["chapter.row.0"].firstMatch
        wait(row, "first chapter row")
        row.tap()

        let canvas = app.descendants(matching: .any)["reader.canvas.left"].firstMatch
        let rendered = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                let text = canvas.label + (canvas.value as? String ?? "")
                return canvas.exists && text.contains("C15 第一章正文")
            },
            object: nil
        )
        XCTAssertEqual(XCTWaiter.wait(for: [rendered], timeout: 25), .completed,
                       "Reader canvas did not render the fixture chapter")

        // Use the window center, not the child renderer host's transition-time
        // accessibility frame. The fixture pins this center zone to the menu.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: 0.50)).tap()
        let readerBack = app.buttons["reader.back.button"].firstMatch
        tapReaderBack(readerBack, in: app)
        tap(app.buttons["chapter.list.back.button"].firstMatch, "catalogue back after reader")
        tapDetailBack(app)
        waitForResult(app)
        openDetail(app, result: app.buttons["search.result.C15 确定性测试书"].firstMatch)
        tapDetailBack(app)
        waitForResult(app)
        XCTAssertEqual(app.state, .runningForeground)
    }

    private func tapReaderBack(_ element: XCUIElement, in app: XCUIApplication) {
        let window = app.windows.firstMatch
        let bounds = window.frame
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard element.exists else { return false }
            let frame = element.frame
            return !frame.isEmpty && bounds.contains(frame) && frame.minY > 0
        }, object: nil)
        let result = XCTWaiter.wait(for: [ready], timeout: 15)
        guard element.exists else { return XCTFail("Reader toolbar did not appear") }
        let frame = element.frame
        let center: CGVector
        if !frame.isEmpty, bounds.contains(frame), frame.minY > 0 {
            center = CGVector(dx: frame.midX - bounds.minX, dy: frame.midY - bounds.minY)
        } else if result == .timedOut, bounds.size == CGSize(width: 390, height: 844),
                  frame == CGRect(x: 6, y: -44, width: 44, height: 44) {
            // iOS 16.2 on iPhone 14 can retain the hidden toolbar's AX frame.
            // The screenshot puts the arrow at 47pt safe area + half the 44pt bar.
            XCTAssertTrue(app.buttons["reader.toolbar.more"].firstMatch.waitForExistence(timeout: 5))
            center = CGVector(dx: frame.midX, dy: 47 + frame.height / 2)
        } else {
            return XCTFail("Unexpected reader back frame \(frame) inside \(bounds)")
        }
        window.coordinate(withNormalizedOffset: .zero).withOffset(center).tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !app.descendants(matching: .any)["reader.canvas.left"].firstMatch.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 15), .completed, "Reader did not dismiss")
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
