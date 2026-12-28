//
//  SQLiteReadAloudProgressRepository.swift
//  mtsk
//
//  PR-13（2026-09-23 结构债清偿）：自 Repositories.swift 按顶层声明切分。
//  行内容逐字节搬移（除注明的 lint 整形），豁免注释已随原文件移除。
//

import Foundation
actor SQLiteReadAloudProgressRepository: ReadAloudProgressRepositoryProtocol {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    func fetch(bookID: String) async throws -> ReadAloudProgressEntry? {
        let rows = try await database.query(
            """
            SELECT progress.* FROM read_aloud_progress AS progress
            WHERE book_id = ? AND NOT EXISTS (
                SELECT 1 FROM read_aloud_tombstones WHERE book_id = progress.book_id
            ) LIMIT 1;
            """,
            bindings: [.text(bookID)]
        )
        return rows.first.map(Self.entry)
    }

    func fetchAll(limit: Int) async throws -> [ReadAloudProgressEntry] {
        let rows = try await database.query("""
            SELECT progress.* FROM read_aloud_progress AS progress
            WHERE NOT EXISTS (SELECT 1 FROM read_aloud_tombstones WHERE book_id = progress.book_id)
            ORDER BY updated_at DESC, book_id LIMIT ?;
            """, bindings: [.integer(Int64(max(1, limit)))])
        return rows.map(Self.entry)
    }

    func fetchRecentLocalBooks(limit: Int) async throws -> [ReadAloudProgressEntry] {
        guard limit > 0 else { return [] }
        let rows = try await database.query(
            """
            SELECT * FROM read_aloud_progress AS progress
            WHERE book_id LIKE 'local-book::%'
                AND NOT EXISTS (SELECT 1 FROM read_aloud_tombstones WHERE book_id = progress.book_id)
            ORDER BY updated_at DESC, book_id
            LIMIT ?;
            """,
            bindings: [.integer(Int64(limit))]
        )
        return rows.map(Self.entry)
    }

    private static func entry(_ row: [String: SQLiteValue]) -> ReadAloudProgressEntry {
        let chapterLength = row.integer("chapter_length")
        return ReadAloudProgressEntry(
            bookID: row.string("book_id"),
            sourceID: row.optionalString("source_id") ?? "",
            chapterID: row.optionalString("chapter_id") ?? "",
            chapterURL: row.optionalString("chapter_url") ?? "",
            chapterTitle: row.optionalString("chapter_title") ?? "",
            chapterIndex: Int(row.integer("chapter_index")),
            textOffset: Int(row.integer("text_offset")),
            cueID: row.optionalString("cue_id"),
            anchorText: row.optionalString("anchor_text"),
            anchorPrefix: row.optionalString("anchor_prefix"),
            chapterLength: chapterLength > 0 ? Int(chapterLength) : nil,
            updatedAt: Date(timeIntervalSince1970: row.double("updated_at"))
        )
    }

    func save(_ entry: ReadAloudProgressEntry) async throws {
        let statement = Self.saveStatement(entry, overwriteOlder: false)
        try await database.execute(statement.sql, bindings: statement.bindings)
    }

    /// A user-confirmed backup restore is the only non-session path allowed to
    /// clear a listening tombstone and optionally override a newer checkpoint.
    func restoreFromBackup(_ entry: ReadAloudProgressEntry, overwriteNewer: Bool) async throws {
        let statement = Self.saveStatement(entry, overwriteOlder: overwriteNewer)
        try await database.withTransaction { db in
            let tombstone = try db.query("SELECT created_at FROM read_aloud_tombstones WHERE book_id = ? LIMIT 1;",
                                         bindings: [.text(entry.bookID)]).first
            if !overwriteNewer, let tombstone,
               tombstone.double("created_at") > entry.updatedAt.timeIntervalSince1970 {
                // keepNewer treats an explicit local deletion as newer than an
                // older backup checkpoint. remoteWins is the explicit override.
                return
            }
            try db.execute("DELETE FROM read_aloud_tombstones WHERE book_id = ?;", bindings: [.text(entry.bookID)])
            try db.execute(statement.sql, bindings: statement.bindings)
        }
    }

    private nonisolated static func saveStatement(_ entry: ReadAloudProgressEntry, overwriteOlder: Bool) -> SQLiteStatement {
        let guardNewer = overwriteOlder ? "" : "WHERE excluded.updated_at >= read_aloud_progress.updated_at"
        return SQLiteStatement(
            """
            INSERT INTO read_aloud_progress (
                book_id, source_id, chapter_id, chapter_url, chapter_title,
                chapter_index, text_offset, cue_id, anchor_text, anchor_prefix, chapter_length, updated_at
            )
            SELECT ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?
            WHERE NOT EXISTS (SELECT 1 FROM read_aloud_tombstones WHERE book_id = ?)
            ON CONFLICT(book_id) DO UPDATE SET
                source_id = excluded.source_id,
                chapter_id = excluded.chapter_id,
                chapter_url = excluded.chapter_url,
                chapter_title = excluded.chapter_title,
                chapter_index = excluded.chapter_index,
                text_offset = excluded.text_offset,
                cue_id = excluded.cue_id,
                anchor_text = excluded.anchor_text,
                anchor_prefix = excluded.anchor_prefix,
                chapter_length = excluded.chapter_length,
                updated_at = excluded.updated_at
            \(guardNewer);
            """,
            bindings: Self.saveBindings(entry)
        )
    }

    private nonisolated static func saveBindings(_ entry: ReadAloudProgressEntry) -> [SQLiteValue] {
        [
            .text(entry.bookID), .text(entry.sourceID), .text(entry.chapterID), .text(entry.chapterURL),
            .text(entry.chapterTitle), .integer(Int64(entry.chapterIndex)), .integer(Int64(entry.textOffset)),
            entry.cueID.map(SQLiteValue.text) ?? .null, entry.anchorText.map(SQLiteValue.text) ?? .null,
            entry.anchorPrefix.map(SQLiteValue.text) ?? .null,
            entry.chapterLength.map { SQLiteValue.integer(Int64($0)) } ?? .null,
            .double(entry.updatedAt.timeIntervalSince1970), .text(entry.bookID)
        ]
    }

    func remove(bookID: String) async throws {
        try await database.execute(
            "DELETE FROM read_aloud_progress WHERE book_id = ?;",
            bindings: [.text(bookID)]
        )
    }

    func retire(bookID: String) async throws {
        try await database.execute(
            """
            INSERT OR REPLACE INTO read_aloud_tombstones (book_id, created_at)
            VALUES (?, ?);
            """,
            bindings: [.text(bookID), .double(Date().timeIntervalSince1970)]
        )
    }

    func revive(bookID: String) async throws {
        try await database.execute(
            "DELETE FROM read_aloud_tombstones WHERE book_id = ?;",
            bindings: [.text(bookID)]
        )
    }
}
