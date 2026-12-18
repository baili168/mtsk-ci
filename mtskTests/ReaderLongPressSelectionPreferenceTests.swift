import Foundation
import XCTest
@testable import mtsk

final class ReaderLongPressSelectionPreferenceTests: XCTestCase {
    func testDefaultsToEnabledAndPrefersTheCurrentKey() throws {
        let suite = "ReaderLongPressSelectionPreferenceTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertTrue(ReaderLongPressSelectionPreference.readEnabled(in: defaults))

        defaults.set(false, forKey: ReaderLongPressSelectionPreference.legacyDefaultsKey)
        XCTAssertFalse(ReaderLongPressSelectionPreference.readEnabled(in: defaults))

        defaults.set(true, forKey: ReaderLongPressSelectionPreference.defaultsKey)
        XCTAssertTrue(ReaderLongPressSelectionPreference.readEnabled(in: defaults))
        defaults.set(false, forKey: ReaderLongPressSelectionPreference.defaultsKey)
        XCTAssertFalse(ReaderLongPressSelectionPreference.readEnabled(in: defaults))
    }
}
