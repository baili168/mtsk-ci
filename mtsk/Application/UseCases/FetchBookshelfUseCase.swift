//
//  FetchBookshelfUseCase.swift
//  mtsk
//
//  Created by Codex on 2026/3/20.
//

import Foundation

struct FetchBookshelfUseCase {
    private static let maxConcurrentEnrichment = 4

    private let progressRepository: ProgressRepositoryProtocol
    private let coverStore: CoverStore
    private let cacheRepository: CacheRepositoryProtocol?
    private let bookExtraRepository: BookExtraRepositoryProtocol?
    private let sourceRepository: SourceRepositoryProtocol?

    init(
        progressRepository: ProgressRepositoryProtocol,
        coverStore: CoverStore,
        cacheRepository: CacheRepositoryProtocol? = nil,
        bookExtraRepository: BookExtraRepositoryProtocol? = nil,
        sourceRepository: SourceRepositoryProtocol? = nil
    ) {
        self.progressRepository = progressRepository
        self.coverStore = coverStore
        self.cacheRepository = cacheRepository
        self.bookExtraRepository = bookExtraRepository
        self.sourceRepository = sourceRepository
    }

    /// - Parameter onProvisional: 从进度快照拼出来的书架行（书名、进度、封面地址、分组），在逐本补全
    ///   （封面缓存、整本目录、书源类型）之前先交出去。补全要解码每本书的缓存目录，书多、目录长时
    ///   要好几秒；首屏先显示这一版，不用对着空白等。临时行没有书源类型，不能用来决定打开哪种阅读器。
    /// 书架要显示全部书：原来默认 100，超过 100 本时更早的书在书架和分组里都看不到、也没法管理。
    /// 与备份、书架计数用的上限一致。
    static let shelfLimit = 10_000

    func execute(
        limit: Int = FetchBookshelfUseCase.shelfLimit,
        onProvisional: (@MainActor ([BookshelfItemViewData]) -> Void)? = nil
    ) async throws -> [BookshelfItemViewData] {
        let progressEntries = try await progressRepository.fetchBookshelfProgress(limit: limit)
        guard !progressEntries.isEmpty else { return [] }

        // 临时行先带上书自己记的封面路径（本地书的封面只有它），不查文件是否还在：补全时再核对。
        var output = progressEntries.map {
            makeBookshelfItem(from: $0, cachedCoverPath: $0.entry.coverLocalPath, catalog: nil, bookExtra: nil, sourceType: nil)
        }
        if let onProvisional {
            let provisional = output
            await onProvisional(provisional)
        }
        let sourceTypes = BookshelfSourceTypeLookup(repository: sourceRepository)
        let concurrency = min(Self.maxConcurrentEnrichment, progressEntries.count)

        await withTaskGroup(of: BookshelfEnrichment.self) { group in
            var iterator = progressEntries.enumerated().makeIterator()

            func scheduleNext() {
                guard let (index, entry) = iterator.next() else { return }
                group.addTask {
                    await self.enrichedItem(index: index, entry: entry, sourceTypes: sourceTypes)
                }
            }

            for _ in 0..<concurrency {
                scheduleNext()
            }

            for await result in group {
                output[result.index] = result.item
                scheduleNext()
            }
        }

        return output
    }

    func itemForResuming(_ entry: ReadingProgressEntry) async -> BookshelfItemViewData {
        let snapshot = BookshelfProgressSnapshot(entry: entry, comic: nil)
        let types = BookshelfSourceTypeLookup(repository: sourceRepository)
        return await enrichedItem(index: 0, entry: snapshot, sourceTypes: types).item
    }

    private func enrichedItem(index: Int, entry progress: BookshelfProgressSnapshot, sourceTypes: BookshelfSourceTypeLookup) async -> BookshelfEnrichment {
        let entry = progress.entry
        let parts = parsedEntryParts(from: entry)

        async let coverPath = resolveCoverPath(
            localPath: entry.coverLocalPath,
            remoteURL: entry.coverURL
        )
        async let catalog = catalogSummary(
            sourceID: parts.sourceID,
            bookID: entry.bookID,
            detailURL: parts.detailURL,
            chapterURL: entry.chapterURL
        )
        async let bookExtra = fetchBookExtra(bookID: entry.bookID)
        async let sourceType = sourceTypes.value(alias: parts.sourceID)

        let cachedCoverPath = await coverPath
        let catalogSummary = await catalog
        let extra = await bookExtra
        let resolvedSourceType = await sourceType
        return BookshelfEnrichment(
            index: index,
            item: makeBookshelfItem(
                from: progress,
                cachedCoverPath: cachedCoverPath,
                catalog: catalogSummary,
                bookExtra: extra,
                sourceType: resolvedSourceType
            )
        )
    }

