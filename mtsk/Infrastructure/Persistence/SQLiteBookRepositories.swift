//
//  SQLiteBookRepositories.swift
//  mtsk
//
//  PR-13（2026-09-23 结构债清偿）：自 Repositories.swift 按顶层声明切分。
//  行内容逐字节搬移（除注明的 lint 整形），豁免注释已随原文件移除。
//

import Foundation
actor SQLiteBookExtraRepository: BookExtraRepositoryProtocol {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    func fetch(bookID: String) async throws -> BookExtraEntry? {
        let rows = try await database.query(
            "SELECT * FROM book_extra WHERE book_id = ? LIMIT 1;",
            bindings: [.text(bookID)]
        )
        guard let row = rows.first else {
            return nil
        }
        return Self.makeBookExtraEntry(from: row)
    }

    func fetchAll() async throws -> [BookExtraEntry] {
        let rows = try await database.query("SELECT * FROM book_extra;")
        return rows.map(Self.makeBookExtraEntry(from:))
    }

    func fetchAll(limit: Int) async throws -> [BookExtraEntry] {
        let rows = try await database.query("SELECT * FROM book_extra ORDER BY book_id LIMIT ?;",
                                            bindings: [.integer(Int64(max(1, limit)))])
        return rows.map(Self.makeBookExtraEntry(from:))
    }

    func save(_ entry: BookExtraEntry) async throws {
        let statement = Self.saveStatement(entry)
        try await database.execute(statement.sql, bindings: statement.bindings)
    }

    @discardableResult
    func update(bookID: String, _ mutation: @Sendable (inout BookExtraEntry) throws -> Void) async throws -> BookExtraEntry {
        try await database.withTransaction { db in
            let row = try db.query("SELECT * FROM book_extra WHERE book_id = ? LIMIT 1;", bindings: [.text(bookID)]).first
            var entry = row.map(Self.makeBookExtraEntry(from:)) ?? BookExtraEntry(bookID: bookID)
            try mutation(&entry)
            let statement = Self.saveStatement(entry)
            try db.execute(statement.sql, bindings: statement.bindings)
            return entry
        }
    }

    private nonisolated static func saveStatement(_ entry: BookExtraEntry) -> SQLiteStatement {
        SQLiteStatement(
            """
            INSERT INTO book_extra (
                book_id, custom_cover, custom_intro, group_id, stop_update,
                total_chapter_num, last_check_time, custom_tag, extra_json
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(book_id) DO UPDATE SET
                custom_cover = excluded.custom_cover,
                custom_intro = excluded.custom_intro,
                group_id = excluded.group_id,
                stop_update = excluded.stop_update,
                total_chapter_num = excluded.total_chapter_num,
                last_check_time = excluded.last_check_time,
                custom_tag = excluded.custom_tag,
                extra_json = excluded.extra_json;
            """,
            bindings: [
                .text(entry.bookID),
                optionalText(entry.customCover),
                optionalText(entry.customIntro),
                optionalText(entry.groupID),
                .integer(entry.stopUpdate ? 1 : 0),
                .integer(Int64(max(entry.totalChapterNum, 0))),
                .double(entry.lastCheckTime.timeIntervalSince1970),
                optionalText(entry.customTag),
                optionalText(entry.extraJSON)
            ]
        )
    }

    func setGroupID(_ groupID: String?, bookID: String) async throws {
        let statement = Self.setGroupStatement(groupID, bookID: bookID)
        try await database.execute(statement.sql, bindings: statement.bindings)
    }

    func setGroupID(_ groupID: String?, shelfBookIDs: [String]) async throws -> Set<String> {
        try await database.withTransaction { db in
            var moved: Set<String> = []
            for bookID in Set(shelfBookIDs) {
                let rows = try db.query("SELECT id FROM reading_progress WHERE id = ? AND in_bookshelf != 0;",
                    bindings: [.text(bookID)])
                guard !rows.isEmpty else { continue }
                let statement = Self.setGroupStatement(groupID, bookID: bookID)
                try db.execute(statement.sql, bindings: statement.bindings)
                moved.insert(bookID)
            }
            return moved
        }
    }

    nonisolated static func setGroupStatement(_ groupID: String?, bookID: String) -> SQLiteStatement {
        SQLiteStatement(
            """
            INSERT INTO book_extra (book_id, group_id) VALUES (?, ?)
            ON CONFLICT(book_id) DO UPDATE SET group_id = excluded.group_id;
            """,
            bindings: [.text(bookID), optionalText(groupID)]
        )
    }

    func clearGroupID(_ groupID: String) async throws {
        try await database.execute(
            "UPDATE book_extra SET group_id = NULL WHERE group_id = ?;",
            bindings: [.text(groupID)]
        )
    }

    func remove(bookID: String) async throws {
        try await database.execute(
            "DELETE FROM book_extra WHERE book_id = ?;",
            bindings: [.text(bookID)]
        )
    }

    private nonisolated static func makeBookExtraEntry(from row: [String: SQLiteValue]) -> BookExtraEntry {
        BookExtraEntry(
            bookID: row.string("book_id"),
            customCover: row.optionalString("custom_cover"),
            customIntro: row.optionalString("custom_intro"),
            groupID: row.optionalString("group_id"),
            stopUpdate: row.integer("stop_update") != 0,
            totalChapterNum: Int(row.integer("total_chapter_num")),
            lastCheckTime: Date(timeIntervalSince1970: row.double("last_check_time")),
            customTag: row.optionalString("custom_tag"),
            extraJSON: row.optionalString("extra_json")
        )
    }

    private nonisolated static func optionalText(_ value: String?) -> SQLiteValue {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return .null
        }
        return .text(trimmed)
    }
}

