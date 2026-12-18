import Foundation

struct ReaderBookAppearanceScope: Equatable {
    let bookID: String
    let systemIsDark: Bool

    static func onlineBookID(_ bookID: String) -> String { "online-book::" + bookID }
}

struct ReaderBookAppearanceProfile: Codable, Equatable {
    enum Mode: String, Codable, CaseIterable {
        case system, day, night

        var title: String {
            switch self {
            case .system: return String(localized: "跟随系统")
            case .day: return String(localized: "固定白天")
            case .night: return String(localized: "固定夜间")
            }
        }

        func isDark(systemIsDark: Bool) -> Bool {
            switch self {
            case .system: return systemIsDark
            case .day: return false
            case .night: return true
            }
        }
    }

    struct Variant: Codable, Equatable {
        var themeIndex: Int
        var layout: ReaderLayoutPreferences

        init(themeIndex: Int, layout: ReaderLayoutPreferences) {
            self.themeIndex = themeIndex
            self.layout = layout
        }

        private enum CodingKeys: String, CodingKey {
            case themeIndex
            case layout
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            themeIndex = try container.decodeIfPresent(Int.self, forKey: .themeIndex) ?? 0
            layout = try container.decodeIfPresent(ReaderLayoutPreferences.self, forKey: .layout)
                ?? ReaderLayoutPreferences()
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(themeIndex, forKey: .themeIndex)
            try container.encode(layout, forKey: .layout)
        }
    }

    var enabled: Bool
    var mode: Mode
    var day: Variant
    var night: Variant

    private enum CodingKeys: String, CodingKey {
        case enabled
        case mode
        case day
        case night
    }

    init(enabled: Bool, mode: Mode, day: Variant, night: Variant) {
        self.enabled = enabled
        self.mode = mode
        self.day = day
        self.night = night
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        mode = try container.decodeIfPresent(Mode.self, forKey: .mode) ?? .system
        day = try container.decodeIfPresent(Variant.self, forKey: .day)
            ?? Variant(themeIndex: 0, layout: ReaderLayoutPreferences())
        night = try container.decodeIfPresent(Variant.self, forKey: .night)
            ?? Variant(themeIndex: 11, layout: ReaderLayoutPreferences())
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(mode, forKey: .mode)
        try container.encode(day, forKey: .day)
        try container.encode(night, forKey: .night)
    }

    subscript(isDark: Bool) -> Variant {
        get { isDark ? night : day }
        set {
            if isDark { night = newValue }
            else { day = newValue }
        }
    }
}

struct ReaderBookAppearanceDraft: Identifiable {
    let bookID: String
    let systemIsDark: Bool
    let profileAtOpen: ReaderBookAppearanceProfile?
    var profile: ReaderBookAppearanceProfile
    var id: String { bookID }
}
