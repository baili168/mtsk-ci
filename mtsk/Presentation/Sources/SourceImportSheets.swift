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
    @State private var urlText: String

    init(viewModel: SourceLibraryViewModel, draft: SourceImportDraft) {
        self.viewModel = viewModel
        self.draft = draft
        _urlText = State(initialValue: draft.text)
    }
    private enum InputSheet: String, Identifiable {
        case files, scanner
        var id: String { rawValue }
    }
    @State private var inputSheet: InputSheet?
    @State private var errorMessage: String?
    @State private var scanMessage: String?
    @State private var subscriptions: [SourceSubscription] = []
    @State private var removing: SourceSubscription?
    @FocusState private var editing: Bool

    var body: some View {
        Group {
            if let preview = viewModel.importPreview {
                SourceImportPreviewSheet(
                    preview: preview, isImporting: viewModel.isImporting,
                    onCancel: cancelAndDismiss,
                    onImport: { aliases in
                        Task {
                            errorMessage = nil
                            let scanned = viewModel.selectedScanAddresses(aliases)
                            await viewModel.confirmImportPreview(selectedAliases: aliases)
                            if viewModel.importPreview == nil {
                                if viewModel.importReport?.failedCount == 0 { draft.removeConfirmed(scanned) }
                                dismiss()
                            } else { errorMessage = viewModel.errorMessage }
                        }
                    }
                ).disabled(viewModel.isImporting)
            } else {
                importOptions
            }
        }
        .interactiveDismissDisabled(viewModel.isCommittingImport)
        .task {
            do { subscriptions = try await viewModel.subscriptions() }
            catch { errorMessage = "无法读取书源订阅。" }
        }
        .alert(item: $removing) { feed in
            Alert(title: Text("取消订阅？"), message: Text("已导入的书源将保留。"),
                  primaryButton: .destructive(Text("取消订阅")) {
                      Task {
                          do {
                              try await viewModel.unsubscribe(feed)
                              subscriptions.removeAll { $0.id == feed.id }
                          } catch { errorMessage = "取消订阅失败，请稍后重试。" }
                      }
                  }, secondaryButton: .cancel(Text("返回")))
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
                        Text("书源网址").font(.headline)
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
                        .accessibilityLabel("书源网址，每行一个链接")
                        .accessibilityIdentifier("source.urlimport.field")
                    if let scanMessage { Text(scanMessage).font(.footnote).foregroundStyle(.secondary) }
                    Text("确认导入后，扫码地址将保存在本机，仅更新已选书源。请只导入信任的书源。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if !subscriptions.isEmpty { subscriptionList }
                    Text("支持 JSON、XBS 和 Legado 单文件 JS。解析后可逐项勾选。")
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
                    prepare { await viewModel.importFromURL(input, scanned: draft.scanned) }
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

    private var subscriptionList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("书源订阅").font(.headline)
            ForEach(subscriptions) { feed in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(feed.firstName).lineLimit(1)
                        Text("\(feed.host) · \(feed.members.count) 个书源")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("在线更新") { prepare { await viewModel.previewUpdate(feed) } }
                        .accessibilityIdentifier("source.subscription.update")
                    Menu {
                        Button("取消订阅", role: .destructive) { removing = feed }
                    } label: {
                        Image(systemName: "ellipsis.circle").frame(width: 36, height: 44)
                    }.accessibilityLabel("订阅操作")
                }
            }
        }
    }

    private func cancelAndDismiss() {
        guard !viewModel.isCommittingImport else { return }
        editing = false
        draft.text = urlText
        draft.cancel()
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
    let onCancel: () -> Void
    let onImport: (Set<String>) -> Void

    // The common case (all selected) requires no identifier set, even for very large lists.
    @State private var selectByDefault = true
    @State private var exceptions: Set<String> = []

    init(
        preview: SourceImportPreview,
        isImporting: Bool,
        onCancel: @escaping () -> Void,
        onImport: @escaping (Set<String>) -> Void
    ) {
        self.preview = preview
        self.isImporting = isImporting
        self.onCancel = onCancel
        self.onImport = onImport
    }

    private func isSelected(_ id: String) -> Bool { selectByDefault != exceptions.contains(id) }
    private var selectedCount: Int { selectByDefault ? preview.items.count - exceptions.count : exceptions.count }
    private var isAllSelected: Bool { selectedCount == preview.items.count }

    private var selectedAliases: Set<String> {
        Set(preview.items.lazy.filter { isSelected($0.id) }.map(\.selectionAlias))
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
                    ForEach(preview.items) { item in
                        SourceImportPreviewRow(
                            item: item,
                            isSelected: isSelected(item.id)
                        ) {
                            toggle(item.id)
                        }
                    }
                }
                .listStyle(.plain)

                VStack(spacing: AppSpacing.compact) {
                    HStack {
                        Text("已选 \(selectedCount) 个")
                            .appFont(size: 13, weight: .semibold)
                            .foregroundStyle(Color.secondary)
                        Spacer()
                        Button(isAllSelected ? "取消全选" : "全选") {
                            selectByDefault = !isAllSelected
                            exceptions.removeAll()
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

    private func toggle(_ itemID: String) {
        if !exceptions.insert(itemID).inserted { exceptions.remove(itemID) }
    }
}

struct SourceImportPreviewRow: View {
    let item: SourceImportPreview.Item
    let isSelected: Bool
    let onToggle: () -> Void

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
                    }
                    Text(item.sourceUrl.isEmpty ? item.alias : item.sourceUrl)
                        .appFont(size: 12)
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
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
