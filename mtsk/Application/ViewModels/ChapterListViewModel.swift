//
//  ChapterListViewModel.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Combine
import Foundation
import OSLog

@MainActor
final class ChapterListViewModel: ObservableObject {
    @Published private(set) var catalogSnapshot = ChapterCatalogSnapshot(chapters: [])
    var chapters: [ChapterItem] { catalogSnapshot.chapters }
    @Published private(set) var isLoading = false
    @Published private(set) var errorMessage: String?
    @Published private(set) var progress: ReadingProgressEntry?
    @Published private(set) var availableSources: [AlternativeSource] = []
    @Published private(set) var isLoadingSources = false
    @Published private(set) var sourceSearchProgress: CandidateSearchProgress?
    @Published private(set) var sourceSearchErrorMessage: String?
    private let candidateSearchRunner = AlternativeSourceSearchRunner()

    @Published private(set) var detail: BookDetailModel
    @Published private(set) var bookID: String
    @Published private(set) var bookExtra: BookExtraEntry?
    private var bookExtraRevision = UUID()
    @Published var sourceSwitchConflict: SourceSwitchConflict?
    let sourceType: String

    private let fetchChapterListUseCase: FetchChapterListUseCase
    private let searchBooksUseCase: SearchBooksUseCase
    private let fetchBookDetailUseCase: FetchBookDetailUseCase
    private let fetchChapterContentUseCase: FetchChapterContentUseCase
    private let saveReadingProgressUseCase: SaveReadingProgressUseCase
    private let progressRepository: ProgressRepositoryProtocol
    private let bookExtraRepository: BookExtraRepositoryProtocol?
    private let switchBookSourceUseCase: SwitchBookSourceUseCase
    private let commitPreparedSourceSwitchUseCase: any CommitPreparedSourceSwitchUseCaseProtocol
    private(set) var isPersistedBookshelfEntry: Bool
    private(set) var isSwitchingSource: Bool = false
    private var sourceSwitchOperationID: UUID?
    private var didAttemptInitialLoad = false
    private var didAttemptProgressHydration = false
    private(set) var loadTask: Task<Void, Never>?
    private var stateGeneration = UUID()
    private var sourceSwitchObserver: AnyCancellable?
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "mtsk", category: "chapter-list")
    /// When set, warnings/errors go to AppLogger and land in diagnostic
    /// exports; otherwise they fall back to Console-only OSLog.
    private let appLogger: AppLogger?

    private func logWarning(_ message: String) {
        if let appLogger {
            appLogger.log(message, category: .chapterList, level: .warning)
        } else {
            Self.logger.warning("\(message, privacy: .public)")
        }
    }

    private func logError(_ message: String) {
        if let appLogger {
            appLogger.log(message, category: .chapterList, level: .error)
        } else {
            Self.logger.error("\(message, privacy: .public)")
        }
    }

    init(
        detail: BookDetailModel,
        bookID: String,
        sourceType: String = "text",
        initialChapters: [ChapterItem]? = nil,
        initialCatalogSnapshot: ChapterCatalogSnapshot? = nil,
        initialProgress: ReadingProgressEntry? = nil,
        initialBookExtra: BookExtraEntry? = nil,
        isPersistedBookshelfEntry: Bool = false,
        fetchChapterListUseCase: FetchChapterListUseCase,
        searchBooksUseCase: SearchBooksUseCase,
        fetchBookDetailUseCase: FetchBookDetailUseCase,
        fetchChapterContentUseCase: FetchChapterContentUseCase,
        saveReadingProgressUseCase: SaveReadingProgressUseCase,
        progressRepository: ProgressRepositoryProtocol,
        bookExtraRepository: BookExtraRepositoryProtocol? = nil,
        switchBookSourceUseCase: SwitchBookSourceUseCase? = nil,
        appLogger: AppLogger? = nil,
        commitPreparedSourceSwitchUseCase: any CommitPreparedSourceSwitchUseCaseProtocol
    ) {
        self.detail = detail
        self.bookID = bookID
        self.appLogger = appLogger
        self.sourceType = sourceType
        self.isPersistedBookshelfEntry = isPersistedBookshelfEntry
        self.bookExtra = initialBookExtra
        if let initialCatalogSnapshot, !initialCatalogSnapshot.chapters.isEmpty {
            self.catalogSnapshot = initialCatalogSnapshot
            self.didAttemptInitialLoad = true
        } else if let initialChapters, !initialChapters.isEmpty {
            self.catalogSnapshot = ChapterCatalogSnapshot(chapters: initialChapters)
            self.didAttemptInitialLoad = true
        }
        if let initialProgress {
            self.progress = initialProgress
            self.didAttemptProgressHydration = true
        }
        self.fetchChapterListUseCase = fetchChapterListUseCase
        self.searchBooksUseCase = searchBooksUseCase
        self.fetchBookDetailUseCase = fetchBookDetailUseCase
        self.fetchChapterContentUseCase = fetchChapterContentUseCase
        self.saveReadingProgressUseCase = saveReadingProgressUseCase
        self.progressRepository = progressRepository
        self.bookExtraRepository = bookExtraRepository
        self.switchBookSourceUseCase = switchBookSourceUseCase ?? SwitchBookSourceUseCase(
            fetchBookDetailUseCase: fetchBookDetailUseCase,
            fetchChapterListUseCase: fetchChapterListUseCase,
            fetchChapterContentUseCase: fetchChapterContentUseCase,
            searchBooksUseCase: searchBooksUseCase,
            appLogger: fetchChapterListUseCase.logger
        )
        self.commitPreparedSourceSwitchUseCase = commitPreparedSourceSwitchUseCase
        sourceSwitchObserver = AppliedBookSourceSwitch.changes.sink { [weak self] change in
            guard let self, self.bookID == change.previousBookID, !self.isSwitchingSource else { return }
            self.installSourceChange(change)
        }
    }

    func hydrateProgressIfNeeded() async {
        if didAttemptProgressHydration {
            await hydrateBookExtraIfNeeded()
            return
        }
        let expectedBookID = bookID
        let generation = stateGeneration
        didAttemptProgressHydration = true
        do {
            let loaded = try await progressRepository.fetch(bookID: expectedBookID)
            guard bookID == expectedBookID, stateGeneration == generation, !Task.isCancelled else { return }
            progress = loaded
            if let loaded {
                isPersistedBookshelfEntry = loaded.isInBookshelf
            }
        } catch {
            logWarning("Failed to hydrate reading progress for \(self.bookID): \(error.localizedDescription)")
        }
        await hydrateBookExtraIfNeeded()
    }

    /// 目录页每次出现都重读进度：这个 view model 在详情页里复用，
    /// 读完书回来时手里的还是进详情页那一刻的进度，目录会定位到旧章节。
    func refreshProgress() async {
        let expectedBookID = bookID
        let generation = stateGeneration
        didAttemptProgressHydration = true
        do {
            let loaded = try await progressRepository.fetch(bookID: expectedBookID)
            guard bookID == expectedBookID, stateGeneration == generation, !Task.isCancelled,
                  let loaded else { return }
            progress = loaded
            isPersistedBookshelfEntry = loaded.isInBookshelf
        } catch {
            logWarning("Failed to refresh reading progress for \(self.bookID): \(error.localizedDescription)")
        }
    }

    func hydrateBookExtraIfNeeded() async {
        guard let bookExtraRepository else { return }
        let expectedBookID = bookID
        let generation = stateGeneration
        let revision = bookExtraRevision
        do {
            let loaded = try await bookExtraRepository.fetch(bookID: expectedBookID)
            guard bookID == expectedBookID, stateGeneration == generation,
                  bookExtraRevision == revision, !Task.isCancelled else { return }
            bookExtra = loaded
        } catch {
            logWarning("Failed to hydrate book extra for \(self.bookID): \(error.localizedDescription)")
        }
    }

    func updateBookExtra(_ extra: BookExtraEntry?) {
        bookExtraRevision = UUID()
        bookExtra = extra
    }

    func loadIfNeeded() async {
        guard !didAttemptInitialLoad else {
            await refreshProgress()
            await hydrateBookExtraIfNeeded()
            await loadTask?.value
            return
        }
        didAttemptInitialLoad = true
        await load()
    }

    @discardableResult
    func ensureLoaded(forceRefresh: Bool = false) async -> [ChapterItem] {
        if !forceRefresh, !chapters.isEmpty {
            return chapters
        }
        await load(forceRefresh: forceRefresh)
        return chapters
    }

    func load(forceRefresh: Bool = false) async {
        if let loadTask {
            await loadTask.value
            return
        }
        if forceRefresh {
            didAttemptInitialLoad = true
        }
        let generation = stateGeneration
        let task = Task { @MainActor in
            await performLoad(forceRefresh: forceRefresh, generation: generation)
        }
        loadTask = task
        await task.value
        if stateGeneration == generation {
            loadTask = nil
        }
    }

    private func performLoad(forceRefresh: Bool, generation: UUID) async {
        guard stateGeneration == generation else { return }
        isLoading = true
        errorMessage = nil
        defer {
            if stateGeneration == generation {
                isLoading = false
            }
        }
        let loadBookID = bookID
        let loadDetail = detail

        do {
            let extraRevision = bookExtraRevision
            let loadedExtra = try? await bookExtraRepository?.fetch(bookID: loadBookID)
            guard stateGeneration == generation, !Task.isCancelled else { return }
            let chapterListURL = preferredChapterListURL(for: loadDetail)
            guard !chapterListURL.isEmpty else {
                errorMessage = "目录 URL 为空，无法加载目录"
                return
            }
            var tocContext = legadoBookContext(
                from: loadDetail,
                url: chapterListURL,
                bookID: loadBookID
            )
            // 用户明确要刷新时必须真的重新请求，不能复用详情页里缓存的目录页。
            if forceRefresh { tocContext["tocHtml"] = nil }
            let output = try await fetchChapterListUseCase.execute(
                sourceID: loadDetail.sourceID,
                chapterListURL: chapterListURL,
                forceRefresh: forceRefresh,
                bookContext: tocContext
            )
            let catalog = try await ChapterCatalogSnapshot.prepare(chapters: output.0)
            let loadedProgress = try await progressRepository.fetch(bookID: loadBookID)
            guard stateGeneration == generation, !Task.isCancelled else { return }
            progress = loadedProgress
            if let loadedProgress {
                isPersistedBookshelfEntry = loadedProgress.isInBookshelf
            }
            if bookExtraRevision == extraRevision {
                bookExtra = loadedExtra
            }
            didAttemptProgressHydration = true
            catalogSnapshot = catalog
            if chapters.isEmpty {
                errorMessage = "目录为空，未生成详情页占位章节。"
            }
        } catch is CancellationError {
            return
        } catch {
            guard stateGeneration == generation, !Task.isCancelled else { return }
            errorMessage = "加载目录失败：\(error.localizedDescription)"
            logError(
                "load failed: sourceID=\(loadDetail.sourceID), chapterListUrl=\(loadDetail.chapterListUrl ?? "nil"), url=\(loadDetail.url ?? "nil"), error=\(String(describing: error))"
            )
        }
    }

    func loadAvailableSources(forceRefresh: Bool = false) async {
        // 同 BookDetailViewModel：真缓存在 use case 层，VM 不再二级缓存。
        guard !isLoadingSources else { return }
        isLoadingSources = true
        sourceSearchErrorMessage = nil
        sourceSearchProgress = nil
        if forceRefresh { availableSources = [] }
        defer { isLoadingSources = false }
        let perfStart = ProcessInfo.processInfo.systemUptime
        var perfFirstLogged = false
        defer {
            PerfTrace.mark("switch.done", "ms=\(PerfTrace.elapsedMs(since: perfStart)) candidates=\(availableSources.count) from=catalog")
        }

        do {
            availableSources = try await candidateSearchRunner.run(
                useCase: switchBookSourceUseCase,
                title: detail.displayTitle,
                author: detail.author,
                currentSourceID: detail.sourceID,
                expectedSourceType: sourceType,
                forceRefresh: forceRefresh,
                onProgress: { [weak self] progress in
                    guard let self, self.isLoadingSources else { return }
                    if !perfFirstLogged, !progress.candidates.isEmpty {
                        perfFirstLogged = true
                        PerfTrace.mark("switch.first", "ms=\(PerfTrace.elapsedMs(since: perfStart)) completed=\(progress.completedSources) from=catalog")
                    }
                    self.sourceSearchProgress = progress
                    if !progress.candidates.isEmpty || self.availableSources.isEmpty {
                        self.availableSources = progress.candidates
                    }
                }
            )
        } catch is CancellationError {
            // 用户停止：保留已收到的候选。
        } catch {
            if availableSources.isEmpty {
                sourceSearchErrorMessage = error.localizedDescription
            }
        }
    }

    func cancelAlternativeSourceSearch() {
        candidateSearchRunner.cancel()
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

    @discardableResult
    func switchToSource(_ source: AlternativeSource) async -> Bool {
        guard !isSwitchingSource, sourceSwitchConflict == nil else { return false }
        isSwitchingSource = true
        let operationID = UUID()
        sourceSwitchOperationID = operationID
        let initialBookID = bookID
        let initialSourceID = detail.sourceID
        errorMessage = nil
        defer {
            if sourceSwitchOperationID == operationID {
                isSwitchingSource = false
                sourceSwitchOperationID = nil
            }
        }

        do {
            let currentChapter = chapters.first(where: { $0.url == progress?.chapterURL })
            let prepared = try await switchBookSourceUseCase.prepareSwitch(
                candidate: source,
                currentDetail: detail,
                currentChapter: currentChapter,
                currentChapterIndex: progress?.locator?.chapterIndex ?? currentChapter?.index,
                currentOffset: progress?.offset ?? 0.0,
                precheckContent: false,
                expectedSourceType: sourceType
            )

            let preparedCatalog = try await ChapterCatalogSnapshot.prepare(chapters: prepared.targetChapters)

            // Pre-commit validation
            guard !Task.isCancelled else { return false }
            guard sourceSwitchOperationID == operationID else { return false }
            guard bookID == initialBookID, detail.sourceID == initialSourceID else { return false }

            let request = SourceSwitchCommitRequest(
                previousBookID: bookID,
                previousProgress: progress,
                previousExtra: nil,
                prepared: prepared,
                mode: isPersistedBookshelfEntry ? .replaceBookshelfEntry : .transient
            )

            let commitResult: SourceSwitchCommitResult
            do {
                commitResult = try await commitPreparedSourceSwitchUseCase.execute(request: request)
            } catch SourceSwitchCommitError.targetAlreadyExists(let targetBookID) {
                guard sourceSwitchOperationID == operationID else { return false }
                let existingProgress = try? await progressRepository.fetch(bookID: targetBookID)
                let conflict = SourceSwitchConflict(
                    targetBookID: targetBookID,
                    targetSourceName: source.sourceName,
                    bookTitle: prepared.targetDetail.displayTitle,
                    existingChapterTitle: existingProgress?.chapterTitle,
                    existingProgressPercent: existingProgress?.locator?.progressPercent,
                    prepared: prepared,
                    mode: isPersistedBookshelfEntry ? .replaceBookshelfEntry : .transient
                )
                self.sourceSwitchConflict = conflict
                return false
            }

            // --- APPLY PHASE: Synchronous, 0 await, 0 cancellation checks ---
            applyCommitResult(prepared: prepared, commitResult: commitResult, catalog: preparedCatalog)
            return true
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
        commitResult: SourceSwitchCommitResult,
        catalog: ChapterCatalogSnapshot
    ) {
        let change = AppliedBookSourceSwitch(previousBookID: bookID, prepared: prepared, catalog: catalog,
            progress: commitResult.targetProgress, extra: commitResult.targetExtra)
        installSourceChange(change)
        AppliedBookSourceSwitch.publish(previousBookID: change.previousBookID, prepared: prepared, catalog: catalog,
            progress: change.progress, extra: change.extra)
        if commitResult.didReplaceBookshelfEntry {
            NotificationCenter.default.post(name: .bookshelfDidChange, object: nil)
        }
    }

    private func installSourceChange(_ change: AppliedBookSourceSwitch) {
        let prepared = change.prepared
        let newGeneration = UUID()
        stateGeneration = newGeneration
        loadTask?.cancel()
        loadTask = nil

        // The cancelled load can no longer clear its own spinner: `performLoad` only resets
        // `isLoading` when its generation still matches, and the generation just changed. The
        // apply phase owns the state from here, so it clears the flag itself.
        isLoading = false

        detail = prepared.targetDetail
        bookID = prepared.targetBookID
        updateBookExtra(change.extra)
        catalogSnapshot = change.catalog
        didAttemptInitialLoad = !prepared.isPartialCatalog
        progress = change.progress
        isPersistedBookshelfEntry = change.progress?.isInBookshelf == true || change.extra != nil
        errorMessage = nil
        didAttemptProgressHydration = true
        availableSources.removeAll { $0.sourceID == prepared.targetSourceID }
    }

    @discardableResult
    func openExistingTargetBook(_ conflict: SourceSwitchConflict) async -> Bool {
        // Same lock as switch/force: clearing the conflict re-enables source
        // selection, so a second tap must be rejected while this open runs.
        guard !isSwitchingSource else { return false }
        isSwitchingSource = true
        defer { isSwitchingSource = false }
        sourceSwitchConflict = nil
        let newGeneration = UUID()
        stateGeneration = newGeneration
        loadTask?.cancel()
        loadTask = nil
        isLoading = false

        // Read into locals first; shared state is only touched after the
        // await, guarded by the generation token, so a superseded open can
        // never publish another target's progress into this UI state.
        let targetProgress = try? await progressRepository.fetch(bookID: conflict.targetBookID)
        guard stateGeneration == newGeneration else { return false }
        let targetExtra: BookExtraEntry?
        if let bookExtraRepository {
            targetExtra = try? await bookExtraRepository.fetch(bookID: conflict.targetBookID)
        } else {
            targetExtra = nil
        }
        guard stateGeneration == newGeneration else { return false }
        guard let catalog = try? await ChapterCatalogSnapshot.prepare(chapters: conflict.prepared.targetChapters),
              stateGeneration == newGeneration else { return false }

        let previousBookID = bookID
        detail = conflict.prepared.targetDetail
        bookID = conflict.targetBookID
        updateBookExtra(targetExtra)
        catalogSnapshot = catalog
        didAttemptInitialLoad = true
        progress = targetProgress
        // An extra-only conflict target is still a bookshelf book; progress
        // alone cannot tell. Without an extra repository fall back to shelf,
        // since conflicts only arise for bookshelf-classified targets.
        if targetProgress?.isInBookshelf == true {
            isPersistedBookshelfEntry = true
        } else if bookExtraRepository != nil {
            isPersistedBookshelfEntry = targetExtra != nil
        } else {
            isPersistedBookshelfEntry = true
        }
        didAttemptProgressHydration = true
        availableSources.removeAll { $0.sourceID == conflict.prepared.targetSourceID }
        AppliedBookSourceSwitch.publish(previousBookID: previousBookID, prepared: conflict.prepared, catalog: catalog,
            progress: progress, extra: bookExtra)
        return true
    }

    func forceSwitchToSource(_ conflict: SourceSwitchConflict) async -> Bool {
        // Lock selection while the overwrite runs (see BookDetailViewModel).
        guard !isSwitchingSource else { return false }
        isSwitchingSource = true
        defer { isSwitchingSource = false }
        sourceSwitchConflict = nil
        let request = SourceSwitchCommitRequest(
            previousBookID: bookID,
            previousProgress: progress,
            previousExtra: nil,
            prepared: conflict.prepared,
            mode: conflict.mode,
            overwriteTarget: true
        )
        do {
            let preparedCatalog = try await ChapterCatalogSnapshot.prepare(chapters: conflict.prepared.targetChapters)
            let commitResult = try await commitPreparedSourceSwitchUseCase.execute(request: request)
            applyCommitResult(prepared: conflict.prepared, commitResult: commitResult, catalog: preparedCatalog)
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

    var supportsAudioPlayer: Bool {
        normalizedSourceType(sourceType) == "audio"
    }

    func makeReaderViewModel(for chapter: ChapterItem) -> ReaderViewModel {
        let chapterListURL = resolveChapterListURL()
        let chapterListLoader: ReaderChapterListLoader = { [fetchChapterListUseCase] forceRefresh, refreshContext in
            guard !chapterListURL.isEmpty else {
                return []
            }
            let loaded = try await fetchChapterListUseCase.execute(
                sourceID: chapter.sourceID,
                chapterListURL: chapterListURL,
                forceRefresh: forceRefresh,
                refreshContext: refreshContext,
                bookContext: self.legadoBookContext(from: self.detail, url: chapterListURL)
            ).0
            return loaded
        }
        return ReaderViewModel(
            bookID: bookID,
            bookTitle: detail.displayTitle,
            bookAuthor: detail.author,
            bookCoverURL: detail.cover,
            bookDetailURL: detail.url ?? ReadingDataHealth.detailURL(from: bookID),
            chapterListURL: chapterListURL,
            chapter: chapter,
            chapters: chapters,
            initialCatalogSnapshot: catalogSnapshot,
            chapterListLoader: chapterListLoader,
            searchBooksUseCase: searchBooksUseCase,
            fetchBookDetailUseCase: fetchBookDetailUseCase,
            fetchChapterListUseCase: fetchChapterListUseCase,
            fetchChapterContentUseCase: fetchChapterContentUseCase,
            saveReadingProgressUseCase: saveReadingProgressUseCase,
            progressRepository: progressRepository,
            bookExtraRepository: bookExtraRepository,
            restoreSavedProgress: false,
            isPersistedBookshelfEntry: isPersistedBookshelfEntry,
            switchBookSourceUseCase: switchBookSourceUseCase,
            commitPreparedSourceSwitchUseCase: commitPreparedSourceSwitchUseCase
        )
    }

    func makeAudioPlayerViewModel(for chapter: ChapterItem) -> AudioBookPlayerViewModel {
        let chapterListURL = resolveChapterListURL()
        let loader: () async throws -> [ChapterItem] = { [self] in
            guard !chapterListURL.isEmpty else { return [] }
            return try await self.fetchChapterListUseCase.execute(
                sourceID: chapter.sourceID,
                chapterListURL: chapterListURL,
                forceRefresh: false,
                refreshContext: nil,
                bookContext: self.legadoBookContext(from: self.detail, url: chapterListURL)
            ).0
        }
        return AudioBookPlayerViewModel(
            bookID: bookID,
            bookTitle: detail.displayTitle,
            bookAuthor: detail.author,
            bookCoverURL: detail.cover,
            bookDetailURL: detail.url ?? ReadingDataHealth.detailURL(from: bookID),
            chapter: chapter,
            chapters: chapters,
            chapterListLoader: loader,
            fetchChapterContentUseCase: fetchChapterContentUseCase,
            saveReadingProgressUseCase: saveReadingProgressUseCase,
            progressRepository: progressRepository,
            isPersistedBookshelfEntry: isPersistedBookshelfEntry
        )
    }

    private func resolveChapterListURL() -> String {
        preferredChapterListURL(for: detail)
    }

    var catalogCacheBookURL: String? {
        trimmedNonEmptyString(detail.url) ?? ReadingDataHealth.detailURL(from: bookID) ?? trimmedNonEmptyString(resolveChapterListURL())
    }

    private func legadoBookContext(
        from detail: BookDetailModel,
        url: String? = nil,
        bookID contextBookID: String? = nil
    ) -> [String: String] {
        let title = detail.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var book = [
            "bookUrl": detail.url
                ?? ReadingDataHealth.detailURL(from: contextBookID ?? bookID)
                ?? detail.chapterListUrl
                ?? url
                ?? "",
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
        // 目录地址就是详情地址时，详情请求拿到的页面就是目录页：带上它，目录请求直接复用，
        // 不再对同一个地址发第二次请求（对标 Legado 的 tocHtml 复用；服务器偶发卡住时这第二次请求会白等 60 秒）。
        if let tocHtml = detail.tocHtml?.trimmingCharacters(in: .whitespacesAndNewlines), !tocHtml.isEmpty {
            book["tocHtml"] = tocHtml
        }
        return book.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    private func mergedSwitchedDetail(
        _ resolved: BookDetailModel,
        fallbackURL: String
    ) -> BookDetailModel {
        BookDetailModel(
            sourceID: resolved.sourceID,
            sourceName: resolved.sourceName,
            title: resolved.title,
            bookName: resolved.bookName ?? detail.bookName,
            author: resolved.author ?? detail.author,
            cover: resolved.cover ?? detail.cover,
            desc: resolved.desc ?? detail.desc,
            category: resolved.category ?? detail.category,
            status: resolved.status ?? detail.status,
            lastChapterTitle: resolved.lastChapterTitle ?? detail.lastChapterTitle,
            updateTime: resolved.updateTime,
            chapterListUrl: resolved.chapterListUrl ?? resolved.url ?? fallbackURL,
            url: resolved.url ?? fallbackURL,
            infoHtml: resolved.infoHtml ?? detail.infoHtml
        )
    }
}
