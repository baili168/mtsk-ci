import SwiftUI
import ImageIO

struct LocalBookshelfSection: View {
    @ObservedObject var library: LocalBookLibrary
    @EnvironmentObject private var container: DependencyContainer
    let isEditing: Bool
    let displayMode: BookshelfDisplayMode
    let viewportWidth: CGFloat
    @Binding var requestedOpenBookID: String?
    @Binding var isShowingOverlay: Bool
    var selectedShelf: BookshelfShelfSelection = .primary
    var customGroups: [BookshelfCustomGroup] = []
    /// The masthead already renders this local book; do not duplicate its row below.
    var hiddenBookID: String? = nil
    var onToast: ((String) -> Void)? = nil
    var onCreateGroupAndMove: ((String) -> Void)? = nil
    let selectedBookIDs: Set<String>
    let canChangeSelection: Bool
    let onBeginSelection: (String) -> Void
    let onSelectBook: (String) -> Void
    let onRemoveBook: (LocalBook) async -> Bool
    @State private var readingBook: LocalBook?
    /// 打开前在后台读取版式及识别漫画，呈现时直接使用结果。
    @State private var comicBookIDs: Set<String> = []
    @State private var epubSpineLayout = EPUBPublicationParser.SpineLayout.unknown
    @State private var recognizingBook: LocalBook?
    @State private var preloadedPaging: (bookID: String, store: LocalBookPagingStore)?
    @Binding var pinnedBookIDs: [String]
    @State private var revealedSwipeID: String?

    private func open(_ book: LocalBook) {
        guard readingBook == nil else { return }
        guard book.format == .epub else { present(book); return }
        let preference = UserDefaults.standard.object(forKey: book.originalEPUBPreferenceKey) as? Bool
        let root = LocalBookReaderView.contentRoot(for: book, in: library)
        Task {
            let (layout, isComic) = await Task.detached(priority: .userInitiated) {
                let layout = (try? EPUBPublicationParser.spineLayout(in: root)) ?? .unknown
                let isComic = preference != true && !layout.containsFixedPage && LocalComicPages.isComic(book, root: root)
                return (layout, isComic)
            }.value
            if isComic { comicBookIDs.insert(book.id) } else { comicBookIDs.remove(book.id) }
            present(book, epubSpineLayout: layout)
        }
    }

    /// 与在线书架一样翻开封面，铺满屏幕时无动画弹出阅读器；不能播放时照常弹出。
    private func present(_ book: LocalBook, epubSpineLayout: EPUBPublicationParser.SpineLayout = .unknown) {
        self.epubSpineLayout = epubSpineLayout
        let preference = UserDefaults.standard.object(forKey: book.originalEPUBPreferenceKey) as? Bool
        let opensOriginal = book.format == .epub && (preference ?? epubSpineLayout.isEntirelyFixed)
        if book.format != .pdf, !opensOriginal, !comicBookIDs.contains(book.id), !book.chapters.isEmpty {
            let store = LocalBookPagingStore(book: book)
            let initialChapter = min(max(0, book.chapterIndex), max(0, book.chapters.count - 1))
            let transform = ReadAloudTextTransform(rawValue: UserDefaults.standard.integer(forKey: "fanjianZi")) ?? .original
            Task { await store.load(index: initialChapter, count: book.chapters.count, transform: transform) }
            preloadedPaging = (book.id, store)
        } else {
            preloadedPaging = nil
        }
        readingBook = book
    }

    /// 阅读器的返回：合上封面再缩回书架。返回 false 时阅读器自己 dismiss。
    private func close(_ book: LocalBook) -> Bool {
        guard readingBook?.id == book.id else { return false }
        readingBook = nil
        return true
    }

    @State private var deletingBook: LocalBook?
    @State private var editingBook: LocalBook?
    @State private var coverPickerBook: LocalBook?