actor SQLiteBookshelfRemovalRepository: BookshelfRemovalRepositoryProtocol {
    private let database: Database
    private let didChange: (@MainActor @Sendable () -> Void)?

    init(database: Database, didChange: (@MainActor @Sendable () -> Void)? = nil) {
        self.database = database
        self.didChange = didChange
    }

    private static func readingDataDeletion(bookID: String) -> [SQLiteStatement] {
        [
            SQLiteStatement(
                "DELETE FROM bookmarks WHERE book_id = ?;",
                bindings: [.text(bookID)]
            ),
            SQLiteStatement(
                "DELETE FROM book_annotations WHERE book_id = ?;",
                bindings: [.text(bookID)]
            ),
            SQLiteStatement(
                "DELETE FROM read_aloud_progress WHERE book_id = ?;",
                bindings: [.text(bookID)]
            ),
            SQLiteStatement(
                "INSERT OR REPLACE INTO read_aloud_tombstones (book_id, created_at) VALUES (?, ?);",
                bindings: [.text(bookID), .double(Date().timeIntervalSince1970)]
            )
        ]
    }

    /// 本地书文件删除成功后调用；同一文件重导时会得到相同 ID。
    func removeLocalReadingData(bookID: String) async throws {
        guard LocalBookReadAloudSource.isLocalBookID(bookID) else { throw ReaderError.invalidRequestInfo }
        try await database.executeTransaction(Self.readingDataDeletion(bookID: bookID))
        await didChange?()
    }

    func remove(bookID: String) async throws {
        // 先排空同书的在途保存，再在同一事务内删行、立墓碑。
        await ReadAloudSessionStore.shared.abandonResume(for: bookID)
        try await database.executeTransaction(Self.readingDataDeletion(bookID: bookID) + [
            SQLiteStatement(
                "DELETE FROM book_extra WHERE book_id = ?;",
                bindings: [.text(bookID)]
            ),
            SQLiteStatement(
                // manga PR-5：漫画进度与清单按书键控，不存在跨书共享，随书架删除。
                // （章节正文缓存仍按原策略保留：同源响应可能被他书复用。）
                "DELETE FROM comic_reading_progress WHERE book_id = ?;",
                bindings: [.text(bookID)]
            ),
            SQLiteStatement(
                "DELETE FROM comic_chapter_manifest WHERE book_id = ?;",
                bindings: [.text(bookID)]
            ),
            SQLiteStatement("DELETE FROM bookshelf_catalog_summary WHERE book_id = ?;", bindings: [.text(bookID)]),
            SQLiteStatement(
                "DELETE FROM reading_progress WHERE id = ? OR book_id = ?;",
                bindings: [.text(bookID), .text(bookID)]
            )
        ])
        await didChange?()
    }
}

