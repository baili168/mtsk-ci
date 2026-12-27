//
//  SQLiteCacheRepository.swift
//  mtsk
//
//  PR-13（2026-09-23 结构债清偿）：自 Repositories.swift 按顶层声明切分。
//  行内容逐字节搬移（除注明的 lint 整形），豁免注释已随原文件移除。
//

import Foundation

/// Optional diagnostics hook; production scans do not suspend at these observation points.
enum ChapterCacheMarkScanEvent: Sendable, Equatable {
    case willReadPayload
    case didReadPayload
    case finishedBatch(Int)
}

actor SQLiteCacheRepository: CacheMaintenanceRepositoryProtocol {
    static let chapterContentDidChange = Notification.Name("mtsk.chapterContentDidChange")
    let database: Database
    let decoder = JSONDecoder()
    let encoder = JSONEncoder()
    let fileStore: ChapterContentFileStore
    private let operationGate: ChapterCacheOperationGate
    let markScanObserver: (@Sendable (ChapterCacheMarkScanEvent) async throws -> Void)?
    static let markScanBatchSize = 32

    init(
        database: Database,
        fileStore: ChapterContentFileStore = ChapterContentFileStore(),
        operationGate: ChapterCacheOperationGate? = nil,
        markScanObserver: (@Sendable (ChapterCacheMarkScanEvent) async throws -> Void)? = nil
    ) {
        self.database = database
        self.fileStore = fileStore
        self.operationGate = operationGate ?? database.chapterCacheOperationGate
        self.markScanObserver = markScanObserver
    }

    private func withExclusiveCacheAccess<T>(
        _ operation: () async throws -> T
    ) async throws -> T {
        try await operationGate.acquire()
        do {
            try Task.checkCancellation()
            let result = try await operation()
            await operationGate.release()
            return result
        } catch {
            await operationGate.release()
            throw error
        }
    }

    func fetch(sourceID: String, chapterURL: String) async throws -> ChapterCacheEntry? {
        try await fetch(sourceID: sourceID, chapterURL: chapterURL, bookURL: nil)
    }

    func fetch(sourceID: String, chapterURL: String, bookURL: String?) async throws -> ChapterCacheEntry? {
        try await withExclusiveCacheAccess {
            try await fetchLocked(sourceID: sourceID, chapterURL: chapterURL, bookURL: bookURL)
        }
    }

    func cachedChapterIDs(sourceID: String, chapterIDs: [String]) async throws -> Set<String> {
        // Key preparation can also be large; keep it outside the cache gate and
        // off this actor so a catalog scan cannot delay a foreground chapter read.
        let lookup = try await Self.makeChapterMarkLookup(sourceID: sourceID, chapterIDs: chapterIDs)
        return try await cachedChapterIDs(sourceID: sourceID, lookup: lookup)
    }

    /// Map verified disk keys back to the original catalog row IDs. They have different formats.
    func cachedChapterIDs(sourceID: String, chapters: [ChapterItem], fallbackBookURL: String?) async throws -> Set<String> {
        let lookup = try await Self.catalogMarkLookup(sourceID: sourceID, chapters: chapters, fallbackBookURL: fallbackBookURL)
        return try await cachedChapterIDs(sourceID: sourceID, lookup: lookup)
    }

    private func cachedChapterIDs(sourceID: String, lookup: ChapterMarkLookup) async throws -> Set<String> {
        var cachedIDs = Set<String>()
        var start = 0
        var batchNumber = 0
        while start < lookup.queryIDs.count {
            try Task.checkCancellation()
            let end = min(start + Self.markScanBatchSize, lookup.queryIDs.count)
            let keys = Array(lookup.queryIDs[start..<end])
            let found = try await withExclusiveCacheAccess {
                try await cachedChapterIDsLocked(
                    sourceID: sourceID, queryIDs: keys, requestedByQueryID: lookup.requestedByQueryID
                )
            }
            cachedIDs.formUnion(found)
            start = end
            batchNumber += 1
            // The shared gate is already released here. A queued foreground
            // fetch/save gets its turn before the next integrity batch.
            try Task.checkCancellation()
            try await markScanObserver?(.finishedBatch(batchNumber))
            await Task.yield()
        }
        try Task.checkCancellation()
        return cachedIDs
    }

    private struct ChapterMarkLookup: Sendable {
        var queryIDs: [String] = []
        var requestedByQueryID: [String: Set<String>] = [:]

        mutating func add(_ key: String, requestedID: String) {
            if requestedByQueryID[key] == nil { queryIDs.append(key) }
            requestedByQueryID[key, default: []].insert(requestedID)
        }
    }

    nonisolated private static func catalogMarkLookup(
        sourceID: String, chapters: [ChapterItem], fallbackBookURL: String?
    ) async throws -> ChapterMarkLookup {
        var result = ChapterMarkLookup()
        let normalizer = URLNormalizer()
        var prefixes: [String: String] = [:]
        for chapter in chapters {
            try Task.checkCancellation()
            guard chapter.sourceID == sourceID, !chapter.isVolume,
                  let rawURL = trimmedNonEmptyString(chapter.url),
                  let bookURL = chapter.contentCacheBookURL(fallback: fallbackBookURL) else { continue }
            let prefix: String
            if let cached = prefixes[bookURL] {
                prefix = cached
            } else {
                prefix = ChapterCacheEntry.keyPrefix(sourceID: sourceID, bookURL: bookURL)
                prefixes[bookURL] = prefix
            }
            let rowID = chapter.id
            result.add(prefix + normalizedChapterURLMatchText(rawURL), requestedID: rowID)
            let repaired = normalizer.repairOverEscapedPercentEncoding(rawURL)
            if repaired != rawURL {
                result.add(prefix + normalizedChapterURLMatchText(repaired), requestedID: rowID)
            }
        }
        return result
    }

    func notifyChapterContentChange(sourceID: String? = nil) {
        let info = sourceID.map { ["sourceID": $0] }
        NotificationCenter.default.post(name: Self.chapterContentDidChange, object: self, userInfo: info)
    }

    nonisolated private static func makeChapterMarkLookup(sourceID: String, chapterIDs: [String]) async throws -> ChapterMarkLookup {
        try Task.checkCancellation()
        var result = ChapterMarkLookup()
        var seen = Set<String>()
        let prefix = sourceID + "::"
        for (index, requestedID) in chapterIDs.enumerated() {
            try Task.checkCancellation()
            guard !requestedID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seen.insert(requestedID).inserted else { continue }
            result.add(requestedID, requestedID: requestedID)
            if requestedID.hasPrefix(prefix) {
                let chapterURL = String(requestedID.dropFirst(prefix.count))
                result.add(sourceID + "::" + normalizedChapterURLMatchText(chapterURL), requestedID: requestedID)
            }
            if index % 64 == 63 { await Task.yield() }
        }
        return result
    }

    func fetchAll(limit: Int) async throws -> [ChapterCacheEntry] {
        try await withExclusiveCacheAccess {
            try await fetchAllLocked(limit: limit)
        }
    }

    func save(_ entry: ChapterCacheEntry) async throws {
        try await withExclusiveCacheAccess {
            try await saveLocked(entry)
        }
    }

    func remove(sourceID: String, chapterURL: String) async throws {
        try await remove(sourceID: sourceID, chapterURL: chapterURL, bookURL: nil)
    }

    func remove(sourceID: String, chapterURL: String, bookURL: String?) async throws {
        try await withExclusiveCacheAccess {
            if let bookURL, !bookURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let scopedID = ChapterCacheEntry.id(sourceID: sourceID, chapterURL: chapterURL, bookURL: bookURL)
                try await removeLocked(ids: [scopedID])
            } else {
                let normalizedID = ChapterCacheEntry.id(sourceID: sourceID, chapterURL: chapterURL)
                let legacyID = "\(sourceID)::\(chapterURL)"
                let ids = normalizedID == legacyID ? [normalizedID] : [normalizedID, legacyID]
                try await removeLocked(ids: ids)
            }
        }
    }

    func fetchChapterList(sourceID: String, chapterListURL: String) async throws -> ChapterListCacheEntry? {
        try await withExclusiveCacheAccess {
            try await fetchChapterListLocked(sourceID: sourceID, chapterListURL: chapterListURL)
        }
    }

    func fetchChapterListContaining(sourceID: String, chapterURL: String) async throws -> ChapterListCacheEntry? {
        try await withExclusiveCacheAccess {
            let targetKey = normalizedChapterURLMatchText(chapterURL)
            guard !sourceID.isEmpty, !targetKey.isEmpty else { return nil }
            // 原始 JSON 里含目标地址片段的行排在前面：通常第一行就命中，不必把同源每份目录都解码
            //（书山一份约 2 MB）。只改顺序不做过滤，匹配仍按下面的归一化比较，结果与原来一致。
            let rows = try await database.query(
                """
                SELECT * FROM chapter_list_cache
                WHERE source_id = ? AND catalog_state = 'complete'
                ORDER BY (instr(chapters_json, ?) > 0) DESC, fetched_at DESC
                LIMIT 100;
                """,
                bindings: [.text(sourceID), .text(Self.rawJSONProbe(for: chapterURL))]
            )
            for row in rows {
                let entry = try decodeChapterListCache(row)
                if entry.chapters.contains(where: {
                    normalizedChapterURLMatchText($0.url) == targetKey
                }) {
                    return entry
                }
            }
            return nil
        }
    }

    /// 地址里最长的一段不含 `/`、引号、反斜杠的片段：JSONEncoder 会把 `/` 转义成 `\/`，
    /// 整串地址在原始 JSON 里找不到。片段太短（< 8）时返回空串，排序退化为原来的按时间。
    static func rawJSONProbe(for url: String) -> String {
        let longest = url.components(separatedBy: CharacterSet(charactersIn: "/\"\\"))
            .max(by: { $0.count < $1.count }) ?? ""
        return longest.count >= 8 ? longest : ""
    }

    func fetchBookshelfCatalogSummary(bookID: String) async throws -> BookshelfCatalogSummary? {
        let rows = try await database.query(
            "SELECT * FROM bookshelf_catalog_summary WHERE book_id = ? LIMIT 1;",
            bindings: [.text(bookID)]
        )
        guard let row = rows.first else { return nil }
        return BookshelfCatalogSummary(
            bookID: row.string("book_id"),
            sourceID: row.string("source_id"),
            cacheChapterListURL: row.string("cache_chapter_list_url"),
            cacheFetchedAt: row.double("cache_fetched_at"),
            chapterCount: Int(row.integer("chapter_count")),
            latestChapterTitle: row.optionalString("latest_chapter_title"),
            catalogURL: row.optionalString("catalog_url")
        )
    }

    func catalogGeneration(for sourceID: String) async -> UInt64 { await operationGate.catalogGeneration(for: sourceID) }

    func saveBookshelfCatalogSummary(_ summary: BookshelfCatalogSummary, expecting generation: UInt64) async throws {
        try await withExclusiveCacheAccess {
            // The row may still exist even when a newer TOC at another URL
            // superseded it. Do not re-publish a snapshot across that write.
            guard await operationGate.catalogGeneration(for: summary.sourceID) == generation else {
                throw ReaderError.storageFailure("目录已变更，请刷新书架。")
            }
            let normalized = summary.sourceID + "::" + normalizedChapterURLMatchText(summary.cacheChapterListURL)
            let legacy = summary.sourceID + "::" + summary.cacheChapterListURL
            let rows = try await database.query("""
                INSERT OR REPLACE INTO bookshelf_catalog_summary (
                    book_id, source_id, cache_chapter_list_url, cache_fetched_at,
                    chapter_count, latest_chapter_title, catalog_url
                ) SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7 WHERE EXISTS (
                    SELECT 1 FROM chapter_list_cache WHERE source_id = ?2 AND catalog_state = 'complete'
                      AND id = (SELECT id FROM chapter_list_cache WHERE id IN (?8, ?9)
                                ORDER BY (id = ?8) DESC LIMIT 1)
                      AND ABS(fetched_at - ?4) < 0.000001
                ) RETURNING book_id;
                """, bindings: [
                    .text(summary.bookID), .text(summary.sourceID), .text(summary.cacheChapterListURL),
                    .double(summary.cacheFetchedAt), .integer(Int64(summary.chapterCount)),
                    summary.latestChapterTitle.map(SQLiteValue.text) ?? .null,
                    summary.catalogURL.map(SQLiteValue.text) ?? .null, .text(normalized), .text(legacy)
                ])
            guard !rows.isEmpty else { throw ReaderError.storageFailure("目录缓存已失效，请刷新书架。") }
        }
    }

    func chapterListFetchedAt(sourceID: String, chapterListURL: String) async throws -> [Double] {
        // 与 fetchChapterListLocked 同一套行键：规范 id 优先，旧 id 兜底。
        let normalizedID = "\(sourceID)::\(normalizedChapterURLMatchText(chapterListURL))"
        let legacyID = "\(sourceID)::\(chapterListURL)"
        let rows = try await database.query(
            """
            SELECT fetched_at FROM (
                SELECT source_id, fetched_at, catalog_state FROM chapter_list_cache
                WHERE id IN (?1, ?2) ORDER BY (id = ?1) DESC LIMIT 1
            ) WHERE source_id = ?3 AND catalog_state = 'complete';
            """,
            bindings: [.text(normalizedID), .text(legacyID), .text(sourceID)]
        )
        return rows.map { $0.double("fetched_at") }
    }

    func chapterListTocHtml(sourceID: String, chapterListURL: String) async throws -> String? {
        // 与 fetchChapterListLocked 同一套选行规则：有规范 id 的行就用它（即便它没存 HTML），没有才看旧 id。
        let normalizedID = "\(sourceID)::\(normalizedChapterURLMatchText(chapterListURL))"
        let legacyID = "\(sourceID)::\(chapterListURL)"
        let rows = try await database.query(
            "SELECT id, toc_html FROM chapter_list_cache WHERE id IN (?, ?);",
            bindings: [.text(normalizedID), .text(legacyID)]
        )
        let row = rows.first { $0.string("id") == normalizedID } ?? rows.first { $0.string("id") == legacyID }
        return row?.optionalString("toc_html")
    }

    func saveChapterList(_ entry: ChapterListCacheEntry) async throws {
        try await saveChapterList(entry, expectingRawJSON: nil)
    }

    func saveChapterList(_ entry: ChapterListCacheEntry, expectingRawJSON: String?) async throws {
        try await withExclusiveCacheAccess {
            try await saveChapterListLocked(entry, expectingRawJSON: expectingRawJSON)
            await operationGate.didWriteCatalog(for: entry.sourceID)
        }
    }

    func remove(ids: [String]) async throws {
        try await withExclusiveCacheAccess {
            try await removeLocked(ids: ids)
        }
    }

    func pruneChapterContentCache(maxBytes: Int, keeping protectedIDs: Set<String> = []) async throws {
        try await withExclusiveCacheAccess {
            try await pruneChapterContentCacheLocked(maxBytes: maxBytes, keeping: protectedIDs)
        }
    }

    /// PR-16/F2: 孤儿正文文件回收 —— 枚举根目录对照 chapter_cache.file_path
    /// 引用集合, 删除无行引用的文件。独占锁内快照(写路径同锁), 幂等可重试;
    /// 失效清理失败的残留与历史累积孤儿都由它兜底。返回本次删除数。
    func sweepOrphanContentFiles() async throws -> Int {
        try await withExclusiveCacheAccess {
            let rows = try await database.query("SELECT file_path FROM chapter_cache;")
            let referenced = Set(rows.map { fileStore.canonicalKey($0.string("file_path")) }.filter { !$0.isEmpty })
            var removed = 0
            for filePath in fileStore.listPayloadFilePaths() where !referenced.contains(filePath) {
                try fileStore.remove(filePath: filePath)
                removed += 1
            }
            return removed
        }
    }

    /// 正文缓存文件总字节数（「缓存管理」显示用；按写入时记下的 byte_count 汇总）。
    func contentBytes() async throws -> Int64 {
        try await withExclusiveCacheAccess {
            let rows = try await database.query("SELECT COALESCE(SUM(byte_count), 0) AS total FROM chapter_cache;")
            return rows.first?.integer("total") ?? 0
        }
    }

    func count() async throws -> Int {
        try await withExclusiveCacheAccess {
            let contentRows = try await database.query("SELECT COUNT(*) AS total FROM chapter_cache;")
            let listRows = try await database.query("SELECT COUNT(*) AS total FROM chapter_list_cache;")
            return Int(contentRows.first?.integer("total") ?? 0)
                + Int(listRows.first?.integer("total") ?? 0)
        }
    }

    func clear() async throws {
        try await withExclusiveCacheAccess {
            try await database.executeTransaction([
                SQLiteStatement("DELETE FROM chapter_cache;"),
                SQLiteStatement("DELETE FROM chapter_list_cache;"),
                SQLiteStatement("DELETE FROM bookshelf_catalog_summary;")
            ])
            await operationGate.didWriteCatalog()
            notifyChapterContentChange()
            try fileStore.clear()
        }
    }
}
