//
//  SearchView.swift
//  mtsk
//
//  Created by Codex on 2026/4/18.
//

import SwiftUI

#if DEBUG && targetEnvironment(simulator)
@MainActor
final class HostedSearchProbe {
    var rows: [String: () -> Void] = [:]
    var streamedTitles: Set<String> = []
    var resubmit: (() -> Void)?
    var submissions = 0
    var visible = false
}
#endif

private struct SearchBackButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        AppBackButton(title: nil) { dismiss() }
            .accessibilityIdentifier("search.back.button")
    }
}

struct SearchView<Detail: View>: View {
    @Environment(\.scenePhase) private var scenePhase

    @ObservedObject var viewModel: SearchViewModel
    let detailFactory: (SearchBookItem) -> Detail
    @EnvironmentObject private var container: DependencyContainer
    @EnvironmentObject private var authCoordinator: SourceAuthenticationCoordinator
    @AppStorage("search_showHis") private var showSearchHistory = true
    @AppStorage("search_showRel") private var showSearchRel = true
    @FocusState private var isKeywordFocused: Bool
    @State private var searchTask: Task<Void, Never>?
    @State private var focusTask: Task<Void, Never>?
    @State private var historyTask: Task<Void, Never>?
    @State private var relatedWordTask: Task<Void, Never>?
    /// 搜索框联想词：只在输入中、还没开始搜索时显示（原生香色书源的 `relatedWord`）。
    @State private var relatedWords: [String] = []
    @State private var searchGeneration = 0
    @State private var searchSubmissionCount = 0
    @State private var localKeyword = ""
    /// Submission owns the results/history choice; a late focus event must not
    /// replace results when isSearching changes back to false.
    @State private var isEditingQuery = true
    let currentSourceID: String?
    let initialQuery: String?
    let initialScope: SearchScope?
    @State private var appliedInitialRoute = false
    @State private var currentSource: SourceSummary?
    @State private var hasNoEnabledSources = false
    @State private var selectedOriginsBook: SearchBookItem?
    @State private var diagnosticReport: SourceRunReport?
    @State private var loginProbe: Task<Void, Never>?
    @State private var activeDetailItem: SearchBookItem?
    #if DEBUG && targetEnvironment(simulator)
    var hostedProbe: HostedSearchProbe?
    #endif

    init(viewModel: SearchViewModel, currentSourceID: String? = nil, initialQuery: String? = nil, initialScope: SearchScope? = nil,
         detailFactory: @escaping (SearchBookItem) -> Detail) {
        self.viewModel = viewModel
        self.currentSourceID = currentSourceID
        self.initialQuery = initialQuery
        self.initialScope = initialScope
        self.detailFactory = detailFactory
    }

