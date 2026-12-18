import SwiftUI
import UIKit
import CoreText
import Combine

// 「灯下」：封面即画面，山水作底。
//
// 首页、发现、详情整页铺一层淡水墨山水；继续阅读、推荐和详情顶部直接用书的封面铺满，
// 底部压暗放白色宋体书名和陶土色按钮；其余书一律是完整的彩色封面，没有封面的生成布面书。
// 书名与标题用宋体，控件用苹方；唯一强调色是陶土色。正文有七种可换的纸张。
//
// 组件族全部是 `.dengxia` 变体：`isInk` 对它也为真，所以还没单独设计的组件沿用纸墨结构，
// 只取灯下的色板；单独设计过的组件用 `isDengxia` 分支。Pro 专属（`PremiumFeature.premiumThemes`）。

extension AppTheme {
    static let dengxiaID = "builtin.dengxia"

    static let dengxia = AppTheme(
        id: dengxiaID, title: String(localized: "灯下"), base: .refined,
        palette: .dengxia, layout: .dengxia, behavior: .dengxia, tokens: .dengxia,
        requiredFeature: .premiumThemes
    )
}

/// 灯下的原始色值（浅色, 深色「灯下（夜）」）。
enum DengxiaRaw {
    static let canvas: (UInt32, UInt32) = (0xF6F5EF, 0x1B1A18)
    static let surface: (UInt32, UInt32) = (0xFFFFFF, 0x262522)
    static let fill: (UInt32, UInt32) = (0xEDEAE2, 0x2E2C29)
    static let ink: (UInt32, UInt32) = (0x141413, 0xECE9E1)
    static let inkSecondary: (UInt32, UInt32) = (0x6E6D67, 0xA6A39A)
    static let inkTertiary: (UInt32, UInt32) = (0x87867F, 0x75736C)
    static let accent: (UInt32, UInt32) = (0xD97757, 0xE0875F)
    static let danger: (UInt32, UInt32) = (0xB3382A, 0xE2705D)
    static let drawer: (UInt32, UInt32) = (0xF1EFE8, 0x191816)

    static func ui(_ pair: (UInt32, UInt32), alpha: CGFloat = 1) -> UIColor {
        InkPaper.dynamicUI(light: pair.0, lightAlpha: alpha, dark: pair.1, darkAlpha: alpha)
    }
}

extension AppSkinPalette {
    static let dengxia: AppSkinPalette = {
        let r = DengxiaRaw.self
        let raw: [AppSkinColorRole: AppSkinColorRef] = [
            .inkCanvas: .ui(r.ui(r.canvas)), .inkSurface: .ui(r.ui(r.surface)), .inkFill: .ui(r.ui(r.fill)),
            .inkText: .ui(r.ui(r.ink)), .inkTextSecondary: .ui(r.ui(r.inkSecondary)),
            .inkTextTertiary: .ui(r.ui(r.inkTertiary)),
            .inkHairline: .ui(r.ui(r.ink, alpha: 0.09)), .inkOutline: .ui(r.ui(r.ink, alpha: 0.18)),
            .inkAccent: .ui(r.ui(r.accent)), .inkAccentSoft: .ui(InkPaper.dynamicUI(
                light: r.accent.0, lightAlpha: 0.10, dark: r.accent.1, darkAlpha: 0.18)),
            .inkDanger: .ui(r.ui(r.danger)),
            .inkDrawerTop: .ui(r.ui(r.drawer)), .inkDrawerBottom: .ui(r.ui(r.drawer)),
            .inkDrawerCard: .ui(r.ui(r.ink, alpha: 0.05)), .inkDrawerHairline: .ui(r.ui(r.ink, alpha: 0.08)),
            .inkDrawerText: .ui(r.ui(r.ink)),
            .inkChromeForeground: .ui(r.ui(r.ink)), .inkChromePaperBar: .ui(r.ui(r.canvas)),
            .inkChromeGlassTint: .ui(r.ui(r.surface, alpha: 0.94)), .inkChromeWell: .ui(r.ui(r.fill)),
            .inkChromeRim: .ui(r.ui(r.ink, alpha: 0.09)),
        ]
        return AppSkinPalette(base: .refined, overrides: expandingInkLinks(raw, base: .refined))
    }()
}

