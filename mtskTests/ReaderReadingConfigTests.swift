import XCTest
@testable import mtsk

final class ReaderReadingConfigTests: XCTestCase {
    private func makeDefaults() throws -> UserDefaults {
        let suite = "reader-reading-config-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testSelectionToolbarDefaultMatchesLegacyMenuPages() {
        let configuration = ReaderSelectionToolbarConfiguration.default
        XCTAssertEqual(
            configuration.primaryPageActions.map(\.rawValue),
            ["readFromHere", "copy", "underline", "share", "writeNote"]
        )
        XCTAssertEqual(
            configuration.secondaryPageActions.map(\.rawValue),
            ["configureRole", "lookupDictionary"]
        )
        XCTAssertTrue(configuration.usesSecondaryPage)
    }

    func testSelectionToolbarConfigurationPersistsAndNormalizes() throws {
        let defaults = try makeDefaults()
        var configuration = ReaderSelectionToolbarConfiguration.default
        configuration.setVisible(false, for: .share)
        configuration.move(fromOffsets: IndexSet(integer: 0), toOffset: 3)
        ReaderSelectionToolbarPreferences.save(configuration, to: defaults)

        XCTAssertEqual(ReaderSelectionToolbarPreferences.load(from: defaults), configuration)

        defaults.set(
            #"{"order":["copy","bogus","copy"],"hidden":["bogus2","share"]}"#,
            forKey: ReaderSelectionToolbarPreferences.defaultsKey
        )
        let migrated = ReaderSelectionToolbarPreferences.load(from: defaults)
        XCTAssertEqual(migrated.order.count, ReaderSelectionToolbarAction.allCases.count)
        XCTAssertEqual(Array(migrated.order.prefix(2)), [.copy, .readFromHere])
        XCTAssertTrue(migrated.hidden.contains(.share))
        XCTAssertEqual(Set(migrated.order), Set(ReaderSelectionToolbarAction.allCases))
    }

    @MainActor
    func testReadingConfigRoundTripsGlobalBooksAndToolbar() throws {
        let sourceDefaults = try makeDefaults()
        let store = ReaderPreferencesStore(defaults: sourceDefaults)
        store.fontSize = 27
        store.lineSpacing = 9
        store.dayNightMode = .night
        store.themeIndex = 11
        store.showChapterProgress = false
        store.headerFontWeight = 2

        let profile = ReaderBookAppearanceProfile(
            enabled: true,
            mode: .night,
            day: .init(themeIndex: 0, layout: ReaderLayoutPreferences()),
            night: .init(themeIndex: 11, layout: ReaderLayoutPreferences())
        )
        sourceDefaults.set(
            try JSONEncoder().encode(profile),
            forKey: ReaderReadingConfig.bookAppearanceKeyPrefix + "demo-book"
        )
        let toolbar = ReaderSelectionToolbarConfiguration(
            order: [.copy, .underline, .share],
            hidden: [.configureRole]
        )
        ReaderSelectionToolbarPreferences.save(toolbar, to: sourceDefaults)

        let config = ReaderReadingConfigCodec.capture(preferences: store, defaults: sourceDefaults)
        XCTAssertEqual(config.global.layout.fontSize, 27)
        XCTAssertEqual(config.global.dayNightMode, .night)
        XCTAssertEqual(try XCTUnwrap(config.books["demo-book"]), profile)
        XCTAssertEqual(config.selectionToolbar, toolbar)

        let decoded = try ReaderReadingConfigCodec.decode(try ReaderReadingConfigCodec.encode(config))
        let targetDefaults = try makeDefaults()
        let result = ReaderReadingConfigCodec.apply(decoded, to: targetDefaults)
        XCTAssertEqual(result.bookProfileCount, 1)

        let reloaded = ReaderPreferencesStore(defaults: targetDefaults)
        XCTAssertEqual(reloaded.fontSize, 27)
        XCTAssertEqual(reloaded.lineSpacing, 9)
        XCTAssertEqual(reloaded.dayNightMode, .night)
        XCTAssertEqual(reloaded.themeIndex, 11)
        XCTAssertFalse(reloaded.showChapterProgress)
        XCTAssertEqual(reloaded.headerFontWeight, 2)
        let storedProfileData = try XCTUnwrap(
            targetDefaults.data(forKey: ReaderReadingConfig.bookAppearanceKeyPrefix + "demo-book")
        )
        let decodedProfile = try JSONDecoder().decode(ReaderBookAppearanceProfile.self, from: storedProfileData)
        XCTAssertEqual(decodedProfile, profile)
        XCTAssertEqual(ReaderSelectionToolbarPreferences.load(from: targetDefaults), toolbar)
    }