    var body: some View {
        VStack(spacing: 0) {
            searchBar
                .padding(.horizontal, AppSpacing.compact)
                .padding(.top, AppSpacing.small)
                .padding(.bottom, 6)

            scopeSelectorBar
            if hasNoEnabledSources {
                Text("当前没有启用的书源。请返回书架，打开左上菜单 → 站点管理，导入并启用书源后再搜索。")
                    .appFont(size: 13)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, AppSpacing.standard)
                    .padding(.vertical, 8)
                    .accessibilityIdentifier("search.noEnabledSources")
            }

            if let summary = viewModel.searchProgressSummary {
                searchProgressBar(summary: summary)
            }

            Divider()
                .inkHairlineIfRefined()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if showsRelatedWords {
                        relatedWordContent
                    }
                    if showsHistoryWhileEditing {
                        // 修改关键词时显示历史；已提交查询的结果不会因为
                        // 搜索结束或焦点回调而被历史替换。
                        historyContent
                    } else if !viewModel.results.isEmpty || viewModel.canLoadNextPage || viewModel.isLoadingNextPage {
                        resultsList
                    } else if !viewModel.isSearching, !trimmedKeyword.isEmpty {
                        if let suggestion = viewModel.emptySuggestion {
                            AppPageStateView(
                                kind: .empty,
                                title: String(localized: "搜索结果为空"),
                                message: suggestion.title,
                                systemImage: "magnifyingglass",
                                actionTitle: suggestion.actionTitle,
                                action: {
                                    Task { await viewModel.applyEmptySuggestion() }
                                },
                                surfaceStyle: .card
                            )
                            .padding(.horizontal, AppSpacing.standard)
                            .padding(.top, 18)
                        } else {
                            AppPageStateView(
                                kind: .empty,
                                title: String(localized: "没有找到匹配结果"),
                                message: viewModel.errorMessage ?? String(localized: "换个关键词再试试，或者回到发现页切换书源。"),
                                systemImage: "magnifyingglass",
                                actionTitle: String(localized: "重新搜索"),
                                action: {
                                    startSearch()
                                },
                                surfaceStyle: .card
                            )
                            .padding(.horizontal, AppSpacing.standard)
                            .padding(.top, 18)
                        }
                    } else if !viewModel.isSearching {
                        historyContent
                    }
                }
                .padding(.bottom, AppSpacing.extraLarge)
            }
        }
        .overlay(alignment: .topLeading) {
            searchSubmissionSignal
        }
        .task { await viewModel.refreshSwitchedBooks(in: container.database) }
        .onReceive(AppliedBookSourceSwitch.changes) { _ in
            Task { await viewModel.refreshSwitchedBooks(in: container.database) }
        }
        .readingFlowDestination(item: $activeDetailItem) { item in
            detailFactory(item)
                .onAppear {
                    // The destination is now on screen. Let SwiftUI finish
                    // this appearance transaction before publishing search
                    // state to the covered page.
                    logDetailTransition("appeared")
                    focusTask?.cancel()
                    Task { @MainActor in
                        await Task.yield()
                        guard activeDetailItem?.stableID == item.stableID else { return }
                        isKeywordFocused = false
                        if viewModel.isSearching || viewModel.isLoadingNextPage {
                            viewModel.pauseSearch(reason: "openDetail", flushPending: false)
                        }
                    }
                }
        }
        .background((InkPaper.pageCanvas).ignoresSafeArea())
        .hidesNavigationBarCompat()
        .sheet(item: $selectedOriginsBook, onDismiss: {
            if scenePhase == .active { viewModel.resumeSessionFromPause() }
        }) { book in
            SearchOriginsSheet(
                book: book,
                candidates: viewModel.originCandidates(for: book),
                onSelectCandidate: { _ in
                    viewModel.pauseSearch(reason: "originsSheet")
                },
                detailFactory: detailFactory
            )
        }
        .alert(
            "书源执行诊断",
            isPresented: Binding(
                get: { diagnosticReport != nil },
                set: { if !$0 { diagnosticReport = nil } }
            ),
            actions: {
                if let report = diagnosticReport {
                    Button("重试该源") {
                        let sourceID = report.sourceID
                        diagnosticReport = nil
                        Task { await viewModel.retrySource(sourceID: sourceID) }
                    }
                }
                Button("确定", role: .cancel) {
                    diagnosticReport = nil
                }
            },
            message: {
                if let report = diagnosticReport {
                    Text("\(report.sourceName)\n引擎：\(report.runtimeEngine)\n信息：\(report.message ?? String(localized: "无详细信息"))")
                }
            }
        )
        .task {
            localKeyword = viewModel.keyword
            if !appliedInitialRoute {
                appliedInitialRoute = true
                if let initialScope, viewModel.scope.singleSourceID != initialScope.singleSourceID {
                    viewModel.setScope(initialScope)
                }
                if let initialQuery, !initialQuery.isEmpty {
                    localKeyword = initialQuery
                    startSearch()
                }
            }
            scheduleHistoryLoad(delayNanoseconds: 260_000_000)
            await viewModel.loadAvailableGroups()
            if let enabled = try? await container.sourceRepository.fetchSummaries().filter(\.isEnabled) {
                guard !Task.isCancelled else { return }
                hasNoEnabledSources = enabled.isEmpty
                if let currentSourceID {
                    currentSource = enabled.first { $0.alias == currentSourceID }
                } else {
                    currentSource = enabled.count == 1 ? enabled.first : nil
                }
            }
            if !Task.isCancelled, trimmedKeyword.isEmpty, activeDetailItem == nil {
                focusTask?.cancel()
                focusTask = Task { @MainActor in
                    #if DEBUG
                    let focusDelay: UInt64 = ProcessInfo.processInfo.arguments.contains("-ui-test-search-focus-race")
                        ? 4_000_000_000
                        : 600_000_000
                    #else
                    let focusDelay: UInt64 = 600_000_000
                    #endif
                    try? await Task.sleep(nanoseconds: focusDelay)
                    guard !Task.isCancelled, trimmedKeyword.isEmpty,
                          !viewModel.isSearching, activeDetailItem == nil else { return }
                    isKeywordFocused = true
                }
            }
        }
        .onAppear {
            #if DEBUG && targetEnvironment(simulator)
            hostedProbe?.visible = true
            hostedProbe?.resubmit = { startSearch() }
            #endif
            guard activeDetailItem == nil, selectedOriginsBook == nil else { return }
            let didRefreshFilters = viewModel.refreshFilterPreferences()
            if didRefreshFilters {
                if !trimmedKeyword.isEmpty {
                    startSearch()
                }
            } else {
                viewModel.resumeSessionFromPause()
            }
        }
        .onChangeCompat(of: scenePhase) { phase in
            if phase == .background {
                viewModel.pauseSearch(reason: "background")
            } else if phase == .active, activeDetailItem == nil, selectedOriginsBook == nil {
                viewModel.resumeSessionFromPause()
            }
        }
        .onChangeCompat(of: activeDetailItem?.stableID) { detailID in
            guard detailID == nil else { return }
            Task { await viewModel.refreshSwitchedBooks(in: container.database) }
            logDetailTransition("dismissed")
            if scenePhase == .active { viewModel.resumeSessionFromPause() }
        }
        .onDisappear {
            #if DEBUG && targetEnvironment(simulator)
            hostedProbe?.visible = false
            #endif
            focusTask?.cancel()
            focusTask = nil
            historyTask?.cancel()
            historyTask = nil
            loginProbe?.cancel()
            loginProbe = nil
            cancelDebounceTask()

            // 仅在彻底离开搜索功能（既非推入详情页，亦非弹出书源选择面板）时销毁会话
            if activeDetailItem == nil && selectedOriginsBook == nil {
                viewModel.cancelSearch()
            }
        }
        .pageLifecycleLog("SearchView") {
            "keywordLength=\(trimmedKeyword.count) results=\(viewModel.results.count) searching=\(viewModel.isSearching)"
        }
    }

    /// 搜索进行中的一行进度 + 停止按钮。
    ///
    /// 换源页早就有这套（`已搜索 N 个书源，找到 M 个匹配` + 停止），搜索页却只有一个光秃秃的
    /// 转圈；而全源搜索实测要 40–120 秒收敛（86 个源），首批结果 1–2 秒就到了——
    /// 没有进度的话用户无从判断「还要等」还是「就这些了」。
    @ViewBuilder
    private func searchProgressBar(summary: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: AppSpacing.small) {
                Text(summary)
                    .appFont(size: 12.5)
                    .foregroundStyle(InkPaper.secondaryText)
                    .lineLimit(1)
                    .accessibilityIdentifier("search.progress.summary")

                Spacer(minLength: 8)

                Button {
                    viewModel.cancelSearch()
                } label: {
                    Text("停止")
                        .appFont(size: 12.5, weight: .medium)
                }
                .buttonStyle(.plain)
                .foregroundStyle(InkPaper.primaryStyle)
                .accessibilityIdentifier("search.progress.stop")
            }

            ProgressView(value: viewModel.searchProgressFraction ?? 0, total: 1)
                .progressViewStyle(.linear)
                .opacity(viewModel.searchProgressFraction == nil ? 0 : 1)
                .frame(height: 2)
        }
        .padding(.horizontal, AppSpacing.standard)
        .padding(.top, 2)
        .padding(.bottom, 8)
        .transition(.opacity)
    }

    private var scopeSelectorBar: some View {
        HStack(spacing: AppSpacing.small) {
            Menu {
                Button("全部书源") {
                    viewModel.setScope(.all)
                    if !trimmedKeyword.isEmpty { startSearch() }
                }
                .accessibilityIdentifier("search.scope.all")
                if let currentSource {
                    Button {
                        viewModel.setScope(.single(sourceID: currentSource.alias, sourceName: currentSource.name))
                        if !trimmedKeyword.isEmpty { startSearch() }
                    } label: {
                        Text("当前书源：\(currentSource.name)")
                    }
                    .accessibilityIdentifier("search.scope.current")
                }
                if !viewModel.availableGroups.isEmpty {
                    Menu("书源分组") {
                        ForEach(viewModel.availableGroups, id: \.self) { group in
                            Button(group) {
                                viewModel.setScope(.group(group))
                                if !trimmedKeyword.isEmpty { startSearch() }
                            }
                        }
                    }
                }
                Menu("书源类型") {
                    ForEach(SearchSourceTypeFilter.allCases) { type in
                        Button(type.title) {
                            viewModel.setScope(.type(type))
                            if !trimmedKeyword.isEmpty { startSearch() }
                        }
                    }
                }
                Divider()
                Menu("书源执行状态") {
                    searchSourceStatusMenuContent
                }
                .disabled(viewModel.reports.isEmpty)
            } label: {
                if AppSkinLayout.active.searchScope.isInk {
                    inkScopeChip(viewModel.scope.shortTitle)
                } else {
                HStack(spacing: AppSpacing.xSmall) {
                    Text(viewModel.scope.shortTitle)
                        .appFont(size: 13, weight: .medium)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(.systemGray5))
                .foregroundStyle(.primary)
                .clipShape(Capsule())
                }
            }
            .accessibilityIdentifier("search.scope.menu")
            .accessibilityLabel("搜索范围：\(viewModel.scope.title)")

            Spacer(minLength: 0)

            Menu {
                ForEach(SearchResultFilterMode.allCases) { mode in
                    Button(mode.title) {
                        viewModel.setResultFilterMode(mode)
                        if !trimmedKeyword.isEmpty { startSearch() }
                    }
                }
            } label: {
                if AppSkinLayout.active.searchScope.isInk {
                    inkScopeChip(viewModel.resultFilterMode.title)
                } else {
                HStack(spacing: AppSpacing.xSmall) {
                    Text(viewModel.resultFilterMode.title)
                        .appFont(size: 13, weight: .medium)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(.systemGray5))
                .foregroundStyle(.secondary)
                .clipShape(Capsule())
                }
            }
            .accessibilityLabel("过滤模式：\(viewModel.resultFilterMode.title)")
        }
        .padding(.horizontal, AppSpacing.standard)
        .padding(.top, 2)
        .padding(.bottom, 6)
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            SearchBackButton()

            AppSearchBar(
                text: $localKeyword,
                placeholder: viewModel.searchPlaceholder,
                style: .capsule,
                textFieldAccessibilityIdentifier: "search.keyword.field",
                clearAccessibilityLabel: String(localized: "清空搜索关键词"),
                onSubmit: {
                    startSearch()
                },
                onClear: {
                    localKeyword = ""
                    viewModel.keyword = ""
                    viewModel.clearTransientSearchState()
                    isEditingQuery = true
                    scheduleHistoryLoad(delayNanoseconds: 120_000_000)
                },
                focus: $isKeywordFocused
            )
            .onChangeCompat(of: localKeyword) { newValue in
                isEditingQuery = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    != viewModel.keyword.trimmingCharacters(in: .whitespacesAndNewlines)
                scheduleRelatedWords(for: newValue)
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !viewModel.results.isEmpty || viewModel.errorMessage != nil {
                    viewModel.keyword = ""
                    viewModel.clearTransientSearchState()
                    scheduleHistoryLoad(delayNanoseconds: 120_000_000)
                }
            }
        }
    }

    private var searchSourceStatusMenuContent: some View {
        ForEach(viewModel.reports) { report in
            SearchSourceStatusChip(
                report: report,
                status: viewModel.sessionState.perSourceStates[report.sourceID]
                    ?? SourceOperationStatus.classify(report: report, resultCount: 0),
                onRetry: {
                    Task { await viewModel.retrySource(sourceID: report.sourceID) }
                },
                onLogin: { report in
                    loginForSource(report)
                },
                onShowDiagnostics: { rep in
                    diagnosticReport = rep
                }
            )
        }
    }

    /// 该源需要登录/验证：有登录入口走统一登录 + 登录后只重跑该源，
    /// 其他源结果不受影响；无登录入口回落到诊断（原有行为）。
    /// 快照在请求登录时冻结（session/关键词/页码），恢复时先验 session。
    private func loginForSource(_ report: SourceRunReport) {
        guard loginProbe == nil, !authCoordinator.isPrompting else { return }
        guard let snapshot = viewModel.makeRetrySnapshot(sourceID: report.sourceID) else {
            diagnosticReport = report
            return
        }
        loginProbe = Task { @MainActor in
            defer { if !Task.isCancelled { loginProbe = nil } }
            @MainActor func isCurrent() -> Bool {
                !Task.isCancelled && !authCoordinator.isPrompting && activeDetailItem == nil && selectedOriginsBook == nil &&
                    viewModel.makeRetrySnapshot(sourceID: report.sourceID) == snapshot
            }
            do {
                guard let stored = try await container.sourceRepository.fetchSource(alias: report.sourceID) else {
                    if isCurrent() { diagnosticReport = report }
                    return
                }
                guard isCurrent() else { return }
                let service = container.legadoAccessActionService
                let hasEntry = await Task.detached(priority: .userInitiated) {
                    service.hasLoginEntry(for: LegadoExecutionSourceFactory.makeForAuthentication(from: stored))
                }.value
                guard isCurrent() else { return }
                guard hasEntry else {
                    diagnosticReport = report
                    return
                }
                authCoordinator.requestLoginAndResume(
                    source: stored,
                    reason: String(localized: "搜索需要登录或验证"),
                    intent: AuthResumeIntent(
                        context: nil,
                        action: AuthResumeAction(kind: .retrySourceSearch(snapshot: snapshot)) { _ in
                            switch await viewModel.retrySource(snapshot) {
                            case .applied:
                                return .resumed
                            case .stale, .busy:
                                return .skipped
                            case .failed:
                                return .failed
                            }
                        }
                    )
                )
            } catch {
                if isCurrent() { diagnosticReport = report }
            }
        }
    }

    private var historyContent: some View {
        VStack(alignment: .leading, spacing: AppSpacing.large) {
            if showSearchHistory, !viewModel.histories.isEmpty {
                VStack(alignment: .leading, spacing: AppSpacing.compact) {
                    HStack {
                        Text("搜索历史")
                            .appFont(size: 17, weight: .semibold)
                        Spacer()
                        Button("清空") {
                            viewModel.clearHistories()
                        }
                        .appFont(size: 15)
                        .foregroundStyle(.secondary)
                    }

                    FlexibleTagLayout(tags: viewModel.histories.map(\.keyword)) { keyword in
                        keywordChip(keyword)
                    }
                }
                .padding(.horizontal, AppSpacing.standard)
                .padding(.top, AppSpacing.standard)
            }

        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var showsRelatedWords: Bool {
        isEditingQuery && showSearchRel && isKeywordFocused && !relatedWords.isEmpty && !viewModel.isSearching
    }

    private var relatedWordContent: some View {
        VStack(alignment: .leading, spacing: AppSpacing.compact) {
            Text("联想")
                .appFont(size: 17, weight: .semibold)
            FlexibleTagLayout(tags: relatedWords) { keyword in
                keywordChip(keyword)
            }
        }
        .padding(.horizontal, AppSpacing.standard)
        .padding(.top, AppSpacing.standard)
        .accessibilityIdentifier("search.relatedWords")
    }

    /// 停止输入 0.35 秒后再取，免得每敲一个字都发请求；关键词变了就丢掉上一轮结果。
    private func scheduleRelatedWords(for text: String) {
        relatedWordTask?.cancel()
        let keyword = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard showSearchRel, !keyword.isEmpty else {
            relatedWords = []
            return
        }
        let provider = container.xbsRelatedWordProvider
        relatedWordTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            let words = await provider.words(for: keyword)
            guard !Task.isCancelled, localKeyword.trimmingCharacters(in: .whitespacesAndNewlines) == keyword else { return }
            relatedWords = words
        }
    }

    /// Only an edited query may replace submitted results with history.
    private var showsHistoryWhileEditing: Bool {
        isEditingQuery && isKeywordFocused && showSearchHistory
            && !viewModel.histories.isEmpty && !viewModel.isSearching
    }

    /// 历史/推荐词标签。`padding`、`background` 必须在 Button 的 label 里面：写在 Button
    /// 外面时，只有文字本身是点击区域，点胶囊的空白处没反应。
    private func keywordChip(_ keyword: String) -> some View {
        Button {
            isKeywordFocused = false
            localKeyword = keyword
            viewModel.keyword = keyword
            startSearch()
        } label: {
            Text(keyword)
                .appFont(size: 14)
                .foregroundStyle(.primary)
                .padding(.horizontal, AppSpacing.compact)
                .padding(.vertical, 6)
                .background(Color(.systemGray5))
                .clipShape(Capsule())
                .contentShape(Capsule())
        }
    }

    private var resultsList: some View {
        LazyVStack(spacing: 0) {
            LazyVGrid(columns: AppWideLayout.bookRowColumns, spacing: 0) {
                ForEach(viewModel.results, id: \.searchResultID) { result in
                    let item = viewModel.preferredResult(result)
                    VStack(spacing: 0) {
                        let select = { openDetail(for: item) }
                        Button(action: select) {
                            AppBookFeedRow(
                                item: item,
                                showsSourceName: !viewModel.isScopedToSource,
                                isInBookshelf: viewModel.isInBookshelf(item),
                                showsDescription: true,
                                loadsCover: !viewModel.isSearching,
                                onSelectOrigins: { originItem in
                                    selectedOriginsBook = originItem
                                }
                            )
                        }
                        .buttonStyle(AppRowHighlightButtonStyle())
                        .accessibilityIdentifier("search.result.\(item.bookName)")
                        #if DEBUG && targetEnvironment(simulator)
                        .onAppear {
                            hostedProbe?.rows[item.bookName] = select
                            if viewModel.isSearching { hostedProbe?.streamedTitles.insert(item.bookName) }
                        }
                        .onDisappear { hostedProbe?.rows[item.bookName] = nil }
                        #endif

                        if result.id != viewModel.results.last?.id {
                            Divider()
                                .inkHairlineIfRefined()
                                .padding(.leading, AppBookFeedRow.dividerLeadingInset)
                        }
                    }
                }
            }
            if viewModel.canLoadNextPage || viewModel.isLoadingNextPage {
                searchPaginationFooter
                    .id("search-pagination-\(viewModel.results.count)")
                    .onAppear {
                        guard shouldAutoLoadSearchPagination,
                              viewModel.canLoadNextPage, !viewModel.isLoadingNextPage else { return }
                        Task {
                            await viewModel.loadNextPage()
                        }
                    }
            }
        }
        .padding(.top, AppSpacing.small)
    }

    private func openDetail(for item: SearchBookItem) {
        guard activeDetailItem == nil else { return }
        // Keep this action limited to navigation state. Search cancellation and
        // keyboard focus changes run after the destination begins appearing.
        logDetailTransition("requested")
        activeDetailItem = item
    }

    private func logDetailTransition(_ phase: String) {
        let session = viewModel.sessionState
        let ms = Int(ProcessInfo.processInfo.systemUptime * 1_000)
        container.logger.logRuntime(
            "search detail \(phase) t=\(ms)ms session=\(session.runID) page=\(session.page) results=\(viewModel.results.count) searching=\(viewModel.isSearching)",
            category: "search", level: .info
        )
    }

    @ViewBuilder
    private var searchPaginationFooter: some View {
        if AppSkinLayout.active.searchFooter.isInk {
            inkPaginationFooter
        } else {
            classicPaginationFooter
        }
    }

    /// 新版「加载更多」：朱砂浅底胶囊；外边距减去胶囊内边距，整体高度与经典相同。
    private var inkPaginationFooter: some View {
        Button {
            Task {
                await viewModel.loadNextPage()
            }
        } label: {
            HStack(spacing: 6) {
                if viewModel.isLoadingNextPage {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(InkPaper.accent)
                }
                Text(viewModel.isLoadingNextPage ? String(localized: "加载中…") : String(localized: "加载更多"))
                    .appFont(size: 15, weight: .semibold)
                    .foregroundStyle(InkPaper.accent)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 8)
            .background(Capsule(style: .continuous).fill(InkPaper.accentSoft))
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityIdentifier("search.loadMore.button")
        .disabled(viewModel.isLoadingNextPage)
        .padding(.vertical, 10)
    }

    /// 新版筛选标签：纸色胶囊、墨色文字、暖灰箭头。
    private func inkScopeChip(_ title: String) -> some View {
        HStack(spacing: AppSpacing.xSmall) {
            Text(title)
                .appFont(size: 13, weight: .semibold)
                .foregroundStyle(InkPaper.ink)
            Image(systemName: "chevron.down")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(InkPaper.inkSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule(style: .continuous).fill(InkPaper.fill))
    }

    private var classicPaginationFooter: some View {
        Button {
            Task {
                await viewModel.loadNextPage()
            }
        } label: {
            Text(viewModel.isLoadingNextPage ? String(localized: "加载中…") : String(localized: "加载更多"))
                .appFont(size: 15, weight: .medium)
                .foregroundStyle(XiangseStyle.accent)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityIdentifier("search.loadMore.button")
        .disabled(viewModel.isLoadingNextPage)
        .padding(.vertical, 18)
    }

    private var trimmedKeyword: String {
        localKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var shouldAutoLoadSearchPagination: Bool {
        #if DEBUG
        return !ProcessInfo.processInfo.arguments.contains("-ui-test-search-manual-pagination")
        #else
        return true
        #endif
    }

    @ViewBuilder
    private var searchSubmissionSignal: some View {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-test-search-submission-signal") {
            Text(String(searchSubmissionCount))
                .font(.system(size: 1))
                .foregroundStyle(.clear)
                .frame(width: 1, height: 1)
                .accessibilityLabel(String(searchSubmissionCount))
                .accessibilityIdentifier("search.submission.signal")
        }
        #endif
    }

    private func startSearch() {
        viewModel.keyword = localKeyword
        isEditingQuery = false
        focusTask?.cancel()
        focusTask = nil
        relatedWordTask?.cancel()
        relatedWords = []
        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        isKeywordFocused = false
        // Let the model decide whether this submission changes the session.
        // Cancelling here destroys pagination/context even when search() then
        // reuses the completed results for an identical query.
        searchTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            guard generation == searchGeneration else { return }
            await performSearch()
        }
    }

    private func performSearch() async {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-test-search-submission-signal") {
            searchSubmissionCount += 1
        }
        #endif
        await viewModel.search()
        #if DEBUG && targetEnvironment(simulator)
        hostedProbe?.submissions += 1
        #endif
    }

    private func cancelDebounceTask() {
        searchTask?.cancel()
        searchTask = nil
        searchGeneration += 1
    }

    private func scheduleHistoryLoad(delayNanoseconds: UInt64) {
        historyTask?.cancel()
        historyTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayNanoseconds)
            guard !Task.isCancelled else { return }
            await viewModel.loadHistoriesAsync()
        }
    }
}

