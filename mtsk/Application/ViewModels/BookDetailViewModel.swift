//
//  BookDetailViewModel.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Combine
import Foundation

@MainActor
final class BookDetailViewModel: ObservableObject {
    @Published private(set) var detail: BookDetailModel?
    @Published private(set) var report: SourceRunReport?
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var accessFailure: SourceAccessFailure?
    @Published private(set) var isInBookshelf = false

    /// Use list metadata for the header while the detail request is pending.
    var displayDetail: BookDetailModel? {
        detail ?? (errorMessage == nil ? fallbackDetail() : nil)
    }

    var currentSourceID: String {
        detail?.sourceID ?? item.sourceID
    }
    @Published private(set) var availableSources: [AlternativeSource] = []
    @Published private(set) var isLoadingSources = false
    @Published private(set) var sourceSearchProgress: CandidateSearchProgress?
    @Published private(set) var sourceSearchErrorMessage: String?
    private let candidateSearchRunner = AlternativeSourceSearchRunner()
    private var sourceSearchID: UUID?
    @Published private(set) var currentProgress: ReadingProgressEntry?
    @Published private(set) var bookExtra: BookExtraEntry?
    private var bookshelfStatusRequestID: UUID?
    @Published private(set) var currentSourceType: String
    @Published private(set) var chapterListViewModel: ChapterListViewModel?
    @Published private(set) var isBookshelfActionRunning = false
    @Published private(set) var bookID: String
    @Published var sourceSwitchConflict: SourceSwitchConflict?
    /// 最近一次换源提交成功的结果（漫画阅读器据此重建新源 session；
    /// 文字/目录入口暂不消费，仅详情数据已通过 applyCommitResult 更新）。
    @Published private(set) var lastCompletedSwitch: PreparedSourceSwitch?

    @Published private(set) var item: SearchBookItem
    private var sourceSwitchObserver: AnyCancellable?
    let fetchChapterListUseCase: FetchChapterListUseCase
    let fetchChapterContentUseCase: FetchChapterContentUseCase
    let saveReadingProgressUseCase: SaveReadingProgressUseCase
    let progressRepository: any ProgressRepositoryProtocol
    let bookExtraRepository: any BookExtraRepositoryProtocol

    let searchBooksUseCase: SearchBooksUseCase
    let fetchBookDetailUseCase: FetchBookDetailUseCase
    let switchBookSourceUseCase: SwitchBookSourceUseCase
    /// 漫画进度仓：换源准备阶段读取**最新**漫画章节身份（general currentProgress
    /// 可能是进详情时的旧快照，且 comic 迁移仓库不搬漫画行）。
    let comicProgressRepository: (any ComicReadingProgressRepositoryProtocol)?
    let commitPreparedSourceSwitchUseCase: any CommitPreparedSourceSwitchUseCaseProtocol
    private lazy var sourceSwitchCoordinator = SourceSwitchCoordinator(
        switchBookSourceUseCase: switchBookSourceUseCase,
        commitPreparedSourceSwitchUseCase: commitPreparedSourceSwitchUseCase,
        progressRepository: progressRepository,
        sourceRepository: sourceRepository
    )
    @Published private(set) var isSwitchingSource: Bool = false
    private var sourceSwitchOperationID: UUID?
    private(set) var sourceRepository: SQLiteSourceRepository
    private let removeBookFromBookshelfUseCase: RemoveBookFromBookshelfUseCase
    /// Set by factories with container access; detail failures land in
    /// exports when present.
    private let appLogger: AppLogger?
    private var chapterListViewModelKey: String?
    private var chapterListPrefetchTask: Task<Void, Never>?
    private var hasLoadedRemoteDetail = false

    init(
        item: SearchBookItem,
        searchBooksUseCase: SearchBooksUseCase,
        fetchBookDetailUseCase: FetchBookDetailUseCase,
        fetchChapterListUseCase: FetchChapterListUseCase,
        fetchChapterContentUseCase: FetchChapterContentUseCase,
        saveReadingProgressUseCase: SaveReadingProgressUseCase,
        progressRepository: any ProgressRepositoryProtocol,
        bookExtraRepository: any BookExtraRepositoryProtocol,
        removeBookFromBookshelfUseCase: RemoveBookFromBookshelfUseCase,
        sourceRepository: SQLiteSourceRepository,
        switchBookSourceUseCase: SwitchBookSourceUseCase? = nil,
        commitPreparedSourceSwitchUseCase: any CommitPreparedSourceSwitchUseCaseProtocol,
        preferredBookID: String? = nil,
        appLogger: AppLogger? = nil,
        comicProgressRepository: (any ComicReadingProgressRepositoryProtocol)? = nil
    ) {
        self.item = item
        self.bookID = trimmedNonEmptyString(preferredBookID) ?? item.id
        self.currentSourceType = item.sourceType ?? "text"
        self.searchBooksUseCase = searchBooksUseCase
        self.fetchBookDetailUseCase = fetchBookDetailUseCase
        self.fetchChapterListUseCase = fetchChapterListUseCase
        self.fetchChapterContentUseCase = fetchChapterContentUseCase
        self.saveReadingProgressUseCase = saveReadingProgressUseCase
        self.progressRepository = progressRepository
        self.bookExtraRepository = bookExtraRepository
        self.removeBookFromBookshelfUseCase = removeBookFromBookshelfUseCase
        self.sourceRepository = sourceRepository
        self.switchBookSourceUseCase = switchBookSourceUseCase ?? SwitchBookSourceUseCase(
            fetchBookDetailUseCase: fetchBookDetailUseCase,
            fetchChapterListUseCase: fetchChapterListUseCase,
            fetchChapterContentUseCase: fetchChapterContentUseCase,
            searchBooksUseCase: searchBooksUseCase,
            sourceRepository: sourceRepository,
            appLogger: appLogger ?? fetchChapterListUseCase.logger
        )
        self.commitPreparedSourceSwitchUseCase = commitPreparedSourceSwitchUseCase
        self.appLogger = appLogger
        self.comicProgressRepository = comicProgressRepository
        sourceSwitchObserver = AppliedBookSourceSwitch.changes.sink { [weak self] change in
            guard let self, self.bookID == change.previousBookID, !self.isSwitchingSource else { return }
            self.syncAfterReaderSourceSwitch(change)
        }
    }

    deinit {
        chapterListPrefetchTask?.cancel()
    }

    var supportsTextReader: Bool {
        normalizedSourceType(currentSourceType) == "text"
    }

    var supportsAudioPlayer: Bool {
        normalizedSourceType(currentSourceType) == "audio"
    }

    var supportsVideoReader: Bool {
        normalizedSourceType(currentSourceType) == "video"
    }

    /// 漫画阅读器支持：详情层的 "image" 与书架层的 "comic" 在此统一。
    var supportsComicReader: Bool {
        BookSourceKind.isComic(normalizedSourceType(currentSourceType))
    }

    var currentSourceTypeLabel: String {
        switch normalizedSourceType(currentSourceType) {
        case "text":
            return "文字"
        case "image":
            return "漫画/图片"
        case "audio":
            return "音频"
        case "video":
            return "视频"
        case "file":
            return "文件"
        default:
            return "未知"
        }
    }

    var unsupportedReaderMessage: String? {
        guard !supportsTextReader, !supportsAudioPlayer, !supportsComicReader, !supportsVideoReader else { return nil }
        return "当前书源是\(currentSourceTypeLabel)源，iOS 暂不支持此类阅读。"
    }

    private(set) var hasTextCatalogFailure = false

    func makeReaderViewModel() async -> ReaderViewModel? {
        hasTextCatalogFailure = false
        guard supportsTextReader else { return nil }
        guard let detail = detail else { return nil }
        let trace = appLogger.map { ReaderOpeningTrace(logger: $0) }
        trace?.mark("entry")
        let seed = await buildReaderSeed(for: detail, loadChapterListImmediately: true, allowCachedProgress: true)
        trace?.mark("seedReady", count: seed.chapters.count)
        guard !Task.isCancelled else { return nil }
        guard !seed.isBlocked else {
            hasTextCatalogFailure = true
            accessFailure = SourceAccessFailure.from(seed.tocError)
            errorMessage = seed.blockedMessage(action: "阅读")
            return nil
        }
        accessFailure = nil
        let initialCatalog: ChapterCatalogSnapshot?
        if let prepared = seed.catalogSnapshot {
            initialCatalog = prepared
        } else {
            initialCatalog = try? await ChapterCatalogSnapshot.prepare(
                chapters: seed.chapters.isEmpty ? [seed.chapter] : seed.chapters)
        }
        guard let initialCatalog, !Task.isCancelled else { return nil }
        return ReaderViewModel(
            bookID: bookID,
            bookTitle: detail.displayTitle,
            bookAuthor: detail.author,
            bookCoverURL: detail.cover,
            bookDetailURL: detail.url ?? item.detailUrl,
            chapterListURL: resolvedChapterListURL(for: detail),
            chapter: seed.chapter,
            chapters: seed.chapters,
            initialCatalogSnapshot: initialCatalog,
            chapterListLoader: seed.chapterListLoader,
            chapterListResultLoader: makeChapterListResultLoader(detail: detail),
            initialCatalogNeedsRefresh: ["cached-progress", "catalog-progress", "opening-snapshot"].contains(seed.origin),
            catalogBookContext: legadoBookContext(from: detail, url: resolvedChapterListURL(for: detail)),
            openingTrace: trace,
            searchBooksUseCase: searchBooksUseCase,
            fetchBookDetailUseCase: fetchBookDetailUseCase,
            fetchChapterListUseCase: fetchChapterListUseCase,
            fetchChapterContentUseCase: fetchChapterContentUseCase,
            saveReadingProgressUseCase: saveReadingProgressUseCase,
            progressRepository: progressRepository,
            bookExtraRepository: bookExtraRepository,
            initialTocHTML: detail.tocHtml ?? detail.infoHtml,
            isPersistedBookshelfEntry: isInBookshelf,
            switchBookSourceUseCase: switchBookSourceUseCase,
            commitPreparedSourceSwitchUseCase: commitPreparedSourceSwitchUseCase
        )
    }

