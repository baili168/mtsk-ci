//
//  ComicReaderView.swift
//  mtsk
//
//  PR-4/PR-8：漫画阅读页面（SwiftUI 壳 + UIKit 内容引擎）。
//  版式对齐参考 App 漫画阅读页：
//  - 顶栏：深色导航栏，返回 + 书名 + 更多
//  - 底栏：深色四 tab，目录／翻页／设置／换源（资源图标 + 文字，选中红色）
//  - 右下角深色胶囊进度浮标：章节标题 + 页进度（+ 全书百分比）
//  - 「翻页」菜单：深色浮层，滚动／普通(左右)／日漫(右左) × 有无间隔
//  缓存入口收容在「更多」菜单；换源由调用方经 onRequestSourceSwitch 接入。
//

import SwiftUI
import UIKit

@MainActor struct ComicReaderView: View {
    @StateObject var viewModel: ComicReaderViewModel
    @ObservedObject var settings: ComicReaderSettings
    /// 动效与文字阅读器统一（AppMotion.panel + ReduceMotion 降级）。
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    /// 书名（参考顶栏标题）。
    let bookTitle: String
    /// 会话书源身份（E2E 核对换源后 session 真的换了；仅测试读取）。
    let sessionSourceID: String

    /// 与小说 barsHidden=true 一致：进书默认不展示工具栏，点按正文中央显示。
    @State private var isChromeVisible = false
    @State private var didRequestReaderExit = false
    @AppStorage("r_popGestureType") private var popGestureType = ReaderPopGestureMode.guarded.rawValue
    @State private var isSettingsPresented = false
    @State private var isCacheActionPresented = false
    @State private var isPageTurnMenuPresented = false
    @State private var isAddingToBookshelf = false
    @State private var bookshelfSaveError: String?
    @State private var bookshelfToast: String?

    /// 离线下载进度文案（装配层驱动；nil 时不显示）。
    var downloadProgressText: String?

    var onOpenCatalog: (() -> Void)?
    var onRequestCacheCurrent: (() -> Void)?
    var onRequestCancelDownload: (() -> Void)?
    var onRequestRetryFailed: (() -> Void)?
    var onRequestSourceSwitch: (() -> Void)?
    /// 是否已在书架；nil 回调表示调用方不支持加入书架（例如本地漫画）。
    var isInBookshelf: Bool
    var onAddToBookshelf: (() async throws -> Void)?
    var onRequestAuthLogin: ((SourceAccessFailure, String) -> Void)?
    var onDismiss: (() -> Void)?

