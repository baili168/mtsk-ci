import Foundation

/// 更新历史只记录订阅更新/回退前后真正变化过的规则版本。
enum SourceUpdateHistoryKind: String, Equatable, Sendable {
    case update
    case rollback
}

enum SourceUpdateHistoryPolicy {
    /// 每个书源最多保留的版本数；更旧的版本在同一事务里裁掉。
    static let limitPerSource = 20
}

/// UI 列表用的轻量行，不携带数 MB 的规则 JSON。
struct SourceUpdateHistoryEntry: Identifiable, Equatable, Sendable {
    let id: UUID
    let sourceID: String
    let sourceName: String
    let createdAt: Date
    let ruleUpdatedAt: Date
    let reason: String
    let kind: SourceUpdateHistoryKind

    var isRollback: Bool { kind == .rollback }
}

/// 写入历史表的完整快照；只在事务内部使用。
struct SourceUpdateHistorySnapshot: Sendable {
    let sourceID: String
    let sourceName: String
    let rawJSON: String
    let normalizedJSON: String
    let ruleUpdatedAt: Date
    let reason: String
    let kind: SourceUpdateHistoryKind
}

struct SourceUpdateRollbackResult: Sendable {
    let alias: String
    let sourceName: String
    let restoredUpdatedAt: Date
    let message: String
}
