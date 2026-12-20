//
//  SourceImportSheets.swift
//  mtsk
//
//  Split from SiteManagerReplicaView.swift.
//

import SwiftUI

/// Keep edits local to the sheet. A long paste must not rebuild the underlying site table.
@MainActor
final class SourceImportDraft {
    var text = ""
    var scanned: Set<String> = []
    var preparation: Task<Void, Never>?

    func removeConfirmed(_ addresses: Set<String>) {
        guard !addresses.isEmpty else { return }
        scanned.subtract(addresses)
        text = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).filter { line in
            let value = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let address = SourceSubscription.address(for: value) else { return true }
            return !addresses.contains(address)
        }.joined(separator: "\n")
    }

    func cancel() {
        preparation?.cancel()
        preparation = nil
    }
}

/// 文件和 URL 的解析结果在同一张表单内切换，不依赖弹窗收起动画的时长。
struct SourceImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var viewModel: SourceLibraryViewModel
    let draft: SourceImportDraft
    private let onExternalFinish: ((Bool) -> Void)?
    @State private var urlText: String
    @State private var subscribeAll: Bool

    init(viewModel: SourceLibraryViewModel, draft: SourceImportDraft, subscribesByDefault: Bool = true,
         onExternalFinish: ((Bool) -> Void)? = nil) {
        self.viewModel = viewModel
        self.draft = draft
        self.onExternalFinish = onExternalFinish
        _urlText = State(initialValue: draft.text)
        _subscribeAll = State(initialValue: subscribesByDefault)
    }
    private enum InputSheet: String, Identifiable {
        case files, scanner
        var id: String { rawValue }
    }
    private struct SubscriptionChange: Identifiable {
        let id = UUID()
        let message: String
        let aliases: Set<String>
        let preview: SourceImportPreview
    }
    @State private var pendingChange: SubscriptionChange?
    @State private var inputSheet: InputSheet?
    @State private var errorMessage: String?
    @State private var scanMessage: String?
    @FocusState private var editing: Bool

    var body: some View {
        Group {
            if let preview = viewModel.importPreview {
                SourceImportPreviewSheet(
                    preview: preview, isImporting: viewModel.isImporting,
                    subscriptionHint: viewModel.importPreviewSubscriptionHint,
                    onCancel: cancelAndDismiss,
                    onImport: { confirmImport($0, preview: preview) }
                ).disabled(viewModel.isImporting)
            } else if onExternalFinish != nil {
                ProgressView("正在完成导入…")
            } else {
                importOptions
            }
        }
        .interactiveDismissDisabled(viewModel.isCommittingImport)
        .alert(item: $pendingChange) { change in
            Alert(title: Text("解除原更新关联？"), message: Text(change.message),
                  primaryButton: .destructive(Text("解除关联并导入")) {
                      confirmImport(change.aliases, preview: change.preview, acceptedChange: change.message)
                  }, secondaryButton: .cancel(Text("返回预览")))
        }
        .onChangeCompat(of: urlText) { draft.text = $0 }
        .safeAreaInset(edge: .top, spacing: 0) { feedback }
        .sheet(item: $inputSheet) { sheet in
            switch sheet {
            case .files:
                LocalDocumentImportPicker(allowedContentTypes: SourceImportFileTypes.contentTypes,
                                          allowsMultipleSelection: true, onPick: { result in
                    inputSheet = nil
                    switch result {
                    case .success(let urls):
                        guard !urls.isEmpty else { return }
                        prepare { await viewModel.previewFileImport(at: urls) }
                    case .failure(let error): errorMessage = error.localizedDescription
                    }
                }, onCancel: { inputSheet = nil })
            case .scanner:
                SourceQRScanner(onResult: appendScannedLinks, onCancel: { inputSheet = nil })
            }
        }
    }

    @ViewBuilder private var feedback: some View {
        let warnings = viewModel.importWarnings.filter { $0 != errorMessage }
        if errorMessage != nil || !warnings.isEmpty {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 5) {
                    if let errorMessage {
                        Text(errorMessage).accessibilityIdentifier("source.import.error")
                    }
                    ForEach(warnings.indices, id: \.self) { index in Text(warnings[index]) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .font(.footnote).foregroundStyle(AppPalette.warning).padding(.horizontal)
            }
            .frame(height: warnings.isEmpty ? 50 : 88)
            .padding(.top, 8)
        }
    }

    private var importOptions: some View {
        VStack(spacing: 12) {
            Text("导入书源").appFont(size: 20, weight: .semibold)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        Button { open(.files) } label: {
                            Label("选择文件", systemImage: "folder").frame(maxWidth: .infinity)
                        }.accessibilityIdentifier("source.import.file.button")
                        Button { open(.scanner) } label: {
                            Label("扫码添加", systemImage: "qrcode.viewfinder").frame(maxWidth: .infinity)
                        }.accessibilityIdentifier("source.import.scan.button")
                    }
                    .buttonStyle(AppSecondaryButtonStyle())
                    HStack {
                        Text("书源链接").font(.headline)
                        Spacer()
                        if !urlText.isEmpty {
                            Button("清空") { urlText = ""; draft.scanned.removeAll(); resetFeedback() }
                                .accessibilityIdentifier("source.urlimport.clear.button")
                        }
                    }
                    TextEditor(text: $urlText)
                        .font(.body).keyboardType(.default).textInputAutocapitalization(.never)
                        .disableAutocorrection(true).focused($editing)
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 134).padding(8)
                        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                        .overlay(alignment: .topLeading) {
                            if urlText.isEmpty {
                                Text("每行一个链接，可粘贴多行或连续扫码添加")
                                    .foregroundStyle(.secondary).padding(.horizontal, 13).padding(.vertical, 16)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityLabel("书源链接，每行一个链接")
                        .accessibilityIdentifier("source.urlimport.field")
                    if let scanMessage { Text(scanMessage).font(.footnote).foregroundStyle(.secondary) }
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("导入后保留更新地址", isOn: $subscribeAll)
                            .tint(XiangseStyle.accent)
                            .accessibilityIdentifier("source.urlimport.subscribe")
                        Text(subscribeAll
                             ? "仅为选中的书源保存链接，以后可在「书源订阅」中更新。"
                             : "仅导入一次，扫码和粘贴的链接都不会保存为更新地址。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Text("支持 JSON、XBS 和 Legado 单文件 JS。本地文件不绑定更新地址。请只导入信任的书源。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(viewModel.isImporting)
            if let progress = viewModel.importProgress {
                Text(progress).font(.footnote).lineLimit(2).accessibilityIdentifier("source.import.progress")
            }
            HStack(spacing: AppSpacing.compact) {
                Button("取消", action: cancelAndDismiss)
                    .buttonStyle(AppSecondaryButtonStyle()).frame(maxWidth: .infinity)
                    .disabled(viewModel.isCommittingImport)
                    .accessibilityIdentifier("source.import.cancel.button")
                Button {
                    let input = urlText
                    // Freeze the user's choice before starting asynchronous preparation.
                    // An empty scan set is necessary to opt out of the legacy QR-only policy.
                    let subscribe = subscribeAll
                    let scanned: Set<String> = subscribe ? draft.scanned : []
                    prepare { await viewModel.importFromURL(input, scanned: scanned, subscribeAll: subscribe) }
                } label: {
                    Group { if viewModel.isImporting { ProgressView() } else { Text("解析并预览") } }
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(AppPrimaryButtonStyle())
                .disabled(viewModel.isImporting || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("source.urlimport.confirm.button")
            }
        }
        .padding(AppSpacing.large)
    }

    private func confirmImport(_ aliases: Set<String>, preview: SourceImportPreview, acceptedChange: String? = nil) {
        Task { @MainActor in
            guard !viewModel.isImporting, viewModel.importPreview == preview else { return }
            errorMessage = nil
            if let blocked = viewModel.importSubscriptionBlockMessage(for: aliases) {
                errorMessage = blocked
                return
            }
            let conflict = viewModel.importSubscriptionConflictMessage(for: aliases)
            if let conflict, acceptedChange == nil {
                pendingChange = SubscriptionChange(message: conflict, aliases: aliases, preview: preview)
                return
            }
            guard conflict == acceptedChange else {
                errorMessage = "更新来源已变化，请重新确认。"
                return
            }
            let addresses = viewModel.selectedImportAddresses(aliases)
            await viewModel.confirmImportPreview(selectedAliases: aliases, allowSubscriptionChange: acceptedChange != nil)
            if viewModel.importPreview == nil {
                if viewModel.importReport?.failedCount == 0 { draft.removeConfirmed(addresses) }
                if let onExternalFinish { onExternalFinish(true) } else { dismiss() }
            } else { errorMessage = viewModel.errorMessage }
        }
    }

    private func cancelAndDismiss() {
        guard !viewModel.isCommittingImport else { return }
        editing = false
        draft.text = urlText
        draft.cancel()
        if let onExternalFinish {
            viewModel.cancelImportPreview()
            onExternalFinish(false)
            return
        }
        dismiss()
        // The parent releases the preview after the dismissal animation, avoiding a flash of the editor.
        viewModel.cancelPreparation()
    }

    private func resetFeedback() {
        errorMessage = nil
        scanMessage = nil
        viewModel.cancelImportPreview()
    }

    private func open(_ sheet: InputSheet) {
        editing = false
        resetFeedback()
        inputSheet = sheet
    }

    private func prepare(_ operation: @escaping @MainActor () async -> Void) {
        guard draft.preparation == nil, !viewModel.isImporting else { return }
        editing = false
        resetFeedback()
        draft.preparation = Task { @MainActor in
            guard !Task.isCancelled else { return }
            await operation()
            guard !Task.isCancelled else { return }
            draft.preparation = nil
            errorMessage = viewModel.errorMessage
        }
    }

    private func appendScannedLinks(_ raw: String) {
        inputSheet = nil
        let links = SourceQRLinks.parse(raw)
        guard !links.isEmpty else { errorMessage = "二维码中没有可用的书源网址。"; return }
        draft.scanned.formUnion(links.compactMap { SourceSubscription.address(for: $0) })
        var existing = Set(urlText.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) })
        let added = links.filter { existing.insert($0).inserted }
        guard !added.isEmpty else { scanMessage = "链接已在列表中。"; return }
        if !urlText.isEmpty, urlText.last?.isNewline != true { urlText += "\n" }
        urlText += added.joined(separator: "\n")
        scanMessage = "已添加 \(added.count) 个链接，可继续扫码。"
    }
}