    private var listColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 360), spacing: 0, alignment: .top)]
    }

    private var displayedBooks: [LocalBook] {
        let validGroupIDs = Set(customGroups.map(\.id))
        let books = library.books.filter {
            $0.matchesShelf(selectedShelf, validGroupIDs: validGroupIDs) && $0.id != hiddenBookID
        }
        let ordered = books.sorted {
            ($0.lastReadAt ?? $0.importedAt) > ($1.lastReadAt ?? $1.importedAt)
        }
        return BookshelfPinStore.applying(pinnedBookIDs, to: ordered) { "local:\($0.id)" }
    }

    private var presentsOverlay: Bool {
        readingBook != nil || editingBook != nil || coverPickerBook != nil
            || recognizingBook != nil || deletingBook != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if library.isImporting, selectedShelf == .primary {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在导入本地书籍…")
                        .appFont(size: 13)
                        .foregroundStyle(.secondary)
                }
                .padding(AppSpacing.standard)
            }
            if !displayedBooks.isEmpty {
                if AppSkinLayout.active.localShelf.isInk {
                    InkSectionHeader(title: "本地书籍", trailing: "\(displayedBooks.count) 本")
                        .padding(.horizontal, AppSpacing.standard)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                } else {
                    Text("本地书籍")
                        .appFont(size: 13, weight: .semibold)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, AppSpacing.standard)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                }

                if displayMode == .cover {
                    BookshelfCoverGrid(viewportWidth: viewportWidth) { preset in
                        ForEach(displayedBooks) { book in
                            localBookCell(book) { localCoverCard(book, preset: preset) }
                        }
                    }
                    .padding(.bottom, AppSpacing.standard)
                } else {
                    LazyVGrid(columns: listColumns, alignment: .leading, spacing: 0) {
                        ForEach(displayedBooks) { book in
                            localBookCell(book) { localListRow(book) }
                        }
                    }
                }
            }
        }
        .foregroundStyle(Color.primary)
        .sheet(item: $editingBook) { book in
            BookMetadataEditor(
                title: book.title,
                localCoverPath: book.effectiveCoverPath.flatMap { try? LocalBookFiles.resource($0, in: LocalBookFiles.directory(book.id)).path },
                author: book.author,
                sourceType: "text",
                searchBookCoversUseCase: container.searchBookCoversUseCase
            ) { title, data, reset in
                try await library.edit(id: book.id, title: title, coverData: data, removeCustomCover: reset)
            }
        }
#if canImport(UIKit)
        .sheet(item: $coverPickerBook) { book in
            SourceCoverPickerSheet(
                initialTitle: book.title,
                author: book.author,
                currentSourceID: "",
                currentCoverURL: nil,
                preferredSourceType: "text",
                useCase: container.searchBookCoversUseCase
            ) { data in
                try await library.edit(id: book.id, title: book.title, coverData: data, removeCustomCover: false)
            }
        }
