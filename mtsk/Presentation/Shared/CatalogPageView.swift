import SwiftUI

struct CatalogPageView: View {
    let bookTitle: String
    let chapters: [ChapterItem]
    let currentChapterID: String?
    let cachedChapterIDs: Set<String>
    let bookmarks: [BookmarkEntry]
    let showsBookmarks: Bool
    let isLoading: Bool
    let errorMessage: String?
    let continuationTitle: String?
    @Binding var isReversed: Bool
    @Binding var selectedSegment: Int
    @Binding var searchText: String
    let onClose: () -> Void
    let onSelectChapter: (ChapterItem) -> Void
    let onSelectBookmark: (BookmarkEntry) -> Void
    let onRefresh: (() -> Void)?
    let onSwitchSource: (() -> Void)?
    var catalogSnapshot: ChapterCatalogSnapshot? = nil
    var showsRefreshButton = false
    /// 强调色：主界面入口用 `XiangseStyle.accent`，阅读器内的目录沿用阅读器红。
    var accent: Color = ReadingChromeStyle.accent
    var conversionMode: Int = 0
    var annotations: [BookAnnotationEntry] = []
    var showsAnnotations: Bool = false
    var onSelectAnnotation: ((BookAnnotationEntry) -> Void)? = nil
    var onDeleteAnnotation: ((BookAnnotationEntry) -> Void)? = nil
    var onDeleteBookmark: ((BookmarkEntry) -> Void)? = nil
    var onEditBookmark: ((BookmarkEntry) -> Void)? = nil
    /// 划线导出 PR3：非空时在「笔记」分段顶部显示导出按钮；为 nil 时不显示（两种阅读器都已接入，
    /// 不存在"没有导出能力"的场景，这里仍留 nil 默认值方便未来别处复用这个组件时按需开启）。
    var onExportAnnotations: (() -> Void)? = nil
    /// 全屏目录允许从左边缘右滑返回，关闭目录但不改变阅读位置。
    var allowsEdgeSwipeBack = false
    /// 阅读器内目录允许从顶部下拉关闭。
    var allowsPullDownToClose = false
    /// 额外工具（本地 TXT 的「重新识别目录」）。
    var onExtraAction: (() -> Void)? = nil
    var extraActionSystemImage = "list.bullet.rectangle"
    var extraActionLabel = String(localized: "重新识别目录")

    private var showsCatalogList: Bool {
        selectedSegment == 0 || (selectedSegment == 1 && !showsBookmarks) || (selectedSegment == 2 && !showsAnnotations)
    }

    @State private var debouncedSearchText = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var edgeTargetIsTop = false
    /// 新版：「搜本书」展开搜索框。
    @State private var inkSearchMode = false
    /// 目录页出现的时刻，等到章节真正出现时记 `catalog.ready` 后清空（只记一次）。
    @State private var perfAppearedAt: TimeInterval?
    #if DEBUG
    @State private var debugCurrentRowFrame: CGRect?
    #endif
    @StateObject private var displayProjection = CatalogDisplayProjection()
    @StateObject private var scrollController = CatalogScrollController()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var edgeSwipeOffset: CGFloat = 0

    private var readingColor: Color { accent }

