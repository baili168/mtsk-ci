import Foundation

/// 「文本阅读界面长按选择文字」开关。
///
/// 开关存放在 `tr_useLongPress`（旧版本写入 `tr_longPressSelectText`，启动时迁移）。
/// 两个阅读内核（分页 / 滚动）都从这里读取，避免设置页改了以后内核仍然挂着长按手势。
enum ReaderLongPressSelectionPreference {
    static let defaultsKey = "tr_useLongPress"
    static let legacyDefaultsKey = "tr_longPressSelectText"

    static var isEnabled: Bool {
        readEnabled(in: .standard)
    }

    static func readEnabled(in defaults: UserDefaults) -> Bool {
        if let value = defaults.object(forKey: defaultsKey) as? Bool {
            return value
        }
        // 冷启动时 RootView 的迁移可能还没跑到阅读页；直接兼容旧 key 一次。
        if let legacyValue = defaults.object(forKey: legacyDefaultsKey) as? Bool {
            return legacyValue
        }
        return true
    }

    /// 设置页可能就在阅读页上方打开；返回的 token 由调用方在 deinit 释放。
    @discardableResult
    static func observe(_ handler: @escaping @MainActor (Bool) -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                handler(isEnabled)
            }
        }
    }
}
