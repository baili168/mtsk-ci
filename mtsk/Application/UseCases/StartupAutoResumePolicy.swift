import Foundation

enum StartupAutoResumeTarget: Equatable, Sendable {
    case online(bookID: String, sourceID: String, locator: ReaderLocator?)
    case local(bookID: String)
}

/// 启动自动续读的纯决策逻辑：开关关闭、已有恢复的导航栈、正在处理外部打开时都不抢路由；
/// 在线与本地书按最近阅读时间取一条。
enum StartupAutoResumePolicy {
    static func shouldAttempt(
        enabled: Bool,
        alreadyAttempted: Bool,
        hasRestoredNavigation: Bool,
        hasPendingExternalOpen: Bool
    ) -> Bool {
        enabled && !alreadyAttempted && !hasRestoredNavigation && !hasPendingExternalOpen
    }

    static func preferredTarget(online: ReadingProgressEntry?, localBook: LocalBook?) -> StartupAutoResumeTarget? {
        let onlineDate = online?.updatedAt ?? .distantPast
        let localDate = localBook?.lastReadAt ?? .distantPast
        guard onlineDate > .distantPast || localDate > .distantPast else { return nil }

        if let online, onlineDate >= localDate {
            let rawSourceID = online.locator?.sourceID ?? ""
            let locatorSourceID = rawSourceID.trimmingCharacters(in: .whitespacesAndNewlines)
            return .online(
                bookID: online.bookID,
                sourceID: locatorSourceID.isEmpty
                    ? ReadingDataHealth.sourceID(from: online.bookID)
                    : locatorSourceID,
                locator: online.locator
            )
        }
        if let localBook {
            return .local(bookID: localBook.id)
        }
        return nil
    }
}
