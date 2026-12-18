//
//  SourceLibraryViewModel.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Combine
import Foundation

struct SourceCheckBatchSummary: Equatable, Sendable {
    let totalCount: Int
    let passedCount: Int
    let failedCount: Int
    let disabledCount: Int
    /// Determinate failures only (excludes timeout/skipped/cancelled).
    let timeoutCount: Int
    let skippedCount: Int
    let cancelledCount: Int

    init(
        totalCount: Int,
        passedCount: Int,
        failedCount: Int,
        disabledCount: Int,
        timeoutCount: Int = 0,
        skippedCount: Int = 0,
        cancelledCount: Int = 0
    ) {
        self.totalCount = totalCount
        self.passedCount = passedCount
        self.failedCount = failedCount
        self.disabledCount = disabledCount
        self.timeoutCount = timeoutCount
        self.skippedCount = skippedCount
        self.cancelledCount = cancelledCount
    }

    var message: String {
        guard totalCount > 0 else {
            return "没有需要检测的书源"
        }

        let base: String
        if totalCount == 1 {
            base = failedCount == 0 ? "检测通过" : "检测失败"
        } else {
            var segments = ["检测完成 \(totalCount) 个书源", "通过 \(passedCount)", "失败 \(failedCount)"]
            if timeoutCount > 0 {
                segments.append("超时 \(timeoutCount)")
            }
            if skippedCount > 0 {
                segments.append("跳过 \(skippedCount)")
            }
            if cancelledCount > 0 {
                segments.append("取消 \(cancelledCount)")
            }
            base = segments.joined(separator: "，")
        }

        guard disabledCount > 0 else {
            return base
        }
        return "\(base)，已自动禁用 \(disabledCount) 个无效书源"
    }

    /// Builds a classified summary from finished results. Unfinished and
    /// unknown-outcome rows are never counted as failed.
    static func classified(
        totalCount: Int,
        results: [SourceCheckResult],
        disabledCount: Int
    ) -> SourceCheckBatchSummary {
        var passed = 0
        var failed = 0
        var timeout = 0
        var skipped = 0
        var cancelled = 0
        for result in results {
            switch result.outcome {
            case .success where result.failureGroup == nil:
                passed += 1
            case .fail where result.failureGroup == "校验超时":
                timeout += 1
            case .fail:
                failed += 1
            case .skipped:
                skipped += 1
            case .cancelled:
                cancelled += 1
            case .blocked, .success:
                failed += 1
            }
        }
        return SourceCheckBatchSummary(
            totalCount: totalCount,
            passedCount: passed,
            failedCount: failed,
            disabledCount: disabledCount,
            timeoutCount: timeout,
            skippedCount: skipped,
            cancelledCount: cancelled
        )
    }
}

struct SourceCheckProgress: Equatable, Sendable {
    let totalCount: Int
    let completedCount: Int
    let passedCount: Int
    let failedCount: Int
    let disabledCount: Int
    let currentSourceName: String?
    let status: SourceCheckJobStatus

    var isFinished: Bool { status == .done || status == .cancelled }

    var fraction: Double {
        guard totalCount > 0 else { return 0 }
        return min(1, max(0, Double(completedCount) / Double(totalCount)))
    }

    var message: String {
        guard totalCount > 0 else {
            return "没有需要检测的书源"
        }
        if status == .cancelled {
            return String(localized: "检测已取消，已处理 \(completedCount) 个书源，通过 \(passedCount)，失败 \(failedCount)，禁用 \(disabledCount)")
        }
        if status == .done {
            return "检测完成 \(completedCount) 个书源，通过 \(passedCount)，失败 \(failedCount)，禁用 \(disabledCount)"
        }
        let sourceName = currentSourceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix: String
        if let sourceName, !sourceName.isEmpty {
            suffix = "：\(sourceName)"
        } else {
            suffix = ""
        }
        return "后台检测 \(min(completedCount + 1, totalCount))/\(totalCount)\(suffix)"
    }
}

@MainActor
final class SourceLibraryViewModel: ObservableObject {
    @Published var importText = ""
    @Published private(set) var sources: [SourceSummary] = [] {
        didSet { sourcesRevision &+= 1 }
    }
    private(set) var sourcesRevision = 0
    private var enableWrites: [String: Task<Void, Error>] = [:]
    private var pendingEnabled: [String: (id: UUID, enabled: Bool)] = [:]
    @Published private(set) var importReport: SourceImportReport?
    @Published private(set) var importPreview: SourceImportPreview?
    @Published private(set) var importWarnings: [String] = []
    @Published private(set) var importProgress: String?
    @Published private(set) var subscriptionFeeds: [SourceSubscription] = []
    @Published private(set) var subscriptionProgress: String?
    var isUpdatingSubscriptions: Bool { subscriptionProgress != nil }
    private var feedReadRevision: UInt64 = 0
    private var bindingPreview: (address: String, members: [String: String], updates: [String: Date])?
    @Published private(set) var notice: AppNotice?
    @Published private(set) var errorMessage: String?
    @Published private(set) var isImporting = false
    @Published private(set) var replayReport: SourceWorkflowReplayReport?
    @Published private(set) var replayErrorMessage: String?
    @Published private(set) var isReplaying = false
    @Published private(set) var ruleTraceEvents: [SourceRuleDebugTraceEvent] = []
    @Published private(set) var ruleTraceReport: SourceWorkflowReplayReport?
    @Published private(set) var pausedRuleTraceEvent: SourceRuleDebugTraceEvent?
    @Published private(set) var isTracingRules = false
    @Published var replayKeyword = ""
    @Published var selectedSourceGroup: String?
    @Published private(set) var sourceCheckResults: [String: SourceCheckResult] = [:]
    @Published private(set) var isCheckingSources = false
    @Published private(set) var isCheckPaused = false
    @Published private(set) var sourceCheckProgress: SourceCheckProgress?
    @Published private(set) var resumableCheckLine: String?
    /// Single authority for check bottom UI. Views render one container from
    /// this; progress/results props below only feed its content.
    @Published private(set) var checkDisplay: SourceCheckDisplayState = .idle
    @Published var checkMode: SourceCheckMode = .quick
    /// 日常搜索里连续失败达到阈值的书源（见 `SourceSearchHealthStore`）。每次 `loadSources` 刷新。
    @Published private(set) var searchFailingAliases: Set<String> = []
    /// 搜索结果完全一样的书源分组（同一个站换了域名），见 `SourceMirrorStore`。
    @Published private(set) var mirrorAliasGroups: [[String]] = []
    /// When on, sources with a determinate failure verdict are disabled
    /// after a batch. Timeouts, logins, cancels and skips never qualify.
    /// Off by default: one flaky network must not nuke good sources.
    @Published var autoDisableOnFail = false {
        didSet {
            UserDefaults.standard.set(autoDisableOnFail, forKey: Self.autoDisableDefaultsKey)
        }
    }
    private(set) var isLoaded = false

    private let importSourcesUseCase: ImportSourcesUseCase
    private let sourceRepository: SQLiteSourceRepository
    private let logger: AppLogger
    private let fetchSourceBookWorldUseCase: FetchSourceBookWorldUseCase
    private let replaySourceWorkflowUseCase: ReplaySourceWorkflowUseCase
    private let discoverEntryResolver: DiscoverEntryResolver
    private let sourceCheckService: SourceCheckService
    private let checkCoordinator: SourceCheckCoordinator
    private let healthStore: SourceSearchHealthStore
    private let mirrorStore: SourceMirrorStore
    private var cancellables = Set<AnyCancellable>()
    private var pendingImportPayload: SourceBatchImport?
    private let subscriptionDownload: SourceBatchImport.Download
    // A cancelled request may outlive its sheet, e.g. while Files is coordinating a read.
    private var preparingID: UUID?
    var isCommittingImport: Bool { isImporting && preparingID == nil }
    private var activeRuleTraceRecorder: SourceRuleDebugTraceRecorder?