actor SQLiteBookmarkRepository: BookmarkRepositoryProtocol {
    private let database: Database

    init(database: Database) {
        self.database = database
    }

    func fetch(bookID: String) async throws -> [BookmarkEntry] {
        let rows = try await database.query(
            """
            SELECT * FROM bookmarks
            WHERE book_id = ?
            ORDER BY updated_at DESC;
            """,
            bindings: [.text(bookID)]
        )
        return rows.map(makeBookmarkEntry(from:))
    }

    func fetchAll(limit: Int) async throws -> [BookmarkEntry] {
        let rows = try await database.query("SELECT * FROM bookmarks ORDER BY updated_at DESC, id LIMIT ?;",
                                            bindings: [.integer(Int64(max(1, limit)))])
        return rows.map(makeBookmarkEntry(from:))
    }

    func exists(bookID: String, chapterURL: String) async throws -> Bool {
        let targetURL = normalizedChapterURLMatchText(chapterURL)
        let rows = try await database.query(
            "SELECT chapter_url FROM bookmarks WHERE book_id = ?;",
            bindings: [.text(bookID)]
        )
        return rows.contains {
            normalizedChapterURLMatchText($0.string("chapter_url")) == targetURL
        }
    }

    func exists(bookID: String, chapterURL: String, pageIndex: Int) async throws -> Bool {
        let targetURL = normalizedChapterURLMatchText(chapterURL)
        let rows = try await database.query(
            "SELECT chapter_url, page_index FROM bookmarks WHERE book_id = ?;",
            bindings: [.text(bookID)]
        )
        return rows.contains {
            normalizedChapterURLMatchText($0.string("chapter_url")) == targetURL
                && Int($0.optionalInteger("page_index") ?? 0) == max(0, pageIndex)
        }
    }

    func save(_ entry: BookmarkEntry) async throws {
        try await database.execute(
            """
            INSERT INTO bookmarks (
                id, book_id, book_title, chapter_url, chapter_title,
                chapter_index, page_index, text_offset, progress,
                quote_text, prefix_context, suffix_context, note_text,
                created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                book_title = excluded.book_title,
                chapter_url = excluded.chapter_url,
                chapter_title = excluded.chapter_title,
                chapter_index = excluded.chapter_index,
                page_index = excluded.page_index,
                text_offset = excluded.text_offset,
                progress = excluded.progress,
                quote_text = excluded.quote_text,
                prefix_context = excluded.prefix_context,
                suffix_context = excluded.suffix_context,
                note_text = excluded.note_text,
                updated_at = excluded.updated_at;
            """,
            bindings: [
                .text(entry.id),
                .text(entry.bookID),
                .text(entry.bookTitle),
                .text(entry.chapterURL),
                .text(entry.chapterTitle),
                .integer(Int64(max(entry.chapterIndex, 0))),
                .integer(Int64(max(entry.pageIndex, 0))),
                entry.textOffset.map { SQLiteValue.integer(Int64(max($0, 0))) } ?? SQLiteValue.null,
                entry.progress.map { SQLiteValue.double($0) } ?? SQLiteValue.null,
                .text(entry.quoteText),
                .text(entry.prefixContext),
                .text(entry.suffixContext),
                entry.noteText.map { SQLiteValue.text($0) } ?? SQLiteValue.null,
                .double(entry.createdAt.timeIntervalSince1970),
                .double(entry.updatedAt.timeIntervalSince1970)
            ]
        )
    }

    func remove(id: String) async throws {
        try await database.execute(
            "DELETE FROM bookmarks WHERE id = ?;",
            bindings: [.text(id)]
        )
    }

    func remove(bookID: String, chapterURL: String) async throws {
        let targetURL = normalizedChapterURLMatchText(chapterURL)
        let rows = try await database.query(
            "SELECT id, chapter_url FROM bookmarks WHERE book_id = ?;",
            bindings: [.text(bookID)]
        )
        for row in rows where normalizedChapterURLMatchText(row.string("chapter_url")) == targetURL {
            try await database.execute(
                "DELETE FROM bookmarks WHERE id = ?;",
                bindings: [.text(row.string("id"))]
            )
        }
    }

    private func makeBookmarkEntry(from row: [String: SQLiteValue]) -> BookmarkEntry {
        let updatedAt = Date(timeIntervalSince1970: row.double("updated_at"))
        return BookmarkEntry(
            id: row.string("id"),
            bookID: row.string("book_id"),
            bookTitle: row.optionalString("book_title") ?? "",
            chapterURL: row.string("chapter_url"),
            chapterTitle: row.optionalString("chapter_title") ?? "",
            chapterIndex: Int(row.optionalInteger("chapter_index") ?? 0),
            pageIndex: Int(row.optionalInteger("page_index") ?? 0),
            textOffset: row.optionalInteger("text_offset").map { Int($0) },
            progress: row.optionalDouble("progress"),
            quoteText: row.optionalString("quote_text") ?? "",
            prefixContext: row.optionalString("prefix_context") ?? "",
            suffixContext: row.optionalString("suffix_context") ?? "",
            noteText: row.optionalString("note_text"),
            createdAt: row.optionalDouble("created_at").map(Date.init(timeIntervalSince1970:)) ?? updatedAt,
            updatedAt: updatedAt
        )
    }
}