    var body: some View {
        let rows = displayRows
        let resolvedCurrentID = CatalogChapterIdentity.resolveCurrentChapterID(
            currentChapterID: currentChapterID,
            snapshot: catalogSnapshot,
            chapters: chapters
        )
        let currentIndex = resolvedCurrentChapterIndex(for: resolvedCurrentID)
        VStack(spacing: 0) {
            // 三套头部：经典 header、纸墨 inkHeader、灯下 dengxiaHeader。
            switch CatalogAppearanceKind.active {
            case .dengxia:
                dengxiaHeader
                if inkSearchMode {
                    searchField
                }
            case .ink:
                inkHeader
                if inkSearchMode {
                    searchField
                }
            case .classic:
                header
                searchField
            }
            content(rows: rows, currentIndex: currentIndex, resolvedCurrentID: resolvedCurrentID)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .bottom) {
                    if CatalogAppearanceKind.active.usesInkLayout, showsCatalogList,
                       !rows.isEmpty || (showsRefreshButton && onRefresh != nil) {
                        inkFloatingControls(hasChapters: !rows.isEmpty)
                    }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(pageBackground.ignoresSafeArea())
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onEnded { value in
                    guard allowsPullDownToClose,
                          value.startLocation.y < 96,
                          value.translation.height > 56,
                          abs(value.translation.height) > abs(value.translation.width) else { return }
                    onClose()
                }
        )
        #if DEBUG
        .preference(key: CatalogCurrentRowFrameKey.self, value: debugCurrentRowFrame)
        #endif
        .onAppear {
            let perfAppear = ProcessInfo.processInfo.systemUptime
            let perfCount = chapters.count
            perfAppearedAt = perfAppear
            PerfTrace.mark("catalog.open", "chapters=\(perfCount)")
            // 下一轮主线程循环时首帧大致已提交：大目录在这之间做的是整表布局。
            // 目录还在加载时这一帧是「加载中」，真正可用以 catalog.ready 为准。
            DispatchQueue.main.async {
                PerfTrace.mark("catalog.firstFrame", "ms=\(PerfTrace.elapsedMs(since: perfAppear)) chapters=\(perfCount)")
                if perfCount > 0 { markCatalogReadyIfNeeded(chapters: perfCount) }
            }
            if (!showsBookmarks && !showsAnnotations) || !showsCatalogList && selectedSegment != 1 && selectedSegment != 2 {
                selectedSegment = 0
            } else if selectedSegment == 1 && !showsBookmarks {
                selectedSegment = 0
            } else if selectedSegment == 2 && !showsAnnotations {
                selectedSegment = 0
            }
            debouncedSearchText = searchText
            inkSearchMode = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        .onDisappear {
            searchDebounceTask?.cancel()
            searchDebounceTask = nil
            perfAppearedAt = nil
        }
        .onChangeCompat(of: chapters.count) { count in
            // 目录异步加载完成：从目录页出现到章节真正显示出来。
            guard count > 0 else { return }
            DispatchQueue.main.async { markCatalogReadyIfNeeded(chapters: count) }
        }
        .onChangeCompat(of: searchText) { value in
            searchDebounceTask?.cancel()
            searchDebounceTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard !Task.isCancelled else { return }
                debouncedSearchText = value
            }
        }
        .offset(x: edgeSwipeOffset)
        .simultaneousGesture(edgeSwipeBackGesture)
    }

