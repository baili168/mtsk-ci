//
//  DrawerSidebar.swift
//  mtsk
//
//  Extracted from RootView for better maintainability
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

enum DrawerMenuItem: Identifiable, Hashable {
    case readingHistory
    case cloudBackup
    case siteManager
    case coverMode
    case defaultShelf
    case customShelf(BookshelfCustomGroup)
    case selectBooks
    case manageGroups
    case announcement
    case about
    case settings

    var id: String {
        switch self {
        case .readingHistory: return "readingHistory"
        case .cloudBackup: return "cloudBackup"
        case .siteManager: return "siteManager"
        case .coverMode: return "coverMode"
        case .defaultShelf: return "defaultShelf"
        case .customShelf(let group): return "customShelf.\(group.id)"
        case .selectBooks: return "selectBooks"
        case .manageGroups: return "manageGroups"
        case .announcement: return "announcement"
        case .about: return "about"
        case .settings: return "settings"
        }
    }
}

struct DrawerSidebar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage(AppAnnouncements.lastReadIDKey) var lastReadAnnouncementID = ""
    let isCoverMode: Bool
    let selectedShelf: BookshelfShelfSelection
    let defaultShelfCount: Int
    let customGroups: [BookshelfCustomGroup]
    let customShelfCounts: [String: Int]
    /// 抽屉拉出进度（0 收起 … 1 全开），新版用来做分组视差；经典不读。
    var revealProgress: CGFloat = 1
    let onTapItem: (DrawerMenuItem) -> Void

    var shelfMenuItems: [DrawerMenuItem] {
        [.defaultShelf] + customGroups.map { .customShelf($0) } + [.manageGroups]
    }

    /// 三组菜单，组间留出底色间隔（香色抽屉）。
    /// 「多选书籍」「书封模式」已在书架顶部操作区提供，这里不再重复。
    private var menuGroups: [[DrawerMenuItem]] {
        [
            [.readingHistory, .cloudBackup, .siteManager],
            shelfMenuItems,
            [.about, .settings]
        ]
    }

    var body: some View {
        // 经典、纸墨在本文件；灯下、黑洞在 DrawerSidebar+Dengxia.swift / DrawerSidebar+BlackHole.swift。
        switch DrawerSidebarAppearanceKind.active {
        case .classic: classicBody
        case .ink: inkBody
        case .dengxia: dengxiaBody
        case .blackHole: blackHoleBody
        }
    }

    // 以下三个灯下、黑洞抽屉共用（两个主题文件都会调用）。
    func dengxiaCount(for item: DrawerMenuItem) -> Int? {
        switch item {
        case .defaultShelf: return defaultShelfCount
        case .customShelf(let group): return customShelfCounts[group.id, default: 0]
        default: return nil
        }
    }

    func dengxiaTitle(for item: DrawerMenuItem) -> String {
        switch item {
        case .defaultShelf: return String(localized: "默认书架")
        case .customShelf(let group): return group.name
        default: return title(for: item)
        }
    }

    func dengxiaSymbol(for item: DrawerMenuItem) -> String {
        switch item {
        case .defaultShelf: return "books.vertical"
        case .customShelf: return "folder"
        case .selectBooks: return "checklist"
        case .manageGroups: return "folder.badge.plus"
        case .siteManager: return "globe"
        case .readingHistory: return "clock.arrow.circlepath"
        case .cloudBackup: return "icloud"
        case .coverMode: return "square.grid.2x2"
        case .settings: return "slider.horizontal.3"
        case .announcement: return "bell"
        case .about: return "info.circle"
        }
    }

    private var classicBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 首行上沿与首页导航栏下沿对齐。
            Color.clear
                .frame(height: topSpacerHeight)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(menuGroups.enumerated()), id: \.offset) { groupIndex, group in
                        if groupIndex > 0 {
                            Color.clear
                                .frame(height: XiangseStyle.drawerGroupGap)
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(group.enumerated()), id: \.element.id) { index, item in
                                row(for: item)
                                if index < group.count - 1 {
                                    Rectangle()
                                        .fill(Color.black.opacity(0.28))
                                        .frame(height: 0.5)
                                }
                            }
                        }
                    }
                }
                // Leave room below the last button for the home indicator.
                .padding(.bottom, AppControlMetrics.homeBarHeight)
            }
            .accessibilityIdentifier("drawer.menu.scroll")
        }
        .background(XiangseStyle.drawerBackground)
        .ignoresSafeArea()
    }

    private func row(for item: DrawerMenuItem) -> some View {
        Button {
            AppHaptics.light()
            onTapItem(item)
        } label: {
            HStack(spacing: AppSpacing.small) {
                Text(title(for: item))
                    .appFont(size: 18)
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(1)
                    .truncationMode(.middle)
                // 参考截图：「默认书架 (4本) ✓」，勾紧跟文字、白色。
                if isChecked(item) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.92))
                }
                Spacer(minLength: 0)
                if item == .announcement, lastReadAnnouncementID != AppAnnouncements.current.id {
                    Text("新")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.accentColor, in: Capsule())
                }
            }
            .padding(.horizontal, AppSpacing.large)
            .frame(maxWidth: .infinity, minHeight: XiangseStyle.drawerRowHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(DrawerRowButtonStyle())
        .accessibilityIdentifier("drawer.\(item.id)")
        .accessibilityAddTraits(isChecked(item) ? .isSelected : [])
    }


    // MARK: - 新版「纸墨」抽屉

    /// 行高、组间距、文字起点都与经典相同；每组变成内缩 10pt 的圆角卡片，行内再缩 10pt，
    /// 所以文字仍在距左缘 20pt 处。
    private var inkBody: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear
                .frame(height: topSpacerHeight)

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(menuGroups.enumerated()), id: \.offset) { groupIndex, group in
                        if groupIndex > 0 {
                            Color.clear
                                .frame(height: XiangseStyle.drawerGroupGap)
                        }
                        VStack(spacing: 0) {
                            ForEach(Array(group.enumerated()), id: \.element.id) { index, item in
                                inkRow(for: item)
                                if index < group.count - 1 {
                                    Rectangle()
                                        .fill(InkPaper.drawerHairline)
                                        .frame(height: 0.5)
                                        .padding(.leading, AppSpacing.small + 2)
                                }
                            }
                        }
                        .background(InkPaper.drawerCard)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.white.opacity(0.05), lineWidth: 0.5)
                        )
                        .padding(.horizontal, AppSpacing.small + 2)
                        // 视差：越靠下的组跟手越慢，拉出时有层次地滑入。
                        .offset(x: reduceMotion ? 0 : -26 * (1 - revealProgress) * (1 + 0.4 * CGFloat(groupIndex)))
                        .opacity(0.35 + 0.65 * revealProgress)
                    }
                }
                .padding(.bottom, AppControlMetrics.homeBarHeight)
            }
            .accessibilityIdentifier("drawer.menu.scroll")
        }
        .background {
            ZStack {
                LinearGradient(colors: [InkPaper.drawerTop, InkPaper.drawerBottom],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [InkPaper.accent.opacity(0.16), .clear],
                               center: .topLeading, startRadius: 0, endRadius: 360)
            }
            .ignoresSafeArea()
        }
        .ignoresSafeArea()
    }

    private func inkRow(for item: DrawerMenuItem) -> some View {
        let checked = isChecked(item)
        // 书封模式是开关：只打勾。书架是单选：用朱砂短条 + 浅色底片标出「当前所在」，不再重复打勾。
        let isToggle = item == .coverMode
        let marksCurrent = checked && !isToggle
        return Button {
            AppHaptics.light()
            onTapItem(item)
        } label: {
            HStack(spacing: AppSpacing.small) {
                Text(title(for: item))
                    .appFont(size: 18, weight: checked ? .semibold : .regular)
                    .foregroundStyle(InkPaper.drawerText.opacity(checked ? 1 : 0.88))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if checked && isToggle {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(InkPaper.accent)
                        .transition(.scale.combined(with: .opacity))
                }
                Spacer(minLength: 0)
                if item == .announcement, lastReadAnnouncementID != AppAnnouncements.current.id {
                    Text("新")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(LinearGradient(colors: [InkPaper.accent.opacity(0.9), InkPaper.accent],
                                                     startPoint: .top, endPoint: .bottom))
                        )
                        .shadow(color: InkPaper.accent.opacity(0.45), radius: 4, x: 0, y: 1)
                }
            }
            .padding(.horizontal, AppSpacing.small + 2)
            .frame(maxWidth: .infinity, minHeight: XiangseStyle.drawerRowHeight, alignment: .leading)
            // 当前书架：仅在左缘保留一枚朱砂短条，不再铺整栏灰底。
            .overlay(alignment: .leading) {
                if marksCurrent {
                    Capsule(style: .continuous)
                        .fill(InkPaper.accent)
                        .frame(width: 3, height: 20)
                        .padding(.leading, 3)
                        .shadow(color: InkPaper.accent.opacity(0.5), radius: 4, x: 0, y: 0)
                        .transition(.scale(scale: 0.4, anchor: .center).combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : InkPaper.selectionSpring, value: checked)
            .contentShape(Rectangle())
        }
        .buttonStyle(InkDrawerRowButtonStyle())
        .accessibilityIdentifier("drawer.\(item.id)")
        .accessibilityAddTraits(checked ? .isSelected : [])
    }

    var topSpacerHeight: CGFloat {
        #if canImport(UIKit)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let window = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.flatMap(\.windows).first
        return (window?.safeAreaInsets.top ?? 20) + AppControlMetrics.homeBarHeight
        #else
        return 20 + AppControlMetrics.homeBarHeight
        #endif
    }

    func isChecked(_ item: DrawerMenuItem) -> Bool {
        switch item {
        case .coverMode:
            return isCoverMode
        case .defaultShelf:
            return selectedShelf == .primary
        case .customShelf(let group):
            return selectedShelf == .custom(group.id)
        default:
            return false
        }
    }

    private func title(for item: DrawerMenuItem) -> String {
        switch item {
        case .readingHistory:
            return String(localized: "阅读足迹")
        case .cloudBackup:
            return PremiumBuildPolicy.current == .selfSigned ? String(localized: "备份与恢复") : String(localized: "云备份")
        case .siteManager:
            return String(localized: "站点管理")
        case .coverMode:
            return String(localized: "书封模式")
        case .defaultShelf:
            return String(localized: "默认书架 (\(defaultShelfCount)本)")
        case .customShelf(let group):
            return "\(group.name) (\(customShelfCounts[group.id, default: 0])本)"
        case .selectBooks:
            return String(localized: "多选书籍")
        case .manageGroups:
            return String(localized: "新建或管理书架")
        case .announcement:
            return String(localized: "公告")
        case .about:
            return String(localized: "关于我们")
        case .settings:
            return String(localized: "设置")
        }
    }
}

/// 抽屉行按下：行底提亮一档（UIKit 深色列表选中态）。
private struct DrawerRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.white.opacity(0.08) : Color.clear)
            .background(XiangseStyle.drawerRow)
    }
}

/// 新版抽屉行按下：卡片内提亮，松手弹簧淡出。
private struct InkDrawerRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Color.white.opacity(configuration.isPressed ? 0.09 : 0))
            .animation(configuration.isPressed ? nil : .spring(response: 0.3, dampingFraction: 0.85),
                       value: configuration.isPressed)
    }
}