    private func makeBookshelfItem(
        from progress: BookshelfProgressSnapshot,
        cachedCoverPath: String,
        catalog: BookshelfCatalogSummary?,
        bookExtra: BookExtraEntry?,
        sourceType: String?
    ) -> BookshelfItemViewData {
        let entry = progress.entry
        let parts = parsedEntryParts(from: entry)
        let declaredComic = BookSourceKind.isComic(sourceType)
        // Mixed sources can save comic and text positions for the same book. The
        // matching atomic write identifies a comic read even if the source is text.
        let comic = progress.comic.flatMap { position in
            ReadingDataHealth.urlsMatch(position.chapterURL, entry.chapterURL)
                && (declaredComic || position.updatedAt == entry.updatedAt) ? position : nil
        }
        let placeholder = entry.chapterURL.isEmpty && entry.offset == 0 && (entry.locator?.chapterIndex ?? 0) == 0
        let chapterIndex = comic?.chapterIndex ?? entry.locator?.chapterIndex ?? 0
        let totalChapterNum = bookExtra?.totalChapterNum ?? 0
        let cachedChapterCount = catalog?.chapterCount ?? 0
        let groupID = if let bookExtra { bookExtra.groupID } else { progress.groupID }
        let unread = Self.unreadChapterCount(
            totalChapterNum: totalChapterNum,
            cachedChapterCount: cachedChapterCount,
            readChapterIndex: declaredComic && comic == nil ? 0 : chapterIndex,
            hasReadCurrentChapter: comic?.hasFinishedChapter ?? (!declaredComic && !placeholder)
        )
        let comicReadFraction = (comic != nil || declaredComic) ? unread.map {
            let total = max(totalChapterNum, cachedChapterCount)
            return Double(total - $0) / Double(total)
        } : nil
        return BookshelfItemViewData(
            bookID: entry.bookID,
            sourceID: parts.sourceID,
            sourceType: sourceType,
            detailURL: parts.detailURL,
            title: bookExtra?.customTitle ?? (entry.bookTitle.isEmpty ? "未命名书籍" : entry.bookTitle),
            originalTitle: entry.bookTitle,
            author: entry.author.isEmpty ? "未知作者" : entry.author,
            coverURL: entry.coverURL.isEmpty ? nil : entry.coverURL,
            localCoverPath: customCoverPath(bookExtra) ?? (cachedCoverPath.isEmpty ? nil : cachedCoverPath),
            progressText: placeholder ? "开始阅读" : ReadingDataHealth.progressText(
                chapterURL: entry.chapterURL,
                chapterTitle: entry.chapterTitle,
                detailURL: parts.detailURL
            ),
            chapterURL: entry.chapterURL,
            chapterTitle: placeholder ? "开始阅读" : entry.chapterTitle,
            chapterIndex: chapterIndex,
            cachedChapters: nil,
            isUpdatePaused: bookExtra?.stopUpdate ?? false,
            createdAt: entry.createdAt,
            updatedAt: entry.updatedAt,
            unreadChapterCount: unread,
            comicReadFraction: comicReadFraction,
            comicChapterFinished: comic?.hasFinishedChapter,
            cachedChapterCount: catalog?.chapterCount,
            latestCachedChapterTitle: catalog?.latestChapterTitle,
            cachedChapterListURL: catalog?.catalogURL,
            cachedCatalogRevision: catalog?.cacheRevision,
            groupID: groupID
        )
    }

    /// 总章数取"上次检查更新记下的章数"和"本地缓存目录章数"里较大的那个：
    /// 书架下拉更新会同时刷新两者；只打开过阅读器的书只有缓存目录。
    static func unreadChapterCount(
        totalChapterNum: Int,
        cachedChapterCount: Int,
        readChapterIndex: Int,
        hasReadCurrentChapter: Bool = true
    ) -> Int? {
        let total = max(totalChapterNum, cachedChapterCount)
        guard total > 0 else { return nil }
        let remaining = total - min(max(readChapterIndex, 0), total)
        return max(remaining - (hasReadCurrentChapter ? 1 : 0), 0)
    }