    func testVersionZeroPayloadMigratesMissingTypographyAndToolbarFields() throws {
        let json = #"""
        {
          "schemaVersion": 0,
          "global": {
            "themeIndex": 11,
            "layout": {"fontSize": 28, "lineSpacing": 12}
          },
          "books": {
            "online-book::demo": {
              "enabled": true,
              "mode": "night",
              "day": {"themeIndex": 0, "layout": {"fontSize": 20}},
              "night": {"themeIndex": 11, "layout": {"fontSize": 22}}
            }
          },
          "selectionToolbar": {
            "order": ["copy", "underline", "notARealAction", "copy"],
            "hidden": ["share"]
          }
        }
        """#
        let config = try ReaderReadingConfigCodec.decode(Data(json.utf8))

        XCTAssertEqual(config.schemaVersion, ReaderReadingConfig.currentSchemaVersion)
        XCTAssertEqual(config.global.layout.fontSize, 28)
        XCTAssertEqual(config.global.layout.lineSpacing, 12)
        XCTAssertEqual(config.global.layout.horizontalPadding, 20)
        XCTAssertEqual(config.global.dayNightMode, .night)

        let book = try XCTUnwrap(config.books["online-book::demo"])
        XCTAssertEqual(book.night.layout.fontSize, 22)
        XCTAssertEqual(book.day.layout.horizontalPadding, 20)
        XCTAssertEqual(book.day.layout.paragraphSpacing, 14)

        XCTAssertEqual(
            config.selectionToolbar.order,
            [.copy, .underline, .readFromHere, .share, .writeNote, .configureRole, .lookupDictionary]
        )
        XCTAssertTrue(config.selectionToolbar.hidden.contains(.share))
    }

    @MainActor
    func testLegacyAutoDarkModeAndDarkThemeMigrateToDayNightMode() throws {
        let autoDefaults = try makeDefaults()
        autoDefaults.set(true, forKey: "tr_autoDarkModel")
        XCTAssertEqual(ReaderPreferencesStore(defaults: autoDefaults).dayNightMode, .system)

        let darkDefaults = try makeDefaults()
        darkDefaults.set(11, forKey: "reader.theme.index")
        XCTAssertEqual(ReaderPreferencesStore(defaults: darkDefaults).dayNightMode, .night)
    }

    func testThemeIndexRemappingAlsoUpdatesBookVariants() throws {
        let profile = ReaderBookAppearanceProfile(
            enabled: true,
            mode: .system,
            day: .init(themeIndex: -1, layout: ReaderLayoutPreferences()),
            night: .init(themeIndex: -2, layout: ReaderLayoutPreferences())
        )
        let config = ReaderReadingConfig(
            global: ReaderReadingConfig.Global(themeIndex: -1, preferredNightThemeIndex: -2, previousThemeIndex: -1),
            books: ["book": profile]
        )
        let remapped = config.remappingThemeIndices([-1: -10, -2: -11])
        XCTAssertEqual(remapped.global.themeIndex, -10)
        XCTAssertEqual(try XCTUnwrap(remapped.global.preferredNightThemeIndex), -11)
        XCTAssertEqual(remapped.global.previousThemeIndex, -10)
        let remappedBook = try XCTUnwrap(remapped.books["book"])
        XCTAssertEqual(remappedBook.day.themeIndex, -10)
        XCTAssertEqual(remappedBook.night.themeIndex, -11)
    }

    func testCatalogEdgeSwipeBackPolicy() {
        XCTAssertTrue(CatalogEdgeSwipeBackPolicy.shouldDismiss(translation: 96, predictedEndTranslation: 96))
        XCTAssertTrue(CatalogEdgeSwipeBackPolicy.shouldDismiss(translation: 40, predictedEndTranslation: 190))
        XCTAssertFalse(CatalogEdgeSwipeBackPolicy.shouldDismiss(translation: 40, predictedEndTranslation: 90))
    }
}
