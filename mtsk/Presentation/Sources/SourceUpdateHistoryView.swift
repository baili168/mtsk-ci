import Foundation
import SwiftUI

/// 单个书源的更新历史。订阅行与书源详情共用一个入口，回退永远只作用于一个 alias。
struct SourceUpdateHistorySheet: View {
    @ObservedObject var library: SourceLibraryViewModel
    let feed: SourceSubscription
    @Environment(\.dismiss) private var dismiss

    @State private var selectedAlias: String
    @State private var entries: [SourceUpdateHistoryEntry] = []
    @State private var isLoading = true
    @State private var failure: String?
    @State private var message: String?
    @State private var rollbackTarget: SourceUpdateHistoryEntry?
    @State private var isRollingBack = false
    @State private var loadToken = UUID()

    init(library: SourceLibraryViewModel, feed: SourceSubscription) {
        self.library = library
        self.feed = feed
        _selectedAlias = State(initialValue: feed.members.keys.sorted().first ?? "")
    }

    private var aliases: [String] { feed.members.keys.sorted() }

    private func name(for alias: String) -> String {
        library.sources.first(where: { $0.alias == alias })?.name ?? alias
    }

    private var selectedName: String { name(for: selectedAlias) }

    var body: some View {
        CompatibleNavigationRoot {
            List {
                if aliases.count > 1 {
                    Section {
                        Picker("书源", selection: $selectedAlias) {
                            ForEach(aliases, id: \.self) { alias in
                                Text(name(for: alias)).tag(alias)
                            }
                        }
                        .accessibilityIdentifier("source.history.member")
                    } footer: {
                        Text("一次只回退选中的这一个书源，不会改动同订阅的其他书源。")
                    }
                } else if !selectedAlias.isEmpty {
                    Section {
                        Text(selectedName).font(.headline)
                    } header: {
                        Text("书源")
                    }
                }

                Section {
                    if isLoading {
                        HStack(spacing: AppSpacing.small) {
                            ProgressView()
                            Text("正在读取更新历史…").foregroundStyle(.secondary)
                        }
                    } else if entries.isEmpty {
                        Text("还没有更新历史。订阅更新成功后会保留更新前的规则版本。")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(entries) { entry in row(entry) }
                    }
                } header: {
                    Text("更新历史 · 最多保留 \(SourceUpdateHistoryPolicy.limitPerSource) 条")
                } footer: {
                    Text("回退只恢复规则，保留当前启用状态、分组和更新关联；回退后该源的目录与正文缓存会重新加载。")
                }

                if let message {
                    Section {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("source.history.message")
                    }
                }
                if let failure {
                    Section {
                        Text(failure).font(.footnote).foregroundStyle(.orange)
                            .accessibilityIdentifier("source.history.error")
                    }
                }
            }
            .appReadableListWidth()
            .inkScrollBackground()
            .navigationTitle("更新历史")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }.disabled(isRollingBack)
                        .accessibilityIdentifier("source.history.close")
                }
            }
        }
        .task(id: selectedAlias) { await reload() }
        .confirmationDialog(
            "回退到历史版本？",
            isPresented: Binding(
                get: { rollbackTarget != nil },
                set: { if !$0 { rollbackTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("回退到此版本", role: .destructive) { performRollback() }
            Button("取消", role: .cancel) { rollbackTarget = nil }
        } message: {
            if let target = rollbackTarget {
                Text("将“\(selectedName)”的规则恢复到 \(target.ruleUpdatedAt.formatted(date: .abbreviated, time: .shortened)) 的版本。只影响这一个书源；启用状态、分组和更新关联保持不变，目录与正文缓存会清除。")
            }
        }
    }

    private func row(_ entry: SourceUpdateHistoryEntry) -> some View {
        let timestampLabel = entry.isRollback ? "回退于" : "更新于"
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: AppSpacing.small) {
                Text(entry.reason)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Text(entry.isRollback ? "回退" : "更新")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((entry.isRollback ? Color.orange : Color.accentColor).opacity(0.14), in: Capsule())
                    .foregroundStyle(entry.isRollback ? Color.orange : Color.accentColor)
            }
            Text("\(timestampLabel) \(entry.createdAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("规则版本 \(entry.ruleUpdatedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption2)
                .foregroundStyle(.secondary)
            Button("回退到此版本") { rollbackTarget = entry }
                .buttonStyle(.bordered)
                .font(.footnote)
                .disabled(isRollingBack)
                .accessibilityIdentifier("source.history.rollback")
        }
        .padding(.vertical, 4)
        .accessibilityIdentifier("source.history.entry.\(entry.id.uuidString)")
    }

    @MainActor
    private func reload() async {
        guard !selectedAlias.isEmpty else {
            entries = []
            isLoading = false
            return
        }
        let token = UUID()
        loadToken = token
        isLoading = true
        failure = nil
        do {
            let values = try await library.sourceUpdateHistory(alias: selectedAlias)
            guard loadToken == token else { return }
            entries = values
        } catch is CancellationError {
            return
        } catch {
            guard loadToken == token else { return }
            entries = []
            failure = (error as? ReaderError)?.errorDescription ?? "无法读取更新历史，请稍后重试。"
        }
        if loadToken == token { isLoading = false }
    }

    @MainActor
    private func performRollback() {
        guard let target = rollbackTarget, !isRollingBack else { return }
        rollbackTarget = nil
        isRollingBack = true
        failure = nil
        message = nil
        Task { @MainActor in
            defer { isRollingBack = false }
            var succeeded = false
            do {
                message = try await library.rollbackSourceUpdate(target)
                succeeded = true
            } catch is CancellationError {
                return
            } catch {
                failure = (error as? ReaderError)?.errorDescription ?? "回退失败，请稍后重试。"
            }
            if succeeded { await reload() }
        }
    }
}
