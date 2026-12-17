//
//  ReaderThemePreset.swift
//  mtsk
//
//  Created by Codex on 2026/5/5.
//

import SwiftUI

struct ReaderThemeOption: Identifiable, Equatable {
    let id: String
    let title: String
    let textColor: Color
    let subTextColor: Color
    let fallbackBackgroundColor: Color
    let isDark: Bool
    let storageIndex: Int
    let shouldTileImage: Bool
    var customImageFileName: String? = nil
    var customBundledImageName: String? = nil
    var backgroundStyle: ReaderBackgroundStyle? = nil
    var isCustom = false
    /// 背景图叠在底色上的浓度（0.1…1）。nil 表示按默认：深色主题压到 `defaultDarkImageOpacity`，浅色主题原样。
    var imageOpacity: Double? = nil

    /// 基础配色沿用原有纸张效果，装饰纸纹和带图片的自定义背景需要 Pro。
    var requiresProWallpaper: Bool {
        customImageFileName != nil || customBundledImageName != nil || Self.decorativeTextureIDs.contains(id)
    }

    private static let decorativeTextureIDs: Set<String> = ["theme_bg5", "theme_bg7", "theme_bg8"]

    /// 深色主题下背景图的默认浓度：图案被底色吃掉一半，正文不会被高对比纹理干扰。
    static let defaultDarkImageOpacity = 0.5

    var effectiveImageOpacity: Double {
        min(max(imageOpacity ?? (isDark ? Self.defaultDarkImageOpacity : 1), 0.1), 1)
    }

