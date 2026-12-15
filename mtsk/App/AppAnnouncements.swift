import Foundation

struct AppAnnouncement: Identifiable, Sendable {
    let id: String
    let title: String
    let publishedOn: String
    let paragraphs: [String]
}

/// 公告与官网地址统一维护；发布新公告时使用新的 ID，已读状态随之更新。
enum AppAnnouncements {
    static let officialWebsiteURL = URL(string: "https://cloudmantoua.top")!
    /// App Store 审核指南 5.1.1(i)：App 内须能找到隐私政策。
    static let privacyPolicyURL = URL(string: "https://cloudmantoua.top/apps/hongjian-moyu/privacy")!
    static let termsOfServiceURL = URL(string: "https://cloudmantoua.top/apps/hongjian-moyu/terms")!
    static let lastReadIDKey = "app.announcements.lastReadID"
    static let current = AppAnnouncement(
        id: "official-website-2026-10-09",
        title: "红笺墨语官方网站",
        publishedOn: "2026-10-09",
        paragraphs: [
            "红笺墨语最新官网地址为 https://cloudmantoua.top。",
            "可通过下方入口访问官网或复制地址。"
        ]
    )
}