private struct SearchSourceStatusChip: View {
    let report: SourceRunReport
    let status: SourceOperationStatus
    var onRetry: (() -> Void)? = nil
    var onLogin: ((SourceRunReport) -> Void)? = nil
    var onShowDiagnostics: ((SourceRunReport) -> Void)? = nil

    var body: some View {
        Button {
            handleTap()
        } label: {
            HStack(spacing: 5) {
                indicator
                Text(labelContent)
                    .appFont(size: 12, weight: .medium)
                    .lineLimit(1)
            }
            .foregroundStyle(tintColor)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(tintColor.opacity(0.12))
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(report.sourceName) \(status.title)")
    }

    private func handleTap() {
        // 需要登录/验证的源优先走登录（无登录入口时回落到诊断）；
        // 付费源永远只看诊断，不进自动恢复通道。
        if status.requiresAuth {
            onLogin?(report)
        } else if status.canRetry {
            onRetry?()
        } else if !report.success {
            onShowDiagnostics?(report)
        }
    }

    @ViewBuilder
    private var indicator: some View {
        switch status {
        case .running:
            ProgressView()
                .controlSize(.mini)
        case .success:
            Circle().fill(Color.green).frame(width: 7, height: 7)
        case .empty:
            Circle().fill(Color.secondary).frame(width: 7, height: 7)
        case .networkError:
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 9, weight: .bold))
        case .ruleError:
            Circle().fill(Color.orange).frame(width: 7, height: 7)
        case .requiresAuthOrVerification:
            Image(systemName: "lock.fill")
                .font(.system(size: 9))
        case .requiresPayment:
            Image(systemName: "yensign.circle")
                .font(.system(size: 9))
        }
    }

    private var labelContent: String {
        switch status {
        case .running:
            return "\(report.sourceName) …"
        case .success(_, let count):
            return "\(report.sourceName) (\(count))"
        case .empty:
            return "\(report.sourceName) (0)"
        case .networkError:
            return String(localized: "\(report.sourceName) 重试")
        case .ruleError:
            return String(localized: "\(report.sourceName) 异常")
        case .requiresAuthOrVerification:
            return String(localized: "\(report.sourceName) 验证")
        case .requiresPayment:
            return String(localized: "\(report.sourceName) 付费")
        }
    }

    private var tintColor: Color {
        switch status {
        case .running:
            return .blue
        case .success:
            return .green
        case .empty:
            return .secondary
        case .networkError:
            return .orange
        case .ruleError:
            return .red
        case .requiresAuthOrVerification:
            return .purple
        case .requiresPayment:
            return .yellow
        }
    }
}

