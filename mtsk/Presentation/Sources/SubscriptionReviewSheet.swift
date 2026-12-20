import SwiftUI

/// 批量检查后的统一预览：每个有变化的订阅一组，可折叠；组内按
/// 新增 → 更新 → 未变化 排序（由 SourceImportPreviewSheet 的同一规则保证）。
struct SubscriptionReviewSheet: View {
    let groups: [SubscriptionReviewGroup]
    let isImporting: Bool
    let onCancel: () -> Void
    let onImport: ([UUID: Set<String>]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var collapsed: Set<UUID> = []
    @State private var selections: [UUID: SourceImportPreview.Selection] = [:]

    var body: some View {
        NavigationStack {
            List {
                ForEach(groups) { group in
                    Section {
                        if !collapsed.contains(group.id) {
                            ForEach(sortedItems(group)) { item in
                                SourceImportPreviewRow(
                                    item: item,
                                    isSelected: selection(for: group).contains(item)
                                ) {
                                    toggle(group, item)
                                }
                            }
                        }
                    } header: {
                        Button {
                            if collapsed.contains(group.id) {
                                collapsed.remove(group.id)
                            } else {
                                collapsed.insert(group.id)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: collapsed.contains(group.id) ? "chevron.right" : "chevron.down")
                                    .font(.caption.weight(.semibold))
                                Text(group.feed.displayTitle)
                                    .lineLimit(1)
                                Spacer()
                                Text(countsText(group))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("subscription.review.group.\(group.id)")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("订阅更新")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onCancel(); dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                HStack(spacing: AppSpacing.compact) {
                    Text("已选 \(selectedCount) 个")
                        .appFont(size: 13, weight: .semibold)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        onImport(selectedAliasesByGroup)
                        dismiss()
                    } label: {
                        if isImporting {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Text("导入选中").frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(AppPrimaryButtonStyle())
                    .frame(maxWidth: 180)
                    .disabled(selectedCount == 0 || isImporting)
                    .accessibilityIdentifier("subscription.review.import")
                }
                .padding(.horizontal, AppSpacing.standard)
                .padding(.vertical, AppSpacing.compact)
                .background(InkPaper.pageCanvas)
            }
            .onAppear { seedSelectionsIfNeeded() }
        }
    }

    private func sortedItems(_ group: SubscriptionReviewGroup) -> [SourceImportPreview.Item] {
        let rank: [SourceImportPreview.Item.Status: Int] = [.new: 0, .update: 1, .unchanged: 2]
        return group.visibleItems.enumerated()
            .sorted { lhs, rhs in
                let left = rank[lhs.element.status] ?? 3
                let right = rank[rhs.element.status] ?? 3
                return left == right ? lhs.offset < rhs.offset : left < right
            }
            .map(\.element)
    }

    private func countsText(_ group: SubscriptionReviewGroup) -> String {
        let items = group.visibleItems
        let added = items.filter { $0.status == .new }.count
        let updated = items.filter { $0.status == .update }.count
        let unchanged = items.filter { $0.status == .unchanged }.count
        var parts: [String] = []
        if added > 0 { parts.append("新增 \(added)") }
        if updated > 0 { parts.append("更新 \(updated)") }
        if unchanged > 0 { parts.append("未变化 \(unchanged)") }
        return parts.joined(separator: " · ")
    }

    private func selection(for group: SubscriptionReviewGroup) -> SourceImportPreview.Selection {
        selections[group.id] ?? defaultSelection(for: group)
    }

    /// Batch review defaults to changed rows only; unchanged rows stay visible
    /// but unchecked so a "全部检查" does not rewrite identical rules.
    private func defaultSelection(for group: SubscriptionReviewGroup) -> SourceImportPreview.Selection {
        var selection = SourceImportPreview.Selection()
        selection.selectAll(false)
        for item in group.visibleItems where item.status != .unchanged {
            selection.toggle(item)
        }
        return selection
    }

    private func seedSelectionsIfNeeded() {
        for group in groups where selections[group.id] == nil {
            selections[group.id] = defaultSelection(for: group)
        }
    }

    private func toggle(_ group: SubscriptionReviewGroup, _ item: SourceImportPreview.Item) {
        var value = selection(for: group)
        value.toggle(item)
        selections[group.id] = value
    }

    private var selectedCount: Int {
        groups.reduce(0) { total, group in
            let value = selection(for: group)
            return total + group.visibleItems.filter { value.contains($0) }.count
        }
    }

    private var selectedAliasesByGroup: [UUID: Set<String>] {
        var result: [UUID: Set<String>] = [:]
        for group in groups {
            let value = selection(for: group)
            let aliases = Set(group.visibleItems.filter { value.contains($0) }.map(\.selectionAlias))
            if !aliases.isEmpty { result[group.id] = aliases }
        }
        return result
    }
}
