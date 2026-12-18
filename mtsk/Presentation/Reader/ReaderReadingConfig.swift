import Foundation

/// App-wide reading appearance mode. A per-book appearance profile can still
/// override the resolved day/night side, but the mode itself stays global.
enum ReaderDayNightMode: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case system
    case day
    case night

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .day: return "白天"
        case .night: return "夜间"
        }
    }

    func resolvedIsDark(systemIsDark: Bool) -> Bool {
        switch self {
        case .system: return systemIsDark
        case .day: return false
        case .night: return true
        }
    }
}

/// One configurable action in the text-selection toolbar.
enum ReaderSelectionToolbarAction: String, Codable, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case readFromHere
    case copy
    case underline
    case share
    case writeNote
    case configureRole
    case lookupDictionary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .readFromHere: return "从本段听"
        case .copy: return "复制"
        case .underline: return "划线"
        case .share: return "分享"
        case .writeNote: return "写笔记"
        case .configureRole: return "角色"
        case .lookupDictionary: return "词典"
        }
    }

    var systemImage: String {
        switch self {
        case .readFromHere: return "headphones"
        case .copy: return "doc.on.doc"
        case .underline: return "underline"
        case .share: return "square.and.arrow.up"
        case .writeNote: return "square.and.pencil"
        case .configureRole: return "person.wave.2"
        case .lookupDictionary: return "book"
        }
    }

    /// Preserve the accessibility identifiers used by the pre-configuration
    /// selection menu so existing UI automation keeps working.
    var accessibilityIdentifier: String {
        switch self {
        case .readFromHere: return "reader.selection.listen"
        case .copy: return "reader.selection.copy"
        case .underline: return "reader.selection.underline"
        case .share: return "reader.selection.share"
        case .writeNote: return "reader.selection.note"
        case .configureRole: return "reader.selection.role"
        case .lookupDictionary: return "reader.selection.dict"
        }
    }
}

struct ReaderSelectionToolbarConfiguration: Codable, Equatable, Sendable {
    /// Legacy menu order: page one showed the first five actions, the rest
    /// lived behind the chevron. Keeping this order makes the default
    /// configuration visually identical to the old fixed toolbar.
    static let defaultOrder: [ReaderSelectionToolbarAction] = [
        .readFromHere, .copy, .underline, .share, .writeNote,
        .configureRole, .lookupDictionary
    ]
    static let primaryPageCapacity = 5

    var order: [ReaderSelectionToolbarAction]
    var hidden: Set<ReaderSelectionToolbarAction>

    init(order: [ReaderSelectionToolbarAction] = Self.defaultOrder,
         hidden: Set<ReaderSelectionToolbarAction> = []) {
        var seen = Set<ReaderSelectionToolbarAction>()
        var normalized: [ReaderSelectionToolbarAction] = []
        for action in order where seen.insert(action).inserted {
            normalized.append(action)
        }
        for action in Self.defaultOrder where !seen.contains(action) {
            normalized.append(action)
        }
        self.order = normalized
        self.hidden = hidden
    }

    static let `default` = ReaderSelectionToolbarConfiguration()

    var visibleActions: [ReaderSelectionToolbarAction] {
        order.filter { !hidden.contains($0) }
    }

    var primaryPageActions: [ReaderSelectionToolbarAction] {
        Array(visibleActions.prefix(Self.primaryPageCapacity))
    }

    var secondaryPageActions: [ReaderSelectionToolbarAction] {
        Array(visibleActions.dropFirst(Self.primaryPageCapacity))
    }

    var usesSecondaryPage: Bool {
        visibleActions.count > Self.primaryPageCapacity
    }

    func isVisible(_ action: ReaderSelectionToolbarAction) -> Bool {
        !hidden.contains(action)
    }

    mutating func setVisible(_ visible: Bool, for action: ReaderSelectionToolbarAction) {
        if visible { hidden.remove(action) } else { hidden.insert(action) }
    }

