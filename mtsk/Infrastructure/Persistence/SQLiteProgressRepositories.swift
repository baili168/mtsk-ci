//
//  SQLiteProgressRepositories.swift
//  mtsk
//
//  PR-13（2026-09-23 结构债清偿）：自 Repositories.swift 按顶层声明切分。
//  行内容逐字节搬移（除注明的 lint 整形），豁免注释已随原文件移除。
//

import Foundation

enum ReadingProgressWritePolicy {
    case local, restore, cloud
}

private func readingProgressInsertSQL(_ policy: ReadingProgressWritePolicy) -> String {
    let condition: String
    switch policy {
    case .local: condition = "WHERE excluded.updated_at >= reading_progress.updated_at"
    case .restore: condition = ""
    case .cloud: condition = "WHERE excluded.updated_at > reading_progress.updated_at"
    }
    let coverPath = policy == .cloud
        ? "CASE WHEN excluded.cover_url = reading_progress.cover_url THEN reading_progress.cover_local_path ELSE '' END"
        : "excluded.cover_local_path"
    return """
        INSERT INTO reading_progress (
            id, book_id, book_title, author, cover_url, cover_local_path,
            chapter_url, chapter_title, offset, in_bookshelf, created_at, updated_at,
            source_id, chapter_id, chapter_index, paragraph_index, text_offset,
            scroll_offset, page_index, total_pages, progress_percent, reading_mode,
            font_size, line_height, screen_width, screen_height
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET
            book_id = excluded.book_id,
            book_title = excluded.book_title,
            author = excluded.author,
            cover_url = excluded.cover_url,
            cover_local_path = \(coverPath),
            chapter_url = excluded.chapter_url,
            chapter_title = excluded.chapter_title,
            offset = excluded.offset,
            in_bookshelf = MAX(reading_progress.in_bookshelf, excluded.in_bookshelf),
            created_at = excluded.created_at,
            updated_at = excluded.updated_at,
            source_id = excluded.source_id,
            chapter_id = excluded.chapter_id,
            chapter_index = excluded.chapter_index,
            paragraph_index = excluded.paragraph_index,
            text_offset = excluded.text_offset,
            scroll_offset = excluded.scroll_offset,
            page_index = excluded.page_index,
            total_pages = excluded.total_pages,
            progress_percent = excluded.progress_percent,
            reading_mode = excluded.reading_mode,
            font_size = excluded.font_size,
            line_height = excluded.line_height,
            screen_width = excluded.screen_width,
            screen_height = excluded.screen_height
        \(condition);
        """
}

private func makeProgressInsertBindings(from entry: ReadingProgressEntry) -> [SQLiteValue] {
    [
            .text(entry.bookID),
            .text(entry.bookID),
            .text(entry.bookTitle),
            .text(entry.author),
            .text(entry.coverURL),
            .text(entry.coverLocalPath),
            .text(entry.chapterURL),
            .text(entry.chapterTitle),
            .double(entry.offset),
            .integer(entry.isInBookshelf ? 1 : 0),
            .double(entry.createdAt.timeIntervalSince1970),
            .double(entry.updatedAt.timeIntervalSince1970),
            .text(entry.locator?.sourceID ?? ""),
            .text(entry.locator?.chapterID ?? ""),
            .integer(Int64(entry.locator?.chapterIndex ?? 0)),
            .integer(Int64(entry.locator?.paragraphIndex ?? 0)),
            .integer(Int64(entry.locator?.textOffset ?? 0)),
            .double(entry.locator?.scrollOffset ?? entry.offset),
            .integer(Int64(entry.locator?.pageIndex ?? Int(entry.offset.rounded()))),
            .integer(Int64(max(entry.locator?.totalPages ?? 1, 1))),
            .double(entry.locator?.progressPercent ?? 0),
            .text(entry.locator?.readingMode.rawValue ?? ReaderReadingMode.paged.rawValue),
            .double(entry.locator?.fontSize ?? 0),
            .double(entry.locator?.lineHeight ?? 0),
            .double(entry.locator?.screenSize.width ?? 0),
            .double(entry.locator?.screenSize.height ?? 0)
    ]
}