extension AppSkinTokens {
    static let dengxia: AppSkinTokens = {
        var t = refined
        let clay = AppSkinColor.rgb(217 / 255, 119 / 255, 87 / 255)
        t.accent = clay
        t.readerAccent = clay
        t.buttonOrange = clay
        t.drawerBackground = .rgb(241 / 255, 239 / 255, 232 / 255)
        t.drawerRow = .rgb(233 / 255, 230 / 255, 221 / 255)
        t.hudBackground = .black(opacity: 0.55)
        t.scrim = .black(opacity: 0.18)
        t.buttonRadius = 12
        t.hudRadius = 12
        t.smallRadius = 6
        t.mediumRadius = 12
        t.largeRadius = 16
        t.floatingShadowOpacity = 0.06
        t.floatingShadowRadius = 18
        t.floatingShadowY = 8
        t.topBarTitle = AppSkinFont(size: 18, weight: .medium, design: .default)
        // 按下变淡，不缩放、不回弹。
        t.pressedOpacity = 0.55
        t.pressedScale = 1
        t.animatesPress = true
        t.pressRelease = .easeOut(duration: 0.2)
        t.rowHighlight = Color(uiColor: DengxiaRaw.ui(DengxiaRaw.ink, alpha: 0.05))
        t.rowRelease = .easeOut(duration: 0.22)
        t.standard = .easeOut(duration: 0.26)
        t.spring = .spring(response: 0.34, damping: 0.96)
        t.navigation = .timingCurve(0.32, 0.72, 0, 1, duration: 0.36)
        t.interactiveNavigation = .interactiveSpring(response: 0.36, damping: 0.95, blend: 0.04)
        t.panel = .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.3)
        t.drawer = .timingCurve(0.2, 0.8, 0.2, 1, duration: 0.32)
        return t
    }()
}

extension AppSkinBehavior {
    static let dengxia: AppSkinBehavior = {
        var b = refined
        // 从书里回来时书架要立刻可读，不逐个浮入。
        b.staggeredShelfAppear = false
        return b
    }()
}

extension AppSkinLayout {
    static let dengxia = AppSkinLayout(
        button: .dengxia, rowHighlight: .dengxia, topBarDivider: .dengxia, searchBar: .dengxia,
        pageState: .dengxia, bookCover: .dengxia, bookFeedRow: .dengxia,
        listSurface: .dengxia, hairlineSeparator: .dengxia, drawerPush: .dengxia,
        rootDrawer: .dengxia, homeHeader: .dengxia, drawerSidebar: .dengxia, shelfList: .dengxia,
        shelfCover: .dengxia, shelfPlaceholder: .dengxia, localShelf: .dengxia, discoverTabs: .dengxia,
        discoverCategory: .dengxia, searchScope: .dengxia, searchFooter: .dengxia, bookDetail: .dengxia,
        catalog: .dengxia, sourceSwitchPage: .dengxia, siteManager: .dengxia,
        readerBars: .dengxia, readerTutorial: .dengxia, readerFontDrawer: .dengxia, readerSettings: .dengxia,
        readerChrome: .dengxia
    )
}

// MARK: - 宋体

/// 灯下的书名 / 标题用宋体。iOS 不自带中文衬线字体，华文宋体是苹果的可下载系统字体：
/// 第一次用灯下时在后台下载，下好之前用苹方。下载失败（离线、无空间）不重试，下次启动再试。
@MainActor
final class DengxiaSerif: ObservableObject {
    static let shared = DengxiaSerif()

    /// 可下载的宋体，按偏好排序。
    nonisolated static let candidates = ["STSongti-SC-Regular", "STSong"]
    nonisolated static let boldCandidates = ["STSongti-SC-Bold", "STSongti-SC-Black"]

    @Published private(set) var regularName: String?
    @Published private(set) var boldName: String?
    private var requested = false

    /// 上次下载到的字体文件。系统可下载字体每次启动都要重新登记一次；异步登记赶不上冷启动时
    /// 阅读器预排的首章，所以记下文件位置，下次启动同步登记（失败就退回异步下载）。
    private static let fontPathsKey = "dengxia.serifFontPaths"

