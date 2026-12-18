import Foundation

extension SQLiteSourceRepository {
    func sourceUpdateHistory(alias: String,
                             limit: Int = SourceUpdateHistoryPolicy.limitPerSource) async throws -> [SourceUpdateHistoryEntry] {
        guard !alias.isEmpty else { return [] }
        return try await database.sourceUpdateHistory(sourceID: alias, limit: limit)
    }

    /// 单源回退：只替换一个 sources 行的规则，不碰 source_subscriptions / source_feeds。
    /// 回退前把当前规则再写一条历史，回退本身也能被下一次回退找回。
    func rollbackSourceUpdate(historyID: UUID) async throws -> SourceUpdateRollbackResult {
        let gate = database.chapterCacheOperationGate
        try await gate.acquire()
        do {
            let payload = try await database.withTransaction { db -> RollbackPayload in
                guard let snapshot = try db.sourceUpdateHistorySnapshot(id: historyID) else {
                    throw ReaderError.invalidSource("该更新历史已不存在，请刷新后重试。")
                }
                guard let row = try db.query("SELECT * FROM sources WHERE id = ?;",
                                             bindings: [.text(snapshot.sourceID)]).first else {
                    throw ReaderError.invalidSource("历史版本对应的书源已删除。")
                }
                let current = try Self.decodeStoredSourceRow(row)
                let group = row.optionalString("source_group")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let restoredRaw = try Self.rewritingGroup(in: snapshot.rawJSON, alias: current.alias,
                                                          sourceURL: current.source.sourceUrl, group: group)
                let restoredSource = try Self.decodeBookSource(rawJSON: restoredRaw, alias: current.alias,
                                                               name: current.source.sourceName,
                                                               url: current.source.sourceUrl)
                    .withSourceGroup(group.isEmpty ? nil : group)
                    .withEnabled(current.normalized.isEnabled)
                let normalized = SourceNormalizer().normalize(alias: current.alias, source: restoredSource)
                let normalizedJSON = String(decoding: try JSONEncoder().encode(normalized), as: UTF8.self)
                let stored = StoredSource(alias: current.alias, rawJSON: restoredRaw,
                                          importedAt: current.importedAt, updatedAt: Date(),
                                          source: restoredSource, normalized: normalized)
                let metadataJSON = String(decoding: try JSONEncoder().encode(SourceSummary.Metadata(stored)), as: UTF8.self)
                let rollbackReason = "回退到 \(snapshot.ruleUpdatedAt.formatted(date: .abbreviated, time: .shortened)) 的版本"

                // 当前规则先进入历史，再由下面的 UPDATE 覆盖；同一事务保证两者一致。
                let currentNormalizedJSON = String(decoding: try JSONEncoder().encode(current.normalized), as: UTF8.self)
                try db.insertSourceUpdateHistory(SourceUpdateHistorySnapshot(
                    sourceID: current.alias,
                    sourceName: current.source.sourceName,
                    rawJSON: current.rawJSON,
                    normalizedJSON: currentNormalizedJSON,
                    ruleUpdatedAt: current.updatedAt,
                    reason: rollbackReason,
                    kind: .rollback
                ))

                let filePaths = try db.query("SELECT file_path FROM chapter_cache WHERE source_id = ?;",
                                             bindings: [.text(current.alias)])
                    .map { $0.string("file_path") }
                    .filter { !$0.isEmpty }
                let bookSourceURL = SourceRuntimeEngine.isNativeXiangse(normalized.ruleEngine)
                    ? "" : restoredSource.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                let updated = try db.query(
                    """
                    UPDATE sources SET raw_json = ?, normalized_json = ?, source_group = ?, source_name = ?,
                        source_url = ?, book_source_url = ?, weight = ?, updated_at = ?, list_metadata = ?
                    WHERE id = ? AND raw_json = ? AND updated_at = ?
                    RETURNING id;
                    """,
                    bindings: [
                        .text(restoredRaw),
                        .text(normalizedJSON),
                        .text(group),
                        .text(restoredSource.sourceName),
                        .text(restoredSource.sourceUrl),
                        .text(bookSourceURL),
                        .integer(Int64(normalized.weight)),
                        .double(Date().timeIntervalSince1970),
                        .text(metadataJSON),
                        .text(current.alias),
                        .text(current.rawJSON),
                        .double(current.updatedAt.timeIntervalSince1970)
                    ]
                )
                guard !updated.isEmpty else {
                    throw ReaderError.invalidSource("书源已发生变化，请重新打开更新历史后再回退。")
                }
                // 与订阅更新一致：规则变化后目录/正文缓存全部失效，让下一次阅读重新抓取。
                for statement in invalidateSourceCacheStatements(aliases: [current.alias]) {
                    try db.execute(statement.sql, bindings: statement.bindings)
                }
                return RollbackPayload(
                    result: SourceUpdateRollbackResult(
                        alias: current.alias,
                        sourceName: restoredSource.sourceName,
                        restoredUpdatedAt: snapshot.ruleUpdatedAt,
                        message: "已将“\(restoredSource.sourceName)”的规则回退到此前的版本。"
                    ),
                    filePaths: filePaths
                )
            }
            for path in payload.filePaths { try? fileStore.remove(filePath: path) }
            invalidateExecutionIndex()
            await gate.release()
            return payload.result
        } catch {
            await gate.release()
            throw error
        }
    }