func makeProgressInsertStatement(from entry: ReadingProgressEntry, policy: ReadingProgressWritePolicy = .local) -> SQLiteStatement {
    SQLiteStatement(
        readingProgressInsertSQL(policy),
        bindings: makeProgressInsertBindings(from: entry)
    )
}

actor SQLiteProgressRepository: ReadingHistoryRepositoryProtocol {
    private let database: Database
    private let activeGroup: @Sendable () -> String?
    private let didSave: (@MainActor @Sendable () -> Void)?
    private let didRemove: (@MainActor @Sendable () -> Void)?

    init(database: Database, activeGroup: @escaping @Sendable () -> String? = { BookshelfCustomGroups.activeCustomGroupID() },
         didSave: (@MainActor @Sendable () -> Void)? = nil,
         didRemove: (@MainActor @Sendable () -> Void)? = nil) {
        self.database = database
        self.activeGroup = activeGroup
        self.didSave = didSave
        self.didRemove = didRemove
    }

    func fetch(bookID: String) async throws -> ReadingProgressEntry? {
        let rows = try await database.query(
            "SELECT * FROM reading_progress WHERE id = ? LIMIT 1;",
            bindings: [.text(bookID)]
        )
        guard let row = rows.first else {
            return nil
        }
        return Self.makeProgressEntry(from: row)
    }

    func latestResumable() async throws -> ReadingProgressEntry? {
        let rows = try await database.query("""
            SELECT * FROM reading_progress WHERE chapter_url != '' AND book_id != ''
            ORDER BY updated_at DESC, id LIMIT 1;
            """)
        return rows.first.map(Self.makeProgressEntry(from:))
    }

    /// The public URL contains a digest, so source URLs and their query strings stay in the app.
    func widgetEntry(token: String) async throws -> ReadingProgressEntry? {
        if let latest = try await latestResumable(), ReadingWidgetLink.digest(latest.bookID) == token { return latest }
        let keys = try await database.query("SELECT id FROM reading_progress WHERE chapter_url != '' ORDER BY updated_at DESC;")
        guard let id = keys.lazy.map({ $0.string("id") }).first(where: { ReadingWidgetLink.digest($0) == token }) else { return nil }
        return try await fetch(bookID: id)
    }

    func fetchAll(limit: Int) async throws -> [ReadingProgressEntry] {
        let safeLimit = max(1, limit)
        let rows = try await database.query(
            "SELECT * FROM reading_progress ORDER BY updated_at DESC LIMIT ?;",
            bindings: [.integer(Int64(safeLimit))]
        )

        return rows.map(Self.makeProgressEntry(from:))
    }

    func fetchBookshelf(limit: Int) async throws -> [ReadingProgressEntry] {
        let safeLimit = max(1, limit)
        let rows = try await database.query(
            "SELECT * FROM reading_progress WHERE in_bookshelf != 0 ORDER BY updated_at DESC LIMIT ?;",
            bindings: [.integer(Int64(safeLimit))]
        )

        return rows.map(Self.makeProgressEntry(from:))
    }

    /// Filter before limiting: recent trial reads must not evict older shelf entries from a backup.
    func backupProgress(inBookshelf: Bool, maximum: Int) async throws -> [ReadingProgressEntry] {
        let predicate = inBookshelf ? "in_bookshelf != 0" : "in_bookshelf = 0"
        let rows = try await database.query(
            "SELECT * FROM reading_progress WHERE \(predicate) ORDER BY updated_at DESC, id LIMIT ?;",
            bindings: [.integer(Int64(maximum) + 1)]
        )
        guard rows.count <= maximum else {
            throw ReaderError.storageFailure(String(localized: "阅读记录超过备份上限（\(maximum) 条），未生成不完整的备份。"))
        }
        return rows.map(Self.makeProgressEntry(from:))
    }

    /// Restore only needs presence and modification time for the incoming IDs, not the latest N books.
    func progressDates(for bookIDs: [String]) async throws -> [String: Date] {
        var result: [String: Date] = [:]
        for start in stride(from: 0, to: bookIDs.count, by: 500) {
            try Task.checkCancellation()
            let ids = bookIDs[start..<min(start + 500, bookIDs.count)]
            let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
            let rows = try await database.query(
                "SELECT id, updated_at FROM reading_progress WHERE id IN (\(placeholders));",
                bindings: ids.map(SQLiteValue.text)
            )
            for row in rows { result[row.string("id")] = Date(timeIntervalSince1970: row.double("updated_at")) }
        }
        return result
    }

    func fetchAllProgress(limit: Int) async throws -> [BookshelfProgressSnapshot] {
        try await fetchProgressSnapshots(bookshelfOnly: false, limit: limit)
    }

    func fetchBookshelfProgress(limit: Int) async throws -> [BookshelfProgressSnapshot] {
        try await fetchProgressSnapshots(bookshelfOnly: true, limit: limit)
    }

    private func fetchProgressSnapshots(bookshelfOnly: Bool, limit: Int) async throws -> [BookshelfProgressSnapshot] {
        // Read both halves of the atomic comic write in the same SQLite snapshot.
        let whereClause = bookshelfOnly ? "WHERE p.in_bookshelf != 0 " : ""
        let rows = try await database.query(
            """
            SELECT p.*, c.chapter_index AS comic_chapter_index, c.chapter_url AS comic_chapter_url,
                c.page_index AS comic_page_index, c.page_count AS comic_page_count,
                c.progress_in_page AS comic_progress_in_page, c.mode AS comic_mode,
                c.updated_at AS comic_updated_at, e.group_id AS shelf_group_id
            FROM reading_progress p
            LEFT JOIN comic_reading_progress c ON c.book_id = p.book_id
            LEFT JOIN book_extra e ON e.book_id = p.book_id
            \(whereClause)ORDER BY p.updated_at DESC LIMIT ?;
            """,
            bindings: [.integer(Int64(max(1, limit)))]
        )
        return rows.map { row in
            let comic = row.optionalDouble("comic_updated_at").map { updatedAt in
                BookshelfProgressSnapshot.ComicPosition(
                    chapterIndex: Int(row.integer("comic_chapter_index")),
                    chapterURL: row.string("comic_chapter_url"),
                    pageIndex: Int(row.integer("comic_page_index")),
                    pageCount: Int(row.integer("comic_page_count")),
                    progressInPage: row.double("comic_progress_in_page"),
                    mode: row.string("comic_mode"),
                    updatedAt: Date(timeIntervalSince1970: updatedAt)
                )
            }
            return BookshelfProgressSnapshot(
                entry: Self.makeProgressEntry(from: row), comic: comic, groupID: row.optionalString("shelf_group_id")
            )
        }
    }

    func saveToBookshelf(_ entry: ReadingProgressEntry, groupID: String?) async throws {
        try await writeLocal(entry, intent: .addToCurrentShelf,
                             explicitGroup: SQLiteBookExtraRepository.setGroupStatement(groupID, bookID: entry.bookID))
    }

    func save(_ entry: ReadingProgressEntry) async throws {
        try await writeLocal(entry, intent: nil)
    }

    func save(_ entry: ReadingProgressEntry, intent: ShelfWriteIntent) async throws {
        try await writeLocal(entry, intent: intent)
    }

    private static func clearMembership(_ db: isolated Database, bookID: String, at date: Date) throws {
        try db.execute("""
            UPDATE reading_progress SET in_bookshelf = 0, updated_at = MAX(updated_at, ?)
            WHERE id = ? AND in_bookshelf != 0;
            """, bindings: [.double(date.timeIntervalSince1970), .text(bookID)])
        try db.execute("UPDATE book_extra SET group_id = NULL WHERE book_id = ?;", bindings: [.text(bookID)])
    }

    func detachFromShelf(bookID: String) async throws -> ReadingProgressEntry? {
        let entry = try await database.withTransaction { db -> ReadingProgressEntry? in
            try Task.checkCancellation()
            guard try !db.query("SELECT id FROM reading_progress WHERE id = ? AND in_bookshelf != 0;",
                                bindings: [.text(bookID)]).isEmpty else { return nil }
            try Self.clearMembership(db, bookID: bookID, at: Date())
            guard let row = try db.query("SELECT * FROM reading_progress WHERE id = ? AND in_bookshelf = 0;",
                                         bindings: [.text(bookID)]).first else {
                throw ReaderError.storageFailure("书架状态未保存，请重试。")
            }
            return Self.makeProgressEntry(from: row)
        }
        if entry != nil { await didSave?() }
        return entry
    }

    private func writeLocal(_ entry: ReadingProgressEntry, intent: ShelfWriteIntent?,
                            explicitGroup: SQLiteStatement? = nil) async throws {
        let activeGroupID = entry.isInBookshelf && explicitGroup == nil ? activeGroup() : nil
        let stmt = makeProgressInsertStatement(from: entry)
        let didWrite = try await database.withTransaction { db in
            let shouldAssignActiveGroup: Bool
            if activeGroupID != nil {
                let existing = try db.query(
                    "SELECT in_bookshelf FROM reading_progress WHERE id = ? LIMIT 1;",
                    bindings: [.text(entry.bookID)]
                )
                shouldAssignActiveGroup = (existing.first?.optionalInteger("in_bookshelf") ?? 0) == 0
            } else {
                shouldAssignActiveGroup = false
            }

            try db.execute(stmt.sql, bindings: stmt.bindings)
            // A guarded UPSERT can succeed without changing a row. Never create
            // book_extra or publish an update for a rejected autosave.
            let applied = try db.query("SELECT changes() AS n;").first?.integer("n") == 1
            switch intent {
            case nil:
                guard applied else { return false }
            case .addToCurrentShelf, .addFromDetail:
                // If a newer reader position won, promote just its membership.
                if !applied || !entry.isInBookshelf {
                    try db.execute("UPDATE reading_progress SET in_bookshelf = 1 WHERE id = ?;",
                                   bindings: [.text(entry.bookID)])
                }
            case .removeKeepingProgress:
                // Normal progress writes use MAX to protect against late trial
                // snapshots; only an explicit removal may lower this flag.
                try Self.clearMembership(db, bookID: entry.bookID, at: entry.updatedAt)
                return true
            }
            if let explicitGroup {
                try db.execute(explicitGroup.sql, bindings: explicitGroup.bindings)
            } else if shouldAssignActiveGroup, let groupID = activeGroupID {
                try db.execute(
                    """
                    INSERT INTO book_extra (book_id, group_id) VALUES (?, ?)
                    ON CONFLICT(book_id) DO UPDATE SET group_id = COALESCE(book_extra.group_id, excluded.group_id);
                    """,
                    bindings: [.text(entry.bookID), .text(groupID)]
                )
            } else if intent == .addFromDetail {
                // Detail previously created this row in a second, fallible transaction.
                try db.execute("INSERT INTO book_extra(book_id, last_check_time) VALUES (?, ?) ON CONFLICT(book_id) DO NOTHING;",
                               bindings: [.text(entry.bookID), .double(Date().timeIntervalSince1970)])
            }
            return true
        }
        if didWrite { await didSave?() }
    }

    /// 恢复备份选了「云端/备份优先」时用：不受「只接受不更旧的进度」这条守卫限制。
    func saveReplacingNewer(_ entry: ReadingProgressEntry) async throws {
        let stmt = makeProgressInsertStatement(from: entry, policy: .restore)
        try await database.execute(stmt.sql, bindings: stmt.bindings)
        await didSave?()
    }

    func remove(bookID: String) async throws {
        try await database.execute(
            "DELETE FROM reading_progress WHERE id = ?;",
            bindings: [.text(bookID)]
        )
        await didRemove?()
    }

    func removeTrialFootprints(bookIDs: [String]) async throws -> Int {
        guard !bookIDs.isEmpty else { return 0 }
        let count = try await database.withTransaction { db in
            var removed = 0
            for start in stride(from: 0, to: bookIDs.count, by: 500) {
                let ids = bookIDs[start..<min(start + 500, bookIDs.count)]
                let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
                try db.execute(
                    "DELETE FROM reading_progress WHERE in_bookshelf = 0 AND id IN (\(placeholders));",
                    bindings: ids.map(SQLiteValue.text)
                )
                removed += Int(try db.query("SELECT changes() AS n;").first?.integer("n") ?? 0)
            }
            return removed
        }
        if count > 0 { await didRemove?() }
        return count
    }

    func count() async throws -> Int {
        let rows = try await database.query("SELECT COUNT(*) AS total FROM reading_progress;")
        return Int(rows.first?.integer("total") ?? 0)
    }

    func countBookshelf() async throws -> Int {
        let rows = try await database.query("SELECT COUNT(*) AS total FROM reading_progress WHERE in_bookshelf != 0;")
        return Int(rows.first?.integer("total") ?? 0)
    }

    static func makeProgressEntry(from row: [String: SQLiteValue]) -> ReadingProgressEntry {
        let bookID = row.string("book_id")
        let chapterURL = row.string("chapter_url")
        // Previous detail additions could save the advertised last chapter
        // with an empty URL and a zeroed locator. A title-only lookup would
        // open that last chapter even after a full catalog was recovered.
        let unstarted = chapterURL.isEmpty && row.double("offset") == 0
            && (row.optionalInteger("chapter_index") ?? 0) == 0
            && (row.optionalInteger("text_offset") ?? 0) == 0
            && (row.optionalInteger("page_index") ?? 0) == 0
            && ["::", "::::"].contains { row.string("chapter_id") == ReadingDataHealth.sourceID(from: bookID) + $0 }
        let chapterTitle = unstarted ? "开始阅读" : row.string("chapter_title")
        let offset = row.double("offset")
        let updatedAt = Date(timeIntervalSince1970: row.double("updated_at"))
        let locator = makeProgressLocator(from: row, chapterTitle: chapterTitle)
        return ReadingProgressEntry(
            bookID: bookID,
            bookTitle: row.optionalString("book_title") ?? "",
            author: row.optionalString("author") ?? "",
            coverURL: row.optionalString("cover_url") ?? "",
            coverLocalPath: row.optionalString("cover_local_path") ?? "",
            chapterURL: chapterURL,
            chapterTitle: chapterTitle,
            offset: offset,
            createdAt: row.optionalDouble("created_at").map(Date.init(timeIntervalSince1970:)) ?? updatedAt,
            updatedAt: updatedAt,
            locator: locator,
            isInBookshelf: (row.optionalInteger("in_bookshelf") ?? 1) != 0
        )
    }

    private static func makeProgressLocator(from row: [String: SQLiteValue], chapterTitle: String) -> ReaderLocator? {
        let bookID = row.string("book_id")
        let chapterURL = row.string("chapter_url")
        let offset = row.double("offset")
        let updatedAt = Date(timeIntervalSince1970: row.double("updated_at"))
        let sourceID = row.optionalString("source_id") ?? ""
        let chapterID = row.optionalString("chapter_id") ?? ""
        let chapterIndex = Int(row.optionalInteger("chapter_index") ?? 0)
        let pageIndex = Int(row.optionalInteger("page_index") ?? Int64(max(Int(offset.rounded()), 0)))
        let totalPages = max(Int(row.optionalInteger("total_pages") ?? 1), 1)
        let readingMode = ReaderReadingMode(rawValue: row.optionalString("reading_mode") ?? "") ?? .paged
        guard !sourceID.isEmpty || !chapterID.isEmpty || row.optionalInteger("text_offset") != nil else {
            return nil
        }
        return ReaderLocator(
            bookID: bookID,
            sourceID: sourceID,
            chapterID: chapterID,
            chapterURL: chapterURL,
            chapterTitle: chapterTitle,
            chapterIndex: chapterIndex,
            paragraphIndex: Int(row.optionalInteger("paragraph_index") ?? 0),
            textOffset: Int(row.optionalInteger("text_offset") ?? 0),
            scrollOffset: row.optionalDouble("scroll_offset") ?? offset,
            pageIndex: pageIndex,
            totalPages: totalPages,
            progressPercent: row.optionalDouble("progress_percent") ?? ReaderProgressUpdate.progressPercent(
                pageIndex: pageIndex,
                totalPages: totalPages
            ),
            fontSize: row.optionalDouble("font_size") ?? 0,
            lineHeight: row.optionalDouble("line_height") ?? 0,
            screenSize: ReaderScreenSize(
                width: row.optionalDouble("screen_width") ?? 0,
                height: row.optionalDouble("screen_height") ?? 0
            ),
            readingMode: readingMode,
            updatedAt: updatedAt
        )
    }
}
