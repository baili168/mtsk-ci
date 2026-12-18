import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 书签备注编辑器：工具栏添加的书签可以补备注；选区菜单添加的书签会带上摘录。
struct ReaderBookmarkEditorSheet: View {
    @State private var draft: ReaderBookmarkDraft
    let onSave: (ReaderBookmarkDraft) -> Void
    let onDelete: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isNoteFocused: Bool

    init(
        draft: ReaderBookmarkDraft,
        onSave: @escaping (ReaderBookmarkDraft) -> Void,
        onDelete: ((String) -> Void)? = nil
    ) {
        _draft = State(initialValue: draft)
        self.onSave = onSave
        self.onDelete = onDelete
    }

    var body: some View {
        CompatibleNavigationRoot {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    quoteSection
                    noteEditorSection
                    if draft.isExisting, let onDelete {
                        Button(role: .destructive) {
                            onDelete(draft.id)
                            dismiss()
                        } label: {
                            Label("删除这条书签", systemImage: "trash")
                                .appFont(size: 15, weight: .medium)
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle(draft.isExisting ? "编辑书签" : "添加书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onSave(draft)
                        dismiss()
                    } label: {
                        Text("保存")
                            .appFont(size: 16, weight: .semibold)
                    }
                }
            }
            .onAppear {
                guard !draft.isExisting else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    isNoteFocused = true
                }
            }
        }
    }

    private var quoteSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !draft.chapterTitle.isEmpty {
                Text(draft.chapterTitle)
                    .appFont(size: 12, weight: .medium)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if draft.quoteText.isEmpty {
                Text("第 \(draft.pageIndex + 1) 页")
                    .appFont(size: 13)
                    .foregroundStyle(.secondary)
            } else {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.accentColor)
                        .frame(width: 3)
                    Text(draft.quoteText)
                        .appFont(size: 15)
                        .foregroundStyle(.primary)
                        .lineLimit(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var noteEditorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("备注（可选）")
                .appFont(size: 14, weight: .medium)
                .foregroundStyle(.secondary)
            TextEditor(text: $draft.noteText)
                .focused($isNoteFocused)
                .appFont(size: 15)
                .frame(minHeight: 140)
                .padding(8)
                .background(Color(.systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color(.separator), lineWidth: 0.5)
                }
        }
    }
}
