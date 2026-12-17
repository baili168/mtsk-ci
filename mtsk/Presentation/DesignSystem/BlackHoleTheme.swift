import SwiftUI
import UIKit

/// 可跟随系统，也可在外观设置中固定日间 / 夜间。
enum BlackHoleAppearance: String, CaseIterable, Identifiable {
    case system, day, night
    static let defaultsKey = "blackHole.appearance"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return String(localized: "跟随系统")
        case .day: return String(localized: "日间")
        case .night: return String(localized: "夜间")
        }
    }
    var colorScheme: ColorScheme? {
        switch self { case .system: return nil; case .day: return .light; case .night: return .dark }
    }
    static func stored(_ rawValue: String) -> Self { Self(rawValue: rawValue) ?? .system }
}

enum BlackHoleStyle {
    static let accent = adaptive(0x7D4E5E, 0xE7C0FA)
    static let buttonText = adaptive(0xFFF8F2, 0x21122E)
    static func adaptive(_ day: UInt32, _ night: UInt32) -> Color {
        Color(uiColor: InkPaper.dynamicUI(light: day, dark: night))
    }
    static func color(_ hex: UInt32) -> Color { Color(uiColor: ui(hex)) }
    static func ui(_ hex: UInt32, alpha: CGFloat = 1) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 255) / 255,
                green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }
}

extension AppSkinPalette {
    static let blackHole: AppSkinPalette = {
        func c(_ day: UInt32, _ night: UInt32, _ alpha: CGFloat = 1) -> AppSkinColorRef {
            .ui(InkPaper.dynamicUI(light: day, lightAlpha: alpha, dark: night, darkAlpha: alpha))
        }
        let raw: [AppSkinColorRole: AppSkinColorRef] = [
            .inkCanvas: c(0xF7EEE3, 0x0D0C16), .inkSurface: c(0xFFF9F0, 0x21192F), .inkFill: c(0xEFDFD9, 0x2D2340),
            .inkText: c(0x362623, 0xF6EDF9), .inkTextSecondary: c(0x705C57, 0xBBB1CA), .inkTextTertiary: c(0x77625D, 0xA69BB8),
            .inkHairline: c(0x947763, 0xB9A8CE, 0.20), .inkOutline: c(0x9F6276, 0xDCB9FF, 0.24),
            .inkAccent: c(0x7D4E5E, 0xE7C0FA), .inkAccentSoft: c(0x7D4E5E, 0xE7C0FA, 0.12), .inkDanger: c(0xA44032, 0xEF9B8C),
            .inkDrawerTop: c(0xF4E9DE, 0x161122), .inkDrawerBottom: c(0xF4E9DE, 0x161122),
            .inkDrawerCard: c(0x7D4E5E, 0xE7C0FA, 0.09), .inkDrawerHairline: c(0x947763, 0xB9A8CE, 0.15),
            .inkDrawerText: c(0x362623, 0xF6EDF9), .inkChromeForeground: c(0x362623, 0xF6EDF9),
            .inkChromePaperBar: c(0xF7EEE3, 0x0D0C16), .inkChromeGlassTint: c(0xFFF9F0, 0x21192F, 0.96),
            .inkChromeWell: c(0xEFDFD9, 0x2D2340), .inkChromeRim: c(0x947763, 0xB9A8CE, 0.16)
        ]
        return AppSkinPalette(base: .refined, overrides: expandingInkLinks(raw, base: .refined))
    }()
}

extension AppSkinLayout {
    static let blackHole: AppSkinLayout = {
        var layout = refined
        layout.homeHeader = .blackHole
        layout.drawerSidebar = .blackHole
        layout.shelfCover = .blackHole
        layout.bookCover = .blackHole
        layout.bookDetail = .blackHole
        layout.discoverTabs = .blackHole
        return layout
    }()
}

extension AppSkinBehavior {
    static let blackHole: AppSkinBehavior = {
        var behavior = refined
        behavior.staggeredShelfAppear = false
        return behavior
    }()
}

extension AppSkinTokens {
    static let blackHole: AppSkinTokens = {
        var tokens = refined
        let gold = AppSkinColor.rgb(219 / 255, 173 / 255, 118 / 255)
        tokens.accent = gold
        tokens.readerAccent = gold
        tokens.buttonOrange = gold
        tokens.drawerBackground = .rgb(16 / 255, 17 / 255, 20 / 255)
        tokens.drawerRow = .rgb(28 / 255, 27 / 255, 26 / 255)
        tokens.scrim = .black(opacity: 0.45)
        tokens.rowHighlight = BlackHoleStyle.accent.opacity(0.09)
        tokens.pressedScale = 0.98
        tokens.floatingShadowOpacity = 0.25
        return tokens
    }()
}