actor SQLiteBookAnnotationRepository: BookAnnotationRepositoryProtocol {
    private let database: Database
    private let didSave: (@MainActor @Sendable () -> Void)?

    init(database: Database, didSave: (@MainActor @Sendable () -> Void)? = nil) {
        self.database = database
        self.didSave = didSave
    }

    func fetch(bookID: String) async throws -> [BookAnnotationEntry] {
        let rows = try await database.query(
            """
            SELECT * FROM book_annotations
            WHERE book_id = ?
            ORDER BY chapter_index ASC, utf16_location ASC, updated_at DESC;
            """,
            bindings: [.text(bookID)]
        )
        return rows.map(Self.makeEntry(from:))
    }

    func fetchAll(limit: Int) async throws -> [BookAnnotationEntry] {
        let rows = try await database.query("SELECT * FROM book_annotations ORDER BY updated_at DESC, id LIMIT ?;",
                                            bindings: [.integer(Int64(max(1, limit)))])
        return rows.map(Self.makeEntry(from:))
    }

    func fetch(bookID: String, chapterURL: String, chapterID: String) async throws -> [BookAnnotationEntry] {
        let normalizedURL = normalizedChapterURLMatchText(chapterURL)
        let rows = try await database.query(
            """
            SELECT * FROM book_annotations
            WHERE book_id = ?
            ORDER BY utf16_location ASC, updated_at DESC;
            """,
            bindings: [.text(bookID)]
        )
        return rows.map(Self.makeEntry(from:)).filter { entry in
            if !chapterID.isEmpty && !entry.chapterID.isEmpty && entry.chapterID == chapterID {
                return true
            }
            let entryURL = normalizedChapterURLMatchText(entry.chapterURL)
            return !normalizedURL.isEmpty && !entryURL.isEmpty && entryURL == normalizedURL
        }
    }

    func save(_ entry: BookAnnotationEntry) async throws {
        let statement = Self.insertStatement(entry)
        try await database.execute(statement.sql, bindings: statement.bindings)
        await didSave?()
    }

    /// Repair the cache-revision identity of an otherwise unchanged local TXT note.
    /// Equal-time restores normally skip writes. This narrow CAS repairs old restores without faking an edit date.
    @discardableResult
    func repairRestoredTXTAnchor(original: BookAnnotationEntry, corrected: BookAnnotationEntry) async throws -> Bool {
        guard original.bookID.hasPrefix("local-book::"), original.id == corrected.id,
              original.bookID == corrected.bookID, ["", "local"].contains(original.sourceID), corrected.sourceID == "local",
              original.quoteText == corrected.quoteText, original.prefixContext == corrected.prefixContext,
              original.suffixContext == corrected.suffixContext, original.noteText == corrected.noteText,
              original.style == corrected.style, original.color == corrected.color,
              original.createdAt == corrected.createdAt, original.updatedAt == corrected.updatedAt,
              original != corrected else { return false }
        let rows = try await database.query("""
            UPDATE book_annotations SET source_id = ?, chapter_id = ?, chapter_url = ?, chapter_title = ?,
                chapter_index = ?, utf16_location = ?, utf16_length = ?
            WHERE id = ? AND book_id = ? AND source_id = ? AND chapter_id = ? AND chapter_url = ?
                AND chapter_title = ? AND chapter_index = ? AND utf16_location = ? AND utf16_length = ?
                AND quote_text = ? AND prefix_context = ? AND suffix_context = ? AND style = ? AND color = ?
                AND note_text IS ? AND created_at = ? AND updated_at = ?
            RETURNING id;
            """, bindings: [
                .text(corrected.sourceID), .text(corrected.chapterID), .text(corrected.chapterURL), .text(corrected.chapterTitle),
                .integer(Int64(corrected.chapterIndex)), .integer(Int64(corrected.utf16Location)), .integer(Int64(corrected.utf16Length)),
                .text(original.id), .text(original.bookID), .text(original.sourceID), .text(original.chapterID), .text(original.chapterURL),
                .text(original.chapterTitle), .integer(Int64(original.chapterIndex)), .integer(Int64(original.utf16Location)), .integer(Int64(original.utf16Length)),
                .text(original.quoteText), .text(original.prefixContext), .text(original.suffixContext), .text(original.style.rawValue), .text(original.color.rawValue),
                original.trimmedNote.map(SQLiteValue.text) ?? .null, .double(original.createdAt.timeIntervalSince1970), .double(original.updatedAt.timeIntervalSince1970)
            ])
        if !rows.isEmpty { await didSave?() }
        return !rows.isEmpty
    }

    static func insertStatement(_ entry: BookAnnotationEntry, onlyIfNewer: Bool = false) -> SQLiteStatement {
        SQLiteStatement(
            """
            INSERT INTO book_annotations (
                id, book_id, source_id, chapter_id, chapter_url, chapter_title,
                chapter_index, utf16_location, utf16_length, quote_text,
                prefix_context, suffix_context, style, color, note_text,
                created_at, updated_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                source_id = excluded.source_id,
                chapter_id = excluded.chapter_id,
                chapter_url = excluded.chapter_url,
                chapter_title = excluded.chapter_title,
                chapter_index = excluded.chapter_index,
                utf16_location = excluded.utf16_location,
                utf16_length = excluded.utf16_length,
                quote_text = excluded.quote_text,
                prefix_context = excluded.prefix_context,
                suffix_context = excluded.suffix_context,
                style = excluded.style,
                color = excluded.color,
                note_text = excluded.note_text,
                updated_at = excluded.updated_at
            \(onlyIfNewer ? "WHERE excluded.updated_at > book_annotations.updated_at" : "");
            """,
            bindings: [
                .text(entry.id),
                .text(entry.bookID),
                .text(entry.sourceID),
                .text(entry.chapterID),
                .text(entry.chapterURL),
                .text(entry.chapterTitle),
                .integer(Int64(max(0, entry.chapterIndex))),
                .integer(Int64(max(0, entry.utf16Location))),
                .integer(Int64(max(0, entry.utf16Length))),
                .text(entry.quoteText),
                .text(entry.prefixContext),
                .text(entry.suffixContext),
                .text(entry.style.rawValue),
                .text(entry.color.rawValue),
                entry.trimmedNote.map(SQLiteValue.text) ?? .null,
                .double(entry.createdAt.timeIntervalSince1970),
                .double(entry.updatedAt.timeIntervalSince1970)
            ]
        )
    }

    func remove(id: String) async throws {
        try await database.execute(
            "DELETE FROM book_annotations WHERE id = ?;",
            bindings: [.text(id)]
        )
        await didSave?()
    }

    func removeBook(bookID: String) async throws {
        try await database.execute(
            "DELETE FROM book_annotations WHERE book_id = ?;",
            bindings: [.text(bookID)]
        )
        await didSave?()
    }

    nonisolated static func makeEntry(from row: [String: SQLiteValue]) -> BookAnnotationEntry {
        let updatedAt = Date(timeIntervalSince1970: row.double("updated_at"))
        let createdAt = row.optionalDouble("created_at").map(Date.init(timeIntervalSince1970:)) ?? updatedAt
        let style = BookHighlightStyle(rawValue: row.optionalString("style") ?? "") ?? .wave
        let color = BookHighlightColor(rawValue: row.optionalString("color") ?? "") ?? .terracotta
        return BookAnnotationEntry(
            id: row.string("id"),
            bookID: row.string("book_id"),
            sourceID: row.optionalString("source_id") ?? "",
            chapterID: row.optionalString("chapter_id") ?? "",
            chapterURL: row.optionalString("chapter_url") ?? "",
            chapterTitle: row.optionalString("chapter_title") ?? "",
            chapterIndex: Int(row.optionalInteger("chapter_index") ?? 0),
            utf16Location: Int(row.optionalInteger("utf16_location") ?? 0),
            utf16Length: Int(row.optionalInteger("utf16_length") ?? 0),
            quoteText: row.optionalString("quote_text") ?? "",
            prefixContext: row.optionalString("prefix_context") ?? "",
            suffixContext: row.optionalString("suffix_context") ?? "",
            style: style,
            color: color,
            noteText: row.optionalString("note_text"),
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}
