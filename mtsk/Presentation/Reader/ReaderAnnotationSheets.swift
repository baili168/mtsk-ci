import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ReaderNoteDraft: Identifiable, Equatable {
    let id: String
    let bookID: String
    let bookTitle: String
    let sourceID: String
    let chapterID: String
    let chapterURL: String
    let chapterTitle: String
    let chapterIndex: Int
    let utf16Location: Int
    let utf16Length: Int
    let quoteText: String
    let prefixContext: String
    let suffixContext: String
    var style: BookHighlightStyle
    var color: BookHighlightColor
    var noteText: String
    let isExisting: Bool
    let createdAt: Date

    func makeEntry(updatedAt: Date = Date()) -> BookAnnotationEntry {
        BookAnnotationEntry(
            id: id,
            bookID: bookID,
            sourceID: sourceID,
            chapterID: chapterID,
            chapterURL: chapterURL,
            chapterTitle: chapterTitle,
            chapterIndex: chapterIndex,
            utf16Location: utf16Location,
            utf16Length: utf16Length,
            quoteText: quoteText,
            prefixContext: prefixContext,
            suffixContext: suffixContext,
            style: style,
            color: color,
            noteText: noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : noteText,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}

struct ReaderQuoteSharePayload: Identifiable, Equatable {
    let id = UUID().uuidString
    let bookTitle: String
    let author: String
    let chapterTitle: String
    let quoteText: String
    let noteText: String?

    var formattedPlainText: String {
        var parts = ["「\(quoteText)」"]
        if let note = noteText?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
            parts.append("笔记：\(note)")
        }
        var attribution = "——《\(bookTitle)》"
        if !author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            attribution += " · \(author)"
        }
        if !chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            attribution += "（\(chapterTitle)）"
        }
        parts.append(attribution)
        return parts.joined(separator: "\n")
    }
}

/// 在线阅读器与本地书阅读器共用的长按划线 / 笔记 / 分享协调器。
@MainActor
final class ReaderAnnotationController: ObservableObject {
    @Published private(set) var annotations: [BookAnnotationEntry] = []
    @Published var activeNoteDraft: ReaderNoteDraft?
    @Published var activeSharePayload: ReaderQuoteSharePayload?
    @Published var statusNotice: String?

    private var loadedBookID: String?
    private weak var storedDatabaseRef: AnyObject?
    private var noticeTask: Task<Void, Never>?

    func load(bookID: String, repository: any BookAnnotationRepositoryProtocol) async {
        loadedBookID = bookID
        let items = (try? await repository.fetch(bookID: bookID)) ?? []
        guard loadedBookID == bookID else { return }
        annotations = items
    }

    func handleSelectionAction(
        _ context: ReaderSelectionActionContext,
        chapterText: String,
        bookID: String,
        bookTitle: String,
        author: String,
        repository: any BookAnnotationRepositoryProtocol,
        onReadFromHere: (ReaderRoleSelection, String) -> Void,
        onToast: @escaping (String) -> Void
    ) {
        let selection = context.selection
        switch context.action {
        case .readFromHere:
            onReadFromHere(selection, chapterText)

        case .copy:
            publishToast("已复制", onToast: onToast)

        case .underline:
            Task {
                await toggleOrCreateUnderline(
                    context: context,
                    chapterText: chapterText,
                    bookID: bookID,
                    repository: repository,
                    onToast: onToast
                )
            }

        case .writeNote:
            let existing = matchingAnnotation(for: selection, chapterURL: context.chapterURL)
            let captured = BookAnnotationAnchorResolver.captureContext(in: chapterText, range: selection.range)
            let quote = captured.quote.isEmpty ? selection.text : captured.quote
            activeNoteDraft = ReaderNoteDraft(
                id: existing?.id ?? UUID().uuidString,
                bookID: bookID,
                bookTitle: bookTitle,
                sourceID: selection.sourceID,
                chapterID: selection.chapterID,
                chapterURL: context.chapterURL,
                chapterTitle: context.chapterTitle,
                chapterIndex: selection.chapterIndex,
                utf16Location: existing?.utf16Location ?? selection.range.location,
                utf16Length: existing?.utf16Length ?? selection.range.length,
                quoteText: existing?.quoteText ?? quote,
                prefixContext: existing?.prefixContext ?? captured.prefix,
                suffixContext: existing?.suffixContext ?? captured.suffix,
                style: existing?.style ?? .wave,
                color: existing?.color ?? .terracotta,
                noteText: existing?.noteText ?? "",
                isExisting: existing != nil,
                createdAt: existing?.createdAt ?? Date()
            )

        case .share:
            let existing = matchingAnnotation(for: selection, chapterURL: context.chapterURL)
            activeSharePayload = ReaderQuoteSharePayload(
                bookTitle: bookTitle,
                author: author,
                chapterTitle: context.chapterTitle,
                quoteText: selection.text,
                noteText: existing?.trimmedNote
            )

        case .updateAnnotationStyle(let id, let style, let color):
            Task {
                await updateStyle(id: id, style: style, color: color, bookID: bookID, repository: repository)
            }

        case .deleteAnnotation(let id):
            Task {
                await delete(id: id, bookID: bookID, repository: repository, onToast: onToast)
            }

        case .addBookmark, .configureRole, .lookupDictionary:
            break
        }
    }