    private func customCoverPath(_ extra: BookExtraEntry?) -> String? {
        guard let name = extra?.customCover, let url = BookCustomCoverFiles.url(for: name),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url.path
    }

    private func parsedEntryParts(from entry: ReadingProgressEntry) -> BookshelfEntryParts {
        return BookshelfEntryParts(
            sourceID: ReadingDataHealth.sourceID(from: entry.bookID),
            detailURL: ReadingDataHealth.detailURL(from: entry.bookID)
        )
    }

    private func resolveCoverPath(localPath: String, remoteURL: String) async -> String {
        if !localPath.isEmpty, FileManager.default.fileExists(atPath: localPath) {
            return localPath
        }
        return await coverStore.cachedPath(forRemoteURL: remoteURL) ?? ""
    }

    /// 书架一本书的目录摘要。存下的摘要仍对应当前缓存行就直接用，不解码任何目录；
    /// 否则按原来的顺序（详情地址直查 → 同源按当前章节查找）取一次完整目录，算出摘要存起来。
    private func catalogSummary(
        sourceID: String,
        bookID: String,
        detailURL: String?,
        chapterURL: String,
        retryIfChanged: Bool = true
    ) async -> BookshelfCatalogSummary? {
        guard let cacheRepository else { return nil }
        let generation = await cacheRepository.catalogGeneration(for: sourceID)
        let direct = Self.directCatalogCandidates(detailURL: detailURL, bookID: bookID)
        let prior = try? await cacheRepository.fetchBookshelfCatalogSummary(bookID: bookID)
        if let stored = prior,
           await isCurrent(stored, sourceID: sourceID, directCandidates: direct, repository: cacheRepository) {
            return stored
        }
        guard let entry = await cachedChapterListEntry(
            sourceID: sourceID,
            candidateURLs: direct, prior: prior,
            chapterURL: chapterURL,
            repository: cacheRepository
        ) else { return nil }
        let chapters = ReaderCatalogOrder.normalize(entry.chapters)
        let summary = BookshelfCatalogSummary(
            bookID: bookID,
            sourceID: sourceID,
            cacheChapterListURL: entry.chapterListURL,
            cacheFetchedAt: entry.fetchedAt.timeIntervalSince1970,
            chapterCount: chapters.count,
            latestChapterTitle: chapters.last(where: { !$0.isVolume })?.title,
            catalogURL: ReadingDataHealth.trustedChapterListURL(entry.chapterListURL) ?? Self.catalogURL(in: chapters)
        )
        do {
            try await cacheRepository.saveBookshelfCatalogSummary(summary, expecting: generation)
        } catch {
            guard !Task.isCancelled else { return nil }
            if await cacheRepository.catalogGeneration(for: sourceID) != generation {
                guard retryIfChanged else { return nil }
                return await catalogSummary(sourceID: sourceID, bookID: bookID, detailURL: detailURL,
                                            chapterURL: chapterURL, retryIfChanged: false)
            }
            // Caching is optional, but a deleted/replaced target cannot be presented.
            guard await isCurrent(summary, sourceID: sourceID, directCandidates: direct, repository: cacheRepository) else { return nil }
        }
        return summary
    }

    /// Only reuse a complete row at its original revision. A newer direct
    /// candidate requires re-selection, not unconditional reuse of the prior URL.
    private func isCurrent(
        _ stored: BookshelfCatalogSummary,
        sourceID: String,
        directCandidates: [String],
        repository: any CacheRepositoryProtocol
    ) async -> Bool {
        guard stored.sourceID == sourceID,
              let fetchedAts = try? await repository.chapterListFetchedAt(
                sourceID: sourceID, chapterListURL: stored.cacheChapterListURL
              ),
              fetchedAts.contains(where: { abs($0 - stored.cacheFetchedAt) < 0.000001 }) else { return false }
        let storedKey = normalizedChapterURLMatchText(stored.cacheChapterListURL)
        for candidate in directCandidates {
            if normalizedChapterURLMatchText(candidate) == storedKey { return true }
            if let rows = try? await repository.chapterListFetchedAt(sourceID: sourceID, chapterListURL: candidate),
               rows.contains(where: { $0 > stored.cacheFetchedAt }) { return false }
        }
        return true
    }

    private static func directCatalogCandidates(detailURL: String?, bookID: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for candidateURL in [detailURL, ReadingDataHealth.detailURL(from: bookID)] {
            guard let candidateURL = candidateURL?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !candidateURL.isEmpty,
                  seen.insert(normalizedChapterURLMatchText(candidateURL)).inserted else { continue }
            result.append(candidateURL)
        }
        return result
    }