    mutating func move(fromOffsets: IndexSet, toOffset: Int) {
        var updated = order
        let moving = fromOffsets.sorted().compactMap { updated.indices.contains($0) ? updated[$0] : nil }
        for index in fromOffsets.sorted(by: >) where updated.indices.contains(index) {
            updated.remove(at: index)
        }
        var destination = toOffset
        for index in fromOffsets.sorted() where index < toOffset {
            destination -= 1
        }
        destination = max(0, min(destination, updated.count))
        updated.insert(contentsOf: moving, at: destination)
        self = ReaderSelectionToolbarConfiguration(order: updated, hidden: hidden)
    }

    private enum CodingKeys: String, CodingKey {
        case order
        case hidden
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawOrder = try container.decodeIfPresent([String].self, forKey: .order)
        let rawHidden = try container.decodeIfPresent([String].self, forKey: .hidden) ?? []
        let decodedOrder = (rawOrder ?? Self.defaultOrder.map(\.rawValue))
            .compactMap(ReaderSelectionToolbarAction.init(rawValue:))
        let decodedHidden = Set(rawHidden.compactMap(ReaderSelectionToolbarAction.init(rawValue:)))
        self.init(order: decodedOrder.isEmpty ? Self.defaultOrder : decodedOrder, hidden: decodedHidden)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(order.map(\.rawValue), forKey: .order)
        try container.encode(hidden.map(\.rawValue).sorted(), forKey: .hidden)
    }
}

enum ReaderSelectionToolbarPreferences {
    static let defaultsKey = "reader.selectionToolbar.config.v1"

    static func load(from defaults: UserDefaults = .standard) -> ReaderSelectionToolbarConfiguration {
        if let data = defaults.data(forKey: defaultsKey),
           let decoded = try? JSONDecoder().decode(ReaderSelectionToolbarConfiguration.self, from: data) {
            return decoded
        }
        if let text = defaults.string(forKey: defaultsKey),
           let data = text.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(ReaderSelectionToolbarConfiguration.self, from: data) {
            return decoded
        }
        return .default
    }

    static func save(_ configuration: ReaderSelectionToolbarConfiguration,
                     to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(configuration),
              let text = String(data: data, encoding: .utf8) else { return }
        defaults.set(text, forKey: defaultsKey)
    }
}

/// Portable reading-settings snapshot used by the JSON import/export entry.
/// It intentionally contains only reading-related state: global typography,
/// per-book schemes, the selection toolbar, and custom reading themes.
struct ReaderReadingConfig: Codable, Equatable {
    static let currentSchemaVersion = 1
    static let bookAppearanceKeyPrefix = "reader.bookAppearance."

    var schemaVersion: Int
    var exportedAt: Date
    var global: Global
    var books: [String: ReaderBookAppearanceProfile]
    var selectionToolbar: ReaderSelectionToolbarConfiguration
    var themes: [Theme]

    struct Global: Codable, Equatable {
        var layout: ReaderLayoutPreferences
        var themeIndex: Int
        var preferredNightThemeIndex: Int?
        var previousThemeIndex: Int
        var dayNightMode: ReaderDayNightMode
        var titleAlignmentRaw: Int
        var typesetStyleRaw: Int
        var fanjianMode: Int
        var iPadDoubleCol: Bool
        var keepScreenOn: Bool
        var autoHideHomeIndicator: Bool
        var turnPageType: Int
        var pageTurnAnimationEnabled: Bool
        var statusBarStatus: Int
        var popGestureType: Int
        var showTime: Bool
        var showBatteryView: Bool
        var showBatteryLabel: Bool
        var showChapterTitle: Bool
        var showChapterProgress: Bool
        var showBookProgress: Bool
        var headerFontSize: Double
        var headerFontWeight: Double