private struct SearchOriginsSheet<Detail: View>: View {
    @Environment(\.dismiss) private var dismiss
    let book: SearchBookItem
    var onSelectCandidate: ((SearchBookItem) -> Void)? = nil
    let detailFactory: (SearchBookItem) -> Detail
    @State private var candidates: [SearchBookItem]
    @State private var selectedCandidate: SearchBookItem?

    init(
        book: SearchBookItem,
        candidates: [SearchBookItem],
        onSelectCandidate: ((SearchBookItem) -> Void)? = nil,
        detailFactory: @escaping (SearchBookItem) -> Detail
    ) {
        self.book = book
        self.onSelectCandidate = onSelectCandidate
        self.detailFactory = detailFactory
        _candidates = State(initialValue: candidates)
    }

    private func bookScore(of candidate: SearchBookItem) -> Int {
        SourceScoreStore.shared.bookScore(
            origin: candidate.sourceID,
            name: candidate.bookName,
            author: candidate.author ?? ""
        )
    }

    private func rate(_ candidate: SearchBookItem, score: Int) {
        SourceScoreStore.shared.setBookScore(
            origin: candidate.sourceID,
            name: candidate.bookName,
            author: candidate.author ?? "",
            score: score
        )
        candidates = sortedSearchOrigins(candidates)
    }

