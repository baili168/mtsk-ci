//
//  SQLiteComicRepositories.swift
//  mtsk
//
//  PR-13（2026-09-23 结构债清偿）：自 Repositories.swift 按顶层声明切分。
//  行内容逐字节搬移（除注明的 lint 整形），豁免注释已随原文件移除。
//

import Foundation
actor SQLiteComicManifestRepository: ComicManifestRepositoryProtocol {
    private let database: Database
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(database: Database) {
        self.database = database
    }

    /// 章节键沿用 chapter_cache 语义：source + 归一化 URL；bookID 非空时加作用域，
    /// 同一章节 URL 被不同书籍引用时互不覆盖。
    static func manifestID(sourceID: String, chapterURL: String, bookID: String?) -> String {
        let normalized = normalizedChapterURLMatchText(chapterURL)
        guard let bookID = bookID?.trimmingCharacters(in: .whitespacesAndNewlines), !bookID.isEmpty else {
            return "\(sourceID)::\(normalized)"
        }
        return "\(sourceID)::\(bookID)::\(normalized)"
    }

    func fetch(sourceID: String, chapterURL: String, bookID: String?) async throws -> ComicChapterManifest? {
        let rows = try await database.query(
            "SELECT manifest_json FROM comic_chapter_manifest WHERE id = ? LIMIT 1;",
            bindings: [.text(Self.manifestID(sourceID: sourceID, chapterURL: chapterURL, bookID: bookID))]
        )
        guard let row = rows.first else { return nil }
        return try decoder.decode(ComicChapterManifest.self, from: Data(row.string("manifest_json").utf8))
    }

    func save(_ manifest: ComicChapterManifest) async throws {
        let data = try encoder.encode(manifest)
        try await database.execute(
            """
            INSERT INTO comic_chapter_manifest (
                id, book_id, source_id, chapter_url, revision, manifest_json, fetched_at
            ) VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
                book_id = excluded.book_id,
                source_id = excluded.source_id,
                chapter_url = excluded.chapter_url,
                revision = excluded.revision,
                manifest_json = excluded.manifest_json,
                fetched_at = excluded.fetched_at;
            """,
            bindings: [
                .text(Self.manifestID(
                    sourceID: manifest.sourceID, chapterURL: manifest.chapterURL, bookID: manifest.bookID
                )),
                .text(manifest.bookID),
                .text(manifest.sourceID),
                .text(manifest.chapterURL),
                .text(manifest.revision),
                .text(String(bytes: data, encoding: .utf8) ?? ""),
                .double(manifest.fetchedAt.timeIntervalSince1970)
            ]
        )
    }

    func remove(sourceID: String, chapterURL: String, bookID: String?) async throws {
        try await database.execute(
            "DELETE FROM comic_chapter_manifest WHERE id = ?;",
            bindings: [.text(Self.manifestID(sourceID: sourceID, chapterURL: chapterURL, bookID: bookID))]
        )
    }

    func removeBook(bookID: String) async throws {
        try await database.execute(
            "DELETE FROM comic_chapter_manifest WHERE book_id = ?;",
            bindings: [.text(bookID)]
        )
    }
}

func makeComicProgressInsertStatement(from locator: ComicReaderLocator) -> SQLiteStatement {
    SQLiteStatement(
        """
        INSERT INTO comic_reading_progress (
            book_id, source_id, chapter_id, chapter_url, chapter_title,
            chapter_index, page_index, page_count, progress_in_page, mode, updated_at
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT(book_id) DO UPDATE SET
            source_id = excluded.source_id,
            chapter_id = excluded.chapter_id,
            chapter_url = excluded.chapter_url,
            chapter_title = excluded.chapter_title,
            chapter_index = excluded.chapter_index,
            page_index = excluded.page_index,
            page_count = excluded.page_count,
            progress_in_page = excluded.progress_in_page,
            mode = excluded.mode,
            updated_at = excluded.updated_at
        WHERE excluded.updated_at >= comic_reading_progress.updated_at;
        """,
        bindings: [
            .text(locator.bookID),
            .text(locator.sourceID),
            .text(locator.chapterID),
            .text(locator.chapterURL),
            .text(locator.chapterTitle),
            .integer(Int64(locator.chapterIndex)),
            .integer(Int64(locator.pageIndex)),
            .integer(Int64(locator.pageCount)),
            .double(Double(locator.progressInPage)),
            .text(locator.mode),
            .double(locator.updatedAt.timeIntervalSince1970)
        ]
    )
}