    init(
        viewModel: ComicReaderViewModel,
        settings: ComicReaderSettings,
        bookTitle: String,
        sessionSourceID: String = "",
        downloadProgressText: String? = nil,
        onOpenCatalog: (() -> Void)? = nil,
        onRequestCacheCurrent: (() -> Void)? = nil,
        onRequestCancelDownload: (() -> Void)? = nil,
        onRequestRetryFailed: (() -> Void)? = nil,
        onRequestSourceSwitch: (() -> Void)? = nil,
        isInBookshelf: Bool = true,
        onAddToBookshelf: (() async throws -> Void)? = nil,
        onRequestAuthLogin: ((SourceAccessFailure, String) -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        _viewModel = StateObject(wrappedValue: viewModel)
        _settings = ObservedObject(wrappedValue: settings)
        self.bookTitle = bookTitle
        self.sessionSourceID = sessionSourceID
        self.downloadProgressText = downloadProgressText
        self.onOpenCatalog = onOpenCatalog
        self.onRequestCacheCurrent = onRequestCacheCurrent
        self.onRequestCancelDownload = onRequestCancelDownload
        self.onRequestRetryFailed = onRequestRetryFailed
        self.onRequestSourceSwitch = onRequestSourceSwitch
        self.isInBookshelf = isInBookshelf
        self.onAddToBookshelf = onAddToBookshelf
        self.onRequestAuthLogin = onRequestAuthLogin
        self.onDismiss = onDismiss
    }

    @State private var viewportSafeAreaInsets = EdgeInsets()

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            // 漫画正文铺满整个屏幕：之前引擎视图被限制在安全区内，刘海/状态栏和底部横条
            // 两条区域只剩背景色，看起来上下都有遮挡。顶底栏本来就整体忽略安全区。
            engineView
                .ignoresSafeArea()
            if viewModel.currentManifest == nil, !viewModel.isLoadingChapter,
               let error = viewModel.chapterErrorMessage {
                let authFailure = viewModel.accessFailure?.kind == .authentication ? viewModel.accessFailure : nil
                AppPageStateView(
                    kind: .error,
                    title: "漫画章节加载失败",
                    message: error,
                    actionTitle: "重试",
                    action: {
                        Task { _ = await viewModel.retryCurrentChapter() }
                    },
                    secondaryActionTitle: (authFailure != nil && onRequestAuthLogin != nil) ? "登录后重试" : nil,
                    secondaryAction: authFailure.flatMap { failure in
                        onRequestAuthLogin.map { handler in { handler(failure, error) } }
                    }
                )
                .padding(.horizontal, AppSpacing.standard)
            }
            if isChromeVisible && !isSettingsPresented && !isCacheActionPresented && !isPageTurnMenuPresented {
                ReaderChromeInteractionSurface(
                    allowsReturn: allowsReaderBackGesture,
                    onHideChrome: { isChromeVisible = false },
                    onReturn: exitReader
                )
            }
            VStack {
                if isChromeVisible {
                    topToolbar
                        .transition(.appMoveFade(edge: .top))
                    Spacer()
                    bottomToolbar
                        .transition(.appMoveFade(edge: .bottom))
                }
            }
            // 与小说 readerChrome 同结构：chrome 整体忽略安全区，
            // 栏内 safe 补偿只算一次（此前双算导致顶底栏都高一截）。
            .ignoresSafeArea()
            progressBadge
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            if let bookshelfToast {
                Text(bookshelfToast)
                    .appFont(size: 14)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color.black.opacity(0.75)))
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
            if isPageTurnMenuPresented {
                Color.black.opacity(0.3)
                    .ignoresSafeArea()
                    .transition(.opacity)
                    .onTapGesture { dismissPageTurnMenu() }
                pageTurnMenu
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 96)
                    .transition(.appMoveFade(edge: .bottom))
            }
        }
        .modifier(ReaderSafeAreaObserver(insets: $viewportSafeAreaInsets, hasMeasured: .constant(true)))
        .readerSystemStatusBar(menuVisible: isChromeVisible, backgroundColor: .black)
        .readerPersistentOverlaysHidden(!isChromeVisible)
        // 先收成容器：不然外层标识会盖掉子视图自己的（进度浮标被改名成 comic.session.*）。
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(
            sessionSourceID.isEmpty ? "comic.session" : "comic.session.\(sessionSourceID)"
        )
        .hidesNavigationBarCompat(
            allowsBackGesture: allowsReaderBackGesture && !isChromeVisible
        )
        .alert("加入书架失败", isPresented: Binding(
            get: { bookshelfSaveError != nil },
            set: { if !$0 { bookshelfSaveError = nil } }
        )) {
            Button("知道了", role: .cancel) { bookshelfSaveError = nil }
        } message: { Text(bookshelfSaveError ?? "请稍后重试。") }
        .modifier(ComicChangeModifier(value: viewModel.mode) {
            viewModel.programmaticNavigationTarget = ComicNavigationTarget(
                chapterIndex: viewModel.currentChapterIndex,
                pageIndex: viewModel.currentPageIndex,
                progressInPage: viewModel.progressInPage
            )
        })
        .modifier(ComicChangeModifier(value: settings.pageTurn) {
            syncPageTurn()
        })
        .onAppear {
            didRequestReaderExit = false
            syncPageTurn()
            viewModel.prefetchNextChapterImages()
        }
        .onDisappear { viewModel.cancelImagePrefetch() }
        .modifier(ComicChangeModifier(value: settings.prefetchingEnabled) {
            viewModel.prefetchNextChapterImages()
        })
        .sheet(isPresented: $isSettingsPresented) {
            ComicReaderSettingsView(settings: settings)
        }
        .confirmationDialog("更多", isPresented: $isCacheActionPresented, titleVisibility: .visible) {
            if onAddToBookshelf != nil, !isInBookshelf {
                Button(isAddingToBookshelf ? "正在加入…" : "加入书架") {
                    saveToBookshelf()
                }
                .disabled(isAddingToBookshelf)
            }
            Button("缓存本章供离线阅读") {
                onRequestCacheCurrent?()
            }
            if onRequestRetryFailed != nil {
                Button("重试失败项") {
                    onRequestRetryFailed?()
                }
            }
            if onRequestCancelDownload != nil {
                Button("取消当前下载", role: .destructive) {
                    onRequestCancelDownload?()
                }
            }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 内容引擎

    @ViewBuilder
    private var engineView: some View {
        if settings.pageTurn.isScroll {
            ComicScrollBridgeView(
                session: viewModel,
                settings: settings,
                isChromeVisible: $isChromeVisible,
                onTapCenter: toggleChrome,
                onRequestChapter: { index in Task { await viewModel.loadScrollChapter(index) } }
            )
            .id("comic-scroll-engine")
        } else {
            ComicPageBridgeView(
                session: viewModel,
                isChromeVisible: $isChromeVisible,
                isRightToLeft: settings.pageTurn.isRightToLeft,
                hasPageGap: settings.pageTurn.hasPageGap,
                onTapCenter: toggleChrome
            )
            // 朝向/间隔属于引擎装配参数，切换后重建引擎才能生效。
            .id("comic-page-engine-\(settings.pageTurn.rawValue)")
        }
    }

    /// 翻页方式只决定渲染与落盘的滚动/单页语义；切换后把当前位置交给新引擎。
    private func syncPageTurn() {
        viewModel.mode = settings.pageTurn.readingMode
        viewModel.programmaticNavigationTarget = ComicNavigationTarget(
            chapterIndex: viewModel.currentChapterIndex,
            pageIndex: viewModel.currentPageIndex,
            progressInPage: viewModel.progressInPage
        )
    }

    private func toggleChrome() {
        AppHaptics.light()
        withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) {
            isChromeVisible.toggle()
        }
    }

    private func presentPageTurnMenu() {
        AppHaptics.light()
        withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) {
            isPageTurnMenuPresented = true
        }
    }

    private func dismissPageTurnMenu() {
        withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) {
            isPageTurnMenuPresented = false
        }
    }

    private func copyPlaybackDiagnostic() {
        #if canImport(UIKit)
        let chapters = viewModel.chapterCount
        let currentChapter = min(viewModel.currentChapterIndex + 1, max(chapters, 1))
        let summary = [
            "类型：漫画",
            "书名：\(bookTitle)",
            "章节数：\(chapters)",
            "当前章节：\(currentChapter)/\(chapters)",
            "当前页：\(viewModel.currentPageIndex + 1)",
            "模式：\(viewModel.mode)",
            "加载中：\(viewModel.isLoadingChapter)",
            "错误：\(viewModel.chapterErrorMessage ?? "无")",
            "访问失败：\(viewModel.accessFailure.map { "\($0.kind)" } ?? "无")"
        ].joined(separator: "\n")
        UIPasteboard.general.string = summary
        showBookshelfToast("已复制播放诊断")
        #endif
    }

    private func refreshEngineContent() {
        // 模式切换由 id 重建引擎；章节内容由会话缓冲驱动。
    }

    // MARK: - 工具栏（参考漫画阅读页：深色顶栏导航 + 深色底栏四 tab + 右下进度浮标）

    /// chrome 常深色，不跟随系统浅色/深色模式；色板与文字阅读器共享。
    private static var chromeBackground: Color { ReadingChromeStyle.background }
    private static var chromeInactive: Color { ReadingChromeStyle.inactive }

    private var topToolbar: some View {
        HStack(spacing: AppSpacing.xSmall) {
            Button(action: exitReader) {
                Image("target_back")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 34, height: 34)
                    .frame(width: 44, height: ReadingChromeStyle.topBarHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ReaderAssetButtonStyle(highlightedAssetName: "target_back_hl", imageSize: 34))
            .accessibilityLabel("返回")
            .accessibilityIdentifier("comic.back.button")

            // 香色顶栏只放书名；当前话数在右下进度浮标里。
            Text(bookTitle)
                .appChromeFont(size: 17)
                .foregroundStyle(ReadingChromeStyle.iconTint)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityValue(viewModel.currentManifest?.title ?? "")

            Button { isCacheActionPresented = true } label: {
                Image("target_more")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 34, height: 34)
                    .frame(width: 44, height: ReadingChromeStyle.topBarHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(ReaderAssetButtonStyle(highlightedAssetName: "target_more_hl", imageSize: 34))
            .accessibilityLabel("更多")
            .accessibilityIdentifier("comic.more.button")
        }
        .padding(.horizontal, 6)
        .padding(.leading, viewportSafeAreaInsets.leading)
        .padding(.trailing, viewportSafeAreaInsets.trailing)
        .padding(.top, comicSafeAreaTopInset)
        // 与文字阅读器顶栏同源：safe + ReadingChromeStyle.topBarHeight。
        .frame(height: comicSafeAreaTopInset + ReadingChromeStyle.topBarHeight, alignment: .bottom)
        .background(Self.chromeBackground.ignoresSafeArea(edges: .top))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.black.opacity(0.55))
                .frame(height: 1)
        }
        .readerHeaderPullDown(isEnabled: allowsReaderBackGesture && isChromeVisible) {
            exitReader()
        }
    }

    private func exitReader() {
        guard !didRequestReaderExit, !isAddingToBookshelf else { return }
        didRequestReaderExit = true
        if let onDismiss { onDismiss() } else { dismiss() }
    }

    private func saveToBookshelf() {
        guard let onAddToBookshelf, !isAddingToBookshelf else { return }
        isAddingToBookshelf = true
        Task { @MainActor in
            do {
                try await onAddToBookshelf()
                isAddingToBookshelf = false
                showBookshelfToast("已加入书架")
            } catch is CancellationError {
                isAddingToBookshelf = false
            } catch {
                isAddingToBookshelf = false
                bookshelfSaveError = error.localizedDescription
            }
        }
    }

    private func showBookshelfToast(_ message: String) {
        withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) { bookshelfToast = message }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard bookshelfToast == message else { return }
            withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) { bookshelfToast = nil }
        }
    }

    private var allowsReaderBackGesture: Bool {
        guard !isSettingsPresented, !isCacheActionPresented, !isPageTurnMenuPresented,
              !didRequestReaderExit else { return false }
        switch ReaderPopGestureMode(rawValue: popGestureType) ?? .always {
        case .disabled: return false
        case .guarded: return isChromeVisible
        case .always: return true
        }
    }

    private var bottomToolbar: some View {
        VStack(spacing: 0) {
            downloadStatusLine
            ReaderBottomChapterStepper(
                canGoPrevious: (viewModel.chapterPosition ?? 0) > 0,
                canGoNext: !viewModel.isLastChapter(viewModel.currentChapterIndex),
                progress: ReaderPaginationController.progress(
                    currentPage: viewModel.currentPageIndex,
                    totalPages: viewModel.currentManifest?.pages.count ?? 0
                ),
                currentPage: viewModel.currentPageIndex,
                totalPages: viewModel.currentManifest?.pages.count ?? 0,
                onPrevious: { Task { await viewModel.previousChapter() } },
                onNext: { Task { await viewModel.nextChapter() } },
                onScrub: { value in
                    guard let total = viewModel.currentManifest?.pages.count,
                          let page = ReaderPaginationController.pageIndex(forProgress: value, totalPages: total) else { return }
                    let chapter = viewModel.currentChapterIndex
                    Task { await viewModel.moveToChapter(chapter, page: page) }
                }
            )
            .frame(height: ReadingChromeStyle.stepperHeight)
            .background(ReadingChromeStyle.controlBackground)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(ReadingChromeStyle.subtleFill)
                    .frame(height: 1)
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(ReadingChromeStyle.wellFill)
                    .frame(height: 1)
            }
            ReaderBottomToolbar(
                items: [
                    .init(id: "catalog", title: "目录", assetName: "target_mulu", selectedAssetName: "target_mulu_hl", isSelected: false, action: { onOpenCatalog?() }, accessibilityID: "comic.tab.catalog"),
                    .init(id: "pageTurn", title: "翻页", assetName: "target_fanye", selectedAssetName: "target_fanye_hl", isSelected: isPageTurnMenuPresented, action: { presentPageTurnMenu() }, accessibilityID: "comic.tab.pageTurn"),
                    .init(id: "settings", title: "设置", assetName: "target_zihao", selectedAssetName: "target_zihao_hl", isSelected: isSettingsPresented, action: { isSettingsPresented = true }, accessibilityID: "comic.tab.settings"),
                    .init(id: "sourceSwitch", title: "换源", assetName: "target_shuaxin", selectedAssetName: "target_shuaxin_hl", isSelected: false, action: { onRequestSourceSwitch?() }, accessibilityID: "comic.tab.sourceSwitch"),
                ],
                accent: Self.accent,
                animation: AppMotion.panel(reduceMotion: reduceMotion)
            )
            .padding(.horizontal, AppSpacing.xSmall)
            .frame(height: ReadingChromeStyle.toolbarHeight)
            .background(Self.chromeBackground)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(ReadingChromeStyle.hairline)
                    .frame(height: 1)
            }
        }
        .padding(.leading, viewportSafeAreaInsets.leading)
        .padding(.trailing, viewportSafeAreaInsets.trailing)
        .padding(.bottom, comicSafeAreaBottomInset)
        .background(Self.chromeBackground.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.black.opacity(0.50))
                .frame(height: 1)
        }
    }

    /// 翻页菜单沿用阅读器栏的实色背景，避免正文透进选项下方。
    private var pageTurnMenu: some View {
        VStack(spacing: 0) {
            ForEach(Array(ComicPageTurnMode.allCases.enumerated()), id: \.element) { index, mode in
                if index > 0 {
                    Rectangle()
                        .fill(ReadingChromeStyle.onChrome(0.12))
                        .frame(height: 0.5)
                        .padding(.horizontal, AppSpacing.standard)
                }
                Button {
                    settings.pageTurn = mode
                    dismissPageTurnMenu()
                } label: {
                    HStack {
                        Text(mode.title)
                            .appChromeFont(size: 15)
                            .foregroundStyle(ReadingChromeStyle.onChrome(1))
                        if mode == settings.pageTurn {
                            Text("✓")
                                .appChromeFont(size: 15, weight: .semibold)
                                .foregroundStyle(Self.accent)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(mode.title)
                .accessibilityAddTraits(mode == settings.pageTurn ? .isSelected : [])
                .accessibilityIdentifier("comic.pageTurn.mode.\(mode.rawValue)")
            }
            Rectangle()
                .fill(ReadingChromeStyle.onChrome(0.12))
                .frame(height: 0.5)
                .padding(.horizontal, AppSpacing.standard)
            Button {
                copyPlaybackDiagnostic()
                dismissPageTurnMenu()
            } label: {
                Text("复制播放诊断")
                    .appChromeFont(size: 15)
                    .foregroundStyle(ReadingChromeStyle.onChrome(1))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("comic.pageTurn.diagnostic")
        }
        .frame(width: 280)
        .background(
            RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
                .fill(Color(uiColor: ReadingChromeStyle.opaquePanelColor()))
        )
    }

    /// 章节加载/离线缓存状态（有内容时才占位，不撑高底栏）。
    @ViewBuilder
    private var downloadStatusLine: some View {
        if let downloadProgressText {
            Text(downloadProgressText)
                .appChromeFont(size: 11)
                .foregroundStyle(Self.chromeInactive)
                .lineLimit(1)
        }
        if viewModel.isLoadingChapter {
            ProgressView()
                .tint(.white)
                .scaleEffect(0.7)
        }
        if let error = viewModel.chapterErrorMessage {
            HStack(spacing: 8) {
                Text(error)
                    .appChromeFont(size: 11)
                    .foregroundStyle(.red)
                    .lineLimit(1)
                if let failure = viewModel.accessFailure,
                   failure.kind == .authentication,
                   let onRequestAuthLogin {
                    Button("登录后重试") {
                        onRequestAuthLogin(failure, error)
                    }
                    .appChromeFont(size: 11, weight: .semibold)
                    .foregroundStyle(Self.accent)
                }
            }
        }
    }

    /// 右下角进度浮标：章节标题 + 页进度（+ 全书百分比）。工具栏收起时贴底。
    @ViewBuilder
    private var progressBadge: some View {
        let text = viewModel.progressText()
        if !text.isEmpty {
            Text(text)
                .font(Font(settings.showChapterTitle ? settings.chapterHeaderStyle.font : UIFont.systemFont(ofSize: 12, weight: .medium)))
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color.black.opacity(0.62)))
                .padding(.trailing, AppSpacing.compact)
                .padding(.bottom, isChromeVisible ? 138 + comicSafeAreaBottomInset : 12)
                .accessibilityLabel(text)
                .accessibilityIdentifier("comic.progress.badge")
        }
    }

    private var comicSafeAreaTopInset: CGFloat { viewportSafeAreaInsets.top }
    private var comicSafeAreaBottomInset: CGFloat { viewportSafeAreaInsets.bottom }

    /// 选中态与文字阅读器强调色同源（香色红）。
    private static var accent: Color { ReadingChromeStyle.accent }
}

/// 漫画设置页（行与标题同参考漫画设置页逐项对齐；预加载开关为引擎内部默认，不占设置行）。
@MainActor struct ComicReaderSettingsView: View {
    @ObservedObject var settings: ComicReaderSettings
    /// 与小说偏好共用（参考 plist_settingComicRead 第 0 组直接复用 r_popGestureType）。
    @AppStorage("r_popGestureType") private var popGestureType = ReaderPopGestureMode.guarded.rawValue
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CompatibleNavigationRoot {
            Form {
                Section {
                    Picker("阅读时侧滑返回方式", selection: $popGestureType) {
                        ForEach(ReaderPopGestureMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                }
                Section("进度信息") {
                    Toggle(ComicReaderSettings.titles[ComicReaderSettings.Key.showChapterTitle] ?? "", isOn: $settings.showChapterTitle)
                    ReaderHeaderTypographyControls(
                        fontSize: $settings.chapterFontSize, fontWeight: $settings.chapterFontWeight,
                        title: "章节标题"
                    )
                    Toggle(ComicReaderSettings.titles[ComicReaderSettings.Key.showPageProgress] ?? "", isOn: $settings.showPageProgress)
                    Toggle(ComicReaderSettings.titles[ComicReaderSettings.Key.showFullProgress] ?? "", isOn: $settings.showFullProgress)
                }
                Section("滚动模式") {
                    Toggle(ComicReaderSettings.titles[ComicReaderSettings.Key.fastScroll] ?? "", isOn: $settings.fastScroll)
                    Text("开启后，松手滑行距离更长，适合快速浏览长条漫画。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle(ComicReaderSettings.titles[ComicReaderSettings.Key.showDividers] ?? "", isOn: $settings.showDividers)
                    Toggle(ComicReaderSettings.titles[ComicReaderSettings.Key.showScrollIndicator] ?? "", isOn: $settings.showScrollIndicator)
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .readerSettingsFormStyle()
        }
        .preferredColorScheme(AppSkinBehavior.active.comicForcesDarkScheme ? .dark : nil)
    }

    private static var accent: Color { ReadingChromeStyle.accent }
}

// MARK: - UIKit 桥接

/// 值变更的系统版本兼容（与 RootView.onChangeCompat 同语义）。
private struct ComicChangeModifier<Value: Equatable>: ViewModifier {
    let value: Value
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.onChange(of: value) { _, _ in action() }
        } else {
            content.onChange(of: value) { _ in action() }
        }
    }
}

/// 滚动引擎桥接（会话直连，SwiftUI 只处理页面级事件）。
@MainActor struct ComicScrollBridgeView: UIViewControllerRepresentable {
    weak var session: ComicReaderViewModel?
    @ObservedObject var settings: ComicReaderSettings
    @Binding var isChromeVisible: Bool
    var onTapCenter: () -> Void
    var onRequestChapter: (Int) -> Void

    func makeUIViewController(context: Context) -> ComicReaderScrollEngine {
        let engine = ComicReaderScrollEngine()
        engine.session = session
        engine.delegate = context.coordinator
        engine.isChromeVisible = isChromeVisible
        engine.showsDividers = settings.showDividers
        engine.prefetchingEnabled = settings.prefetchingEnabled
        engine.fastScrollEnabled = settings.fastScroll
        engine.chapterHeaderStyle = settings.chapterHeaderStyle
        engine.tableView.showsVerticalScrollIndicator = settings.showScrollIndicator
        context.coordinator.engine = engine
        return engine
    }

    func updateUIViewController(_ engine: ComicReaderScrollEngine, context: Context) {
        engine.session = session
        engine.isChromeVisible = isChromeVisible
        engine.showsDividers = settings.showDividers
        engine.prefetchingEnabled = settings.prefetchingEnabled
        engine.fastScrollEnabled = settings.fastScroll
        engine.chapterHeaderStyle = settings.chapterHeaderStyle
        if engine.tableView.showsVerticalScrollIndicator != settings.showScrollIndicator {
            engine.tableView.showsVerticalScrollIndicator = settings.showScrollIndicator
        }
        context.coordinator.syncContentIfNeeded(engine: engine, session: session)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onTapCenter: onTapCenter,
            onRequestChapter: onRequestChapter
        )
    }

    @MainActor final class Coordinator: NSObject, ComicReaderScrollEngineDelegate {
        weak var engine: ComicReaderScrollEngine?
        private var loadedChapterKey = ""
        let onTapCenter: () -> Void
        let onRequestChapter: (Int) -> Void

        init(
            onTapCenter: @escaping () -> Void,
            onRequestChapter: @escaping (Int) -> Void
        ) {
            self.onTapCenter = onTapCenter
            self.onRequestChapter = onRequestChapter
        }

        func syncContentIfNeeded(engine: ComicReaderScrollEngine, session: ComicReaderViewModel?) {
            guard let session else { return }
            let window = session.scrollWindowIndices(around: session.currentChapterIndex)
            let key = window.map { index in
                if let manifest = session.manifest(chapterIndex: index) {
                    return "\(index):\(manifest.revision):\(manifest.pages.count)"
                } else {
                    return "\(index):\(session.chapterLoadState(at: index))"
                }
            }.joined(separator: "|")

            let didKeyChange = (key != loadedChapterKey)
            // 阅读进度跨章不等于内容变更。显式导航仍须重建连续区间，
            // 因为同一窗口中可能隔着尚未加载的章节。
            if didKeyChange || session.programmaticNavigationTarget != nil {
                loadedChapterKey = key
                engine.reload(rows: Self.scrollRows(for: session), forNavigation: session.programmaticNavigationTarget != nil)
            }

            if let target = session.programmaticNavigationTarget {
                session.programmaticNavigationTarget = nil
                engine.scrollToRow(
                    chapterIndex: target.chapterIndex,
                    pageIndex: target.pageIndex,
                    progressInPage: target.progressInPage,
                    animated: false
                )
            }
        }

        static func scrollRows(for session: ComicReaderViewModel) -> [ComicScrollRow] {
            let window = session.scrollWindowIndices(around: session.currentChapterIndex)
            guard let current = window.firstIndex(of: session.currentChapterIndex),
                  session.currentManifest != nil else { return [] }
            var first = current
            var last = current
            while first > 0, session.manifest(chapterIndex: window[first - 1]) != nil { first -= 1 }
            while last + 1 < window.count, session.manifest(chapterIndex: window[last + 1]) != nil { last += 1 }
            var rows: [ComicScrollRow] = []
            if first > 0 {
                let index = window[first - 1]
                rows.append(.chapterStatus(chapterIndex: index, isPrevious: true, state: session.chapterLoadState(at: index)))
            }
            // Join only a contiguous run. An unavailable middle chapter must not
            // silently disappear just because a later prefetch finished first.
            for position in first...last {
                let index = window[position]
                if let manifest = session.manifest(chapterIndex: index) {
                    rows += manifest.pages.map { .page(chapterIndex: index, page: $0) }
                }
            }
            if last + 1 < window.count {
                let index = window[last + 1]
                rows.append(.chapterStatus(chapterIndex: index, isPrevious: false, state: session.chapterLoadState(at: index)))
            } else if session.isLastChapter(window[last]) {
                rows.append(.bookEnd(chapterIndex: window[last]))
            }
            return rows
        }

        func scrollEngineDidTapCenter(_ engine: ComicReaderScrollEngine) { onTapCenter() }
        func scrollEngine(_ engine: ComicReaderScrollEngine, didRequestChapter index: Int) { onRequestChapter(index) }
    }
}

/// 单页引擎桥接。
@MainActor struct ComicPageBridgeView: UIViewControllerRepresentable {
    weak var session: ComicReaderViewModel?
    @Binding var isChromeVisible: Bool
    /// 日漫模式（右左）与页间隔来自翻页方式；变更由上层 `.id` 重建引擎。
    var isRightToLeft: Bool = false
    var hasPageGap: Bool = false
    var onTapCenter: () -> Void

    func makeUIViewController(context: Context) -> ComicReaderPageEngine {
        let engine = ComicReaderPageEngine()
        engine.session = session
        engine.delegate = context.coordinator
        engine.isChromeVisible = isChromeVisible
        engine.isRightToLeft = isRightToLeft
        engine.hasPageGap = hasPageGap
        context.coordinator.engine = engine
        return engine
    }

    func updateUIViewController(_ engine: ComicReaderPageEngine, context: Context) {
        engine.session = session
        engine.isChromeVisible = isChromeVisible
        engine.isRightToLeft = isRightToLeft
        engine.hasPageGap = hasPageGap
        context.coordinator.syncContentIfNeeded(engine: engine, session: session)
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onTapCenter: onTapCenter)
    }

    @MainActor final class Coordinator: NSObject, ComicReaderPageEngineDelegate {
        weak var engine: ComicReaderPageEngine?
        private var loadedKey = ""
        let onTapCenter: () -> Void

        init(onTapCenter: @escaping () -> Void) {
            self.onTapCenter = onTapCenter
        }

        func syncContentIfNeeded(engine: ComicReaderPageEngine, session: ComicReaderViewModel?) {
            guard let session else { return }
            let window = session.windowIndices(around: session.currentChapterIndex)
            let key = window.map { index in
                if let manifest = session.manifest(chapterIndex: index) {
                    return "\(index):\(manifest.revision):\(manifest.pages.count)"
                } else {
                    return "\(index):none"
                }
            }.joined(separator: "|")

            let didKeyChange = (key != loadedKey)
            if didKeyChange {
                loadedKey = key
                var pages: [(chapterIndex: Int, page: ComicPage)] = []
                for index in window {
                    guard let manifest = session.manifest(chapterIndex: index) else { continue }
                    pages += manifest.pages.map { (index, $0) }
                }
                engine.reload(pages: pages)
            }

            if let target = session.programmaticNavigationTarget {
                session.programmaticNavigationTarget = nil
                engine.showPage(chapterIndex: target.chapterIndex, pageIndex: target.pageIndex, animated: false)
            }
        }

        func pageEngineDidTapCenter(_ engine: ComicReaderPageEngine) { onTapCenter() }
    }
}