    init(
        importSourcesUseCase: ImportSourcesUseCase,
        sourceRepository: SQLiteSourceRepository,
        logger: AppLogger,
        fetchSourceBookWorldUseCase: FetchSourceBookWorldUseCase,
        replaySourceWorkflowUseCase: ReplaySourceWorkflowUseCase,
        discoverEntryResolver: DiscoverEntryResolver,
        sourceCheckService: SourceCheckService,
        checkCoordinator: SourceCheckCoordinator,
        healthStore: SourceSearchHealthStore = .shared,
        mirrorStore: SourceMirrorStore = .shared,
        subscriptionDownload: SourceBatchImport.Download? = nil
    ) {
        self.subscriptionDownload = subscriptionDownload ?? Self.downloadImport
        self.importSourcesUseCase = importSourcesUseCase
        self.sourceRepository = sourceRepository
        self.logger = logger
        self.fetchSourceBookWorldUseCase = fetchSourceBookWorldUseCase
        self.replaySourceWorkflowUseCase = replaySourceWorkflowUseCase
        self.discoverEntryResolver = discoverEntryResolver
        self.sourceCheckService = sourceCheckService
        self.checkCoordinator = checkCoordinator
        self.healthStore = healthStore
        self.mirrorStore = mirrorStore
        self.autoDisableOnFail = UserDefaults.standard.bool(forKey: Self.autoDisableDefaultsKey)
        checkCoordinator.$results
            .receive(on: DispatchQueue.main)
            .sink { [weak self] results in
                self?.sourceCheckResults.merge(results) { _, new in new }
            }
            .store(in: &cancellables)
        checkCoordinator.$progress
            .receive(on: DispatchQueue.main)
            .assign(to: &$sourceCheckProgress)
        checkCoordinator.$activeJob
            .receive(on: DispatchQueue.main)
            .map { $0?.status == .running || $0?.status == .paused }
            .assign(to: &$isCheckingSources)
        checkCoordinator.$isPaused
            .receive(on: DispatchQueue.main)
            .assign(to: &$isCheckPaused)
        checkCoordinator.$display
            .receive(on: DispatchQueue.main)
            .assign(to: &$checkDisplay)
        Publishers.CombineLatest(checkCoordinator.$resumableJob, checkCoordinator.$resumablePendingCount)
            .receive(on: DispatchQueue.main)
            .map { job, pending -> String? in
                guard let job, pending > 0 else { return nil }
                let date = Self.resumableDateFormatter.string(from: job.createdAt)
                return "上次检测未完成（剩余 \(pending) 个，\(date)开始），可继续"
            }
            .assign(to: &$resumableCheckLine)
    }

