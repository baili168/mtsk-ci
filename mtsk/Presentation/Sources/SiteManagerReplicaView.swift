//
//  SiteManagerReplicaView.swift
//  mtsk
//
//  Created by Codex on 2026/4/18.
//

import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct SiteManagerReplicaView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var viewModel: SourceLibraryViewModel

    @State private var filterState: SiteReplicaStateFilter = .all
    @State private var filterFormat: SiteReplicaFormatFilter = .all
    @State private var filterBarVisible = true
    @State private var searchText = ""
    @State private var appliedSearchText = ""
    @State private var projectionCache = SiteManagerProjectionCache()
    @State private var isImportPresented = false
    @State private var showingSubscriptions = false
    @State private var subscriptionAddressFeed: SourceSubscription?
    @State private var pendingSubscriptionReviewAddress: String?
    @State private var pendingSubscriptionReviewFeedID: UUID?
    @State private var subscriptionDeleteTarget: SourceSubscription?
    @State private var subscriptionRenameTarget: SourceSubscription?
    @State private var subscriptionRenameDraft = ""
    @State private var checkingSubscriptions: Task<Void, Never>?
    @State private var importDraft = SourceImportDraft()
    @State private var isEditingList = false
    @State private var selectedSourceIDs: Set<String> = []
    @State private var toastMessage: String?
    @State private var exportDocument: SourceExportDocument?
    /// 还没弹出保存的导出文件（选了两种书源时有两个，一个接一个弹）。
    @State private var exportQueue: [SourceExportFile] = []
    /// 选中的书源里有香色书源：先问导出成 `.xbs` 还是 JSON。
    @State private var xiangseExportCandidates: [SourceSummary]?
    @State private var isSourceExporterPresented = false
    @State private var deleteConfirmation: SiteDeleteConfirmation?
    @State private var selectedDetailSource: SourceSummary?
    @State private var isCheckSheetPresented = false
    @State private var isSubscriptionReviewPresented = false
    @State private var isDisableSearchFailingConfirmPresented = false
    @State private var isDisableRedundantMirrorsConfirmPresented = false
    @State private var pinnedTopIDs: Set<String> = {
        let saved = UserDefaults.standard.stringArray(forKey: "site_manager_pinned_top_ids") ?? []
        return Set(saved)
    }()

    var body: some View {
        let snapshot = listSnapshot
        let linked = Set(viewModel.subscriptionFeeds.flatMap { $0.members.keys })

        return managementDialogs(ZStack(alignment: .bottom) {
            InkPaper.groupedCanvas
                .ignoresSafeArea()

            VStack(spacing: 0) {
                SiteManagerHeader(
                    totalCount: snapshot.displayedSiteCount,
                    // 与 totalCount 同一范围（当前搜索 / 启用筛选后的结果），不会出现「共 2 个 · 已启用 169」。
                    enabledCount: snapshot.filteredSources.reduce(0) { $0 + ($1.isEnabled ? 1 : 0) },
                    showingSubscriptions: showingSubscriptions,
                    subscriptionCount: viewModel.subscriptionFeeds.count, linkedCount: linked.count,
                    onImport: { if canStartSourceOperation { isImportPresented = true } },
                    onCheckSubscriptions: { _ = startSubscriptionCheck() },
                    onCancelSubscriptionCheck: { checkingSubscriptions?.cancel() },
                    isCheckingSubscriptions: checkingSubscriptions != nil,
                    canCheckSubscriptions: canStartSourceOperation
                        && viewModel.subscriptionFeeds.contains(where: \.isEnabled),
                    moreMenu: { siteMoreMenuContent }
                )

                if !isEditingList {
                    Picker("书源管理", selection: $showingSubscriptions) {
                        Text("我的书源").tag(false)
                        Text("书源订阅").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 16).padding(.vertical, 6)
                    .accessibilityIdentifier("source.manager.tabs")
                }
                if showingSubscriptions {
                    SourceFeedList(library: viewModel,
                                   onAdd: { isImportPresented = true }, onAction: handleSubscriptionAction,
                                   onToggleMember: { source, enabled in
                                       Task { await viewModel.setSourcesEnabled([source], enabled: enabled) }
                                   },
                                   onRefresh: {
                                         if let task = startSubscriptionCheck() { await task.value }
                                   })
                } else {
                    sourceList(snapshot, linked: linked)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .sheet(isPresented: $isImportPresented, onDismiss: {
                importDraft.cancel()
                viewModel.cancelImportPreview()
            }) {
                SourceImportSheet(viewModel: viewModel, draft: importDraft)
            }
            .sheet(item: $subscriptionAddressFeed, onDismiss: {
                guard let address = pendingSubscriptionReviewAddress else { return }
                pendingSubscriptionReviewAddress = nil
                let feedID = pendingSubscriptionReviewFeedID
                pendingSubscriptionReviewFeedID = nil
                Task { @MainActor in
                    await Task.yield()
                    await viewModel.importFromURL(address, subscribeAll: true,
                                                  allowingExistingOwnerFeedID: feedID)
                }
            }) { feed in
                SourceFeedAddressSheet(library: viewModel, feed: feed) { address in
                    pendingSubscriptionReviewAddress = address
                    // Rebinding to an already-known direct file can move the
                    // members to that file's feed ID. Capture the post-bind
                    // owner so the preview exception remains feed-scoped.
                    pendingSubscriptionReviewFeedID = viewModel.subscriptionFeeds.first {
                        $0.address == address && Set($0.members.keys) == Set(feed.members.keys)
                    }?.feedID ?? feed.feedID
                    subscriptionAddressFeed = nil
                }
            }
            .confirmationDialog(subscriptionDeleteTarget.map { "删除订阅“\($0.displayTitle)”？" } ?? "删除订阅？",
                isPresented: Binding(get: { subscriptionDeleteTarget != nil }, set: { if !$0 { subscriptionDeleteTarget = nil } }),
                titleVisibility: .visible) {
                Button("删除订阅", role: .destructive) {
                    guard let target = subscriptionDeleteTarget else { return }
                    subscriptionDeleteTarget = nil
                    Task {
                        do {
                            try await viewModel.unsubscribe(target)
                            showToast("已删除订阅；已安装书源和阅读记录保留")
                        } catch {
                            showToast((error as? ReaderError)?.errorDescription ?? "删除订阅失败，请重试")
                        }
                    }
                }
                Button("取消", role: .cancel) { subscriptionDeleteTarget = nil }
            } message: {
                Text("只移除订阅及成员关联，不会删除已安装书源或阅读记录。")
            }
            .alert("重命名订阅", isPresented: Binding(get: { subscriptionRenameTarget != nil }, set: { if !$0 { subscriptionRenameTarget = nil } })) {
                TextField("订阅名称（留空恢复自动名称）", text: $subscriptionRenameDraft)
                Button("取消", role: .cancel) { subscriptionRenameTarget = nil }
                Button("保存") {
                    guard let target = subscriptionRenameTarget else { return }
                    subscriptionRenameTarget = nil
                    Task {
                        do {
                            try await viewModel.renameSubscription(target, name: SourceSubscription.validCustomName(subscriptionRenameDraft))
                            showToast("订阅名称已保存")
                        } catch {
                            showToast((error as? ReaderError)?.errorDescription ?? "无法修改订阅名称")
                        }
                    }
                }
            } message: {
                Text("名称只影响本机显示，不修改订阅文件；留空则恢复自动名称。")
            }
            .onChangeCompat(of: viewModel.importPreview != nil) { isReady in
                if isReady, !isImportPresented { isImportPresented = true }
            }
            .sourceDetailPresentation(item: $selectedDetailSource, library: viewModel)
            .sheet(isPresented: $isCheckSheetPresented) {
                SiteCheckSheet(viewModel: viewModel, targets: currentCheckTargets)
            }
            .sheet(isPresented: $isSubscriptionReviewPresented) {
                SubscriptionReviewSheet(
                    groups: viewModel.subscriptionReview,
                    isImporting: viewModel.isImporting,
                    onCancel: { viewModel.dismissSubscriptionReview() },
                    onImport: { selections in
                        Task { await viewModel.confirmSubscriptionReview(selections) }
                    }
                )
            }
            .onChangeCompat(of: viewModel.subscriptionReview.isEmpty) { isEmpty in
                if !isEmpty { isSubscriptionReviewPresented = true }
            }
            overlays(snapshot)
        }
        .animation(AppMotion.overlay(reduceMotion: reduceMotion), value: isEditingList)
        .animation(AppMotion.overlay(reduceMotion: reduceMotion), value: viewModel.sourceCheckProgress != nil)
        .hidesNavigationBarCompat())
        .task { await viewModel.loadSources() }
        .task(id: searchText) {
            let query = searchText
            if !query.isEmpty {
                do { try await Task.sleep(nanoseconds: 250_000_000) }
                catch { return }
            }
            guard !Task.isCancelled else { return }
            appliedSearchText = query
        }
        .pageLifecycleLog("SiteManagerReplicaView") {
            "filter=\(filterState.rawValue) displayed=\(snapshot.displayedSiteCount) sources=\(viewModel.sources.count) editing=\(isEditingList)"
        }
    }

    private var canStartSourceOperation: Bool {
        !viewModel.isUpdatingSubscriptions && !viewModel.isImporting && viewModel.importPreview == nil
    }

    private func openFeed(for source: SourceSummary, quick: Bool) {
        guard canStartSourceOperation else { showToast("请先完成当前书源操作"); return }
        guard let feed = viewModel.subscriptionFeeds.first(where: { $0.members[source.alias] != nil })?.scoped(to: source.alias) else {
            showToast("此书源没有更新订阅"); return
        }
        if quick { handleSubscriptionAction(.check(feed)) }
        else { handleSubscriptionAction(.changeAddress(feed)) }
    }

    private func handleSubscriptionAction(_ action: SourceSubscriptionAction) {
        switch action {
        case .check(let feed):
            guard !isImportPresented, subscriptionAddressFeed == nil, canStartSourceOperation else { return }
            Task { @MainActor in
                await viewModel.checkSubscriptionInPlace(feed)
            }
        case .changeAddress(let feed):
            subscriptionAddressFeed = feed
        case .copyAddress(let feed):
            UIPasteboard.general.string = feed.address
            showToast("已复制订阅地址")
        case .rename(let feed, let name):
            subscriptionRenameDraft = name ?? ""
            subscriptionRenameTarget = feed
        case .delete(let feed):
            subscriptionDeleteTarget = feed
        }
    }

    private func sourceList(_ snapshot: ListSnapshot, linked: Set<String>) -> some View {
                // 宽屏上过滤栏与列表一起限制宽度并居中；手机上无变化。
                VStack(spacing: 0) {
                    if filterBarVisible {
                        SiteManagerFilterPanel(
                        filterState: $filterState,
                        filterFormat: $filterFormat,
                        formatCounts: projectionCache.formatCounts(
                            owner: ObjectIdentifier(viewModel), revision: viewModel.sourcesRevision,
                            sources: viewModel.sources, state: filterState, query: appliedSearchText
                        ),
                        searchText: $searchText,
                        isEditingList: isEditingList,
                        selectedCount: snapshot.filteredSources.reduce(0) { $0 + (selectedSourceIDs.contains($1.id) ? 1 : 0) },
                        onExitEditing: {
                            withAnimation(AppMotion.overlay(reduceMotion: reduceMotion)) {
                                isEditingList = false
                                selectedSourceIDs.removeAll()
                            }
                        }
                        )
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }

                    if snapshot.displayedSiteCount == 0 && viewModel.sources.isEmpty {
                        emptySourceState
                    } else {
                        SiteManagerTableView(
                            sections: snapshot.sectionModels,
                            isEditingList: isEditingList,
                            selectedSourceIDs: selectedSourceIDs,
                            pinnedTopIDs: pinnedTopIDs,
                            searchFailingAliases: viewModel.searchFailingAliases,
                            sourceSubscriptionCounts: viewModel.sourceSubscriptionCandidateCounts,
                            subscribedAliases: linked,
                            bottomPadding: siteListBottomPadding,
                            onTap: { summary in
                                guard selectedDetailSource == nil else { return }
                                selectedDetailSource = summary
                            },
                            onToggleEnabled: { source in
                                Task { await viewModel.setSourcesEnabled([source], enabled: !source.isEnabled) }
                            },
                            onLongPress: { source in
                                if !isEditingList {
                                    withAnimation(AppMotion.overlay(reduceMotion: reduceMotion)) {
                                        isEditingList = true
                                        selectedSourceIDs.insert(source.id)
                                    }
                                }
                            },
                            onManage: { openFeed(for: $0, quick: false) },
                            onTogglePin: { toggleToTop(for: $0) },
                            onDelete: { requestDelete(sources: [$0], title: "删除书源") },
                            onShare: { source in
                                exportSources([source])
                            },
                            onUpdate: { openFeed(for: $0, quick: true) },
                            onToggleSelection: { source in
                                toggleSelection(for: source)
                            },
                            onScrollDirectionChange: { down in
                                withAnimation(AppMotion.standard) {
                                    filterBarVisible = !down
                                }
                            }
                        )
                    }
                }
                .appReadableListWidth()
    }

    @ViewBuilder private func overlays(_ snapshot: ListSnapshot) -> some View {
            if isEditingList {
                SiteListBatchActionBar(
                    selectedCount: snapshot.filteredSources.reduce(0) { count, source in
                        count + (selectedSourceIDs.contains(source.id) ? 1 : 0)
                    },
                    totalCount: snapshot.filteredSources.count,
                    isChecking: viewModel.isCheckingSources,
                    checkProgress: viewModel.isCheckingSources ? viewModel.sourceCheckProgress : nil,
                    onCancel: {
                        withAnimation(AppMotion.overlay(reduceMotion: reduceMotion)) {
                            isEditingList = false
                            selectedSourceIDs.removeAll()
                        }
                    },
                    onSelectAll: { selectAllFilteredSources() },
                    onClearSelection: { clearSelectedSources() },
                    onExport: { exportActionTargets() },
                    onFlip: { invertFilteredSourceSelection() },
                    onDelete: { requestDeleteSelectedSources() },
                    onCheck: { checkActionTargets() }
                )
                .padding(.horizontal, 10)
                .padding(.bottom, 14)
                .transition(.appMoveFade(edge: .bottom))
            }

            if !isImportPresented, subscriptionAddressFeed == nil, let progress = viewModel.subscriptionProgress ?? viewModel.importProgress {
                ProgressView(progress)
                    .padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding(.bottom, 26)
            }

            if let toastMessage {
                VStack {
                    Spacer()
                    AppToastBanner(message: toastMessage)
                        .padding(.bottom, 26)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
    }

    private func managementDialogs<Content: View>(_ content: Content) -> some View {
        content
        .confirmationDialog(
            "禁用搜索屡次失败的站点",
            isPresented: $isDisableSearchFailingConfirmPresented,
            titleVisibility: .visible
        ) {
            Button("禁用 \(viewModel.enabledSearchFailingSources.count) 个站点", role: .destructive) {
                Task {
                    await viewModel.disableSearchFailingSources()
                    showToast(viewModel.notice?.message ?? "已禁用")
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(disableSearchFailingMessage)
        }
        .confirmationDialog(
            "整理重复站点",
            isPresented: $isDisableRedundantMirrorsConfirmPresented,
            titleVisibility: .visible
        ) {
            Button("每组保留一个，禁用 \(viewModel.redundantMirrorSources.count) 个", role: .destructive) {
                Task {
                    await viewModel.disableRedundantMirrorSources()
                    showToast(viewModel.notice?.message ?? "已禁用")
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(disableRedundantMirrorsMessage)
        }
        .fileExporter(
            isPresented: $isSourceExporterPresented,
            document: exportDocument,
            contentType: exportDocument?.contentType ?? .json,
            defaultFilename: exportDocument?.suggestedFilename ?? "book-sources.json"
        ) { result in
            switch result {
            case .success:
                if exportQueue.isEmpty {
                    showToast("书源已导出")
                } else {
                    // 下一个文件（另一种格式），等这个保存面板收起再弹。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { presentNextExport() }
                }
            case .failure(let error):
                exportQueue.removeAll()
                showToast("导出失败：\(error.localizedDescription)")
            }
            exportDocument = nil
        }
        .confirmationDialog(
            xiangseExportTitle,
            isPresented: Binding(get: { xiangseExportCandidates != nil }, set: { if !$0 { xiangseExportCandidates = nil } }),
            titleVisibility: .visible
        ) {
            Button("香色 .xbs（推荐，可直接用香色或本 App 打开）") {
                if let sources = xiangseExportCandidates { startExport(sources, xiangseFormat: .xbs) }
                xiangseExportCandidates = nil
            }
            Button("JSON（不加密，便于编辑）") {
                if let sources = xiangseExportCandidates { startExport(sources, xiangseFormat: .json) }
                xiangseExportCandidates = nil
            }
            Button("取消", role: .cancel) { xiangseExportCandidates = nil }
        } message: {
            Text(xiangseExportMessage)
        }
        .alert(item: $deleteConfirmation) { request in
            Alert(
                title: Text(request.title),
                message: Text(request.message),
                primaryButton: .destructive(Text("删除")) {
                    performDelete(ids: request.sourceIDs)
                },
                secondaryButton: .cancel(Text("取消"))
            )
        }
        .overlay(alignment: .bottom) {
            if let notice = viewModel.notice, notice.message != toastMessage {
                AppNoticeView(notice: notice)
                    .padding(.horizontal, AppSpacing.standard)
                    .padding(.bottom, toastMessage == nil ? AppSpacing.small : 72)
                    .allowsHitTesting(false)
                    .transition(.appMoveFade(edge: .bottom))
            }
        }
    }

    private struct ListSnapshot {
        let filteredSources: SiteManagerSourceCollection
        let sectionModels: [SiteManagerSectionModel]

        var displayedSiteCount: Int {
            filteredSources.count
        }
    }

    private var listSnapshot: ListSnapshot {
        let projection = projectionCache.project(
            owner: ObjectIdentifier(viewModel), revision: viewModel.sourcesRevision,
            sources: viewModel.sources, state: filterState, format: filterFormat, query: appliedSearchText, pinned: pinnedTopIDs)
        return ListSnapshot(filteredSources: projection.sources, sectionModels: projection.sections)
    }

    private var filteredSources: [SourceSummary] {
        Array(listSnapshot.filteredSources)
    }

    private func makeFilteredSources() -> SiteManagerSourceCollection {
        SiteManagerSourceCollection(viewModel.sources).filtering(state: filterState, format: filterFormat, query: searchText)
    }

    private func makeSectionModels(from sources: SiteManagerSourceCollection) -> [SiteManagerSectionModel] {
        sources.sectionModels(pinnedTopIDs: pinnedTopIDs)
    }

    private var siteListBottomPadding: CGFloat {
        isEditingList ? 184 : 48
    }

    private var disableRedundantMirrorsMessage: String {
        let targets = viewModel.redundantMirrorSources
        let preview = targets.prefix(3).map(\.name).joined(separator: "、")
        let suffix = targets.count > 3 ? "等" : ""
        return "有 \(viewModel.redundantMirrorGroupCount) 组书源在搜索里返回的结果逐条完全相同，多半是同一个站换了域名。"
            + "每组保留一个，禁用\(preview)\(suffix) \(targets.count) 个，搜索能少等这些页面加载。禁用后可随时在「禁用」里重新启用。"
    }

    private var disableSearchFailingMessage: String {
        let targets = viewModel.enabledSearchFailingSources
        let preview = targets.prefix(3).map(\.name).joined(separator: "、")
        let suffix = targets.count > 3 ? "等" : ""
        return "\(preview)\(suffix)在最近 \(SourceSearchHealthStore.flagThreshold) 次以上的搜索里都没有返回结果，"
            + "每次搜索仍要等它们超时。禁用后可随时在「禁用」里重新启用。"
    }

    /// Swipe, menu and pull share one cancellable operation. A nil selection
    /// always queries the enabled subscriptions in storage, never the visible rows.
    @discardableResult
    private func startSubscriptionCheck(_ feed: SourceSubscription? = nil) -> Task<Void, Never>? {
        guard checkingSubscriptions == nil, canStartSourceOperation, subscriptionAddressFeed == nil,
              !isImportPresented, !Task.isCancelled else { return nil }
        let task = Task { @MainActor in
            defer { checkingSubscriptions = nil }
            if let feed { await viewModel.checkSubscriptionInPlace(feed) }
            else { await viewModel.checkAllSubscriptions() }
        }
        checkingSubscriptions = task
        return task
    }

    @ViewBuilder private var siteMoreMenuContent: some View {
        Button {
            exportActionTargets()
        } label: {
            Label("导出站点", systemImage: "square.and.arrow.up")
        }

        Button {
            isCheckSheetPresented = true
        } label: {
            Label("检测站点", systemImage: "checkmark.shield")
        }

        // 只在确实有这样的源时出现：大多数用户的菜单保持原样。
        if !viewModel.enabledSearchFailingSources.isEmpty {
            Button {
                isDisableSearchFailingConfirmPresented = true
            } label: {
                Label(
                    "禁用失效站点（\(viewModel.enabledSearchFailingSources.count)）",
                    systemImage: "exclamationmark.triangle"
                )
            }
        }

        if !viewModel.redundantMirrorSources.isEmpty {
            Button {
                isDisableRedundantMirrorsConfirmPresented = true
            } label: {
                Label(
                    "整理重复站点（\(viewModel.redundantMirrorGroupCount) 组）",
                    systemImage: "square.on.square"
                )
            }
        }

        Button {
            invertEnabledForTargets()
        } label: {
            Label("反转可用性", systemImage: "arrow.triangle.2.circlepath")
        }

        Button {
            withAnimation(AppMotion.overlay(reduceMotion: reduceMotion)) {
                isEditingList.toggle()
                if !isEditingList {
                    selectedSourceIDs.removeAll()
                }
            }
        } label: {
            Label(
                isEditingList ? String(localized: "退出批量选择") : String(localized: "批量选择"),
                systemImage: isEditingList ? "checkmark.circle.fill" : "checkmark.circle"
            )
        }

        Divider()

        Button(role: .destructive) {
            requestDeleteSelectedSources()
        } label: {
            Label("删除被选中站点", systemImage: "trash")
        }

        Button(role: .destructive) {
            requestDeleteDisabledSources()
        } label: {
            Label("删除被禁用站点", systemImage: "trash.slash")
        }

        Button(role: .destructive) {
            deleteConfirmation = SiteDeleteConfirmation(
                title: "重置站点",
                message: "将删除全部 \(viewModel.sources.count) 个站点并清除对应置顶状态。书架、阅读进度和已下载内容会保留；联网阅读需重新导入书源。此操作无法撤销。",
                sourceIDs: Set(viewModel.sources.map(\.id))
            )
        } label: {
            Label("重置站点", systemImage: "arrow.counterclockwise")
        }
    }

    private var emptySourceState: some View {
        AppPageStateView(
            kind: .empty,
            title: viewModel.sources.isEmpty ? "还没有站点" : "没有匹配的站点",
            message: viewModel.sources.isEmpty
                ? "请从本地文件或 URL 导入站点，导入后会显示在这里。"
                : "请调整搜索条件或启用状态筛选。",
            systemImage: "books.vertical",
            actionTitle: viewModel.sources.isEmpty ? "导入站点" : nil,
            action: viewModel.sources.isEmpty ? { isImportPresented = true } : nil,
            actionAccessibilityIdentifier: "source.import.empty.button"
        )
        .frame(maxWidth: .infinity, minHeight: 300)
    }

    private func toggleToTop(for source: SourceSummary) {
        if pinnedTopIDs.contains(source.id) {
            pinnedTopIDs.remove(source.id)
            showToast("已取消置顶")
        } else {
            pinnedTopIDs.insert(source.id)
            showToast("已置顶站点")
        }
        UserDefaults.standard.set(Array(pinnedTopIDs), forKey: "site_manager_pinned_top_ids")
    }

    private func invertEnabledForTargets() {
        let targets: [SourceSummary]
        if isEditingList {
            targets = selectedRealSources
        } else {
            targets = Array(listSnapshot.filteredSources)
        }
        guard !targets.isEmpty else {
            showToast("当前没有可操作的站点")
            return
        }
        Task {
            for source in targets {
                await viewModel.setSourcesEnabled([source], enabled: !source.isEnabled)
            }
            showToast("已反转 \(targets.count) 个站点的可用性")
        }
    }

    private func toggleSelection(for source: SourceSummary) {
        toggleSelection(for: source.id)
    }

    private func toggleSelection(for id: String) {
        withAnimation(AppMotion.overlay(reduceMotion: reduceMotion)) {
            if selectedSourceIDs.contains(id) {
                selectedSourceIDs.remove(id)
            } else {
                selectedSourceIDs.insert(id)
            }
        }
    }

    private var selectedRealSources: [SourceSummary] {
        selectedRealSources(in: filteredSources)
    }

    private func selectedRealSources(in sources: [SourceSummary]) -> [SourceSummary] {
        sources.filter { selectedSourceIDs.contains($0.id) }
    }

    private var currentExportTargets: [SourceSummary] {
        isEditingList ? selectedRealSources : filteredSources
    }

    /// Single bottom container for check UI. Exactly one card renders from
    /// the coordinator display state: parallel progress/toast/resume props
    /// only feed content, never compete.
    @ViewBuilder
    private var checkDisplayCard: some View {
        switch viewModel.checkDisplay {
        case .idle:
            EmptyView()
        case .running, .paused, .cancelling:
            if let checkProgress = viewModel.sourceCheckProgress {
                VStack(spacing: AppSpacing.small) {
                    Spacer()
                    SiteCheckProgressBanner(progress: checkProgress)
                        .padding(.horizontal, 14)
                        .allowsHitTesting(false)
                    HStack(spacing: AppSpacing.small) {
                        if viewModel.isCheckPaused {
                            Button("继续") { viewModel.resumeCheck() }
                                .buttonStyle(SiteCheckControlButtonStyle())
                            Button("取消", role: .cancel) { viewModel.cancelCheck() }
                                .buttonStyle(SiteCheckControlButtonStyle())
                        } else if !checkProgress.isFinished {
                            Button("暂停") { viewModel.pauseCheck() }
                                .buttonStyle(SiteCheckControlButtonStyle())
                            Button("取消", role: .cancel) { viewModel.cancelCheck() }
                                .buttonStyle(SiteCheckControlButtonStyle())
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 28)
                }
            }
        case .completed(_, let passed, let failed, let timeout, let skipped, let cancelled, let disabled):
            let total = passed + failed + timeout + skipped + cancelled
            checkResultCard(
                title: checkCompletionTitle(
                    total: total, passed: passed, failed: failed,
                    timeout: timeout, skipped: skipped, cancelled: cancelled,
                    disabled: disabled
                ),
                primaryTitle: nil,
                primaryAction: nil,
                dismissTitle: "关闭"
            )
        case .cancelled(_, let done, let total):
            checkResultCard(
                title: "已取消检测（\(done)/\(total)）",
                primaryTitle: "继续剩余",
                primaryAction: {
                    Task { await viewModel.resumePendingCheck() }
                },
                dismissTitle: "关闭"
            )
        case .resumable(_, let remaining):
            checkResultCard(
                title: viewModel.resumableCheckLine ?? "上次检测未完成（剩余 \(remaining) 个）",
                primaryTitle: "继续",
                primaryAction: {
                    Task { await viewModel.resumePendingCheck() }
                },
                dismissTitle: "关闭"
            )
        }
    }

    private func checkCompletionTitle(
        total: Int, passed: Int, failed: Int,
        timeout: Int, skipped: Int, cancelled: Int, disabled: Int
    ) -> String {
        var segments = ["检测完成 \(total) 个", "通过 \(passed)", "失败 \(failed)"]
        if timeout > 0 {
            segments.append("超时 \(timeout)")
        }
        if skipped > 0 {
            segments.append("跳过 \(skipped)")
        }
        if cancelled > 0 {
            segments.append("取消 \(cancelled)")
        }
        var text = segments.joined(separator: "，")
        if disabled > 0 {
            text += "，已自动禁用 \(disabled) 个"
        }
        return text
    }

    private func checkResultCard(
        title: String,
        primaryTitle: String?,
        primaryAction: (() -> Void)?,
        dismissTitle: String
    ) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 6) {
                Text(title)
                    .appFont(size: 12, weight: .semibold)
                    .foregroundStyle(Color.primary)
                    .lineLimit(3)
                Spacer(minLength: 8)
                if let primaryTitle, let primaryAction {
                    Button(primaryTitle, action: primaryAction)
                        .appFont(size: 12, weight: .semibold)
                        .foregroundStyle(Color.teal)
                }
                Button(dismissTitle) { viewModel.dismissCheckDisplay() }
                    .appFont(size: 12, weight: .semibold)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Color(uiColor: .systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(AppPalette.hairline, lineWidth: 0.5)
            }
            .appFloatingShadow()
        }
        .padding(.horizontal, 14)
        .padding(.bottom, 28)
    }

    private var currentCheckTargets: [SourceSummary] {
        // Explicit selection (editing) and the disabled tab always run as
        // shown, so banned sources can be re-verified on purpose. Everywhere
        // else already-disabled sources are skipped: re-checking them each
        // batch wastes the budget the auto-disable just saved.
        if isEditingList {
            return selectedRealSources
        }
        if filterState == .disabled {
            return filteredSources
        }
        return filteredSources.filter(\.isEnabled)
    }

    private func selectAllFilteredSources() {
        withAnimation(AppMotion.overlay(reduceMotion: reduceMotion)) {
            selectedSourceIDs = Set(filteredSources.map(\.id))
        }
        if filteredSources.isEmpty {
            showToast("当前筛选下没有可选择书源")
        }
    }

    private func clearSelectedSources() {
        withAnimation(AppMotion.overlay(reduceMotion: reduceMotion)) {
            selectedSourceIDs.removeAll()
        }
    }

    private func invertFilteredSourceSelection() {
        let visibleIDs = Set(filteredSources.map(\.id))
        guard !visibleIDs.isEmpty else {
            showToast("当前筛选下没有可反选书源")
            return
        }

        withAnimation(AppMotion.overlay(reduceMotion: reduceMotion)) {
            let selectedVisibleIDs = selectedSourceIDs.intersection(visibleIDs)
            selectedSourceIDs.subtract(visibleIDs)
            selectedSourceIDs.formUnion(visibleIDs.subtracting(selectedVisibleIDs))
        }
    }

    private func exportActionTargets() {
        exportSources(currentExportTargets)
    }

    private func exportSources(_ sources: [SourceSummary]) {
        guard !sources.isEmpty else {
            showToast(isEditingList ? "请先长按并选中书源" : "没有可导出的书源")
            return
        }

        if sources.contains(where: { $0.format == .xiangse }) {
            xiangseExportCandidates = sources
        } else {
            startExport(sources, xiangseFormat: .xbs)
        }
    }

    private var xiangseExportTitle: String { "导出香色书源" }

    private var xiangseExportMessage: String {
        let sources = xiangseExportCandidates ?? []
        let xiangse = sources.filter { $0.format == .xiangse }.count
        let legado = sources.count - xiangse
        return legado > 0
            ? "选中了香色书源 \(xiangse) 个、阅读书源 \(legado) 个，会分别导出两个文件（阅读书源为 JSON）。"
            : "选中了香色书源 \(xiangse) 个。"
    }

    /// 每种书源一个文件，逐个弹出保存。
    private func startExport(_ sources: [SourceSummary], xiangseFormat: SourceExportBuilder.XiangseFormat) {
        Task {
            do {
                let loaded = try await viewModel.loadSourcesForAction(sources)
                exportQueue = try SourceExportBuilder.files(for: loaded, xiangseFormat: xiangseFormat)
                presentNextExport()
            } catch {
                exportQueue.removeAll()
                showToast("导出失败：\(error.localizedDescription)")
            }
        }
    }

    private func presentNextExport() {
        guard !exportQueue.isEmpty else { return }
        exportDocument = SourceExportDocument(file: exportQueue.removeFirst())
        isSourceExporterPresented = true
    }

    private func checkActionTargets() {
        let targets = currentCheckTargets
        guard !targets.isEmpty else {
            showToast(isEditingList ? "请先选中书源" : "当前筛选下没有可检测书源")
            return
        }

        showToast("开始检测 \(targets.count) 个书源")
        Task {
            await viewModel.checkSources(targets, autoDisableInvalid: false)
        }
    }

    private func requestDeleteSelectedSources() {
        let targets = selectedRealSources
        guard !targets.isEmpty else {
            showToast("请先长按并选中书源")
            return
        }
        requestDelete(sources: targets, title: "删除被选中书源")
    }

    private func requestDeleteDisabledSources() {
        let targets = filteredSources.filter { !$0.isEnabled }
        guard !targets.isEmpty else {
            showToast("当前筛选下没有禁用书源")
            return
        }
        requestDelete(sources: targets, title: "删除被禁用书源")
    }

    private func requestDelete(sources: [SourceSummary], title: String) {
        guard !sources.isEmpty else { return }
        let preview = sources.prefix(3).map(\.name).joined(separator: "、")
        let suffix = sources.count > 3 ? "等" : ""
        deleteConfirmation = SiteDeleteConfirmation(
            title: title,
            message: "将删除 \(sources.count) 个书源：\(preview)\(suffix)。此操作不可撤销。",
            sourceIDs: Set(sources.map(\.id))
        )
    }

    private func performDelete(ids: Set<String>) {
        let targets = viewModel.sources.filter { ids.contains($0.id) }
        guard !targets.isEmpty else {
            showToast("书源已不存在")
            return
        }

        Task {
            await viewModel.deleteSources(targets)
            let removedIDs = ids.subtracting(Set(viewModel.sources.map(\.id)))
            pinnedTopIDs.subtract(removedIDs)
            UserDefaults.standard.set(Array(pinnedTopIDs), forKey: "site_manager_pinned_top_ids")
            selectedSourceIDs.subtract(removedIDs)
            if selectedSourceIDs.isEmpty {
                withAnimation(AppMotion.overlay(reduceMotion: reduceMotion)) {
                    isEditingList = false
                }
            }
            showToast(viewModel.notice?.message ?? "删除完成")
        }
    }

    private func showToast(_ message: String) {
        withAnimation(AppMotion.overlay(reduceMotion: reduceMotion)) {
            toastMessage = message
        }

        Task {
            try? await Task.sleep(nanoseconds: 1_900_000_000)
            await MainActor.run {
                withAnimation(AppMotion.overlay(reduceMotion: reduceMotion)) {
                    toastMessage = nil
                }
            }
        }
    }
}

private struct SiteDeleteConfirmation: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let sourceIDs: Set<String>
}

private struct SourceExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, SourceExportBuilder.xbsType] }

    let data: Data
    let suggestedFilename: String
    let contentType: UTType

    init(file: SourceExportFile) {
        data = file.data
        suggestedFilename = file.filename
        contentType = file.contentType
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        suggestedFilename = configuration.file.filename ?? "book-sources.json"
        contentType = .json
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
