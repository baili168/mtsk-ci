import Foundation

/// 完整备份里的书源订阅。结构对应 `source_feeds` / `source_feed_files` /
/// `source_subscriptions` 三张表；恢复时按地址合并，不保存本机 UUID。
struct BackupSourceSubscription: Codable, Equatable, Sendable {
    struct File: Codable, Equatable, Sendable {
        struct Binding: Codable, Equatable, Sendable {
            /// 恢复时按源身份映射到本机 alias。
            let alias: String
            let nativeKey: String
            let revision: String
            let checkedAt: Date?
            let updatedAt: Date?
            let lastError: String?
            let available: Int?

            init(
                alias: String,
                nativeKey: String,
                revision: String,
                checkedAt: Date? = nil,
                updatedAt: Date? = nil,
                lastError: String? = nil,
                available: Int? = nil
            ) {
                self.alias = alias
                self.nativeKey = nativeKey
                self.revision = revision
                self.checkedAt = checkedAt
                self.updatedAt = updatedAt
                self.lastError = lastError
                self.available = available
            }
        }

        let remoteKey: String
        let address: String
        let customName: String?
        let checkedAt: Date?
        let updatedAt: Date?
        let lastError: String?
        let available: Int?
        let bindings: [Binding]

        init(
            remoteKey: String,
            address: String,
            customName: String? = nil,
            checkedAt: Date? = nil,
            updatedAt: Date? = nil,
            lastError: String? = nil,
            available: Int? = nil,
            bindings: [Binding] = []
        ) {
            self.remoteKey = remoteKey
            self.address = address
            self.customName = customName
            self.checkedAt = checkedAt
            self.updatedAt = updatedAt
            self.lastError = lastError
            self.available = available
            self.bindings = bindings
        }
    }

    let address: String
    let kind: String
    let enabled: Bool
    var files: [File]

    init(address: String, kind: String, enabled: Bool, files: [File]) {
        self.address = address
        self.kind = kind
        self.enabled = enabled
        self.files = files
    }
}

/// 订阅恢复只报告数量，不在日志或提示里带出地址。
struct SourceSubscriptionRestoreResult: Equatable, Sendable {
    let restoredFeeds: Int
    let restoredFiles: Int
    let restoredBindings: Int
    let skippedBindings: Int

    static let empty = SourceSubscriptionRestoreResult(
        restoredFeeds: 0, restoredFiles: 0, restoredBindings: 0, skippedBindings: 0
    )
}