    private func cachedChapterListEntry(
        sourceID: String,
        candidateURLs: [String],
        prior: BookshelfCatalogSummary?,
        chapterURL: String,
        repository: any CacheRepositoryProtocol
    ) async -> ChapterListCacheEntry? {
        var candidates = candidateURLs
        if let prior, prior.sourceID == sourceID, prior.chapterCount > 1,
           !candidates.contains(where: { normalizedChapterURLMatchText($0) == normalizedChapterURLMatchText(prior.cacheChapterListURL) }) {
            candidates.append(prior.cacheChapterListURL)
        }
        var single: ChapterListCacheEntry?
        for candidateURL in candidates {
            if let cached = try? await repository.fetchChapterList(
                sourceID: sourceID,
                chapterListURL: candidateURL
            ), cached.isUsableCompleteCatalog, cached.sourceID == sourceID,
               !cached.chapters.isEmpty, cached.chapters.allSatisfy({ $0.sourceID == sourceID }) {
                if cached.chapters.count == 1 { single = cached; continue }
                return cached
            }
        }
        if let cached = try? await repository.fetchChapterListContaining(
            sourceID: sourceID,
            chapterURL: chapterURL
        ), cached.isUsableCompleteCatalog, cached.sourceID == sourceID,
           !cached.chapters.isEmpty, cached.chapters.allSatisfy({ $0.sourceID == sourceID }) {
            return cached
        }
        return single
    }

    /// 书架行的完整缓存目录（开书、漫画目录用）：按摘要记下的缓存行读一份，排序归一化后返回。
    /// 没有摘要（测试替身、旧数据）时按原路径查找。
    func cachedChapters(for item: BookshelfItemViewData) async -> [ChapterItem]? {
        guard let cacheRepository else { return nil }
        let direct = Self.directCatalogCandidates(detailURL: item.detailURL, bookID: item.bookID)
        let prior = try? await cacheRepository.fetchBookshelfCatalogSummary(bookID: item.bookID)
        if let stored = prior,
           await isCurrent(stored, sourceID: item.sourceID, directCandidates: direct, repository: cacheRepository),
           let cached = try? await cacheRepository.fetchChapterList(
               sourceID: item.sourceID, chapterListURL: stored.cacheChapterListURL
           ), cached.isUsableCompleteCatalog, cached.sourceID == item.sourceID,
           abs(cached.fetchedAt.timeIntervalSince1970 - stored.cacheFetchedAt) < 0.000001,
           !cached.chapters.isEmpty, cached.chapters.allSatisfy({ $0.sourceID == item.sourceID }) {
            return ReaderCatalogOrder.normalize(cached.chapters)
        }
        guard let entry = await cachedChapterListEntry(
            sourceID: item.sourceID,
            candidateURLs: direct, prior: prior,
            chapterURL: item.chapterURL,
            repository: cacheRepository
        ) else { return nil }
        return ReaderCatalogOrder.normalize(entry.chapters)
    }

    /// 刷新目录、开书时用的目录地址：取章节 detailUrl 里第一个可信、且不是章节自身地址的那个。
    static func catalogURL(in chapters: [ChapterItem]) -> String? {
        chapters.lazy.compactMap { chapter -> String? in
            guard let candidate = ReadingDataHealth.trustedChapterListURL(chapter.detailUrl),
                  !ReadingDataHealth.urlsMatch(candidate, chapter.url) else { return nil }
            return candidate
        }.first
    }

    private func fetchBookExtra(bookID: String) async -> BookExtraEntry? {
        guard let bookExtraRepository else { return nil }
        return try? await bookExtraRepository.fetch(bookID: bookID)
    }

    private struct BookshelfEntryParts {
        let sourceID: String
        let detailURL: String?
    }

    private struct BookshelfEnrichment: Sendable {
        let index: Int
        let item: BookshelfItemViewData
    }
}

/// One lookup (including misses) per alias per load. No cache survives source edits.
private actor BookshelfSourceTypeLookup {
    let repository: SourceRepositoryProtocol?
    private var tasks: [String: Task<String?, Never>] = [:]
    init(repository: SourceRepositoryProtocol?) { self.repository = repository }
    func value(alias: String) async -> String? {
        if let task = tasks[alias] { return await task.value }
        let task = Task { [repository] in try? await repository?.fetchSourceType(alias: alias) }
        tasks[alias] = task
        return await task.value
    }
}