/// Extract only URL text. Scanning never opens a URL or writes to the library.
enum SourceQRLinks {
    static func parse(_ raw: String) -> [String] {
        var result: [String] = []
        for line in raw.split(whereSeparator: \.isNewline) {
            let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let parts = URLComponents(string: text), let scheme = parts.scheme?.lowercased() else { continue }
            if ["legado", "yuedu", "mtsk"].contains(scheme), parts.host?.lowercased() == "import",
               ["", "/", "/booksource", "/booksources"].contains(parts.path.lowercased()) {
                let links = (parts.queryItems ?? []).filter { ["src", "url"].contains($0.name.lowercased()) }
                // Some QR generators embed a literal URL. Its query belongs to that URL,
                // including '&' and already-encoded values. Encoded/multi-link wrappers use queryItems.
                if links.count == 1, let query = parts.percentEncodedQuery,
                   let separator = query.firstIndex(of: "="),
                   ["src", "url"].contains(query[..<separator].lowercased()) {
                    let nested = String(query[query.index(after: separator)...])
                    if nested.contains("?"), isLink(nested), !nested.lowercased().contains("%0a") {
                        result.append(nested)
                        continue
                    }
                }
                for item in links {
                    result += (item.value ?? "").split(whereSeparator: \.isNewline).map(String.init).filter(isLink)
                }
            } else if isLink(text) { result.append(text) }
        }
        return result
    }

