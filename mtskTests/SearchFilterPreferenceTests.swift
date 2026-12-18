import Foundation
import XCTest
@testable import mtsk

final class SearchFilterPreferenceTests: XCTestCase {
    func testPreferenceRoundTripsAndUsesSharedKeys() throws {
        let suite = "SearchFilterPreferenceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(SearchFilterPreferences.sourceTypeKey, "search_filterSourceT")
        XCTAssertEqual(SearchFilterPreferences.resultFilterKey, "search_filterResultT")

        SearchFilterPreferences(sourceType: .comic, resultFilter: .containsKeyword).save(to: defaults)
        XCTAssertEqual(
            SearchFilterPreferences.load(from: defaults),
            SearchFilterPreferences(sourceType: .comic, resultFilter: .containsKeyword)
        )
    }

    func testMissingAndInvalidValuesFallBackWithoutLosingTheOtherField() throws {
        let suite = "SearchFilterPreferenceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(SearchFilterPreferences.load(from: defaults).sourceType, .all)
        XCTAssertEqual(SearchFilterPreferences.load(from: defaults).resultFilter, .noFilter)

        defaults.set("comic", forKey: SearchFilterPreferences.sourceTypeKey)
        defaults.set("not-a-filter", forKey: SearchFilterPreferences.resultFilterKey)
        let preferences = SearchFilterPreferences.load(from: defaults)
        XCTAssertEqual(preferences.sourceType, .comic)
        XCTAssertEqual(preferences.resultFilter, .noFilter)
    }
}
