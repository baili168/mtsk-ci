//
//  BookshelfHomePane.swift
//  mtsk
//
//  Extracted from RootView for better maintainability
//

import SwiftUI

enum BookshelfDisplayMode: String {
    case list
    case cover

    var title: String {
        switch self {
        case .list:
            return String(localized: "列表")
        case .cover:
            return String(localized: "书封")
        }
    }
}

struct BookshelfCoverGrid<Content: View>: View {
    let viewportWidth: CGFloat
    @ViewBuilder let content: (AppBookCoverPreset) -> Content
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let appearance = ShelfCoverAppearanceKind.active
        Group {
            if appearance.usesFullColorCoverGrid {
                let inset = appearance.fullColorGridPadding
                // Use the window width so rotation updates both sections together.
                let available = max(viewportWidth - inset * 2, 1)
                let spacing: CGFloat = 14
                let count = appearance.reducesColumnsAtAccessibilitySizes && dynamicTypeSize.isAccessibilitySize
                    ? 2 : max(3, Int((available + spacing) / 124))
                let width = max(1, floor((available - CGFloat(count - 1) * spacing) / CGFloat(count)))
                let columns = Array(repeating: GridItem(.fixed(width), spacing: spacing, alignment: .top), count: count)
                let preset = AppBookCoverPreset.custom(width: width, height: (width / 0.71).rounded(), cornerRadius: 7)
                LazyVGrid(columns: columns, alignment: .leading, spacing: appearance.fullColorGridRowSpacing) {
                    content(preset)
                }
                .padding(.horizontal, inset)
            } else {
                let columns = [GridItem(.adaptive(minimum: 96, maximum: 120), spacing: appearance.standardGridColumnSpacing)]
                LazyVGrid(columns: columns, spacing: appearance.standardGridRowSpacing) {
                    content(.shelfGrid)
                }
                .padding(.horizontal, AppSpacing.standard)
            }
        }
        .padding(.top, 10)
    }
}

private struct DeferredShelfAction: Equatable {
    enum Kind { case open, edit, coverPicker, detail, sourceSwitch }
    let bookID: String
    let kind: Kind
}

private struct BookshelfBackdropOffset: PreferenceKey {
    static let coordinateSpace = "bookshelf.backdrop.viewport"
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }

    static func bounded(_ offset: CGFloat) -> CGFloat {
        min(max(offset.rounded(), -60), 320)
    }
}

private struct BookshelfBackdrop: ViewModifier {
    let sceneHeight: CGFloat?
    let animationEnabled: Bool
    @State private var scrollOffset: CGFloat = 0
    @State private var isScrolling = false

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    sceneHeight == nil ? 0 : BookshelfBackdropOffset.bounded(geometry.contentOffset.y + geometry.contentInsets.top)
                } action: { _, offset in
                    scrollOffset = offset
                }
                .onScrollPhaseChange { _, phase in
                    isScrolling = sceneHeight != nil && phase.isScrolling
                }
                .background(alignment: .top) { backdrop }
        } else {
            content
                .coordinateSpace(name: BookshelfBackdropOffset.coordinateSpace)
                .onPreferenceChange(BookshelfBackdropOffset.self) { offset in
                    guard scrollOffset != offset else { return }
                    isScrolling = sceneHeight != nil
                    scrollOffset = offset
                }
                .task(id: scrollOffset) {
                    // Earlier systems report positions but no scroll phases.
                    guard isScrolling else { return }
                    do { try await Task.sleep(nanoseconds: 140_000_000) } catch { return }
                    isScrolling = false
                }
                .background(alignment: .top) { backdrop }
        }
    }

    @ViewBuilder
    private var backdrop: some View {
        if let sceneHeight {
            BlackHoleShelfBackdrop(scrollOffset: scrollOffset, sceneHeight: sceneHeight)
                .environment(\.blackHoleAnimationEnabled, animationEnabled && !isScrolling)
        }
    }
}

private enum BookshelfSecondaryRoute: Hashable, Identifiable {
    case detail(BookshelfItemViewData)
    case sourceSwitch(BookshelfItemViewData)

    var id: String {
        switch self {
        case .detail(let item):
            return "detail-\(item.bookID)"
        case .sourceSwitch(let item):
            return "switch-\(item.bookID)"
        }
    }

    var item: BookshelfItemViewData {
        switch self {
        case .detail(let item), .sourceSwitch(let item):
            return item
        }
    }

    var opensSourceSwitch: Bool {
        if case .sourceSwitch = self {
            return true
        }
        return false
    }
}

struct BookshelfHomePane<Detail: View, Reader: View>: View {
    @EnvironmentObject private var container: DependencyContainer
    @Environment(\.blackHoleAnimationEnabled) private var themeAnimationEnabled
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject var viewModel: BookshelfViewModel
    @ObservedObject var localLibrary: LocalBookLibrary
    let viewportWidth: CGFloat
    let bottomSafeAreaInset: CGFloat
    let displayMode: BookshelfDisplayMode
    let selectedShelf: BookshelfShelfSelection
    let customGroups: [BookshelfCustomGroup]
    @Binding var isEditing: Bool
    var navigationResetRevision: Int = 0
    var onOpenDiscover: (() -> Void)? = nil
    var onShowPrimaryShelf: (() -> Void)? = nil
    /// 下拉更新的结果提示（装配层转给全局 toast）。
    var onToast: ((String) -> Void)? = nil
    var onToggleDisplayMode: (() -> Void)? = nil
    var onImport: (() -> Void)? = nil
    /// Masthead header actions: create/manage a shelf and import either kind of file.
    var onNewShelf: (() -> Void)? = nil
    var onManageShelf: (() -> Void)? = nil
    var onImportLocalBooks: (() -> Void)? = nil
    var onImportSources: (() -> Void)? = nil
    var onCreateGroupAndMoveOnline: ((String) -> Void)? = nil
    var onCreateGroupAndMoveLocal: ((String) -> Void)? = nil
    /// 第三个参数非空时：详情页是从书架阅读器里的「换源」推进来的，换源成功把结果交回这里，
    /// 由书架原地换掉阅读器，而不是在详情页上再推一个新的。
    let detailFactory: (BookshelfItemViewData, Bool, ((PreparedSourceSwitch) -> Void)?) -> Detail
    /// 阅读目标分流（文字/音频/漫画）由装配层单一真源提供：
    /// 书架首页不得自行判断 sourceType，否则漫画书会被文字阅读器接管。
    /// 第二个参数是换源入口：装配层接到后打开对应书籍的换源页。
    @ViewBuilder let readerFactory: (BookshelfItemViewData, @escaping () -> Void) -> Reader
    /// 装配层接管的开书方式（目前是有声书：交给根视图的全屏播放器）。返回 true 时
    /// 书架不再推阅读页、也不播翻书动画；同样不在书架这里判断 sourceType。
    var opensOutsideNavigation: ((BookshelfItemViewData) -> Bool)? = nil
    let onDelete: (BookshelfItemViewData) -> Void
    @State private var editingBook: BookshelfItemViewData?
    @State private var coverPickerBook: BookshelfItemViewData?
    @State private var pendingRoute: BookshelfSecondaryRoute?
    /// 阅读器里点「换源」：带换源页的详情页挂在阅读器的导航目标里面，叠在阅读器上（书架 → 阅读器 → 详情 → 换源）。
    /// 以前是设 pendingRoute，它和 readingItem 是并列在书架上的两个 isPresented 目标，同时为真时
    /// SwiftUI 会把阅读器退掉：取消或换源后都落到详情页、阅读器没了。
    @State private var readerSourceSwitchItem: BookshelfItemViewData?
    @State private var readingItem: BookshelfItemViewData?
    /// 首屏临时行期间对某本书发起的操作：补全后用完整的行再执行。临时行没有书源类型
    /// （漫画会落进文字阅读器），也没有自定义书名（编辑器会拿原书名覆盖用户改过的名字）。
    @State private var deferredAction: DeferredShelfAction?
    /// 正在播放翻书/合书动画的书：期间藏起它角上的更新点，免得被截进封面再放大。
    @State private var transitioningBookID: String?
    @AppStorage("bs_sortType") private var bookshelfSortTypeRaw = BookshelfSortMode.mixed.rawValue
    @AppStorage("bs_tapCoverOpensDetail") private var tapCoverOpensDetail = false
    @AppStorage("bs_showUpdateBadge") private var showsUpdateBadge = true
    @State private var pinnedBookIDs: [String] = BookshelfPinStore.load()
    @State private var revealedSwipeID: String?
    @State private var selectedStarBookID: BlackHoleShelfBook.ID?
    @State private var requestedLocalBookID: String?
    @State private var showsLocalShelfOverlay = false
    @State private var selectedOnlineBookIDs: Set<String> = []
    @State private var selectedLocalBookIDs: Set<String> = []
    @State private var isApplyingBookSelection = false
    @State private var confirmsSelectedDeletion = false
    /// 新版：书架首次出现的逐行浮入只播一次。
    @State private var hasRevealedRows = false

