//
//  DiscoverView.swift
//  mtsk
//
//  Created by Codex on 2026/3/20.
//

import SwiftUI

struct DiscoverView<Detail: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @EnvironmentObject private var container: DependencyContainer
    @EnvironmentObject private var authCoordinator: SourceAuthenticationCoordinator
    @ObservedObject var viewModel: DiscoverViewModel
    @State private var activeLoadTask: Task<Void, Never>?
    @State private var availableWidth: CGFloat = WindowMetrics.current.width
    @State private var categoryLayoutCache = DiscoverCategoryLayoutCache()
    @State private var highlightCache = DiscoverHighlightCache()
    @State private var isCategoriesExpanded = false
    @State private var expandedCategoryDimensions: Set<String> = []
    @State private var isControlsSheetPresented = false
    @State private var pendingExploreControl: ExploreControlSelection?
    @State private var sourceSheet: (id: UUID, alias: String)?
    @State private var settingsSourceAlias: String?
    /// 灯下发现页的缓存代次：下拉刷新、登录面板关闭后加一，让精选 / 分类 / 榜单重新取数。
    @State private var dengxiaReloadKey = 0
    let bottomSafeAreaInset: CGFloat
    let onManageSources: () -> Void
    let onOpenSourceSettings: (String) -> Void
    let onSearch: (String, String?) -> Void
    let detailFactory: (SearchBookItem) -> Detail

    private var accent: Color { appearance.accent }
    /// 筛选区超过这么多行才折叠（香色默认全部展开）。
    private let collapsedRowLimit = 2

    init(
        viewModel: DiscoverViewModel,
        bottomSafeAreaInset: CGFloat,
        onManageSources: @escaping () -> Void,
        onOpenSourceSettings: @escaping (String) -> Void,
        onSearch: @escaping (String, String?) -> Void,
        detailFactory: @escaping (SearchBookItem) -> Detail
    ) {
        self.viewModel = viewModel
        self.bottomSafeAreaInset = bottomSafeAreaInset
        self.onManageSources = onManageSources
        self.onOpenSourceSettings = onOpenSourceSettings
        self.onSearch = onSearch
        self.detailFactory = detailFactory
    }

    var body: some View {
        VStack(spacing: 0) {
            if appearance.showsSourceBar { blackHoleSourceBar }
            // 图书瀑布流列表与流式分类容器 (可完整原生滑动，绝不锁屏)
            ScrollView {
                Group {
                    if appearance.usesCuratedHome {
                        DengxiaDiscoverHome(
                            viewModel: viewModel,
                            sourceName: currentSourceName,
                            detailFactory: detailFactory,
                            onSwitchSource: { viewModel.isSourceSheetPresented = true },
                            onOpenSourceSettings: { alias in
                                guard !authCoordinator.isPrompting, !isControlsSheetPresented,
                                      settingsSourceAlias == nil else { return }
                                settingsSourceAlias = alias
                                onOpenSourceSettings(alias)
                            },
                            onOpenControls: viewModel.selectedSource != nil && !viewModel.exploreControls.isEmpty
                                ? { isControlsSheetPresented = true } : nil,
                            notice: viewModel.exploreControlNotice,
                            reloadKey: dengxiaReloadKey
                        )
                    } else {
                        discoverContent
                    }
                }
                .padding(.bottom, bottomSafeAreaInset)
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .accessibilityIdentifier("discover.scroll")
            .scrollViewRefreshable {
                await viewModel.refreshCurrentSource()
                dengxiaReloadKey += 1
            }
        }
        .background(appearance.hasTransparentPageBackground ? Color.clear : InkPaper.pageCanvas)
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: DiscoverWidthPreferenceKey.self, value: geo.size.width)
            }
        )
        .onPreferenceChange(DiscoverWidthPreferenceKey.self) { newWidth in
            if newWidth > 0 && abs(availableWidth - newWidth) > 1 {
                availableWidth = newWidth
            }
        }
        .task {
            if let settingsSourceAlias, settingsSourceAlias == viewModel.selectedSource?.alias {
                self.settingsSourceAlias = nil
                await viewModel.refreshCurrentSource()
                dengxiaReloadKey += 1
            } else {
                settingsSourceAlias = nil
                await viewModel.activateAndLoadIfNeeded()
            }
        }
        .onDisappear {
            activeLoadTask?.cancel()
            activeLoadTask = nil
            viewModel.cancelActiveLoads()
        }
        .ignoresSafeArea(.keyboard)
        .onChangeCompat(of: viewModel.selectedSource?.alias) { _ in
            expandedCategoryDimensions.removeAll()
        }
        .onChangeCompat(of: authCoordinator.pending?.id) { _ in
            // 登录面板里的「书源设置」等按钮会改源变量；面板关闭后按新设置重新生成发现分类。
            if let request = authCoordinator.pending {
                sourceSheet = (request.id, request.source.alias)
            } else if let closed = sourceSheet {
                sourceSheet = nil
                guard closed.alias == viewModel.selectedSource?.alias else { return }
                if authCoordinator.discoveryRefreshRequestID == closed.id {
                    startLoad { await viewModel.refreshCurrentSource() }
                } else if authCoordinator.discoveryResumeRequestID != closed.id { return }
                dengxiaReloadKey += 1
            }
        }
        .sheet(isPresented: $isControlsSheetPresented, onDismiss: runPendingExploreControl) {
            controlsSheet
        }
        .pageLifecycleLog("DiscoverView") {
            "source=\(viewModel.selectedSource?.alias ?? "nil") items=\(viewModel.items.count) loading=\(viewModel.isLoading)"
        }
    }

    private var discoverContent: some View {
        VStack(alignment: .leading, spacing: 0) {
            if appearance.placesTabBarAboveSourceActions { topTabBar }
            sourceActionBar
            XBSCommunityEntryBar(alias: viewModel.selectedSource?.alias, detailFactory: detailFactory)
            if !appearance.placesTabBarAboveSourceActions { topTabBar }

            if let notice = viewModel.exploreControlNotice {
                DiscoverSourceNotice(text: notice)
                    .padding(.horizontal, AppSpacing.standard)
                    .padding(.top, AppSpacing.small)
                    .onTapGesture { viewModel.clearExploreControlNotice() }
            }

            if !viewModel.activeEntries.isEmpty,
               !viewModel.sourceActionTabs.isEmpty || !appearance.canShowEntriesAsTabs || !showsEntriesAsTabs {
                categoryFlowLayout
                Divider()
                    .overlay(Color(.separator).opacity(0.3))
                    .inkHairlineIfRefined()
            }

            if let hintText = userFacingHintText {
                DiscoverSourceNotice(text: hintText)
                    .padding(.horizontal, AppSpacing.standard)
                    .padding(.top, 10)
            }

            if appearance.showsNoSourcePrompt, viewModel.selectedSource == nil, !viewModel.isLoading, viewModel.items.isEmpty {
                AppPageStateView(kind: .empty, title: String(localized: "未选择书源"), systemImage: "books.vertical",
                                 actionTitle: String(localized: "管理书源"), action: onManageSources)
                    .padding(.top, 28)
            } else {
                bookFeed
            }
        }
    }

    private var bookFeed: some View {
        DiscoverBookFeedSection(
            items: viewModel.items,
            isLoading: viewModel.isLoading,
            errorMessage: viewModel.errorMessage,
            emptyMessage: emptyFeedMessage,
            isLoadingMore: viewModel.isLoadingMore,
            canLoadMore: viewModel.canLoadMore,
            detailFactory: detailFactory,
            onLoadMore: { await viewModel.loadMore() },
            onReachEnd: { await viewModel.loadMoreIfNeeded(currentItem: $0) },
            onRetry: { startLoad { await viewModel.retryCurrentEntry() } },
            secondaryActionTitle: String(localized: "尝试其他书源"),
            onSecondaryAction: { viewModel.isSourceSheetPresented = true }
        )
        .id(viewModel.bookListIdentity)
        .padding(.top, AppSpacing.xSmall)
        .padding(.bottom, AppSpacing.large)
    }

    private var blackHoleSourceBar: some View {
        let source = viewModel.selectedSource
        return HStack(spacing: 12) {
            Button {
                viewModel.isSourceSheetPresented = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "books.vertical")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(InkPaper.accent)
                        .frame(width: 36, height: 36)
                        .background(InkPaper.accentSoft, in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        if source != nil {
                            Text("当前书源").appFont(size: 11).foregroundStyle(InkPaper.inkSecondary)
                        }
                        Text(source == nil ? String(localized: "选择书源") : currentSourceName)
                            .appFont(size: 16, weight: .semibold)
                            .foregroundStyle(InkPaper.ink)
                            .lineLimit(1)
                    }
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(InkPaper.accent)
                }
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityHint("切换书源")
            .accessibilityIdentifier("discover.source.\(source?.alias ?? "none")")

            DiscoverSourceLoginButton(source: source, container: container,
                                      viewModel: viewModel, authCoordinator: authCoordinator) { source in
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle").accessibilityHidden(true)
                    SourceLoginStatusLabel(source: source, compact: true)
                }
                .appFont(size: 13, weight: .medium)
                .foregroundStyle(InkPaper.accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Capsule().fill(InkPaper.accentSoft))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .layoutPriority(1)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 13).fill(InkPaper.surface))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(InkPaper.hairline, lineWidth: 1).allowsHitTesting(false))
        .padding(.horizontal, AppSpacing.standard)
        .padding(.vertical, 8)
    }

    /// 登录入口在顶栏（替代原「切换」按钮，点书源名即可切换），书源详情移到书源管理；
    /// 这里只剩书源自带的筛选控件，没有控件就整条不显示。
    @ViewBuilder
    private var sourceActionBar: some View {
        if viewModel.selectedSource != nil, !viewModel.exploreControls.isEmpty {
            HStack(spacing: AppSpacing.standard) {
                Button {
                    AppHaptics.selection()
                    isControlsSheetPresented = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                        Text(controlsSummary)
                            .lineLimit(1)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityIdentifier("discover.source.controls")
                Spacer(minLength: 0)
            }
            .appFont(size: 14, weight: .medium)
            .foregroundStyle(accent)
            .buttonStyle(AppPressableButtonStyle())
            .padding(.horizontal, AppSpacing.standard)
            Divider()
        }
    }

    /// 入口上显示当前已选条件，例如「男频 · 小说 · 聚合搜索」；没有可摘要的值就只显示「筛选」。
    private var controlsSummary: String {
        let values = viewModel.exploreControls
            .filter { $0.kind == .select || $0.kind == .toggle }
            .compactMap { $0.displayValue(infoMap: viewModel.exploreInfo) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !values.isEmpty else { return String(localized: "筛选") }
        return values.prefix(3).joined(separator: " · ")
    }

    /// 书源自带的控件（搜索、刷新、登录、各类下拉）放在底部弹窗里，页面本身只留列表。
    /// 下拉选择后保持打开、立刻刷新下面的书；按钮和文本提交后自动收起，结果直接可见。
    private var controlsSheet: some View {
        CompatibleNavigationRoot {
            ScrollView {
                DiscoverExploreControlsView(
                    items: viewModel.exploreControls,
                    infoMap: viewModel.exploreInfo,
                    isBusy: viewModel.isRunningExploreControl,
                    usesPairedControls: appearance.pairsExploreControls
                ) { item, value, drafts in
                    guard let sourceID = viewModel.selectedSource?.alias else { return }
                    let selection = ExploreControlSelection(sourceID: sourceID, item: item, value: value, drafts: drafts)
                    let closesSheet = item.kind == .button || (item.kind == .text && item.action?.isEmpty == false)
                    if closesSheet {
                        pendingExploreControl = selection
                        isControlsSheetPresented = false
                    } else {
                        runExploreControl(selection)
                    }
                }
                .padding(.horizontal, AppSpacing.standard)
                .padding(.vertical, AppSpacing.standard)
            }
            .navigationTitle("筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { isControlsSheetPresented = false }
                }
            }
        }
        .discoverSheetDetents()
    }

    private struct ExploreControlSelection {
        let sourceID: String
        let item: ExploreMenuItem
        let value: String?
        let drafts: [String: String]
    }

    private func runPendingExploreControl() {
        guard let selection = pendingExploreControl else { return }
        pendingExploreControl = nil
        runExploreControl(selection)
    }

    private func runExploreControl(_ selection: ExploreControlSelection) {
        startLoad {
            guard !Task.isCancelled, viewModel.selectedSource?.alias == selection.sourceID,
                  let destination = await viewModel.performExploreControl(selection.item, value: selection.value,
                                                                           textValues: selection.drafts) else { return }
            isControlsSheetPresented = false
            switch destination {
            case .search(let query, let sourceID): onSearch(query, sourceID)
            case .login(let source): DiscoverSourceLogin.open(source, viewModel: viewModel, authCoordinator: authCoordinator)
            }
        }
    }

    // MARK: - Top Tab Bar (一级分类/频道，带青色下划线指示器)
    @ViewBuilder
    private var topTabBar: some View {
        let tabs = resolveTopTabs()
        if !tabs.isEmpty, appearance.tabBarStyle == .accentUnderline {
            blackHoleTopTabBar(tabs)
        } else if !tabs.isEmpty, appearance.tabBarStyle != .classicUnderline {
            inkTopTabBar(tabs)
        } else if !tabs.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 26) {
                    ForEach(tabs) { tab in
                        Button {
                            AppHaptics.selection()
                            tab.action()
                        } label: {
                            VStack(spacing: 6) {
                                Text(tab.title)
                                    .appFont(size: 16)
                                    .foregroundStyle(tab.isSelected ? accent : Color.primary)
                                    .animation(AppMotion.fast, value: tab.isSelected)

                                // 香色频道指示条：短粗红橙条
                                Capsule()
                                    .fill(accent)
                                    .frame(width: 13, height: 3)
                                    .opacity(tab.isSelected ? 1 : 0)
                                    .scaleEffect(x: tab.isSelected ? 1 : 0.2, y: 1)
                                    .animation(AppMotion.standard, value: tab.isSelected)
                            }
                            .frame(minHeight: 36)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(tab.isSelected ? .isSelected : [])
                        .accessibilityIdentifier("discover.\(tab.id)")
                    }
                }
                .padding(.horizontal, AppSpacing.standard)
                .padding(.top, 6)
            }
            Divider()
                .overlay(Color(.separator).opacity(0.35))
        }
    }

    private struct DiscoverTopTabItem: Identifiable {
        let id: String
        let title: String
        let isSelected: Bool
        let action: () -> Void
    }

    private var showsEntriesAsTabs: Bool {
        (2...8).contains(viewModel.categoryEntries.count + viewModel.rankingEntries.count)
    }

    private func resolveTopTabs() -> [DiscoverTopTabItem] {
        if !viewModel.sourceActionTabs.isEmpty {
            return viewModel.sourceActionTabs.map { entry in
                DiscoverTopTabItem(id: "action.\(entry.actionKey)", title: entry.actionKey,
                                   isSelected: viewModel.selectedEntry?.actionKey == entry.actionKey,
                                   action: {
                    guard viewModel.selectedEntry?.actionKey != entry.actionKey else { return }
                    startLoad {
                        await viewModel.loadEntry(entry, allowAutoFallback: false, autoAdvanceFromEmpty: false)
                    }
                })
            }
        }

        let categoryCount = viewModel.categoryEntries.count
        let rankingCount = viewModel.rankingEntries.count

        // 场景 1: 书源具备分类与榜单且总数 <= 8，直接展开为顶栏 Tab（如起点中文网：男频、女频、出版书籍、总排行榜、女频排行榜）
        if showsEntriesAsTabs {
            var tabs: [DiscoverTopTabItem] = []
            for entry in viewModel.categoryEntries {
                let isSelected = viewModel.selectedEntry?.id == entry.id
                tabs.append(
                    DiscoverTopTabItem(
                        id: entry.id,
                        title: entry.label,
                        isSelected: isSelected,
                        action: {
                            handleFilterEntrySelection(entry.id)
                        }
                    )
                )
            }
            for entry in viewModel.rankingEntries {
                let isSelected = viewModel.selectedEntry?.id == entry.id
                tabs.append(
                    DiscoverTopTabItem(
                        id: entry.id,
                        title: entry.label,
                        isSelected: isSelected,
                        action: {
                            handleFilterEntrySelection(entry.id)
                        }
                    )
                )
            }
            return tabs
        }

        // 场景 2: 书源分类/榜单数量较多，提供【分类】与【榜单】大类切换
        if categoryCount > 0 && rankingCount > 0 {
            return [
                DiscoverTopTabItem(
                    id: "mode.category",
                    title: String(localized: "分类"),
                    isSelected: viewModel.currentDiscoverMode == .category,
                    action: {
                        Task { await viewModel.selectDiscoverMode(.category) }
                    }
                ),
                DiscoverTopTabItem(
                    id: "mode.ranking",
                    title: String(localized: "榜单"),
                    isSelected: viewModel.currentDiscoverMode == .ranking,
                    action: {
                        Task { await viewModel.selectDiscoverMode(.ranking) }
                    }
                )
            ]
        }

        return []
    }

    // MARK: - Dot-separated Flow Layout (点分式排版：全部 • 玄幻 • 奇幻 …，每个筛选维度另起一行)
    @ViewBuilder
    private var categoryFlowLayout: some View {
        let layout = categoryLayout(availableWidth: max(availableWidth - 32, 100))
        let highlightedIDs = highlightCache.ids(
            owner: ObjectIdentifier(viewModel),
            revision: viewModel.activeEntriesRevision,
            selected: viewModel.selectedEntry,
            entries: viewModel.activeEntries
        )
        if appearance == .classic || appearance == .ink {
            VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                ForEach(layout.dimensions) { dimension in
                    categoryDimension(dimension, highlightedIDs: highlightedIDs, groupTails: layout.tails)
                }
            }
            .padding(.horizontal, AppSpacing.standard)
            .padding(.vertical, AppSpacing.standard)
        } else {
            wrappedCategoryLayout(layout, highlightedIDs: highlightedIDs)
        }
    }

    private func categoryDimension(
        _ dimension: DiscoverCategoryLayout.Dimension,
        highlightedIDs: Set<String>,
        groupTails: Set<String>
    ) -> some View {
        let expanded = expandedCategoryDimensions.contains(dimension.id)
        return VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
            if expanded {
                ForEach(dimension.rows, id: \.first?.id) { row in
                    HStack(spacing: 0) {
                        categoryOptions(row, highlightedIDs: highlightedIDs, groupTails: groupTails,
                                        collapsingDimensionID: dimension.id)
                        if row.last?.id == dimension.options.last?.id {
                            Spacer(minLength: AppSpacing.xSmall)
                            categoryExpansionButton(dimension.id, expanded: true)
                        }
                    }
                    .frame(minHeight: CategoryFlowMetrics.lineHeight)
                }
            } else {
                HStack(spacing: AppSpacing.xSmall) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 0) {
                            categoryOptions(dimension.options, highlightedIDs: highlightedIDs, groupTails: groupTails)
                        }
                        .padding(.horizontal, 7)
                    }
                    if dimension.rows.count > 1 {
                        categoryExpansionButton(dimension.id, expanded: false)
                    }
                }
                .frame(minHeight: CategoryFlowMetrics.lineHeight)
            }
        }
    }

    private func categoryExpansionButton(_ dimensionID: String, expanded: Bool) -> some View {
        Button {
            if expanded { expandedCategoryDimensions.remove(dimensionID) }
            else { expandedCategoryDimensions.insert(dimensionID) }
        } label: {
            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: DiscoverCategoryLayout.expansionButtonWidth, height: CategoryFlowMetrics.lineHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityLabel(expanded ? "收起这一组筛选" : "展开这一组筛选")
        .accessibilityIdentifier("discover.categoryDimension.\(dimensionID)")
    }

    private func categoryOptions(
        _ entries: [DiscoverFilterEntry], highlightedIDs: Set<String>, groupTails: Set<String>,
        collapsingDimensionID: String? = nil
    ) -> some View {
        ForEach(entries, id: \.id) { (entry: DiscoverFilterEntry) in
            let isSelected = highlightedIDs.contains(entry.id)
            Button {
                AppHaptics.selection()
                handleFilterEntrySelection(entry.id, collapsingDimensionID: collapsingDimensionID)
            } label: {
                Text(entry.label)
                    .font(.system(size: CategoryFlowMetrics.fontSize,
                                  weight: appearance == .ink && isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? accent : Color.skin(.filterText))
                    .lineLimit(1)
                    .background {
                        if appearance == .ink, isSelected {
                            Capsule(style: .continuous)
                                .fill(InkPaper.accentSoft)
                                .padding(.horizontal, -7)
                                .padding(.vertical, -5)
                        }
                    }
                    .animation(AppMotion.fast, value: isSelected)
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityAddTraits(isSelected ? .isSelected : [])

            if !groupTails.contains(entry.id) {
                Text("•")
                    .appFont(size: 13)
                    .foregroundStyle(Color.skin(.filterDot))
                    .padding(.horizontal, CategoryFlowMetrics.dotPadding)
                    .accessibilityHidden(true)
            }
        }
    }

    private func wrappedCategoryLayout(
        _ layout: DiscoverCategoryLayout.Result, highlightedIDs: Set<String>
    ) -> some View {
        let allRows = layout.rows
        let visibleRows: [[DiscoverFilterEntry]]
        let isLargeList = allRows.count > collapsedRowLimit + 1

        if isLargeList && !isCategoriesExpanded {
            var prefixRows = Array(allRows.prefix(collapsedRowLimit))
            if let selected = viewModel.selectedEntry,
               !prefixRows.contains(where: { $0.contains(where: { $0.id == selected.id }) }),
               let rowWithSelected = allRows.first(where: { $0.contains(where: { $0.id == selected.id }) }) {
                prefixRows.append(rowWithSelected)
            }
            visibleRows = prefixRows
        } else {
            visibleRows = allRows
        }

        return VStack(alignment: .leading, spacing: 19) {
            if isLargeList {
                Menu {
                    ForEach(viewModel.activeEntries) { entry in
                        Button { handleFilterEntrySelection(entry.id) } label: {
                            if highlightedIDs.contains(entry.id) { Label(entry.label, systemImage: "checkmark") }
                            else { Text(entry.label) }
                        }
                    }
                } label: {
                    HStack {
                        Text(viewModel.selectedEntry?.label ?? String(localized: "选择分类"))
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down")
                    }
                    .appFont(size: 14, weight: .medium)
                    .padding(10)
                    .background(Color.skin(.fieldFill), in: RoundedRectangle(cornerRadius: 10))
                }
                .accessibilityIdentifier("discover.categoryPicker")
            }
            ForEach(0..<visibleRows.count, id: \.self) { rowIndex in
                HStack(spacing: 0) {
                    categoryOptions(visibleRows[rowIndex], highlightedIDs: highlightedIDs, groupTails: layout.tails)
                    Spacer(minLength: 0)
                }
            }

            if isLargeList {
                Button {
                    AppHaptics.light()
                    withAnimation(AppMotion.standard) {
                        isCategoriesExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: AppSpacing.xSmall) {
                        Text(isCategoriesExpanded ? String(localized: "收起") : String(localized: "展开全部（共\(viewModel.activeEntries.count)项）"))
                            .appFont(size: 13)
                        Image(systemName: isCategoriesExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .foregroundStyle(XiangseStyle.filterText)
                    .padding(.vertical, 2)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(AppPressableButtonStyle())
            }
        }
        .padding(.horizontal, AppSpacing.standard)
        .padding(.vertical, 14)
        .background(InkPaper.pageCanvas)
    }

    /// 发现页外观（频道栏样式、强调色、是否用精选首页等），取值见 AppComponentAppearanceKinds.swift。
    private var appearance: DiscoverAppearanceKind { DiscoverAppearanceKind.active }
    /// 灯下频道栏：纯文字，选中项墨色、其余淡灰。
    private var plainTextTabs: Bool { appearance.tabBarStyle == .plainText }

    private func blackHoleTopTabBar(_ tabs: [DiscoverTopTabItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                ForEach(tabs) { tab in
                    Button {
                        AppHaptics.selection()
                        tab.action()
                    } label: {
                        Text(tab.title)
                            .appFont(size: 15, weight: tab.isSelected ? .semibold : .regular)
                            .foregroundStyle(tab.isSelected ? InkPaper.accent : InkPaper.inkSecondary)
                            .padding(.horizontal, 8)
                            .frame(minHeight: 44)
                            .overlay(alignment: .bottom) {
                                if tab.isSelected {
                                    Capsule().fill(InkPaper.accent).frame(width: 18, height: 2)
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(tab.isSelected ? .isSelected : [])
                    .accessibilityIdentifier("discover.\(tab.id)")
                }
            }
            .padding(.horizontal, AppSpacing.standard)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(InkPaper.hairline).frame(height: 0.5).allowsHitTesting(false)
        }
    }

    /// 新版频道栏：横向胶囊，选中项墨色实底白字，切换时滑块弹簧移动。
    private func inkTopTabBar(_ tabs: [DiscoverTopTabItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: plainTextTabs ? 2 : 8) {
                ForEach(tabs) { tab in
                    Button {
                        AppHaptics.selection()
                        withAnimation(reduceMotion ? nil : InkPaper.selectionSpring) { tab.action() }
                    } label: {
                        Text(tab.title)
                            .appFont(size: 14.5, weight: tab.isSelected ? .semibold : .medium)
                            .foregroundStyle(plainTextTabs ? (tab.isSelected ? InkPaper.ink : InkPaper.inkTertiary) : (tab.isSelected ? InkPaper.canvas : InkPaper.ink.opacity(0.75)))
                            .padding(.horizontal, plainTextTabs ? 9 : 15)
                            .frame(height: 34)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(plainTextTabs ? AnyShapeStyle(Color.clear) : (tab.isSelected ? AnyShapeStyle(InkPaper.ink) : AnyShapeStyle(InkPaper.fill)))
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AppPressableButtonStyle())
                    .accessibilityAddTraits(tab.isSelected ? .isSelected : [])
                    .accessibilityIdentifier("discover.\(tab.id)")
                }
            }
            .padding(.horizontal, AppSpacing.standard)
            .padding(.vertical, 8)
        }
    }

    /// 折行结果由 `DiscoverCategoryLayoutCache` 按（视图模型、分类版本号、宽度）缓存：
    /// 条目很多的书源（几千个分类）每次 `body` 都全量折行或全量哈希会把主线程占满。
    /// 高亮 ID 同理，见 `highlightCache`（语义说明在 `DiscoverCategoryLayout.effectivelySelectedIDs`）。
    private func categoryLayout(availableWidth: CGFloat) -> DiscoverCategoryLayout.Result {
        categoryLayoutCache.layout(
            owner: ObjectIdentifier(viewModel),
            revision: viewModel.activeEntriesRevision,
            availableWidth: availableWidth,
            entries: viewModel.activeEntries,
            fontSize: CategoryFlowMetrics.fontSize,
            dotPadding: CategoryFlowMetrics.dotPadding
        )
    }

    private var currentSourceName: String {
        let name = viewModel.selectedSource?.source.sourceName
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? String(localized: "未选择书源") : name
    }

    private var emptyFeedMessage: String {
        if let label = viewModel.selectedEntry?.label, !label.isEmpty {
            return String(localized: "「\(currentSourceName)」的「\(label)」暂时没有书。")
        }
        return String(localized: "这个书源还没有可浏览的分类。")
    }

    private var userFacingHintText: String? {
        guard let resolution = viewModel.sourceResolution, resolution.fallbackApplied else {
            return nil
        }
        return String(localized: "当前书源不可用，已自动切到 \(currentSourceName)。")
    }

    private func handleFilterEntrySelection(_ entryID: String, collapsingDimensionID: String? = nil) {
        guard let entry = viewModel.activeEntries.first(where: { $0.id == entryID })
                ?? viewModel.categoryEntries.first(where: { $0.id == entryID })
                ?? viewModel.rankingEntries.first(where: { $0.id == entryID }) else {
            return
        }
        if isCategoriesExpanded || collapsingDimensionID != nil {
            withAnimation(AppMotion.standard) {
                isCategoriesExpanded = false
                if let collapsingDimensionID {
                    expandedCategoryDimensions.remove(collapsingDimensionID)
                }
            }
        }
        startLoad {
            await viewModel.loadFilterEntry(
                entry,
                allowAutoFallback: false,
                autoAdvanceFromEmpty: false
            )
        }
    }

    private func startLoad(_ operation: @escaping @MainActor () async -> Void) {
        activeLoadTask?.cancel()
        activeLoadTask = Task {
            await operation()
        }
    }
}

private struct DiscoverWidthPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}


private enum CategoryFlowMetrics {
    static let fontSize: CGFloat = 15
    static let dotPadding: CGFloat = 10
    static let lineHeight: CGFloat = 28
}

private extension View {
    /// iOS 16+ 用半屏/全屏两档；iOS 15 保持系统默认的全屏弹窗。
    @ViewBuilder
    func discoverSheetDetents() -> some View {
        if #available(iOS 16.0, *) {
            presentationDetents([.medium, .large])
        } else {
            self
        }
    }
}

/// 发现页的书源登录入口（顶栏按钮使用）：登录完成后重新加载当前发现分类。
enum DiscoverSourceLogin {
    @MainActor
    static func hasLoginEntry(for storedSource: StoredSource, container: DependencyContainer) -> Bool {
        hasLoginEntry(for: storedSource, accessActionService: container.legadoAccessActionService)
    }

    nonisolated static func hasLoginEntry(
        for storedSource: StoredSource,
        accessActionService: LegadoAccessActionService
    ) -> Bool {
        let source = LegadoExecutionSourceFactory.makeForAuthentication(from: storedSource)
        return accessActionService.hasLoginEntry(for: source)
    }

    @MainActor
    static func open(
        _ source: StoredSource,
        viewModel: DiscoverViewModel,
        authCoordinator: SourceAuthenticationCoordinator
    ) {
        guard !authCoordinator.isPrompting, !viewModel.isSourceSheetPresented,
              viewModel.selectedSource?.alias == source.alias else { return }
        let sourceAlias = source.alias
        let entryID = viewModel.selectedEntry?.id
        authCoordinator.requestLoginAndResume(
            source: source,
            reason: String(localized: "发现页打开书源登录或注册"),
            intent: AuthResumeIntent(
                context: nil,
                action: AuthResumeAction(kind: .reloadDiscoverEntry) { token in
                    guard token.sourceAlias == sourceAlias,
                          viewModel.selectedSource?.alias == sourceAlias,
                          viewModel.selectedEntry?.id == entryID else { return .skipped }
                    await viewModel.refreshCurrentSource()
                    guard viewModel.selectedSource?.alias == sourceAlias,
                          viewModel.selectedEntry?.id == entryID else { return .skipped }
                    return viewModel.errorMessage == nil ? .resumed : .failed
                }
            )
        )
    }
}
