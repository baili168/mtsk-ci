import Foundation

private struct SourceSubscriptionBackupFileRecord {
    let id: String
    let feedID: String
    let remoteKey: String
}

private struct SourceSubscriptionBackupBindingRecord {
    let fileID: String
    let feedID: String
    let feedAddress: String
    let remoteKey: String
    let nativeKey: String
    let revision: String
}

extension SQLiteSourceRepository {
    /// 完整备份必须保留订阅关系；任何一张订阅表读不出来都按整份备份失败处理，
    /// 不能生成一份“看起来完整、实际没有订阅”的快照。
    func fetchSourceSubscriptionsForBackup() async throws -> [BackupSourceSubscription] {
        try await database.withTransaction { db in
            guard try !db.query("PRAGMA table_info(source_feeds);").isEmpty else {
                // Build 34 以前的库没有当前订阅表；不要碰仅用于迁移隔离的旧表。
                return [BackupSourceSubscription]()
            }
            // Build 35/36 的表可能还没有 enabled / custom_name；先做幂等补列，
            // 否则一份旧库的完整备份会因为缺列直接失败。
            try db.ensureSourceSubscriptions()
            guard try !db.query("PRAGMA table_info(source_feed_files);").isEmpty,
                  try !db.query("PRAGMA table_info(source_subscriptions);").isEmpty else {
                throw ReaderError.storageFailure("书源订阅表结构不完整，未生成不完整的备份。")
            }

            let fileRows = try db.query("""
                SELECT p.id AS feed_id, p.address AS feed_address, p.kind AS feed_kind, p.enabled AS feed_enabled,
                       f.id AS file_id, f.remote_key, f.address AS file_address, f.custom_name,
                       f.checked_at, f.updated_at, f.last_error, f.available
                FROM source_feeds p JOIN source_feed_files f ON f.feed_id = p.id
                ORDER BY p.address, p.id, f.remote_key, f.id;
                """)
            let bindingRows = try db.query("""
                SELECT file_id, source_id, native_key, revision, checked_at, updated_at, last_error, available
                FROM source_subscriptions ORDER BY file_id, source_id;
                """)

            var bindingsByFile: [String: [BackupSourceSubscription.File.Binding]] = [:]
            var fileIDs = Set<String>()
            for row in fileRows {
                let fileID = row.string("file_id")
                guard !fileID.isEmpty else {
                    throw ReaderError.storageFailure("书源订阅文件缺少标识，未生成不完整的备份。")
                }
                fileIDs.insert(fileID)
            }
            for row in bindingRows {
                let fileID = row.string("file_id")
                let alias = row.string("source_id")
                guard fileIDs.contains(fileID), !alias.isEmpty else {
                    throw ReaderError.storageFailure("书源订阅绑定缺少所属文件或书源，未生成不完整的备份。")
                }
                bindingsByFile[fileID, default: []].append(
                    BackupSourceSubscription.File.Binding(
                        alias: alias,
                        nativeKey: row.string("native_key"),
                        revision: row.string("revision"),
                        checkedAt: row.optionalDouble("checked_at").map(Date.init(timeIntervalSince1970:)),
                        updatedAt: row.optionalDouble("updated_at").map(Date.init(timeIntervalSince1970:)),
                        lastError: row.optionalString("last_error"),
                        available: row.optionalDouble("available").map { Int($0) }
                    )
                )
            }

            var feeds: [BackupSourceSubscription] = []
            var feedIndexByID: [String: Int] = [:]
            for row in fileRows {
                let feedID = row.string("feed_id")
                let fileID = row.string("file_id")
                let feedAddress = row.string("feed_address")
                guard !feedID.isEmpty, !feedAddress.isEmpty else {
                    throw ReaderError.storageFailure("书源订阅缺少地址，未生成不完整的备份。")
                }
                let file = BackupSourceSubscription.File(
                    remoteKey: row.string("remote_key"),
                    address: row.string("file_address"),
                    customName: row.optionalString("custom_name"),
                    checkedAt: row.optionalDouble("checked_at").map(Date.init(timeIntervalSince1970:)),
                    updatedAt: row.optionalDouble("updated_at").map(Date.init(timeIntervalSince1970:)),
                    lastError: row.optionalString("last_error"),
                    available: row.optionalDouble("available").map { Int($0) },
                    bindings: bindingsByFile[fileID] ?? []
                )
                if let index = feedIndexByID[feedID] {
                    feeds[index].files.append(file)
                } else {
                    feedIndexByID[feedID] = feeds.count
                    feeds.append(
                        BackupSourceSubscription(
                            address: feedAddress,
                            kind: row.string("feed_kind"),
                            enabled: row.integer("feed_enabled") != 0,
                            files: [file]
                        )
                    )
                }
            }
            return feeds
        }
    }

