import Foundation
import SwiftUI

/// 一套完整的 App 界面主题：内置的经典 / 纸墨，或用户导入的主题（基于其中一套再覆盖）。
///
/// 不可变；切换主题就是换一个实例。所有 `AppSkin*.active` 都从 `AppTheme.current` 取值。
final class AppTheme: @unchecked Sendable {
    /// 内置主题用 `builtin.*`；导入主题用清单里的 `id`。
    let id: String
    let title: String
    /// 基础皮肤：没有覆盖的项都取它的值。
    let base: AppSkin
    let palette: AppSkinPalette
    let layout: AppSkinLayout
    let behavior: AppSkinBehavior
    let tokens: AppSkinTokens
    /// 内置的付费主题（灯下）启用前要检查的权益；免费主题为 nil。导入的主题另由 `themeImport` 把关。
    let requiredFeature: PremiumFeature?

    init(id: String, title: String, base: AppSkin, palette: AppSkinPalette,
         layout: AppSkinLayout, behavior: AppSkinBehavior, tokens: AppSkinTokens,
         requiredFeature: PremiumFeature? = nil) {
        self.id = id
        self.title = title
        self.base = base
        self.palette = palette
        self.layout = layout
        self.behavior = behavior
        self.tokens = tokens
        self.requiredFeature = requiredFeature
    }

    var isBuiltin: Bool { Self.builtinIDs.contains(id) }

    // MARK: - 内置

    static let classic = AppTheme(
        id: "builtin.classic", title: AppSkin.classic.title, base: .classic,
        palette: .classic, layout: .classic, behavior: .classic, tokens: .classic
    )

    static let refined = AppTheme(
        id: "builtin.refined", title: AppSkin.refined.title, base: .refined,
        palette: .refined, layout: .refined, behavior: .refined, tokens: .refined
    )

    static let builtins: [AppTheme] = [classic, refined, dengxia]
    private static let builtinIDs: Set<String> = Set(builtins.map(\.id))

    static func builtin(_ skin: AppSkin) -> AppTheme {
        switch skin {
        case .classic: return classic
        case .refined: return refined
        }
    }

    static func builtin(id: String) -> AppTheme? {
        builtins.first { $0.id == canonicalID(id) }
    }

    /// Keep these reserved IDs readable for upgrades without listing them as selectable themes.
    static let blackHoleID = "builtin.blackhole"
    static let yelanID = "builtin.yelan"

    static func canonicalID(_ id: String) -> String {
        switch id {
        case retiredClearID: return dengxiaID
        case blackHoleID, yelanID: return refined.id
        default: return id
        }
    }

    // MARK: - 当前主题

    private static let storage = LockedTheme()

    /// 静态 token 也会被 UIKit 和后台读到，所以用锁（iOS 15 没有 OSAllocatedUnfairLock）。
    static var current: AppTheme {
        get { storage.read() }
        set { storage.write(newValue) }
    }

    private final class LockedTheme: @unchecked Sendable {
        private let lock = NSLock()
        private var value = AppTheme.builtin(AppSkin.persisted(in: .standard))

        func read() -> AppTheme {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func write(_ theme: AppTheme) {
            lock.lock()
            defer { lock.unlock() }
            value = theme
        }
    }
}
