//
//  SwitchBookSourceUseCase.swift
//  mtsk
//
//  Created by Codex on 2026/9/10.
//

import Foundation
import OSLog

protocol SwitchBookSourceUseCaseProtocol {
    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        forceRefresh: Bool
    ) async throws -> [AlternativeSource]

    /// 流式版本：每个书源返回后用累积结果重新匹配并回调（对标 legado ChangeBookSourceViewModel
    /// 的 searchDataFlow，搜到一个显示一个）。返回值是最终候选列表。
    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        forceRefresh: Bool,
        onProgress: @escaping @Sendable (CandidateSearchProgress) -> Void
    ) async throws -> [AlternativeSource]

    /// 禁用候选对应的书源（对标 legado 换源菜单"禁用书源"）。
    func disableCandidateSource(_ candidate: AlternativeSource) async throws

    func prepareSwitch(
        candidate: AlternativeSource,
        currentDetail: BookDetailModel?,
        currentChapter: ChapterItem?,
        currentChapterIndex: Int?,
        currentOffset: Double,
        precheckContent: Bool,
        expectedSourceType: String
    ) async throws -> PreparedSourceSwitch
}

/// 换源偏好（对标 legado changeSourceCheckAuthor，默认严格校验作者）。
enum SourceSwitchPreferences {
    static let relaxAuthorMatchKey = "sourceSwitch.relaxAuthorMatch"

    static var requireAuthorMatch: Bool {
        !UserDefaults.standard.bool(forKey: relaxAuthorMatchKey)
    }
}

/// 换源候选搜索进度。`completedSources` 是已返回（成功或失败）的书源数。
struct CandidateSearchProgress: Equatable, Sendable {
    let candidates: [AlternativeSource]
    let completedSources: Int
    let failedSources: Int
    var snapshotDate: Date? = nil
}

extension SwitchBookSourceUseCaseProtocol {
    func disableCandidateSource(_ candidate: AlternativeSource) async throws {
        throw ReaderError.storageFailure("当前环境不支持禁用书源")
    }

    /// 默认实现：不支持流式的实现（含测试替身）一次性返回最终结果。
    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        forceRefresh: Bool,
        onProgress: @escaping @Sendable (CandidateSearchProgress) -> Void
    ) async throws -> [AlternativeSource] {
        let result = try await matchCandidates(
            title: title,
            author: author,
            currentSourceID: currentSourceID,
            expectedSourceType: expectedSourceType,
            forceRefresh: forceRefresh
        )
        onProgress(CandidateSearchProgress(candidates: result, completedSources: 0, failedSources: 0))
        return result
    }
}

/// 换源某个阶段超时。每个阶段独立计时，错误信息直接说明卡在哪一步。
struct SourceSwitchStageTimeoutError: LocalizedError, Sendable {
    let stage: String
    let seconds: TimeInterval

    var errorDescription: String? {
        "\(stage)超时（\(Int(seconds)) 秒）"
    }
}

enum SourceSwitchStageTimeout {
    static let detail: TimeInterval = 30
    static let chapterList: TimeInterval = 45
    static let content: TimeInterval = 30
}

func withSwitchStageTimeout<T: Sendable>(
    stage: String,
    seconds: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    // 任务组会等子任务全部结束才返回；卡在同步 JS / 网络里的阶段不会响应取消，
    // 那样阶段超时形同虚设。改成到点直接放行，抛下卡住的工作。
    do {
        return try await withSearchSourceTimeout(seconds: seconds, operation: operation)
    } catch is SearchSourceTimeoutError {
        throw SourceSwitchStageTimeoutError(stage: stage, seconds: seconds)
    }
}

private func candidateResponseTimes(from reports: [SourceRunReport]) -> [String: Int] {
    var times: [String: Int] = [:]
    for report in reports where report.success {
        times[report.sourceID] = report.elapsedMs
    }
    return times
}

private final class CandidateProgressObserver: SearchProgressObserver, @unchecked Sendable {
    private let title: String
    private let author: String?
    private let currentSourceID: String
    private let requireAuthorMatch: Bool
    private let onProgress: @Sendable (CandidateSearchProgress) -> Void

    init(
        title: String,
        author: String?,
        currentSourceID: String,
        requireAuthorMatch: Bool,
        onProgress: @escaping @Sendable (CandidateSearchProgress) -> Void
    ) {
        self.title = title
        self.author = author
        self.currentSourceID = currentSourceID
        self.requireAuthorMatch = requireAuthorMatch
        self.onProgress = onProgress
    }

    func searchProgressUpdated(_ items: [SearchBookItem], reports: [SourceRunReport]) async {}

