//
//  BookshelfGroupManagerView.swift
//  mtsk
//
//  Extracted from RootView for better maintainability
//

import SwiftUI

struct BookshelfGroupManagerView: View {
    private enum NamePrompt: Identifiable {
        case add
        case edit(BookshelfCustomGroup)

        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let group): return "edit:\(group.id)"
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @AppStorage(BookshelfCustomGroups.storageKey) private var customGroupsJSON = ""
    @State private var namePrompt: NamePrompt?

    let selectedShelf: BookshelfShelfSelection
    let defaultShelfCount: Int
    var customShelfCounts: [String: Int] = [:]
    let onSelectShelf: (BookshelfShelfSelection) -> Void
    var onDeleteGroup: ((String) async -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            AppTopBar(
                title: String(localized: "书架分组"),
                leading: {
                    AppBackButton(title: String(localized: "返回")) { dismiss() }
                        .accessibilityLabel("返回")
                        .accessibilityIdentifier("bookshelf.groups.back.button")
                },
                trailing: {
                    Button {
                        namePrompt = .add
                    } label: { Image(systemName: "plus") }
                    .accessibilityLabel("添加分组")
                    .accessibilityIdentifier("bookshelf.groups.add.button")
                }
            )

            List {
                Section {
                    Text("点右上角「+」新建分组；左滑分组可改名或删除。默认书架显示尚未归入任何分组的书籍。删除分组不会删除书籍，组内书籍会回到默认书架。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 6)
                }

                shelfRow(
                    title: String(localized: "默认书架(\(defaultShelfCount)本)"),
                    selection: .primary
                )

                Section("自定义分组") {
                    if customGroups.isEmpty {
                        Text("暂无自定义分组，点右上角「+」新建。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(customGroups) { group in
                            Button {
                                onSelectShelf(.custom(group.id))
                                dismiss()
                            } label: {
                                HStack {
                                    Text("\(group.name)(\(customShelfCounts[group.id, default: 0])本)")
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if selectedShelf == .custom(group.id) {
                                        AppSelectionCheckmark(isSelected: true, style: .circle)
                                    } else {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(AppRowHighlightButtonStyle())
                            .accessibilityIdentifier("bookshelf.groups.row.custom:\(group.id)")
                            .accessibilityValue(selectedShelf == .custom(group.id) ? String(localized: "已选中") : String(localized: "未选中"))
                            .swipeActions(edge: .leading, allowsFullSwipe: false) {
                                Button {
                                    namePrompt = .edit(group)
                                } label: {
                                    Label("改名", systemImage: "pencil")
                                }
                                .tint(.blue)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                Button(role: .destructive) {
                                    deleteGroup(group)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
        }
        .sheet(item: $namePrompt) { prompt in
            switch prompt {
            case .add:
                BookshelfGroupNameEditor(title: String(localized: "添加分组"), onSave: { name in
                    try updateGroups { _ = try $0.add(name: name) }
                })
            case .edit(let group):
                BookshelfGroupNameEditor(
                    title: String(localized: "编辑分组"),
                    name: group.name,
                    onSave: { name in
                        try updateGroups { try $0.rename(id: group.id, name: name) }
                    },
                    onDelete: {
                        try updateGroups { $0.remove(id: group.id) }
                        await onDeleteGroup?(group.id)
                    }
                )
            }
        }
        .background(InkPaper.groupedCanvas.ignoresSafeArea())
        .hidesNavigationBarCompat()
    }

    private func shelfRow(title: String, selection: BookshelfShelfSelection) -> some View {
        let isSelected = selectedShelf == selection
        return Button {
            onSelectShelf(selection)
            dismiss()
        } label: {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                if isSelected {
                    AppSelectionCheckmark(isSelected: true, style: .circle)
                } else {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppRowHighlightButtonStyle())
        .accessibilityIdentifier("bookshelf.groups.row.\(selection.rawValue)")
        .accessibilityValue(isSelected ? String(localized: "已选中") : String(localized: "未选中"))
        .accessibilityHint("双击切换到该书架分组")
    }

    private var customGroups: [BookshelfCustomGroup] {
        BookshelfCustomGroups.decode(customGroupsJSON)
    }

    private func updateGroups(_ update: (inout BookshelfCustomGroups) throws -> Void) throws {
        var groups = try BookshelfCustomGroups(json: customGroupsJSON)
        try update(&groups)
        customGroupsJSON = try groups.encoded()
    }

    private func deleteGroup(_ group: BookshelfCustomGroup) {
        do {
            try updateGroups { $0.remove(id: group.id) }
        } catch {
            return
        }
        Task { await onDeleteGroup?(group.id) }
    }
}

struct BookshelfGroupNameEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var errorMessage: String?
    @State private var isSaving = false

    let title: String
    let saveTitle: String
    let onSave: (String) async throws -> Void
    let onDelete: (() async throws -> Void)?

    init(
        title: String,
        name: String = "",
        saveTitle: String = String(localized: "保存"),
        onSave: @escaping (String) async throws -> Void,
        onDelete: (() async throws -> Void)? = nil
    ) {
        self.title = title
        self.saveTitle = saveTitle
        self.onSave = onSave
        self.onDelete = onDelete
        _name = State(initialValue: name)
    }

    var body: some View {
        CompatibleNavigationRoot {
            Form {
                TextField("分组名称", text: $name)
                    .accessibilityIdentifier("bookshelf.group.name")
                if let errorMessage {
                    Text(verbatim: errorMessage)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("bookshelf.group.error")
                }
                if let onDelete {
                    Section {
                        Button("删除分组", role: .destructive) { submit(onDelete) }
                    } footer: {
                        Text("删除分组不会删除书籍，书籍会回到默认书架。")
                    }
                }
            }
            .disabled(isSaving)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveTitle) {
                        let submittedName = name
                        submit { try await onSave(submittedName) }
                    }
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                    .accessibilityIdentifier("bookshelf.group.save")
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
    }

    private func submit(_ operation: @escaping () async throws -> Void) {
        guard !isSaving else { return }
        isSaving = true
        errorMessage = nil
        Task {
            do {
                try await operation()
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isSaving = false
            }
        }
    }
}