    private init() {
        for path in UserDefaults.standard.stringArray(forKey: Self.fontPathsKey) ?? [] {
            let url = URL(fileURLWithPath: path) as CFURL
            CTFontManagerRegisterFontsForURL(url, .process, nil)
        }
        regularName = Self.candidates.first { UIFont(name: $0, size: 12) != nil }
        boldName = Self.boldCandidates.first { UIFont(name: $0, size: 12) != nil }
    }

    /// 灯下启用时调用；已经有了就什么也不做。
    func prepare() {
        guard !requested, regularName == nil || boldName == nil else { return }
        requested = true
        let names = (regularName == nil ? Self.candidates : []) + (boldName == nil ? Self.boldCandidates : [])
        let descriptors = names.map {
            CTFontDescriptorCreateWithAttributes([kCTFontNameAttribute: $0] as CFDictionary)
        } as CFArray
        CTFontDescriptorMatchFontDescriptorsWithProgressHandler(descriptors, nil) { state, _ in
            if state == .didFinish {
                Task { @MainActor in DengxiaSerif.shared.refresh() }
            }
            return true
        }
    }

    private func refresh() {
        regularName = Self.candidates.first { UIFont(name: $0, size: 12) != nil }
        boldName = Self.boldCandidates.first { UIFont(name: $0, size: 12) != nil } ?? regularName
        let paths = Set([regularName, boldName].compactMap { name -> String? in
            guard let name, let font = UIFont(name: name, size: 12) else { return nil }
            return (CTFontCopyAttribute(font as CTFont, kCTFontURLAttribute) as? URL)?.path
        })
        if !paths.isEmpty {
            UserDefaults.standard.set(paths.sorted(), forKey: Self.fontPathsKey)
        }
    }

    func fontName(bold: Bool) -> String? { bold ? (boldName ?? regularName) : regularName }

    /// 不经主线程的查询（阅读器排版在后台线程）：已安装的宋体名。
    nonisolated static func installedName(bold: Bool) -> String? {
        let names = bold ? boldCandidates + candidates : candidates
        return names.first { UIFont(name: $0, size: 12) != nil }
    }
}

private struct DengxiaSerifFontModifier: ViewModifier {
    @ObservedObject private var serif = DengxiaSerif.shared
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let size: CGFloat
    let bold: Bool
    let cap: DynamicTypeSize

    func body(content: Content) -> some View {
        let scaled = AppScaledFont.scaledSize(size, dynamicTypeSize: dynamicTypeSize, cap: cap)
        if let name = serif.fontName(bold: bold) {
            content.font(.custom(name, fixedSize: scaled))
        } else {
            content.font(.system(size: scaled, weight: bold ? .semibold : .regular))
        }
    }
}

extension View {
    /// 灯下的宋体文字（书名、标题、简介）；宋体还没下载好时用苹方。随系统字号放大。
    func dengxiaSerif(size: CGFloat, bold: Bool = false) -> some View {
        modifier(DengxiaSerifFontModifier(size: size, bold: bold, cap: AppScaledFont.contentCap))
    }

    /// 阅读器外框等固定高度区域的宋体。
    func dengxiaChromeSerif(size: CGFloat, bold: Bool = false) -> some View {
        modifier(DengxiaSerifFontModifier(size: size, bold: bold, cap: AppScaledFont.chromeCap))
    }
}

// MARK: - 共用小部件

enum Dengxia {
    /// 当前主题是灯下（任一组件族是 `.dengxia` 即算）。
    static var isActive: Bool { AppSkinLayout.active.homeHeader.isDengxia }

    /// 页面左右留白。
    static let gutter: CGFloat = 22
    /// 进度条：陶土色细线。
    static let progressHeight: CGFloat = 2
}

/// 分区标题：小号字距放宽的灰字，下面一条发丝线。
struct DengxiaSectionLabel: View {
    let title: String
    var trailing: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).kerning(1.2).appFont(size: 12, weight: .medium)
                .foregroundStyle(InkPaper.inkSecondary)
            Spacer(minLength: 8)
            if let trailing {
                Text(trailing).appFont(size: 12).foregroundStyle(InkPaper.inkTertiary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// 陶土色细进度线。
struct DengxiaProgressLine: View {
    let progress: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(InkPaper.hairline)
                Capsule().fill(InkPaper.accent)
                    .frame(width: proxy.size.width * min(max(progress, 0), 1))
            }
        }
        .frame(height: Dengxia.progressHeight)
        .accessibilityHidden(true)
    }
}
