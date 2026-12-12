#if !SELF_SIGNED_FULL_ACCESS
import CloudKit
import Foundation

/// SQLite is the durable source of pending changes, including edits made while the app was offline.
struct SQLiteReadingSyncStore: Sendable {
    let database: Database

    func prepare() async throws {
        try await database.execute("""
            CREATE TABLE IF NOT EXISTS cloud_reading_versions (
                account TEXT NOT NULL, kind TEXT NOT NULL, item_id TEXT NOT NULL, updated_at REAL NOT NULL,
                PRIMARY KEY (account, kind, item_id)
            );
            """)
    }

    func pending(account: String, limit: Int = 50) async throws -> [CKRecord] {
        func query(table: String, kind: String) async throws -> [[String: SQLiteValue]] {
            try await database.query("""
                SELECT p.* FROM \(table) p
                WHERE NOT EXISTS (
                    SELECT 1 FROM cloud_reading_versions v WHERE v.account = ? AND v.kind = ?
                        AND v.item_id = p.id AND v.updated_at >= p.updated_at
                )
                ORDER BY p.updated_at, p.id LIMIT ?;
                """, bindings: [.text(account), .text(kind), .integer(Int64(limit))])
        }
        let progress = try await query(table: "reading_progress", kind: CloudSyncRecordType.readingProgress)
        let notes = try await query(table: "book_annotations", kind: CloudSyncRecordType.bookAnnotation)
        return progress.map { CloudSyncRecordMapper.record(from: SQLiteProgressRepository.makeProgressEntry(from: $0)) }
            + notes.map { CloudSyncRecordMapper.record(from: SQLiteBookAnnotationRepository.makeEntry(from: $0)) }
    }

    /// Applying the record and acknowledging that exact version share one transaction.
    func acknowledge(_ record: CKRecord, account: String, applyingRemote: Bool) async throws {
        let id: String
        let date: Date
        var statements: [SQLiteStatement] = []
        if let entry = CloudSyncRecordMapper.progressEntry(from: record) {
            (id, date) = (entry.bookID, entry.updatedAt)
            if applyingRemote { statements.append(makeProgressInsertStatement(from: entry, policy: .cloud)) }
        } else if let note = CloudSyncRecordMapper.annotationEntry(from: record) {
            (id, date) = (note.id, note.updatedAt)
            if applyingRemote { statements.append(SQLiteBookAnnotationRepository.insertStatement(note, onlyIfNewer: true)) }
        } else {
            guard [CloudSyncRecordType.readingProgress, CloudSyncRecordType.bookAnnotation].contains(record.recordType) else { return }
            throw ReaderError.storageFailure(String(localized: "云端阅读记录格式不完整。"))
        }
        statements.append(SQLiteStatement("""
            INSERT INTO cloud_reading_versions (account, kind, item_id, updated_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(account, kind, item_id) DO UPDATE SET updated_at = MAX(updated_at, excluded.updated_at);
            """, bindings: [.text(account), .text(record.recordType), .text(id), .double(date.timeIntervalSince1970)]))
        try await database.executeTransaction(statements)
    }

    func resetVersions(account: String) async throws {
        try await database.execute("DELETE FROM cloud_reading_versions WHERE account = ?;", bindings: [.text(account)])
    }
}
#endif