    private static let resumableDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "M月d日 HH:mm"
        return formatter
    }()

    private static let autoDisableDefaultsKey = "sourcecheck.autoDisableOnFail"

    func loadSources() async {
        do {
            let loadedSources = try await sourceRepository.fetchSummaries().map { source in
                guard let pending = pendingEnabled[source.alias] else { return source }
                return Self.source(source, enabled: pending.enabled)
            }
            if sources != loadedSources {
                sources = loadedSources
            }
            let failing = healthStore.flaggedAliases().intersection(loadedSources.map(\.alias))
            if searchFailingAliases != failing {
                searchFailingAliases = failing
            }
            let mirrors = mirrorStore.groups(among: loadedSources.map(\.alias))
            if mirrorAliasGroups != mirrors {
                mirrorAliasGroups = mirrors
            }
            if !isLoaded {
                isLoaded = true
            }
            if let selectedSourceGroup, !sourceGroups.contains(selectedSourceGroup) {
                self.selectedSourceGroup = nil
            }
            if errorMessage?.hasPrefix("书源读取失败：") == true {
                errorMessage = nil
                notice = nil
            }
            await checkCoordinator.refreshResumable()
            await reloadSubscriptions()
        } catch {
            if !sources.isEmpty {
                sources = []
            }
            isLoaded = true
            let message = "书源读取失败：\(error.localizedDescription)"
            presentFailure(message)
        }
    }

    var sourceGroups: [String] {
        Array(Set(sources.flatMap { Self.sourceGroupNames($0.group) }))
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var filteredSources: [SourceSummary] {
        guard let selectedSourceGroup else {
            return sources
        }
        return sources.filter {
            Self.sourceGroupNames($0.group).contains(selectedSourceGroup)
        }
    }

    func sourceGroupNames(for source: SourceSummary) -> [String] {
        Self.sourceGroupNames(source.group)
    }

    /// Resolve immediately before an action so a summary can never be saved as a rule.
    func loadSource(_ summary: SourceSummary) async -> StoredSource? {
        do {
            guard let source = try await sourceRepository.fetchSource(alias: summary.alias) else {
                throw ReaderError.storageFailure("书源已删除：\(summary.name)")
            }
            return source
        } catch {
            presentFailure("书源读取失败：\(error.localizedDescription)")
            return nil
        }
    }

    func loadSourcesForAction(_ summaries: [SourceSummary]) async throws -> [StoredSource] {
        var result: [StoredSource] = []
        for summary in summaries {
            try Task.checkCancellation()
            guard let source = try await sourceRepository.fetchSource(alias: summary.alias) else {
                throw ReaderError.storageFailure("书源已删除：\(summary.name)")
            }
            result.append(source)
        }
        return result
    }

    @discardableResult
    func checkSource(_ source: SourceSummary, autoDisableInvalid: Bool = false) async -> SourceCheckBatchSummary {
        await checkSources([source], autoDisableInvalid: autoDisableInvalid)
    }

    @discardableResult
    func checkSources(_ summaries: [SourceSummary], autoDisableInvalid: Bool = false) async -> SourceCheckBatchSummary {
        do {
            return await checkSources(try await loadSourcesForAction(summaries), autoDisableInvalid: autoDisableInvalid)
        } catch {
            presentFailure("书源读取失败：\(error.localizedDescription)")
            return SourceCheckBatchSummary(totalCount: 0, passedCount: 0, failedCount: 0, disabledCount: 0)
        }
    }

    func deleteSource(_ source: StoredSource) async { await deleteSource(SourceSummary(source)) }
    func deleteSources(_ sources: [StoredSource]) async { await deleteSources(sources.map(SourceSummary.init)) }
    func setSourcesEnabled(_ sources: [StoredSource], enabled: Bool) async {
        await setSourcesEnabled(sources.map(SourceSummary.init), enabled: enabled)
    }

    @discardableResult
    func checkSource(_ source: StoredSource, autoDisableInvalid: Bool = false) async -> SourceCheckBatchSummary {
        await checkSources([source], autoDisableInvalid: autoDisableInvalid)
    }

    func checkFilteredSources() async {
        let targets = filteredSources
        guard !targets.isEmpty else { return }
        await checkSources(targets)
    }

    @discardableResult
    func checkSources(_ targets: [StoredSource], autoDisableInvalid: Bool = false) async -> SourceCheckBatchSummary {
        guard !targets.isEmpty else {
            return SourceCheckBatchSummary(totalCount: 0, passedCount: 0, failedCount: 0, disabledCount: 0)
        }
        // The coordinator owns the run: concurrent callers share the active
        // job, leaving the page never cancels it, returning re-subscribes.
        // The job runs in the VM-selected mode (quick by default). Verdicts
        // that qualify disable their source immediately inside the run, so
        // cancelling or killing the app cannot lose them.
        let jobID = await checkCoordinator.startJob(
            targets: targets,
            mode: checkMode,
            autoDisable: autoDisableInvalid || autoDisableOnFail
        )
        syncCheckMirror()
        await checkCoordinator.waitForCompletion(jobID: jobID)
        syncCheckMirror()
        await loadSources()
        let scoped = targets.compactMap { sourceCheckResults[$0.alias] }
        let summary = SourceCheckBatchSummary.classified(
            totalCount: targets.count,
            results: scoped,
            disabledCount: checkCoordinator.summary().disabledCount
        )
        logger.log(
            "source health summary total=\(summary.totalCount) passed=\(summary.passedCount) failed=\(summary.failedCount) disabled=\(summary.disabledCount)",
            category: "source"
        )
        return summary
    }

    /// Dismisses the current terminal check card. Never affects a running job.
    func dismissCheckDisplay() {
        checkCoordinator.dismissDisplay()
    }

    func pauseCheck() {
        logger.log("source check pause tapped", category: "source")
        checkCoordinator.pause()
    }

    func resumeCheck() {
        logger.log("source check resume tapped", category: "source")
        checkCoordinator.resume()
    }

    func cancelCheck() {
        logger.log("source check cancel tapped", category: "source")
        checkCoordinator.cancel()
    }

    /// Continues the last unfinished job, if any. Finished sources are kept.
    func resumePendingCheck() async {
        await checkCoordinator.refreshResumable()
        guard let job = checkCoordinator.resumableJob,
              let id = UUID(uuidString: job.jobID) else {
            // Stale resumable card with nothing behind it: dismiss the card
            // first so the warning toast is the only bottom UI, never a pair
            // of contradictory banners ("resume 53 left" + "nothing to resume").
            checkCoordinator.dismissDisplay()
            syncCheckMirror()
            presentWarning("没有可继续的检测任务")
            return
        }
        logger.log("source check resume-last tapped id=\(job.jobID)", category: "source")
        let resumed = await checkCoordinator.resumeJob(id: id)
        guard resumed else {
            checkCoordinator.dismissDisplay()
            syncCheckMirror()
            presentWarning("没有可继续的检测任务")
            return
        }
        syncCheckMirror()
        await checkCoordinator.waitForCompletion(jobID: id)
        syncCheckMirror()
        await loadSources()
    }

    func resultsForFinishedCheck(jobID: String?) -> [String: SourceCheckResult] {
        guard let jobID, !checkCoordinator.isJobActive else { return [:] }
        switch checkCoordinator.display {
        case .completed, .cancelled:
            return checkCoordinator.display.jobID == jobID ? checkCoordinator.results : [:]
        default:
            return [:]
        }
    }

    private func syncCheckMirror() {
        for (alias, result) in checkCoordinator.results {
            sourceCheckResults[alias] = result
        }
        sourceCheckProgress = checkCoordinator.progress
        isCheckingSources = checkCoordinator.isJobActive
        isCheckPaused = checkCoordinator.isPaused
    }

    func deleteSource(_ source: SourceSummary) async {
        await deleteSources([source])
    }

    func deleteSources(_ targets: [SourceSummary]) async {
        guard !targets.isEmpty else { return }
        // 先从界面上拿掉：删除落库在后台一个事务里完成，列表不必等它。
        let removedAliases = Set(targets.map(\.alias))
        let removedIDs = Set(targets.map(\.id))
        sources.removeAll { removedIDs.contains($0.id) || removedAliases.contains($0.alias) }
        for alias in removedAliases { sourceCheckResults[alias] = nil }
        healthStore.reset(aliases: removedAliases)
        searchFailingAliases.subtract(removedAliases)
        mirrorStore.reset(aliases: removedAliases)
        mirrorAliasGroups = mirrorAliasGroups
            .map { $0.filter { !removedAliases.contains($0) } }
            .filter { $0.count >= 2 }
        do {
            try await sourceRepository.deleteSources(targets.map(\.alias))
            await reloadSubscriptions()
            presentSuccess(targets.count == 1
                ? "已删除书源：\(targets[0].name)"
                : "已删除 \(targets.count) 个书源")
            logger.log(
                "delete sources ok: count=\(targets.count) aliases=\(targets.map(\.alias).joined(separator: ","))",
                category: .source
            )
            if let group = selectedSourceGroup, !sourceGroups.contains(group) {
                selectedSourceGroup = nil
            }
            Task { await checkCoordinator.refreshResumable() }
        } catch {
            logger.log("delete sources failed: \(error.localizedDescription)", category: "source")
            presentFailure("删除书源失败：\(error.localizedDescription)")
            // 乐观更新失败：以数据库为准恢复列表。
            await loadSources()
        }
    }

    /// Explicit enable/disable flip (row menu, re-enabling auto-disabled
    /// sources). Goes through the dedicated column writer so a later group
    /// upsert can never silently revert it.
    func setSourcesEnabled(_ targets: [SourceSummary], enabled: Bool) async {
        guard !targets.isEmpty else { return }
        var writes: [(String, UUID, Task<Void, Error>)] = []
        let aliases = Set(targets.map(\.alias))
        for source in targets {
            let id = UUID()
            let previous = enableWrites[source.alias]
            let repository = sourceRepository
            let task = Task {
                _ = try? await previous?.value
                try await repository.setSourceEnabled(source.alias, enabled: enabled)
            }
            pendingEnabled[source.alias] = (id, enabled)
            enableWrites[source.alias] = task
            writes.append((source.alias, id, task))
        }
        // Preserve the source buffer until this single assignment, rather than
        // copying its large values once for every enabled row.
        sources = sources.map { aliases.contains($0.alias) ? Self.source($0, enabled: enabled) : $0 }
        var failed = false
        for (alias, id, task) in writes {
            do { try await task.value }
            catch {
                if pendingEnabled[alias]?.id == id { failed = true }
            }
            if pendingEnabled[alias]?.id == id {
                pendingEnabled[alias] = nil
                enableWrites[alias] = nil
            }
        }
        if failed {
            logger.log("set sources enabled failed: enabled=\(enabled) count=\(targets.count)", category: "source")
            await loadSources()
            presentFailure("更新书源启用状态失败，已恢复数据库中的状态。")
        } else {
            if enabled {
                // 用户手动重新启用 = 想再给它一次机会，旧的失败记录不该继续挂着。
                // 成功时这里不重新读库，所以标记也要当场摘掉。
                healthStore.reset(aliases: Array(aliases))
                searchFailingAliases.subtract(aliases)
            }
            logger.log("set sources enabled ok: enabled=\(enabled) count=\(targets.count)", category: "source")
        }
    }

    private static func source(_ source: SourceSummary, enabled: Bool) -> SourceSummary {
        var updated = source
        updated.isEnabled = enabled
        return updated
    }

    /// 启用中、且日常搜索连续失败达到阈值的书源。
    var enabledSearchFailingSources: [SourceSummary] {
        sources.filter { $0.isEnabled && searchFailingAliases.contains($0.alias) }
    }

    /// 结果相同的每组里多出来的启用源：每组留一个，其余的列在这里。
    /// 留哪个：权重高的优先，其次是没被标「搜索屡次失败」的，再按名字。组里只剩一个启用的就不算。
    var redundantMirrorSources: [SourceSummary] {
        let byAlias = Dictionary(sources.map { ($0.alias, $0) }, uniquingKeysWith: { first, _ in first })
        return mirrorAliasGroups.flatMap { group -> [SourceSummary] in
            let enabled = group.compactMap { byAlias[$0] }.filter(\.isEnabled)
            guard enabled.count >= 2 else { return [] }
            let ranked = enabled.sorted { lhs, rhs in
                if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
                let lhsFailing = searchFailingAliases.contains(lhs.alias)
                if lhsFailing != searchFailingAliases.contains(rhs.alias) { return !lhsFailing }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
            return Array(ranked.dropFirst())
        }
    }

    /// 有多余启用源的组数。
    var redundantMirrorGroupCount: Int {
        let redundant = Set(redundantMirrorSources.map(\.alias))
        return mirrorAliasGroups.filter { $0.contains(where: redundant.contains) }.count
    }

    /// 站点管理「整理重复站点」：每组只留一个启用。只是禁用，用户可随时在「禁用」里重新启用。
    func disableRedundantMirrorSources() async {
        let targets = redundantMirrorSources
        guard !targets.isEmpty else { return }
        do {
            for source in targets {
                try await sourceRepository.setSourceEnabled(source.alias, enabled: false)
            }
            logger.log(
                "disable redundant mirror sources ok: count=\(targets.count) aliases=\(targets.map(\.alias).joined(separator: ","))",
                category: .source
            )
            await loadSources()
            presentSuccess("已禁用 \(targets.count) 个重复站点，每组保留了一个")
        } catch {
            logger.log("disable redundant mirror sources failed: \(error.localizedDescription)", category: "source")
            presentFailure("禁用书源失败：\(error.localizedDescription)")
            await loadSources()
        }
    }

    /// 站点管理「禁用搜索屡次失败的站点」。只动启用中的，记录保留——用户若再启用会清零。
    func disableSearchFailingSources() async {
        let targets = enabledSearchFailingSources
        guard !targets.isEmpty else { return }
        do {
            for source in targets {
                try await sourceRepository.setSourceEnabled(source.alias, enabled: false)
            }
            logger.log(
                "disable search-failing sources ok: count=\(targets.count) aliases=\(targets.map(\.alias).joined(separator: ","))",
                category: .source
            )
            await loadSources()
            presentSuccess("已禁用 \(targets.count) 个搜索屡次失败的书源")
        } catch {
            logger.log("disable search-failing sources failed: \(error.localizedDescription)", category: "source")
            presentFailure("禁用书源失败：\(error.localizedDescription)")
            await loadSources()
        }
    }

    /// 判断重新读出来的书源和当前的是否一样，一样就不发布、不重绘。
    /// `StoredSource.==` 只比 alias、时间戳、启用状态与 rawJSON 字节（见那里的说明），86 个源在 SE 上约 10 毫秒。
    nonisolated static func hasSameStoredRows(_ lhs: [StoredSource], _ rhs: [StoredSource]) -> Bool {
        lhs == rhs
    }

    private static func sourceGroupNames(_ raw: String?) -> [String] {
        let separators = CharacterSet(charactersIn: ",，;；|")
        return (raw ?? "")
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    func importCurrentText() async {
        guard !isImporting, !isUpdatingSubscriptions else { return }
        clearFeedback()
        let trimmed = importText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            presentFailure("请先粘贴 JSON 或 JS 书源。")
            return
        }
        isImporting = true
        defer { isImporting = false }

        do {
            importReport = try await importSourcesUseCase.execute(rawJSON: trimmed)
            importText = ""
            presentImportReport(importReport)
            await loadSources()
        } catch {
            logger.log("import failed: \(error.localizedDescription)", category: "source")
            presentFailure(error.localizedDescription)
        }
    }

    func reportUnreadableSharedFiles(_ count: Int) {
        let message = "\(count) 个共享文件无法读取。请先存到“我的 iPhone”，再从书源管理选择文件。"
        if importPreview == nil { presentFailure(message) } else { importWarnings.append(message) }
    }

    func previewFileImport(at urls: [URL]) async {
        guard !urls.isEmpty else { return }
        await prepareBatch { progress in
            try await SourceBatchImport.prepare(files: urls, using: importSourcesUseCase, readFile: { url in
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                return try await Self.loadImportData(from: url)
            }, progress: progress)
        }
    }

    func importFile(at url: URL) async {
        guard !isImporting, !isUpdatingSubscriptions else { return }
        clearFeedback()
        isImporting = true
        defer { isImporting = false }

        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let data = try await Self.loadImportData(from: url)
            importReport = try await importSourcesUseCase.execute(rawData: data, fileExtension: url.pathExtension)
            presentImportReport(importReport)
            await loadSources()
        } catch {
            logger.log("file import failed: \(error.localizedDescription)", category: "source")
            presentFailure(presentableImportError(error))
        }
    }

    func importFromURL(_ urlString: String, scanned: Set<String> = [], subscribeAll: Bool = false) async {
        await importFromURL(urlString, scanned: scanned, subscribeAll: subscribeAll, download: subscriptionDownload)
    }

    private static let downloadImport: SourceBatchImport.Download = { url in
        #if DEBUG && targetEnvironment(simulator)
        let args = ProcessInfo.processInfo.arguments
            if args.contains("-ui-testing"), args.contains("-ui-test-source-feeds"),
               url.scheme == "https", url.host == "feed.invalid", ["/one", "/two", "/mixed", "/five", "/eight"].contains(url.path),
               let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
            if url.path == "/mixed" {
                let rows: [[String: Any]] = [
                    ["bookSourceName": "甲样例", "bookSourceUrl": "https://books.invalid/a", "enabled": true],
                    ["bookSourceName": "乙样例", "bookSourceUrl": "https://books.invalid/b", "enabled": false]
                ]
                return (try JSONSerialization.data(withJSONObject: rows), response)
            }
            if url.path == "/five" || url.path == "/eight" {
                let keys = ["a", "b", "c", "d", "e"]
                let baseNames = ["旧甲书源", "旧乙书源", "旧丙书源", "旧丁书源", "旧戊书源"]
                let base = zip(baseNames, keys).map { name, key in
                    ["bookSourceName": name, "bookSourceUrl": "https://books.invalid/\(key)"]
                }
                let rows: [[String: String]]
                if url.path == "/five" {
                    rows = base
                } else {
                    let updated = ["bookSourceName": "新版甲书源", "bookSourceUrl": "https://books.invalid/a"]
                    let unchanged = Array(base.dropFirst())
                    let additions = zip(["新增己书源", "新增庚书源", "新增辛书源"], ["f", "g", "h"]).map { name, key in
                        ["bookSourceName": name, "bookSourceUrl": "https://books.invalid/\(key)"]
                    }
                    rows = [updated] + unchanged + additions
                }
                return (try JSONSerialization.data(withJSONObject: rows), response)
            }
            let prefix = url.path == "/two" ? "新版" : "订阅"
            let rows = [["bookSourceName": prefix + "甲", "bookSourceUrl": "https://books.invalid/a"],
                        ["bookSourceName": prefix + "乙", "bookSourceUrl": "https://books.invalid/b"]]
            return (try JSONSerialization.data(withJSONObject: rows), response)
        }
        if ProcessInfo.processInfo.arguments.contains("-ui-test-external-source-queue"), url.host == "queue-fail.invalid" {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            throw URLError(.cannotConnectToHost)
        }
        if ProcessInfo.processInfo.arguments.contains("-ui-test-slow-source") {
            if url.host == "slow.invalid" {
                try await Task.sleep(nanoseconds: 60_000_000_000)
                throw URLError(.timedOut)
            }
            if url.host == "preview.invalid", let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) {
                let rows = (0..<256).map { ["bookSourceName": "测试源\($0)", "bookSourceUrl": "\(url.absoluteString)/\($0)"] }
                return (try JSONSerialization.data(withJSONObject: rows), response)
            }
        }
        #endif
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        return try await URLSession.shared.data(for: request)
    }

    func importFromURL(_ urlString: String, scanned: Set<String> = [], subscribeAll: Bool = false,
                       download: SourceBatchImport.Download) async {
        await prepareBatch { progress in
            try await SourceBatchImport.prepare(urlString, using: importSourcesUseCase, scanned: scanned,
                                                subscribeAll: subscribeAll, download: download, progress: progress)
        }
    }

    func subscriptions() async throws -> [SourceSubscription] {
        try await sourceRepository.database.sourceSubscriptions()
    }

    // MARK: - 更新历史与单源回退

    func sourceUpdateHistory(alias: String,
                             limit: Int = SourceUpdateHistoryPolicy.limitPerSource) async throws -> [SourceUpdateHistoryEntry] {
        try await sourceRepository.sourceUpdateHistory(alias: alias, limit: limit)
    }

    /// 一次只能回退一个历史条目；条目本身绑定 source_id，不会把整组订阅一起回退。
    func rollbackSourceUpdate(_ entry: SourceUpdateHistoryEntry) async throws -> String {
        try Task.checkCancellation()
        guard !isUpdatingSubscriptions, !isImporting, importPreview == nil else {
            throw ReaderError.storageFailure("有其他导入或订阅操作正在进行，请稍后重试。")
        }
        subscriptionProgress = "正在回退书源规则…"
        defer { subscriptionProgress = nil }
        do {
            let result = try await sourceRepository.rollbackSourceUpdate(historyID: entry.id)
            await loadSources()
            await reloadSubscriptions()
            return result.message
        } catch {
            await reloadSubscriptions()
            throw error
        }
    }

    // MARK: - Subscription maintenance (never occupies the shared import preview)

    func reloadSubscriptions() async {
        feedReadRevision &+= 1
        let revision = feedReadRevision
        do {
            let values = try await subscriptions()
            guard revision == feedReadRevision else { return }
            subscriptionFeeds = values
        } catch {
            if revision == feedReadRevision { presentFailure("无法读取书源订阅，请稍后重试。") }
        }
    }

    private func startSubscriptionOperation(_ title: String) throws {
        try Task.checkCancellation()
        guard !isUpdatingSubscriptions, !isImporting, importPreview == nil else {
            throw ReaderError.storageFailure("有其他导入或订阅操作正在进行，请稍后重试。")
        }
        subscriptionProgress = title
    }

    func renameSubscription(_ feed: SourceSubscription, name: String?) async throws {
        try await changeSubscription("正在保存订阅名称…") {
            try await sourceRepository.database.renameSourceSubscription(feed, name: name)
        }
    }

    func setSubscriptionEnabled(_ feed: SourceSubscription, enabled: Bool) async {
        do {
            try await changeSubscription("正在保存订阅设置…") {
                try await sourceRepository.database.setSourceSubscriptionEnabled(feed, enabled: enabled)
            }
        } catch is CancellationError {
            return
        } catch {
            presentFailure(error.localizedDescription)
        }
    }

    func unsubscribe(_ feed: SourceSubscription) async throws {
        try await changeSubscription("正在取消订阅…") {
            try await sourceRepository.database.removeSourceSubscription(feed)
        }
    }

    func detachSubscription(_ feed: SourceSubscription, alias: String) async throws {
        try await changeSubscription("正在解除更新关联…") {
            try await sourceRepository.database.removeSourceBinding(feed, alias: alias)
        }
    }

    private func changeSubscription(_ title: String, operation: () async throws -> Void) async throws {
        try startSubscriptionOperation(title)
        defer { subscriptionProgress = nil }
        do { try await operation() }
        catch {
            await reloadSubscriptions()
            throw ReaderError.storageFailure("无法修改订阅，原关联已保留。请刷新后重试。")
        }
        await reloadSubscriptions()
    }

    func previewSubscriptionBinding(address: String, aliases: Set<String>) async throws -> [String: String] {
        try startSubscriptionOperation("正在检查更新地址…")
        defer { subscriptionProgress = nil }
        bindingPreview = nil
        guard let address = SourceSubscription.address(for: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              !aliases.isEmpty else { throw ReaderError.invalidSource("请指定书源并输入有效的更新地址。") }
        let local: [SourceSummary]
        do { local = try await sourceRepository.fetchSummaries() }
        catch { throw ReaderError.storageFailure("无法读取本地书源，请刷新后重试。") }
        let targets = Dictionary(local.filter { aliases.contains($0.alias) }.map { ($0.alias, $0) }, uniquingKeysWith: { first, _ in first })
        guard targets.count == aliases.count else { throw ReaderError.invalidSource("书源已变更，请重新选择。") }
        let batch = try await SourceBatchImport.prepare(address, using: importSourcesUseCase,
                                                        download: subscriptionDownload, progress: { _ in })
        try Task.checkCancellation()
        let members = try batch.matchingBindings(for: targets)
        bindingPreview = (address, members, targets.mapValues(\.updatedAt))
        return members
    }

    func bindSubscription(_ old: SourceSubscription?, address: String, members: [String: String]) async throws {
        guard let pending = bindingPreview, pending.members == members,
              pending.address == SourceSubscription.address(for: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              old == nil || old?.members == members else {
            throw ReaderError.invalidSource("更新地址或目标书源已改变，请重新检查后再保存。")
        }
        try await changeSubscription("正在保存更新地址…") {
            bindingPreview = nil
            try await sourceRepository.database.rebindSourceSubscription(old, to: pending.address,
                                                                          members: members, expectedUpdates: pending.updates)
        }
    }

    private func currentSubscription(_ selection: SourceSubscription) async throws -> SourceSubscription {
        let feeds: [SourceSubscription]
        do { feeds = try await subscriptions() }
        catch { throw ReaderError.storageFailure("无法读取订阅，请刷新后重试。") }
        if let latest = feeds.first(where: { $0.id == selection.id && $0.feedID == selection.feedID && $0.address == selection.address }) {
            if latest.members == selection.members { return latest }
            if selection.members.count == 1, let alias = selection.members.keys.first,
               let target = latest.scoped(to: alias), target.members == selection.members { return target }
        }
        throw ReaderError.invalidSource("订阅已变更，请重新选择。")
    }

    /// Keep the original DB snapshot in the document through confirmation. A later
    /// request cannot broaden the selection or apply a stale download to a new owner.
    private func inspectSubscription(_ feed: SourceSubscription) async throws -> SourceBatchImport {
        let batch = try await SourceBatchImport.prepareUpdate(feed, using: importSourcesUseCase,
                                                              download: subscriptionDownload, progress: { _ in })
        try Task.checkCancellation()
        guard !batch.preview.items.isEmpty, batch.isUpdate(for: feed) else {
            try? await sourceRepository.database.recordSubscriptionCheck(feed, available: nil, updated: false,
                                                                         error: batch.subscriptionFailure)
            throw ReaderError.invalidSource(batch.subscriptionFailure)
        }
        return batch
    }

    private func finishCheck(_ batch: SourceBatchImport, feed: SourceSubscription,
                             result: SourceBatchImport.UpdateSummary? = nil) async throws {
        let failed = result?.failed ?? (feed.members.count - batch.preview.items.count)
        let reason = failed > 0 ? "\(failed) 个书源缺失、重复或无法更新，已保留本地规则。" : nil
        let available: Int? = result == nil ? batch.preview.updateCount : (failed > 0 ? nil : 0)
        do {
            try await sourceRepository.database.recordSubscriptionCheck(feed, available: available,
                                                                        updated: (result?.updated ?? 0) > 0, error: reason)
        } catch { throw ReaderError.storageFailure("无法保存订阅状态，请刷新后重新检查。") }
    }

    func checkSubscription(_ feed: SourceSubscription) async throws -> SourceBatchImport {
        try startSubscriptionOperation("正在检查订阅…")
        defer { subscriptionProgress = nil }
        do {
            let current = try await currentSubscription(feed)
            let batch = try await inspectSubscription(current)
            try await finishCheck(batch, feed: current)
            await reloadSubscriptions()
            return batch
        } catch {
            await reloadSubscriptions()
            throw error
        }
    }

    /// Read the subscription document once and compare every row with the local
    /// library. `.new` rows are not members yet; `.update` rows are members whose
    /// rules changed. Nothing is written and no shared preview is published.
    func inspectSubscriptionSnapshot(_ feed: SourceSubscription) async throws -> SourceBatchImport {
        guard let address = SourceSubscription.address(for: feed.address) else {
            throw ReaderError.invalidSource("订阅地址无效，请更换更新地址。")
        }
        return try await SourceBatchImport.prepare(address, using: importSourcesUseCase,
                                                   subscribeAll: true, download: subscriptionDownload,
                                                   progress: { _ in })
    }

    /// Manual check from the flat subscription row. A changed or extended file
    /// opens the standard selection preview; new members never appear silently.
    func checkSubscriptionInPlace(_ feed: SourceSubscription) async {
        guard !Task.isCancelled, !isUpdatingSubscriptions, !isImporting, importPreview == nil else { return }
        clearFeedback()
        if feed.isMemberScoped {
            // A single source only refreshes its own rules. Expanding it to the
            // whole file would label every sibling as a new source.
            do {
                let batch = try await checkSubscription(feed)
                guard !Task.isCancelled else { return }
                if batch.preview.updateCount > 0 {
                    presentSuccess("发现 \(batch.preview.updateCount) 个规则更新，请从订阅行左滑进入预览。")
                } else {
                    presentSuccess("该更新来源已是最新版本。")
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                presentFailure((error as? ReaderError)?.errorDescription ?? "检查订阅失败，请检查链接和网络后重试。")
            }
            return
        }
        do {
            try startSubscriptionOperation("正在检查订阅…")
            let current: SourceSubscription
            let batch: SourceBatchImport
            do {
                current = try await currentSubscription(feed)
                batch = try await inspectSubscriptionSnapshot(current)
            } catch {
                subscriptionProgress = nil
                await reloadSubscriptions()
                throw error
            }
            subscriptionProgress = nil
            guard !Task.isCancelled else { return }
            let additions = batch.preview.items.filter { $0.status == .new && current.members[$0.alias] == nil }.count
            let updates = batch.preview.items.filter { current.members[$0.alias] != nil && $0.status == .update }.count
            if additions > 0 || updates > 0 {
                try await publishSubscriptionReview(batch, feed: current, additions: additions, updates: updates)
                return
            }
            let missing = max(0, current.members.count - batch.preview.items.filter { current.members[$0.alias] != nil }.count)
            try? await sourceRepository.database.recordSubscriptionCheck(current, available: 0, updated: false, error: nil)
            await reloadSubscriptions()
            if missing > 0 {
                presentWarning("\(missing) 个已关联书源未唯一匹配，已保留原规则。")
            } else {
                presentSuccess("该订阅已是最新版本。")
            }
        } catch is CancellationError {
            subscriptionProgress = nil
            return
        } catch {
            subscriptionProgress = nil
            guard !Task.isCancelled else { return }
            presentFailure((error as? ReaderError)?.errorDescription ?? "检查订阅失败，请检查链接和网络后重试。")
        }
    }

    /// Publish a reviewed snapshot into the shared selection sheet. The caller
    /// has already cleared `subscriptionProgress`; commit stays explicit.
    private func publishSubscriptionReview(_ batch: SourceBatchImport, feed: SourceSubscription,
                                           additions: Int, updates: Int) async throws {
        guard !isImporting, importPreview == nil else {
            throw ReaderError.storageFailure("有其他导入操作正在进行，请稍后重试。")
        }
        guard !batch.preview.items.isEmpty else {
            throw ReaderError.invalidSource(batch.subscriptionFailure)
        }
        clearFeedback()
        importWarnings = batch.warnings
        importProgress = nil
        importReport = nil
        pendingImportPayload = batch
        importPreview = batch.preview
        try? await sourceRepository.database.recordSubscriptionCheck(feed, available: additions + updates,
                                                                     updated: false, error: nil)
        await reloadSubscriptions()
        let parts = [additions > 0 ? "\(additions) 个新书源" : nil,
                     updates > 0 ? "\(updates) 个规则更新" : nil].compactMap { $0 }
        presentSuccess("发现 " + parts.joined(separator: "、") + "，请在预览中确认。")
    }

    private func applyCheckedSubscription(_ batch: SourceBatchImport, feed: SourceSubscription) async throws -> SourceBatchImport.UpdateSummary {
        let result: SourceBatchImport.UpdateSummary
        do { result = try await batch.applyUpdate(for: feed, using: importSourcesUseCase) }
        catch is CancellationError { throw CancellationError() }
        catch {
            let message = "订阅更新失败，请重新检查。"
            try? await sourceRepository.database.recordSubscriptionCheck(feed, available: nil, updated: false, error: message)
            throw ReaderError.storageFailure(message)
        }
        try await finishCheck(batch, feed: feed, result: result)
        return result
    }

    func applySubscriptionUpdate(_ batch: SourceBatchImport, feed: SourceSubscription) async throws -> String {
        try startSubscriptionOperation("正在更新书源…")
        defer { subscriptionProgress = nil }
        guard batch.isUpdate(for: feed), let original = batch.checkedSubscription else {
            throw ReaderError.invalidSource("订阅范围已变化，请重新检查。")
        }
        do {
            let result = try await applyCheckedSubscription(batch, feed: original)
            if result.updated > 0 { await loadSources() } else { await reloadSubscriptions() }
            if result.updated == 0, result.failed > 0 { throw ReaderError.storageFailure("未能更新书源，原规则已保留。请重新检查。") }
            return result.message
        } catch {
            await reloadSubscriptions()
            throw error
        }
    }

    func checkAllSubscriptions() async { await processAllSubscriptions(apply: false) }
    func updateAllSubscriptions() async { await processAllSubscriptions(apply: true) }

    private func processAllSubscriptions(apply: Bool) async {
        let title = apply ? "正在更新订阅" : "正在检查订阅"
        do { try startSubscriptionOperation(title) } catch { return }
        defer { subscriptionProgress = nil }
        clearFeedback()
        let all: [SourceSubscription]
        do { all = try await subscriptions() }
        catch { presentFailure("无法读取书源订阅，请稍后重试。"); return }
        guard !all.isEmpty else { presentWarning("还没有书源订阅，请先添加更新地址。"); return }
        let feeds = all.filter(\.isEnabled)
        guard !feeds.isEmpty else {
            await reloadSubscriptions()
            presentWarning("全部订阅均已关闭，请先开启要参与批量检查和更新的订阅。")
            return
        }
        var summary = SourceBatchImport.UpdateSummary()
        // Keep at most one reviewed snapshot: a single changed feed can open its
        // selection preview directly; several changed feeds stay a toast so the
        // user reviews each row consciously instead of an unexpected queue.
        var singleReview: (feed: SourceSubscription, batch: SourceBatchImport, additions: Int, updates: Int)?
        for (index, feed) in feeds.enumerated() {
            if Task.isCancelled { break }
            subscriptionProgress = "\(title) \(index + 1)/\(feeds.count)"
            do {
                guard try await sourceRepository.database.participatesInSubscriptionBatch(feed) else { continue }
                if apply {
                    let batch = try await inspectSubscription(feed)
                    let result = try await applyCheckedSubscription(batch, feed: feed)
                    summary.updated += result.updated
                    summary.unchanged += result.unchanged
                    summary.failed += result.failed
                } else {
                    // Check mode must see the whole file, including members that
                    // are not installed yet. A refresh-only batch only reports
                    // changed rules of existing members.
                    let snapshot = try await inspectSubscriptionSnapshot(feed)
                    try Task.checkCancellation()
                    let additions = snapshot.preview.items.filter {
                        $0.status == .new && feed.members[$0.alias] == nil
                    }.count
                    let updates = snapshot.preview.items.filter {
                        feed.members[$0.alias] != nil && $0.status == .update
                    }.count
                    let matched = snapshot.preview.items.filter { feed.members[$0.alias] != nil }.count
                    summary.additions += additions
                    summary.updated += updates
                    summary.unchanged += snapshot.preview.items.count - additions - updates
                    summary.failed += max(0, feed.members.count - matched)
                    if additions > 0 || updates > 0 {
                        if singleReview == nil {
                            singleReview = (feed, snapshot, additions, updates)
                        } else {
                            singleReview = nil
                        }
                    } else {
                        // Pull-to-check must move an unchanged feed out of the
                        // 待检查 bucket, exactly like the single-row check.
                        try? await sourceRepository.database.recordSubscriptionCheck(
                            feed, available: 0, updated: false, error: nil
                        )
                    }
                }
            } catch is CancellationError { break }
            catch { summary.failed += feed.members.count }
        }
        if apply, summary.updated > 0 || summary.failed > 0 { await loadSources() } else { await reloadSubscriptions() }
        guard !Task.isCancelled else { return }
        let message = apply ? summary.message
            : "可更新 \(summary.updated) 个，新书源 \(summary.additions) 个，未变化 \(summary.unchanged) 个，检查失败 \(summary.failed) 个"
        if !apply, let review = singleReview, importPreview == nil {
            subscriptionProgress = nil
            do {
                try await publishSubscriptionReview(review.batch, feed: review.feed,
                                                    additions: review.additions, updates: review.updates)
            } catch {
                presentFailure((error as? ReaderError)?.errorDescription ?? message)
            }
            return
        }
        if summary.failed > 0 { presentWarning(message) } else { presentSuccess(message) }
    }

    private func prepareBatch(_ prepare: (_ progress: (String) -> Void) async throws -> SourceBatchImport) async {
        guard !isImporting, !Task.isCancelled else { return }
        let id = UUID()
        preparingID = id
        clearFeedback()
        clearPendingImportPreview()
        isImporting = true
        defer {
            if preparingID == id { endPreparation() }
        }
        do {
            let batch = try await prepare { progress in
                guard self.preparingID == id, !Task.isCancelled else { return }
                self.importProgress = progress
            }
            guard preparingID == id, !Task.isCancelled else { return }
            importWarnings = batch.warnings
            guard !batch.preview.items.isEmpty || batch.preview.replacementRules != nil else {
                presentFailure(importWarnings.count == 1 ? importWarnings[0] : "没有可导入的书源，请检查文件或链接。")
                return
            }
            // Includes imports received before the manager's first list load.
            await reloadSubscriptions()
            guard preparingID == id, !Task.isCancelled else { return }
            pendingImportPayload = batch
            importReport = nil
            importPreview = batch.preview
        } catch {
            guard preparingID == id, !Task.isCancelled, !(error is CancellationError) else { return }
            presentFailure(presentableImportError(error))
        }
    }

    private func endPreparation() {
        preparingID = nil
        isImporting = false
        importProgress = nil
    }

    func selectedScanAddresses(_ aliases: Set<String>) -> Set<String> {
        pendingImportPayload?.scannedAddresses(for: aliases) ?? []
    }

    func selectedImportAddresses(_ aliases: Set<String>) -> Set<String> {
        pendingImportPayload?.importAddresses(for: aliases) ?? []
    }

    var importPreviewSubscriptionHint: String? { pendingImportPayload?.subscriptionHint }

    func importSubscriptionConflictMessage(for aliases: Set<String>) -> String? {
        pendingImportPayload?.subscriptionConflicts(for: aliases, feeds: subscriptionFeeds).consent
    }

    func importSubscriptionBlockMessage(for aliases: Set<String>) -> String? {
        pendingImportPayload?.subscriptionConflicts(for: aliases, feeds: subscriptionFeeds).blocked
    }

    func confirmImportPreview(selectedAliases: Set<String>, allowSubscriptionChange: Bool = false) async {
        guard !isImporting else { return }
        guard !isUpdatingSubscriptions else {
            presentFailure("正在处理书源订阅，请稍后再确认导入。")
            return
        }
        clearFeedback()
        guard !selectedAliases.isEmpty || importPreview?.replacementRules?.rules.isEmpty == false else {
            presentFailure("请至少选择一个书源。")
            return
        }
        guard let pendingImportPayload else {
            presentFailure("导入预览已失效，请重新选择文件或 URL。")
            return
        }

        isImporting = true
        defer { isImporting = false }

        do {
            let current = try await subscriptions()
            let conflicts = pendingImportPayload.subscriptionConflicts(for: selectedAliases, feeds: current)
            if let blocked = conflicts.blocked {
                await reloadSubscriptions()
                presentFailure(blocked)
                return
            }
            if let conflict = conflicts.consent {
                guard allowSubscriptionChange, conflict == importSubscriptionConflictMessage(for: selectedAliases) else {
                    await reloadSubscriptions()
                    presentFailure(conflict)
                    return
                }
            }
            importReport = try await pendingImportPayload.confirm(selectedAliases, using: importSourcesUseCase)
            presentImportReport(importReport)
            clearPendingImportPreview()
            await loadSources()
            // A subscription review commits new members; refresh the flat feed
            // rows so their member count and grouping match the library.
            await reloadSubscriptions()
        } catch {
            logger.log("selected import failed", category: "source")
            presentFailure(presentableImportError(error))
        }
    }

    func cancelPreparation() {
        if preparingID != nil { endPreparation() }
    }

    func cancelImportPreview() {
        guard !isCommittingImport else { return }
        cancelPreparation()
        clearPendingImportPreview()
    }

    func importBundledSamples() async {
        let sampleFiles = [
            "sample_http_source",
            "sample_https_source",
            "sample_api_source",
            "sample_webview_source"
        ]
        var merged: [String] = []

        for name in sampleFiles {
            let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: "Resources/Fixtures")
                ?? Bundle.main.url(forResource: name, withExtension: "json")
            if let url, let content = try? String(contentsOf: url) {
                merged.append(content)
            }
        }

        let mergedJSON = merged
            .compactMap { $0.data(using: .utf8) }
            .compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            .reduce(into: [String: Any]()) { partial, item in
                partial.merge(item) { _, new in new }
            }

        guard !mergedJSON.isEmpty, let data = JSONSafeValue.data(from: mergedJSON, options: [.prettyPrinted, .sortedKeys]) else {
            presentFailure("未找到样例书源资源。")
            return
        }

        importText = String(decoding: data, as: UTF8.self)
        await importCurrentText()
    }

    func presentError(_ message: String) {
        presentFailure(message)
    }

    private func clearPendingImportPreview() {
        if !importWarnings.isEmpty { importWarnings = [] }
        pendingImportPayload = nil
        if importPreview != nil { importPreview = nil }
    }

    private func presentableImportError(_ error: Error) -> String {
        if let readerError = error as? ReaderError {
            return readerError.errorDescription ?? "导入失败"
        }
        if let decodingError = error as? DecodingError {
            return "导入失败：\(decodingError.localizedDescription)"
        }
        let raw = error.localizedDescription
        if raw.contains("isn’t in the correct format") || raw.contains("isn't in the correct format") {
            return "导入失败：文件格式不正确，请确认是有效的 JSON/JS/XBS 书源。"
        }
        return "导入失败：\(raw)"
    }

    func makeSourceDetailViewModel(source: StoredSource) -> SourceDetailViewModel {
        SourceDetailViewModel(
            source: source,
            fetchSourceBookWorldUseCase: fetchSourceBookWorldUseCase,
            discoverEntryResolver: discoverEntryResolver
        )
    }

    func runReplayWorkflow(sourceAlias: String, keyword: String) async {
        if isReplaying {
            replayErrorMessage = "回放进行中，请稍候。"
            return
        }

        let trimmedAlias = sourceAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAlias.isEmpty else {
            replayErrorMessage = "缺少 sourceAlias，无法执行验收回放。"
            return
        }
        guard !trimmedKeyword.isEmpty else {
            replayErrorMessage = "请输入验收关键词。"
            return
        }

        isReplaying = true
        replayErrorMessage = nil
        replayReport = nil
        replayKeyword = trimmedKeyword
        defer { isReplaying = false }

        do {
            let report = try await replaySourceWorkflowUseCase.execute(
                sourceAlias: trimmedAlias,
                keyword: trimmedKeyword
            )
            replayReport = report
            exportReplayLog(report)
        } catch {
            replayErrorMessage = error.localizedDescription
            logger.log("replay workflow failed: \(error.localizedDescription)", category: "source")
        }
    }

    func runRuleTrace(
        sourceAlias: String,
        keyword: String,
        breakpointText: String = "",
        pauseEveryRule: Bool = false
    ) async {
        if isTracingRules || isReplaying {
            replayErrorMessage = "调试任务进行中，请稍候。"
            return
        }

        let trimmedAlias = sourceAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAlias.isEmpty else {
            replayErrorMessage = "缺少 sourceAlias，无法执行规则调试。"
            return
        }
        guard !trimmedKeyword.isEmpty else {
            replayErrorMessage = "请输入调试关键词。"
            return
        }

        let recorder = SourceRuleDebugTraceRecorder(
            breakpointText: breakpointText,
            pauseEveryRule: pauseEveryRule,
            onUpdate: { [weak self] events, pausedEvent in
                Task { @MainActor in
                    self?.ruleTraceEvents = events
                    self?.pausedRuleTraceEvent = pausedEvent
                }
            }
        )
        activeRuleTraceRecorder = recorder
        isTracingRules = true
        replayErrorMessage = nil
        ruleTraceEvents = []
        ruleTraceReport = nil
        pausedRuleTraceEvent = nil
        replayKeyword = trimmedKeyword
        defer {
            isTracingRules = false
            pausedRuleTraceEvent = nil
            activeRuleTraceRecorder = nil
        }

        do {
            let report = try await SourceRuleDebugTrace.$recorder.withValue(recorder) {
                try await replaySourceWorkflowUseCase.execute(
                    sourceAlias: trimmedAlias,
                    keyword: trimmedKeyword
                )
            }
            ruleTraceReport = report
            ruleTraceEvents = recorder.events()
        } catch {
            ruleTraceEvents = recorder.events()
            replayErrorMessage = error.localizedDescription
            logger.log("rule trace failed: \(error.localizedDescription)", category: "source")
        }
    }

    func resumeRuleTrace(outputOverrideText: String? = nil, variableOverrideText: String? = nil) {
        let output = Self.parseRuleTraceOutputOverride(outputOverrideText)
        let variables = Self.parseRuleTraceVariables(variableOverrideText)
        let override = SourceRuleDebugTraceOverride(output: output, variables: variables)
        activeRuleTraceRecorder?.resume(
            override: override.isEmpty ? nil : override,
            eventID: pausedRuleTraceEvent?.id
        )
        pausedRuleTraceEvent = nil
    }

    func stopRuleTrace() {
        activeRuleTraceRecorder?.stop()
        pausedRuleTraceEvent = nil
    }

    private struct ReplayLogEntry: Codable {
        let timestamp: String
        let category: String
        let message: String
    }

    private static func parseRuleTraceOutputOverride(_ text: String?) -> [String]? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private static func parseRuleTraceVariables(_ text: String?) -> [String: String] {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return [:]
        }
        var output: [String: String] = [:]
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let separator = trimmed.firstIndex(of: "=") else { continue }
            let key = String(trimmed[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(trimmed[trimmed.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty else { continue }
            output[key] = value
        }
        return output
    }

    private struct ReplayLogEnvelope: Codable {
        let exportedAt: String
        let report: SourceWorkflowReplayReport
        let logs: [ReplayLogEntry]
    }

    private func exportReplayLog(_ report: SourceWorkflowReplayReport) {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let now = Date()

        let logs = logger.entries
            .prefix(200)
            .reversed()
            .map { entry in
                ReplayLogEntry(
                    timestamp: formatter.string(from: entry.timestamp),
                    category: entry.category.rawValue,
                    message: entry.message
                )
            }
        let envelope = ReplayLogEnvelope(
            exportedAt: formatter.string(from: now),
            report: report,
            logs: Array(logs)
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            let data = try encoder.encode(envelope)
            let appSupportURL = try FileManager.default.url(
                for: .applicationSupportDirectory,
                in: .userDomainMask,
                appropriateFor: nil,
                create: true
            )
            let outputDirectory = appSupportURL.appendingPathComponent("replay_logs", isDirectory: true)
            try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

            let stamp = formatter.string(from: now)
                .replacingOccurrences(of: ":", with: "-")
            let archivedURL = outputDirectory.appendingPathComponent("replay_\(stamp).json")
            let latestURL = outputDirectory.appendingPathComponent("latest_replay.json")
            try data.write(to: archivedURL, options: .atomic)
            try data.write(to: latestURL, options: .atomic)

            logger.log("replay log exported: \(latestURL.path)", category: "source")
        } catch {
            logger.log("replay log export failed: \(error.localizedDescription)", category: "source")
        }
    }

    private func importSummary(from report: SourceImportReport?) -> String? {
        guard let report else {
            return nil
        }
        if report.importedCount > 0 || report.updatedCount > 0 {
            let base = "导入成功 \(report.importedCount) 个，更新 \(report.updatedCount) 个。"
            return report.failedCount > 0
                ? "\(base)另有 \(report.failedCount) 个失败。"
                : base
        }
        if let firstFailure = report.reports.first(where: { !$0.passed }) {
            return firstFailure.errors.first ?? firstFailure.warnings.first ?? "书源导入失败。"
        }
        return "书源导入失败。"
    }

    /// 提示条显示多久后自动消失。成功/警告较短，失败留得久一点方便看清原因。
    private static let successNoticeDuration: TimeInterval = 3
    private static let failureNoticeDuration: TimeInterval = 6
    private var noticeDismissTask: Task<Void, Never>?

    private func clearFeedback() {
        noticeDismissTask?.cancel()
        notice = nil
        errorMessage = nil
    }

    /// 同一条提示只清它自己：期间若又来了新提示，旧的定时器不会误清新的。
    private func scheduleNoticeDismissal(after duration: TimeInterval) {
        noticeDismissTask?.cancel()
        let shown = notice
        noticeDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled, let self, self.notice == shown else { return }
            self.notice = nil
        }
    }

    private func presentSuccess(_ message: String) {
        errorMessage = nil
        notice = .success(message)
        scheduleNoticeDismissal(after: Self.successNoticeDuration)
    }

    private func presentWarning(_ message: String) {
        errorMessage = nil
        notice = .warning(message)
        scheduleNoticeDismissal(after: Self.successNoticeDuration)
    }

    private func presentFailure(_ message: String) {
        errorMessage = message
        notice = .error(message)
        scheduleNoticeDismissal(after: Self.failureNoticeDuration)
    }

    private func presentImportReport(_ report: SourceImportReport?) {
        guard let report,
              let message = importSummary(from: report) else {
            presentFailure("书源导入失败。")
            return
        }

        if report.importedCount > 0 || report.updatedCount > 0 {
            if report.failedCount > 0 {
                presentWarning(message)
            } else {
                presentSuccess(message)
            }
        } else if report.failedCount == 0 {
            presentSuccess("书源配置未变化，无需重复导入。")
        } else {
            presentFailure(message)
        }
    }

    private nonisolated static func loadImportData(from url: URL) async throws -> Data {
        let coordinator = NSFileCoordinator()
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try readCoordinatedImportData(from: url, coordinator: coordinator)
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
            coordinator.cancel()
        }
    }

    private nonisolated static func readCoordinatedImportData(from url: URL, coordinator: NSFileCoordinator) throws -> Data {
        var coordinationError: NSError?
        var readError: Error?
        var loadedData: Data?

        coordinator.coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { coordinatedURL in
            do {
                try Task.checkCancellation()
                let tempDirectory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("booksource-import", isDirectory: true)
                try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)

                let targetURL = tempDirectory.appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(coordinatedURL.pathExtension)
                defer { try? FileManager.default.removeItem(at: targetURL) }

                if FileManager.default.fileExists(atPath: targetURL.path) {
                    try FileManager.default.removeItem(at: targetURL)
                }

                try? FileManager.default.removeItem(at: targetURL)
                try FileManager.default.copyItem(at: coordinatedURL, to: targetURL)
                loadedData = try Data(contentsOf: targetURL, options: .mappedIfSafe)
            } catch {
                do {
                    try Task.checkCancellation()
                    loadedData = try Data(contentsOf: coordinatedURL, options: .mappedIfSafe)
                } catch {
                    readError = error
                }
            }
        }

        if let readError {
            throw readError
        }
        if let coordinationError {
            throw coordinationError
        }
        guard let loadedData else {
            throw ReaderError.storageFailure("导入文件读取失败。")
        }
        return loadedData
    }
}