        init(layout: ReaderLayoutPreferences = ReaderLayoutPreferences(),
             themeIndex: Int = 0,
             preferredNightThemeIndex: Int? = nil,
             previousThemeIndex: Int = 0,
             dayNightMode: ReaderDayNightMode = .day,
             titleAlignmentRaw: Int = 0,
             typesetStyleRaw: Int = 0,
             fanjianMode: Int = 0,
             iPadDoubleCol: Bool = false,
             keepScreenOn: Bool = false,
             autoHideHomeIndicator: Bool = true,
             turnPageType: Int = 0,
             pageTurnAnimationEnabled: Bool = true,
             statusBarStatus: Int = 0,
             popGestureType: Int = ReaderPopGestureMode.guarded.rawValue,
             showTime: Bool = false,
             showBatteryView: Bool = false,
             showBatteryLabel: Bool = false,
             showChapterTitle: Bool = false,
             showChapterProgress: Bool = true,
             showBookProgress: Bool = false,
             headerFontSize: Double = 12,
             headerFontWeight: Double = 0) {
            self.layout = layout
            self.themeIndex = themeIndex
            self.preferredNightThemeIndex = preferredNightThemeIndex
            self.previousThemeIndex = previousThemeIndex
            self.dayNightMode = dayNightMode
            self.titleAlignmentRaw = titleAlignmentRaw
            self.typesetStyleRaw = typesetStyleRaw
            self.fanjianMode = fanjianMode
            self.iPadDoubleCol = iPadDoubleCol
            self.keepScreenOn = keepScreenOn
            self.autoHideHomeIndicator = autoHideHomeIndicator
            self.turnPageType = turnPageType
            self.pageTurnAnimationEnabled = pageTurnAnimationEnabled
            self.statusBarStatus = statusBarStatus
            self.popGestureType = popGestureType
            self.showTime = showTime
            self.showBatteryView = showBatteryView
            self.showBatteryLabel = showBatteryLabel
            self.showChapterTitle = showChapterTitle
            self.showChapterProgress = showChapterProgress
            self.showBookProgress = showBookProgress
            self.headerFontSize = headerFontSize
            self.headerFontWeight = headerFontWeight
        }

        private enum CodingKeys: String, CodingKey {
            case layout, themeIndex, preferredNightThemeIndex, previousThemeIndex
            case dayNightMode, titleAlignmentRaw, typesetStyleRaw, fanjianMode, iPadDoubleCol, keepScreenOn
            case autoHideHomeIndicator, turnPageType, pageTurnAnimationEnabled
            case statusBarStatus, popGestureType
            case showTime, showBatteryView, showBatteryLabel
            case showChapterTitle, showChapterProgress, showBookProgress
            case headerFontSize, headerFontWeight
        }

