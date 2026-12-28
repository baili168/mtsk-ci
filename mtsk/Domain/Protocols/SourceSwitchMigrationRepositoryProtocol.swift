//
//  SourceSwitchMigrationRepositoryProtocol.swift
//  mtsk
//
//  Created by Codex on 2026/9/10.
//

import Foundation

/// 换源迁移持久化负载
struct SourceSwitchMigrationPayload: Sendable {
    let previousBookID: String?
    let targetProgress: ReadingProgressEntry
    let targetExtra: BookExtraEntry?
    let overwriteTarget: Bool
    /// 为 true 时，即使允许覆盖也要在同一事务内复核目标仍非书架记录；
    /// 用于“观察到 transient 目标后自动覆盖”与普通提交，显式用户确认
    /// 覆盖时为 false。TOCTOU 下被提升的目标会以冲突失败整体回滚。
    let requireTargetNotBookshelf: Bool

    init(
        previousBookID: String? = nil,
        targetProgress: ReadingProgressEntry,
        targetExtra: BookExtraEntry? = nil,
        overwriteTarget: Bool = false,
        requireTargetNotBookshelf: Bool = false
    ) {
        self.previousBookID = previousBookID
        self.targetProgress = targetProgress
        self.targetExtra = targetExtra
        self.overwriteTarget = overwriteTarget
        self.requireTargetNotBookshelf = requireTargetNotBookshelf
    }
}

/// 换源目标已存在状态：区分书架记录与临时阅读记录
enum SourceSwitchTargetStatus: String, Equatable, Sendable {
    /// 目标无任何进度/扩展记录
    case none
    /// 目标仅有临时阅读进度（in_bookshelf == false）
    case transient
    /// 目标已有书架记录（进度 in_bookshelf != 0，或 book_extra 存在）
    case bookshelf
}

/// 换源专用原子持久化迁移仓储协议
protocol SourceSwitchMigrationRepositoryProtocol: Sendable {
    /// 检查目标书源状态：仅书架记录视为冲突，临时记录不阻塞换源
    func checkTargetStatus(targetBookID: String) async throws -> SourceSwitchTargetStatus

    /// 检查目标书源是否已经在书架中存在进度或扩展记录
    func checkTargetExists(targetBookID: String) async throws -> Bool

    /// 执行换源迁移原子事务：写入目标记录，清理旧记录
    func commitMigration(_ payload: SourceSwitchMigrationPayload) async throws

    /// 原子 transient 替换事务：校验目标非书架、覆盖已有 transient
    /// 目标、写入新目标、仅当旧记录同为 transient 时清理旧记录。
    /// 任一步失败整体回滚，调用方不得在事务外再做 try? 清理。
    /// overwriteTarget 为 true 时对应用户显式确认覆盖：跳过书架守卫，
    /// 在同一事务内无条件删除目标行（进度与扩展）后再写入。
    func commitTransientReplacement(
        previousBookID: String?,
        targetProgress: ReadingProgressEntry,
        overwriteTarget: Bool
    ) async throws

    /// “打开现有书籍”完成换源后，删除原书源遗留的书架记录（进度、扩展、漫画进度）。
    func deleteReplacedShelfEntry(bookID: String, replacedBy targetID: String) async throws
}

extension SourceSwitchMigrationRepositoryProtocol {
    func checkTargetExists(targetBookID: String) async throws -> Bool {
        try await checkTargetStatus(targetBookID: targetBookID) == .bookshelf
    }
}
