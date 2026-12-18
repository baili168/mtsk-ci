import Foundation

extension Database {
    /// 列表只读元数据；raw/normalized JSON 留在表内，回退时按 id 取。
    func sourceUpdateHistory(sourceID: String,
                             limit: Int = SourceUpdateHistoryPolicy.limitPerSource) throws -> [SourceUpdateHistoryEntry] {
        guard !sourceID.isEmpty else { return [] }
        let bounded = max(1, min(limit, SourceUpdateHistoryPolicy.limitPerSource))
        let rows = try query(
            """
            SELECT id, source_id, source_name, created_at, rule_updated_at, reason, kind
            FROM source_update_history
            WHERE source_id = ?
            ORDER BY created_at DESC, rowid DESC
            LIMIT ?;
            """,
            bindings: [.text(sourceID), .integer(Int64(bounded))]
        )
        return rows.compactMap { row -> SourceUpdateHistoryEntry? in
            guard let id = UUID(uuidString: row.string("id")) else { return nil }
            return SourceUpdateHistoryEntry(
                id: id,
                sourceID: row.string("source_id"),
                sourceName: row.string("source_name"),
                createdAt: Date(timeIntervalSince1970: row.double("created_at")),
                ruleUpdatedAt: Date(timeIntervalSince1970: row.double("rule_updated_at")),
                reason: row.string("reason"),
                kind: SourceUpdateHistoryKind(rawValue: row.string("kind")) ?? .update
            )
        }
    }

    func sourceUpdateHistorySnapshot(id: UUID) throws -> SourceUpdateHistorySnapshot? {
        guard let row = try query(
            """
            SELECT id, source_id, source_name, raw_json, normalized_json, rule_updated_at, reason, kind
            FROM source_update_history
            WHERE id = ?
            LIMIT 1;
            """,
            bindings: [.text(id.uuidString)]
        ).first else { return nil }
        return SourceUpdateHistorySnapshot(
            sourceID: row.string("source_id"),
            sourceName: row.string("source_name"),
            rawJSON: row.string("raw_json"),
            normalizedJSON: row.string("normalized_json"),
            ruleUpdatedAt: Date(timeIntervalSince1970: row.double("rule_updated_at")),
            reason: row.string("reason"),
            kind: SourceUpdateHistoryKind(rawValue: row.string("kind")) ?? .update
        )
    }

    /// 必须在调用方的事务内使用：插入与裁剪（每源 20 条）要么一起成功，要么一起回滚。
    func insertSourceUpdateHistory(_ snapshot: SourceUpdateHistorySnapshot) throws {
        try execute(
            """
            INSERT INTO source_update_history
                (id, source_id, source_name, raw_json, normalized_json, rule_updated_at, created_at, reason, kind)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(UUID().uuidString),
                .text(snapshot.sourceID),
                .text(snapshot.sourceName),
                .text(snapshot.rawJSON),
                .text(snapshot.normalizedJSON),
                .double(snapshot.ruleUpdatedAt.timeIntervalSince1970),
                .double(Date().timeIntervalSince1970),
                .text(snapshot.reason),
                .text(snapshot.kind.rawValue)
            ]
        )
        try execute(
            """
            DELETE FROM source_update_history
            WHERE source_id = ? AND id NOT IN (
                SELECT id FROM source_update_history
                WHERE source_id = ?
                ORDER BY created_at DESC, rowid DESC
                LIMIT ?
            );
            """,
            bindings: [
                .text(snapshot.sourceID),
                .text(snapshot.sourceID),
                .integer(Int64(SourceUpdateHistoryPolicy.limitPerSource))
            ]
        )
    }
}
