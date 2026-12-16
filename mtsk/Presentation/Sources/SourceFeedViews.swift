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
    var displayTitle: String { members.count > 1 ? "\(firstName) 等 \(members.count) 个书源" : firstName }
    var checkLabel: String {
        if lastError != nil { return "检查异常" }
        guard let availableUpdates else { return "待检查" }
        return availableUpdates > 0 ? "\(availableUpdates) 个可更新" : "已是最新"
    }
}

struct SourceFeedList: View {
    @ObservedObject var library: SourceLibraryViewModel
    let onAdd: () -> Void
    let onOpen: (SourceFeedRequest) -> Void
    let onUpdateAll: () -> Void
    @State private var query = ""
    @State private var checking: Task<Void, Never>?

    private var busy: Bool { library.isUpdatingSubscriptions || library.isImporting || library.importPreview != nil }

    var body: some View {
        VStack(spacing: 0) {
            if library.subscriptionFeeds.isEmpty {
                Spacer()
                Image(systemName: "link.circle").font(.system(size: 42)).foregroundStyle(.secondary)
                Text("尚未添加书源订阅").font(.headline).padding(.top, 12)
                Text("导入时保留更新地址，或在「我的书源」左滑绑定。只有你选中的书源会跟随更新。")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .padding(.horizontal, 36).padding(.vertical, 12)
                Button("添加书源订阅", action: onAdd).buttonStyle(.borderedProminent).disabled(busy)
                    .accessibilityIdentifier("source.feeds.add")
                Spacer()
            } else {
                controls
                let matches = filteredFeeds
                if matches.isEmpty {
                    Text("没有匹配的订阅").foregroundStyle(.secondary).padding()
                    Spacer()
                } else {
                    List(matches) { feed in
                        HStack(spacing: 10) {
                            Button { onOpen(.init(feed: feed)) } label: {
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(feed.displayTitle).font(.body.weight(.medium)).lineLimit(1)
                                    Text(feed.host).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                                    HStack(spacing: 8) {
                                        Text(feed.checkLabel).foregroundColor(feed.lastError == nil ? .secondary : .orange)
                                        if let date = feed.lastCheckedAt { Text(date, style: .relative).foregroundStyle(.secondary) }
                                    }.font(.caption)
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityIdentifier("source.subscription.open")
                            Button(feed.lastError != nil ? "重试" : (feed.availableUpdates ?? 0) > 0 ? "更新" : "检查") {
                                onOpen(.init(feed: feed, quick: true))
                            }
                            .buttonStyle(.bordered).controlSize(.small).accessibilityIdentifier("source.subscription.update")
                        }.disabled(busy)
                    }.listStyle(.plain).scrollDismissesKeyboard(.interactively)
                }
            }
        }.appReadableListWidth()
    }

    private var filteredFeeds: [SourceSubscription] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return library.subscriptionFeeds }
        let aliases = Set(library.sources.lazy.filter { $0.name.localizedCaseInsensitiveContains(needle) }.map(\.alias))
        return library.subscriptionFeeds.filter { feed in
            feed.host.localizedCaseInsensitiveContains(needle) || feed.firstName.localizedCaseInsensitiveContains(needle)
                || !aliases.isDisjoint(with: feed.members.keys)
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索书源名称或订阅域名", text: $query).textInputAutocapitalization(.never).disableAutocorrection(true)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.accessibilityLabel("清空搜索") }
            }.padding(10).background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            HStack {
                if checking != nil {
                    Button("停止检查") { checking?.cancel() }
                } else {
                    Button { checking = Task { await library.checkAllSubscriptions(); checking = nil } } label: {
                        Label("检查全部", systemImage: "arrow.clockwise")
                    }.disabled(busy).accessibilityIdentifier("source.feeds.checkAll")
                }
                Spacer()
                Button { onUpdateAll() } label: { Label("全部更新", systemImage: "arrow.down.circle") }
                    .disabled(busy).accessibilityIdentifier("source.feeds.applyAll")
            }.font(.subheadline.weight(.medium)).frame(minHeight: 38)
        }.padding(.horizontal, 16).padding(.top, 6)
    }
}

/// Shared by source details and swipe actions. A saved link never applies a rule implicitly.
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
    @State private var editingAddress = false
    @State private var address = ""
    @State private var bindingPreview: [String: String]?
    @State private var update: SourceBatchImport?
    @State private var message: String?
    @State private var failure: String?
    @State private var showScanner = false
    @State private var confirmDetach = false
    @State private var operation: Task<Void, Never>?
    @State private var committing = false
    @State private var started = false
    @FocusState private var addressFocused: Bool

    // Checks rotate the write token. Refresh metadata only within the original scope.
    private var feed: SourceSubscription? {
        guard let initial = request.feed else { return nil }
        guard let latest = library.subscriptionFeeds.first(where: { $0.id == initial.id && $0.address == initial.address }) else { return initial }
        if let alias = request.alias { return latest.scoped(to: alias) ?? initial }
        return latest.members == initial.members ? latest : initial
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
                    Text(request.title).font(.headline)
                    if let feed {
                        LabeledContent("更新来源", value: feed.host)
                        if let checked = feed.lastCheckedAt {
                            LabeledContent("订阅上次检查") { Text(checked, format: .dateTime.month().day().hour().minute()) }
                        }
                        if let applied = feed.lastUpdatedAt {
                            LabeledContent("订阅上次更新") { Text(applied, format: .dateTime.month().day().hour().minute()) }
                        }
                    }
                } footer: {
                    Text(single ? "仅操作当前书源，其他成员不受影响。" : "此处操作整个订阅。只想修改一个书源，请先点选下方成员。")
                }
                if let message { Text(message).foregroundStyle(.secondary).accessibilityIdentifier("source.feed.message") }
                if let failure { Text(failure).foregroundStyle(.orange).accessibilityIdentifier("source.feed.error") }
                if let progress = library.subscriptionProgress { ProgressView(progress) }
                if editingAddress || feed == nil { addressEditor }
                else if let feed { updateActions(feed) }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(single ? "更新来源" : "订阅详情").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("完成") { addressFocused = false }.accessibilityIdentifier("source.feed.keyboardDone")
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
        .sheet(isPresented: $showScanner) {
            SourceQRScanner(onResult: { text in showScanner = false; useLink(text) }, onCancel: { showScanner = false })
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

    @ViewBuilder private func updateActions(_ feed: SourceSubscription) -> some View {
        Section {
            Button { check(feed) } label: { Label("检查更新", systemImage: "arrow.clockwise") }
                .accessibilityIdentifier("source.feed.check")
            Button { editingAddress = true; update = nil; message = nil; failure = nil } label: {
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
            let names = Dictionary(library.sources.map { ($0.alias, $0.name) }, uniquingKeysWith: { old, _ in old })
            Section("已关联书源 · \(feed.members.count)") {
                ForEach(feed.members.keys.sorted(), id: \.self) { alias in
                    Button {
                        member = .init(alias: alias, name: names[alias] ?? alias, feeds: [feed], quick: false)
                    } label: {
                        HStack { Text(names[alias] ?? alias); Spacer(); Image(systemName: "chevron.right").font(.caption) }
                    }.disabled(busy)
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
            if let target = normalizedAddress, let bindingPreview {
                Text("已唯一匹配 \(bindingPreview.count) 个书源").foregroundStyle(.secondary)
                Button("保存更新地址") {
                    let original = feed
                    perform(write: true) {
                        try await library.bindSubscription(original, address: target, members: bindingPreview)
                        dismiss()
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
            if feed != nil { Button("返回更新来源") { editingAddress = false; address = ""; failure = nil } }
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