#endif
        .sheet(item: $recognizingBook) { book in
            LocalTXTChapterEditor(book: book, library: library)
        }
        .fullScreenCover(item: $readingBook) { book in
            // 纯图片 EPUB 按漫画打开（竖向滚动，轻点显示返回栏），其余走正文阅读器。
            Group {
                if comicBookIDs.contains(book.id) {
                    LocalComicReaderView(book: book, library: library)
                } else {
                    LocalBookReaderView(
                        book: book,
                        library: library,
                        epubSpineLayout: epubSpineLayout,
                        preloadedPaging: preloadedPaging?.bookID == book.id ? preloadedPaging?.store : nil
                    )
                }
            }
            // 全屏模态在 iOS 15/16 不继承自定义环境，这里显式传入。
            .environment(\.bookCloseAction, BookCloseAction { close(book) })
            .readerSystemStatusBarHost(defaultColorScheme: nil)
        }
        .onChangeCompat(of: readingBook?.id) { id in
            if id == nil {
                preloadedPaging = nil
            }
        }
        .onChangeCompat(of: requestedOpenBookID) { id in
            guard let id else { return }
            requestedOpenBookID = nil
            // The masthead hides its book from displayedBooks, but still opens
            // it through this binding.
            if !isEditing, let book = library.books.first(where: { $0.id == id }) { open(book) }
        }
        .onChangeCompat(of: presentsOverlay) { isShowingOverlay = $0 }
        .onAppear { isShowingOverlay = presentsOverlay }
        .onDisappear {
            if readingBook == nil { isShowingOverlay = false }
        }
        .alert("删除本地书籍？", isPresented: Binding(get: { deletingBook != nil }, set: { if !$0 { deletingBook = nil } }), presenting: deletingBook) { book in
            Button("取消", role: .cancel) { deletingBook = nil }
            Button("删除", role: .destructive) {
                Task { _ = await onRemoveBook(book) }
                deletingBook = nil
            }
        } message: { _ in Text("将删除应用内的书籍、资源和阅读进度，原始文件不受影响。") }
    }
    @ViewBuilder
    private func localBookCell<Card: View>(_ book: LocalBook, @ViewBuilder card: @escaping () -> Card) -> some View {
        let identifier = "bookshelf.local.\(book.id)"
        if isEditing {
            BookshelfSelectionButton(title: book.title, identifier: identifier,
                isSelected: selectedBookIDs.contains(book.id), isCover: displayMode == .cover,
                action: { onSelectBook(book.id) }, label: card)
                .disabled(!canChangeSelection)
        } else {
            BookshelfSwipeRow(
                id: "local:\(book.id)",
                isPinned: pinnedBookIDs.contains("local:\(book.id)"),
                revealedID: $revealedSwipeID,
                onPin: { togglePin(book) },
                onDelete: { deletingBook = book },
                onTap: { open(book) },
                onTapCover: nil
            ) { _ in
                card()
                    .contentShape(Rectangle())
                    .contextMenu {
                Button { editingBook = book } label: { Label("编辑书籍", systemImage: "pencil") }
                Button { coverPickerBook = book } label: { Label("从其他源获取封面", systemImage: "photo.on.rectangle.angled") }
                if book.format == .txt {
                    Button { recognizingBook = book } label: { Label("重新识别目录", systemImage: "list.bullet.rectangle") }
                }
                BookshelfMoveGroupMenu(
                    bookID: "local:\(book.id)",
                    currentGroupID: book.groupID,
                    customGroups: customGroups,
                    onSelectGroup: { groupID in move(book, to: groupID) },
                    onCreateAndMove: onCreateGroupAndMove.map { handler in { handler(book.id) } }
                )
                Button(role: .destructive) { deletingBook = book } label: { Label("删除本地书籍", systemImage: "trash") }
                    }
            }
            .accessibilityIdentifier(identifier)
        }
    }

    private func togglePin(_ book: LocalBook) {
        let key = "local:\(book.id)"
        pinnedBookIDs = BookshelfPinStore.toggle(key, in: pinnedBookIDs)
        UserDefaults.standard.set(pinnedBookIDs, forKey: BookshelfPinStore.key)
        onToast?(pinnedBookIDs.contains(key) ? "已置顶" : "已取消置顶")
    }

    private func localListRow(_ book: LocalBook) -> some View {
        HStack(alignment: .top, spacing: 16) {
            localCover(book, preset: .shelfRow)
            VStack(alignment: .leading, spacing: 0) {
                Text(book.title)
                    .appFont(size: 18)
                    .foregroundStyle(InkPaper.primaryStyle)
                    .lineLimit(1)
                    .padding(.top, 3)
                Spacer(minLength: 6)
                Text(book.author.isEmpty ? book.format.rawValue.uppercased() : book.author)
                    .appFont(size: 15)
                    .foregroundStyle(InkPaper.secondaryStyle)
                    .lineLimit(1)
                localStatusLine(book)
                    .padding(.top, 3)
            }
            .frame(height: 84, alignment: .topLeading)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func localCoverCard(_ book: LocalBook, preset: AppBookCoverPreset) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            localCover(book, preset: preset)
            Text(book.title)
                .appFont(size: 14, weight: ShelfCoverAppearanceKind.active.titleWeight)
                .foregroundStyle(InkPaper.primaryStyle)
                .lineLimit(1)
            if !book.author.isEmpty {
                Text(book.author)
                    .appFont(size: 11)
                    .foregroundStyle(InkPaper.secondaryStyle)
                    .lineLimit(1)
            }
            Text(book.lastReadAt == nil ? String(localized: "未读") : progressText(book))
                .appFont(size: 11)
                .foregroundStyle(InkPaper.secondaryStyle)
                .lineLimit(1)
        }
        .frame(width: preset.width, alignment: .leading)
        .contentShape(Rectangle())
    }

    /// 经典：原来的系统灰占位 + 发丝描边。新版：和在线书同一套纸墨封面（暖色占位、投影、书脊）。
    private func localCover(_ book: LocalBook, preset: AppBookCoverPreset) -> some View {
        let ink = AppSkinLayout.active.localShelf.isInk
        let cornerRadius = ink ? max(6, preset.cornerRadius) : preset.cornerRadius
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let cover = LocalBookCover(book: book, width: preset.width, height: preset.height)
            .frame(width: preset.width, height: preset.height)
            .clipShape(shape)
        return Group {
            if ink {
                cover
                    .overlay(shape.stroke(InkPaper.hairline, lineWidth: 0.5))
                    .shadow(color: .black.opacity(0.14), radius: 4, x: 0, y: 3)
                    .shadow(color: .black.opacity(0.06), radius: 1, x: 0, y: 1)
            } else {
                cover.overlay(shape.strokeBorder(AppPalette.hairline, lineWidth: 0.6))
            }
        }
    }

    /// 新版：未读的书用一枚朱砂「离线」小标，读过的显示进度；经典保持原来的一行灰字。
    @ViewBuilder
    private func localStatusLine(_ book: LocalBook) -> some View {
        if AppSkinLayout.active.localShelf.isInk, book.lastReadAt == nil {
            HStack(spacing: 6) {
                InkChip(text: "未读", emphasized: true)
                Text(book.chapters.isEmpty ? "离线可读" : "共 \(book.chapters.count) 章 · 离线可读")
                    .appFont(size: 15)
                    .foregroundStyle(InkPaper.inkSecondary)
                    .lineLimit(1)
            }
        } else {
            Text(book.lastReadAt == nil
                ? (book.chapters.isEmpty ? "未读 · 离线可读" : "未读 · 共 \(book.chapters.count) 章 · 离线可读")
                : progressText(book))
                .appFont(size: 15)
                .foregroundStyle(InkPaper.secondaryStyle)
                .lineLimit(1)
        }
    }

    private func progressText(_ book: LocalBook) -> String {
        if book.format == .pdf {
            let pages = book.pdfPageCount ?? book.chapters.count
            let remaining = max(0, pages - book.chapterIndex - 1)
            return "读到第 \(book.chapterIndex + 1) 页 · PDF · 剩\(remaining)页"
        }
        let title = book.chapters.indices.contains(book.chapterIndex) ? book.chapters[book.chapterIndex].title : "继续阅读"
        let percent = Int((book.storedWholeBookProgress * 100).rounded())
        let remaining = max(0, book.chapters.count - book.chapterIndex - 1)
        return "\(title) · \(percent)% · 剩\(remaining)章"
    }

    private func move(_ book: LocalBook, to groupID: String?) {
        Task {
            do {
                try await library.move(id: book.id, toGroupID: groupID)
                onToast?(String(localized: "已移动书籍分组"))
            } catch {
                onToast?(String(localized: "移动失败：\(error.localizedDescription)"))
            }
        }
    }
}