    func makeAudioPlayerViewModel(startingAt requested: ChapterItem? = nil) async -> AudioBookPlayerViewModel? {
        guard supportsAudioPlayer else { return nil }
        guard let detail = detail else { return nil }
        let seed = await buildReaderSeed(for: detail, loadChapterListImmediately: true)
        guard !seed.isBlocked else {
            accessFailure = SourceAccessFailure.from(seed.tocError)
            errorMessage = seed.blockedMessage(action: "听书")
            return nil
        }
        accessFailure = nil
        let startChapter = requested.flatMap { pick in
            seed.chapters.first { $0.id == pick.id || $0.url == pick.url } ?? pick
        } ?? seed.chapter
        return AudioBookPlayerViewModel(
            bookID: bookID,
            bookTitle: detail.displayTitle,
            bookAuthor: detail.author,
            bookCoverURL: detail.cover,
            bookDetailURL: detail.url ?? item.detailUrl,
            chapter: startChapter,
            chapters: seed.chapters,
            chapterListLoader: { try await seed.chapterListLoader(false, nil) },
            fetchChapterContentUseCase: fetchChapterContentUseCase,
            saveReadingProgressUseCase: saveReadingProgressUseCase,
            progressRepository: progressRepository,
            isPersistedBookshelfEntry: isInBookshelf
        )
    }

    /// 视频：选集就是目录，每集正文给播放地址。
    /// 只有真正拿到目录时才进原生播放页；目录失败或为空时返回 nil，让详情页按
    /// `VideoReaderRoute` 打开网页播放（站点自己的选集/播放器仍可用），而不是停在
    /// 一个永远“选集加载失败”的原生空壳里。
    func makeVideoPlayerViewModel(webFallback: VideoReaderRoute?, startingAt requested: ChapterItem? = nil) async -> VideoPlayerViewModel? {
        guard supportsVideoReader, let detail else { return nil }
        let resolver = ResolveVideoStreamUseCase(fetchChapterContentUseCase: fetchChapterContentUseCase,
                                                 sourceRepository: sourceRepository)
        if let requested {
            guard requested.sourceID == detail.sourceID, !requested.isVolume, trimmedNonEmptyString(requested.url) != nil else { return nil }
            return VideoPlayerViewModel.fromCatalog(
                bookID: bookID, detail: detail, chapter: requested, chapters: chapterListViewModel?.chapters ?? [],
                webFallback: webFallback, isInBookshelf: isInBookshelf, resolver: resolver, saveProgress: saveReadingProgressUseCase
            )
        }
        let seed = await buildReaderSeed(for: detail, loadChapterListImmediately: true)
        let playableChapters = VideoPlayerViewModel.playableEpisodes(seed.chapters, sourceID: detail.sourceID)
        guard !Task.isCancelled else { return nil }
        guard seed.tocError == nil, !seed.tocEmpty, !playableChapters.isEmpty else {
            accessFailure = SourceAccessFailure.from(seed.tocError)
            errorMessage = seed.blockedMessage(action: "播放")
            return nil
        }
        let startChapter = playableChapters.first { $0.id == seed.chapter.id || $0.url == seed.chapter.url }
            ?? playableChapters[0]
        return VideoPlayerViewModel.fromCatalog(
            bookID: bookID, detail: detail, chapter: startChapter, chapters: playableChapters,
            webFallback: webFallback, isInBookshelf: isInBookshelf, resolver: resolver,
            saveProgress: saveReadingProgressUseCase, fallbackDetailURL: item.detailUrl,
            loader: { try await seed.chapterListLoader(false, nil) }
        )
    }

    /// 漫画启动上下文：目录描述（过滤卷）+ 书籍身份。起始位置由装配层按
    /// 漫画进度重定位，失败/空目录返回 nil 并设置 errorMessage。
    func makeComicLaunchContext(startingAt requested: ChapterItem? = nil) async -> ComicLaunchContext? {
        guard supportsComicReader else { return nil }
        guard let detail = detail else { return nil }
        let seed = await buildReaderSeed(for: detail, loadChapterListImmediately: true)
        guard !seed.isBlocked else {
            accessFailure = SourceAccessFailure.from(seed.tocError)
            errorMessage = seed.blockedMessage(action: "看漫画")
            return nil
        }
        accessFailure = nil
        let descriptors = seed.chapters
            .filter { !$0.isVolume }
            .map {
                ComicChapterDescriptor(
                    index: $0.index,
                    id: $0.id,
                    url: $0.url,
                    title: $0.title,
                    bookURL: $0.bookUrl ?? detail.url ?? item.detailUrl,
                    tocURL: $0.baseUrl ?? $0.detailUrl ?? detail.chapterListUrl,
                    ruleVariables: $0.ruleVariables
                )
            }
        guard !descriptors.isEmpty else {
            errorMessage = "漫画目录为空，无法开始阅读"
            return nil
        }
        return ComicLaunchContext(
            bookID: bookID,
            title: detail.displayTitle,
            author: detail.author,
            coverURL: detail.cover,
            sourceID: detail.sourceID,
            bookURL: detail.url ?? item.detailUrl,
            tocURL: detail.chapterListUrl,
            chapters: descriptors,
            requestedStart: requested.map { ComicNavigationTarget(chapterIndex: $0.index, pageIndex: 0) }
        )
    }

