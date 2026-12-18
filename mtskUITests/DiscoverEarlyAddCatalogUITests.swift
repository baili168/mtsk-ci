import XCTest

@MainActor
final class DiscoverEarlyAddCatalogUITests: XCTestCase {
    func testImmediateAddAndExitEventuallyShowsAll169ChaptersFromShelf() {
        let title = "发现加架目录回归书"
        let latestTitle = "第169章 最新章节"
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-discover-fixture",
                               "-ui-test-discover-early-shelf", "-search_filterSourceT", "all",
                               "-search_filterResultT", "0", "-app.skin", "refined", "-app.theme", "builtin.refined"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "mtsk-discover-early-\(UUID()).sqlite"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }

        let mode = app.descendants(matching: .any)["home.mode.picker"].firstMatch
        XCTAssertTrue(mode.waitForExistence(timeout: 15), app.debugDescription)
        let discover = mode.buttons["发现"]
        XCTAssertTrue(discover.waitForExistence(timeout: 10), app.debugDescription)
        discover.tap()
        XCTAssertTrue(app.buttons["discover.source.c15-reading-flow"].waitForExistence(timeout: 30), app.debugDescription)
        let result = app.buttons["discover.book.\(title)"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 30), app.debugDescription)
        result.tap()

        let back = app.buttons["detail.back.button"].firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 25), app.debugDescription)
        let add = app.buttons["detail.addToBookshelf.button"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 15), app.debugDescription)
        add.tap()
        // Exit immediately: do not revisit the detail page to warm its TOC cache.
        XCTAssertTrue(back.waitForExistence(timeout: 15), app.debugDescription)
        back.tap()
        XCTAssertTrue(discover.waitForExistence(timeout: 15))

        let shelfMode = app.descendants(matching: .any)["home.mode.picker"].firstMatch.buttons["书架"]
        XCTAssertTrue(shelfMode.waitForExistence(timeout: 15), app.debugDescription)
        shelfMode.tap()
        let latest = app.staticTexts["bookshelf.latest.\(title)"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            latest.exists && latest.label.contains(latestTitle) && !latest.label.contains("目录未加载")
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 45), .completed, app.debugDescription)

        let shelfBook = app.descendants(matching: .any)["bookshelf.item.\(title)"].firstMatch
        XCTAssertTrue(shelfBook.waitForExistence(timeout: 15), app.debugDescription)
        shelfBook.tap()
        let canvas = app.descendants(matching: .any)["reader.canvas.left"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 30), app.debugDescription)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let catalog = app.buttons["reader.catalog.button"].firstMatch
        XCTAssertTrue(catalog.waitForExistence(timeout: 15), app.debugDescription)
        catalog.tap()
        XCTAssertTrue(app.cells["chapter.row.0"].waitForExistence(timeout: 20), app.debugDescription)
        let bottom = app.buttons["catalog.scroll.toggle.button"].firstMatch
        XCTAssertTrue(bottom.waitForExistence(timeout: 10), app.debugDescription)
        bottom.tap()
        XCTAssertTrue(app.cells["chapter.row.168"].waitForExistence(timeout: 20), app.debugDescription)
    }
}