    private var validGroupIDs: Set<String> {
        Set(customGroups.map(\.id))
    }

    private var filteredLocalBooks: [LocalBook] {
        localLibrary.books.filter { $0.matchesShelf(selectedShelf, validGroupIDs: validGroupIDs) }
    }

    private var filteredBooks: [BookshelfItemViewData] {
        viewModel.displayCache.value(
            books: viewModel.books,
            revision: viewModel.booksRevision,
            selection: selectedShelf,
            mode: sortMode,
            pinned: pinnedBookIDs,
            validGroupIDs: validGroupIDs
        )
    }

    /// The masthead's "continue reading" card. Every shelf can have one; it is
    /// hidden while selecting or when the shelf has no online books.
    private var mastheadHeroBook: BookshelfItemViewData? {
        guard ShelfCoverAppearanceKind.active.headerStyle == .masthead, !isEditing else { return nil }
        return filteredBooks.first
    }

    /// Rows below the hero, without repeating the hero book itself.
    private var browseBooks: [BookshelfItemViewData] {
        guard let hero = mastheadHeroBook else { return filteredBooks }
        return filteredBooks.filter { $0.bookID != hero.bookID }
    }

    private var selectedBookCount: Int { selectedOnlineBookIDs.count + selectedLocalBookIDs.count }

    private func togglePin(_ item: BookshelfItemViewData) {
        withAnimation(.easeInOut(duration: 0.25)) {
            pinnedBookIDs = BookshelfPinStore.toggle(item.bookID, in: pinnedBookIDs)
        }
        UserDefaults.standard.set(pinnedBookIDs, forKey: BookshelfPinStore.key)
    }