extension SourceLibraryViewModel {
    func previewAdditions(to feed: SourceSubscription) async throws -> SourceBatchImport {
        try startSubscriptionOperation("正在查找未安装的书源…")
        defer { subscriptionProgress = nil }
        let current = try await currentAdditionsTarget(feed)
        let batch = try await SourceBatchImport.prepare(current.address, using: importSourcesUseCase,
            subscribeAll: true, download: subscriptionDownload, progress: { _ in })
        try Task.checkCancellation()
        return try batch.additions(for: current)
    }

    func addMissingSources(_ batch: SourceBatchImport, selected: Set<String>) async throws -> SourceImportReport {
        try startSubscriptionOperation("正在补充书源…")
        defer { subscriptionProgress = nil }
        guard let feed = batch.additionsTarget, !selected.isEmpty,
              selected.isSubset(of: Set(batch.preview.items.map(\.selectionAlias))) else {
            throw ReaderError.invalidSource("请选择本次预览中的新书源。")
        }
        _ = try await currentAdditionsTarget(feed)
        let result = try await batch.confirm(selected, using: importSourcesUseCase)
        await loadSources()
        return result
    }

    // A group with one member must not degrade into a member-scoped check
    // when another window adds a source while this preview is open.
    private func currentAdditionsTarget(_ feed: SourceSubscription) async throws -> SourceSubscription {
        let feeds = try await subscriptions()
        guard let match = feeds.first(where: { $0.id == feed.id && $0.feedID == feed.feedID &&
            $0.address == feed.address && $0.members == feed.members }) else {
            throw ReaderError.invalidSource("订阅已变更，请重新预览。")
        }
        return match
    }
}