    var body: some View {
        CompatibleNavigationRoot {
            List {
                Section {
                    VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                        Text(book.bookName)
                            .font(.headline)
                        if let author = book.author, !author.isEmpty {
                            Text("作者：\(author)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, AppSpacing.xSmall)
                } header: {
                    Text("书籍信息")
                }

                Section {
                    ForEach(candidates, id: \.stableID) { candidate in
                        Button {
                            onSelectCandidate?(candidate)
                            selectedCandidate = candidate
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                                    HStack(spacing: 6) {
                                        Text(candidate.sourceName)
                                            .appFont(size: 15, weight: .medium)
                                            .foregroundStyle(.primary)

                                        if bookScore(of: candidate) != 0 {
                                            Image(systemName: bookScore(of: candidate) > 0 ? "hand.thumbsup.fill" : "hand.thumbsdown.fill")
                                                .font(.system(size: 11))
                                                .foregroundStyle(bookScore(of: candidate) > 0 ? XiangseStyle.accent : Color.secondary)
                                                .accessibilityLabel(bookScore(of: candidate) > 0 ? String(localized: "已标为好源") : String(localized: "已标为差源"))
                                        }

                                        if candidate.sourceID == book.sourceID {
                                            Text("当前默认")
                                                .appFont(size: 10, weight: .medium)
                                                .foregroundStyle(XiangseStyle.readerAccent)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1)
                                                .background(XiangseStyle.readerAccent.opacity(0.12))
                                                .clipShape(Capsule())
                                        }
                                    }

                                    if let lastChapter = candidate.lastChapterTitle, !lastChapter.isEmpty {
                                        Text("最新：\(lastChapter)")
                                            .appFont(size: 13)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    HStack(spacing: AppSpacing.small) {
                                        if let category = candidate.category, !category.isEmpty {
                                            Text(category)
                                                .appFont(size: 11)
                                                .foregroundStyle(.secondary)
                                        }
                                        if let status = candidate.status, !status.isEmpty {
                                            Text(status)
                                                .appFont(size: 11)
                                                .foregroundStyle(.secondary)
                                        }
                                        if let wordCount = candidate.wordCount, !wordCount.isEmpty {
                                            Text(wordCount)
                                                .appFont(size: 11)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                Spacer()
                            }
                            .padding(.vertical, AppSpacing.xSmall)
                        }
                        .buttonStyle(AppRowHighlightButtonStyle())
                        .contextMenu {
                            Button {
                                rate(candidate, score: bookScore(of: candidate) > 0 ? 0 : 1)
                            } label: {
                                Label(bookScore(of: candidate) > 0 ? String(localized: "取消好评") : String(localized: "标为好源"), systemImage: "hand.thumbsup")
                            }
                            Button {
                                rate(candidate, score: bookScore(of: candidate) < 0 ? 0 : -1)
                            } label: {
                                Label(bookScore(of: candidate) < 0 ? String(localized: "取消差评") : String(localized: "标为差源"), systemImage: "hand.thumbsdown")
                            }
                        }
                    }
                } header: {
                    Text("可选书源来源（共 \(candidates.count) 个）")
                }
            }
            .compatibleNavigationDestination(item: $selectedCandidate, destination: detailFactory)
            .listStyle(.insetGrouped)
            .navigationTitle("选择书源")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        dismiss()
                    }
                }
            }
        }
    }
}

private struct FlexibleTagLayout<Content: View>: View {
    let tags: [String]
    let content: (String) -> Content

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 72, maximum: 156), spacing: 8, alignment: .leading)],
            alignment: .leading,
            spacing: 8
        ) {
            ForEach(Array(tags.enumerated()), id: \.offset) { _, tag in
                content(tag)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