actor SQLiteComicReadingProgressRepository: ComicReadingProgressRepositoryProtocol {
    private let database: Database
    private let didSaveProgress: (@MainActor @Sendable () -> Void)?

    init(database: Database, didSaveProgress: (@MainActor @Sendable () -> Void)? = nil) {
        self.database = database
        self.didSaveProgress = didSaveProgress
    }

    func fetch(bookID: String) async throws -> ComicReaderLocator? {
        let rows = try await database.query(
            "SELECT * FROM comic_reading_progress WHERE book_id = ? LIMIT 1;",
            bindings: [.text(bookID)]
        )
        guard let row = rows.first else { return nil }
        return ComicReaderLocator(
            bookID: row.string("book_id"),
            sourceID: row.optionalString("source_id") ?? "",
            chapterID: row.optionalString("chapter_id") ?? "",
            chapterURL: row.optionalString("chapter_url") ?? "",
            chapterTitle: row.optionalString("chapter_title") ?? "",
            chapterIndex: Int(row.integer("chapter_index")),
            pageIndex: Int(row.integer("page_index")),
            pageCount: Int(row.integer("page_count")),
            progressInPage: Float(row.double("progress_in_page")),
            mode: row.optionalString("mode") ?? ComicReadingMode.scroll.rawValue,
            updatedAt: Date(timeIntervalSince1970: row.double("updated_at"))
        )
    }

    func fetchAll(limit: Int) async throws -> [ComicReaderLocator] {
        let rows = try await database.query("""
            SELECT * FROM comic_reading_progress ORDER BY updated_at DESC, book_id LIMIT ?;
            """, bindings: [.integer(Int64(max(1, limit)))])
        return rows.map { row in
            ComicReaderLocator(bookID: row.string("book_id"), sourceID: row.optionalString("source_id") ?? "",
                chapterID: row.optionalString("chapter_id") ?? "", chapterURL: row.optionalString("chapter_url") ?? "",
                chapterTitle: row.optionalString("chapter_title") ?? "", chapterIndex: Int(row.integer("chapter_index")),
                pageIndex: Int(row.integer("page_index")), pageCount: Int(row.integer("page_count")),
                progressInPage: Float(row.double("progress_in_page")),
                mode: row.optionalString("mode") ?? ComicReadingMode.scroll.rawValue,
                updatedAt: Date(timeIntervalSince1970: row.double("updated_at")))
        }
    }

    func save(_ locator: ComicReaderLocator) async throws {
        let stmt = makeComicProgressInsertStatement(from: locator)
        try await database.execute(stmt.sql, bindings: stmt.bindings)
    }

    @discardableResult
    func saveAtomic(locator: ComicReaderLocator, generalProgress: ReadingProgressEntry?) async throws -> Bool {
        let comicStmt = makeComicProgressInsertStatement(from: locator)
        let generalStmt = generalProgress.map { makeProgressInsertStatement(from: $0) }
        let changed = try await database.executeAtomicComicProgress(
            comicStatement: comicStmt,
            generalStatement: generalStmt
        )
        if changed, generalProgress != nil { await didSaveProgress?() }
        return changed
    }

    func remove(bookID: String) async throws {
        try await database.execute(
            "DELETE FROM comic_reading_progress WHERE book_id = ?;",
            bindings: [.text(bookID)]
        )
    }
}
