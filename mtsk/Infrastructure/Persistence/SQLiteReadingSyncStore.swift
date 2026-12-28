import CloudKit
import Foundation

/// SQLite is the durable source of pending changes, including edits made while the app was offline.
struct SQLiteReadingSyncStore: Sendable {
    let database: Database

    func prepare(account: String? = nil) async throws {
        // Tables, mapping backfill and triggers become visible atomically. A
        // local deletion cannot slip through the first enable/relaunch window.
        try await database.withTransaction { db in
            try db.execute("""
                CREATE TABLE IF NOT EXISTS cloud_reading_versions (
                    account TEXT NOT NULL, kind TEXT NOT NULL, item_id TEXT NOT NULL, updated_at REAL NOT NULL,
                    PRIMARY KEY (account, kind, item_id)
                );
                """)
            try db.execute("""
                CREATE TABLE IF NOT EXISTS cloud_reading_record_ids (
                    account TEXT NOT NULL, kind TEXT NOT NULL, item_id TEXT NOT NULL, record_name TEXT NOT NULL,
                    PRIMARY KEY (account, kind, item_id), UNIQUE(account, record_name)
                );
                """)
            try db.execute("""
                CREATE TABLE IF NOT EXISTS cloud_reading_deletions (
                    account TEXT NOT NULL, kind TEXT NOT NULL, item_id TEXT NOT NULL, record_name TEXT NOT NULL,
                    deleted_at REAL NOT NULL, PRIMARY KEY (account, kind, item_id)
                );
                """)
            try Self.prepareAccountState(db)
            let accounts = if let account {
                [account]
            } else {
                try db.query("SELECT DISTINCT account FROM cloud_reading_versions;").map { $0.string("account") }
            }
            for account in accounts {
                try db.execute("INSERT OR IGNORE INTO cloud_reading_sync_state(account) VALUES (?);",
                               bindings: [.text(account)])
                let isMapped = try db.query("SELECT record_mapping_version FROM cloud_reading_sync_state WHERE account=?;",
                                            bindings: [.text(account)]).first?.integer("record_mapping_version") == 1
                let sources: [(table: String, kind: String, recordName: (String) -> String)] = [
                    ("reading_progress", CloudSyncRecordType.readingProgress,
                     { CloudSyncRecordMapper.progressRecordID(bookID: $0).recordName }),
                    ("book_annotations", CloudSyncRecordType.bookAnnotation,
                     { CloudSyncRecordMapper.annotationRecordID(id: $0).recordName })
                ]
                // Backfill this account's old sync versions into stable CloudKit
                // record names, then seed every live local row for a first sync.
                for source in sources {
                    if !isMapped {
                        let versions = try db.query("SELECT item_id FROM cloud_reading_versions WHERE account=? AND kind=?;",
                                                    bindings: [.text(account), .text(source.kind)])
                        for row in versions {
                            let itemID = row.string("item_id")
                            try db.execute("""
                                INSERT OR IGNORE INTO cloud_reading_record_ids(account, kind, item_id, record_name)
                                VALUES (?, ?, ?, ?);
                                """, bindings: [.text(account), .text(source.kind), .text(itemID),
                                                 .text(source.recordName(itemID))])
                        }
                        let missing = try db.query("""
                            SELECT m.item_id, m.record_name, v.updated_at FROM cloud_reading_record_ids m
                            JOIN cloud_reading_versions v ON v.account=m.account AND v.kind=m.kind AND v.item_id=m.item_id
                            WHERE m.account=? AND m.kind=? AND NOT EXISTS (SELECT 1 FROM \(source.table) p WHERE p.id=m.item_id);
                            """, bindings: [.text(account), .text(source.kind)])
                        for row in missing {
                            try db.execute("""
                                INSERT OR REPLACE INTO cloud_reading_deletions(account, kind, item_id, record_name, deleted_at)
                                VALUES (?, ?, ?, ?, ?);
                                """, bindings: [.text(account), .text(source.kind), .text(row.string("item_id")),
                                                 .text(row.string("record_name")), .double(row.double("updated_at"))])
                        }
                    }
                    let rows = try db.query("""
                        SELECT p.id FROM \(source.table) p
                        WHERE NOT EXISTS (
                            SELECT 1 FROM cloud_reading_record_ids m
                            WHERE m.account=? AND m.kind=? AND m.item_id=p.id
                        );
                        """, bindings: [.text(account), .text(source.kind)])
                    for row in rows {
                        let itemID = row.string("id")
                        try db.execute("""
                            INSERT INTO cloud_reading_record_ids(account, kind, item_id, record_name)
                            VALUES (?, ?, ?, ?)
                            ON CONFLICT(account, kind, item_id) DO NOTHING;
                            """, bindings: [.text(account), .text(source.kind), .text(itemID),
                                             .text(source.recordName(itemID))])
                    }
                }
                try db.execute("UPDATE cloud_reading_sync_state SET record_mapping_version=1 WHERE account=?;",
                               bindings: [.text(account)])
            }
            try db.execute("""
                CREATE TRIGGER IF NOT EXISTS cloud_reading_progress_deleted
                AFTER DELETE ON reading_progress
                BEGIN
                    INSERT OR REPLACE INTO cloud_reading_deletions(account, kind, item_id, record_name, deleted_at)
                    SELECT account, kind, item_id, record_name, OLD.updated_at
                    FROM cloud_reading_record_ids AS mapping
                    WHERE kind = 'ReadingProgress' AND item_id = OLD.id
                      AND NOT EXISTS (SELECT 1 FROM cloud_reading_sync_state state
                                      WHERE state.account=mapping.account AND state.suppress_deletions=1);
                END;
                """)
            try db.execute("""
                CREATE TRIGGER IF NOT EXISTS cloud_reading_annotation_deleted
                AFTER DELETE ON book_annotations
                BEGIN
                    INSERT OR REPLACE INTO cloud_reading_deletions(account, kind, item_id, record_name, deleted_at)
                    SELECT account, kind, item_id, record_name, OLD.updated_at
                    FROM cloud_reading_record_ids AS mapping
                    WHERE kind = 'BookAnnotation' AND item_id = OLD.id
                      AND NOT EXISTS (SELECT 1 FROM cloud_reading_sync_state state
                                      WHERE state.account=mapping.account AND state.suppress_deletions=1);
                END;
                """)
        }
    }