struct LocalBookCover: View {
    let book: LocalBook
    var width: CGFloat = 60
    var height: CGFloat = 84
    @State private var image: UIImage?
    var body: some View {
        ZStack {
            if AppSkinLayout.active.localShelf.isInk {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                        .overlay(InkBookSpine(coverWidth: width))
                } else {
                    InkPlaceholderCover(title: book.title, kind: .text,
                                        width: width, height: height, cornerRadius: 6)
                        .overlay(alignment: .bottom) {
                            Text(book.format.rawValue.uppercased())
                                .font(.system(size: 8, weight: .bold, design: .rounded))
                                .tracking(0.6)
                                .foregroundStyle(Color.white.opacity(0.85))
                                .padding(.bottom, 7)
                                .padding(.leading, 5)
                        }
                }
            } else {
                Color(.secondarySystemBackground)
                if let image { Image(uiImage: image).resizable().scaledToFill() }
                else {
                    VStack(spacing: AppSpacing.small) {
                        Image(systemName: book.format == .pdf ? "doc.richtext" : "book.closed").font(.title2)
                        Text(book.format.rawValue.uppercased()).font(.caption2.weight(.semibold))
                    }.foregroundStyle(.secondary)
                }
            }
        }
        .task(id: book.effectiveCoverPath) {
            image = nil
            guard let path = book.effectiveCoverPath else { return }
            let bookID = book.id
            let maxPixelSize = Int(height * 3)
            let thumbnail = await Task.detached(priority: .utility) {
                guard let url = try? LocalBookFiles.resource(path, in: LocalBookFiles.directory(bookID)),
                      let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maxPixelSize, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) else { return nil as UIImage? }
                return UIImage(cgImage: thumbnail)
            }.value
            if !Task.isCancelled { image = thumbnail }
        }
    }
}
