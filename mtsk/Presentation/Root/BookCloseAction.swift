import SwiftUI

/// 阅读页退出时优先交给它：返回 true 表示已由外层负责关闭，
/// 返回 false（或环境里没有）时阅读页照常 `dismiss()`。
struct BookCloseAction {
    let run: @MainActor () -> Bool

    @MainActor
    func callAsFunction() -> Bool { run() }
}

private struct BookCloseActionKey: EnvironmentKey {
    static let defaultValue: BookCloseAction? = nil
}

extension EnvironmentValues {
    var bookCloseAction: BookCloseAction? {
        get { self[BookCloseActionKey.self] }
        set { self[BookCloseActionKey.self] = newValue }
    }
}