    private static func prepareAccountState(_ db: isolated Database) throws {
        // The mapping-complete bit is per account. Older development builds had
        // a single process-global row; migrate its known accounts conservatively.
        let columns = try db.query("PRAGMA table_info(cloud_reading_sync_state);")
        let hasAccount = columns.contains { $0.string("name") == "account" }
        if !columns.isEmpty && !hasAccount {
            try db.execute("DROP TABLE IF EXISTS cloud_reading_sync_state_legacy;")
            try db.execute("ALTER TABLE cloud_reading_sync_state RENAME TO cloud_reading_sync_state_legacy;")
            try db.execute("DROP TRIGGER IF EXISTS cloud_reading_progress_deleted;")
            try db.execute("DROP TRIGGER IF EXISTS cloud_reading_annotation_deleted;")
        }
        try db.execute("""
            CREATE TABLE IF NOT EXISTS cloud_reading_sync_state (
                account TEXT PRIMARY KEY, suppress_deletions INTEGER NOT NULL DEFAULT 0,
                record_mapping_version INTEGER NOT NULL DEFAULT 0
            );
            """)
        if !columns.isEmpty && !hasAccount {
            try db.execute("""
                INSERT OR IGNORE INTO cloud_reading_sync_state(account, suppress_deletions, record_mapping_version)
                SELECT DISTINCT account, 0, 0 FROM cloud_reading_versions;
                """)
            try db.execute("DROP TABLE cloud_reading_sync_state_legacy;")
        }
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
        let recordType = record.recordType
        let recordName = record.recordID.recordName
        if applyingRemote {
            statements.append(SQLiteStatement("INSERT OR IGNORE INTO cloud_reading_sync_state(account) VALUES (?);",
                                              bindings: [.text(account)]))
            statements.append(SQLiteStatement("UPDATE cloud_reading_sync_state SET suppress_deletions = 1 WHERE account = ?;",
                                              bindings: [.text(account)]))
        }
        statements.append(SQLiteStatement("""
            INSERT INTO cloud_reading_record_ids(account, kind, item_id, record_name) VALUES (?, ?, ?, ?)
            ON CONFLICT(account, kind, item_id) DO UPDATE SET record_name = excluded.record_name;
            """, bindings: [.text(account), .text(recordType), .text(id), .text(recordName)]))
        statements.append(SQLiteStatement("""
            INSERT INTO cloud_reading_versions (account, kind, item_id, updated_at) VALUES (?, ?, ?, ?)
            ON CONFLICT(account, kind, item_id) DO UPDATE SET updated_at = MAX(updated_at, excluded.updated_at);
            """, bindings: [.text(account), .text(recordType), .text(id), .double(date.timeIntervalSince1970)]))
        statements.append(SQLiteStatement("DELETE FROM cloud_reading_deletions WHERE account = ? AND kind = ? AND item_id = ?;",
                                          bindings: [.text(account), .text(recordType), .text(id)]))
        // The row may have been deleted while the network save was in flight.
        // Treat the acknowledged record as newly mapped, then immediately queue
        // its delete so an old upload cannot outlive the local user's delete.
        let liveTable = recordType == CloudSyncRecordType.readingProgress ? "reading_progress" : "book_annotations"
        statements.append(SQLiteStatement("""
            INSERT OR REPLACE INTO cloud_reading_deletions(account, kind, item_id, record_name, deleted_at)
            SELECT ?, ?, ?, ?, ? WHERE NOT EXISTS (SELECT 1 FROM \(liveTable) WHERE id = ?);
            """, bindings: [.text(account), .text(recordType), .text(id), .text(recordName),
                             .double(date.timeIntervalSince1970), .text(id)]))
        if applyingRemote {
            statements.append(SQLiteStatement("UPDATE cloud_reading_sync_state SET suppress_deletions = 0 WHERE account = ?;",
                                              bindings: [.text(account)]))
        }
        let transactionStatements = statements
        try await database.withTransaction { db in
            // A local delete made after the zone token was read is the newer
            // user intent. Keep its durable outbox entry instead of reviving
            // the row from an already-fetched remote modification.
            if applyingRemote {
                let pendingDeletion = try db.query(
                    "SELECT item_id FROM cloud_reading_deletions WHERE account=? AND kind=? AND item_id=? LIMIT 1;",
                    bindings: [.text(account), .text(recordType), .text(id)])
                if !pendingDeletion.isEmpty { return }
            }
            for statement in transactionStatements { try db.execute(statement.sql, bindings: statement.bindings) }
        }
    }