    private static func isLink(_ text: String) -> Bool {
        guard !text.contains(where: \.isWhitespace), let url = URLComponents(string: text),
              let host = url.host, !host.isEmpty, let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "https" || scheme == "http"
    }
}

struct SourceImportPreviewSheet: View {
    let preview: SourceImportPreview
    let isImporting: Bool
    let subscriptionHint: String?
    let onCancel: () -> Void
    let onImport: (Set<String>) -> Void

    @State private var selection = SourceImportPreview.Selection()

    init(
        preview: SourceImportPreview,
        isImporting: Bool,
        subscriptionHint: String? = nil,
        onCancel: @escaping () -> Void,
        onImport: @escaping (Set<String>) -> Void
    ) {
        self.preview = preview
        self.isImporting = isImporting
        self.subscriptionHint = subscriptionHint
        self.onCancel = onCancel
        self.onImport = onImport
    }

    private var selectedCount: Int { selection.count(in: preview) }
    private var disabledCount: Int { selection.disabledCount(in: preview) }
    private var isAllSelected: Bool { selectedCount == preview.items.count }

    private var selectedAliases: Set<String> {
        Set(preview.items.lazy.filter { selection.contains($0) }.map(\.selectionAlias))
    }

    /// Subscription refresh is easier to scan when changes come first:
    /// 新增 → 更新 → 未变化. Stable inside each group.
    private var displayItems: [SourceImportPreview.Item] {
        let rank: [SourceImportPreview.Item.Status: Int] = [.new: 0, .update: 1, .unchanged: 2]
        return preview.items.enumerated()
            .sorted { lhs, rhs in
                let left = rank[lhs.element.status] ?? 3
                let right = rank[rhs.element.status] ?? 3
                return left == right ? lhs.offset < rhs.offset : left < right
            }
            .map(\.element)
    }