    func saveDraft(
        _ draft: ReaderNoteDraft,
        repository: any BookAnnotationRepositoryProtocol,
        onToast: @escaping (String) -> Void
    ) async {
        let entry = draft.makeEntry()
        do {
            try await repository.save(entry)
            await load(bookID: draft.bookID, repository: repository)
            publishToast(entry.hasNote ? "笔记已保存" : "已更新划线", onToast: onToast)
        } catch {
            publishToast("保存失败：\(error.localizedDescription)", onToast: onToast)
        }
    }

    func delete(
        id: String,
        bookID: String,
        repository: any BookAnnotationRepositoryProtocol,
        onToast: @escaping (String) -> Void
    ) async {
        do {
            try await repository.remove(id: id)
            await load(bookID: bookID, repository: repository)
            publishToast("已删除划线", onToast: onToast)
        } catch {
            publishToast("删除失败：\(error.localizedDescription)", onToast: onToast)
        }
    }

    private func toggleOrCreateUnderline(
        context: ReaderSelectionActionContext,
        chapterText: String,
        bookID: String,
        repository: any BookAnnotationRepositoryProtocol,
        onToast: @escaping (String) -> Void
    ) async {
        let selection = context.selection
        if let existing = matchingAnnotation(for: selection, chapterURL: context.chapterURL),
           existing.utf16Location == selection.range.location,
           existing.utf16Length == selection.range.length,
           !existing.hasNote {
            await delete(id: existing.id, bookID: bookID, repository: repository, onToast: onToast)
            return
        }

        let captured = BookAnnotationAnchorResolver.captureContext(in: chapterText, range: selection.range)
        let quote = captured.quote.isEmpty ? selection.text : captured.quote
        let existing = matchingAnnotation(for: selection, chapterURL: context.chapterURL)
        let entry = BookAnnotationEntry(
            id: context.pendingAnnotationID ?? existing?.id ?? UUID().uuidString,
            bookID: bookID,
            sourceID: selection.sourceID,
            chapterID: selection.chapterID,
            chapterURL: context.chapterURL,
            chapterTitle: context.chapterTitle,
            chapterIndex: selection.chapterIndex,
            utf16Location: selection.range.location,
            utf16Length: selection.range.length,
            quoteText: quote,
            prefixContext: captured.prefix,
            suffixContext: captured.suffix,
            style: existing?.style ?? .wave,
            color: existing?.color ?? .terracotta,
            noteText: existing?.noteText,
            createdAt: existing?.createdAt ?? Date(),
            updatedAt: Date()
        )
        // 菜单已切换为样式条，紧接着的改色 / 改样式 / 写笔记需要立即能找到这条划线，
        // 因此先在内存中生效，再异步落库；失败时回读数据库回滚。
        if let index = annotations.firstIndex(where: { $0.id == entry.id }) {
            annotations[index] = entry
        } else {
            annotations.append(entry)
        }
        do {
            try await repository.save(entry)
            await load(bookID: bookID, repository: repository)
        } catch {
            await load(bookID: bookID, repository: repository)
            publishToast("划线保存失败：\(error.localizedDescription)", onToast: onToast)
        }
    }

    private func updateStyle(
        id: String,
        style: BookHighlightStyle,
        color: BookHighlightColor,
        bookID: String,
        repository: any BookAnnotationRepositoryProtocol
    ) async {
        guard var entry = annotations.first(where: { $0.id == id }) else { return }
        entry.style = style
        entry.color = color
        entry.updatedAt = Date()
        do {
            try await repository.save(entry)
            await load(bookID: bookID, repository: repository)
        } catch {
            // 保留现状等待下次操作
        }
    }

