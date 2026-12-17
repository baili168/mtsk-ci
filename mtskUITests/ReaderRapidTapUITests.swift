import XCTest

/// Coordinate double taps deliver two independent contacts without waiting
/// for UIKit to settle between them. Never call the engine from this test.
@MainActor
final class ReaderRapidTapUITests: XCTestCase {
    func testHorizontalDoubleTapsAdvanceAndReturnToSameText() throws {
        try exerciseDoubleTaps(mode: 0)
    }

    func testCurlDoubleTapsAdvanceAndReturnToSameText() throws {
        try exerciseDoubleTaps(mode: 1)
    }

    private func exerciseDoubleTaps(mode: Int) throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-ui-testing", "-ui-test-reset-navigation", "-ui-test-reading-fixture",
                               "-ui-test-reader-rapid-taps", "-reader.tapZones", "2,2,3,2,1,3,3,3,3",
                               "-bookshelf.openAnimation", "NO", "-search_filterSourceT", "all", "-search_filterResultT", "0",
                               "-app.skin", "refined", "-app.theme", "builtin.refined"]
        app.launchEnvironment["MTSK_UI_TEST_DATABASE"] = "reader-rapid-\(UUID()).sqlite"
        app.launchEnvironment["MTSK_UI_READER_LAYOUT"] = "{\"tr_turnPageType\":\(mode),\"tr_fontSize\":22,\"tr_showProgress\":true,\"tr_showFProgress\":false}"
        app.launchInSimplifiedChinese()
        defer { app.terminate() }
        func tap(_ element: XCUIElement) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                element.exists && element.isEnabled && element.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 22), .completed, element.description)
            element.tap()
        }
        tap(app.buttons["root.search.button"].firstMatch)
        let field = app.textFields["search.keyword.field"].firstMatch
        tap(field)
        field.typeText("C15\n")
        let result = app.buttons["search.result.C15 确定性测试书"].firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 25))
        result.coordinate(withNormalizedOffset: CGVector(dx: 0.10, dy: 0.50)).tap()
        XCTAssertTrue(app.buttons["detail.back.button"].firstMatch.waitForExistence(timeout: 25))
        let catalog = app.buttons["detail.catalog.button"].firstMatch
        let safe = app.windows.firstMatch.frame.insetBy(dx: 0, dy: 70)
        for _ in 0..<8 {
            if catalog.isHittable && safe.contains(CGPoint(x: catalog.frame.midX, y: catalog.frame.midY)) { break }
            app.swipeUp()
        }
        tap(catalog)
        tap(app.descendants(matching: .any)["chapter.row.0"].firstMatch)

        let first = try body(on: 1, in: app)
        let next = app.coordinate(withNormalizedOffset: CGVector(dx: 0.84, dy: 0.50))
        let previous = app.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.50))
        next.doubleTap()
        let third = try body(on: 3, in: app)
        XCTAssertNotEqual(first, third)
        next.doubleTap()
        let fifth = try body(on: 5, in: app)
        XCTAssertNotEqual(third, fifth)
        previous.doubleTap()
        XCTAssertEqual(try body(on: 3, in: app), third)
        previous.doubleTap()
        XCTAssertEqual(try body(on: 1, in: app), first)
    }

    private func body(on page: Int, in app: XCUIApplication) throws -> String {
        let canvas = app.descendants(matching: .any).matching(identifier: "reader.canvas.left")
        let footer = app.descendants(matching: .any).matching(identifier: "reader.progress")
        let bounds = app.windows.firstMatch.frame
        let marker = page == 1 ? "C15 第一章正文" : "翻页样本"
        // Cached controllers can still be in the accessibility tree. Only use
        // the canvas and footer whose midpoints are on screen after the turn.
        let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            let progress = footer.allElementsBoundByIndex.first { bounds.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) && !$0.frame.isEmpty }
            guard progress?.label.hasPrefix("\(page)/") == true else { return false }
            return canvas.allElementsBoundByIndex.contains {
                $0.frame.contains(CGPoint(x: bounds.midX, y: bounds.midY)) && $0.label.contains(marker)
            }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 20), .completed, "Page \(page): \(app.debugDescription)")
        return try XCTUnwrap(canvas.allElementsBoundByIndex.first {
            $0.frame.contains(CGPoint(x: bounds.midX, y: bounds.midY)) && $0.label.contains(marker)
        }?.label)
    }
}