        private enum LegacyCodingKeys: String, CodingKey {
            case autoDarkMode
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            layout = try container.decodeIfPresent(ReaderLayoutPreferences.self, forKey: .layout)
                ?? ReaderLayoutPreferences()
            themeIndex = try container.decodeIfPresent(Int.self, forKey: .themeIndex) ?? 0
            preferredNightThemeIndex = try container.decodeIfPresent(Int.self, forKey: .preferredNightThemeIndex)
            previousThemeIndex = try container.decodeIfPresent(Int.self, forKey: .previousThemeIndex) ?? 0
            let storedMode = try container.decodeIfPresent(String.self, forKey: .dayNightMode)
            let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
            let legacyAutoDark = try legacy.decodeIfPresent(Bool.self, forKey: .autoDarkMode)
            if let storedMode, let mode = ReaderDayNightMode(rawValue: storedMode) {
                dayNightMode = mode
            } else if legacyAutoDark == true {
                dayNightMode = .system
            } else if legacyAutoDark == false {
                dayNightMode = ReaderThemeOption.option(forStorageIndex: themeIndex).isDark ? .night : .day
            } else {
                dayNightMode = ReaderThemeOption.option(forStorageIndex: themeIndex).isDark ? .night : .day
            }
            typesetStyleRaw = try container.decodeIfPresent(Int.self, forKey: .typesetStyleRaw) ?? 0
            titleAlignmentRaw = try container.decodeIfPresent(Int.self, forKey: .titleAlignmentRaw) ?? 0
            fanjianMode = try container.decodeIfPresent(Int.self, forKey: .fanjianMode) ?? 0
            iPadDoubleCol = try container.decodeIfPresent(Bool.self, forKey: .iPadDoubleCol) ?? false
            keepScreenOn = try container.decodeIfPresent(Bool.self, forKey: .keepScreenOn) ?? false
            autoHideHomeIndicator = try container.decodeIfPresent(Bool.self, forKey: .autoHideHomeIndicator) ?? true
            turnPageType = try container.decodeIfPresent(Int.self, forKey: .turnPageType) ?? 0
            pageTurnAnimationEnabled = try container.decodeIfPresent(Bool.self, forKey: .pageTurnAnimationEnabled) ?? true
            statusBarStatus = try container.decodeIfPresent(Int.self, forKey: .statusBarStatus) ?? 0
            popGestureType = try container.decodeIfPresent(Int.self, forKey: .popGestureType)
                ?? ReaderPopGestureMode.guarded.rawValue
            showTime = try container.decodeIfPresent(Bool.self, forKey: .showTime) ?? false
            showBatteryView = try container.decodeIfPresent(Bool.self, forKey: .showBatteryView) ?? false
            showBatteryLabel = try container.decodeIfPresent(Bool.self, forKey: .showBatteryLabel) ?? false
            showChapterTitle = try container.decodeIfPresent(Bool.self, forKey: .showChapterTitle) ?? false
            showChapterProgress = try container.decodeIfPresent(Bool.self, forKey: .showChapterProgress) ?? true
            showBookProgress = try container.decodeIfPresent(Bool.self, forKey: .showBookProgress) ?? false
            headerFontSize = try container.decodeIfPresent(Double.self, forKey: .headerFontSize) ?? 12
            headerFontWeight = try container.decodeIfPresent(Double.self, forKey: .headerFontWeight) ?? 0
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(layout, forKey: .layout)
            try container.encode(themeIndex, forKey: .themeIndex)
            try container.encodeIfPresent(preferredNightThemeIndex, forKey: .preferredNightThemeIndex)
            try container.encode(previousThemeIndex, forKey: .previousThemeIndex)
            try container.encode(dayNightMode, forKey: .dayNightMode)
            try container.encode(titleAlignmentRaw, forKey: .titleAlignmentRaw)
            try container.encode(typesetStyleRaw, forKey: .typesetStyleRaw)
            try container.encode(fanjianMode, forKey: .fanjianMode)
            try container.encode(iPadDoubleCol, forKey: .iPadDoubleCol)
            try container.encode(keepScreenOn, forKey: .keepScreenOn)
            try container.encode(autoHideHomeIndicator, forKey: .autoHideHomeIndicator)
            try container.encode(turnPageType, forKey: .turnPageType)
            try container.encode(pageTurnAnimationEnabled, forKey: .pageTurnAnimationEnabled)
            try container.encode(statusBarStatus, forKey: .statusBarStatus)
            try container.encode(popGestureType, forKey: .popGestureType)
            try container.encode(showTime, forKey: .showTime)
            try container.encode(showBatteryView, forKey: .showBatteryView)
            try container.encode(showBatteryLabel, forKey: .showBatteryLabel)
            try container.encode(showChapterTitle, forKey: .showChapterTitle)
            try container.encode(showChapterProgress, forKey: .showChapterProgress)
            try container.encode(showBookProgress, forKey: .showBookProgress)
            try container.encode(headerFontSize, forKey: .headerFontSize)
            try container.encode(headerFontWeight, forKey: .headerFontWeight)
        }
    }

    struct Theme: Codable, Equatable {
        var originalStorageIndex: Int
        var title: String
        var xmsDataBase64: String
        var backgroundHex: String?
        var textHex: String?
        var secondaryHex: String?
    }

    init(schemaVersion: Int = ReaderReadingConfig.currentSchemaVersion,
         exportedAt: Date = Date(),
         global: Global,
         books: [String: ReaderBookAppearanceProfile] = [:],
         selectionToolbar: ReaderSelectionToolbarConfiguration = .default,
         themes: [Theme] = []) {
        self.schemaVersion = schemaVersion
        self.exportedAt = exportedAt
        self.global = global
        self.books = books
        self.selectionToolbar = selectionToolbar
        self.themes = themes
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, exportedAt, global, books, selectionToolbar, themes
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case version
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let legacyVersion = try legacy.decodeIfPresent(Int.self, forKey: .version)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion)
            ?? legacyVersion ?? 0
        exportedAt = try container.decodeIfPresent(Date.self, forKey: .exportedAt)
            ?? Date(timeIntervalSince1970: 0)
        global = try container.decodeIfPresent(Global.self, forKey: .global) ?? Global()
        books = try container.decodeIfPresent([String: ReaderBookAppearanceProfile].self, forKey: .books) ?? [:]
        selectionToolbar = try container.decodeIfPresent(ReaderSelectionToolbarConfiguration.self,
                                                          forKey: .selectionToolbar) ?? .default
        themes = try container.decodeIfPresent([Theme].self, forKey: .themes) ?? []
        if schemaVersion < Self.currentSchemaVersion {
            schemaVersion = Self.currentSchemaVersion
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(exportedAt, forKey: .exportedAt)
        try container.encode(global, forKey: .global)
        try container.encode(books, forKey: .books)
        try container.encode(selectionToolbar, forKey: .selectionToolbar)
        try container.encode(themes, forKey: .themes)
    }