    /// 漫画/视频详情页「查看所有目录」：章节或选集列表，点选后从该项开始。
    /// 失败返回 `.failure(提示文案)`，与开始阅读的拦截文案一致。
    func loadMediaCatalog() async -> Result<[ChapterItem], MediaCatalogError> {
        guard supportsComicReader || supportsVideoReader, let detail else {
            return .failure(MediaCatalogError(message: unsupportedReaderMessage ?? "当前书源类型暂不支持目录阅读。"))
        }
        prepareChapterListViewModel(for: detail, initialProgress: currentProgress)
        if let list = chapterListViewModel {
            let loaded = await list.ensureLoaded()
            guard !Task.isCancelled else { return .failure(MediaCatalogError(message: "已取消")) }
            let playable = loaded.filter { !$0.isVolume && !$0.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !playable.isEmpty else {
                return .failure(MediaCatalogError(message: list.errorMessage ?? "目录为空，暂无可用选集。"))
            }
            return .success(loaded)
        }
        let seed = await buildReaderSeed(for: detail, loadChapterListImmediately: true)
        if seed.tocError is CancellationError { return .failure(MediaCatalogError(message: "已取消")) }
        var items = seed.isBlocked ? [] : seed.chapters
        // The seed may be only the progressive opening prefix; the sheet
        // needs every chapter, so read the full catalog through its loader.
        if !items.isEmpty, let full = try? await seed.chapterListLoader(false, nil), full.count > items.count {
            items = full
        }
        guard !items.isEmpty else {
            accessFailure = SourceAccessFailure.from(seed.tocError)
            return .failure(MediaCatalogError(message: seed.blockedMessage(action: supportsVideoReader ? "播放" : "看漫画")))
        }
        accessFailure = nil
        return .success(items)
    }

    func load() async {
        let loadingID = bookID
        hasTextCatalogFailure = false
        isLoading = true
        errorMessage = nil
        accessFailure = nil
        defer { isLoading = false }

        do {
            if isBookWorldPlaceholderURL(item.detailUrl) {
                detail = fallbackDetail()
                currentSourceType = item.sourceType ?? "text"
                errorMessage = "这个分类结果缺少详情链接，暂时只能展示列表信息。"
                await checkBookshelfStatus()
                return
            }
            // A hung detail rule (slow host, saturated lanes during a batch
            // check, waitsForConnectivity) must never spin the page forever:
            // cap the wait and fall through to the retryable error state.
            let useCase = fetchBookDetailUseCase
            let sourceID = item.sourceID
            let detailURL = item.detailUrl
            let book = legadoBookContext(from: item)
            // Book-world sources can hand back a short-lived/empty payload right
            // after login or a subscription refresh; the rule then JSON-parses an
            // empty body. Retry once before showing the failure page.
            var output: (BookDetailModel, SourceRunReport)
            var attempt = 0
            while true {
                do {
                    output = try await withDetailTimeout(seconds: 30) {
                        try await useCase.execute(sourceID: sourceID, detailURL: detailURL, book: book)
                    }
                    break
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    let message = error.localizedDescription
                    let transient = message.contains("脚本执行失败")
                        || message.localizedCaseInsensitiveContains("JSON Parse")
                    guard attempt == 0, transient else { throw error }
                    attempt += 1
                    appLogger?.log("book detail retry after transient script failure: sourceID=\(sourceID)",
                                   category: .source, level: .warning)
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    guard bookID == loadingID else { return }
                }
            }
            guard bookID == loadingID else { return }
            detail = mergedDetail(output.0)
            hasLoadedRemoteDetail = true
            report = output.1
            await checkBookshelfStatus()
            if let detail {
                await updateCurrentSourceType(sourceID: detail.sourceID)
                prepareChapterListViewModel(for: detail, initialProgress: currentProgress)
                backfillShelfMetadata(from: detail)
            }
        } catch is CancellationError {
            // View disappeared (.task cancelled): leave detail/error untouched
            // so a later retry starts clean instead of flashing "cancelled".
            return
        } catch {
            guard bookID == loadingID else { return }
            detail = fallbackDetail()
            currentSourceType = item.sourceType ?? "text"
            await checkBookshelfStatus()
            if let detail {
                prepareChapterListViewModel(for: detail, initialProgress: currentProgress)
            }
            let aggregateDataURL = item.detailUrl.lowercased().hasPrefix("data:;base64,")
            if aggregateDataURL {
                // Aggregated sources store the shelf row as a data: URL. Their
                // detail rule can fail after a restore (missing login/variables)
                // while the catalog is still loadable from that same payload.
                // Keep the shelf metadata visible and let the catalog retry
                // instead of blocking the page with a script error.
                accessFailure = nil
                errorMessage = nil
                appLogger?.log(
                    "book detail fell back to shelf metadata for data URL: bookID=\(bookID) sourceID=\(item.sourceID) error=\(error.localizedDescription)",
                    category: .source,
                    level: .warning
                )
            } else {
                accessFailure = SourceAccessFailure.from(error)
                errorMessage = error.localizedDescription
                appLogger?.log(
                    "book detail load failed: bookID=\(bookID) sourceID=\(item.sourceID) error=\(error.localizedDescription)",
                    category: .source,
                    level: .error
                )
            }
        }
    }

    /// 登录恢复入口：若远端详情尚未成功加载则重拉详情，否则重拉当前目录以确认授权生效。
    @discardableResult
    func reloadAfterAuthentication() async -> Bool {
        if !hasLoadedRemoteDetail {
            await load()
            return hasLoadedRemoteDetail && errorMessage == nil
        }
        guard let detail else { return false }
        accessFailure = nil
        errorMessage = nil
        let seed = await buildReaderSeed(for: detail, loadChapterListImmediately: true)
        if seed.isBlocked {
            accessFailure = SourceAccessFailure.from(seed.tocError)
            let action = supportsVideoReader ? "播放" : (supportsComicReader ? "看漫画" : (supportsAudioPlayer ? "听书" : "阅读"))
            errorMessage = seed.blockedMessage(action: action)
            return false
        }
        prepareChapterListViewModel(
            for: detail,
            initialChapters: seed.chapters,
            initialCatalogSnapshot: seed.catalogSnapshot,
            initialProgress: currentProgress,
            isPersistedBookshelfEntry: isInBookshelf
        )
        return true
    }

    @discardableResult
    func addToBookshelf(destination: BookshelfShelfSelection? = nil) async -> Bool {
        guard let detail = detail else {
            errorMessage = "书籍详情还在加载，请稍后再加入书架。"
            return false
        }
        guard !isBookshelfActionRunning else { return false }
        isBookshelfActionRunning = true
        defer { isBookshelfActionRunning = false }

        do {
            let requestedID = bookID
            // A progressive opening can finish with only two rows. Keep the
            // full subscriber alive even when the detail screen is dismissed.
            let seed = await buildReaderSeed(for: detail)
            guard bookID == requestedID, self.detail?.sourceID == detail.sourceID, !Task.isCancelled else { return false }
            let resolvedDetail = self.detail ?? detail
            let updatedAt = Date()
            // Promote an existing (possibly transient) progress row: keep its
            // saved chapter, offset, and locator, only flipping the shelf flag.
            // Writing zeros here would silently reset the user's position.
            let existing = try await progressRepository.fetch(bookID: requestedID)
            guard bookID == requestedID, !Task.isCancelled else { return false }
            let initialChapter: ChapterItem
            let initialOffset: Double
            let initialLocator: ReaderLocator?
            if let existing {
                initialChapter = ChapterItem(
                    sourceID: detail.sourceID,
                    title: existing.chapterTitle,
                    url: existing.chapterURL,
                    index: existing.locator?.chapterIndex ?? 0
                )
                initialOffset = existing.offset
                initialLocator = existing.locator
            } else {
                initialChapter = bookshelfInitialChapter(from: seed.chapter, detail: resolvedDetail)
                initialOffset = 0
                initialLocator = ReaderLocator.legacy(
                    bookID: bookID,
                    sourceID: detail.sourceID,
                    chapterID: initialChapter.id,
                    chapterURL: initialChapter.url,
                    chapterTitle: initialChapter.title,
                    chapterIndex: initialChapter.index,
                    offset: 0,
                    updatedAt: updatedAt
                )
            }
            let entry = try await saveReadingProgressUseCase.buildEntry(
                bookID: bookID,
                bookTitle: detail.displayTitle,
                bookAuthor: detail.author,
                coverURL: detail.cover,
                chapterURL: initialChapter.url,
                chapterTitle: initialChapter.title,
                offset: initialOffset,
                locator: initialLocator,
                isInBookshelf: true,
                updatedAt: updatedAt,
                shouldCacheCover: true
            )
            guard bookID == requestedID, !Task.isCancelled else { return false }
            switch destination {
            case .custom(let groupID):
                try await progressRepository.saveToBookshelf(entry, groupID: groupID)
            case .primary:
                try await progressRepository.saveToBookshelf(entry, groupID: nil)
            case nil:
                try await progressRepository.save(entry)
                try await ensureBookExtraExists()
            }
            guard bookID == requestedID else { return false }
            await checkBookshelfStatus()
            guard bookID == requestedID else { return false }
            postBookshelfDidChange()
            finishShelfCatalog(for: resolvedDetail, bookID: requestedID)
            return true
        } catch {
            errorMessage = "加入书架失败：\(error.localizedDescription)"
            return false
        }
    }

    /// This work belongs to the added book, independent of the detail view's
    /// lifecycle. Never save progress here: it may have advanced or migrated.
    private func finishShelfCatalog(for detail: BookDetailModel, bookID: String) {
        let url = resolvedChapterListURL(for: detail)
        guard !url.isEmpty, let list = chapterListViewModel, list.bookID == bookID else { return }
        let context = legadoBookContext(from: detail, url: url)
        Task { @MainActor [fetchChapterListUseCase, progressRepository] in
            // The loading detail may currently expose only the progressive
            // opening prefix. Wait for the full request even when rows already
            // exist; ensureLoaded() returns immediately for that prefix.
            await list.load()
            guard list.bookID == bookID, !list.chapters.isEmpty,
                  let progress = try? await progressRepository.fetch(bookID: bookID), progress.isInBookshelf,
                  await fetchChapterListUseCase.bindShelfCatalog(bookID: bookID, sourceID: detail.sourceID,
                      chapterListURL: url, bookContext: context, expectedChapterURL: progress.chapterURL) else { return }
            NotificationCenter.default.post(name: .bookshelfDidChange, object: bookID)
        }
    }

    @discardableResult
    func removeFromBookshelf() async -> Bool {
        guard detail != nil else {
            errorMessage = "书籍详情还在加载，请稍后再移出书架。"
            return false
        }
        guard !isBookshelfActionRunning else { return false }
        isBookshelfActionRunning = true
        defer { isBookshelfActionRunning = false }

        do {
            try await removeBookFromBookshelfUseCase.execute(bookID: bookID, catalogURL: detail?.chapterListUrl)
            bookshelfStatusRequestID = nil
            currentProgress = nil
            bookExtra = nil
            isInBookshelf = false
            postBookshelfDidChange()
            return true
        } catch {
            errorMessage = "移出书架失败：\(error.localizedDescription)"
            return false
        }
    }

    func setStopUpdate(_ value: Bool) async {
        guard isInBookshelf else { return }
        do {
            let updated = try await bookExtraRepository.update(bookID: bookID) {
                $0.stopUpdate = value
                $0.lastCheckTime = Date()
            }
            bookExtra = updated
        } catch {
            errorMessage = "更新书架设置失败：\(error.localizedDescription)"
        }
    }

    func setFanjianMode(_ mode: Int?) async {
        guard isInBookshelf, !isSwitchingSource else { return }
        let expectedBookID = bookID
        do {
            _ = try await bookExtraRepository.fetch(bookID: expectedBookID)
            guard bookID == expectedBookID, !isSwitchingSource, !Task.isCancelled else { return }
            let updated = try await bookExtraRepository.update(bookID: expectedBookID) { $0.fanjianMode = mode }
            guard bookID == expectedBookID, !isSwitchingSource else { return }
            bookExtra = updated
            chapterListViewModel?.updateBookExtra(updated)
        } catch {
            guard bookID == expectedBookID else { return }
            errorMessage = "更新书籍繁简设置失败：\(error.localizedDescription)"
        }
    }

    var customCoverLocalPath: String? {
        guard let name = bookExtra?.customCover,
              let url = BookCustomCoverFiles.url(for: name),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url.path
    }

    /// 仅在已加入书架时保存自定义封面并通知书架刷新。
    func updateCustomCover(_ coverData: Data) async throws {
        guard isInBookshelf else { return }
        try await EditBookshelfBookUseCase(repository: bookExtraRepository)
            .execute(bookID: bookID, title: nil, coverData: coverData, removeCustomCover: false)
        bookExtra = try? await bookExtraRepository.fetch(bookID: bookID)
        NotificationCenter.default.post(name: .bookshelfDidChange, object: nil)
    }

    @discardableResult
    func switchToSource(_ source: AlternativeSource) async -> Bool {
        guard !isSwitchingSource, sourceSwitchConflict == nil else { return false }
        guard let currentDetail = detail else { return false }
        isSwitchingSource = true
        let operationID = UUID()
        sourceSwitchOperationID = operationID
        let initialBookID = bookID
        let initialSourceID = currentDetail.sourceID
        errorMessage = nil
        defer {
            if sourceSwitchOperationID == operationID {
                isSwitchingSource = false
                sourceSwitchOperationID = nil
            }
        }
        let isCurrent: () -> Bool = { [weak self] in
            guard let self else { return false }
            return self.sourceSwitchOperationID == operationID
                && self.bookID == initialBookID
                && self.detail?.sourceID == initialSourceID
        }

        do {
            // 漫画（P1）：currentChapter=nil 会让 mapChapter 直接回退第一章
            //（连 currentChapterIndex 都不看）。用最新漫画进度构造章节身份，
            // 页码随 currentOffset 传入，映射结果经 switchedContext(fallbackStart)
            // 传给新会话（迁移仓库不搬漫画行，新 bookID 查不到进度行）。
            var chapterForMapping: ChapterItem?
            var mappingIndex: Int? = currentProgress?.locator?.chapterIndex
            var mappingOffset = currentProgress?.offset ?? 0.0
            if BookSourceKind.isComic(currentSourceType),
               let repo = comicProgressRepository,
               let locator = try? await repo.fetch(bookID: bookID),
               !locator.chapterURL.isEmpty {
                chapterForMapping = ChapterItem(
                    sourceID: locator.sourceID,
                    title: locator.chapterTitle,
                    url: locator.chapterURL,
                    index: locator.chapterIndex
                )
                mappingIndex = locator.chapterIndex
                mappingOffset = Double(locator.pageIndex)
            }
            // await 漫画进度读取后防 stale：操作可能已被新点击接管。
            guard !Task.isCancelled else { return false }
            guard sourceSwitchOperationID == operationID else { return false }

            let preparation = try await sourceSwitchCoordinator.prepare(
                SourceSwitchPrepareRequest(
                    candidate: source,
                    currentDetail: currentDetail,
                    currentChapter: chapterForMapping,
                    currentChapterIndex: mappingIndex,
                    currentOffset: mappingOffset,
                    precheckContent: false,
                    expectedSourceType: currentSourceType
                ),
                isCurrent: isCurrent
            )

            // Resolve target source type BEFORE commit so Apply phase has 0 await
            let targetSourceType = await resolveSourceType(sourceID: preparation.prepared.targetSourceID)
            let outcome = try await sourceSwitchCoordinator.commit(
                preparation,
                previousBookID: bookID,
                previousProgress: currentProgress,
                previousExtra: bookExtra,
                mode: isInBookshelf ? .replaceBookshelfEntry : .transient,
                isCurrent: isCurrent,
                install: { [weak self] _, commitResult in
                    self?.applyCommitResult(
                        prepared: preparation.prepared,
                        targetSourceType: targetSourceType,
                        commitResult: commitResult,
                        sourceID: source.sourceID,
                        catalog: preparation.catalog
                    )
                }
            )
            switch outcome {
            case .conflict(let conflict):
                self.sourceSwitchConflict = conflict
                return false
            case .applied:
                lastCompletedSwitch = preparation.prepared
                return true
            }
        } catch is CancellationError {
            return false
        } catch {
            guard sourceSwitchOperationID == operationID else { return false }
            errorMessage = "换源失败：\(error.localizedDescription)"
            return false
        }
    }

    private func applyCommitResult(
        prepared: PreparedSourceSwitch,
        targetSourceType: String,
        commitResult: SourceSwitchCommitResult,
        sourceID: String,
        catalog: ChapterCatalogSnapshot
    ) {
        self.item = prepared.searchItem(sourceType: targetSourceType)
        self.currentSourceType = targetSourceType
        self.detail = prepared.targetDetail
        self.bookID = prepared.targetBookID
        self.report = prepared.reports.first
        self.currentProgress = commitResult.targetProgress
        self.isInBookshelf = commitResult.didReplaceBookshelfEntry
        self.bookExtra = commitResult.targetExtra
        if commitResult.didReplaceBookshelfEntry {
            NotificationCenter.default.post(name: .bookshelfDidChange, object: nil)
        }
        prepareChapterListViewModel(
            for: prepared.targetDetail,
            initialChapters: prepared.targetChapters,
            initialCatalogSnapshot: catalog,
            initialProgress: currentProgress,
            isPersistedBookshelfEntry: isInBookshelf
        )
        availableSources.removeAll { $0.sourceID == sourceID }
    }

    @discardableResult
    func openExistingTargetBook(_ conflict: SourceSwitchConflict) async -> Bool {
        // Same lock as switch/force: clearing the conflict re-enables source
        // selection, so a second tap must be rejected while this open runs.
        guard !isSwitchingSource else { return false }
        isSwitchingSource = true
        defer { isSwitchingSource = false }
        let operationID = UUID()
        sourceSwitchOperationID = operationID
        sourceSwitchConflict = nil
        // Read everything into locals first; shared state is only touched
        // after every await, guarded by the operation token, so a superseded
        // open can never publish stale results.
        let targetDetail = conflict.prepared.targetDetail
        let targetSourceType = await resolveSourceType(sourceID: conflict.prepared.targetSourceID)
        guard sourceSwitchOperationID == operationID else { return false }
        let targetProgress = try? await progressRepository.fetch(bookID: conflict.targetBookID)
        guard sourceSwitchOperationID == operationID else { return false }
        let targetExtra = try? await bookExtraRepository.fetch(bookID: conflict.targetBookID)
        guard sourceSwitchOperationID == operationID else { return false }
        guard let catalog = try? await ChapterCatalogSnapshot.prepare(chapters: conflict.prepared.targetChapters),
              sourceSwitchOperationID == operationID else { return false }
        let previousBookID = bookID
        let previousWasOnShelf = isInBookshelf
        self.item = conflict.prepared.searchItem(sourceType: targetSourceType)
        self.bookID = conflict.targetBookID
        self.detail = targetDetail
        self.currentSourceType = targetSourceType
        self.currentProgress = targetProgress
        self.isInBookshelf = targetProgress?.isInBookshelf == true || targetExtra != nil
        self.bookExtra = isInBookshelf ? (targetExtra ?? BookExtraEntry(bookID: conflict.targetBookID)) : nil
        prepareChapterListViewModel(
            for: targetDetail,
            initialChapters: conflict.prepared.targetChapters,
            initialCatalogSnapshot: catalog,
            initialProgress: currentProgress,
            isPersistedBookshelfEntry: isInBookshelf
        )
        availableSources.removeAll { $0.sourceID == conflict.prepared.targetSourceID }
        // 打开现有书籍同样要发布 handoff：详情已切到 B，旧漫画 Reader 必须重建，
        // 否则 SourceSwitchPage dismiss 后旧 A session 重新出现且与详情不一致。
        lastCompletedSwitch = conflict.prepared
        let change = sourceSwitchCoordinator.makeAppliedChange(
            previousBookID: previousBookID,
            prepared: conflict.prepared,
            catalog: catalog,
            progress: currentProgress,
            extra: bookExtra
        )
        sourceSwitchCoordinator.publish(change)
        if previousWasOnShelf, previousBookID != conflict.targetBookID {
            try? await commitPreparedSourceSwitchUseCase.discardReplacedShelfEntry(bookID: previousBookID)
            NotificationCenter.default.post(name: .bookshelfDidChange, object: nil)
        }
        return true
    }

    func forceSwitchToSource(_ conflict: SourceSwitchConflict) async -> Bool {
        // Lock selection while the overwrite runs: the conflict is cleared
        // below, and without the flag a second tap could start a competing
        // switch from the same previous book.
        guard !isSwitchingSource else { return false }
        isSwitchingSource = true
        defer { isSwitchingSource = false }
        sourceSwitchConflict = nil
        let targetSourceType = await resolveSourceType(sourceID: conflict.prepared.targetSourceID)
        do {
            let preparedCatalog = try await ChapterCatalogSnapshot.prepare(chapters: conflict.prepared.targetChapters)
            let preparation = SourceSwitchPreparation(
                prepared: conflict.prepared,
                catalog: preparedCatalog
            )
            let outcome = try await sourceSwitchCoordinator.commit(
                preparation,
                previousBookID: bookID,
                previousProgress: currentProgress,
                previousExtra: bookExtra,
                mode: conflict.mode,
                overwriteTarget: true,
                isCurrent: { true },
                install: { [weak self] _, commitResult in
                    self?.applyCommitResult(
                        prepared: conflict.prepared,
                        targetSourceType: targetSourceType,
                        commitResult: commitResult,
                        sourceID: conflict.prepared.targetSourceID,
                        catalog: preparedCatalog
                    )
                }
            )
            if case .conflict(let remaining) = outcome {
                sourceSwitchConflict = remaining
                return false
            }
            lastCompletedSwitch = conflict.prepared
            return true
        } catch {
            errorMessage = "覆盖换源失败：\(error.localizedDescription)"
            // Keep the conflict so the sheet stays presented with the error and
            // the user can retry or cancel.
            sourceSwitchConflict = conflict
            return false
        }
    }

    func dismissSourceSwitchConflict() {
        sourceSwitchConflict = nil
    }

    /// 阅读器内已独立完成换源落库后，同步详情页所持书籍身份与目录快照。
    private func syncAfterReaderSourceSwitch(_ change: AppliedBookSourceSwitch) {
        let prepared = change.prepared
        chapterListPrefetchTask?.cancel()
        bookshelfStatusRequestID = nil
        self.item = prepared.searchItem(sourceType: currentSourceType)
        self.detail = prepared.targetDetail
        self.bookID = prepared.targetBookID
        self.report = prepared.reports.first
        self.currentProgress = change.progress
        self.isInBookshelf = change.progress?.isInBookshelf == true || change.extra != nil
        self.bookExtra = change.extra
        self.errorMessage = nil
        self.accessFailure = nil
        self.hasLoadedRemoteDetail = true
        prepareChapterListViewModel(
            for: prepared.targetDetail,
            initialChapters: prepared.targetChapters,
            initialCatalogSnapshot: change.catalog,
            initialProgress: currentProgress,
            isPersistedBookshelfEntry: isInBookshelf
        )
        availableSources.removeAll { $0.sourceID == prepared.targetSourceID }
        if prepared.isPartialCatalog, let list = chapterListViewModel {
            chapterListPrefetchTask = Task { await list.load() }
        }
    }

    /// 书架里已有这本书、但封面/作者原本是空的：详情页现在有了就补上（封面下载放后台，不挡详情页）。
    private func backfillShelfMetadata(from detail: BookDetailModel) {
        guard isInBookshelf else { return }
        let useCase = BackfillShelfMetadataUseCase(
            progressRepository: progressRepository,
            bookExtraRepository: bookExtraRepository,
            saveReadingProgressUseCase: saveReadingProgressUseCase
        )
        let bookID = bookID
        let cover = detail.cover
        let author = detail.author
        Task {
            if await useCase.execute(bookID: bookID, coverURL: cover, author: author) {
                await MainActor.run { postBookshelfDidChange() }
            }
        }
    }

    /// 从阅读器回到详情页时重读进度：`currentProgress` 只在首次加载时读过，
    /// 漫画/视频的「查看所有目录」和继续阅读都要按最新进度来。
    func refreshReadingProgress() async {
        guard detail != nil else { return }
        await checkBookshelfStatus()
    }

    private func checkBookshelfStatus() async {
        let requestedBookID = bookID
        let requestID = UUID()
        bookshelfStatusRequestID = requestID
        do {
            let progress = try await progressRepository.fetch(bookID: requestedBookID)
            // A target whose conflict came solely from book_extra is still a
            // bookshelf book; progress alone cannot tell.
            let extra = try? await bookExtraRepository.fetch(bookID: requestedBookID)
            guard bookshelfStatusRequestID == requestID, bookID == requestedBookID else { return }
            let onBookshelf = progress?.isInBookshelf == true || extra != nil
            currentProgress = progress
            isInBookshelf = onBookshelf
            if onBookshelf {
                bookExtra = extra ?? BookExtraEntry(bookID: requestedBookID)
            } else {
                bookExtra = nil
            }
        } catch {
            guard bookshelfStatusRequestID == requestID, bookID == requestedBookID else { return }
            currentProgress = nil
            bookExtra = nil
            isInBookshelf = false
        }
    }

    private func ensureBookExtraExists() async throws {
        if try await bookExtraRepository.fetch(bookID: bookID) == nil {
            try await bookExtraRepository.update(bookID: bookID) { current in
                if current.lastCheckTime == Date(timeIntervalSince1970: 0) { current.lastCheckTime = Date() }
            }
        }
    }

    private func postBookshelfDidChange() {
        NotificationCenter.default.post(
            name: .bookshelfDidChange,
            object: nil,
            userInfo: ["bookID": bookID]
        )
    }

    /// 换源只需已有书籍身份和本地进度，不应等待原书源的详情网络请求。
    func loadSourceSwitchPage() async {
        if detail == nil { detail = fallbackDetail() }
        await checkBookshelfStatus()
        await updateCurrentSourceType(sourceID: detail?.sourceID ?? item.sourceID)
        guard !Task.isCancelled else { return }
        await loadAvailableSources()
    }

    func loadAvailableSources(forceRefresh: Bool = false) async {
        guard let detail = detail else { return }
        // 不再拿 availableSources.isEmpty 当缓存：非空结果会阻断 TTL 刷新，
        // 且 A→B 切换后 A 不在数组里导致无法切回。真缓存在 use case 层。
        guard !isLoadingSources else { return }
        guard !Task.isCancelled else { return }
        let searchID = UUID()
        sourceSearchID = searchID
        isLoadingSources = true
        sourceSearchErrorMessage = nil
        sourceSearchProgress = nil
        if forceRefresh { availableSources = [] }
        defer {
            if sourceSearchID == searchID {
                isLoadingSources = false
                sourceSearchID = nil
            }
        }
        let perfStart = ProcessInfo.processInfo.systemUptime
        var perfFirstLogged = false
        defer {
            PerfTrace.mark("switch.done", "ms=\(PerfTrace.elapsedMs(since: perfStart)) candidates=\(availableSources.count) from=detail")
        }

        do {
            let sources = try await candidateSearchRunner.run(
                useCase: switchBookSourceUseCase,
                title: detail.displayTitle,
                author: detail.author,
                currentSourceID: detail.sourceID,
                expectedSourceType: currentSourceType,
                forceRefresh: forceRefresh,
                onProgress: { [weak self] progress in
                    guard let self, self.sourceSearchID == searchID else { return }
                    if !perfFirstLogged, !progress.candidates.isEmpty {
                        perfFirstLogged = true
                        PerfTrace.mark("switch.first", "ms=\(PerfTrace.elapsedMs(since: perfStart)) completed=\(progress.completedSources) from=detail")
                    }
                    self.sourceSearchProgress = progress
                    if !progress.candidates.isEmpty || self.availableSources.isEmpty {
                        self.availableSources = progress.candidates
                    }
                }
            )
            guard sourceSearchID == searchID else { return }
            availableSources = sources
        } catch is CancellationError {
            // 用户停止：保留已收到的候选。
        } catch {
            guard sourceSearchID == searchID else { return }
            if availableSources.isEmpty {
                sourceSearchErrorMessage = error.localizedDescription
            }
        }
    }

    func cancelAlternativeSourceSearch() {
        sourceSearchID = nil
        candidateSearchRunner.cancel()
        isLoadingSources = false
    }

    /// 给候选书源打好/差评（Legado 式评分），并立即按新评分重排列表。
    func rateAlternativeSource(_ source: AlternativeSource, score: Int) {
        availableSources = availableSources.ratingApplied(to: source, score: score)
    }

    /// 禁用候选书源并从当前列表移除。
    func disableAlternativeSource(_ source: AlternativeSource) async throws {
        try await switchBookSourceUseCase.disableCandidateSource(source)
        availableSources.removeAll { $0.sourceID == source.sourceID }
    }

    private func resolveSourceType(sourceID: String) async -> String {
        if let perBook = BookRuntimeKindStore.shared.sourceType(
            sourceID: sourceID,
            urls: [detail?.chapterListUrl, detail?.url, item.detailUrl]
        ) {
            return perBook
        }
        if let stored = try? await sourceRepository.fetchSource(alias: sourceID) {
            return stored.normalized.sourceType
        }
        if sourceID == item.sourceID {
            return item.sourceType ?? "text"
        }
        return "text"
    }

    private func updateCurrentSourceType(sourceID: String) async {
        currentSourceType = await resolveSourceType(sourceID: sourceID)
    }

    private func prepareChapterListViewModel(
        for detail: BookDetailModel,
        initialChapters: [ChapterItem]? = nil,
        initialCatalogSnapshot: ChapterCatalogSnapshot? = nil,
        initialProgress: ReadingProgressEntry? = nil,
        isPersistedBookshelfEntry: Bool? = nil
    ) {
        guard supportsTextReader || supportsAudioPlayer || supportsVideoReader || supportsComicReader else {
            chapterListPrefetchTask?.cancel()
            chapterListPrefetchTask = nil
            chapterListViewModel = nil
            chapterListViewModelKey = nil
            return
        }
        let key = chapterListKey(for: detail)
        guard chapterListViewModelKey != key else { return }
        chapterListViewModelKey = key
        let resolvedIsPersisted = isPersistedBookshelfEntry ?? isInBookshelf
        let preparedViewModel = ChapterListViewModel(
            detail: detail,
            bookID: bookID,
            sourceType: currentSourceType,
            initialChapters: initialChapters,
            initialCatalogSnapshot: initialCatalogSnapshot,
            initialProgress: initialProgress,
            initialBookExtra: bookExtra,
            isPersistedBookshelfEntry: resolvedIsPersisted,
            fetchChapterListUseCase: fetchChapterListUseCase,
            searchBooksUseCase: searchBooksUseCase,
            fetchBookDetailUseCase: fetchBookDetailUseCase,
            fetchChapterContentUseCase: fetchChapterContentUseCase,
            saveReadingProgressUseCase: saveReadingProgressUseCase,
            progressRepository: progressRepository,
            bookExtraRepository: bookExtraRepository,
            switchBookSourceUseCase: switchBookSourceUseCase,
            commitPreparedSourceSwitchUseCase: commitPreparedSourceSwitchUseCase
        )
        chapterListViewModel = preparedViewModel
        if initialChapters == nil || initialChapters?.isEmpty == true {
            prefetchPreparedChapterList(preparedViewModel)
        }
    }

    private func chapterListKey(for detail: BookDetailModel) -> String {
        [
            bookID,
            detail.sourceID,
            detail.chapterListUrl ?? "",
            detail.url ?? ""
        ].joined(separator: "\u{1f}")
    }

    private func prefetchPreparedChapterList(_ viewModel: ChapterListViewModel) {
        chapterListPrefetchTask?.cancel()
        chapterListPrefetchTask = Task { [weak self, weak viewModel] in
            await viewModel?.loadIfNeeded()
            // 目录脚本可能按书改了类型（听书分类的书是音频），载入后重新判定。
            guard let self, !Task.isCancelled, let sourceID = self.detail?.sourceID else { return }
            let resolved = await self.resolveSourceType(sourceID: sourceID)
            guard self.chapterListViewModel === viewModel, !Task.isCancelled else { return }
            if resolved != self.currentSourceType {
                self.currentSourceType = resolved
                if let detail = self.detail {
                    self.chapterListViewModelKey = nil
                    self.prepareChapterListViewModel(for: detail, initialChapters: viewModel?.chapters, initialCatalogSnapshot: viewModel?.catalogSnapshot, initialProgress: self.currentProgress)
                }
            }
        }
    }

    private func mergedDetail(_ fetched: BookDetailModel) -> BookDetailModel {
        fetched.filled(from: item)
    }

    private func legadoBookContext(from item: SearchBookItem) -> [String: String] {
        var book = [
            "bookUrl": item.detailUrl,
            "bookName": item.bookName,
            "name": item.bookName,
            "title": item.bookName
        ]
        if let detailRequestUrl = item.detailRequestUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !detailRequestUrl.isEmpty {
            book["detailRequestUrl"] = detailRequestUrl
        }
        if let author = item.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            book["author"] = author
        }
        if let cover = item.cover?.trimmingCharacters(in: .whitespacesAndNewlines), !cover.isEmpty {
            book["coverUrl"] = cover
            book["cover"] = cover
        }
        // Android SearchBook.toBook() keeps successful empty nullable fields
        // as explicit values. BookInfo retention distinguishes that state
        // from a missing field, so preserve presence for detail inputs.
        if let desc = item.desc?.trimmingCharacters(in: .whitespacesAndNewlines) {
            book["intro"] = desc
            book["desc"] = desc
        }
        if let category = item.category?.trimmingCharacters(in: .whitespacesAndNewlines) {
            book["kind"] = category
            book["category"] = category
        }
        if let lastChapterTitle = item.lastChapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) {
            book["latestChapterTitle"] = lastChapterTitle
            book["lastChapterTitle"] = lastChapterTitle
        }
        if let wordCount = item.wordCount?.trimmingCharacters(in: .whitespacesAndNewlines) {
            book["wordCount"] = wordCount
        }
        if let infoHtml = item.infoHtml?.trimmingCharacters(in: .whitespacesAndNewlines), !infoHtml.isEmpty {
            book["infoHtml"] = infoHtml
        }
        return book
    }

    private func legadoBookContext(from detail: BookDetailModel, url: String? = nil) -> [String: String] {
        let title = detail.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var book = [
            "bookUrl": detail.url ?? detail.chapterListUrl ?? url ?? "",
            "tocUrl": url ?? detail.chapterListUrl ?? detail.url ?? "",
            "bookName": title,
            "name": title,
            "title": title
        ]
        if let author = detail.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            book["author"] = author
        }
        if let infoHtml = detail.infoHtml?.trimmingCharacters(in: .whitespacesAndNewlines), !infoHtml.isEmpty {
            book["infoHtml"] = infoHtml
        }
        // 目录地址 == 详情地址时复用详情页（见 ChapterListViewModel.legadoBookContext）。
        if let tocHtml = detail.tocHtml?.trimmingCharacters(in: .whitespacesAndNewlines), !tocHtml.isEmpty {
            book["tocHtml"] = tocHtml
        }
        return book.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func fallbackDetail() -> BookDetailModel {
        let placeholderURL = isBookWorldPlaceholderURL(item.detailUrl)
        return BookDetailModel(
            sourceID: item.sourceID,
            sourceName: item.sourceName,
            title: item.bookName,
            bookName: item.bookName,
            author: item.author,
            cover: item.cover,
            desc: item.desc,
            category: item.category,
            status: item.status,
            lastChapterTitle: item.lastChapterTitle,
            updateTime: nil,
            chapterListUrl: item.cachedChapterListURL.flatMap {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0
            }
                ?? (placeholderURL ? nil : item.detailUrl),
            url: item.url ?? (placeholderURL ? nil : item.detailUrl),
            infoHtml: nil
        )
    }

    private func isBookWorldPlaceholderURL(_ url: String) -> Bool {
        // Keep data: URLs flowing into the Legado runner: aggregated sources
        // encode their book-world node as `data:;base64,<JSON>,{...}` and their
        // own `bookDetail.init` knows how to resolve it. Treating it as a
        // placeholder here blocks discover and leaves the catalog empty.
        URLComponents(string: url)?.fragment?.hasPrefix("bookWorld-") == true
    }

    /// Explicit reader-entry seed.
    ///
    /// `chapter` carries a readable URL only when the catalog (or confirmed
    /// progress) produced one. A blocked seed (`isBlocked`) means "do not
    /// enter the reader": surface `blockedMessage` and retry the catalog
    /// instead of minting a detail URL as a chapter.
    struct ReaderSeed {
        let chapter: ChapterItem
        let chapters: [ChapterItem]
        let chapterListLoader: ReaderChapterListLoader
        /// Preserved catalog failure (nil when the catalog loaded, was empty, or came from prepared data).
        let tocError: Error?
        /// True when the catalog definitively resolved to zero chapters.
        let tocEmpty: Bool
        /// Where `chapter` came from: catalog-progress-match / catalog-title-match /
        /// catalog-first / fallback-progress / blocked.
        let origin: String
        let diagnostic: String
        var catalogSnapshot: ChapterCatalogSnapshot? = nil

        var isBlocked: Bool {
            chapter.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }

        func blockedMessage(action: String) -> String {
            if let tocError {
                return "目录加载失败，暂时无法进入\(action)（\(tocError.localizedDescription)），可稍后重试。"
            }
            return "目录为空，暂无可读章节。"
        }
    }

    private(set) var lastSeedDiagnostic: String?

    private func buildReaderSeed(for detail: BookDetailModel) async -> ReaderSeed {
        await buildReaderSeed(for: detail, loadChapterListImmediately: true)
    }

    /// A detail that loaded can still carry a TOC URL built from a failed
    /// upstream reply (10-29 书山聚合: `/details` 500 → tocUrl without the
    /// book → `/catalog` 400). Retrying the catalog alone reuses that URL
    /// forever, so a catalog failure refetches the detail once and retries
    /// only when it yields a different TOC.
    private func buildReaderSeed(
        for detail: BookDetailModel,
        loadChapterListImmediately: Bool,
        allowCachedProgress: Bool = false
    ) async -> ReaderSeed {
        let seed = await buildReaderSeedOnce(
            for: detail,
            loadChapterListImmediately: loadChapterListImmediately,
            allowCachedProgress: allowCachedProgress
        )
        guard seed.isBlocked, let tocError = seed.tocError, !(tocError is CancellationError),
              !Task.isCancelled, !isBookWorldPlaceholderURL(item.detailUrl),
              let refreshed = await refetchedDetailAfterCatalogFailure(),
              chapterListKey(for: refreshed) != chapterListKey(for: detail) else {
            return seed
        }
        appLogger?.log(
            "catalog failed; detail refetched with a new TOC URL: bookID=\(bookID) sourceID=\(refreshed.sourceID) toc=\(DiagnosticDescription.url(resolvedChapterListURL(for: refreshed)))",
            category: .source,
            level: .info
        )
        self.detail = refreshed
        prepareChapterListViewModel(for: refreshed, initialProgress: currentProgress)
        backfillShelfMetadata(from: refreshed)
        return await buildReaderSeedOnce(
            for: refreshed,
            loadChapterListImmediately: loadChapterListImmediately,
            allowCachedProgress: allowCachedProgress
        )
    }

    private func refetchedDetailAfterCatalogFailure() async -> BookDetailModel? {
        let useCase = fetchBookDetailUseCase
        let sourceID = item.sourceID
        let detailURL = item.detailUrl
        let book = legadoBookContext(from: item)
        do {
            let output = try await withDetailTimeout(seconds: 30) {
                try await useCase.execute(sourceID: sourceID, detailURL: detailURL, book: book)
            }
            report = output.1
            return mergedDetail(output.0)
        } catch {
            appLogger?.log(
                "detail refetch after catalog failure failed: bookID=\(bookID) error=\(DiagnosticDescription.error(error))",
                category: .source,
                level: .info
            )
            return nil
        }
    }

    private func buildReaderSeedOnce(
        for detail: BookDetailModel,
        loadChapterListImmediately: Bool,
        allowCachedProgress: Bool
    ) async -> ReaderSeed {
        // Reading can advance in a presented catalog/reader without recreating
        // this detail view. Never seed a new session from the switch's old anchor.
        let progress = (try? await progressRepository.fetch(bookID: bookID)) ?? currentProgress
        let fallbackChapter = makeFallbackChapter(detail: detail, progress: progress)
        let chapterListLoader = makeChapterListLoader(detail: detail)
        let tocURL = resolvedChapterListURL(for: detail)
        if allowCachedProgress, let progress,
           progress.bookID == bookID, progress.locator?.sourceID == detail.sourceID,
           !fallbackChapter.url.isEmpty,
           let cached = try? await fetchChapterListUseCase.readerOpeningCatalog(
                sourceID: detail.sourceID, chapterListURL: tocURL,
                bookContext: legadoBookContext(from: detail, url: tocURL)
           ), let cachedCatalog = try? await ChapterCatalogSnapshot.prepare(chapters: cached) {
            let first = cachedCatalog.firstURLMatch(progress.chapterURL)
            let chapter: ChapterItem?
            if let first, first.sourceID == detail.sourceID, !first.isVolume {
                chapter = first
            } else {
                // Preserve the original predicate for malformed mixed-source
                // catalogs and duplicate URLs whose first row is a volume.
                let progressURL = normalizedChapterURLMatchText(progress.chapterURL)
                chapter = cached.first {
                    $0.sourceID == detail.sourceID && !$0.isVolume
                        && normalizedChapterURLMatchText($0.url) == progressURL
                }
            }
            if let chapter, ReaderCatalogCoordinator.isReadableChapterCandidate(chapter, bookID: bookID) {
                let diagnostic = "seed toc=cached(n=\(cached.count)) origin=cached-progress"
                lastSeedDiagnostic = diagnostic
                return ReaderSeed(chapter: chapter, chapters: cached,
                                  chapterListLoader: chapterListLoader, tocError: nil, tocEmpty: false,
                                  origin: "cached-progress", diagnostic: diagnostic, catalogSnapshot: cachedCatalog)
            }
        }
        if allowCachedProgress, let progress,
           let snapshot = await fetchChapterListUseCase.readerOpeningSnapshot(
                sourceID: detail.sourceID,
                bookURL: legadoBookContext(from: detail, url: tocURL)["bookUrl"] ?? detail.url ?? tocURL,
                chapterURL: progress.chapterURL) {
            let diagnostic = "seed toc=checkpoint origin=opening-snapshot"
            lastSeedDiagnostic = diagnostic
            return ReaderSeed(chapter: snapshot.chapter, chapters: [snapshot.chapter],
                chapterListLoader: chapterListLoader, tocError: nil, tocEmpty: false,
                origin: "opening-snapshot", diagnostic: diagnostic)
        }
        var preparedChapters = await preparedChapterList(for: detail, shouldLoad: false)
        var preparedCatalog = matchingPreparedCatalog(for: detail, chapters: preparedChapters)
        // Progress may exist even when the full catalog is cold. Join the
        // running parse and release the reader as soon as this target is ready.
        if loadChapterListImmediately, preparedChapters.isEmpty {
            if let prefix = try? await fetchChapterListUseCase.readerOpeningPrefix(
                sourceID: detail.sourceID, chapterListURL: tocURL,
                bookContext: legadoBookContext(from: detail, url: tocURL),
                chapterURL: progress?.chapterURL),
               let match = resolveInitialChapter(in: prefix, progress: progress) {
                let diagnostic = "seed toc=progressive(n=\(prefix.count)) origin=catalog-progress chapterURL=\(match.chapter.url)"
                lastSeedDiagnostic = diagnostic
                return ReaderSeed(chapter: match.chapter, chapters: prefix,
                    chapterListLoader: chapterListLoader, tocError: nil, tocEmpty: false,
                    origin: "catalog-progress", diagnostic: diagnostic)
            }
        }
        if Task.isCancelled {
            return ReaderSeed(chapter: fallbackChapter, chapters: [], chapterListLoader: chapterListLoader,
                tocError: CancellationError(), tocEmpty: false, origin: "cancelled", diagnostic: "seed cancelled")
        }
        if preparedChapters.isEmpty {
            preparedChapters = await preparedChapterList(for: detail, shouldLoad: loadChapterListImmediately)
            preparedCatalog = matchingPreparedCatalog(for: detail, chapters: preparedChapters)
        }
        let loadedChapters: [ChapterItem]
        var tocError: Error?
        var tocSource = "deferred"
        if !preparedChapters.isEmpty {
            loadedChapters = preparedChapters
            tocSource = "prepared(n=\(preparedChapters.count))"
        } else if loadChapterListImmediately {
            do {
                loadedChapters = try await chapterListLoader(false, nil)
                tocSource = "loaded(n=\(loadedChapters.count))"
            } catch {
                // Preserve the original catalog error instead of collapsing it
                // into an empty array: callers report it and offer a retry.
                tocError = error
                loadedChapters = []
                tocSource = "failed(\(error.localizedDescription))"
            }
        } else {
            loadedChapters = []
        }
        if tocError == nil, loadedChapters.isEmpty {
            tocSource += "/empty"
        }
        let resolved: (chapter: ChapterItem, origin: String)
        if let match = resolveInitialChapter(in: loadedChapters, progress: progress) {
            resolved = match
        } else if !loadedChapters.isEmpty {
            // A catalog containing only volumes/navigation has no content URL.
            // Old progress pointing at a volume must not revive its sentinel.
            resolved = (ChapterItem(sourceID: detail.sourceID, title: detail.displayTitle,
                                    url: "", index: 0), "blocked")
        } else {
            resolved = (
                fallbackChapter,
                fallbackChapter.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "blocked" : "fallback-progress"
            )
        }
        let chapters = !loadedChapters.isEmpty
            ? loadedChapters
            : (resolved.chapter.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : [resolved.chapter])
        let diagnostic = "seed detailURL=\(item.detailUrl) tocURL=\(tocURL) toc=\(tocSource) origin=\(resolved.origin) chapterURL=\(resolved.chapter.url)"
        lastSeedDiagnostic = diagnostic
        return ReaderSeed(
            chapter: resolved.chapter,
            chapters: chapters,
            chapterListLoader: chapterListLoader,
            tocError: tocError,
            tocEmpty: tocError == nil && loadedChapters.isEmpty,
            origin: resolved.origin,
            diagnostic: diagnostic,
            catalogSnapshot: preparedCatalog
        )
    }

    private func matchingPreparedCatalog(for detail: BookDetailModel, chapters: [ChapterItem]) -> ChapterCatalogSnapshot? {
        guard !chapters.isEmpty, chapterListViewModelKey == chapterListKey(for: detail),
              let snapshot = chapterListViewModel?.catalogSnapshot,
              snapshot.sharesChapterStorage(with: chapters) else { return nil }
        return snapshot
    }

    /// 点「开始阅读」时目录可能还在后台加载：目录脚本若会按书改 `book.type`（聚合源的听书分类），
    /// 先等目录开头解析出来把类型记下来，再决定进文字阅读器还是听书播放器。
    /// 只对目录规则里写了 book.type 的书源这样做，其他书源不多发请求。
    /// 类型在目录第 1 页解析时就记下了，所以这里加入详情页正在跑的那次目录加载
    ///（与 buildReaderSeedOnce 同参数、同一个在飞会话），等到类型记下或前缀就绪即可，不另发请求：
    /// 另起的请求会占住该源的 JS 锁，SE 实测被服务器挂住时阅读器白等 60 秒。
    /// 只有目录直接命中缓存（脚本没跑、持久的类型记录可能已被挤掉）时才单独跑一次目录开头。
    func resolveRuntimeMediaTypeBeforeOpening() async {
        guard let detail, supportsTextReader else { return }
        let tocURL = resolvedChapterListURL(for: detail)
        let urls = [detail.chapterListUrl, detail.url, item.detailUrl, tocURL]
        let kinds = BookRuntimeKindStore.shared
        if kinds.sourceType(sourceID: detail.sourceID, urls: urls) == nil,
           !kinds.wasChecked(sourceID: detail.sourceID, urls: urls) {
            guard let stored = try? await sourceRepository.fetchSource(alias: detail.sourceID),
                  let rule = stored.normalized.legadoSource?.ruleToc?.chapterList,
                  rule.contains("book.type") else { return }
            let useCase = fetchChapterListUseCase
            let sourceID = detail.sourceID
            let bookContext = legadoBookContext(from: detail, url: tocURL)
            let join = Task {
                try? await useCase.readerOpeningCatalogResult(
                    sourceID: sourceID, chapterListURL: tocURL, bookContext: bookContext
                ).1
            }
            let recorded = await withTaskCancellationHandler {
                await kinds.waitForRecord(sourceID: sourceID, urls: urls, orCompletionOf: join)
            } onCancel: {
                join.cancel()
            }
            if !recorded, !Task.isCancelled, let report = await join.value {
                // 脚本跑过却没设类型就是文字书；失败的不算确认过，下次打开再判定。
                var checked = report.runtimeEngine != "cache"
                if !checked {
                    checked = (try? await useCase.openingHead(
                        sourceID: sourceID, chapterListURL: tocURL, bookContext: bookContext, limit: 1
                    )) != nil
                }
                if checked { kinds.markChecked(sourceID: sourceID, urls: urls) }
            }
        }
        let resolved = await resolveSourceType(sourceID: detail.sourceID)
        guard resolved != currentSourceType else { return }
        currentSourceType = resolved
        chapterListViewModelKey = nil
        prepareChapterListViewModel(for: detail, initialChapters: chapterListViewModel?.chapters, initialCatalogSnapshot: chapterListViewModel?.catalogSnapshot, initialProgress: currentProgress)
    }

    private func preparedChapterList(for detail: BookDetailModel, shouldLoad: Bool) async -> [ChapterItem] {
        guard chapterListViewModelKey == chapterListKey(for: detail),
              let chapterListViewModel else {
            return []
        }
        if !chapterListViewModel.chapters.isEmpty {
            return chapterListViewModel.chapters
        }
        guard shouldLoad else {
            return []
        }
        return await chapterListViewModel.ensureLoaded()
    }

    private func makeChapterListLoader(detail: BookDetailModel) -> ReaderChapterListLoader {
        let sourceID = detail.sourceID
        let chapterListURL = resolvedChapterListURL(for: detail)
        let prepared = chapterListViewModelKey == chapterListKey(for: detail) ? chapterListViewModel : nil
        return { [fetchChapterListUseCase] forceRefresh, refreshContext in
            if !forceRefresh, let prepared {
                let chapters = await prepared.ensureLoaded()
                try Task.checkCancellation()
                if !chapters.isEmpty { return chapters }
            }
            guard !chapterListURL.isEmpty else {
                return []
            }
            var tocContext = self.legadoBookContext(from: detail, url: chapterListURL)
            if forceRefresh { tocContext["tocHtml"] = nil }
            let chapters = try await fetchChapterListUseCase.execute(
                sourceID: sourceID,
                chapterListURL: chapterListURL,
                forceRefresh: forceRefresh,
                refreshContext: refreshContext,
                bookContext: tocContext
            ).0
            return chapters
        }
    }

    private func makeChapterListResultLoader(detail: BookDetailModel) -> ReaderChapterListResultLoader {
        let sourceID = detail.sourceID
        let chapterListURL = resolvedChapterListURL(for: detail)
        let baseContext = legadoBookContext(from: detail, url: chapterListURL)
        return { [fetchChapterListUseCase] forceRefresh, refreshContext, openingTarget in
            guard !chapterListURL.isEmpty else { return ReaderChapterListLoadResult(chapters: [], report: nil) }
            var tocContext = baseContext
            if forceRefresh { tocContext["tocHtml"] = nil }
            let (chapters, report) = try await fetchChapterListUseCase.execute(
                sourceID: sourceID, chapterListURL: chapterListURL, forceRefresh: forceRefresh,
                refreshContext: refreshContext, bookContext: tocContext,
                openingTarget: openingTarget)
            return ReaderChapterListLoadResult(chapters: chapters, report: report)
        }
    }

    private func makeFallbackChapter(
        detail: BookDetailModel,
        progress: ReadingProgressEntry?
    ) -> ChapterItem {
        let chapterListURL = resolvedChapterListURL(for: detail)
        let chapterURL = ReaderCatalogCoordinator.isVolumeSentinel(url: progress?.chapterURL, title: progress?.chapterTitle) ? "" : fallbackReadableChapterURL(
            progressChapterURL: progress?.chapterURL,
            detail: detail,
            chapterListURL: chapterListURL
        )
        return ChapterItem(
            sourceID: detail.sourceID,
            title: progress?.chapterTitle ?? detail.lastChapterTitle ?? "开始阅读",
            url: chapterURL,
            detailUrl: chapterListURL.isEmpty ? detail.url : chapterListURL,
            index: 0
        )
    }

    private func bookshelfInitialChapter(from chapter: ChapterItem, detail: BookDetailModel) -> ChapterItem {
        let chapterListURL = resolvedChapterListURL(for: detail)
        if !chapter.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ChapterItem(
                sourceID: chapter.sourceID,
                title: chapter.title,
                url: chapter.url,
                baseUrl: chapter.baseUrl,
                detailUrl: chapter.detailUrl ?? chapterListURL,
                bookUrl: chapter.bookUrl,
                index: chapter.index,
                isVolume: chapter.isVolume,
                updateTime: chapter.updateTime,
                ruleVariables: chapter.ruleVariables
            )
        }

        // Blocked seed (no usable catalog, no confirmed progress): never persist
        // a detail/TOC URL as the chapter URL. An empty URL keeps the shelf row
        // honest; the next successful catalog load re-resolves by title/first.
        return ChapterItem(
            sourceID: detail.sourceID,
            title: "开始阅读",
            url: "",
            detailUrl: chapterListURL.isEmpty ? detail.url : chapterListURL,
            index: 0
        )
    }

    private func resolvedChapterListURL(for detail: BookDetailModel) -> String {
        preferredChapterListURL(for: detail, fallback: item.detailUrl)
    }

    private func resolveInitialChapter(
        in chapters: [ChapterItem],
        progress: ReadingProgressEntry?
    ) -> (chapter: ChapterItem, origin: String)? {
        let classifier = ReaderCatalogCoordinator.NavigationClassifier(bookID: bookID)
        guard let first = chapters.first(where: classifier.isReadable) else { return nil }
        if let progress {
            if let locator = progress.locator,
               let chapter = chapters.first(where: { $0.id == locator.chapterID && classifier.isReadable($0) }) {
                return (chapter, "catalog-progress-match")
            }
            for url in [progress.locator?.chapterURL, progress.chapterURL] {
                guard let url = trimmedNonEmptyString(url) else { continue }
                if let chapter = chapters.first(where: { chapterURLMatches($0.url, url) && classifier.isReadable($0) }) {
                    return (chapter, "catalog-progress-match")
                }
            }
            if let chapter = ReaderCatalogCoordinator.matchingTitle(
                progress.locator?.chapterTitle ?? progress.chapterTitle, in: chapters,
                near: progress.locator?.chapterIndex, classifier: classifier
            ) {
                return (chapter, "catalog-title-match")
            }
        }
        // 目录可能以「第一卷」这类卷标题行开头：必须落在第一个可读章节上，
        // 而不是 chapters.first（卷行没有正文地址，阅读器会报「当前章节地址已失效」）。
        return (first, "catalog-first-fallback")
    }

    /// Watchdog for the detail request. Mirrors the source-check `withTimeout`
    /// pattern: the first branch to finish wins, the loser is cancelled.
    /// A timeout surfaces as a retryable network error (never a hang), and a
    /// cancelled wait stays silent so navigation-away doesn't flash errors.
    private func withDetailTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(seconds, 0.1) * 1_000_000_000))
                throw BookDetailTimeoutError(seconds: seconds)
            }
            do {
                guard let value = try await group.next() else {
                    throw ReaderError.networkFailure("书籍详情加载超时，请重试。")
                }
                group.cancelAll()
                return value
            } catch is BookDetailTimeoutError {
                group.cancelAll()
                throw ReaderError.networkFailure("书籍详情加载超时，请重试。")
            }
        }
    }
}

/// File-scope watchdog error (a generic function cannot nest the type).
private struct BookDetailTimeoutError: Error {
    let seconds: TimeInterval
}

struct MediaCatalogError: Error, Equatable {
    let message: String
}