    /// 两种以上格式时才列：「香色 753 · 阅读 86」。
    private var formatSummary: String? {
        let parts = SourceFormat.allCases.compactMap { format -> String? in
            let count = preview.count(of: format)
            return count > 0 ? "\(format.title) \(count)" : nil
        }
        return parts.count > 1 ? parts.joined(separator: " · ") : nil
    }

    private var skippedSummary: String {
        let reasons = preview.skippedReasonSummary.map { "\($0.reason) \($0.count) 个" }.joined(separator: "，")
        return "另有 \(preview.skipped.count) 个未列出：\(reasons)。"
    }

    var body: some View {
        if let rules = preview.replacementRules {
            ReaderFilterImportPreviewSheet(preview: rules, isImporting: isImporting, onCancel: onCancel) {
                onImport([])
            }
        } else {
            sourcePreview
        }
    }

    private var sourcePreview: some View {
        CompatibleNavigationRoot {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("共 \(preview.items.count) 个书源：\(preview.newCount) 个新增，\(preview.updateCount) 个更新")
                        .accessibilityIdentifier("source.import.preview.summary")
                        .appFont(size: 15, weight: .semibold)
                        .foregroundStyle(Color.primary)
                    Text("勾选只表示导入，不代表启用。新增按文件默认状态，已有书源保留本机开关。")
                        .appFont(size: 13)
                        .foregroundStyle(Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("source.import.preview.enableHint")
                    if let subscriptionHint {
                        Text(subscriptionHint)
                            .appFont(size: 13)
                            .foregroundStyle(Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("source.import.preview.subscription")
                    }
                    if let formats = formatSummary {
                        Text(formats)
                            .appFont(size: 12)
                            .foregroundStyle(Color.secondary)
                    }
                    if preview.unchangedCount > 0 {
                        Text("\(preview.unchangedCount) 个与当前书源一致，可取消勾选跳过。")
                            .appFont(size: 12)
                            .foregroundStyle(Color.secondary)
                    }
                    if !preview.skipped.isEmpty {
                        Text(skippedSummary)
                            .appFont(size: 12)
                            .foregroundStyle(Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 10)

                List {
                    ForEach(displayItems) { item in
                        SourceImportPreviewRow(
                            item: item,
                            isSelected: selection.contains(item)
                        ) {
                            selection.toggle(item)
                        }
                    }
                }
                .listStyle(.plain)

                VStack(spacing: AppSpacing.compact) {
                    HStack {
                        Text("已选 \(selectedCount) 个")
                            .appFont(size: 13, weight: .semibold)
                            .foregroundStyle(Color.secondary)
                        Text("其中 \(disabledCount) 个关闭")
                            .appFont(size: 13)
                            .foregroundStyle(disabledCount > 0 ? Color.orange : Color.secondary)
                            .accessibilityIdentifier("source.import.preview.disabledCount")
                        Spacer()
                        Button(isAllSelected ? "取消全选" : "全选") {
                            selection.selectAll(!isAllSelected)
                        }
                        .appFont(size: 13, weight: .semibold)
                        .foregroundStyle(XiangseStyle.accent)
                    }

                    HStack(spacing: AppSpacing.compact) {
                        Button("取消", action: onCancel)
                            .accessibilityIdentifier("source.import.preview.cancel")
                            .buttonStyle(AppSecondaryButtonStyle())
                            .frame(maxWidth: .infinity)

                        Button {
                            onImport(selectedAliases)
                        } label: {
                            if isImporting {
                                ProgressView()
                                    .frame(maxWidth: .infinity)
                            } else {
                                Text("导入选中")
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(AppPrimaryButtonStyle())
                        .opacity(selectedCount == 0 ? 0.45 : 1)
                        .disabled(selectedCount == 0 || isImporting)
                        .accessibilityIdentifier("source.import.confirmSelected.button")
                    }
                }
                .padding(18)
                .background(
                    InkPaper.cardSurface
                        .overlay(alignment: .top) {
                            Divider()
                        }
                )
            }
            .inkScrollBackground()
            .navigationTitle("导入预览")
            .navigationBarTitleDisplayMode(.inline)
            .tint(XiangseStyle.accent)
        }
    }
}

struct SourceImportPreviewRow: View {
    let item: SourceImportPreview.Item
    let isSelected: Bool
    let onToggle: () -> Void

    private var enableLabel: String {
        if item.status == .new { return item.effectiveEnabled ? "默认开启" : "默认关闭" }
        return item.effectiveEnabled ? "保留本机开启" : "保留本机关闭"
    }

    var body: some View {
        Button(action: onToggle) {
            HStack(alignment: .top, spacing: AppSpacing.compact) {
                AppSelectionCheckmark(isSelected: isSelected, style: .circle, size: 21)
                    .padding(.top, 2)

                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                    .padding(.top, AppSpacing.small)

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: AppSpacing.small) {
                        Text(item.status.title)
                            .appFont(size: 12, weight: .semibold)
                            .foregroundStyle(statusColor)
                        Text(item.sourceName)
                            .appFont(size: 15, weight: .semibold)
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(enableLabel)
                            .appFont(size: 12, weight: .medium)
                            .foregroundStyle(item.effectiveEnabled ? Color.secondary : Color.orange)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(item.sourceUrl.isEmpty ? item.alias : item.sourceUrl)
                        .appFont(size: 12)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppRowHighlightButtonStyle())
        .accessibilityValue(isSelected ? "已选中" : "未选中")
        .accessibilityHint("双击切换是否导入该书源")
    }

    private var statusColor: Color {
        switch item.status {
        case .new:
            return Color.green
        case .update:
            return Color.orange
        case .unchanged:
            return Color.gray
        }
    }
}