    /// Rewrites custom-theme references after a portable import gives themes
    /// new local storage indices. Built-in indices are not in `mapping` and
    /// therefore stay untouched.
    func remappingThemeIndices(_ mapping: [Int: Int]) -> ReaderReadingConfig {
        guard !mapping.isEmpty else { return self }
        var copy = self
        copy.global.themeIndex = mapping[copy.global.themeIndex] ?? copy.global.themeIndex
        if let preferred = copy.global.preferredNightThemeIndex {
            copy.global.preferredNightThemeIndex = mapping[preferred] ?? preferred
        }
        copy.global.previousThemeIndex = mapping[copy.global.previousThemeIndex] ?? copy.global.previousThemeIndex
        for (bookID, var profile) in copy.books {
            for isDark in [false, true] {
                var variant = profile[isDark]
                variant.themeIndex = mapping[variant.themeIndex] ?? variant.themeIndex
                profile[isDark] = variant
            }
            copy.books[bookID] = profile
        }
        return copy
    }
}

struct ReaderReadingConfigApplyResult: Equatable {
    var bookProfileCount: Int
    var warnings: [String]
}

enum ReaderReadingConfigCodec {
    static func encode(_ config: ReaderReadingConfig) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(config)
    }

    static func decode(_ data: Data) throws -> ReaderReadingConfig {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(ReaderReadingConfig.self, from: data)
    }

    @MainActor
    static func capture(preferences: ReaderPreferencesStore,
                        defaults: UserDefaults = .standard,
                        themes: [ReaderReadingConfig.Theme] = []) -> ReaderReadingConfig {
        let global = ReaderReadingConfig.Global(
            layout: preferences.globalReadingLayoutSnapshot(),
            themeIndex: preferences.themeIndex,
            preferredNightThemeIndex: preferences.preferredNightThemeIndex,
            previousThemeIndex: preferences.previousThemeIndex,
            dayNightMode: preferences.dayNightMode,
            titleAlignmentRaw: preferences.titleAlignmentRaw,
            typesetStyleRaw: preferences.typesetStyle.rawValue,
            fanjianMode: preferences.fanjianMode,
            iPadDoubleCol: preferences.iPadDoubleCol,
            keepScreenOn: preferences.keepScreenOn,
            autoHideHomeIndicator: preferences.autoHideHomeIndicator,
            turnPageType: preferences.turnPageType,
            pageTurnAnimationEnabled: preferences.pageTurnAnimationEnabled,
            statusBarStatus: preferences.statusBarStatus,
            popGestureType: preferences.popGestureType,
            showTime: preferences.showTime,
            showBatteryView: preferences.showBatteryView,
            showBatteryLabel: preferences.showBatteryLabel,
            showChapterTitle: preferences.showChapterTitle,
            showChapterProgress: preferences.showChapterProgress,
            showBookProgress: preferences.showBookProgress,
            headerFontSize: preferences.headerFontSize,
            headerFontWeight: preferences.headerFontWeight
        )
        var books: [String: ReaderBookAppearanceProfile] = [:]
        for key in defaults.dictionaryRepresentation().keys
            where key.hasPrefix(ReaderReadingConfig.bookAppearanceKeyPrefix) {
            let bookID = String(key.dropFirst(ReaderReadingConfig.bookAppearanceKeyPrefix.count))
            guard !bookID.isEmpty,
                  let data = defaults.data(forKey: key),
                  let profile = try? JSONDecoder().decode(ReaderBookAppearanceProfile.self, from: data) else {
                continue
            }
            books[bookID] = profile
        }
        return ReaderReadingConfig(
            global: global,
            books: books,
            selectionToolbar: ReaderSelectionToolbarPreferences.load(from: defaults),
            themes: themes
        )
    }

    /// Applies a decoded config to `UserDefaults`. Returns how many per-book
    /// schemes were written plus any non-fatal problems.
    @MainActor
    static func apply(_ config: ReaderReadingConfig, to defaults: UserDefaults = .standard) -> ReaderReadingConfigApplyResult {
        var warnings: [String] = []
        let global = config.global
        global.layout.persist(to: defaults)
        defaults.set(true, forKey: ReaderPreferencesStore.Key.marginsAreExtraSpace)
        defaults.set(global.themeIndex, forKey: ReaderPreferencesStore.Key.themeIndex)
        if let preferred = global.preferredNightThemeIndex {
            defaults.set(preferred, forKey: ReaderPreferencesStore.Key.preferredNightTheme)
        } else {
            defaults.removeObject(forKey: ReaderPreferencesStore.Key.preferredNightTheme)
        }
        defaults.set(global.previousThemeIndex, forKey: ReaderPreferencesStore.Key.previousThemeIndex)
        defaults.set(global.dayNightMode.rawValue, forKey: ReaderPreferencesStore.Key.dayNightMode)
        defaults.set(global.dayNightMode == .system, forKey: ReaderPreferencesStore.Key.autoDarkMode)
        defaults.set(global.titleAlignmentRaw, forKey: ReaderPreferencesStore.Key.titleAlignmentRaw)
        defaults.set(global.typesetStyleRaw, forKey: ReaderPreferencesStore.Key.typesetStyle)
        defaults.set(global.fanjianMode, forKey: ReaderPreferencesStore.Key.fanjianMode)
        defaults.set(global.iPadDoubleCol, forKey: ReaderPreferencesStore.Key.iPadDoubleCol)
        defaults.set(global.keepScreenOn, forKey: ReaderPreferencesStore.Key.keepScreenOn)
        defaults.set(global.autoHideHomeIndicator, forKey: ReaderPreferencesStore.Key.autoHideHomeIndicator)
        defaults.set(global.turnPageType, forKey: ReaderPreferencesStore.Key.turnPageType)
        defaults.set(global.pageTurnAnimationEnabled, forKey: ReaderPreferencesStore.Key.pageTurnAnimationEnabled)
        defaults.set(global.statusBarStatus, forKey: ReaderPreferencesStore.Key.statusBarStatus)
        defaults.set(global.popGestureType, forKey: ReaderPreferencesStore.Key.popGestureType)
        defaults.set(global.showTime, forKey: ReaderPreferencesStore.Key.showTime)
        defaults.set(global.showBatteryView, forKey: ReaderPreferencesStore.Key.showBatteryView)
        defaults.set(global.showBatteryLabel, forKey: ReaderPreferencesStore.Key.showBatteryLabel)
        defaults.set(global.showChapterTitle, forKey: ReaderPreferencesStore.Key.showChapterTitle)
        defaults.set(global.showChapterProgress, forKey: ReaderPreferencesStore.Key.showChapterProgress)
        defaults.set(global.showBookProgress, forKey: ReaderPreferencesStore.Key.showBookProgress)
        defaults.set(global.headerFontSize, forKey: ReaderPreferencesStore.Key.headerFontSize)
        defaults.set(global.headerFontWeight, forKey: ReaderPreferencesStore.Key.headerFontWeight)

        let existingBookKeys = defaults.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(ReaderReadingConfig.bookAppearanceKeyPrefix) }
        for key in existingBookKeys {
            defaults.removeObject(forKey: key)
        }
        var written = 0
        for (bookID, profile) in config.books where !bookID.isEmpty {
            do {
                let data = try JSONEncoder().encode(profile)
                defaults.set(data, forKey: ReaderReadingConfig.bookAppearanceKeyPrefix + bookID)
                written += 1
            } catch {
                warnings.append("单书方案「\(bookID)」写入失败：\(error.localizedDescription)")
            }
        }
        ReaderSelectionToolbarPreferences.save(config.selectionToolbar, to: defaults)
        return ReaderReadingConfigApplyResult(bookProfileCount: written, warnings: warnings)
    }
}