    private struct RollbackPayload: Sendable {
        let result: SourceUpdateRollbackResult
        let filePaths: [String]
    }

    /// 历史快照来自旧 raw_json，分组是本地选项：回退时用当前分组覆盖旧值。
    private static func rewritingGroup(in rawJSON: String, alias: String,
                                       sourceURL: String, group: String) throws -> String {
        guard var object = try JSONSerialization.jsonObject(with: Data(rawJSON.utf8)) as? [String: Any] else {
            throw ReaderError.invalidJSON
        }
        func storedGroup(in value: [String: Any]) -> String? {
            if value["bookSourceUrl"] != nil, value["sourceName"] == nil {
                return value["bookSourceGroup"] as? String
            }
            return value["sourceGroup"] as? String
        }
        func regroup(_ value: inout [String: Any]) {
            if value["bookSourceUrl"] != nil, value["sourceName"] == nil {
                value["bookSourceGroup"] = group
            } else {
                value["sourceGroup"] = group
            }
        }
        let envelopeKey = object[alias] is [String: Any] ? alias : object.keys.sorted().first { key in
            guard let nested = object[key] as? [String: Any] else { return false }
            return (nested["sourceUrl"] as? String ?? nested["bookSourceUrl"] as? String) == sourceURL
        }
        if let envelopeKey, var nested = object[envelopeKey] as? [String: Any],
           object["sourceName"] == nil, object["bookSourceUrl"] == nil {
            // 分组没变时保留原始字节，确保“回退”真的回到历史 raw JSON。
            if (storedGroup(in: nested) ?? "") == group { return rawJSON }
            regroup(&nested)
            object[envelopeKey] = nested
        } else {
            if (storedGroup(in: object) ?? "") == group { return rawJSON }
            regroup(&object)
        }
        return String(decoding: try JSONSerialization.data(withJSONObject: object,
                                                           options: [.prettyPrinted, .sortedKeys]), as: UTF8.self)
    }

    private static func decodeBookSource(rawJSON: String, alias: String, name: String, url: String) throws -> BookSource {
        let data = Data(rawJSON.utf8)
        let decoder = JSONDecoder()
        if let decoded = try? decoder.decode(BookSource.self, from: data) {
            return decoded
        }
        if let legado = try? LegadoSourceAdapter.decodeBookSource(fromRawJSON: rawJSON) {
            return legado
        }
        if let envelope = try? decoder.decode([String: BookSource].self, from: data) {
            let identity = SourceEnvelopeIdentity(alias: alias, name: name, url: url)
            if let fallback = identity.select(from: envelope, name: \.sourceName, url: \.sourceUrl) {
                return fallback
            }
        }
        throw ReaderError.storageFailure("更新历史中的书源规则无法解析。")
    }
}
