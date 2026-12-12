//
//  CloudSyncMergePolicy.swift
//  mtsk
//
//  CloudKit 多端同步 PR7：合并策略只有一条规则——时间戳更新的一方赢；纯函数，
//  不碰仓库、不碰网络，方便单测覆盖边界（本地从未同步过、远端和本地一样新等）。
//
//  阅读进度不需要这个策略：SQLiteProgressRepository.save() 本身的 SQL 已经带了
//  `WHERE excluded.updated_at >= reading_progress.updated_at` 守卫，旧数据写不进去。
//  划线/笔记没有这层数据库守卫（笔记需要支持任意字段被覆盖更新），所以拉取远端划线时
//  要在写入前用这里的判断先比一遍。
//

#if !SELF_SIGNED_FULL_ACCESS
import Foundation

enum CloudSyncMergePolicy {
    /// 要不要把这条远端记录写进本地：本地从来没有这条记录（nil）就直接接受；
    /// 否则只在远端确实更新时接受，本地更新或并列时保留本地（不做无意义的重写）。
    static func shouldAcceptRemote(localUpdatedAt: Date?, remoteUpdatedAt: Date) -> Bool {
        guard let localUpdatedAt else { return true }
        return remoteUpdatedAt > localUpdatedAt
    }

    /// 要不要把这条本地记录推送上云：从没推过就推；否则只在本地确实比上次推送的版本更新时才推，
    /// 避免同一条记录在没有变化时被反复放进推送队列。
    static func shouldPushLocal(localUpdatedAt: Date, lastPushedUpdatedAt: Date?) -> Bool {
        guard let lastPushedUpdatedAt else { return true }
        return localUpdatedAt > lastPushedUpdatedAt
    }
}
#endif