    var body: some View {
        let orbitBooks = showsBlackHoleBackdrop ? BlackHoleShelfBook.recent(online: filteredBooks, local: filteredLocalBooks) : []
        let focusedBook = orbitBooks.first { $0.id == selectedStarBookID } ?? orbitBooks.first
        let focusedLocalID: String? = if case .local(let book)? = focusedBook { book.id } else { nil }
        let sceneHeight = blackHoleSceneHeight(hasBooks: !orbitBooks.isEmpty)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                if ShelfCoverAppearanceKind.active.headerStyle == .orbitScene {
                    blackHoleShelfHeader(orbitBooks: orbitBooks, focused: focusedBook, sceneHeight: sceneHeight)
                } else if ShelfCoverAppearanceKind.active.headerStyle == .masthead {
                    dengxiaShelfHeader
                } else {
                    if case .custom(let groupID) = selectedShelf,
                       let group = customGroups.first(where: { $0.id == groupID }) {
                        activeCustomShelfBanner(
                            groupName: group.name,
                            count: filteredBooks.count + filteredLocalBooks.count
                        )
                    }
                    HStack(spacing: 0) {
                        shelfSelectionButton
                        shelfDisplayButton
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, AppSpacing.small)
                }
                Section {
                    if !filteredLocalBooks.isEmpty || (selectedShelf == .primary && localLibrary.isImporting) {
                        LocalBookshelfSection(
                            library: localLibrary,
                            isEditing: isEditing,
                            displayMode: displayMode,
                            viewportWidth: viewportWidth,
                            requestedOpenBookID: $requestedLocalBookID,
                            isShowingOverlay: $showsLocalShelfOverlay,
                            focusedBookID: focusedLocalID,
                            selectedShelf: selectedShelf,
                            customGroups: customGroups,
                            onToast: onToast,
                            onCreateGroupAndMove: onCreateGroupAndMoveLocal,
                            onPresentBook: { id in
                                if showsBlackHoleBackdrop { selectedStarBookID = .local(id) }
                            },
                            selectedBookIDs: selectedLocalBookIDs,
                            canChangeSelection: !isApplyingBookSelection,
                            onBeginSelection: { id in
                                selectedLocalBookIDs = [id]
                                isEditing = true
                            },
                            onSelectBook: { id in Self.toggleSelection(id, in: &selectedLocalBookIDs) },
                            onRemoveBook: removeLocalBook
                        )
                    }
                    if filteredBooks.isEmpty {
                        if isAwaitingFirstLoad {
                            BookshelfLoadingPlaceholder(displayMode: displayMode)
                                .transition(.opacity)
                        } else if filteredLocalBooks.isEmpty {
                            bookshelfEmptyState
                        }
                    } else if displayMode == .list {
                        listView(focused: focusedBook?.id)
                    } else {
                        coverView(focused: focusedBook?.id)
                    }
                } header: {
                    if isEditing { selectionToolbar }
                }
            }
            .frame(width: viewportWidth, alignment: .leading)
            .padding(.bottom, bottomSafeAreaInset)
            .background {
                if #unavailable(iOS 16.4) { BookshelfVerticalBounceProbe().allowsHitTesting(false) }
            }
            .background(alignment: .top) {
                if #unavailable(iOS 18.0), showsBlackHoleBackdrop {
                    GeometryReader { geometry in
                        let y = geometry.frame(in: .named(BookshelfBackdropOffset.coordinateSpace)).minY
                        Color.clear.preference(key: BookshelfBackdropOffset.self,
                                               value: BookshelfBackdropOffset.bounded(-y))
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        }
        .frame(width: viewportWidth)
        .ignoresSafeArea(.container, edges: .bottom)
        .modifier(BookshelfBackdrop(
            sceneHeight: showsBlackHoleBackdrop ? sceneHeight : nil,
            animationEnabled: themeAnimationEnabled && readingItem == nil && pendingRoute == nil
                && editingBook == nil && coverPickerBook == nil && transitioningBookID == nil && !showsLocalShelfOverlay
        ))
        .bookshelfVerticalBounce()
        .accessibilityIdentifier("bookshelf.scroll")
        .overlay(alignment: .topTrailing) {
            if let progress = viewModel.catalogRefreshProgress {
                refreshBanner(progress)
                    .padding(.horizontal, BookshelfRowMetrics.horizontalInset)
                    .padding(.top, AppSpacing.small)
                    .allowsHitTesting(false)
            }
        }
        .scrollViewRefreshable {
            // 系统刷新控件负责转圈，书架上的提示只显示检查数量。
            await viewModel.load()
            await localLibrary.load()
            let currentShelfBookIDs = Set(filteredBooks.map(\.bookID))
            let summary = await viewModel.refreshAllCatalogs(bookIDs: currentShelfBookIDs)
            guard !Task.isCancelled, !summary.toastMessage.isEmpty else { return }
            onToast?(summary.toastMessage)
        }
        .compatibleNavigationDestination(item: $readingItem) { item in
            readerDestination(for: item)
                .environment(\.bookCloseAction, BookCloseAction { closeReader(item) })
                .environment(\.bookInteractiveCloseAction, BookInteractiveCloseAction(
                    canBegin: { BookOpenAnimator.shared.canBeginInteractiveClose(bookID: item.bookID) },
                    begin: { BookOpenAnimator.shared.beginInteractiveClose(bookID: item.bookID, onFinish: { transitioningBookID = nil }) },
                    update: { BookOpenAnimator.shared.updateInteractiveClose(progress: $0) },
                    finish: { BookOpenAnimator.shared.finishInteractiveClose() },
                    commit: {
                        BookOpenAnimator.shared.commitInteractiveClose {
                            var transaction = Transaction()
                            transaction.disablesAnimations = true
                            withTransaction(transaction) { readingItem = nil }
                        }
                    },
                    cancel: { BookOpenAnimator.shared.cancelInteractiveClose() }
                ))
        }
        .onChangeCompat(of: viewModel.isShowingProvisionalBooks) { provisional in
            guard !provisional, let action = deferredAction else { return }
            deferredAction = nil
            guard let item = viewModel.books.first(where: { $0.bookID == action.bookID }) else { return }
            switch action.kind {
            case .open: openReader(item)
            case .edit: editingBook = item
            case .coverPicker: coverPickerBook = item
            case .detail: pendingRoute = .detail(item)
            case .sourceSwitch: pendingRoute = .sourceSwitch(item)
            }
        }
        .animation(.easeOut(duration: 0.2), value: isAwaitingFirstLoad)
        .onChangeCompat(of: readingItem?.bookID) { bookID in
            // 阅读页从系统返回手势等其他途径离开：不再保留封面截图，恢复更新点。
            guard bookID == nil, let opened = transitioningBookID,
                  !BookOpenAnimator.shared.isAnimating else { return }
            BookOpenAnimator.shared.forgetCover(bookID: opened)
            transitioningBookID = nil
        }
        .compatibleNavigationDestination(item: $pendingRoute) { route in
            detailFactory(route.item, route.opensSourceSwitch, nil)
        }
        .onChangeCompat(of: navigationResetRevision) { _ in
            pendingRoute = nil
            readerSourceSwitchItem = nil
            readingItem = nil
            editingBook = nil
            coverPickerBook = nil
            deferredAction = nil
            requestedLocalBookID = nil
            isEditing = false
        }
        .sheet(item: $editingBook) { item in
            BookMetadataEditor(
                title: item.title,
                localCoverPath: item.localCoverPath,
                coverURL: item.coverURL,
                sourceID: item.sourceID,
                author: item.author,
                sourceType: item.sourceType,
                searchBookCoversUseCase: container.searchBookCoversUseCase
            ) { title, data, reset in
                try await viewModel.edit(bookID: item.bookID, title: title, coverData: data, removeCustomCover: reset)
            }
        }
#if canImport(UIKit)
        .sheet(item: $coverPickerBook) { item in
            SourceCoverPickerSheet(
                initialTitle: item.title,
                author: item.author,
                currentSourceID: item.sourceID,
                currentCoverURL: item.coverURL,
                preferredSourceType: item.sourceType,
                useCase: container.searchBookCoversUseCase
            ) { data in
                try await viewModel.updateCustomCover(bookID: item.bookID, coverData: data)
                onToast?(String(localized: "已更新书籍封面"))
            }
        }
#endif
        .onChangeCompat(of: isEditing) { editing in
            resetRevealedRow()
            if !editing { clearSelection() }
        }
        .onChangeCompat(of: displayMode) { _ in resetRevealedRow() }
        .onChangeCompat(of: selectedShelf) { _ in
            clearSelection()
            selectedStarBookID = nil
            requestedLocalBookID = nil
            showsLocalShelfOverlay = false
            resetRevealedRow()
        }
        .onChangeCompat(of: viewModel.booksRevision) { _ in
            guard !viewModel.isShowingProvisionalBooks, !selectedOnlineBookIDs.isEmpty else { return }
            selectedOnlineBookIDs.formIntersection(filteredBooks.map(\.bookID))
        }
        .onChangeCompat(of: localLibrary.books) { _ in
            guard !selectedLocalBookIDs.isEmpty else { return }
            selectedLocalBookIDs.formIntersection(filteredLocalBooks.map(\.id))
        }
        .alert("删除选中的书籍？", isPresented: $confirmsSelectedDeletion) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { applySelection(.delete) }
        } message: {
            Text("将永久删除选中的书籍及其应用内数据。")
        }
        .onDisappear { resetRevealedRow() }
        .ignoresSafeArea(.keyboard)
        // 抽屉手势的放行状态跟展开中的行走：没有展开的行就一定放开。
        .onChangeCompat(of: revealedSwipeID) { revealed in
            if revealed == nil { BookshelfSwipeGate.isBlockingDrawer = false }
        }
        .onChangeCompat(of: displayMode) { _ in collapseSwipeRows() }
        .onChangeCompat(of: selectedShelf) { _ in collapseSwipeRows() }
        .onChangeCompat(of: isEditing) { _ in collapseSwipeRows() }
        .onDisappear { collapseSwipeRows() }
    }

    private var selectionToolbar: some View {
        HStack(spacing: AppSpacing.standard) {
            Text("已选 \(selectedBookCount) 本")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("bookshelf.selection.count")
            Spacer(minLength: 0)
            BookshelfMoveGroupMenu(
                bookID: "selection",
                currentGroupID: selectionGroupID,
                customGroups: customGroups,
                onSelectGroup: { applySelection(.move($0)) },
                compactLabel: true
            )
            .disabled(selectedBookCount == 0 || (customGroups.isEmpty && selectedShelf == .primary))
            Button(role: .destructive) { confirmsSelectedDeletion = true } label: {
                Image(systemName: "trash")
                    .frame(minWidth: AppControlMetrics.minimumTouchTarget, minHeight: AppControlMetrics.minimumTouchTarget)
            }
            .foregroundStyle(.red)
            .accessibilityLabel("删除所选书籍")
            .accessibilityIdentifier("bookshelf.selection.delete")
            .disabled(selectedBookCount == 0)
            Button("完成") { isEditing = false }
                .accessibilityIdentifier("bookshelf.selection.done")
        }
        .disabled(isApplyingBookSelection)
        .padding(.horizontal, AppSpacing.standard)
        .frame(minHeight: AppControlMetrics.minimumTouchTarget)
        .background(InkPaper.surface)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var selectionGroupID: String? {
        guard case .custom(let groupID) = selectedShelf else { return nil }
        return groupID
    }

    private func clearSelection() {
        selectedOnlineBookIDs.removeAll()
        selectedLocalBookIDs.removeAll()
        confirmsSelectedDeletion = false
    }

    private static func toggleSelection(_ id: String, in selection: inout Set<String>) {
        if !selection.insert(id).inserted { selection.remove(id) }
    }

    private enum SelectionAction {
        case move(String?)
        case delete
    }

    private func applySelection(_ action: SelectionAction) {
        guard !isApplyingBookSelection else { return }
        let onlineIDs = filteredBooks.map(\.bookID).filter { selectedOnlineBookIDs.contains($0) }
        let localBooks = filteredLocalBooks.filter { selectedLocalBookIDs.contains($0.id) }
        let count = onlineIDs.count + localBooks.count
        guard count > 0 else { return }
        isApplyingBookSelection = true
        Task { @MainActor in
            defer { isApplyingBookSelection = false }
            var onlineSucceeded: Set<String> = []
            var localSucceeded: Set<String> = []
            let message: String
            switch action {
            case .move(let groupID):
                onlineSucceeded = await viewModel.move(bookIDs: onlineIDs, toGroupID: groupID)
                let localIDs = Set(localBooks.map(\.id))
                do {
                    if !localIDs.isEmpty { try await localLibrary.move(ids: localIDs, toGroupID: groupID) }
                    localSucceeded = localIDs
                } catch {
                    localLibrary.errorMessage = error.localizedDescription
                }
                message = String(localized: "已移动 \(onlineSucceeded.count + localSucceeded.count) 本书籍")
            case .delete:
                for id in onlineIDs {
                    if await viewModel.remove(bookID: id) { onlineSucceeded.insert(id) }
                }
                for book in localBooks {
                    if await removeLocalBook(book) { localSucceeded.insert(book.id) }
                }
                message = String(localized: "已删除 \(onlineSucceeded.count + localSucceeded.count) 本书籍")
            }
            selectedOnlineBookIDs.subtract(onlineSucceeded)
            selectedLocalBookIDs.subtract(localSucceeded)
            let failures = count - onlineSucceeded.count - localSucceeded.count
            onToast?(failures == 0 ? message : String(localized: "\(message)，\(failures) 本处理失败"))
        }
    }

    private func removeLocalBook(_ book: LocalBook) async -> Bool {
        let id = LocalBookReadAloudSource.bookID(for: book)
        await ReadAloudSessionStore.shared.abandonResume(for: id)
        guard await localLibrary.remove(book) else { return false }
        do {
            try await container.readAloudProgressRepository.retire(bookID: id)
            try await container.readAloudProgressRepository.remove(bookID: id)
            try await container.bookAnnotationRepository.removeBook(bookID: id)
        } catch {
            localLibrary.errorMessage = "听书进度清理失败：\(error.localizedDescription)"
        }
        return true
    }

    private func collapseSwipeRows() {
        revealedSwipeID = nil
        BookshelfSwipeGate.isBlockingDrawer = false
    }

    private func resetRevealedRow() {
        if revealedSwipeID != nil {
            revealedSwipeID = nil
        }
        BookshelfSwipeGate.isBlockingDrawer = false
    }

    private var showsBlackHoleBackdrop: Bool {
        ShelfCoverAppearanceKind.active.showsOrbitScene && selectedShelf == .primary && !isEditing
    }

    private func blackHoleSceneHeight(hasBooks: Bool) -> CGFloat {
        if verticalSizeClass == .compact { return hasBooks ? 94 : 72 }
        if !hasBooks { return 96 }
        return min(max(viewportWidth * 0.36, 118), dynamicTypeSize.isAccessibilitySize ? 132 : 150)
    }

    private func blackHoleShelfHeader(orbitBooks: [BlackHoleShelfBook], focused: BlackHoleShelfBook?, sceneHeight: CGFloat) -> some View {
        let resumeBook = showsBlackHoleBackdrop ? focused : filteredBooks.max(by: { $0.updatedAt < $1.updatedAt }).map(BlackHoleShelfBook.online)
        return VStack(spacing: 0) {
            if showsBlackHoleBackdrop {
                BlackHoleOrbitPicker(books: orbitBooks, selectedID: focused?.id, height: sceneHeight) { id in
                    guard !BookshelfSwipeGate.isDrawerDragging, !BookshelfSwipeGate.shouldSuppressTap() else { return }
                    selectedStarBookID = id
                }
            }
            if !isEditing, let book = resumeBook {
                let kind = if case .online(let item) = book {
                    ReaderDestinationKind(sourceType: resolvedSourceType(for: item))
                } else {
                    ReaderDestinationKind.text
                }
                let card = BlackHoleReadingCard(book: book, kind: kind)
                Button {
                    guard !BookshelfSwipeGate.isDrawerDragging,
                          !BookshelfSwipeGate.shouldSuppressTap() else { return }
                    switch book {
                    case .online(let item): openReader(item)
                    case .local(let item): requestedLocalBookID = item.id
                    }
                } label: { card }
                .buttonStyle(AppPressableButtonStyle())
                .accessibilityIdentifier("bookshelf.continue")
                .accessibilityLabel("\(card.actionTitle)，\(book.title)，\(book.subtitle)")
                .padding(.horizontal, 20)
                .padding(.top, showsBlackHoleBackdrop ? 0 : 8)
                .padding(.bottom, 14)
            }
            HStack(spacing: 12) {
                Text(selectedShelf == .primary ? String(localized: "我的书架") : dengxiaShelfTitle)
                    .appFont(size: 17, weight: .semibold).lineLimit(1)
                    .foregroundStyle(InkPaper.ink)
                    .accessibilityAddTraits(.isHeader)
                Text("\(filteredBooks.count + filteredLocalBooks.count)")
                    .appFont(size: 12).foregroundStyle(InkPaper.inkSecondary)
                Spacer(minLength: 0)
                Menu {
                    ForEach(BookshelfSortMode.allCases) { mode in
                        Button {
                            bookshelfSortTypeRaw = mode.rawValue
                        } label: {
                            if mode == sortMode { Label(mode.title, systemImage: "checkmark") }
                            else { Text(mode.title) }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(sortMode.title).appFont(size: 11)
                        Image(systemName: "chevron.down").font(.system(size: 8))
                    }.foregroundStyle(InkPaper.inkSecondary).frame(minHeight: 44)
                }
                .accessibilityIdentifier("bookshelf.sort")
                shelfSelectionButton
                shelfDisplayButton
            }
            .padding(.leading, 20).padding(.trailing, 10)
            Rectangle().fill(InkPaper.hairline).frame(height: 0.5).padding(.horizontal, 20)
        }
    }

    @ViewBuilder private var shelfSelectionButton: some View {
        if !isEditing, !filteredBooks.isEmpty || !filteredLocalBooks.isEmpty {
            AppTopBarIconButton(
                systemImage: "checkmark.circle",
                accessibilityLabel: String(localized: "多选书籍"),
                accessibilityIdentifier: "bookshelf.selection.start",
                tint: InkPaper.inkSecondary,
                iconSize: 15
            ) {
                isEditing = true
            }
        }
    }

    @ViewBuilder private var shelfDisplayButton: some View {
        if let onToggleDisplayMode {
            AppTopBarIconButton(
                systemImage: displayMode == .cover ? "list.bullet" : "square.grid.2x2",
                accessibilityLabel: displayMode == .cover ? String(localized: "切换为列表") : String(localized: "切换为书封"),
                accessibilityIdentifier: "bookshelf.display.toggle",
                tint: InkPaper.inkSecondary,
                iconSize: 15,
                action: onToggleDisplayMode
            )
        }
    }

    /// 灯下书架页头：最近一本书的封面铺满做「继续阅读」大卡，下面是书架名 + 本数 + 切换。
    private var dengxiaShelfHeader: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !isEditing, let item = filteredBooks.first {
                Button { openReader(item) } label: {
                    DengxiaHeroCard(
                        sourceID: item.sourceID, coverURL: item.coverURL, localPath: item.localCoverPath,
                        title: item.title, author: item.author,
                        kicker: Self.dengxiaKicker(item, isShelfScoped: selectedShelf != .primary),
                        subtitle: item.chapterTitle.isEmpty ? item.progressText : item.chapterTitle,
                        progress: Self.dengxiaProgress(item),
                        buttonTitle: isAudioBook(item) ? String(localized: "接着听") : String(localized: "接着读")
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(AppPressableButtonStyle())
                .accessibilityIdentifier("bookshelf.continue")
                .accessibilityLabel("接着读，\(item.title)，\(item.chapterTitle)")
                .padding(.top, 4)
            }
            HStack(spacing: 4) {
                DengxiaHeading(
                    title: dengxiaShelfTitle,
                    count: String(localized: "\(filteredBooks.count + filteredLocalBooks.count) 本")
                )
                Spacer(minLength: 8)
                Menu {
                    if let onNewShelf {
                        Button { onNewShelf() } label: { Label("新建书架", systemImage: "plus.rectangle.on.folder") }
                    }
                    if let onImportLocalBooks {
                        Button { onImportLocalBooks() } label: { Label("导入本地书籍…", systemImage: "book") }
                    }
                    if let onImportSources {
                        Button { onImportSources() } label: { Label("导入书源…", systemImage: "link") }
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 15, weight: .regular))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(InkPaper.surface.opacity(0.6)))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("新建书架或导入")
                .accessibilityIdentifier("root.siteManager.button")
                if let onManageShelf {
                    Menu {
                        Button { onManageShelf() } label: { Label("管理当前书架", systemImage: "slider.horizontal.3") }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 15, weight: .regular))
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(InkPaper.surface.opacity(0.6)))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("管理当前书架")
                    .accessibilityIdentifier("bookshelf.shelf.menu")
                }
                if !isEditing, !filteredBooks.isEmpty || !filteredLocalBooks.isEmpty {
                    Button { isEditing = true } label: {
                        Image(systemName: "checkmark.circle")
                            .font(.system(size: 15))
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(InkPaper.surface.opacity(0.6)))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AppPressableButtonStyle())
                    .accessibilityLabel("多选书籍")
                    .accessibilityIdentifier("bookshelf.selection.start")
                }
                if let onToggleDisplayMode {
                    Button(action: onToggleDisplayMode) {
                        Image(systemName: displayMode == .cover ? "list.bullet" : "square.grid.2x2")
                            .font(.system(size: 14, weight: .regular))
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(InkPaper.surface.opacity(0.6)))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AppPressableButtonStyle())
                    .accessibilityLabel(displayMode == .cover ? String(localized: "切换为列表") : String(localized: "切换为书封"))
                    .accessibilityIdentifier("bookshelf.display.toggle")
                }
            }
            .foregroundStyle(InkPaper.ink)
            .padding(.leading, 24)
            .padding(.trailing, 14)
            .padding(.top, 6)
            .padding(.bottom, 4)
        }
    }

    /// 大卡小标题：「继续阅读 · 2 小时前」。
    static func dengxiaKicker(_ item: BookshelfItemViewData, isShelfScoped: Bool = false) -> String {
        let lead = isShelfScoped ? String(localized: "本架最近阅读") : String(localized: "继续阅读")
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = .autoupdatingCurrent
        formatter.unitsStyle = .full
        let interval = item.updatedAt.timeIntervalSinceNow
        guard interval < -60 else { return String(localized: "\(lead) · 刚刚") }
        return String(localized: "\(lead) · \(formatter.localizedString(fromTimeInterval: interval))")
    }

    /// 阅读进度：当前章序 / 已知章数；不知道章数时不画进度线。
    static func dengxiaProgress(_ item: BookshelfItemViewData) -> Double? {
        if let fraction = item.comicReadFraction { return fraction }
        guard let total = item.cachedChapterCount, total > 0, item.chapterIndex >= 0 else { return nil }
        return min(Double(item.chapterIndex + 1) / Double(total), 1)
    }

    private var dengxiaShelfTitle: String {
        switch selectedShelf {
        case .primary: return String(localized: "默认书架")
        case .custom(let id): return customGroups.first { $0.id == id }?.name ?? String(localized: "藏书")
        }
    }

    private func activeCustomShelfBanner(groupName: String, count: Int) -> some View {
        let isInk = AppSkinLayout.active.homeHeader.isInk
        return HStack(spacing: 8) {
            Image(systemName: "folder")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isInk ? InkPaper.accent : AppPalette.navigationTint)
            Text(groupName)
                .appFont(size: 14, weight: .semibold)
                .foregroundStyle(InkPaper.primaryStyle)
                .lineLimit(1)
            Text("(\(count)本)")
                .appFont(size: 13)
                .foregroundStyle(InkPaper.secondaryStyle)
            Spacer(minLength: 8)
            if let onShowPrimaryShelf {
                Button(String(localized: "默认书架"), action: onShowPrimaryShelf)
                    .appFont(size: 13, weight: .medium)
                    .foregroundStyle(isInk ? InkPaper.accent : AppPalette.navigationTint)
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, AppSpacing.standard)
        .padding(.vertical, 9)
        .background(isInk ? InkPaper.fill : Color(.secondarySystemGroupedBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bookshelf.activeGroup.banner")
    }

    /// 列表模式：手机上单列；iPad 等宽屏按最小列宽自动分成多列，行样式不变，
    /// 避免一行拉满 800pt 只在左边放一本书。
    @ViewBuilder
    private func listView(focused: BlackHoleShelfBook.ID?) -> some View {
        if ShelfListAppearanceKind.active.usesInkLayout {
            LazyVGrid(columns: listColumns, alignment: .leading, spacing: 0) {
                ForEach(Array(browseBooks.enumerated()), id: \.element.id) { index, item in
                    listItem(item, focused: focused == .online(item.bookID))
                        .inkStaggeredAppear(index: index, enabled: AppSkinBehavior.active.staggeredShelfAppear && !hasRevealedRows)
                }
            }
            .background(ShelfListAppearanceKind.active.hasTransparentBackground ? Color.clear : InkPaper.canvas)
            .padding(.top, AppSpacing.xSmall)
            .padding(.bottom, AppSpacing.large)
            .onAppear {
                // 只有第一次进入书架播放浮入；之后切书架、回到首页都直接显示。
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    hasRevealedRows = true
                }
            }
        } else {
            LazyVGrid(columns: listColumns, alignment: .leading, spacing: 0) {
                ForEach(browseBooks) { item in
                    listItem(item, focused: focused == .online(item.bookID))
                }
            }
            .background(Color(.systemBackground))
            .padding(.top, AppSpacing.xSmall)
            .padding(.bottom, AppSpacing.large)
        }
    }

    private func coverView(focused: BlackHoleShelfBook.ID?) -> some View {
        let fullColor = ShelfCoverAppearanceKind.active.usesFullColorCoverGrid
        return BookshelfCoverGrid(viewportWidth: viewportWidth) { preset in
            if fullColor {
                ForEach(browseBooks) { item in
                    dengxiaCoverItem(item, preset: preset, focused: focused == .online(item.bookID))
                }
            } else {
                ForEach(Array(browseBooks.enumerated()), id: \.element.id) { index, item in
                    coverItem(item)
                        .inkStaggeredAppear(index: index, enabled: AppSkinBehavior.active.staggeredShelfAppear && !hasRevealedRows)
                }
            }
        }
        .padding(.bottom, AppSpacing.extraLarge)
        .onAppear {
            // 和列表一样只在第一次出现时浮入；懒加载的格子滚回来不再重播。
            guard !fullColor, AppSkinBehavior.active.staggeredShelfAppear, !hasRevealedRows else { return }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                hasRevealedRows = true
            }
        }
    }

    private func dengxiaCoverItem(_ item: BookshelfItemViewData, preset: AppBookCoverPreset, focused: Bool) -> some View {
        let appearance = ShelfCoverAppearanceKind.active
        let card = VStack(alignment: .leading, spacing: 7) {
            Group {
                if appearance.usesDengxiaCover {
                    DengxiaCover(sourceID: item.sourceID, coverURL: item.coverURL, localPath: item.localCoverPath,
                                 title: item.title, author: item.author, width: preset.width, height: preset.height)
                } else {
                    AppBookCoverView(sourceID: item.sourceID, coverURL: item.coverURL,
                                     localPath: item.localCoverPath, title: item.title, sourceType: item.sourceType,
                                     preset: preset)
                        .overlay {
                            if appearance.usesFocusRingCovers {
                                BlackHoleFocusRing(visible: focused && transitioningBookID != item.bookID, cornerRadius: 9)
                            }
                        }
                }
            }
                .bookCoverAnchor(item.bookID)
                .overlay(alignment: .bottomTrailing) {
                    if isAudioBook(item) {
                        AppBookCoverView.audioPlayBadge(diameter: 26)
                            .padding(6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if shouldShowUpdate(item), item.bookID != transitioningBookID, !isEditing {
                        Text(item.unreadChapterCount.map { $0 > 99 ? "99+" : String(localized: "\($0) 章") } ?? String(localized: "新"))
                            .appFont(size: 10, weight: .medium)
                            .foregroundStyle(ShelfCoverAppearanceKind.active.updateBadgeTextColor)
                            .padding(.horizontal, 6)
                            .frame(height: 18)
                            .background(Capsule().fill(InkPaper.accent))
                            .padding(6)
                            .accessibilityLabel("有更新")
                    }
                }
            Text(item.title)
                .appFont(size: 14, weight: .medium)
                .foregroundStyle(InkPaper.ink)
                .lineLimit(1)
            Text(ShelfCoverAppearanceKind.active.showsPlainProgressText ? item.progressText
                 : Self.dengxiaProgress(item).map { $0 >= 1 ? String(localized: "已读完") : String(localized: "读到 \(Int(($0 * 100).rounded()))%") } ?? item.progressText)
                .appFont(size: 11)
                .foregroundStyle(InkPaper.inkSecondary)
                .lineLimit(1)
        }
        .frame(width: preset.width, alignment: .leading)
        return Group {
            if isEditing {
                selectionCell(for: item) { card }
            } else {
                Button {
                    guard !BookshelfSwipeGate.isDrawerDragging,
                          !BookshelfSwipeGate.shouldSuppressTap() else { return }
                    handleBookTap(item)
                } label: { card }
                .buttonStyle(AppPressableButtonStyle())
                    .accessibilityAddTraits(focused ? .isSelected : [])
                .accessibilityIdentifier("bookshelf.item.\(item.title)")
                .contextMenu { bookshelfContextMenu(for: item) }
                .accessibilityHint("轻点继续阅读，长按编辑书籍、查看详情、换源或删除")
            }
        }
    }

    private var listColumns: [GridItem] {
        // 最宽的 iPhone（440pt）也放不下两列 360pt，所以只有宽屏会分列。
        [GridItem(.adaptive(minimum: 360), spacing: 0, alignment: .top)]
    }

    private var sortMode: BookshelfSortMode {
        BookshelfSortMode.fromPersistedValue(bookshelfSortTypeRaw)
    }

    @ViewBuilder
    private func listItem(_ item: BookshelfItemViewData, focused: Bool) -> some View {
        Group {
            if isEditing {
                selectionCell(for: item) { bookshelfRow(item) }
            } else {
                BookshelfSwipeRow(
                    id: item.bookID,
                    isPinned: pinnedBookIDs.contains(item.bookID),
                    revealedID: $revealedSwipeID,
                    onPin: { togglePin(item) },
                    onDelete: { onDelete(item) },
                    onTap: { openReader(item) },
                    onTapCover: tapCoverOpensDetail ? { openBookDetail(item) } : nil
                ) { coverAction in
                    bookshelfRow(item, focused: focused, coverAction: coverAction)
                        .contextMenu {
                            bookshelfContextMenu(for: item)
                        }
                        .accessibilityElement(children: coverAction == nil ? .combine : .contain)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAddTraits(focused ? .isSelected : [])
                        .accessibilityHint("轻点继续阅读，左滑置顶或删除，长按编辑书籍、查看详情、换源")
                        .accessibilityIdentifier("bookshelf.item.\(item.title)")
                }
            }

        }
    }

    @ViewBuilder
    private func coverItem(_ item: BookshelfItemViewData) -> some View {
        Group {
            if isEditing {
                selectionCell(for: item) { coverCard(item) }
            } else {
                Button {
                    guard !BookshelfSwipeGate.isDrawerDragging,
                          !BookshelfSwipeGate.shouldSuppressTap() else { return }
                    handleBookTap(item)
                } label: {
                    coverCard(item)
                }
                .buttonStyle(AppPressableButtonStyle())
                .accessibilityIdentifier("bookshelf.item.\(item.title)")
                .contextMenu {
                    bookshelfContextMenu(for: item)
                }
                .accessibilityHint("轻点继续阅读，长按编辑书籍、查看详情、换源或删除")
            }

        }
    }

    private func selectionCell<Label: View>(for item: BookshelfItemViewData, @ViewBuilder label: @escaping () -> Label) -> some View {
        BookshelfSelectionButton(
            title: item.title,
            identifier: "bookshelf.item.\(item.title)",
            isSelected: selectedOnlineBookIDs.contains(item.bookID),
            isCover: displayMode == .cover,
            action: { Self.toggleSelection(item.bookID, in: &selectedOnlineBookIDs) },
            label: label
        )
        .disabled(isApplyingBookSelection)
    }

    /// 封面放大并翻开，铺满屏幕时无动画推入阅读页；不能播放时按原来的方式推入。
    /// 临时行期间先记下操作，补全后再执行；平时直接执行。
    private func whenEnriched(_ item: BookshelfItemViewData, _ kind: DeferredShelfAction.Kind, perform: () -> Void) {
        if viewModel.isShowingProvisionalBooks {
            deferredAction = DeferredShelfAction(bookID: item.bookID, kind: kind)
        } else {
            perform()
        }
    }

    /// 第一次读书架（在线书架与本地书架）完成前，还不能断定书架是空的。
    private var isAwaitingFirstLoad: Bool {
        !viewModel.hasLoadedOnce || !localLibrary.hasLoadedOnce
    }

    private func handleBookTap(_ item: BookshelfItemViewData) {
        if tapCoverOpensDetail {
            openBookDetail(item)
        } else {
            openReader(item)
        }
    }

    private func openBookDetail(_ item: BookshelfItemViewData) {
        whenEnriched(item, .detail) { pendingRoute = .detail(item) }
    }

    private func openReader(_ item: BookshelfItemViewData) {
        guard readingItem == nil, transitioningBookID == nil,
              !BookOpenAnimator.shared.isAnimating else { return }
        if showsBlackHoleBackdrop { selectedStarBookID = .online(item.bookID) }
        if viewModel.isShowingProvisionalBooks {
            deferredAction = DeferredShelfAction(bookID: item.bookID, kind: .open)
            return
        }
        // 书架行只带目录摘要：没预载完整目录的书先从缓存读一份（一次解码），开书时目录完整、离线也能翻章。
        // 目录长的书还要在后台建好目录快照，不让阅读器在主线程上建。
        if viewModel.needsPreparationBeforeOpening(item) {
            transitioningBookID = item.bookID
            Task { @MainActor in
                let ready = await viewModel.itemReadyForOpening(item)
                transitioningBookID = nil
                presentReader(ready)
            }
            return
        }
        presentReader(item)
    }

    private func presentReader(_ item: BookshelfItemViewData) {
        guard readingItem == nil, !BookOpenAnimator.shared.isAnimating else { return }
        if opensOutsideNavigation?(item) == true { return }
        guard BookOpenAnimator.shared.canAnimate else {
            readingItem = item
            return
        }
        // 先藏更新点，下一轮 runloop 界面重绘后再截封面。
        transitioningBookID = item.bookID
        DispatchQueue.main.async {
            let animated = BookOpenAnimator.shared.open(bookID: item.bookID) {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) { readingItem = item }
            }
            if !animated {
                transitioningBookID = nil
                readingItem = item
            }
        }
    }

    /// 阅读页的返回键/上滑退出：合上封面再缩回书架。返回 false 时阅读页自己 dismiss。
    private func closeReader(_ item: BookshelfItemViewData) -> Bool {
        guard readingItem?.bookID == item.bookID else { return false }
        return BookOpenAnimator.shared.close(bookID: item.bookID, pop: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { readingItem = nil }
        }, onFinish: {
            transitioningBookID = nil
        })
    }

    @ViewBuilder
    private func readerDestination(for item: BookshelfItemViewData) -> some View {
        readerFactory(item, { readerSourceSwitchItem = item })
            .compatibleNavigationDestination(item: $readerSourceSwitchItem) { switching in
                detailFactory(switching, true, { prepared in finishReaderSourceSwitch(prepared) })
            }
    }

    /// 换源成功：退掉详情页回到阅读器，并把阅读器换成新源那本（bookID 变了，阅读器按新 context 重建）。
    /// 新书还没出现在书架列表里时保持原阅读器，用户仍可从书架打开新源。
    private func finishReaderSourceSwitch(_ prepared: PreparedSourceSwitch) {
        readerSourceSwitchItem = nil
        Task { @MainActor in
            await viewModel.load()
            if let switched = viewModel.books.first(where: { $0.bookID == prepared.targetBookID }) {
                readingItem = switched
            }
        }
    }

    @ViewBuilder
    private func bookshelfContextMenu(for item: BookshelfItemViewData) -> some View {
        Button {
            selectedOnlineBookIDs = [item.bookID]
            isEditing = true
        } label: {
            Label("多选书籍", systemImage: "checkmark.circle")
        }
        .accessibilityIdentifier("bookshelf.selection.context")
        if let onToggleDisplayMode {
            Button(action: onToggleDisplayMode) {
                if displayMode == .cover {
                    Label("切换为列表", systemImage: "list.bullet")
                } else {
                    Label("切换为书封", systemImage: "square.grid.2x2")
                }
            }
            .accessibilityIdentifier("bookshelf.display.context")
        }
        Button { whenEnriched(item, .edit) { editingBook = item } } label: { Label("编辑书籍", systemImage: "pencil") }
            .accessibilityIdentifier("bookshelf.edit.\(item.bookID)")
        Button { whenEnriched(item, .coverPicker) { coverPickerBook = item } } label: {
            Label("从其他源获取封面", systemImage: "photo.on.rectangle.angled")
        }
        .accessibilityIdentifier("bookshelf.fetchCover.\(item.bookID)")
        BookshelfMoveGroupMenu(
            bookID: item.bookID,
            currentGroupID: item.groupID,
            customGroups: customGroups,
            onSelectGroup: { groupID in move(item, to: groupID) },
            onCreateAndMove: onCreateGroupAndMoveOnline.map { handler in { handler(item.bookID) } }
        )
        .disabled(viewModel.isShowingProvisionalBooks)
        Button { togglePin(item) } label: {
            pinnedBookIDs.contains(item.bookID)
                ? Label("取消置顶", systemImage: "pin.slash")
                : Label("置顶", systemImage: "pin")
        }
        if item.asSearchBookItem() != nil {
            Button {
                whenEnriched(item, .detail) { pendingRoute = .detail(item) }
            } label: {
                Label("书籍详情", systemImage: "info.circle")
            }
            Button {
                whenEnriched(item, .sourceSwitch) { pendingRoute = .sourceSwitch(item) }
            } label: {
                Label("换源", systemImage: "arrow.left.arrow.right")
            }
        }
        Button(role: .destructive) {
            onDelete(item)
        } label: {
            Label("删除", systemImage: "trash")
        }
    }

    private func move(_ item: BookshelfItemViewData, to groupID: String?) {
        Task {
            do {
                try await viewModel.move(bookID: item.bookID, toGroupID: groupID)
                onToast?(String(localized: "已移动书籍分组"))
            } catch {
                onToast?(String(localized: "移动失败：\(error.localizedDescription)"))
            }
        }
    }

    @ViewBuilder
    private var bookshelfEmptyState: some View {
        if let errorMessage = viewModel.errorMessage, !errorMessage.isEmpty {
            AppPageStateView(
                kind: .error,
                title: String(localized: "书架加载失败"),
                message: errorMessage,
                systemImage: "exclamationmark.triangle"
            )
            .padding(.top, 24)
        } else {
            AppPageStateView(
                kind: .empty,
                title: emptyStateTitle,
                message: emptyStateMessage,
                systemImage: emptyStateSymbol,
                actionTitle: emptyStateActionTitle,
                action: emptyStateAction
            )
            .padding(.top, 24)
        }
    }

    private var emptyStateActionTitle: String? {
        if selectedShelf != .primary, onShowPrimaryShelf != nil {
            return String(localized: "查看默认书架")
        }
        if onOpenDiscover != nil {
            return String(localized: "去发现")
        }
        return nil
    }

    private var emptyStateAction: (() -> Void)? {
        if selectedShelf != .primary, let onShowPrimaryShelf {
            return onShowPrimaryShelf
        }
        return onOpenDiscover
    }

    private var emptyStateSymbol: String {
        switch selectedShelf {
        case .primary:
            return "books.vertical"
        case .custom:
            return "folder"
        }
    }

    private var emptyStateTitle: String {
        switch selectedShelf {
        case .primary:
            return String(localized: "书架还是空的")
        case .custom:
            return String(localized: "分组里还没有书")
        }
    }

    private var emptyStateMessage: String {
        switch selectedShelf {
        case .primary:
            return String(localized: "去发现页找一本开始读，读过的书会出现在这里。")
        case .custom:
            return String(localized: "在默认书架长按书籍，选择「移动到分组」。")
        }
    }

    private func coverCard(_ item: BookshelfItemViewData) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AppBookCoverView(
                sourceID: item.sourceID,
                coverURL: item.coverURL,
                localPath: item.localCoverPath,
                title: item.title,
                sourceType: resolvedSourceType(for: item),
                preset: .shelfGrid
            )
            .bookCoverAnchor(item.bookID)
            .overlay(alignment: .topTrailing) {
                if shouldShowUpdate(item), item.bookID != transitioningBookID {
                    if ShelfCoverAppearanceKind.active.usesInkUpdateDot {
                        inkUpdateDot
                            .offset(x: 3, y: -3)
                    } else {
                        updateDot
                            .offset(x: 3, y: -3)
                    }
                }
            }
            Text(item.title)
                .modifier(ShelfCoverTitleFont())
                .foregroundStyle(InkPaper.primaryStyle)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
            Text(item.progressText)
                .appFont(size: 11)
                .foregroundStyle(InkPaper.secondaryStyle)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func bookshelfRow(
        _ item: BookshelfItemViewData, focused: Bool = false, coverAction: (() -> Void)? = nil
    ) -> some View {
        if ShelfListAppearanceKind.active.usesInkLayout {
            inkBookshelfRow(item, focused: focused, coverAction: coverAction)
        } else {
            classicBookshelfRow(item, coverAction: coverAction)
        }
    }

    @ViewBuilder
    private func listCover<Cover: View>(
        for item: BookshelfItemViewData, action: (() -> Void)?, @ViewBuilder cover: () -> Cover
    ) -> some View {
        if let action {
            Button(action: action, label: cover)
                .buttonStyle(.plain)
                .accessibilityLabel("查看《\(item.title)》详情")
                .accessibilityIdentifier("bookshelf.cover.detail.\(item.title)")
        } else {
            cover()
        }
    }

    /// 新版书架行沿用经典的尺寸和字号，使用当前皮肤的墨色与未读标签。
    private func inkBookshelfRow(_ item: BookshelfItemViewData, focused: Bool, coverAction: (() -> Void)?) -> some View {
        HStack(alignment: .top, spacing: BookshelfRowMetrics.coverTextSpacing) {
            listCover(for: item, action: coverAction) {
                AppBookCoverView(
                    sourceID: item.sourceID,
                    coverURL: item.coverURL,
                    localPath: item.localCoverPath,
                    title: item.title,
                    sourceType: resolvedSourceType(for: item),
                    preset: .shelfRow
                )
                .bookCoverAnchor(item.bookID)
                .overlay {
                    if ShelfCoverAppearanceKind.active.usesFocusRingCovers {
                        BlackHoleFocusRing(visible: focused && transitioningBookID != item.bookID, cornerRadius: 6)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if shouldShowUpdate(item), item.bookID != transitioningBookID {
                        inkUpdateDot
                            .offset(x: 3, y: -3)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                Text(item.title)
                    .modifier(ShelfRowTitleFont())
                    .foregroundStyle(InkPaper.ink)
                    .lineLimit(1)
                    .padding(.top, 3)
                Spacer(minLength: 6)
                Text(item.progressText)
                    .appFont(size: 15)
                    .foregroundStyle(InkPaper.inkSecondary)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    Text("新")
                        .appFont(size: 15, weight: .medium)
                        .foregroundStyle(shouldShowUpdate(item) ? InkPaper.accent : InkPaper.inkTertiary)
                    Text(latestChapterTitle(item))
                        .appFont(size: 15)
                        .foregroundStyle(InkPaper.inkSecondary)
                        .accessibilityIdentifier("bookshelf.latest.\(item.title)")
                }
                .lineLimit(1)
                .padding(.top, 3)
            }
            .frame(height: BookshelfRowMetrics.coverHeight, alignment: .topLeading)

            Spacer(minLength: 0)

            if item.isUpdatePaused {
                inkTag(String(localized: "停更"), tint: InkPaper.inkSecondary, fill: InkPaper.fill)
                    .padding(.top, 3)
            } else if let unread = item.unreadChapterCount, unread > 0 {
                inkTag(String(localized: "\(unread)章未读"), tint: InkPaper.accent, fill: InkPaper.accentSoft)
                    .padding(.top, 3)
            }
        }
        .padding(.horizontal, BookshelfRowMetrics.horizontalInset)
        .padding(.vertical, BookshelfRowMetrics.verticalInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: coverAction == nil ? .combine : .contain)
        .accessibilityValue(shouldShowUpdate(item) ? String(localized: "有更新") : "")
    }

    private func inkTag(_ text: String, tint: Color, fill: Color) -> some View {
        let plain = ShelfListAppearanceKind.active.usesPlainTags
        // 灯下：只留文字，不铺胶囊底。
        return Text(text)
            .appFont(size: plain ? 12 : 11.5, weight: plain ? .regular : .semibold)
            .foregroundStyle(tint)
            .padding(.horizontal, plain ? 0 : 7)
            .padding(.vertical, 2.5)
            .background(Capsule(style: .continuous).fill(plain ? .clear : fill))
    }

    /// 新版更新点：朱砂实心点 + 纸色描边 + 一圈柔光。
    private var inkUpdateDot: some View {
        Circle()
            .fill(InkPaper.accent)
            .frame(width: 10, height: 10)
            .overlay(Circle().stroke(InkPaper.canvas, lineWidth: 2))
            .shadow(color: InkPaper.accent.opacity(0.45), radius: 3, x: 0, y: 1)
    }

    /// 香色书架行：60×84 封面、标题 18pt、两行 15pt 灰字贴封面底边，行距 108pt、无分隔线。
    private func classicBookshelfRow(_ item: BookshelfItemViewData, coverAction: (() -> Void)?) -> some View {
        HStack(alignment: .top, spacing: BookshelfRowMetrics.coverTextSpacing) {
            listCover(for: item, action: coverAction) {
                AppBookCoverView(
                    sourceID: item.sourceID,
                    coverURL: item.coverURL,
                    localPath: item.localCoverPath,
                    title: item.title,
                    sourceType: resolvedSourceType(for: item),
                    preset: .shelfRow
                )
                .bookCoverAnchor(item.bookID)
                .overlay(alignment: .topTrailing) {
                    if shouldShowUpdate(item), item.bookID != transitioningBookID {
                        updateDot
                            .offset(x: 3, y: -3)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 0) {
                Text(item.title)
                    .appFont(size: 18)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .padding(.top, 3)
                Spacer(minLength: 6)
                Text(item.progressText)
                    .appFont(size: 15)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("新•\(latestChapterTitle(item))")
                    .appFont(size: 15)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.top, 3)
                    .accessibilityIdentifier("bookshelf.latest.\(item.title)")
            }
            .frame(height: BookshelfRowMetrics.coverHeight, alignment: .topLeading)

            Spacer(minLength: 0)

            if item.isUpdatePaused {
                Text("停更")
                    .appFont(size: 12)
                    .foregroundStyle(.secondary)
                    .padding(.top, 5)
            } else if let unread = item.unreadChapterCount, unread > 0 {
                Text("\(unread)章未读")
                    .appFont(size: 12)
                    .foregroundStyle(.secondary)
                    .padding(.top, 5)
            }
        }
        .padding(.horizontal, BookshelfRowMetrics.horizontalInset)
        .padding(.vertical, BookshelfRowMetrics.verticalInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: coverAction == nil ? .combine : .contain)
        .accessibilityValue(shouldShowUpdate(item) ? String(localized: "有更新") : "")
    }

    private var updateDot: some View {
        Circle()
            .fill(XiangseStyle.readerAccent)
            .frame(width: 10, height: 10)
            .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 1.5))
    }

    /// 有未读章节才显示小红点。以前按"updatedAt 距今不到 48 小时"判断，那其实是最近读过，
    /// 不是有更新。
    private func shouldShowUpdate(_ item: BookshelfItemViewData) -> Bool {
        showsUpdateBadge && !item.isUpdatePaused && (item.unreadChapterCount ?? 0) > 0
    }

    private func resolvedSourceType(for item: BookshelfItemViewData) -> String? {
        BookRuntimeKindStore.shared.sourceType(sourceID: item.sourceID, urls: [item.detailURL]) ?? item.sourceType
    }

    private func isAudioBook(_ item: BookshelfItemViewData) -> Bool {
        ReaderDestinationKind(sourceType: resolvedSourceType(for: item)) == .audio
    }

    /// 只展示真实目录摘要中的最新章节。阅读进度是独立数据，不能在目录缺失时冒充最新章。
    private func latestChapterTitle(_ item: BookshelfItemViewData) -> String {
        let latest = (item.latestCachedChapterTitle ?? item.cachedChapters?.last?.title)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return latest.isEmpty ? "目录未加载" : latest
    }

    private func refreshBanner(_ progress: BookshelfRefreshProgress) -> some View {
        Text("正在检查更新 \(progress.completed)/\(progress.total)")
            .appFont(size: 13)
            .foregroundStyle(.secondary)
            .padding(.horizontal, AppSpacing.compact)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("bookshelf.refresh.progress")
    }
}

private enum BookshelfRowMetrics {
    static let coverWidth: CGFloat = 60
    static let coverHeight: CGFloat = 84
    static let coverCornerRadius: CGFloat = 4
    static let coverTextSpacing: CGFloat = 16
    static let horizontalInset: CGFloat = 16
    static let verticalInset: CGFloat = 12
}

/// 书架书封模式书名：灯下宋体，其它皮肤原样。
private struct ShelfCoverTitleFont: ViewModifier {
    func body(content: Content) -> some View {
        let appearance = ShelfCoverAppearanceKind.active
        if appearance.usesSerifTitle {
            content.dengxiaSerif(size: 14, bold: true)
        } else {
            content.appFont(size: 13, weight: appearance.titleWeight)
        }
    }
}

/// 书架列表模式书名。
private struct ShelfRowTitleFont: ViewModifier {
    func body(content: Content) -> some View {
        if ShelfListAppearanceKind.active.usesSerifTitle {
            content.dengxiaSerif(size: 18, bold: true)
        } else {
            content.appFont(size: 18)
        }
    }
}