    static func == (lhs: ReaderThemeOption, rhs: ReaderThemeOption) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.textColor == rhs.textColor
            && lhs.subTextColor == rhs.subTextColor && lhs.fallbackBackgroundColor == rhs.fallbackBackgroundColor
            && lhs.backgroundStyle == rhs.backgroundStyle && lhs.customImageFileName == rhs.customImageFileName
            && lhs.customBundledImageName == rhs.customBundledImageName
            && lhs.isDark == rhs.isDark && lhs.imageOpacity == rhs.imageOpacity
    }

    static let presets: [ReaderThemeOption] = [
        ReaderThemeOption(
            id: "theme_bg1",
            title: "白色",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.96, green: 0.96, blue: 0.95),
            isDark: false,
            storageIndex: 0,
            shouldTileImage: true
        ),
        ReaderThemeOption(
            id: "theme_bg3",
            title: "浅黄",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.96, green: 0.92, blue: 0.78),
            isDark: false,
            storageIndex: 4,
            shouldTileImage: true
        ),
        ReaderThemeOption(
            id: "theme_bg4",
            title: "浅绿",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.86, green: 0.93, blue: 0.82),
            isDark: false,
            storageIndex: 5,
            shouldTileImage: true
        ),
        ReaderThemeOption(
            id: "theme_bg5",
            title: "纹理",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.95, green: 0.94, blue: 0.90),
            isDark: false,
            storageIndex: 6,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_bg6",
            title: "深色",
            textColor: darkText,
            subTextColor: darkSubText,
            fallbackBackgroundColor: Color(red: 0.11, green: 0.12, blue: 0.13),
            isDark: true,
            storageIndex: 2,
            shouldTileImage: true
        ),
        ReaderThemeOption(
            id: "theme_bg7",
            title: "木质纹理",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.81, green: 0.65, blue: 0.45),
            isDark: false,
            storageIndex: 7,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_bg8",
            title: "纹理",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.93, green: 0.93, blue: 0.91),
            isDark: false,
            storageIndex: 8,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_yangpizhi",
            title: "羊皮纸",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 217/255, green: 194/255, blue: 149/255),
            isDark: false,
            storageIndex: 3,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_shushi",
            title: "舒适",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 170/255, green: 191/255, blue: 210/255),
            isDark: false,
            storageIndex: 9,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_huyanlv",
            title: "护眼绿",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 187/255, green: 214/255, blue: 191/255),
            isDark: false,
            storageIndex: 1,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_yanhui",
            title: "烟灰",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 224/255, green: 223/255, blue: 219/255),
            isDark: false,
            storageIndex: 10,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_yejian",
            title: "夜间",
            textColor: darkText,
            subTextColor: darkSubText,
            fallbackBackgroundColor: Color(red: 0.08, green: 0.09, blue: 0.10),
            isDark: true,
            storageIndex: 11,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_baitian",
            title: "白天",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.98, green: 0.98, blue: 0.97),
            isDark: false,
            storageIndex: 12,
            shouldTileImage: false
        ),
        // 13–19 是灯下的纸张（13–15 沿用原来的存储索引，选过它们的用户直接看到新纸）。
        // 纸纹都是整页大图（等比例铺满），字色、页眉色和纸配套，不会出现看不清的组合。
        paper("theme_dengxia_paper", "宣纸", index: 13, image: "ReaderPaperXuan",
              text: (42, 38, 34), sub: (150, 144, 133), base: (246, 240, 228)),
        paper("theme_clear_landscape", "远山", index: 14, image: "ReaderPaperYuanshan",
              text: (42, 38, 34), sub: (150, 144, 133), base: (246, 240, 228)),
        paper("theme_dengxia_night", "灯下", index: 15, image: "ReaderPaperDengxia",
              text: (217, 201, 174), sub: (138, 117, 88), base: (36, 28, 21), dark: true),
        paper("theme_dengxia_bamboo", "竹纸", index: 16, image: "ReaderPaperZhu",
              text: (58, 48, 36), sub: (150, 134, 106), base: (238, 226, 196)),
        paper("theme_dengxia_celadon", "青瓷", index: 17, image: "ReaderPaperQingci",
              text: (44, 58, 49), sub: (122, 140, 128), base: (226, 234, 224)),
        paper("theme_dengxia_letter", "红笺", index: 18, image: "ReaderPaperHongjian",
              text: (59, 37, 32), sub: (160, 110, 98), base: (247, 232, 222)),
        paper("theme_dengxia_ink", "夜墨", index: 19, image: "ReaderPaperYemo",
              text: (189, 184, 172), sub: (111, 107, 99), base: (30, 29, 27), dark: true)
    ]

    /// 灯下主题下的日 / 夜阅读主题。
    static let dengxiaPaperID = "theme_dengxia_paper"
    static let dengxiaNightID = "theme_dengxia_night"
    /// 灯下的全部纸张，按阅读器背景面板里的顺序。
    static let dengxiaPaperIDs = [
        dengxiaPaperID, "theme_dengxia_bamboo", "theme_dengxia_celadon", "theme_clear_landscape",
        "theme_dengxia_letter", "theme_dengxia_ink", dengxiaNightID
    ]

    // Keep the old paper IDs reserved for older backups. Never reuse their
    // storage indices for a new preset or change a custom (negative) index.
    static func canonicalStorageIndex(_ index: Int) -> Int {
        switch index {
        case 20, 22, 23: return 12
        case 21, 24, 25: return 11
        default: return index
        }
    }

    private static func paper(_ id: String, _ title: String, index: Int, image: String,
                              text: (Double, Double, Double), sub: (Double, Double, Double),
                              base: (Double, Double, Double), dark: Bool = false) -> ReaderThemeOption {
        func color(_ c: (Double, Double, Double)) -> Color { Color(red: c.0 / 255, green: c.1 / 255, blue: c.2 / 255) }
        return ReaderThemeOption(
            id: id, title: title, textColor: color(text), subTextColor: color(sub),
            fallbackBackgroundColor: color(base), isDark: dark, storageIndex: index, shouldTileImage: false,
            customBundledImageName: image, backgroundStyle: .fill, imageOpacity: 1
        )
    }

    static func option(forStorageIndex index: Int) -> ReaderThemeOption {
        let resolved = canonicalStorageIndex(index)
        return presets.first(where: { $0.storageIndex == resolved }) ?? presets[0]
    }

    /// These bundled assets are framed thumbnail swatches with transparent margins, not page textures.
    /// Scaling one to fill the page blows its border up into bands, so the page uses the solid color instead.
    /// `theme_yejian` / `theme_bg6` ship a 1-bit placeholder pattern; tiled across the page it shows as visible
    /// blocks, so the dark themes also draw their solid fallback color instead of the texture.
    static let swatchOnlyAssetNames: Set<String> = [
        "theme_yangpizhi", "theme_shushi", "theme_huyanlv", "theme_yanhui", "theme_yejian", "theme_bg6"
    ]

    var selectedAssetName: String? {
        switch id {
        case "theme_yangpizhi", "theme_shushi", "theme_huyanlv", "theme_yanhui":
            return "\(id)_sl"
        default:
            return nil
        }
    }

    private static let lightText = Color.black.opacity(0.86)
    private static let lightSubText = Color.black.opacity(0.45)
    private static let darkText = Color(red: 0.88, green: 0.89, blue: 0.90)
    private static let darkSubText = Color.white.opacity(0.62)
}