    private var edgeSwipeBackGesture: some Gesture {
        DragGesture(minimumDistance: 12, coordinateSpace: .local)
            .onChanged { value in
                guard allowsEdgeSwipeBack,
                      value.startLocation.x <= 28,
                      value.translation.width > 0,
                      abs(value.translation.width) > abs(value.translation.height) else { return }
                edgeSwipeOffset = min(value.translation.width, 260)
            }
            .onEnded { value in
                guard allowsEdgeSwipeBack, edgeSwipeOffset > 0 else { return }
                let shouldClose = CatalogEdgeSwipeBackPolicy.shouldDismiss(
                    translation: value.translation.width,
                    predictedEndTranslation: value.predictedEndTranslation.width
                )
                if shouldClose {
                    onClose()
                }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
                    edgeSwipeOffset = 0
                }
            }
    }

    // MARK: - Header
    // 一行：「‹ 返回」 | 目录/书签分段（没有书签的页面只显示标题「目录」） | 到顶部/到底部。
    // 倒序和换源保留，但收成右侧的小按钮，不再占掉整条栏。
    private var header: some View {
        AppTopBar(
            showsBottomDivider: true,
            leading: {
                AppBackButton(title: "返回", action: onClose)
                    .accessibilityIdentifier("chapter.list.back.button")
            },
            center: {
                if showsBookmarks || showsAnnotations {
                    Picker("", selection: $selectedSegment) {
                        Text("目录").tag(0)
                        if showsBookmarks {
                            Text("书签").tag(1)
                        }
                        if showsAnnotations {
                            Text("笔记").tag(2)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: showsBookmarks && showsAnnotations ? 220 : 160)
                } else {
                    Text("目录")
                        .accessibilityAddTraits(.isHeader)
                        .font(AppTypography.topBarTitle)
                        .foregroundStyle(Color.primary)
                }
            },
            trailing: {
                HStack(spacing: AppSpacing.xSmall) {
                    if let onExtraAction {
                        AppTopBarIconButton(
                            systemImage: extraActionSystemImage,
                            accessibilityLabel: extraActionLabel,
                            accessibilityIdentifier: "catalog.extra.button",
                            iconSize: 15,
                            action: onExtraAction
                        )
                    }
                    if showsRefreshButton, showsCatalogList, let onRefresh {
                        AppTopBarIconButton(
                            systemImage: "arrow.clockwise",
                            accessibilityLabel: String(localized: "刷新目录"),
                            accessibilityIdentifier: "catalog.refresh.button",
                            iconSize: 15,
                            action: onRefresh
                        )
                        .disabled(isLoading)
                    }
                    if let onSwitchSource {
                        headerTextButton("换源", identifier: "catalog.sourceSwitch.button", action: onSwitchSource)
                    }

                    Button {
                        isReversed.toggle()
                    } label: {
                        Image(systemName: "arrow.up.arrow.down")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(AppPalette.navigationTint)
                            .frame(minWidth: 36, minHeight: AppControlMetrics.minimumTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AppPressableButtonStyle())
                    .accessibilityLabel(isReversed ? "正序" : "倒序")
                    .accessibilityIdentifier("catalog.reverse.button")

                    headerTextButton(
                        edgeTargetIsTop ? "到顶部" : "到底部",
                        identifier: "catalog.scroll.toggle.button"
                    ) {
                        if edgeTargetIsTop {
                            scrollController.scrollToTop(animated: !reduceMotion)
                        } else {
                            scrollController.scrollToBottom(animated: !reduceMotion)
                        }
                    }
                }
            }
        )
    }

    private func headerTextButton(_ title: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(AppPressableButtonStyle())
            .appFont(size: 17, weight: .regular)
            .foregroundStyle(AppPalette.navigationTint)
            .frame(minWidth: 40, minHeight: AppControlMetrics.minimumTouchTarget)
            .contentShape(Rectangle())
            .accessibilityIdentifier(identifier)
    }

    // MARK: - Search Field
    private var searchField: some View {
        AppSearchBar(
            text: $searchText,
            placeholder: "搜索章节",
            style: .compact,
            clearAccessibilityLabel: "清除搜索"
        )
        .padding(.horizontal, AppSpacing.standard)
        .padding(.top, AppSpacing.small)
        .padding(.bottom, AppSpacing.small)
        .background(headerBackground)
    }

    // MARK: - Content
    @ViewBuilder
    private func content(
        rows: [ChapterCatalogSnapshot.Row],
        currentIndex: Int?,
        resolvedCurrentID: String?
    ) -> some View {
        if selectedSegment == 1, showsBookmarks {
            bookmarkContent
        } else if selectedSegment == 2, showsAnnotations {
            annotationContent
        } else if isLoading, chapters.isEmpty {
            loadingContent
        } else if let errorMessage, !errorMessage.isEmpty, chapters.isEmpty {
            errorContent(errorMessage)
        } else if rows.isEmpty {
            emptyContent
        } else {
            chapterContent(rows: rows, currentIndex: currentIndex, resolvedCurrentID: resolvedCurrentID)
        }
    }

    // MARK: - Chapter Content (UIKit 列表精确居中定位与惯性打断置顶/置底)
    private func chapterContent(
        rows: [ChapterCatalogSnapshot.Row],
        currentIndex: Int?,
        resolvedCurrentID: String?
    ) -> some View {
        let isInk = CatalogAppearanceKind.active.usesInkLayout
        let usesPaperRows = CatalogAppearanceKind.active.usesFlatPaper
        let hasVolumes = isInk && inkHasVolumes
        let isSearchActive = !debouncedSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let generationToken = displayProjection.generationToken(
            snapshot: catalogSnapshot,
            chapters: chapters,
            keyword: debouncedSearchText,
            reversed: isReversed,
            conversionMode: conversionMode
        )

        #if DEBUG
        return CatalogChapterTableView(
            rows: rows,
            chapters: chapters,
            snapshot: catalogSnapshot,
            generationKey: generationToken,
            resolvedCurrentChapterID: resolvedCurrentID,
            cachedChapterIDs: cachedChapterIDs,
            currentIndex: currentIndex,
            hasVolumes: hasVolumes,
            isInk: isInk,
            usesPaperRows: usesPaperRows,
            isReversed: isReversed,
            isSearchActive: isSearchActive,
            isVisible: showsCatalogList,
            isLoading: isLoading,
            conversionMode: conversionMode,
            accentColor: readingColor,
            controller: scrollController,
            onSelectChapter: onSelectChapter,
            onRefresh: onRefresh,
            onEdgeTargetChange: { goesToTop in
                edgeTargetIsTop = goesToTop
            },
            onCurrentRowFrameChange: { frame in
                if debugCurrentRowFrame != frame {
                    debugCurrentRowFrame = frame
                }
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(rowBackground)
        #else
        return CatalogChapterTableView(
            rows: rows,
            chapters: chapters,
            snapshot: catalogSnapshot,
            generationKey: generationToken,
            resolvedCurrentChapterID: resolvedCurrentID,
            cachedChapterIDs: cachedChapterIDs,
            currentIndex: currentIndex,
            hasVolumes: hasVolumes,
            isInk: isInk,
            usesPaperRows: usesPaperRows,
            isReversed: isReversed,
            isSearchActive: isSearchActive,
            isVisible: showsCatalogList,
            isLoading: isLoading,
            conversionMode: conversionMode,
            accentColor: readingColor,
            controller: scrollController,
            onSelectChapter: onSelectChapter,
            onRefresh: onRefresh,
            onEdgeTargetChange: { goesToTop in
                edgeTargetIsTop = goesToTop
            }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(rowBackground)
        #endif
    }

    // MARK: - Bookmarks Content
    @ViewBuilder
    private var bookmarkContent: some View {
        if bookmarks.isEmpty {
            AppPageStateView(
                kind: .empty,
                title: "暂无书签",
                systemImage: "bookmark"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(rowBackground)
        } else {
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 0) {
                    ForEach(bookmarks) { bookmark in
                        Button {
                            onSelectBookmark(bookmark)
                        } label: {
                            HStack(spacing: AppSpacing.compact) {
                                Image(systemName: "bookmark.fill")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(readingColor)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(bookmark.chapterTitle.isEmpty ? "未命名章节" : bookmark.chapterTitle)
                                        .appFont(size: 15, weight: .regular)
                                        .foregroundStyle(primaryText)
                                        .lineLimit(1)
                                    if !bookmark.quoteText.isEmpty {
                                        Text(bookmark.quoteText)
                                            .appFont(size: 12.5)
                                            .foregroundStyle(secondaryText)
                                            .lineLimit(2)
                                    }
                                    if let note = bookmark.trimmedNote {
                                        Text(note)
                                            .appFont(size: 13)
                                            .foregroundStyle(readingColor)
                                            .lineLimit(2)
                                    }
                                    if bookmark.quoteText.isEmpty && bookmark.trimmedNote == nil {
                                        Text("第 \(bookmark.pageIndex + 1) 页")
                                            .appFont(size: 12)
                                            .foregroundStyle(secondaryText)
                                    }
                                }
                                Spacer()
                            }
                            .padding(.horizontal, AppSpacing.standard)
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(AppRowHighlightButtonStyle())
                        .contextMenu {
                            if let onEditBookmark {
                                Button {
                                    onEditBookmark(bookmark)
                                } label: {
                                    Label("编辑书签备注", systemImage: "square.and.pencil")
                                }
                            }
                            if let onDeleteBookmark {
                                Button(role: .destructive) {
                                    onDeleteBookmark(bookmark)
                                } label: {
                                    Label("删除书签", systemImage: "trash")
                                }
                            }
                        }
                        Divider().padding(.leading, 43)
                    }
                }
                .appReadableWidth()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(rowBackground)
        }
    }

    // MARK: - Annotations Content
    @ViewBuilder
    private var annotationContent: some View {
        if annotations.isEmpty {
            AppPageStateView(
                kind: .empty,
                title: "暂无划线或笔记",
                systemImage: "highlighter"
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(rowBackground)
        } else {
            VStack(spacing: 0) {
                annotationExportBar
                Divider().opacity(0.6)
                ScrollView(showsIndicators: false) {
                    LazyVStack(spacing: 0) {
                        ForEach(annotations) { entry in
                            HStack(alignment: .top, spacing: AppSpacing.compact) {
                                Button {
                                    onSelectAnnotation?(entry)
                                } label: {
                                    HStack(alignment: .top, spacing: 10) {
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(entry.color.swiftUIColor)
                                            .frame(width: 3, height: 34)
                                            .padding(.top, 2)
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(entry.quoteText)
                                                .appFont(size: 14.5, weight: .regular)
                                                .foregroundStyle(primaryText)
                                                .lineLimit(3)
                                                .multilineTextAlignment(.leading)
                                            if let note = entry.trimmedNote {
                                                Text(note)
                                                    .appFont(size: 13)
                                                    .foregroundStyle(readingColor)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 5)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                    .background(
                                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                            .fill(entry.color.swiftUIColor.opacity(0.1))
                                                    )
                                                    .lineLimit(3)
                                                    .multilineTextAlignment(.leading)
                                            }
                                            HStack(spacing: 6) {
                                                Text(entry.chapterTitle.isEmpty ? "第 \(entry.chapterIndex + 1) 章" : entry.chapterTitle)
                                                    .lineLimit(1)
                                                Text("·")
                                                Text(entry.style.title)
                                            }
                                            .appFont(size: 11.5)
                                            .foregroundStyle(secondaryText)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(AppRowHighlightButtonStyle())

                                if let onDeleteAnnotation {
                                    Button(role: .destructive) {
                                        onDeleteAnnotation(entry)
                                    } label: {
                                        Image(systemName: "trash")
                                            .font(.system(size: 14))
                                            .foregroundStyle(secondaryText)
                                            .frame(width: 36, height: 36)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("删除笔记")
                                }
                            }
                            .padding(.horizontal, AppSpacing.standard)
                            .padding(.vertical, 10)
                            Divider().padding(.leading, AppSpacing.standard + 13)
                        }
                    }
                    .appReadableWidth()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(rowBackground)
        }
    }

    /// 划线导出 PR3：「笔记」分段顶部的固定操作条——条数统计 + 导出按钮。
    /// 内容区颜色统一走 InkPaper token，三套主题的 chrome header 都不用改。
    @ViewBuilder
    private var annotationExportBar: some View {
        HStack(spacing: 8) {
            Text("共 \(annotations.count) 条")
                .appFont(size: 12)
                .foregroundStyle(secondaryText)
            Spacer(minLength: 8)
            if let onExportAnnotations {
                Button(action: onExportAnnotations) {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 13, weight: .medium))
                        Text("导出")
                            .appFont(size: 13, weight: .medium)
                    }
                    .foregroundStyle(readingColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("catalog.annotations.export.button")
            }
        }
        .padding(.horizontal, AppSpacing.standard)
        .padding(.vertical, 6)
        .background(rowBackground)
    }


    // MARK: - Auxiliary States
    private var loadingContent: some View {
        AppPageStateView(
            kind: .loading,
            title: "正在加载目录…"
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(rowBackground)
    }

    private func errorContent(_ message: String) -> some View {
        AppPageStateView(
            kind: .error,
            title: message,
            systemImage: "exclamationmark.triangle"
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(rowBackground)
    }

    private var emptyContent: some View {
        AppPageStateView(
            kind: .empty,
            title: "暂无章节",
            systemImage: "list.bullet"
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(rowBackground)
    }

    // MARK: - Helpers & Auto-scroll (香色闺阁机制: readingCpIndex >= 11 自动居中定位)
    private var displayRows: [ChapterCatalogSnapshot.Row] {
        if let catalogSnapshot {
            return displayProjection.rows(in: catalogSnapshot, keyword: debouncedSearchText, reversed: isReversed, conversionMode: conversionMode)
        }
        // Local/comic catalogs need neither canonical URLs nor normalized URL
        // indexes. Keep their lightweight projection tied to retained storage.
        return displayProjection.legacyRows(in: chapters, keyword: debouncedSearchText, reversed: isReversed, conversionMode: conversionMode)
    }

    private func markCatalogReadyIfNeeded(chapters count: Int) {
        guard let start = perfAppearedAt else { return }
        perfAppearedAt = nil
        PerfTrace.mark("catalog.ready", "ms=\(PerfTrace.elapsedMs(since: start)) chapters=\(count)")
    }

    /// 当前章在目录里的序号（用来区分“读过的”和“还没读的”）。
    private func resolvedCurrentChapterIndex(for resolvedCurrentID: String?) -> Int? {
        guard let resolvedCurrentID else { return nil }
        if let catalogSnapshot {
            return catalogSnapshot.firstOffsetByID[resolvedCurrentID].map { catalogSnapshot.chapters[$0].index }
        }
        return displayProjection.legacyCurrentChapterIndex(id: resolvedCurrentID)
    }

    /// 目录行文字颜色：当前章用强调色（红）；读过的深色；已缓存但还没读的浅红；其余灰色。
    static func rowTextColor(
        isCurrent: Bool,
        isVolume: Bool,
        isRead: Bool,
        isCached: Bool,
        accent: Color,
        primary: Color,
        secondary: Color
    ) -> Color {
        if isCurrent { return accent }
        if isVolume || isRead { return primary }
        if isCached { return accent.opacity(0.55) }
        return secondary.opacity(0.8)
    }

    // MARK: - Styling
    private var primaryText: Color { Color.skin(.labelText) }
    private var secondaryText: Color { Color.skin(.secondaryLabelText) }
    private var tertiaryText: Color { InkPaper.tertiaryText }
    private var headerBackground: Color { InkPaper.pageCanvas }
    private var rowBackground: Color { InkPaper.pageCanvas }
    private var searchBackground: Color { Color(.secondarySystemBackground) }
    private var pageBackground: Color { InkPaper.pageCanvas }

    // MARK: - 新版「纸墨」目录

    /// 新版头部（微信读书式）：一条三段轨道「搜本书 / 目录 / 书签」，右侧收起钮。
    private var inkHeader: some View {
        HStack(spacing: 10) {
            HStack(spacing: 0) {
                inkTrackButton(isSelected: inkSearchMode) {
                    HStack(spacing: 5) {
                        Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .semibold))
                        Text("搜本书")
                    }
                } action: {
                    withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) {
                        if inkSearchMode { closeInkSearch() } else {
                            selectedSegment = 0
                            inkSearchMode = true
                        }
                    }
                }
                .accessibilityLabel("搜索章节")
                .accessibilityIdentifier("catalog.search.button")
                inkTrackButton(isSelected: !inkSearchMode && selectedSegment == 0) {
                    Text("目录")
                } action: {
                    withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) {
                        closeInkSearch()
                        selectedSegment = 0
                    }
                }
                .accessibilityIdentifier("catalog.segment.catalog")
                if showsBookmarks {
                    inkTrackButton(isSelected: !inkSearchMode && selectedSegment == 1) {
                        Text("书签")
                    } action: {
                        withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) {
                            closeInkSearch()
                            selectedSegment = 1
                        }
                    }
                    .accessibilityIdentifier("catalog.segment.bookmarks")
                }
                if showsAnnotations {
                    inkTrackButton(isSelected: !inkSearchMode && selectedSegment == 2) {
                        Text("笔记")
                    } action: {
                        withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) {
                            closeInkSearch()
                            selectedSegment = 2
                        }
                    }
                    .accessibilityIdentifier("catalog.segment.annotations")
                }
            }
            .padding(4)
            .background(Capsule(style: .continuous).fill(InkPaper.fill))

            Button(action: onClose) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(InkPaper.inkSecondary)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(InkPaper.fill))
                    .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityLabel("返回")
            .accessibilityIdentifier("chapter.list.back.button")
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(InkPaper.hairline).frame(height: 0.5)
        }
    }

    /// 灯下头部：宋体「目录 · 书签」文字切换 + 章数，右侧搜索与收起。不画轨道和胶囊。
    private var dengxiaHeader: some View {
        HStack(alignment: .center, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                dengxiaTab("目录", isSelected: !inkSearchMode && selectedSegment == 0,
                          identifier: "catalog.segment.catalog") {
                    closeInkSearch()
                    selectedSegment = 0
                }
                if showsBookmarks {
                    dengxiaTab("书签", isSelected: !inkSearchMode && selectedSegment == 1,
                              identifier: "catalog.segment.bookmarks") {
                        closeInkSearch()
                        selectedSegment = 1
                    }
                }
                if showsAnnotations {
                    dengxiaTab("笔记", isSelected: !inkSearchMode && selectedSegment == 2,
                              identifier: "catalog.segment.annotations") {
                        closeInkSearch()
                        selectedSegment = 2
                    }
                }
                if !chapters.isEmpty {
                    Text("共 \(chapters.count) 章").appFont(size: 12).foregroundStyle(InkPaper.inkTertiary)
                }
            }
            Spacer(minLength: 8)
            Button {
                AppHaptics.selection()
                withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) {
                    if inkSearchMode { closeInkSearch() } else {
                        selectedSegment = 0
                        inkSearchMode = true
                    }
                }
            } label: {
                Image(systemName: inkSearchMode ? "xmark" : "magnifyingglass")
                    .font(.system(size: 16, weight: .light))
                    .foregroundStyle(InkPaper.ink)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityLabel(inkSearchMode ? "关闭搜索" : "搜索章节")
            .accessibilityIdentifier("catalog.search.button")
            Button(action: onClose) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .light))
                    .foregroundStyle(InkPaper.ink)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityLabel("返回")
            .accessibilityIdentifier("chapter.list.back.button")
        }
        .padding(.leading, Dengxia.gutter)
        .padding(.trailing, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .overlay(alignment: .bottom) {
            Rectangle().fill(InkPaper.hairline).frame(height: 0.5)
        }
    }

    private func dengxiaTab(_ title: String, isSelected: Bool, identifier: String,
                           action: @escaping () -> Void) -> some View {
        Button {
            AppHaptics.selection()
            withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) { action() }
        } label: {
            Text(title)
                .dengxiaSerif(size: isSelected ? 20 : 16, bold: isSelected)
                .foregroundStyle(isSelected ? InkPaper.ink : InkPaper.inkTertiary)
                .frame(minHeight: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private func closeInkSearch() {
        searchDebounceTask?.cancel()
        searchDebounceTask = nil
        searchText = ""
        debouncedSearchText = ""
        inkSearchMode = false
    }

    private func inkTrackButton<Label: View>(isSelected: Bool, @ViewBuilder label: () -> Label,
                                             action: @escaping () -> Void) -> some View {
        Button {
            AppHaptics.selection()
            action()
        } label: {
            label()
                .appFont(size: 15, weight: isSelected ? .semibold : .regular)
                .foregroundStyle(isSelected ? InkPaper.ink : InkPaper.inkSecondary)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(
                    Capsule(style: .continuous)
                        .fill(InkPaper.surface)
                        .shadow(color: .black.opacity(0.06), radius: 4, x: 0, y: 1)
                        .opacity(isSelected ? 1 : 0)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// 列表底部浮着的小胶囊：去底部 / 去顶部、倒序。
    private func inkFloatingControls(hasChapters: Bool) -> some View {
        HStack(spacing: 10) {
            if hasChapters {
                inkFloatingPill(edgeTargetIsTop ? "arrow.up.to.line" : "arrow.down.to.line",
                                edgeTargetIsTop ? "去顶部" : "去底部",
                                identifier: "catalog.scroll.toggle.button") {
                    if edgeTargetIsTop {
                        scrollController.scrollToTop(animated: !reduceMotion)
                    } else {
                        scrollController.scrollToBottom(animated: !reduceMotion)
                    }
                }
                inkFloatingPill("arrow.up.arrow.down", isReversed ? "正序" : "倒序",
                                identifier: "catalog.reverse.button") {
                    isReversed.toggle()
                }
            }
            if showsRefreshButton, let onRefresh {
                inkFloatingPill("arrow.clockwise", isLoading ? "刷新中" : "刷新",
                                identifier: "catalog.refresh.button", action: onRefresh)
                    .accessibilityLabel("刷新目录")
                    .disabled(isLoading)
            }
            if let onSwitchSource {
                inkFloatingPill("arrow.triangle.2.circlepath", "换源",
                                identifier: "catalog.sourceSwitch.button", action: onSwitchSource)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    private func inkFloatingPill(_ systemImage: String, _ title: String, identifier: String,
                                 action: @escaping () -> Void) -> some View {
        Button {
            AppHaptics.light()
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: systemImage).font(.system(size: 12, weight: .bold))
                Text(title).appFont(size: 14, weight: .medium)
            }
            .foregroundStyle(InkPaper.ink)
            .padding(.horizontal, 16)
            .frame(height: 38)
            .background(Capsule(style: .continuous).fill(InkPaper.surface))
            .overlay(Capsule(style: .continuous).strokeBorder(
                CatalogAppearanceKind.active.floatingControlOutline, lineWidth: 0.5))
            .shadow(color: .black.opacity(CatalogAppearanceKind.active.floatingControlShadowOpacity), radius: 10, x: 0, y: 3)
            .contentShape(Capsule())
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityIdentifier(identifier)
    }

    /// 目录里有没有卷（有卷时章节缩进一级）。遇到第一个卷就停。
    private var inkHasVolumes: Bool {
        chapters.lazy.contains(where: \.isVolume)
    }
}

/// The key is constant-size; progress, cache badges and theme updates reuse the
/// same rows rather than comparing/filtering/reversing thousands of chapters.
final class CatalogDisplayProjection: ObservableObject {
    private struct Key: Equatable, Hashable {
        let generation: UUID
        let keyword: String
        let reversed: Bool
        let conversionMode: Int
    }
    private var key: Key?
    private var projectedRows: [ChapterCatalogSnapshot.Row] = []
    private var legacyChapters: [ChapterItem]?
    private var legacyGeneration = UUID()
    private var unfilteredLegacyRows: [ChapterCatalogSnapshot.Row] = []
    private var legacyFirstOffsetByID: [String: Int] = [:]
    private var legacyTitles: [Int: String] = [:]

    func generationToken(
        snapshot: ChapterCatalogSnapshot?,
        chapters: [ChapterItem],
        keyword: String,
        reversed: Bool,
        conversionMode: Int
    ) -> AnyHashable {
        Key(
            generation: snapshot?.generation ?? legacyGeneration,
            keyword: keyword.trimmingCharacters(in: .whitespacesAndNewlines),
            reversed: reversed,
            conversionMode: conversionMode
        )
    }

    func rows(in snapshot: ChapterCatalogSnapshot, keyword: String, reversed: Bool, conversionMode: Int = 0) -> [ChapterCatalogSnapshot.Row] {
        let nextKey = Key(generation: snapshot.generation, keyword: keyword, reversed: reversed, conversionMode: conversionMode)
        guard nextKey != key else { return projectedRows }
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, !reversed {
            projectedRows = snapshot.rows
        } else if !trimmed.isEmpty, conversionMode != 0 {
            let filtered = snapshot.rows.filter {
                Self.matches(snapshot.chapters[$0.offset].title, number: $0.numberSearchText, keyword: trimmed, conversionMode: conversionMode)
                    || (snapshot.hasFilteredTitles && Self.matches($0.displayTitle, number: "", keyword: trimmed, conversionMode: conversionMode))
            }
            projectedRows = reversed ? Array(filtered.reversed()) : filtered
        } else {
            projectedRows = snapshot.displayOffsets(keyword: keyword, reversed: reversed).map { snapshot.rows[$0] }
        }
        key = nextKey
        return projectedRows
    }

    func legacyRows(in chapters: [ChapterItem], keyword: String, reversed: Bool, conversionMode: Int = 0) -> [ChapterCatalogSnapshot.Row] {
        let sameStorage = legacyChapters.map { retained in
            retained.count == chapters.count && retained.withUnsafeBufferPointer { a in
                chapters.withUnsafeBufferPointer { b in a.baseAddress == b.baseAddress }
            }
        } ?? false
        if !sameStorage {
            legacyChapters = chapters
            legacyGeneration = UUID()
            legacyFirstOffsetByID.removeAll(keepingCapacity: true)
            legacyTitles.removeAll(keepingCapacity: true)
            unfilteredLegacyRows = chapters.enumerated().map { offset, chapter in
                let id = chapter.id
                if legacyFirstOffsetByID[id] == nil { legacyFirstOffsetByID[id] = offset }
                // Strip display prefixes only for visible rows, as the original
                // lazy list did. Large local/comic catalogs do no eager regex work.
                return .init(offset: offset, id: id, displayTitle: chapter.title, numberSearchText: "\(chapter.index + 1)")
            }
        }
        let nextKey = Key(generation: legacyGeneration, keyword: keyword, reversed: reversed, conversionMode: conversionMode)
        guard nextKey != key else { return projectedRows }
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = trimmed.isEmpty ? unfilteredLegacyRows : unfilteredLegacyRows.filter {
            Self.matches(chapters[$0.offset].title, number: $0.numberSearchText, keyword: trimmed, conversionMode: conversionMode)
        }
        projectedRows = reversed ? Array(filtered.reversed()) : filtered
        key = nextKey
        return projectedRows
    }

    private static func matches(_ title: String, number: String, keyword: String, conversionMode: Int) -> Bool {
        title.localizedCaseInsensitiveContains(keyword) || number.contains(keyword)
            || (conversionMode != 0 && ChineseConverter.convert(title, mode: conversionMode).localizedCaseInsensitiveContains(keyword))
    }

    func legacyDisplayTitle(for chapter: ChapterItem, offset: Int) -> String {
        if let title = legacyTitles[offset] { return title }
        let title = ChapterCatalogSnapshot.displayTitle(chapter.title)
        legacyTitles[offset] = title
        return title
    }

    func legacyCurrentChapterIndex(id: String) -> Int? {
        guard let offset = legacyFirstOffsetByID[id], let legacyChapters else { return nil }
        return legacyChapters[offset].index
    }
}

/// 目录一行：序号紧贴标题（“1. 第一章 …”），不再给序号留固定宽度。
/// 以前序号列固定 44pt，序号只有一两位数时，序号和标题之间空出一大截。
/// 当前章节只用强调色（红）标出，不再加「当前」标签；VoiceOver 仍通过“已选中”特征读出。
struct CatalogChapterRowView: View {
    let numberText: String
    let title: String
    let isCurrent: Bool
    let textColor: Color

    var body: some View {
        HStack(spacing: AppSpacing.xSmall) {
            Text(numberText)
                .appFont(size: 15)
                .foregroundStyle(textColor)
                .fixedSize()

            Text(title)
                .appFont(size: 15)
                .foregroundStyle(textColor)
                .lineLimit(1)

            Spacer(minLength: 8)
        }
        .padding(.horizontal, AppSpacing.standard)
        .frame(height: 46, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// Use the speech chapter while following, even before the page engine reports it.
/// Manual browsing and playback from another book/source retain the visible chapter.
enum CatalogReadingPosition {
    static func chapterID(visibleChapterID: String?, bookID: String, sourceID: String,
                          speech: ReadAloudChapterPosition?, followsSpeech: Bool,
                          chapters: [ChapterItem], snapshot: ChapterCatalogSnapshot? = nil) -> String? {
        guard followsSpeech, let speech, speech.bookID == bookID,
              speech.sourceID == sourceID else { return visibleChapterID }
        if let snapshot {
            if let offset = snapshot.firstOffsetByID[speech.chapterID],
               !snapshot.chapters[offset].isVolume {
                return snapshot.chapters[offset].id
            }
            // Online sources must match chapter identity; indexes can change on refresh.
            return visibleChapterID
        }
        // Local publications use speech resource IDs and separate catalog IDs.
        return chapters.first(where: { !$0.isVolume && $0.id == speech.chapterID })?.id
            ?? chapters.first(where: { !$0.isVolume && $0.index == speech.chapterIndex })?.id
            ?? visibleChapterID
    }
}

#if DEBUG
struct CatalogCurrentRowFrameKey: PreferenceKey {
    static var defaultValue: CGRect? { nil }
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = nextValue() ?? value
    }
}
#endif
