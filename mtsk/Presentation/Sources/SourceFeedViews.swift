import SwiftUI

/// A row action is permanently scoped to one local alias, even in a large feed.
struct SourceFeedRequest: Identifiable {
    let id = UUID()
    let feed: SourceSubscription?
    let alias: String?
    let title: String
    let quick: Bool

    init(source: SourceSummary, feeds: [SourceSubscription], quick: Bool) {
        self.init(alias: source.alias, name: source.name, feeds: feeds, quick: quick)
    }

    init(alias: String, name: String, feeds: [SourceSubscription], quick: Bool) {
        self.alias = alias
        title = name
        feed = feeds.first { $0.members[alias] != nil }?.scoped(to: alias)
        self.quick = quick
    }

    init(feed: SourceSubscription, quick: Bool = false) {
        self.feed = feed
        alias = nil
        title = feed.displayTitle
        self.quick = quick
    }
}

private extension SourceSubscription {
    var listGroup: FeedGroup {
        if lastError != nil { return .failed }
        guard let availableUpdates else { return .unchecked }
        return availableUpdates > 0 ? .updates : .current
    }
}

private enum FeedGroup: String, CaseIterable {
    case updates = "可更新", failed = "检查异常", unchecked = "待检查", current = "已是最新"
}

private enum FeedFilter: String, CaseIterable {
    case all = "全部", updates = "可更新", failed = "异常"

    func includes(_ feed: SourceSubscription) -> Bool {
        switch self {
        case .all: return true
        case .updates: return feed.listGroup == .updates
        case .failed: return feed.listGroup == .failed
        }
    }
}

enum SourceSubscriptionAction {
    case check(SourceSubscription)
    case changeAddress(SourceSubscription)
    case copyAddress(SourceSubscription)
    case rename(SourceSubscription, String?)
    case delete(SourceSubscription)
}

struct SourceFeedList: View {
    @ObservedObject var library: SourceLibraryViewModel
    let onAdd: () -> Void
    let onAction: (SourceSubscriptionAction) -> Void
    let onToggleMember: (SourceSummary, Bool) -> Void
    let onRefresh: @MainActor () async -> Void
    @State private var query = ""
    @State private var appliedQuery = ""
    @State private var filter = FeedFilter.all
    @State private var expandedFeedIDs: Set<UUID> = []

    private var busy: Bool { library.isUpdatingSubscriptions || library.isImporting || library.importPreview != nil }
    private var ink: Bool { AppSkinLayout.active.siteManager.isInk }