    private func matchingAnnotation(for selection: ReaderRoleSelection, chapterURL: String) -> BookAnnotationEntry? {
        annotations.first { entry in
            guard BookAnnotationAnchorResolver.belongs(
                entry,
                toChapterID: selection.chapterID,
                chapterURL: chapterURL,
                chapterIndex: selection.chapterIndex,
                sourceID: selection.sourceID
            ) else {
                return false
            }
            if entry.utf16Location == selection.range.location && entry.utf16Length == selection.range.length {
                return true
            }
            return NSIntersectionRange(entry.utf16Range, selection.range).length == selection.range.length
                && entry.utf16Range.length == selection.range.length
        }
    }

    private func publishToast(_ message: String, onToast: @escaping (String) -> Void) {
        onToast(message)
        noticeTask?.cancel()
        statusNotice = message
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            if self?.statusNotice == message {
                self?.statusNotice = nil
            }
        }
    }

    /// 划线导出 PR3：导出入口不经过选区菜单的 `onToast` 回调，但想弹同一套 2 秒气泡提示
    /// （例如“暂无划线或笔记”），直接复用 publishToast 的逻辑，调用方不用关心内部计时器。
    func notify(_ message: String) {
        publishToast(message) { _ in }
    }
}

// MARK: - 写笔记弹窗

struct ReaderNoteEditorSheet: View {
    @State private var draft: ReaderNoteDraft
    let onSave: (ReaderNoteDraft) -> Void
    let onDelete: ((String) -> Void)?

    @Environment(\.dismiss) private var dismiss
    @FocusState private var isNoteFocused: Bool

