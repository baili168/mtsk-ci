import SwiftUI

/// Manual opt-in only. Reuse the standard selection and enable-state preview,
/// without taking ownership of a possibly unfinished import draft.
struct SubscriptionAdditionsSection: View {
    @ObservedObject var library: SourceLibraryViewModel
    let feed: SourceSubscription
    let busy: Bool

    private struct Proposal: Identifiable {
        let id = UUID()
        let batch: SourceBatchImport
    }
    @State private var proposal: Proposal?
    @State private var loading: Task<Void, Never>?
    @State private var saving = false
    @State private var message: String?

    var body: some View {
        Section {
            Button {
                guard loading == nil, !busy, !saving else { return }
                message = nil
                loading = Task { @MainActor in
                    defer { loading = nil }
                    do {
                        let batch = try await library.previewAdditions(to: feed)
                        try Task.checkCancellation()
                        if batch.preview.items.isEmpty {
                            message = (["没有可补充的新书源。"] + batch.warnings).joined()
                        } else { proposal = Proposal(batch: batch) }
                    } catch is CancellationError { }
                    catch { message = (error as? ReaderError)?.errorDescription ?? "未能读取订阅，请稍后重试。" }
                }
            } label: {
                Label("从订阅补充书源", systemImage: "plus.circle")
            }.accessibilityIdentifier("source.feed.additions")
                .disabled(busy || loading != nil || saving)
            if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
                    .accessibilityIdentifier("source.feed.additions.result")
            }
        } footer: {
            Text("仅列出本机未安装的书源。补充后跟随此订阅，不修改已有书源。")
        }
        .sheet(item: $proposal) { value in
            SourceImportPreviewSheet(preview: value.batch.preview, isImporting: saving,
                subscriptionHint: "只新增选中项，不覆盖已有书源。" + value.batch.warnings.joined(),
                onCancel: { if !saving { proposal = nil } }, onImport: { selected in
                    guard !saving, proposal?.id == value.id else { return }
                    saving = true
                    Task { @MainActor in
                        defer { saving = false; proposal = nil }
                        do {
                            let report = try await library.addMissingSources(value.batch, selected: selected)
                            message = "已补充 \(report.importedCount) 个书源。" + (report.failedCount > 0
                                ? "另有 \(report.failedCount) 个未添加，请重新检查。" : "")
                        } catch { message = "未能补充书源，请重新检查订阅。" }
                    }
                })
                .disabled(saving).interactiveDismissDisabled(saving)
        }
        .onDisappear { loading?.cancel() }
    }
}