    func searchProgressUpdated(_ items: [SearchBookItem], rawItems: [SearchBookItem], reports: [SourceRunReport]) async {
        let candidates = makeAlternativeSources(
            from: rawItems,
            currentSourceID: currentSourceID,
            preferredTitle: title,
            preferredAuthor: author,
            requireAuthorMatch: requireAuthorMatch,
            responseTimes: candidateResponseTimes(from: reports)
        )
        onProgress(CandidateSearchProgress(
            candidates: candidates,
            completedSources: reports.count,
            failedSources: reports.filter { !$0.success }.count
        ))
    }

    func searchFinished(isEmpty: Bool, hasMore: Bool) async {}
    func searchCancelled(reason: String?) async {}
}

struct SwitchBookSourceUseCase: SwitchBookSourceUseCaseProtocol {
    private let fetchBookDetailUseCase: FetchBookDetailUseCase
    private let fetchChapterListUseCase: FetchChapterListUseCase
    private let fetchChapterContentUseCase: FetchChapterContentUseCase
    private let searchBooksUseCase: SearchBooksUseCase?
    private let sourceRepository: SourceRepositoryProtocol?
    private let candidatesCache: SourceCandidatesCache?
    /// When set (production container path), errors go to AppLogger and land
    /// in diagnostic exports; otherwise they fall back to Console-only OSLog.
    private let appLogger: AppLogger?
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "mtsk", category: "source-switch")

    init(
        fetchBookDetailUseCase: FetchBookDetailUseCase,
        fetchChapterListUseCase: FetchChapterListUseCase,
        fetchChapterContentUseCase: FetchChapterContentUseCase,
        searchBooksUseCase: SearchBooksUseCase? = nil,
        sourceRepository: SourceRepositoryProtocol? = nil,
        appLogger: AppLogger? = nil,
        candidatesCache: SourceCandidatesCache? = nil
    ) {
        self.fetchBookDetailUseCase = fetchBookDetailUseCase
        self.fetchChapterListUseCase = fetchChapterListUseCase
        self.fetchChapterContentUseCase = fetchChapterContentUseCase
        self.searchBooksUseCase = searchBooksUseCase
        self.sourceRepository = sourceRepository
        self.appLogger = appLogger
        self.candidatesCache = candidatesCache
    }

    /// 搜索前按源类型预过滤：未知/空类型回退 .all 保持旧行为。
    /// 漫画同时接受 "comic"（BookSourceKind）与 "image"（normalizedSourceType）两种写法。
    private func searchFilter(for expectedSourceType: String?) -> SearchSourceTypeFilter {
        switch normalizedSourceType(expectedSourceType) {
        case "image", "comic", "manga", "picture", "2":
            return .comic
        case "text":
            return .text
        case "audio":
            return .audio
        default:
            return .all
        }
    }

    private func logError(_ message: String) async {
        if let appLogger {
            await appLogger.log(message, category: .sourceSwitch, level: .error)
        } else {
            Self.logger.error("\(message, privacy: .public)")
        }
    }

    private func logInfo(_ message: String) async {
        if let appLogger {
            await appLogger.log(message, category: .sourceSwitch, level: .info)
        } else {
            Self.logger.info("\(message, privacy: .public)")
        }
    }

    /// 日志里只留地址开头，data: 地址的 base64 正文很长。
    private static func brief(_ url: String?) -> String {
        guard let url, !url.isEmpty else { return "nil" }
        return url.count > 140 ? String(url.prefix(140)) + "…(\(url.count))" : url
    }

    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String? = nil,
        forceRefresh: Bool = false
    ) async throws -> [AlternativeSource] {
        try await matchCandidates(
            title: title,
            author: author,
            currentSourceID: currentSourceID,
            expectedSourceType: expectedSourceType,
            forceRefresh: forceRefresh,
            onProgress: { _ in }
        )
    }

    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String? = nil,
        forceRefresh: Bool = false,
        onProgress: @escaping @Sendable (CandidateSearchProgress) -> Void
    ) async throws -> [AlternativeSource] {
        guard let searchBooksUseCase else { return [] }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return [] }
        let filter = searchFilter(for: expectedSourceType)
        let requireAuthorMatch = SourceSwitchPreferences.requireAuthorMatch
        let sourceRevision: String?
        if let sourceRepository, candidatesCache != nil,
           let sources = try? await sourceRepository.fetchSummaries() {
            let revisions = sources.filter(\.isEnabled).sorted { $0.alias < $1.alias }.map {
                "\($0.alias.count):\($0.alias):\($0.updatedAt.timeIntervalSince1970)"
            }
            sourceRevision = ReaderContentFingerprint.make(for: revisions.joined(separator: "\n"))
        } else {
            sourceRevision = nil
        }
        try Task.checkCancellation()
        if !forceRefresh,
           let hit = candidatesCache?.cached(title: trimmedTitle, author: author, filter: filter, currentSourceID: currentSourceID,
                                             strictAuthor: requireAuthorMatch, sourceRevision: sourceRevision) {
            onProgress(CandidateSearchProgress(candidates: hit, completedSources: 0, failedSources: 0))
            return hit
        }
        let snapshot = forceRefresh ? nil : sourceRevision.flatMap { revision in
            candidatesCache?.recentSnapshot(title: trimmedTitle, author: author, filter: filter,
                                            currentSourceID: currentSourceID, strictAuthor: requireAuthorMatch,
                                            sourceRevision: revision)
        }
        if let snapshot {
            onProgress(CandidateSearchProgress(candidates: snapshot.candidates, completedSources: 0,
                                               failedSources: 0, snapshotDate: snapshot.savedAt))
        }
        let observer = CandidateProgressObserver(
            title: trimmedTitle,
            author: author,
            currentSourceID: currentSourceID,
            requireAuthorMatch: requireAuthorMatch,
            onProgress: onProgress
        )
        let response = try await searchBooksUseCase.execute(
            keyword: trimmedTitle,
            sourceTypeFilter: filter,
            resultFilter: .containsKeyword,
            observer: observer
        )
        var candidates = makeAlternativeSources(
            from: response.rawItems,
            currentSourceID: currentSourceID,
            preferredTitle: trimmedTitle,
            preferredAuthor: author,
            requireAuthorMatch: requireAuthorMatch,
            responseTimes: candidateResponseTimes(from: response.sourceReports)
        )
        let completedSources = response.sourceReports.count
        let failedSources = response.sourceReports.filter { !$0.success }.count
        if candidates.isEmpty, failedSources == completedSources, let snapshot {
            onProgress(CandidateSearchProgress(candidates: snapshot.candidates, completedSources: completedSources,
                                               failedSources: failedSources, snapshotDate: snapshot.savedAt))
            return snapshot.candidates
        }
        onProgress(CandidateSearchProgress(
            candidates: candidates,
            completedSources: completedSources,
            failedSources: failedSources
        ))
        candidates = await enrichMissingLatestChapterTitles(
            for: candidates,
            searchTitle: trimmedTitle,
            searchAuthor: author,
            completedSources: completedSources,
            failedSources: failedSources,
            onProgress: onProgress
        )
        if !Task.isCancelled, !candidates.isEmpty || completedSources > failedSources {
            candidatesCache?.store(candidates, title: trimmedTitle, author: author, filter: filter, currentSourceID: currentSourceID,
                                   strictAuthor: requireAuthorMatch, sourceRevision: sourceRevision)
        }
        return candidates
    }

    func disableCandidateSource(_ candidate: AlternativeSource) async throws {
        guard let sourceRepository else {
            throw ReaderError.storageFailure("当前环境不支持禁用书源")
        }
        try await sourceRepository.disableSource(candidate.sourceID)
        candidatesCache?.invalidateAll()
    }

    /// The single prepare entry point.
    ///
    /// `expectedSourceType` is part of this signature on purpose: every caller must state the
    /// book's current source type so a cross-type candidate is rejected before any network work.
    /// A `BookWorkflowContext` overload used to exist here and forwarded without that value,
    /// which made the check trivially bypassable; it was removed rather than re-added.
    func prepareSwitch(
        candidate: AlternativeSource,
        currentDetail: BookDetailModel?,
        currentChapter: ChapterItem?,
        currentChapterIndex: Int? = nil,
        currentOffset: Double = 0.0,
        precheckContent: Bool = false,
        expectedSourceType: String
    ) async throws -> PreparedSourceSwitch {
        // 换源要依次跑详情、目录（可选正文）。需要登录的聚合源会逐条线路重试同步请求，
        // 每条都等满单次超时，界面就一直停在「加载中」。给整个准备过程一个总时限，
        // 到时直接放弃卡住的请求并给出可操作的提示。
        let seconds = Self.preparationTimeout
        do {
            return try await withSearchSourceTimeout(seconds: seconds) {
                try await self.prepareSwitchUnbounded(
                    candidate: candidate,
                    currentDetail: currentDetail,
                    currentChapter: currentChapter,
                    currentChapterIndex: currentChapterIndex,
                    currentOffset: currentOffset,
                    precheckContent: precheckContent,
                    expectedSourceType: expectedSourceType
                )
            }
        } catch is SearchSourceTimeoutError {
            await logInfo("switch timeout: candidate=\(candidate.sourceID) after=\(Int(seconds))s")
            throw ReaderError.networkFailure(
                "「\(candidate.sourceName)」\(Int(seconds)) 秒内没有返回目录，可能需要先登录这个书源或线路不通。可以先去书源登录，或换其他书源。"
            )
        }
    }

    static let preparationTimeout: TimeInterval = 30

    private func prepareSwitchUnbounded(
        candidate: AlternativeSource,
        currentDetail: BookDetailModel?,
        currentChapter: ChapterItem?,
        currentChapterIndex: Int?,
        currentOffset: Double,
        precheckContent: Bool,
        expectedSourceType: String
    ) async throws -> PreparedSourceSwitch {
        var reports: [SourceRunReport] = []
        await logInfo("switch start: candidate=\(candidate.sourceID) book=\(candidate.bookName) detailUrl=\(Self.brief(candidate.detailUrl)) detailRequestUrl=\(Self.brief(candidate.detailRequestUrl)) precheck=\(precheckContent)")

        // 0. Validate source type compatibility
        let currentType = normalizedSourceType(expectedSourceType)
        guard isKnownCanonicalSourceType(currentType) else {
            throw SourceSwitchError.unknownSourceType(sourceID: candidate.sourceID, rawType: expectedSourceType)
        }

        let resolvedCandidateType: String
        let candidateRawType = candidate.sourceType?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let candidateRawType, !candidateRawType.isEmpty {
            let normalized = normalizedSourceType(candidateRawType)
            if isKnownCanonicalSourceType(normalized) {
                resolvedCandidateType = normalized
            } else if let sourceRepository,
                      let stored = try await sourceRepository.resolveBookSource(alias: candidate.sourceID) {
                let repoNormalized = normalizedSourceType(stored.normalized.sourceType)
                if isKnownCanonicalSourceType(repoNormalized) {
                    resolvedCandidateType = repoNormalized
                } else if stored.source.legadoSource != nil {
                    resolvedCandidateType = "text"
                } else {
                    throw SourceSwitchError.unknownSourceType(sourceID: candidate.sourceID, rawType: candidateRawType)
                }
            } else {
                throw SourceSwitchError.unknownSourceType(sourceID: candidate.sourceID, rawType: candidateRawType)
            }
        } else {
            if let sourceRepository,
               let stored = try await sourceRepository.resolveBookSource(alias: candidate.sourceID) {
                if stored.source.legadoSource != nil {
                    resolvedCandidateType = "text"
                } else {
                    let repoNormalized = normalizedSourceType(stored.normalized.sourceType)
                    if isKnownCanonicalSourceType(repoNormalized) {
                        resolvedCandidateType = repoNormalized
                    } else {
                        throw SourceSwitchError.unknownSourceType(sourceID: candidate.sourceID, rawType: nil)
                    }
                }
            } else {
                resolvedCandidateType = "text"
            }
        }

        if currentType != resolvedCandidateType {
            throw SourceSwitchError.incompatibleSourceType(
                current: expectedSourceType,
                candidate: candidate.sourceType ?? resolvedCandidateType
            )
        }

        // 1. Build seed book context for candidate detail request (strictly isolated from old source)
        let detailRequestBook = makeCandidateDetailBookContext(
            for: candidate,
            seedTitle: trimmedNonEmptyString(currentDetail?.displayTitle) ?? candidate.sourceName,
            author: trimmedNonEmptyString(currentDetail?.author)
        )

        // 2. Fetch candidate book detail
        let rawDetail: BookDetailModel
        do {
            let detailUseCase = fetchBookDetailUseCase
            let detailBook = detailRequestBook
            let (detailModel, detailReport) = try await withSwitchStageTimeout(
                stage: "详情请求",
                seconds: SourceSwitchStageTimeout.detail
            ) {
                try await detailUseCase.execute(
                    sourceID: candidate.sourceID,
                    detailURL: candidate.detailUrl,
                    book: detailBook
                )
            }
            rawDetail = detailModel
            reports.append(detailReport)
            await logInfo("switch stage=detail ok: candidate=\(candidate.sourceID) title=\(detailModel.displayTitle) chapterListUrl=\(Self.brief(detailModel.chapterListUrl)) url=\(Self.brief(detailModel.url))")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            await logError("switch stage=detail failed: candidateID=\(candidate.sourceID) detailUrl=\(Self.brief(candidate.detailUrl)) detailRequestUrl=\(Self.brief(candidate.detailRequestUrl)) error=\(error)")
            throw SourceSwitchError.candidateDetailFailed(error.localizedDescription)
        }

        let targetDetail = mergeDetail(
            rawDetail,
            currentDetail: currentDetail,
            candidate: candidate
        )
        let effectiveDetailURL = trimmedNonEmptyString(targetDetail.url)
            ?? trimmedNonEmptyString(candidate.detailUrl)
            ?? candidate.detailUrl
        let targetBookID = "\(candidate.sourceID)::\(effectiveDetailURL)"

        // 3. Fetch candidate chapter list (TOC)
        let chapterListURL = preferredChapterListURL(for: targetDetail, fallback: candidate.detailUrl)
        guard !chapterListURL.isEmpty else {
            await logError("switch stage=chapter-list failed: candidateID=\(candidate.sourceID) error=无法确定目标目录 URL detailUrl=\(Self.brief(candidate.detailUrl))")
            throw SourceSwitchError.emptyChapterList("无法确定目标目录 URL")
        }

        let chapterRequestContext = makeCandidateTOCBookContext(
            from: targetDetail,
            url: chapterListURL,
            bookID: targetBookID,
            detailRequestUrl: chapterListURL == candidate.detailUrl ? candidate.detailRequestUrl : nil
        )

        // 懒加载：阅读器里换源只需要「开头到当前章附近」就能定位并打开正文，
        // 上千章的完整目录交给阅读器切换后在后台补齐，不再让用户等整本目录解析完。
        var candidateChapters: [ChapterItem] = []
        var isPartialCatalog = false
        if precheckContent {
            let anchorIndex = max(currentChapterIndex ?? currentChapter?.index ?? 0, 0)
            var opening: ([ChapterItem], SourceRunReport)?
            do {
                opening = try await withSearchSourceTimeout(seconds: SourceSwitchStageTimeout.chapterList) { [fetchChapterListUseCase] in
                try await fetchChapterListUseCase.readerOpeningCatalogResult(
                    sourceID: candidate.sourceID,
                    chapterListURL: chapterListURL,
                    bookContext: chapterRequestContext,
                    chapterIndex: anchorIndex, followingCount: 1
                )
            }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                opening = nil
            }
            if let opening, !opening.0.isEmpty {
                candidateChapters = opening.0
                isPartialCatalog = opening.1.isPartialChapterList
                // A serial or a partial title in a prefix may belong to a different volume.
                if isPartialCatalog {
                    let exact = currentChapter.map { chapter in
                        candidateChapters.indices.contains(anchorIndex) &&
                        ReaderCatalogCoordinator.isReadableChapterCandidate(candidateChapters[anchorIndex], bookID: targetBookID) &&
                        !normalizedBookMatchText(chapter.title).isEmpty &&
                        normalizedBookMatchText(candidateChapters[anchorIndex].title) == normalizedBookMatchText(chapter.title)
                    } ?? false
                    if !exact {
                        await logInfo("switch stage=chapter-list needs full catalog")
                        candidateChapters = []
                        isPartialCatalog = false
                    }
                }
                reports.append(opening.1)
                await logInfo("switch stage=chapter-list opening: candidate=\(candidate.sourceID) chapters=\(opening.0.count) anchor=\(anchorIndex) partial=\(isPartialCatalog)")
            }
        }
        if candidateChapters.isEmpty { do {
            let tocUseCase = fetchChapterListUseCase
            let (chapters, tocReport) = try await withSwitchStageTimeout(
                stage: "目录请求",
                seconds: SourceSwitchStageTimeout.chapterList
            ) {
                try await tocUseCase.execute(
                    sourceID: candidate.sourceID,
                    chapterListURL: chapterListURL,
                    forceRefresh: true,
                    refreshContext: nil,
                    bookContext: chapterRequestContext
                )
            }
            candidateChapters = chapters
            reports.append(tocReport)
            await logInfo("switch stage=chapter-list ok: candidate=\(candidate.sourceID) chapters=\(chapters.count) url=\(Self.brief(chapterListURL))")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            await logError("switch stage=chapter-list failed: candidateID=\(candidate.sourceID) url=\(Self.brief(chapterListURL)) error=\(error)")
            throw SourceSwitchError.emptyChapterList(error.localizedDescription)
        } }

        // Enforce strict non-empty TOC invariant
        guard !candidateChapters.isEmpty else {
            await logError("switch stage=chapter-list failed: candidateID=\(candidate.sourceID) error=目标书源目录为空 url=\(Self.brief(chapterListURL))")
            throw SourceSwitchError.emptyChapterList("目标书源目录为空")
        }

        let effectiveChapterListURL = ChapterListURLResolver.resolve(
            requestedURL: chapterListURL,
            chapters: candidateChapters
        )

        // Canonicalize the prepared detail so the TOC URL has exactly one authoritative value:
        //   prepared.targetDetail.chapterListUrl == prepared.targetChapterListURL
        // Reader consumes `targetChapterListURL` directly, while Detail/TOC persist `targetDetail`
        // and later refresh from its `chapterListUrl`. Canonicalizing here is what stops Detail
        // and TOC from silently falling back to the original requested URL after a switch.
        let canonicalTargetDetail = targetDetail.withChapterListURL(effectiveChapterListURL)

        // 4. Never commit a first-chapter fallback over an active reading position.
        guard let mappingResult = Self.mapChapter(
            currentChapter: currentChapter,
            currentChapterIndex: currentChapterIndex,
            currentOffset: currentOffset,
            candidateChapters: candidateChapters, bookID: targetBookID
        ) else { throw SourceSwitchError.emptyChapterList("目录中没有可阅读的章节") }
        if precheckContent && mappingResult.isFallbackToFirstChapter {
            throw SourceSwitchError.chapterNotFound
        }
        let mappedChapter = mappingResult.chapter

        // 5. Reader content precheck if requested
        var prefetchedContent: ChapterContentModel?
        if precheckContent {
            let classifier = ReaderCatalogCoordinator.NavigationClassifier(bookID: targetBookID)
            let nextChapterURL = candidateChapters.dropFirst(mappingResult.index + 1).first(where: classifier.isReadable)?.url

            var contentRequestContext = makeCandidateTOCBookContext(
                from: canonicalTargetDetail,
                url: effectiveChapterListURL,
                bookID: targetBookID
            )
            if effectiveChapterListURL == candidate.detailUrl,
               let requestURL = trimmedNonEmptyString(candidate.detailRequestUrl) {
                contentRequestContext["detailRequestUrl"] = requestURL
            }

            do {
                let contentUseCase = fetchChapterContentUseCase
                let (content, contentReport) = try await withSwitchStageTimeout(
                    stage: "正文预检",
                    seconds: SourceSwitchStageTimeout.content
                ) {
                    try await contentUseCase.execute(
                        sourceID: mappedChapter.sourceID,
                        chapterURL: mappedChapter.url,
                        nextChapterURL: nextChapterURL,
                        forceRefresh: true,
                        chapterTitle: mappedChapter.title,
                        bookContext: contentRequestContext,
                        chapterVariables: mappedChapter.ruleVariables,
                        validateReadability: true
                    )
                }
                guard Self.hasReadableBody(content, report: contentReport) else {
                    throw ReaderError.parserFailure("新书源没有返回可读正文，请检查登录状态或换其他源。")
                }
                reports.append(contentReport)
                prefetchedContent = content
                await logInfo("switch stage=precheck ok: candidate=\(candidate.sourceID) chapter=\(mappedChapter.title) length=\(content.cleanContent.count)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                await logError("switch stage=precheck failed: candidateID=\(candidate.sourceID) chapter=\(mappedChapter.title) url=\(Self.brief(mappedChapter.url)) error=\(error)")
                throw SourceSwitchError.unreadableContent(error.localizedDescription)
            }
        }

        var prepared = PreparedSourceSwitch(
            targetSourceID: candidate.sourceID,
            targetBookID: targetBookID,
            targetDetailURL: effectiveDetailURL,
            targetChapterListURL: effectiveChapterListURL,
            targetDetail: canonicalTargetDetail,
            targetChapters: candidateChapters,
            mappedChapter: mappedChapter,
            mappingMethod: mappingResult.method,
            isFallbackToFirstChapter: mappingResult.isFallbackToFirstChapter,
            suggestedOffset: mappingResult.suggestedOffset,
            prefetchedContent: prefetchedContent,
            reports: reports
        )
        prepared.isPartialCatalog = isPartialCatalog
        prepared.catalogBookContext = chapterRequestContext
        return prepared
    }

    // MARK: - Deterministic Chapter Mapping

    static func hasReadableBody(_ content: ChapterContentModel, report: SourceRunReport) -> Bool {
        report.success && report.responseStatusCode != 401 && report.responseStatusCode != 403
            && trimmedNonEmptyString(content.cleanContent) != nil
    }

    static func mapChapter(
        currentChapter: ChapterItem?,
        currentChapterIndex: Int?,
        currentOffset: Double,
        candidateChapters chapters: [ChapterItem], bookID: String
    ) -> ChapterMappingResult? {
        let classifier = ReaderCatalogCoordinator.NavigationClassifier(bookID: bookID)
        let anchor = max(0, currentChapterIndex ?? currentChapter?.index ?? 0)
        func match(_ index: Int, _ method: ChapterMappingMethod, keepPage: Bool = true) -> ChapterMappingResult {
            ChapterMappingResult(chapter: chapters[index], index: index, method: method,
                isFallbackToFirstChapter: currentChapter != nil && method == .fallbackFirstChapter,
                suggestedOffset: keepPage ? currentOffset : 0)
        }
        let title = normalizedBookMatchText(currentChapter?.title)
        if !title.isEmpty, chapters.indices.contains(anchor), classifier.isReadable(chapters[anchor]),
           normalizedBookMatchText(chapters[anchor].title) == title {
            return match(anchor, .indexMatch)
        }
        let readable = chapters.indices.filter { classifier.isReadable(chapters[$0]) }
        guard let first = readable.first else { return nil }
        let fallback = match(first, .fallbackFirstChapter, keepPage: false)
        guard let currentChapter else { return fallback }

        // detailUrl is the catalog shared by every row. Relative paths and
        // numeric IDs are also source-local, and query parameters may identify chapters.
        if let url = URL(string: currentChapter.url), url.host != nil, currentChapter.url != currentChapter.detailUrl {
            let matches = readable.filter { chapters[$0].url == currentChapter.url && chapters[$0].url != chapters[$0].detailUrl }
            if matches.count == 1 { return match(matches[0], .urlMatch) }
        }
        guard !title.isEmpty else { return fallback }
        func nearest(_ indices: [Int]) -> Int? {
            indices.min { abs($0 - anchor) < abs($1 - anchor) }
        }
        if let index = nearest(readable.filter { normalizedBookMatchText(chapters[$0].title) == title }) {
            return match(index, .titleMatch)
        }
        let main = chapterMainTitle(from: currentChapter.title)
        let number = chapterSerialNumber(from: currentChapter.title)
        if !main.isEmpty {
            let sameTitle = readable.filter { chapterMainTitle(from: chapters[$0].title) == main }
            if let index = nearest(sameTitle.filter { chapterSerialNumber(from: chapters[$0].title) == number }) {
                return match(index, .titleMatch)
            }
            if sameTitle.count == 1 { return match(sameTitle[0], .titleMatch) }
        }
        if let number {
            let sameNumber = readable.filter { chapterSerialNumber(from: chapters[$0].title) == number }
            if sameNumber.count == 1 {
                let other = chapterMainTitle(from: chapters[sameNumber[0]].title)
                if main.isEmpty || other.isEmpty || main.contains(other) || other.contains(main) {
                    return match(sameNumber[0], .titleMatch, keepPage: false)
                }
            }
        }
        return fallback
    }

    // MARK: - Helpers

    private func mergeDetail(
        _ resolved: BookDetailModel,
        currentDetail: BookDetailModel?,
        candidate: AlternativeSource
    ) -> BookDetailModel {
        BookDetailModel(
            sourceID: candidate.sourceID,
            sourceName: candidate.sourceName,
            title: resolved.title.isEmpty ? (currentDetail?.displayTitle ?? candidate.sourceName) : resolved.title,
            bookName: resolved.bookName ?? currentDetail?.bookName ?? currentDetail?.displayTitle,
            author: resolved.author ?? currentDetail?.author,
            cover: resolved.cover ?? currentDetail?.cover,
            desc: resolved.desc ?? currentDetail?.desc,
            category: resolved.category ?? currentDetail?.category,
            status: resolved.status ?? currentDetail?.status,
            lastChapterTitle: resolved.lastChapterTitle ?? currentDetail?.lastChapterTitle,
            updateTime: resolved.updateTime ?? currentDetail?.updateTime,
            chapterListUrl: resolved.chapterListUrl ?? resolved.url ?? candidate.detailUrl,
            url: resolved.url ?? candidate.detailUrl,
            infoHtml: resolved.infoHtml
        )
    }

    private static let latestChapterEnrichLimit = 6
    private static let latestChapterEnrichConcurrency = 3
    private static let latestChapterEnrichTimeout: TimeInterval = 3.5

    /// 搜索规则未提取最新章节时，有限并发地从详情页或缓存/网络目录补齐最新章节名。
    private func enrichMissingLatestChapterTitles(
        for candidates: [AlternativeSource],
        searchTitle: String,
        searchAuthor: String?,
        completedSources: Int,
        failedSources: Int,
        onProgress: @escaping @Sendable (CandidateSearchProgress) -> Void
    ) async -> [AlternativeSource] {
        let targetIndices = Array(
            candidates.indices
                .filter { candidates[$0].displayLastChapterTitle == nil }
                .prefix(Self.latestChapterEnrichLimit)
        )
        guard !targetIndices.isEmpty, !Task.isCancelled else { return candidates }

        var enriched = candidates
        await withTaskGroup(of: (Int, String)?.self) { group in
            var nextPos = 0
            var inFlight = 0
            while nextPos < targetIndices.count || inFlight > 0 {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                while nextPos < targetIndices.count,
                      inFlight < Self.latestChapterEnrichConcurrency,
                      !Task.isCancelled {
                    let index = targetIndices[nextPos]
                    nextPos += 1
                    inFlight += 1
                    let candidate = enriched[index]
                    group.addTask {
                        guard let title = await resolveLatestChapterTitle(
                            for: candidate,
                            searchTitle: searchTitle,
                            searchAuthor: searchAuthor
                        ) else { return nil }
                        return (index, title)
                    }
                }
                guard inFlight > 0, let resolved = await group.next() else { break }
                inFlight -= 1
                if let (index, title) = resolved,
                   enriched[index].displayLastChapterTitle == nil {
                    enriched[index] = enriched[index].withLastChapterTitle(title)
                    onProgress(CandidateSearchProgress(
                        candidates: enriched,
                        completedSources: completedSources,
                        failedSources: failedSources
                    ))
                }
            }
        }
        return enriched
    }

    private func resolveLatestChapterTitle(
        for candidate: AlternativeSource,
        searchTitle: String,
        searchAuthor: String?
    ) async -> String? {
        guard !Task.isCancelled else { return nil }
        let detailUseCase = fetchBookDetailUseCase
        let chapterListUseCase = fetchChapterListUseCase
        let seedTitle = trimmedNonEmptyString(candidate.bookName) ?? searchTitle
        let seedAuthor = trimmedNonEmptyString(candidate.author) ?? trimmedNonEmptyString(searchAuthor)
        let detailRequestBook = makeCandidateDetailBookContext(
            for: candidate,
            seedTitle: seedTitle,
            author: seedAuthor
        )
        do {
            return try await withSearchSourceTimeout(seconds: Self.latestChapterEnrichTimeout) {
                let (rawDetail, _) = try await detailUseCase.execute(
                    sourceID: candidate.sourceID,
                    detailURL: candidate.detailUrl,
                    book: detailRequestBook
                )
                if let title = rawDetail.lastChapterTitle?.nonEmptySingleLine {
                    return title
                }
                let targetDetail = mergeDetail(rawDetail, currentDetail: nil, candidate: candidate)
                let chapterListURL = preferredChapterListURL(for: targetDetail, fallback: candidate.detailUrl)
                guard !chapterListURL.isEmpty else { return nil }
                let effectiveDetailURL = trimmedNonEmptyString(targetDetail.url)
                    ?? trimmedNonEmptyString(candidate.detailUrl)
                    ?? candidate.detailUrl
                let targetBookID = "\(candidate.sourceID)::\(effectiveDetailURL)"
                let chapterRequestContext = makeCandidateTOCBookContext(
                    from: targetDetail,
                    url: chapterListURL,
                    bookID: targetBookID,
                    detailRequestUrl: chapterListURL == candidate.detailUrl ? candidate.detailRequestUrl : nil
                )
                let (chapters, _) = try await chapterListUseCase.execute(
                    sourceID: candidate.sourceID,
                    chapterListURL: chapterListURL,
                    forceRefresh: false,
                    refreshContext: nil,
                    bookContext: chapterRequestContext
                )
                let fallbackChapter = chapters.last(where: { !$0.isVolume && $0.title.nonEmptySingleLine != nil })
                    ?? chapters.last(where: { $0.title.nonEmptySingleLine != nil })
                return fallbackChapter?.title.nonEmptySingleLine
            }
        } catch {
            return nil
        }
    }

    private func makeCandidateDetailBookContext(
        for candidate: AlternativeSource,
        seedTitle: String,
        author: String?
    ) -> [String: String] {
        var book: [String: String] = [
            "bookUrl": candidate.detailUrl,
            "url": candidate.detailUrl,
            "name": seedTitle,
            "bookName": seedTitle,
            "title": seedTitle
        ]
        // 搜索结果的请求选项（如 {"type":"…"}）必须随详情请求一起带上，见 AlternativeSource.detailRequestUrl。
        if let requestURL = trimmedNonEmptyString(candidate.detailRequestUrl) {
            book["detailRequestUrl"] = requestURL
        }
        if let author = trimmedNonEmptyString(author) {
            book["author"] = author
        }
        return book
    }

    private func makeCandidateTOCBookContext(
        from detail: BookDetailModel,
        url: String,
        bookID: String,
        detailRequestUrl: String? = nil
    ) -> [String: String] {
        let title = detail.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var book = [
            "bookUrl": detail.url ?? detail.chapterListUrl ?? url,
            "tocUrl": url,
            "chapterListUrl": url,
            "bookName": title,
            "name": title,
            "title": title,
            "bookID": bookID
        ]
        // 目录地址就是搜索结果的详情地址时，同样要带上它的请求选项。
        if let requestURL = trimmedNonEmptyString(detailRequestUrl) {
            book["detailRequestUrl"] = requestURL
        }
        if let author = detail.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            book["author"] = author
        }
        if let cover = detail.cover?.trimmingCharacters(in: .whitespacesAndNewlines), !cover.isEmpty {
            book["coverUrl"] = cover
            book["cover"] = cover
        }
        // Strictly only pass candidate source's own infoHtml if returned by candidate detail
        if let infoHtml = detail.infoHtml?.trimmingCharacters(in: .whitespacesAndNewlines), !infoHtml.isEmpty {
            book["infoHtml"] = infoHtml
        }
        return book.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