    init(
        draft: ReaderNoteDraft,
        onSave: @escaping (ReaderNoteDraft) -> Void,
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
                    stylePickerSection
                    noteEditorSection
                    if draft.isExisting, let onDelete {
                        Button(role: .destructive) {
                            onDelete(draft.id)
                            dismiss()
                        } label: {
                            Label("删除这条划线与笔记", systemImage: "trash")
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
            .navigationTitle(draft.isExisting ? "编辑笔记" : "写笔记")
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
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(draft.color.swiftUIColor)
                    .frame(width: 3)
                Text(draft.quoteText)
                    .appFont(size: 15)
                    .foregroundStyle(.primary)
                    .lineLimit(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    private var stylePickerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("划线样式")
                .appFont(size: 13, weight: .medium)
                .foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ForEach(BookHighlightColor.allCases, id: \.self) { color in
                    Button {
                        draft.color = color
                    } label: {
                        Circle()
                            .fill(color.swiftUIColor)
                            .frame(width: 24, height: 24)
                            .overlay {
                                if draft.color == color {
                                    Circle().strokeBorder(Color.white, lineWidth: 2).padding(2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(color.title)
                }
                Spacer(minLength: 8)
                Picker("线型", selection: $draft.style) {
                    ForEach(BookHighlightStyle.allCases, id: \.self) { style in
                        Text(style.title).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 185)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }

    private var noteEditorSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("我的想法")
                .appFont(size: 13, weight: .medium)
                .foregroundStyle(.secondary)
            ZStack(alignment: .topLeading) {
                TextEditor(text: $draft.noteText)
                    .focused($isNoteFocused)
                    .frame(minHeight: 140)
                    .padding(8)
                    .scrollContentBackgroundHiddenCompat()
                if draft.noteText.isEmpty {
                    Text("写下这一段的感想或批注…")
                        .appFont(size: 15)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 16)
                        .allowsHitTesting(false)
                }
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
        }
    }
}

private extension View {
    @ViewBuilder
    func scrollContentBackgroundHiddenCompat() -> some View {
        if #available(iOS 16.0, *) {
            scrollContentBackground(.hidden)
        } else {
            self
        }
    }
}

// MARK: - 书摘分享弹窗（金句卡片图 + 纯文本）

struct ReaderQuoteShareSheet: View {
    let payload: ReaderQuoteSharePayload
    let onCopiedText: () -> Void

    @State private var includesNote = true
    @State private var isDarkCard = false
    @StateObject private var sharePresenter = SystemSharePresenter()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CompatibleNavigationRoot {
            VStack(spacing: 16) {
                ScrollView {
                    quoteCardView
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                }

                VStack(spacing: 12) {
                    HStack(spacing: 12) {
                        if let note = payload.noteText, !note.isEmpty {
                            Toggle("附带笔记", isOn: $includesNote)
                                .toggleStyle(.button)
                                .appFont(size: 13, weight: .medium)
                        }
                        Toggle("深色卡片", isOn: $isDarkCard)
                            .toggleStyle(.button)
                            .appFont(size: 13, weight: .medium)
                        Spacer()
                    }
                    .padding(.horizontal, 20)

                    HStack(spacing: 12) {
                        Button {
                            UIPasteboard.general.string = activePlainText
                            onCopiedText()
                            dismiss()
                        } label: {
                            Label("复制文字", systemImage: "doc.on.doc")
                                .appFont(size: 15, weight: .medium)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            shareText()
                        } label: {
                            Label("分享文字", systemImage: "text.quote")
                                .appFont(size: 15, weight: .medium)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                        }
                        .buttonStyle(.bordered)

                        Button {
                            shareCardImage()
                        } label: {
                            Label("分享卡片", systemImage: "photo")
                                .appFont(size: 15, weight: .semibold)
                                .frame(maxWidth: .infinity)
                                .frame(height: 46)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 16)
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .background(SystemShareAnchor(presenter: sharePresenter).frame(width: 0, height: 0))
            .navigationTitle("分享书摘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private var activePlainText: String {
        let effectiveNote = includesNote ? payload.noteText : nil
        return ReaderQuoteSharePayload(
            bookTitle: payload.bookTitle,
            author: payload.author,
            chapterTitle: payload.chapterTitle,
            quoteText: payload.quoteText,
            noteText: effectiveNote
        ).formattedPlainText
    }

    private var quoteCardView: some View {
        let bg = isDarkCard ? Color(red: 0.13, green: 0.13, blue: 0.14) : Color(red: 0.98, green: 0.96, blue: 0.92)
        let fg = isDarkCard ? Color(white: 0.92) : Color(red: 0.16, green: 0.14, blue: 0.12)
        let secondary = isDarkCard ? Color(white: 0.62) : Color(red: 0.45, green: 0.42, blue: 0.38)
        let accent = BookHighlightColor.terracotta.swiftUIColor

        return VStack(alignment: .leading, spacing: 18) {
            Text("“")
                .font(.system(size: 40, weight: .bold, design: .serif))
                .foregroundStyle(accent.opacity(0.85))
                .padding(.bottom, -14)

            Text(payload.quoteText)
                .font(.system(size: 18, design: .serif))
                .lineSpacing(8)
                .foregroundStyle(fg)
                .frame(maxWidth: .infinity, alignment: .leading)

            if includesNote, let note = payload.noteText?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(accent)
                        .frame(width: 3)
                    Text(note)
                        .font(.system(size: 14))
                        .lineSpacing(5)
                        .foregroundStyle(secondary)
                }
                .padding(.top, 2)
            }

            Rectangle()
                .fill(secondary.opacity(0.2))
                .frame(height: 0.5)

            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("《\(payload.bookTitle)》")
                        .font(.system(size: 14, weight: .semibold, design: .serif))
                        .foregroundStyle(fg)
                    let sub = [payload.author, payload.chapterTitle]
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                    if !sub.isEmpty {
                        Text(sub)
                            .font(.system(size: 12))
                            .foregroundStyle(secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                Text("红笺墨语")
                    .font(.system(size: 11, design: .serif))
                    .foregroundStyle(secondary.opacity(0.8))
            }
        }
        .padding(24)
        .frame(width: 335, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(bg)
                .shadow(color: .black.opacity(0.08), radius: 14, x: 0, y: 6)
        )
    }

    private func shareText() {
        sharePresenter.present(items: [activePlainText]) { _ in }
    }

    private func shareCardImage() {
        guard let image = renderCardImage() else {
            shareText()
            return
        }
        sharePresenter.present(items: [image, activePlainText]) { _ in }
    }

    private func renderCardImage() -> UIImage? {
        if #available(iOS 16.0, *) {
            let renderer = ImageRenderer(content: quoteCardView.padding(12))
            renderer.scale = UIScreen.main.scale
            return renderer.uiImage
        } else {
            let host = UIHostingController(rootView: quoteCardView.padding(12))
            host.view.backgroundColor = .clear
            let targetSize = host.sizeThatFits(in: CGSize(width: 360, height: CGFloat.greatestFiniteMagnitude))
            host.view.bounds = CGRect(origin: .zero, size: targetSize)
            host.view.layoutIfNeeded()
            let format = UIGraphicsImageRendererFormat()
            format.scale = UIScreen.main.scale
            return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
                host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
            }
        }
    }
}