    func pendingDeletions(account: String, limit: Int = 50) async throws -> [CKRecord.ID] {
        let rows = try await database.query("""
            SELECT record_name FROM cloud_reading_deletions WHERE account = ?
            ORDER BY deleted_at, kind, item_id LIMIT ?;
            """, bindings: [.text(account), .integer(Int64(max(limit, 1)))])
        return rows.map { CKRecord.ID(recordName: $0.string("record_name"), zoneID: CloudSyncZone.zoneID) }
    }

    /// A remote delete wins only over the exact version previously acknowledged
    /// from this account. A newer local edit remains pending and recreates the row.
    func acknowledgeRemoteDeletion(_ recordID: CKRecord.ID, account: String) async throws {
        let recordName = recordID.recordName
        try await database.withTransaction { db in
            let mapped = try db.query("""
                SELECT m.kind, m.item_id, v.updated_at FROM cloud_reading_record_ids m
                LEFT JOIN cloud_reading_versions v ON v.account=m.account AND v.kind=m.kind AND v.item_id=m.item_id
                WHERE m.account=? AND m.record_name=? LIMIT 1;
                """, bindings: [.text(account), .text(recordName)]).first
            guard let mapped else { return }
            let kind = mapped.string("kind"), itemID = mapped.string("item_id")
            if let version = mapped.optionalDouble("updated_at") {
                try db.execute("INSERT OR IGNORE INTO cloud_reading_sync_state(account) VALUES (?);",
                               bindings: [.text(account)])
                try db.execute("UPDATE cloud_reading_sync_state SET suppress_deletions=1 WHERE account=?;",
                               bindings: [.text(account)])
                if kind == CloudSyncRecordType.readingProgress {
                    try db.execute("DELETE FROM reading_progress WHERE id=? AND updated_at <= ?;",
                                   bindings: [.text(itemID), .double(version)])
                } else if kind == CloudSyncRecordType.bookAnnotation {
                    try db.execute("DELETE FROM book_annotations WHERE id=? AND updated_at <= ?;",
                                   bindings: [.text(itemID), .double(version)])
                }
                try db.execute("UPDATE cloud_reading_sync_state SET suppress_deletions=0 WHERE account=?;",
                               bindings: [.text(account)])
            }
            // If a newer local row remains, removing the version deliberately
            // makes it pending again; otherwise the delete is durably applied.
            try db.execute("DELETE FROM cloud_reading_versions WHERE account=? AND kind=? AND item_id=?;",
                           bindings: [.text(account), .text(kind), .text(itemID)])
            try db.execute("DELETE FROM cloud_reading_record_ids WHERE account=? AND kind=? AND item_id=?;",
                           bindings: [.text(account), .text(kind), .text(itemID)])
            try db.execute("DELETE FROM cloud_reading_deletions WHERE account=? AND kind=? AND item_id=?;",
                           bindings: [.text(account), .text(kind), .text(itemID)])
        }
    }

    func acknowledgeLocalDeletion(_ recordID: CKRecord.ID, account: String) async throws {
        try await database.executeTransaction([
            SQLiteStatement("DELETE FROM cloud_reading_deletions WHERE account=? AND record_name=?;",
                            bindings: [.text(account), .text(recordID.recordName)]),
            SQLiteStatement("DELETE FROM cloud_reading_versions WHERE account=? AND item_id=(SELECT item_id FROM cloud_reading_record_ids WHERE account=? AND record_name=?);",
                            bindings: [.text(account), .text(account), .text(recordID.recordName)]),
            SQLiteStatement("DELETE FROM cloud_reading_record_ids WHERE account=? AND record_name=?;",
                            bindings: [.text(account), .text(recordID.recordName)])
        ])
    }

    func resetVersions(account: String) async throws {
        try await database.executeTransaction([
            SQLiteStatement("DELETE FROM cloud_reading_versions WHERE account = ?;", bindings: [.text(account)]),
            SQLiteStatement("DELETE FROM cloud_reading_record_ids WHERE account = ?;", bindings: [.text(account)]),
            SQLiteStatement("DELETE FROM cloud_reading_deletions WHERE account = ?;", bindings: [.text(account)]),
            SQLiteStatement("UPDATE cloud_reading_sync_state SET record_mapping_version=0 WHERE account=?;", bindings: [.text(account)])
        ])
    }
}