    /// 在一个事务里重建订阅。若本机书源已绑定到另一个更新地址（或同一地址下的
    /// 另一个 native key），保留本机绑定并跳过该条，绝不静默改绑；没有落地的
    /// 新建 feed 会一并删除，避免留下空订阅。
    func restoreSourceSubscriptions(
        _ subscriptions: [BackupSourceSubscription],
        aliases: [String: String]
    ) async throws -> SourceSubscriptionRestoreResult {
        guard !subscriptions.isEmpty else { return .empty }
        return try await database.withTransaction { db in
            try db.ensureSourceSubscriptions()

            let sourceRows = try db.query("SELECT alias FROM sources;")
            let localAliases = Set(sourceRows.map { $0.string("alias") })
            var feedByAddress: [String: String] = [:]
            let feedRows = try db.query("SELECT id, address FROM source_feeds;")
            for row in feedRows {
                feedByAddress[row.string("address")] = row.string("id")
            }
            var fileByFeedKey: [String: SourceSubscriptionBackupFileRecord] = [:]
            let fileRows = try db.query("SELECT id, feed_id, remote_key FROM source_feed_files;")
            for row in fileRows {
                let record = SourceSubscriptionBackupFileRecord(
                    id: row.string("id"),
                    feedID: row.string("feed_id"),
                    remoteKey: row.string("remote_key")
                )
                fileByFeedKey[Self.subscriptionFileKey(feedID: record.feedID, remoteKey: record.remoteKey)] = record
            }
            var bindingByAlias: [String: SourceSubscriptionBackupBindingRecord] = [:]
            let bindingRows = try db.query("""
                SELECT b.source_id, b.file_id, b.native_key, b.revision, f.feed_id, f.remote_key,
                       p.address AS feed_address
                FROM source_subscriptions b
                JOIN source_feed_files f ON f.id = b.file_id
                JOIN source_feeds p ON p.id = f.feed_id;
                """)
            for row in bindingRows {
                bindingByAlias[row.string("source_id")] = SourceSubscriptionBackupBindingRecord(
                    fileID: row.string("file_id"),
                    feedID: row.string("feed_id"),
                    feedAddress: row.string("feed_address"),
                    remoteKey: row.string("remote_key"),
                    nativeKey: row.string("native_key"),
                    revision: row.string("revision")
                )
            }

            var restoredFeeds = 0
            var restoredFiles = 0
            var restoredBindings = 0
            var skippedBindings = 0

            for incoming in subscriptions {
                let feedID: String
                let feedWasCreated: Bool
                if let existing = feedByAddress[incoming.address] {
                    feedID = existing
                    feedWasCreated = false
                } else {
                    feedID = UUID().uuidString
                    feedWasCreated = true
                    try db.execute(
                        "INSERT INTO source_feeds(id, address, kind, enabled) VALUES(?, ?, ?, ?);",
                        bindings: [
                            .text(feedID), .text(incoming.address),
                            .text(incoming.kind.isEmpty ? "direct" : incoming.kind),
                            .integer(incoming.enabled ? 1 : 0)
                        ]
                    )
                    feedByAddress[incoming.address] = feedID
                    restoredFeeds += 1
                }

                var addedBindingsToFeed = 0
                for incomingFile in incoming.files {
                    let key = Self.subscriptionFileKey(feedID: feedID, remoteKey: incomingFile.remoteKey)
                    let fileID: String
                    let fileWasCreated: Bool
                    if let existing = fileByFeedKey[key] {
                        fileID = existing.id
                        fileWasCreated = false
                    } else {
                        fileID = UUID().uuidString
                        fileWasCreated = true
                        try db.execute("""
                            INSERT INTO source_feed_files(
                                id, feed_id, remote_key, address, custom_name,
                                checked_at, updated_at, last_error, available
                            ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?);
                            """, bindings: [
                                .text(fileID), .text(feedID), .text(incomingFile.remoteKey),
                                .text(incomingFile.address),
                                incomingFile.customName.map(SQLiteValue.text) ?? .null,
                                incomingFile.checkedAt.map { SQLiteValue.double($0.timeIntervalSince1970) } ?? .null,
                                incomingFile.updatedAt.map { SQLiteValue.double($0.timeIntervalSince1970) } ?? .null,
                                incomingFile.lastError.map(SQLiteValue.text) ?? .null,
                                incomingFile.available.map { SQLiteValue.integer(Int64($0)) } ?? .null
                            ])
                        fileByFeedKey[key] = SourceSubscriptionBackupFileRecord(
                            id: fileID,
                            feedID: feedID,
                            remoteKey: incomingFile.remoteKey
                        )
                        restoredFiles += 1
                    }
                    var addedBindingsToFile = 0
                    for incomingBinding in incomingFile.bindings {
                        let alias = aliases[incomingBinding.alias] ?? incomingBinding.alias
                        guard localAliases.contains(alias) else {
                            skippedBindings += 1
                            continue
                        }
                        if let existing = bindingByAlias[alias] {
                            let sameBinding = existing.feedAddress == incoming.address
                                && existing.remoteKey == incomingFile.remoteKey
                                && existing.nativeKey == incomingBinding.nativeKey
                            if sameBinding {
                                // 同一逻辑绑定：保留备份里的 revision，让恢复后的
                                // 订阅快照与备份一致；本机检查状态不回退。
                                if existing.revision != incomingBinding.revision {
                                    try db.execute(
                                        "UPDATE source_subscriptions SET revision = ? WHERE source_id = ?;",
                                        bindings: [.text(incomingBinding.revision), .text(alias)]
                                    )
                                    bindingByAlias[alias] = SourceSubscriptionBackupBindingRecord(
                                        fileID: existing.fileID,
                                        feedID: existing.feedID,
                                        feedAddress: existing.feedAddress,
                                        remoteKey: existing.remoteKey,
                                        nativeKey: existing.nativeKey,
                                        revision: incomingBinding.revision
                                    )
                                }
                            } else {
                                skippedBindings += 1
                            }
                            continue
                        }
                        try db.execute("""
                            INSERT INTO source_subscriptions(
                                source_id, file_id, native_key, revision,
                                checked_at, updated_at, last_error, available
                            ) VALUES(?, ?, ?, ?, ?, ?, ?, ?);
                            """, bindings: [
                                .text(alias), .text(fileID), .text(incomingBinding.nativeKey),
                                .text(incomingBinding.revision),
                                incomingBinding.checkedAt.map { SQLiteValue.double($0.timeIntervalSince1970) } ?? .null,
                                incomingBinding.updatedAt.map { SQLiteValue.double($0.timeIntervalSince1970) } ?? .null,
                                incomingBinding.lastError.map(SQLiteValue.text) ?? .null,
                                incomingBinding.available.map { SQLiteValue.integer(Int64($0)) } ?? .null
                            ])
                        bindingByAlias[alias] = SourceSubscriptionBackupBindingRecord(
                            fileID: fileID,
                            feedID: feedID,
                            feedAddress: incoming.address,
                            remoteKey: incomingFile.remoteKey,
                            nativeKey: incomingBinding.nativeKey,
                            revision: incomingBinding.revision
                        )
                        restoredBindings += 1
                        addedBindingsToFile += 1
                        addedBindingsToFeed += 1
                    }
                    if fileWasCreated && addedBindingsToFile == 0 {
                        try db.execute("DELETE FROM source_feed_files WHERE id = ?;", bindings: [.text(fileID)])
                        fileByFeedKey.removeValue(forKey: key)
                        restoredFiles -= 1
                    }
                }

                if feedWasCreated && addedBindingsToFeed == 0 {
                    try db.execute("DELETE FROM source_feeds WHERE id = ?;", bindings: [.text(feedID)])
                    feedByAddress.removeValue(forKey: incoming.address)
                    restoredFeeds -= 1
                }
            }

            return SourceSubscriptionRestoreResult(
                restoredFeeds: restoredFeeds,
                restoredFiles: restoredFiles,
                restoredBindings: restoredBindings,
                skippedBindings: skippedBindings
            )
        }
    }

    private static func subscriptionFileKey(feedID: String, remoteKey: String) -> String {
        feedID + "\u{1F}" + remoteKey
    }
}