    var body: some View {
        VStack(spacing: 0) {
            if library.subscriptionFeeds.isEmpty {
                AppPageStateView(kind: .empty, title: "尚未添加书源订阅",
                    message: "导入时保留更新地址，或在「我的书源」左滑绑定。只有选中的书源会跟随更新。",
                    systemImage: "link", actionTitle: "导入书源", action: onAdd,
                    actionAccessibilityIdentifier: "source.feeds.add")
                    .disabled(busy)
                    .frame(maxWidth: .infinity, minHeight: 300)
            } else {
                SiteManagerFilters(query: $query, placeholder: "搜索订阅、书源或域名", selection: $filter,
                                   options: FeedFilter.allCases.map { ($0, $0.rawValue) },
                                   identifier: "source.feeds.filter") { EmptyView() }
                let groups = groupedFeeds
                // Keep a refreshable list even when the current filter hides every feed.
                List {
                    if groups.isEmpty {
                        Text("没有匹配的订阅").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding()
                            .listRowSeparator(.hidden).listRowBackground(Color.clear)
                            .accessibilityIdentifier("source.feeds.noMatches")
                    }
                    ForEach(FeedGroup.allCases, id: \.self) { group in
                        if let feeds = groups[group] {
                            Section {
                                ForEach(feeds) { feed in row(feed) }
                            } header: {
                                Text("\(group.rawValue) · \(feeds.count)")
                                    .appFont(size: 13, weight: ink ? .semibold : .regular)
                                    .foregroundStyle(InkPaper.secondaryStyle)
                                    .padding(.horizontal, 16)
                                    .frame(maxWidth: .infinity, minHeight: SiteManagerTableMetrics.headerHeight(ink: ink), alignment: .leading)
                                    .background(InkPaper.groupedCanvas)
                                    .listRowInsets(EdgeInsets())
                                    .accessibilityAddTraits(.isHeader)
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .inkScrollBackground()
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await onRefresh() }
            }
        }
        .appReadableListWidth()
        .task(id: query) {
            let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty {
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { return }
            }
            guard !Task.isCancelled else { return }
            appliedQuery = value
        }
    }

    /// Group files, never individual members. A member name still finds its parent subscription.
    private var groupedFeeds: [FeedGroup: [SourceSubscription]] {
        let needle = appliedQuery
        let aliases: Set<String> = needle.isEmpty ? [] : Set(library.sources.lazy.filter {
            $0.name.localizedCaseInsensitiveContains(needle)
        }.map(\.alias))
        var groups: [FeedGroup: [SourceSubscription]] = [:]
        for feed in library.subscriptionFeeds where filter.includes(feed) {
            guard needle.isEmpty || feed.host.localizedCaseInsensitiveContains(needle)
                || feed.displayTitle.localizedCaseInsensitiveContains(needle)
                || (feed.customName != nil && feed.automaticTitle.localizedCaseInsensitiveContains(needle))
                || !aliases.isDisjoint(with: feed.members.keys) else { continue }
            groups[feed.listGroup, default: []].append(feed)
        }
        return groups
    }

    private func row(_ feed: SourceSubscription) -> some View {
        let hasUpdate = feed.listGroup == .updates
        let action = feed.lastError != nil ? "重试" : hasUpdate ? "更新" : "检查"
        let tint = feed.lastError != nil ? AppPalette.warning : AppPalette.selectionAccent
        let title = feed.displayTitle
        let subtitle = title != feed.host ? feed.host : (feed.isEnabled ? "参与批量检查与更新" : "批量检查与更新已关闭")
        let sources = Dictionary(library.sources.lazy.filter { feed.members[$0.alias] != nil }
            .map { ($0.alias, $0) }, uniquingKeysWith: { old, _ in old })
        let expanded = expandedFeedIDs.contains(feed.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).appFont(size: SiteManagerTableMetrics.titleSize(ink: ink))
                        .foregroundStyle(feed.isEnabled ? InkPaper.primaryStyle : InkPaper.secondaryStyle).lineLimit(1)
                        .accessibilityIdentifier("source.subscription.title.\(feed.id.uuidString)")
                    Text(subtitle).appFont(size: 11).foregroundStyle(InkPaper.secondaryStyle)
                        .lineLimit(1).truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                Button {
                    if expanded { expandedFeedIDs.remove(feed.id) }
                    else { expandedFeedIDs.insert(feed.id) }
                } label: {
                    Label("\(feed.members.count) 个书源", systemImage: expanded ? "chevron.up" : "chevron.down")
                        .labelStyle(.titleAndIcon)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(InkPaper.secondaryStyle)
                        .fixedSize()
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("source.subscription.members.\(feed.id.uuidString)")
                .accessibilityHint("展开或收起此订阅已关联的书源")
                Toggle("\(title) 参与批量更新", isOn: Binding(
                    get: { feed.isEnabled },
                    set: { enabled in
                        guard !busy, enabled != feed.isEnabled else { return }
                        Task { await library.setSubscriptionEnabled(feed, enabled: enabled) }
                    }
                ))
                .toggleStyle(.switch).tint(Color(uiColor: .systemGreen))
                .labelsHidden().fixedSize().padding(.leading, 8)
                .accessibilityIdentifier("source.subscription.enabled")
                .accessibilityHint("只影响批量检查与更新，不改变书源启用状态")
            }
            if expanded {
                ForEach(feed.members.keys.sorted(), id: \.self) { alias in
                    let source = sources[alias]
                    let memberNeedsUpdate = (feed.scoped(to: alias)?.availableUpdates ?? 0) > 0
                    HStack(spacing: 8) {
                        Image(systemName: "book.closed")
                            .font(.caption)
                            .foregroundStyle(InkPaper.secondaryStyle)
                        Text(source?.name ?? alias)
                            .font(.subheadline)
                            .foregroundStyle(source?.isEnabled == false ? InkPaper.secondaryStyle : InkPaper.primaryStyle)
                            .lineLimit(1)
                        if memberNeedsUpdate {
                            Text("可更新")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(AppPalette.selectionAccent)
                        }
                        Spacer()
                        if let source {
                            Toggle("\(source.name) 启用", isOn: Binding(get: { source.isEnabled }, set: { onToggleMember(source, $0) }))
                                .labelsHidden().fixedSize()
                                .accessibilityIdentifier("source.feed.member.enabled")
                        }
                    }
                    .padding(.leading, 10)
                    .frame(minHeight: 34)
                    .accessibilityIdentifier("source.subscription.member.\(alias)")
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("source.subscription.row.\(feed.id.uuidString)")
        .frame(minHeight: SiteManagerTableMetrics.rowHeight(ink: ink), alignment: .leading)
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
        .listRowBackground(ink ? InkPaper.canvas : Color(uiColor: .systemBackground))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(action) {
                guard !busy else { return }
                onAction(.check(feed))
            }
                .tint(tint).disabled(busy)
                .accessibilityIdentifier("source.subscription.update")
            Button { onAction(.changeAddress(feed)) } label: { Label("改址", systemImage: "link") }
                .labelStyle(.titleOnly)
                .tint(AppPalette.selectionAccent).disabled(busy)
                .accessibilityIdentifier("source.subscription.changeAddress")
            Button { onAction(.copyAddress(feed)) } label: { Label("复制", systemImage: "doc.on.doc") }
                .labelStyle(.titleOnly)
                .tint(.gray).disabled(busy)
                .accessibilityIdentifier("source.subscription.copyAddress")
            Button {
                onAction(.rename(feed, feed.customName))
            } label: { Label("改名", systemImage: "pencil") }
                .labelStyle(.titleOnly)
                .tint(.indigo).disabled(busy)
                .accessibilityIdentifier("source.subscription.rename")
            Button(role: .destructive) { onAction(.delete(feed)) } label: { Label("删除", systemImage: "trash") }
                .labelStyle(.titleOnly)
                .accessibilityIdentifier("source.subscription.delete")
        }
        .disabled(busy)
    }
}

/// Small, single-purpose link editor launched directly from a subscription row.
/// On save, the subscription is rebound by identity and the new document is
/// checked immediately; its normal selection preview follows after dismissal.
struct SourceFeedAddressSheet: View {
    @ObservedObject var library: SourceLibraryViewModel
    let feed: SourceSubscription
    let onRebound: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var bindingPreview: [String: String]?
    @State private var message: String?
    @State private var failure: String?
    @State private var busy = false
    @State private var selectingNewLink = false
    @FocusState private var addressFocused: Bool

    private var normalizedAddress: String? {
        SourceSubscription.address(for: address.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var candidateFeeds: [SourceSubscription] {
        library.candidateSubscriptions(for: Set(feed.members.keys), excluding: feed.address)
    }

    var body: some View {
        CompatibleNavigationRoot {
            Form {
                Section {
                    Text(feed.address)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                        .accessibilityIdentifier("source.feed.currentAddress")
                    Button {
                        UIPasteboard.general.string = feed.address
                        message = "已复制当前订阅地址。"
                    } label: {
                        Label("复制当前地址", systemImage: "doc.on.doc")
                    }.accessibilityIdentifier("source.feed.copyCurrentAddress")
                } header: {
                    Text("当前订阅地址")
                } footer: {
                    Text("订阅包含 \(feed.members.count) 个已安装书源。更换后先保留现有关联，再检查新文件中的变化。")
                }

                if !candidateFeeds.isEmpty {
                    Section {
                        ForEach(candidateFeeds) { candidate in
                            Button {
                                address = candidate.address
                                bindingPreview = nil
                                failure = nil
                                validateAddress()
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(candidate.displayTitle).lineLimit(1)
                                        Text(candidate.host).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()
                                    Text("\(candidate.members.count) 源")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .accessibilityIdentifier("source.feed.candidate.\(candidate.id.uuidString)")
                        }
                    } header: {
                        Text("从已有订阅选择")
                    } footer: {
                        Text("列出包含当前书源的已有订阅，点选后按同一书源身份重新检查，不需要粘贴链接。")
                    }
                }

                Section {
                    TextField("输入新的 JSON/XBS 订阅链接", text: $address)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                        .focused($addressFocused)
                        .accessibilityIdentifier("source.feed.newAddress")
                    if let bindingPreview {
                        Label("唯一匹配 \(bindingPreview.count) 个现有书源", systemImage: "checkmark.circle")
                            .foregroundStyle(InkPaper.accent)
                            .accessibilityIdentifier("source.feed.binding.count")
                    }
                    Button {
                        validateAddress()
                    } label: {
                        if selectingNewLink { ProgressView() }
                        else { Label("检查新地址", systemImage: "checkmark.shield") }
                    }
                    .disabled(busy || selectingNewLink || normalizedAddress == nil)
                    .accessibilityIdentifier("source.feed.binding.validate")
                    if bindingPreview != nil {
                        Button {
                            saveAndReview()
                        } label: {
                            Label("保存并检查新增/更新", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .disabled(busy)
                        .accessibilityIdentifier("source.feed.binding.save")
                    }
                } header: {
                    Text("新订阅地址")
                } footer: {
                    Text("匹配只按书源身份，不按显示名称。保存后会弹出导入预览，逐项选择本机未安装或规则有变化的书源；不会自动覆盖。")
                }

                if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if let failure { Text(failure).font(.footnote).foregroundStyle(.orange) }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("修改订阅链接")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.disabled(busy || selectingNewLink)
                        .accessibilityIdentifier("source.feed.close")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { addressFocused = false }
                        .accessibilityIdentifier("source.feed.keyboardDone")
                }
            }
        }
        .interactiveDismissDisabled(busy || selectingNewLink)
        .task { await library.reloadSubscriptions() }
    }

    private func validateAddress() {
        guard !selectingNewLink, let target = normalizedAddress else { return }
        selectingNewLink = true
        message = nil
        failure = nil
        Task { @MainActor in
            defer { selectingNewLink = false }
            do {
                let matches = try await library.previewSubscriptionBinding(address: target, aliases: Set(feed.members.keys))
                guard normalizedAddress == target else { return }
                bindingPreview = matches
            } catch {
                bindingPreview = nil
                failure = (error as? ReaderError)?.errorDescription ?? "无法检查此更新地址，请确认链接和网络。"
            }
        }
    }

    private func saveAndReview() {
        guard !busy, let target = normalizedAddress, let bindingPreview else { return }
        busy = true
        addressFocused = false
        message = nil
        failure = nil
        Task { @MainActor in
            defer { busy = false }
            do {
                try await library.bindSubscription(feed, address: target, members: bindingPreview)
                message = "新地址已保存，正在准备导入预览…"
                // Let this link-editor sheet dismiss before the subscription
                // result preview takes over the source-manager import sheet.
                onRebound(target)
                dismiss()
            } catch {
                failure = (error as? ReaderError)?.errorDescription ?? "未能保存新地址，原订阅保持不变。"
            }
        }
    }
}

/// Retained for single-book-source operations (bind/check); group subscriptions
/// now stay in the flat list and expose group actions through swipe operations.
struct SourceFeedSheet: View {
    @ObservedObject var library: SourceLibraryViewModel
    let request: SourceFeedRequest
    @State private var member: SourceFeedRequest?

    var body: some View {
        let selection = member ?? request
        return FeedSelectionPage(library: library, request: selection, member: $member)
            .id(selection.id)
    }
}

private struct FeedSelectionPage: View {
    @ObservedObject var library: SourceLibraryViewModel
    let request: SourceFeedRequest
    @Binding var member: SourceFeedRequest?
    @Environment(\.dismiss) private var dismiss
    @State private var editingName = false
    @State private var nameDraft = ""
    @FocusState private var nameFocused: Bool
    @State private var showingAddressSheet = false
    @State private var address = ""
    @State private var bindingPreview: [String: String]?
    private struct AdditionsProposal: Identifiable {
        let id = UUID()
        let batch: SourceBatchImport
    }
    @State private var reboundFeed: SourceSubscription?
    @State private var additionsProposal: AdditionsProposal?
    @State private var isAddingSources = false
    @State private var update: SourceBatchImport?
    @State private var message: String?
    @State private var failure: String?
    @State private var showScanner = false
    @State private var confirmDetach = false
    @State private var operation: Task<Void, Never>?
    @State private var committing = false
    @State private var started = false
    @FocusState private var addressFocused: Bool

    // Checks rotate the write token. A full subscription can gain members, but a
    // member request must never expand its scope to another source.
    private var feed: SourceSubscription? {
        if let reboundFeed, !single,
           reboundFeed.id == request.feed?.id, reboundFeed.feedID == request.feed?.feedID {
            return reboundFeed
        }
        guard let initial = request.feed else { return nil }
        guard let latest = library.subscriptionFeeds.first(where: {
            $0.id == initial.id && $0.feedID == initial.feedID && $0.address == initial.address
        }) else { return initial }
        if let alias = request.alias { return latest.scoped(to: alias) ?? initial }
        return latest
    }
    private var single: Bool { request.alias != nil }
    private var aliases: Set<String> {
        if let alias = request.alias { return [alias] }
        return Set(feed?.members.keys.map { $0 } ?? [])
    }
    private var busy: Bool { operation != nil || library.isUpdatingSubscriptions || library.isImporting }
    private var normalizedAddress: String? { SourceSubscription.address(for: address.trimmingCharacters(in: .whitespacesAndNewlines)) }

    var body: some View {
        CompatibleNavigationRoot {
            List {
                Section {
                    if !single, let feed {
                        nameRow(feed)
                    } else {
                        Text(request.title).font(.headline)
                        if member != nil, let alias = request.alias, let source = library.sources.first(where: { $0.alias == alias }) {
                            memberSwitch(source)
                        }
                    }
                    if let feed {
                        LabeledContent("更新来源", value: feed.host)
                        if !single {
                            LabeledContent("批量检查与更新", value: feed.isEnabled ? "已开启" : "已关闭")
                        }
                        if let checked = feed.lastCheckedAt {
                            LabeledContent("订阅上次检查") { Text(checked, format: .dateTime.month().day().hour().minute()) }
                        }
                        if let applied = feed.lastUpdatedAt {
                            LabeledContent("订阅上次更新") { Text(applied, format: .dateTime.month().day().hour().minute()) }
                        }
                    }
                } footer: {
                    Text(single ? "仅操作当前书源，其他成员不受影响。" : "订阅开关仅影响批量检查与更新，不改变书源启用状态。要单独修改，请点选下方成员。")
                }
                if let message { Text(message).foregroundStyle(.secondary).accessibilityIdentifier("source.feed.message") }
                if let failure { Text(failure).foregroundStyle(.orange).accessibilityIdentifier("source.feed.error") }
                if let progress = library.subscriptionProgress { ProgressView(progress) }
                if editingName, let feed { nameEditor(feed) }
                else if feed == nil { addressEditor }
                else if let feed { updateActions(feed) }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(single ? "更新来源" : "订阅详情").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { addressFocused = false; nameFocused = false }.accessibilityIdentifier("source.feed.keyboardDone")
                }
                ToolbarItem(placement: .cancellationAction) {
                    if member != nil {
                        Button("返回订阅") { operation?.cancel(); member = nil }.disabled(committing)
                            .accessibilityIdentifier("source.feed.back")
                    } else {
                        Button("关闭") { operation?.cancel(); dismiss() }.disabled(committing)
                            .accessibilityIdentifier("source.feed.close")
                    }
                }
            }
        }
        .interactiveDismissDisabled(committing)
        .onAppear {
            guard !started else { return }
            started = true
            if let feed, request.quick { check(feed) }
        }
        .onDisappear { if !committing { operation?.cancel() } }
        .onChangeCompat(of: address) { _ in bindingPreview = nil; failure = nil }
        .onChangeCompat(of: feed?.members) { _ in
            update = nil; bindingPreview = nil; confirmDetach = false
            message = nil; failure = nil
        }
        .sheet(isPresented: $showScanner) {
            SourceQRScanner(onResult: { text in showScanner = false; useLink(text) }, onCancel: { showScanner = false })
        }
        .sheet(isPresented: $showingAddressSheet) {
            if let feed {
                SourceFeedAddressSheet(library: library, feed: feed) { address in
                    if let refreshed = library.subscriptionFeeds.first(where: { $0.address == address }) {
                        reboundFeed = refreshed
                    }
                    message = "更新地址已保存。"
                }
            }
        }
        .sheet(item: $additionsProposal) { proposal in
            SourceImportPreviewSheet(preview: proposal.batch.preview, isImporting: isAddingSources,
                subscriptionHint: "仅补充选中的新书源，不覆盖原有规则。\(proposal.batch.warnings.joined())",
                onCancel: { if !isAddingSources { additionsProposal = nil } }, onImport: { selected in
                    guard !isAddingSources, !selected.isEmpty else { return }
                    isAddingSources = true
                    Task { @MainActor in
                        defer { isAddingSources = false; additionsProposal = nil }
                        do {
                            let result = try await library.addMissingSources(proposal.batch, selected: selected)
                            message = "已补充 \(result.importedCount) 个书源。"
                        } catch {
                            failure = "未能补充新增书源，请重新检查更新地址。"
                        }
                    }
                })
                .interactiveDismissDisabled(isAddingSources)
        }
        .alert(single ? "解除当前书源的更新关联？" : "取消整个订阅？", isPresented: $confirmDetach) {
            Button("取消", role: .cancel) {}
            Button(single ? "解除关联" : "取消订阅", role: .destructive) {
                guard let feed else { return }
                perform(write: true) {
                    if let alias = request.alias { try await library.detachSubscription(feed, alias: alias) }
                    else { try await library.unsubscribe(feed) }
                    dismiss()
                }
            }
        } message: { Text("保留已安装的书源及阅读记录，停止跟随更新。") }
    }

    private func nameRow(_ feed: SourceSubscription) -> some View {
        HStack {
            Text(feed.displayTitle).font(.headline).accessibilityIdentifier("source.feed.name.title")
            Spacer()
            if !editingName {
                Button {
                    nameDraft = feed.customName ?? ""
                    editingName = true
                    message = nil; failure = nil
                } label: { Label("重命名", systemImage: "pencil").labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44) }
                .buttonStyle(.borderless).disabled(busy).accessibilityIdentifier("source.feed.name.edit")
            }
        }
        .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 8))
    }

    private func nameEditor(_ feed: SourceSubscription) -> some View {
        let name = SourceSubscription.validCustomName(nameDraft)
        return Section {
            TextField(feed.automaticTitle, text: $nameDraft)
                .textInputAutocapitalization(.never).disableAutocorrection(true)
                .focused($nameFocused).submitLabel(.done).onSubmit { nameFocused = false }
                .accessibilityIdentifier("source.feed.name.field")
            HStack {
                Button("取消") { editingName = false; failure = nil }
                    .accessibilityIdentifier("source.feed.name.cancel")
                Spacer()
                Button("保存名称") { if let name { rename(feed, to: name) } }
                    .disabled(name == nil || name == feed.customName)
                    .accessibilityIdentifier("source.feed.name.save")
            }.buttonStyle(.borderless)
            if feed.customName != nil {
                Button("恢复自动名称") { rename(feed, to: nil) }
                    .accessibilityIdentifier("source.feed.name.reset")
            }
        } header: { Text("订阅名称") }
        footer: { Text("仅修改本机显示名称，限 1 至 64 个字符。自动名称：\(feed.automaticTitle)") }
        .disabled(busy)
    }

    private func rename(_ feed: SourceSubscription, to name: String?) {
        nameFocused = false
        perform(write: true) {
            try await library.renameSubscription(feed, name: name)
            editingName = false
        }
    }

    private func memberSwitch(_ source: SourceSummary) -> some View {
        Toggle("启用当前书源", isOn: Binding(get: { source.isEnabled }, set: { enabled in
            guard !busy, source.isEnabled != enabled else { return }
            update = nil
            perform(write: true) {
                await library.setSourcesEnabled([source], enabled: enabled)
                if library.sources.first(where: { $0.alias == source.alias })?.isEnabled != enabled {
                    failure = "未能修改当前书源的启用状态，请重试。"
                }
            }
        }))
        .disabled(busy)
        .accessibilityIdentifier("source.feed.member.enabled")
    }

    @ViewBuilder private func updateActions(_ feed: SourceSubscription) -> some View {
        Section {
            Button { check(feed) } label: { Label("检查更新", systemImage: "arrow.clockwise") }
                .accessibilityIdentifier("source.feed.check")
            Button { showingAddressSheet = true; update = nil; message = nil; failure = nil } label: {
                Label(single ? "修改更新地址" : "修改整组更新地址", systemImage: "link")
            }.accessibilityIdentifier(single ? "source.feed.edit" : "source.feed.group.edit")
            Button { UIPasteboard.general.string = feed.address; message = "已复制完整更新地址，请勿公开分享私人链接。" } label: {
                Label("复制更新地址", systemImage: "doc.on.doc")
            }
        }.disabled(busy)
        if let update, update.preview.updateCount > 0 {
            Section {
                ForEach(update.preview.items.filter { $0.status == .update }) { item in Text(item.sourceName) }
                Button("确认更新 \(update.preview.updateCount) 个书源") {
                    perform(write: true) {
                        message = try await library.applySubscriptionUpdate(update, feed: feed)
                        self.update = nil
                    }
                }.disabled(busy).accessibilityIdentifier("source.feed.apply")
            } header: { Text("可更新") } footer: { Text("保留分组及启用状态。规则改变后，相关目录与正文缓存需要重新加载。") }
        }
        if !single {
            let sources = Dictionary(library.sources.lazy.filter { feed.members[$0.alias] != nil }
                .map { ($0.alias, $0) }, uniquingKeysWith: { old, _ in old })
            Section("已关联书源 · \(feed.members.count)") {
                ForEach(feed.members.keys.sorted(), id: \.self) { alias in
                    let source = sources[alias]
                    let name = source?.name ?? alias
                    Button {
                        member = .init(alias: alias, name: name, feeds: [feed], quick: false)
                    } label: {
                        HStack {
                            Text(name)
                            Spacer()
                            if source?.isEnabled == false { Text("已关闭").font(.caption).foregroundStyle(.secondary) }
                            Image(systemName: "chevron.right").font(.caption)
                        }
                    }.disabled(busy).accessibilityLabel(Text(name))
                        .accessibilityValue(Text(source?.isEnabled == false ? "已关闭" : ""))
                }
            }
        }
        Section {
            Button(single ? "解除更新关联" : "取消订阅", role: .destructive) { confirmDetach = true }
                .disabled(busy).accessibilityIdentifier("source.feed.detach")
        }
    }

    private var addressEditor: some View {
        Section {
            TextField("输入新的书源下载链接", text: $address)
                .textInputAutocapitalization(.never).disableAutocorrection(true).keyboardType(.URL)
                .focused($addressFocused).submitLabel(.done).onSubmit { addressFocused = false }
                .accessibilityIdentifier("source.feed.address")
            HStack {
                Button("粘贴链接") { useLink(UIPasteboard.general.string ?? "") }
                Spacer()
                Button("扫描二维码") { showScanner = true }
            }.buttonStyle(.borderless)
            if let target = normalizedAddress, let preview = bindingPreview {
                Text("已唯一匹配 \(preview.count) 个书源").foregroundStyle(.secondary)
                Button("保存更新地址") {
                    let original = feed
                    perform(write: true) {
                        try await library.bindSubscription(original, address: target, members: preview)
                        bindingPreview = nil
                        address = ""
                        guard !single,
                              let refreshed = library.subscriptionFeeds.first(where: {
                                  $0.address == target && $0.members == original?.members
                              }) else {
                            dismiss()
                            return
                        }
                        reboundFeed = refreshed
                        // Address rebinding only maps already-installed members.
                        // Immediately surface unmatched new file members instead
                        // of making the user unsubscribe and import again.
                        let additions = try await library.previewAdditions(to: refreshed)
                        if additions.preview.items.isEmpty {
                            message = "更新地址已保存；该订阅没有新的书源。"
                        } else {
                            additionsProposal = AdditionsProposal(batch: additions)
                        }
                    }
                }.accessibilityIdentifier("source.feed.save")
            } else {
                Button("检查新地址") {
                    guard let target = normalizedAddress else { failure = "请输入一个有效的 HTTP 或 HTTPS 链接。"; return }
                    perform {
                        let result = try await library.previewSubscriptionBinding(address: target, aliases: aliases)
                        guard !Task.isCancelled, normalizedAddress == target, Set(result.keys) == aliases else { return }
                        bindingPreview = result
                    }
                }.accessibilityIdentifier("source.feed.validate")
            }
        } header: { Text(feed == nil ? "绑定更新地址" : "更换更新地址") }
        footer: { Text("请输入规则文件的下载链接，不是小说网站地址。保存只改变更新来源，不替换规则或清空缓存。") }
        .disabled(busy)
    }

    private func useLink(_ text: String) {
        let links = SourceQRLinks.parse(text)
        guard links.count == 1, let link = links.first else { failure = "请提供一条书源下载链接。"; return }
        address = link
    }

    private func check(_ feed: SourceSubscription) {
        update = nil
        perform {
            let batch = try await library.checkSubscription(feed)
            guard !Task.isCancelled else { return }
            update = batch
            let missing = max(0, feed.members.count - batch.preview.items.count)
            let summary = batch.preview.updateCount > 0 ? "发现 \(batch.preview.updateCount) 个更新。" : (missing == 0 ? "已是最新版本。" : "没有可应用的更新。")
            message = summary + (missing == 0 ? "" : "\(missing) 个成员未唯一匹配，保留原规则。")
        }
    }

    private func perform(write: Bool = false, action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        message = nil; failure = nil; committing = write
        operation = Task { @MainActor in
            defer { operation = nil; committing = false }
            do { try await action() }
            catch is CancellationError { }
            catch { failure = (error as? ReaderError)?.errorDescription ?? "未能完成操作，请检查链接和网络后重试。" }
        }
    }
}
