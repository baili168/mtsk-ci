//
//  RootView.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import SwiftUI
import UniformTypeIdentifiers
import CoreSpotlight
#if canImport(UIKit)
import UIKit
#endif

/// iOS 15/16+ navigation compatibility boundary.
///
/// Keep call sites on this wrapper instead of scattering NavigationView/
/// NavigationStack branches across feature views.
struct CompatibleNavigationRoot<Sidebar: View, Content: View>: View {
    private let prefersSplitNavigation: Bool
    private let sidebar: Sidebar
    private let content: Content

    init(
        prefersSplitNavigation: Bool,
        @ViewBuilder sidebar: () -> Sidebar,
        @ViewBuilder content: () -> Content
    ) {
        self.prefersSplitNavigation = prefersSplitNavigation
        self.sidebar = sidebar()
        self.content = content()
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            if prefersSplitNavigation {
                NavigationSplitView {
                    sidebar
                } detail: {
                    NavigationStack {
                        content.enablesInteractivePopGesture()
                    }
                }
            } else {
                NavigationStack {
                    content.enablesInteractivePopGesture()
                }
            }
        } else {
            NavigationView {
                content
            }
            .navigationViewStyle(StackNavigationViewStyle())
        }
    }
}

extension CompatibleNavigationRoot where Sidebar == EmptyView {
    init(@ViewBuilder content: () -> Content) {
        self.init(
            prefersSplitNavigation: false,
            sidebar: { EmptyView() },
            content: content
        )
    }
}

private enum QuickGroupMoveTarget: Equatable, Identifiable {
    case online(String)
    case local(String)

    var id: String {
        switch self {
        case .online(let id): return "online:\(id)"
        case .local(let id): return "local:\(id)"
        }
    }
}

private enum HomeMode: String, CaseIterable, Identifiable {
    case bookshelf = "书架"
    case discover = "发现"

    var id: String { rawValue }

    var title: String {
        switch self {
        // Own keys: the header switch is narrow, so English uses a shorter word than the shelf title.
        case .bookshelf: String(localized: "home.mode.bookshelf", defaultValue: "书架")
        case .discover: String(localized: "home.mode.discover", defaultValue: "发现")
        }
    }
}

private struct RootHomeHeaderMetrics {
    let screenWidth: CGFloat

    private var normalizedWidth: CGFloat {
        max(screenWidth, 320)
    }

    private var isCompactPhone: Bool {
        normalizedWidth < 390
    }

    var touchTarget: CGFloat { 44 }
    var iconSpacing: CGFloat { isCompactPhone ? 2 : 6 }
    var textButtonSpacing: CGFloat { isCompactPhone ? 8 : 14 }
    var folderIconSize: CGFloat { isCompactPhone ? 21 : 22 }
    var actionIconSize: CGFloat { isCompactPhone ? 20 : 21 }
    var backIconSize: CGFloat { isCompactPhone ? 19 : 20 }
    var textButtonSize: CGFloat { isCompactPhone ? 16 : 17 }
    var discoverTitleSize: CGFloat { isCompactPhone ? 17 : 18 }
    /// 香色首页导航栏：UIKit 标准 44pt，图标贴边 8pt（加 44pt 点击区后视觉边距约 16pt）。
    var bookshelfHorizontalPadding: CGFloat { 8 }
    var bookshelfTopPadding: CGFloat { 0 }
    var bookshelfBottomPadding: CGFloat { 0 }
    var bookshelfMinHeight: CGFloat { AppControlMetrics.homeBarHeight }
    /// 发现页两侧是文字按钮（没有 44pt 图标框），直接留出 16pt 视觉边距。
    var discoverHorizontalPadding: CGFloat { 16 }
    var discoverTopPadding: CGFloat { 0 }
    var discoverBottomPadding: CGFloat { 0 }
    var discoverMinHeight: CGFloat { AppControlMetrics.homeBarHeight }

    var modePickerWidth: CGFloat {
        let reservedSideWidth = touchTarget * 2 + iconSpacing
        let available = normalizedWidth - bookshelfHorizontalPadding * 2 - reservedSideWidth * 2 - 4
        return min(Self.modePickerPreferredWidth, max(104, available))
    }

    /// 120pt fits the two-character Chinese titles; longer localized titles may take
    /// whatever room the header has left (clamped by `available` above).
    private static let modePickerPreferredWidth: CGFloat = {
        let font = UIFont.systemFont(ofSize: 15, weight: .semibold)
        let widest = HomeMode.allCases
            .map { ceil(($0.title as NSString).size(withAttributes: [.font: font]).width) }
            .max() ?? 0
        return max(120, (widest + 24) * 2)
    }()

    var discoverTitleMaxWidth: CGFloat {
        let reservedSideWidth = touchTarget * 2 + textButtonSpacing
        let available = screenWidth - discoverHorizontalPadding * 2 - reservedSideWidth * 2 - 10
        return max(0, available)
    }
}

/// 导航路由使用全局 AppRoute（支持书源感知、工作流上下文与类型安全序列化）

private struct SourcePickerSectionModel: Identifiable {
    let id: String
    let title: String
    let sources: [SourceSummary]
}

private struct HistoryLocalReaderPresentation: Identifiable {
    let book: LocalBook
    let epubSpineLayout: EPUBPublicationParser.SpineLayout
    let isComic: Bool

    var id: String { book.id }
}

struct RootView: View {
    let container: DependencyContainer
    @ObservedObject private var skinStore: AppSkinStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @StateObject private var bookshelfViewModel: BookshelfViewModel
    @StateObject private var discoverViewModel: DiscoverViewModel
    @StateObject private var sourceLibraryViewModel: SourceLibraryViewModel
    @StateObject private var searchViewModelHolder: RootSearchViewModelHolder

    private var searchViewModel: SearchViewModel {
        searchViewModelHolder.searchViewModel
    }

    @State private var homeMode: HomeMode = .bookshelf
    @Namespace private var dengxiaModeNamespace
    /// 书架删除先确认：移出会连带删掉阅读进度、书签和自定义封面，没有撤销。
    @State private var pendingBookshelfDeletion: BookshelfItemViewData?
    /// 过滤规则被自动停用的提示。多半发生在阅读页里：主页那条 toast 在导航栈内容里，
    /// 会被推入的阅读页盖住，所以单独挂在导航栈外层。
    @State private var filterRuleToast: String?
    @GestureState private var isDrawerGestureActive = false
    @State private var drawerOffset: CGFloat = 0
    @State private var drawerDragStartOffset: CGFloat = 0
    @State private var drawerDragAnchorX: CGFloat = 0
    @State private var drawerMenuWidth: CGFloat = 320
    @State private var isDrawerHorizontalDrag = false
    @State private var drawerAxisDecision: BookshelfDrawerPolicy.AxisDecision = .undecided
    @StateObject private var navigationCoordinator = RootNavigationCoordinator<AppRoute>()
    @State private var routedReaderSourceSwitchItem: BookshelfItemViewData?
    @State private var historyLocalReader: HistoryLocalReaderPresentation?
    @State private var historyLocalOpeningBookID: String?
    @State private var historyTrialReaderItem: ReadingHistoryItem?
    @State private var historyDetailItem: ReadingHistoryItem?
    @State private var historyRefreshRevision = 0
    @StateObject private var appState = RootAppStateController()
    @ObservedObject private var checkJobs: SourceCheckCoordinator
    @ObservedObject private var readAloudSession: ReadAloudSessionStore = .shared
    @ObservedObject private var audioBookSession: AudioBookSessionStore = .shared
    @ObservedObject private var miniPillDismissal: ListeningMiniPillDismissal = .shared
    @ObservedObject private var voicePackCoordinator: VoicePackImportCoordinator = .shared
    @State private var sourcePickerSearchText = ""
    @State private var pendingDiscoverSourceAlias: String?
    /// 切换书源页最近一次关闭的时刻（`ProcessInfo.systemUptime`），给 DiscoverBackGuard 用。
    @State private var sourcePickerClosedAt: TimeInterval?
    @State private var isBookshelfEditing = false
    @State private var quickGroupMoveTarget: QuickGroupMoveTarget?
    @State private var didBootstrap = false
    @State private var didCompleteBootstrap = false
    @State private var didAttemptStartupAutoResume = false
    @State private var pendingSpotlightIdentifier: String?
    #if SELF_SIGNED_FULL_ACCESS
    private var widgetTrialItem: BookshelfItemViewData? { nil }
    #else
    @State private var pendingWidgetLink: ReadingWidgetLink?
    @State private var widgetOpeningTask: Task<Void, Never>?
    @State private var widgetTrialItem: BookshelfItemViewData?
    #endif
    @StateObject private var localBookLibrary: LocalBookLibrary
    @State private var showsDocumentImport = false
    /// The shelf header offers separate import entries; the picker narrows its
    /// allowed types so "导入本地书籍" cannot silently pick a source file.
    private enum ShelfImportScope { case all, books, sources }
    @State private var shelfImportScope: ShelfImportScope = .all
    @State private var pickedDocuments: [URL] = []
    @State private var showsWiFiTransfer = false
    @State private var externalSourceFiles: [(url: URL, didAccess: Bool, kind: ExternalFileImportKind)] = []
    @State private var chapterRuleURL: URL?
    @State private var showsChapterRuleImport = false
    @State private var externalSourceImportTask: Task<Void, Never>?
    @StateObject private var sharedSources: SharedSourcePresenter
    @Environment(\.scenePhase) private var scenePhase
    @SceneStorage("root.navigation.path.snapshot") private var rootNavigationPathSnapshot = ""
    private let isUITesting: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-ui-testing")
        #else
        return false
        #endif
    }()
    private let usesDiscoverUITestFixture: Bool = {
        #if DEBUG
        let processInfo = ProcessInfo.processInfo
        let databaseName = processInfo.environment["MTSK_UI_TEST_DATABASE"]
            .map { URL(fileURLWithPath: $0).lastPathComponent }
        return processInfo.arguments.contains("-ui-testing")
            && (processInfo.arguments.contains("-ui-test-discover-fixture")
                || processInfo.arguments.contains(C15EarlyShelfFixture.argument))
            && databaseName?.hasPrefix("mtsk-discover-") == true
            && databaseName?.hasSuffix(".sqlite") == true
        #else
        return false
        #endif
    }()
    private let usesReadingUITestFixture: Bool = {
        #if DEBUG
        let processInfo = ProcessInfo.processInfo
        return processInfo.arguments.contains("-ui-testing")
            && processInfo.arguments.contains(C15ReadingFlowFixture.argument)
        #else
        return false
        #endif
    }()
    private var usesAnyUITestFixture: Bool {
        usesDiscoverUITestFixture || usesReadingUITestFixture
            || usesComicUITestFixture || usesAliceHouseToastUITestFixture
    }
    private let usesComicUITestFixture: Bool = {
        #if DEBUG
        let processInfo = ProcessInfo.processInfo
        return processInfo.arguments.contains("-ui-testing")
            && processInfo.arguments.contains(C15ComicReaderFixture.argument)
        #else
        return false
        #endif
    }()
    private let usesAliceHouseToastUITestFixture: Bool = {
        #if DEBUG
        let processInfo = ProcessInfo.processInfo
        return processInfo.arguments.contains("-ui-testing")
            && processInfo.arguments.contains(C15AliceHouseToastFixture.argument)
        #else
        return false
        #endif
    }()
    @AppStorage("bookshelf.display.mode") private var bookshelfDisplayModeRaw = BookshelfDisplayMode.list.rawValue
    /// 书架顶部“快速检测中 N/M”进度条。默认隐藏，设置里可以打开；隐藏时只在检测完成后提示一下。
    @AppStorage("sourceCheck.showBanner") private var showSourceCheckBanner = false
    @AppStorage("bookshelf.active.shelf") private var selectedShelfRaw = BookshelfShelfSelection.primary.rawValue
    @AppStorage(BookshelfCustomGroups.storageKey) private var customGroupsJSON = ""
    @AppStorage("autoRead") private var autoReadAtLaunch = false

    init(container: DependencyContainer) {
        self.container = container
        _sharedSources = StateObject(wrappedValue: SharedSourcePresenter(container: container))
        _localBookLibrary = StateObject(wrappedValue: container.localBookLibrary)
        _skinStore = ObservedObject(wrappedValue: container.skinStore)
        _checkJobs = ObservedObject(wrappedValue: container.sourceCheckCoordinator)
        _bookshelfViewModel = StateObject(wrappedValue: container.makeBookshelfViewModel())
        _discoverViewModel = StateObject(
            wrappedValue: DiscoverViewModel(
                sourceRepository: container.sourceRepository,
                fetchSourceBookWorldUseCase: container.fetchSourceBookWorldUseCase,
                discoverEntryResolver: container.discoverEntryResolver,
                appLogger: container.logger,
                onInvalidateResponseCache: { container.invalidateXBSResponseCache(for: [$0]) }
            )
        )
        _sourceLibraryViewModel = StateObject(
            wrappedValue: SourceLibraryViewModel(
                importSourcesUseCase: container.importSourcesUseCase,
                sourceRepository: container.sourceRepository,
                logger: container.logger,
                fetchSourceBookWorldUseCase: container.fetchSourceBookWorldUseCase,
                discoverEntryResolver: container.discoverEntryResolver,
                sourceCheckService: container.sourceCheckService,
                checkCoordinator: container.sourceCheckCoordinator
            )
        )
        _searchViewModelHolder = StateObject(
            wrappedValue: RootSearchViewModelHolder(
                SearchViewModel(
                    searchBooksUseCase: container.searchBooksUseCase,
                    fetchSearchHistoryUseCase: container.fetchSearchHistoryUseCase,
                    saveSearchHistoryUseCase: container.saveSearchHistoryUseCase,
                    logger: container.logger
                )
            )
        )
    }

    private var bookshelfDisplayMode: BookshelfDisplayMode {
        BookshelfDisplayMode(rawValue: bookshelfDisplayModeRaw) ?? .list
    }

    private var selectedShelf: BookshelfShelfSelection {
        let selection = BookshelfShelfSelection(rawValue: selectedShelfRaw) ?? .primary
        if case .custom(let id) = selection,
           !customGroups.contains(where: { $0.id == id }) { return .primary }
        return selection
    }

    private var customGroups: [BookshelfCustomGroup] {
        BookshelfCustomGroups.decode(customGroupsJSON)
    }

    private var shelfCounts: (defaultCount: Int, customCounts: [String: Int]) {
        BookshelfCustomGroups.shelfCounts(
            onlineBooks: bookshelfViewModel.books,
            localBooks: localBookLibrary.books,
            groups: customGroups
        )
    }

    private var sourcePickerSections: [SourcePickerSectionModel] {
        let filteredSources = discoverViewModel.sources.filter(sourceMatchesPickerQuery(_:))
        return [
            SourcePickerSectionModel(
                id: "text",
                title: String(localized: "文本/小说"),
                sources: filteredSources.filter { normalizedSourceType($0) == "text" }
            ),
            SourcePickerSectionModel(
                id: "comic",
                title: String(localized: "图片/漫画/壁纸"),
                sources: filteredSources.filter { normalizedSourceType($0) == "comic" }
            ),
            SourcePickerSectionModel(
                id: "audio",
                title: String(localized: "音频/音乐/听书"),
                sources: filteredSources.filter { normalizedSourceType($0) == "audio" }
            ),
            SourcePickerSectionModel(
                id: "video",
                title: String(localized: "视频/电影/电视剧"),
                sources: filteredSources.filter { normalizedSourceType($0) == "video" }
            )
        ]
    }

    private static func sourcePickerSymbol(_ id: String) -> String {
        switch id {
        case "comic": return "photo.on.rectangle"
        case "audio": return "headphones"
        case "video": return "play.rectangle"
        default: return "book.closed"
        }
    }

    private var discoverSourceName: String {
        let name = discoverViewModel.selectedSource?.source.sourceName
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? String(localized: "未选择书源") : name
    }

    private var discoverSourceIdentifier: String {
        guard let alias = discoverViewModel.selectedSource?.alias, !alias.isEmpty else {
            return "discover.source.none"
        }
        return "discover.source.\(alias)"
    }

    /// Split out of `body`: the merged Home stage is large enough that a single
    /// expression made Swift's type checker time out in Release.
    private var homeStage: some View {
            GeometryReader { geo in
                // 参考截图实测：抽屉占 338/428（约 79%），右侧露出约 90pt 书架。
                let visibleRightStrip: CGFloat = 90
                let menuWidth = BookshelfDrawerPolicy.menuWidth(windowWidth: geo.size.width,
                    isModern: AppSkinLayout.active.rootDrawer.isInk, classicVisibleStrip: visibleRightStrip)

                ZStack(alignment: .leading) {
                    if AppSkinLayout.active.rootDrawer.isInk {
                        // 新版：纸色打底；抽屉拉出时书架页后退，露出的地方随进度渐变成抽屉的墨色。
                        ZStack {
                            if HomeHeaderAppearanceKind.active.usesPaperBackdrop {
                                // 灯下：山水底铺满整屏（含状态栏和底部指示条），书架和发现页本身透明。
                                DengxiaBackdrop()
                            } else {
                                InkPaper.canvas
                            }
                            LinearGradient(colors: [InkPaper.drawerTop, InkPaper.drawerBottom],
                                           startPoint: .top, endPoint: .bottom)
                                .opacity(homeMode == .bookshelf && menuWidth > 0
                                    ? min(max(drawerOffset / menuWidth, 0), 1) : 0)
                        }
                        .ignoresSafeArea()
                    } else {
                        Color(.systemBackground)
                            .ignoresSafeArea()
                    }

                    // 全 App 唯一的登录/验证呈现入口；产品页只发 request。
                    SourceAuthenticationHost(
                        coordinator: container.sourceAuthCoordinator,
                        service: container.legadoAccessActionService,
                        toastCenter: container.sourceScriptToastCenter,
                        loginRejections: container.sourceLoginRejections,
                        sourceRepository: container.sourceRepository,
                        onInvalidateSourceCache: { sources in
                            container.invalidateXBSResponseCache(for: sources)
                        }
                    )

                    homeRootPage(screenSize: geo.size, menuWidth: menuWidth,
                                 bottomSafeAreaInset: geo.safeAreaInsets.bottom)
                        // 只刷新首页内容。导航栈、登录宿主和根弹窗必须保持身份，避免旧栈关闭时回写路由。
                        .id(skinStore.renderIdentity)
                        .animation(!HomeHeaderAppearanceKind.active.animatesModeSwitch ? nil
                                   : AppMotion.navigation(reduceMotion: reduceMotion), value: homeMode)
                        .overlay(alignment: .leading) {
                            if homeMode == .discover,
                               !discoverViewModel.isSourceSheetPresented,
                               !container.sourceAuthCoordinator.isPrompting {
                                Color.clear
                                    .frame(width: 24)
                                    .frame(maxHeight: .infinity)
                                    .contentShape(Rectangle())
                                    .highPriorityGesture(discoverBackGesture)
                            }
                        }

                    if let toastMessage = appState.toastMessage {
                        VStack {
                            Spacer()
                            AppToastBanner(message: toastMessage)
                                .padding(.bottom, 28)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                        .allowsHitTesting(false)
                    }

                    if showSourceCheckBanner, let checkLine = checkJobs.bannerLine {
                        VStack {
                            Button {
                                navigationCoordinator.present(.siteManager)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(checkLine)
                                        .appFont(size: 12, weight: .semibold)
                                        .foregroundStyle(Color.primary)
                                        .lineLimit(1)
                                    Text("查看")
                                        .appFont(size: 12, weight: .semibold)
                                        .foregroundStyle(Color.teal)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(Color(uiColor: .systemBackground))
                                .clipShape(RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous))
                                .shadow(color: .black.opacity(0.12), radius: 10, y: 5)
                            }
                            .padding(.top, AppSpacing.small)
                            Spacer()
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                    }
                }
                .ignoresSafeArea(.keyboard)
            }
    }

    /// Keep each root subview under the compiler's type-check limit.
    private var navigationShell: some View {
            CompatibleNavigationRoot {
                homeStage
            .hidesNavigationBarCompat(isNavigationRoot: true)
            .onChangeCompat(of: checkJobs.display) { display in
                // 进度条默认隐藏：检测跑完只提示一下，两秒后自动消失（toast 自带）。
                if let summary = display.completionSummary {
                    appState.showToast(summary)
                }
            }
            .compatibleNavigationDestination(item: $navigationCoordinator.route) { route in
                switch route {
                case .siteManager:
                    SiteManagerReplicaView(viewModel: sourceLibraryViewModel)
                        .environmentObject(container)
                case .sourceDetail(let alias):
                    SourceDetailLoader(alias: alias, library: sourceLibraryViewModel)
                        .environmentObject(container)
                case .meSettings(let initialDestination):
                    MeTabView(
                        viewModel: container.meViewModel,
                        initialDestination: initialDestination,
                        localLibrary: localBookLibrary
                    )
                case .readingHistory:
                    makeReadingHistoryView()
                case .cloudBackup:
                    #if SELF_SIGNED_FULL_ACCESS
                    LocalBackupPage(controller: container.localBackupController)
                    #else
                    CloudBackupPage(viewModel: container.meViewModel, localLibrary: localBookLibrary)
                    #endif
                case .announcement:
                    AnnouncementPage()
                case .about:
                    AboutPage()
                case .shelfGroups:
                    let counts = shelfCounts
                    BookshelfGroupManagerView(
                        selectedShelf: selectedShelf,
                        defaultShelfCount: counts.defaultCount,
                        customShelfCounts: counts.customCounts,
                        onSelectShelf: { shelf in
                            homeMode = .bookshelf
                            selectedShelfRaw = shelf.rawValue
                        },
                        onDeleteGroup: { groupID in
                            await deleteCustomGroup(groupID)
                        }
                    )
                case .search(let query, let scopeID):
                    SearchView(
                        viewModel: searchViewModel,
                        currentSourceID: scopeID ?? discoverViewModel.currentSearchSourceID,
                        initialQuery: query,
                        initialScope: scopeID.map { .single(sourceID: $0, sourceName: sourceDisplayName(for: $0)) },
                        detailFactory: { makeBookDetailView($0) }
                    )
                case .discoverSourcePicker:
                    sourcePickerPage
                case .bookDetail(let sourceID, let detailURL, let bookID):
                    makeBookDetailView(sourceID: sourceID, detailURL: detailURL, bookID: bookID)
                case .chapterList(let sourceID, let detailURL, let bookID):
                    makeChapterListView(sourceID: sourceID, detailURL: detailURL, bookID: bookID)
                case .reader(let bookID, let sourceID, let locator):
                    makeReaderView(bookID: bookID, sourceID: sourceID, locator: locator)
                }
            }
        }
    }

    /// Root ZStack: the navigation shell plus the floating mini-pill and undo layers.
    /// Split out of `body` so each stage stays small enough to type-check.
    private var rootBase: some View {
        ZStack(alignment: .topLeading) {
            // iPad 与 iPhone 共用香色外壳（头部 + 抽屉）：系统分栏侧栏在 iOS 26 竖屏会浮在
            // 内容和阅读器之上，功能又和抽屉重复。
                navigationShell

        let activeMiniPill = AudioBookSessionStore.resolveActiveMiniPill(
            readAloudVisible: readAloudSession.isMiniPillVisible && !readAloudSession.isFullPlayerPresented
                && !miniPillDismissal.isSuppressing(.readAloud),
            readAloudActive: readAloudSession.isMiniPillActivelyPlaying,
            readAloudSequence: readAloudSession.miniPillActivationSequence,
            audioBookVisible: audioBookSession.isMiniPillVisible && !miniPillDismissal.isSuppressing(.audioBook),
            audioBookActive: audioBookSession.isMiniPillActivelyPlaying,
            audioBookSequence: audioBookSession.miniPillActivationSequence
        )
        if activeMiniPill == .readAloud {
            GeometryReader { pillGeo in
                ReadAloudMiniPillBar(
                    sessionStore: readAloudSession,
                    containerSize: pillGeo.size,
                    safeAreaInsets: pillGeo.safeAreaInsets
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .transition(.scale(scale: 0.85).combined(with: .opacity))
                .zIndex(9999)
            }
        } else if activeMiniPill == .audioBook, let activeAudioVM = audioBookSession.activeViewModel {
            GeometryReader { pillGeo in
                AudioBookMiniPillBar(
                    sessionStore: audioBookSession,
                    viewModel: activeAudioVM,
                    containerSize: pillGeo.size,
                    safeAreaInsets: pillGeo.safeAreaInsets
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .transition(.scale(scale: 0.85).combined(with: .opacity))
                .zIndex(9999)
            }
        }
        // 关闭悬浮胶囊后的撤销条（听书 L3）：几秒内可撤销，过时才真正停止听书。
        if let pending = miniPillDismissal.pending {
            GeometryReader { undoGeo in
                ListeningMiniPillUndoBar(pending: pending) {
                    withAnimation(AppMotion.standard) { miniPillDismissal.undo() }
                }
                .padding(.horizontal, AppSpacing.extraLarge)
                .padding(.bottom, max(16, undoGeo.safeAreaInsets.bottom + 12))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .zIndex(9999)
        }
        }
        .onChangeCompat(of: skinStore.revision) { _ in
            // 旧手势的宿主被替换时可能没有 onEnded，根部的 @State 和跨行门禁却还在。
            // 保留当前导航、导入队列、播放和授权会话，仅撤销首页瞬态操作。
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                closeDrawer(animated: false)
                BookshelfSwipeGate.isBlockingDrawer = false
                isBookshelfEditing = false
                pendingBookshelfDeletion = nil
            }
        }
    }

    /// Root base plus the theme, voice-pack and local-file presentation group.
    private var rootDialogs: some View {
        rootBase
        // 主题导入确认页在稳定的根宿主上，关闭后再推进导入队列。
        .sheet(item: $skinStore.pendingImport, onDismiss: skinStore.importPresentationDidDismiss) { request in
            ThemeImportPreviewView(store: skinStore, request: request)
        }
        .sheet(item: Binding(
            get: { voicePackCoordinator.isPresentedInManager ? nil : voicePackCoordinator.pendingImport },
            set: { voicePackCoordinator.pendingImport = $0 }
        )) { pending in
            VoicePackImportPreviewSheet(coordinator: voicePackCoordinator, pending: pending)
        }
        .premiumPaywallSheet(feature: Binding(
            get: { voicePackCoordinator.isPresentedInManager ? nil : voicePackCoordinator.paywallFeature },
            set: { voicePackCoordinator.paywallFeature = $0 }
        ))
        .onChangeCompat(of: voicePackCoordinator.toastMessage) { message in
            guard let message else { return }
            appState.showToast(message)
            voicePackCoordinator.toastMessage = nil
        }
        .onChangeCompat(of: voicePackCoordinator.errorMessage) { message in
            guard let message else { return }
            appState.showToast(message)
            voicePackCoordinator.errorMessage = nil
        }
        // UI 测试：夹具书源是启动后异步导入的。导入完成前不让首页进无障碍树，
        // 否则测试抢在导入前搜索会得到「没有找到匹配结果」（以前共享库里有旧书源，掩盖了这个竞态）。
        .accessibilityHidden(usesAnyUITestFixture && !didCompleteBootstrap)
        // 书源脚本提示的根宿主：登录弹窗关闭后，未显示完的提示（如“登录成功”）在这里继续显示。
        .sheet(isPresented: $showsDocumentImport, onDismiss: {
            // 等文件选择器完全收起再导航，避免书源预览与选择器竞争展示。
            pickedDocuments = []
            shelfImportScope = .all
            // The document picker can still be finishing its dismissal while
            // scenePhase is not active yet. Retry once after it settles.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                processExternalSourceFilesIfNeeded()
            }
        }) {
            LocalDocumentImportPicker(
                allowedContentTypes: {
                    switch shelfImportScope {
                    case .books: return LocalBook.importTypes
                    case .sources: return [.json, .javaScript, SourceExportBuilder.xbsType]
                    case .all: return LocalBook.importTypes + [.javaScript, SourceExportBuilder.xbsType]
                    }
                }(),
                allowsMultipleSelection: true,
                onPick: { result in
                    switch result {
                    case .success(let urls):
                        pickedDocuments = []
                        // Handle here, while the picker still owns its
                        // security-scoped URLs; onDismiss can race with state
                        // propagation for large EPUB files.
                        for url in urls { handleOpenURL(normalizedLocalImportURL(url)) }
                    case .failure(let error): appState.showToast(String(localized: "文件选择失败：\(error.localizedDescription)"))
                    }
                    showsDocumentImport = false
                }, onCancel: { showsDocumentImport = false })
        }
        .sheet(isPresented: $showsChapterRuleImport) {
            if let chapterRuleURL {
                CompatibleNavigationRoot {
                    LocalBookSettingsView(library: container.localBookLibrary, initialRuleURL: chapterRuleURL)
                }
            }
        }
        .sheet(isPresented: $showsWiFiTransfer) {
            LocalWiFiTransferSheet(
                initialTab: .book,
                localLibrary: localBookLibrary
            )
        }
        .alert("本地书籍", isPresented: Binding(get: { localBookLibrary.errorMessage != nil }, set: { if !$0 { localBookLibrary.errorMessage = nil } })) {
            Button("确定", role: .cancel) { localBookLibrary.errorMessage = nil }
        } message: { Text(localBookLibrary.errorMessage ?? "") }
    }

    /// Dialogs plus the full-screen player covers and the source-script toast host.
    private var rootModalHosts: some View {
        rootDialogs
        .task {
            await localBookLibrary.load()
            #if DEBUG
            if isUITesting && ProcessInfo.processInfo.arguments.contains("-ui-test-local-reading-fixture") {
                do { try await AppSkinLocalReadingFixture.seed(into: localBookLibrary) }
                catch { localBookLibrary.errorMessage = "本地阅读测试数据加载失败：\(error.localizedDescription)" }
            }
            #endif
            openPendingSpotlightItem()
            scheduleSpotlightReindex()
        }
        .sourceScriptToastHost(container.sourceScriptToastCenter)
        .fullScreenCover(item: $historyLocalReader, onDismiss: { historyRefreshRevision += 1 }) { presentation in
            localReader(for: presentation)
        }
        .fullScreenCover(isPresented: $readAloudSession.isFullPlayerPresented) {
            AudioBookPlayerModalView(sessionStore: readAloudSession)
                .environmentObject(container)
        }
        .fullScreenCover(isPresented: $audioBookSession.isFullPlayerPresented) {
            if let activeAudioVM = audioBookSession.activeViewModel {
                CompatibleNavigationRoot {
                    AudioBookPlayerView(viewModel: activeAudioVM)
                }
                .environmentObject(container)
            }
        }
    }

    /// Modal hosts plus the one-time bootstrap task.
    private var rootBootstrapTask: some View {
        rootModalHosts
        .task {
                guard !didBootstrap else { return }
                didBootstrap = true
                defer {
                    didCompleteBootstrap = true
                    sharedSources.enable()
                    processExternalSourceFilesIfNeeded()
                    #if DEBUG && targetEnvironment(simulator)
                    if isUITesting, ProcessInfo.processInfo.arguments.contains("-ui-test-external-source-queue") {
                        exerciseExternalSourceQueueFixture()
                    }
                    #endif
                    openPendingSpotlightItem()
                    scheduleStartupAutoResumeIfNeeded()
                    scheduleSpotlightReindex()
                }
                if isUITesting, ProcessInfo.processInfo.arguments.contains("-ui-test-reset-navigation") {
                    // Background/foreground UI cases persist SceneStorage independently
                    // of their isolated databases. Only those fixtures request a reset.
                    rootNavigationPathSnapshot = ""
                } else {
                    navigationCoordinator.restorePath(from: rootNavigationPathSnapshot)
                }
                // 进度修复要扫一遍全部进度行；和首次读书架同时跑，书架不用等它。
                // 修复通常为 0（只修旧版本留下的坏数据），真修了再重读一次书架。
                let sanitizeUseCase = container.sanitizeReadingDataUseCase
                async let repairs = isUITesting ? 0 : sanitizeUseCase.executeCriticalProgressRepairs()
                await bookshelfViewModel.load()
                let criticalProgressRepairCount = await repairs
                if criticalProgressRepairCount > 0 {
                    await bookshelfViewModel.load()
                }
                // 对标安卓 SearchViewModel.init：从书架加载匹配键集合
                searchViewModel.updateBookshelfKeys(from: bookshelfViewModel.books)
                if isUITesting {
                    if usesDiscoverUITestFixture {
                        await loadDiscoverUITestFixture()
                    }
                    if usesReadingUITestFixture {
                        await loadReadingUITestFixture()
                        #if DEBUG
                        let args = ProcessInfo.processInfo.arguments
                        if let index = args.firstIndex(of: "-ui-test-feedback-shelf-count"), index + 1 < args.count,
                           let count = Int(args[index + 1]), (1...40).contains(count) {
                            do {
                                try await C15ReadingFlowFixture.seedFeedbackShelf(count: count, repository: container.progressRepository)
                                await bookshelfViewModel.load()
                            } catch { appState.showToast(String(localized: "反馈测试书架加载失败")) }
                        }
                        #endif
                    }
                    if usesComicUITestFixture {
                        await loadComicUITestFixture()
                    }
                    if usesAliceHouseToastUITestFixture {
                        await loadAliceHouseToastUITestFixture()
                    }
                    searchViewModel.loadHistories()
                    return
                }
                Task { [weak container] in
                    guard let container else { return }
                    #if !SELF_SIGNED_FULL_ACCESS
                    do {
                        // 真装了示例书时 PromoteBookToBookshelfUseCase 会发 bookshelfDidChange 触发重载；
                        // 已装过时什么都没变，不再无条件重载（冷启动多出一次全量加载）。
                        try await container.builtinSampleBooks.installIfNeeded()
                    } catch {
                        container.logger.log("builtin samples failed: \(error.localizedDescription)", category: "bookshelf")
                        appState.showToast(String(localized: "示例书籍安装失败，不影响导入和阅读其他书籍"))
                    }
                    #endif
                    searchViewModel.loadHistories()
                }
                Task { [weak container] in
                    guard let container else { return }
                    let cleanupReport = await container.sanitizeReadingDataUseCase.execute()
                    let combinedReport = ReadingDataCleanupReport(
                        repairedProgressCount: cleanupReport.repairedProgressCount + criticalProgressRepairCount,
                        repairedCacheCount: cleanupReport.repairedCacheCount,
                        removedCacheCount: cleanupReport.removedCacheCount
                    )
                    guard let message = combinedReport.toastMessage else { return }
                    await MainActor.run {
                        appState.showToast(message)
                    }
                }
            }
    }

    /// Bootstrap stage plus the home, navigation and shelf observers.
    private var rootObservers: some View {
        rootBootstrapTask
        .onChangeCompat(of: homeMode) { mode in
            AppHaptics.selection()
            if mode == .bookshelf {
                discoverViewModel.cancelActiveLoads()
            } else {
                isBookshelfEditing = false
                closeDrawer(animated: false)
            }
        }
        // 对标安卓：书架数据变化时同步更新搜索页的 bookshelf 匹配集合
        .onChangeCompat(of: bookshelfViewModel.books.count) { _ in
            searchViewModel.updateBookshelfKeys(from: bookshelfViewModel.books)
        }
        // 书源库变化（删除/导入/启用）后同步刷新发现页书源列表，
        // 否则切换书源里还留着已删除的书源
        .onReceive(sourceLibraryViewModel.$sources.dropFirst()) { _ in
            guard discoverViewModel.hasLoadedSourceCatalog else { return }
            Task {
                await discoverViewModel.refreshSourceCatalog()
            }
        }
        .onChangeCompat(of: discoverViewModel.isSourceSheetPresented) { isPresented in
            guard isPresented else { return }
            guard canOpenDiscoverAction else {
                discoverViewModel.isSourceSheetPresented = false
                return
            }
            pendingDiscoverSourceAlias = discoverViewModel.selectedSource?.alias
            navigationCoordinator.present(.discoverSourcePicker)
        }
        .onChangeCompat(of: navigationCoordinator.route) { _ in
            rootNavigationPathSnapshot = navigationCoordinator.encodedPathSnapshot()
        }
        .onChangeCompat(of: scenePhase) { phase in
            guard phase == .active else { return }
            sharedSources.enable()
            processExternalSourceFilesIfNeeded()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            sharedSources.enable()
            processExternalSourceFilesIfNeeded()
        }
        #if DEBUG && targetEnvironment(simulator)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            guard isUITesting, didCompleteBootstrap else { return }
            if ProcessInfo.processInfo.arguments.contains("-ui-test-home-share-json") {
                exerciseHomeShareFixture()
            } else if ProcessInfo.processInfo.arguments.contains("-ui-test-share-xbs-in-catalog") {
                exerciseCatalogShareFixture()
            }
        }
        #endif
        .onContinueUserActivity(CSSearchableItemActionType) { activity in
            handleSpotlightActivity(activity)
        }
        .onChangeCompat(of: bookshelfViewModel.booksRevision) { _ in
            scheduleSpotlightReindex()
        }
    }

    /// Root observers plus notification and transient toast handlers.
    private var rootNotificationObservers: some View {
        rootObservers
        .onChangeCompat(of: localBookLibrary.books) { _ in
            scheduleSpotlightReindex()
        }
        .sheet(item: $quickGroupMoveTarget) { target in
            BookshelfGroupNameEditor(
                title: String(localized: "新建分组"),
                saveTitle: String(localized: "创建并移入"),
                onSave: { name in try await createGroupAndMove(name: name, target: target) }
            )
        }
        .onAppear { PerfTrace.markOnce("coldStart.rootAppear") }
        .onReceive(NotificationCenter.default.publisher(for: ReaderContentFilterStore.didAutoDisableRulesNotification)) { note in
            guard let names = note.userInfo?["names"] as? [String], !names.isEmpty else { return }
            let message = ReaderContentFilterStore.autoDisabledMessage(names: names)
            withAnimation(AppMotion.standard) { filterRuleToast = message }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard filterRuleToast == message else { return }
                withAnimation(AppMotion.standard) { filterRuleToast = nil }
            }
        }
        .overlay(alignment: .bottom) {
            if let filterRuleToast {
                AppToastBanner(message: filterRuleToast)
                    .padding(.bottom, 28)
                    .padding(.horizontal, 16)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            PerfTrace.mark("memoryWarning")
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            PerfTrace.mark("background")
        }
        .pageLifecycleLog("RootView") {
            "mode=\(homeMode.rawValue) books=\(bookshelfViewModel.books.count) sources=\(discoverViewModel.sources.count)"
        }
    }

    /// Notification handlers plus application-level event observers.
    private var rootEventObservers: some View {
        rootNotificationObservers
        // ★ t7: 接收 JSRuntime 发出的禁用/删除书源通知，执行实际数据库操作
        .onReceive(NotificationCenter.default.publisher(for: .legadoDisableSourceRequested)) { notification in
            appState.handleSourceMutationNotification(
                notification,
                action: .disable,
                container: container,
                sourceLibraryViewModel: sourceLibraryViewModel,
                discoverViewModel: discoverViewModel
            )
        }
        .onReceive(NotificationCenter.default.publisher(for: .legadoDeleteSourceRequested)) { notification in
            appState.handleSourceMutationNotification(
                notification,
                action: .delete,
                container: container,
                sourceLibraryViewModel: sourceLibraryViewModel,
                discoverViewModel: discoverViewModel
            )
        }
        #if !SELF_SIGNED_FULL_ACCESS
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if #available(iOS 16.1, *) { ListeningActivityController.shared.foregrounded() }
        }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .portableBackupDidRestore)) { _ in
            searchViewModel.loadHistories()
            Task { await sourceLibraryViewModel.loadSources() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookshelfDidChange)) { _ in
            #if !SELF_SIGNED_FULL_ACCESS
            container.readingWidgets?.refresh()
            #endif
            bookshelfViewModel.requestReload {
                searchViewModel.updateBookshelfKeys(from: bookshelfViewModel.books)
                container.logger.log(
                    "bookshelfDidChange reloaded books=\(bookshelfViewModel.books.count)",
                    category: "bookshelf"
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .mtskOpenAppDeepLink)) { notification in
            guard let url = notification.object as? URL else { return }
            handleOpenURL(url)
        }
    }

    var body: some View {
        rootEventObservers
        .environment(\.appSkin, skinStore.skin)
        .environment(\.appTheme, skinStore.theme)
        // Observe the selected theme here so controls update without relaunching.
        .tint(skinStore.theme.palette.optional(.appTint))
        .readerSystemStatusBarHost(
            defaultColorScheme: nil,
            isFullPlayerPresented: readAloudSession.isFullPlayerPresented || audioBookSession.isFullPlayerPresented
        )
        .overlay(alignment: .bottomLeading) {
            #if DEBUG
            if ProcessInfo.processInfo.arguments.contains("-ui-test-skin-state") {
                RootSkinStateDiagnosticProbe(
                    bookshelfViewModel: bookshelfViewModel,
                    searchViewModel: searchViewModel,
                    rootObjectIDs: [
                        ObjectIdentifier(bookshelfViewModel), ObjectIdentifier(discoverViewModel),
                        ObjectIdentifier(sourceLibraryViewModel), ObjectIdentifier(searchViewModel),
                        ObjectIdentifier(navigationCoordinator), ObjectIdentifier(appState),
                        ObjectIdentifier(localBookLibrary)
                    ].map { String(describing: $0) },
                    listeningSessionID: String(describing: ObjectIdentifier(readAloudSession))
                )
            }
            #endif
        }
        // Receive documents outside navigation, sheets and the reader's appearance
        // host. A cold handoff must not wait for shelf loading or data repairs.
        .background(SharedSourceWindowAnchor(presenter: sharedSources).frame(width: 1, height: 1).allowsHitTesting(false))
        .onAppear { sharedSources.configure(library: sourceLibraryViewModel) }
        .onOpenURL { handleOpenURL($0) }
        .onReceive(NotificationCenter.default.publisher(for: LocalTXTChapterDefaults.receivedSharedFileNotification)) { note in
            guard let url = note.object as? URL else { return }
            presentChapterRuleImport(from: url)
        }
    }

    private func homeRootPage(screenSize: CGSize, menuWidth: CGFloat, bottomSafeAreaInset: CGFloat) -> some View {
        let counts = shelfCounts
        let themeRevision = skinStore.revision
        let drawerVisible = homeMode == .bookshelf && drawerOffset > 0.5
        return ZStack(alignment: .leading) {
            VStack(spacing: 0) {
                homeHeader(menuWidth: menuWidth, screenWidth: screenSize.width)
                if HomeHeaderAppearanceKind.active.showsHeaderDivider {
                    Divider()
                        .overlay(Color(.separator))
                        .inkHairlineIfRefined()
                }

                ZStack {
                    BookshelfHomePane(
                        viewModel: bookshelfViewModel,
                        localLibrary: localBookLibrary,
                        viewportWidth: screenSize.width,
                        bottomSafeAreaInset: bottomSafeAreaInset,
                        displayMode: bookshelfDisplayMode,
                        selectedShelf: selectedShelf,
                        customGroups: customGroups,
                        isEditing: $isBookshelfEditing,
                        navigationResetRevision: navigationCoordinator.resetRevision,
                        onOpenDiscover: {
                            homeMode = .discover
                        },
                        onShowPrimaryShelf: {
                            selectedShelfRaw = BookshelfShelfSelection.primary.rawValue
                        },
                        onToast: { appState.showToast($0) },
                        onToggleDisplayMode: {
                            bookshelfDisplayModeRaw = (bookshelfDisplayMode == .cover ? BookshelfDisplayMode.list : .cover).rawValue
                        },
                        onImport: { showsDocumentImport = true },
                        onNewShelf: { navigationCoordinator.present(.shelfGroups) },
                        onManageShelf: { navigationCoordinator.present(.shelfGroups) },
                        onImportLocalBooks: {
                            shelfImportScope = .books
                            showsDocumentImport = true
                        },
                        onImportSources: {
                            shelfImportScope = .sources
                            showsDocumentImport = true
                        },
                        onCreateGroupAndMoveOnline: { bookID in
                            quickGroupMoveTarget = .online(bookID)
                        },
                        onCreateGroupAndMoveLocal: { bookID in
                            quickGroupMoveTarget = .local(bookID)
                        },
                        detailFactory: { item, opensSourceSwitch, onSourceSwitchCompleted in
                            makeBookshelfDetailView(
                                item,
                                autoPresentSourceSwitch: opensSourceSwitch,
                                onSourceSwitchCompleted: onSourceSwitchCompleted
                            )
                        },
                        readerFactory: { item, onSourceSwitch in
                            readerDestination(for: item, onSourceSwitch: onSourceSwitch)
                        },
                        opensOutsideNavigation: { item in
                            presentAudioBookIfNeeded(item)
                        },
                        onDelete: { item in
                            pendingBookshelfDeletion = item
                        }
                    )
                    .alert(
                        "从书架删除《\(pendingBookshelfDeletion?.title ?? "")》？",
                        isPresented: Binding(
                            get: { pendingBookshelfDeletion != nil },
                            set: { if !$0 { pendingBookshelfDeletion = nil } }
                        ),
                        presenting: pendingBookshelfDeletion
                    ) { item in
                        Button("取消", role: .cancel) { pendingBookshelfDeletion = nil }
                        Button("删除", role: .destructive) {
                            pendingBookshelfDeletion = nil
                            Task { await bookshelfViewModel.remove(bookID: item.bookID) }
                        }
                    } message: { _ in
                        Text("阅读进度、书签、自定义封面与简介会一起删除，且无法恢复。")
                    }
                    .opacity(homeMode == .bookshelf ? 1 : 0)
                    .accessibilityHidden(homeMode != .bookshelf)
                    .allowsHitTesting(homeMode == .bookshelf && !drawerVisible && !isDrawerHorizontalDrag)

                    if homeMode == .discover {
                        DiscoverView(
                            viewModel: discoverViewModel,
                            bottomSafeAreaInset: bottomSafeAreaInset,
                            onManageSources: { if canOpenDiscoverAction { navigationCoordinator.present(.siteManager) } },
                            onOpenSourceSettings: { if canOpenDiscoverAction { navigationCoordinator.present(.sourceDetail(alias: $0)) } },
                            onSearch: { query, sourceID in presentSearch(query: query, sourceID: sourceID) },
                            detailFactory: { makeBookDetailView($0) }
                        )
                    }
                }
            }
            .frame(width: screenSize.width, height: screenSize.height)
            .background(HomeHeaderAppearanceKind.active.hasTransparentPageBackground ? Color.clear : InkPaper.pageCanvas)
            .modifier(InkDrawerPushEffect(
                progress: homeMode == .bookshelf && menuWidth > 0 ? min(max(drawerOffset / menuWidth, 0), 1) : 0
            ))
            .offset(x: homeMode == .bookshelf ? drawerOffset : 0)

            if drawerVisible {
                // 参考截图里露出的书架是原色（#FAFAFA），香色抽屉不压暗，只拦截点击用来收起（对标 CWMaskView）。
                Color.clear
                    .contentShape(Rectangle())
                    .ignoresSafeArea()
                    .offset(x: drawerOffset)
                    .allowsHitTesting(!isDrawerHorizontalDrag)
                    .onTapGesture {
                        closeDrawer(animated: true)
                    }
                    .accessibilityLabel("关闭菜单")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityIdentifier("root.drawer.dismiss")
                    .transition(.identity)
            }

            DrawerSidebar(
                isCoverMode: bookshelfDisplayMode == .cover,
                selectedShelf: selectedShelf,
                defaultShelfCount: counts.defaultCount,
                customGroups: customGroups,
                customShelfCounts: counts.customCounts,
                revealProgress: menuWidth > 0 ? min(max(drawerOffset / menuWidth, 0), 1) : 1,
                onTapItem: handleDrawerItem
            )
            .frame(width: menuWidth, height: screenSize.height)
            .offset(x: drawerOffset - menuWidth)
            .accessibilityHidden(!drawerVisible)
            .allowsHitTesting(drawerVisible && !isDrawerHorizontalDrag)
        }
        .frame(width: screenSize.width, height: screenSize.height, alignment: .leading)
        .contentShape(Rectangle())
        .modifier(drawerGesture(menuWidth: menuWidth))
        .onAppear {
            syncDrawerState(menuWidth: menuWidth)
        }
        .onChangeCompat(of: menuWidth) { updated in
            syncDrawerState(menuWidth: updated)
        }
        .onChangeCompat(of: isDrawerGestureActive) { active in
            guard !active else { return }
            // SwiftUI can cancel a drag when a child scroll view takes the touch.
            // onEnded is then skipped; never leave the menu at a partial offset.
            Task { @MainActor in
                await Task.yield()
                guard themeRevision == skinStore.revision, !isDrawerGestureActive else { return }
                drawerAxisDecision = .undecided
                drawerDragAnchorX = 0
                guard isDrawerHorizontalDrag else {
                    BookshelfSwipeGate.isDrawerDragging = false
                    return
                }
                let deltaX = drawerOffset - drawerDragStartOffset
                settleDrawer(menuWidth: menuWidth, translation: deltaX, predicted: deltaX)
            }
        }
    }

    @ViewBuilder
    private func homeHeader(menuWidth: CGFloat, screenWidth: CGFloat) -> some View {
        let metrics = RootHomeHeaderMetrics(screenWidth: screenWidth)

        if HomeHeaderAppearanceKind.active.headerStyle == .dengxia {
            dengxiaHomeHeader(metrics: metrics, menuWidth: menuWidth)
        } else if homeMode == .discover {
            discoverHomeHeader(metrics: metrics)
        } else {
            ZStack {
                if HomeHeaderAppearanceKind.active.usesInkControls {
                    InkSegmentedControl(
                        options: HomeMode.allCases.map { (value: $0, title: $0.title) },
                        selection: $homeMode,
                        accessibilityIdentifier: "home.mode.picker",
                        providesSelectionFeedback: false
                    )
                    .frame(width: metrics.modePickerWidth)
                } else {
                    Picker("", selection: $homeMode) {
                        ForEach(HomeMode.allCases) { mode in
                            Text(mode.title)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                                .tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: metrics.modePickerWidth)
                    .accessibilityIdentifier("home.mode.picker")
                }

                HStack(spacing: metrics.iconSpacing) {
                    homeHeaderLeading(metrics: metrics, menuWidth: menuWidth)
                    Spacer()
                    homeHeaderTrailing(metrics: metrics)
                }
            }
            .frame(minHeight: metrics.bookshelfMinHeight)
            .padding(.horizontal, metrics.bookshelfHorizontalPadding)
            .padding(.top, metrics.bookshelfTopPadding)
            .padding(.bottom, metrics.bookshelfBottomPadding)
        }
    }

    @ViewBuilder
    private func discoverHomeHeader(metrics: RootHomeHeaderMetrics) -> some View {
        if HomeHeaderAppearanceKind.active.usesInkControls {
            inkDiscoverHeader(metrics: metrics)
        } else {
            classicDiscoverHeader(metrics: metrics)
        }
    }

    /// 新版发现页顶栏：圆形返回、居中书源名胶囊（点开切换书源）、右侧圆形搜索与登录。
    private func inkDiscoverHeader(metrics: RootHomeHeaderMetrics) -> some View {
        ZStack {
            Button {
                discoverViewModel.isSourceSheetPresented = true
            } label: {
                HStack(spacing: 6) {
                    Text(discoverSourceName.replacingOccurrences(of: "🦁", with: ""))
                        .modifier(InkDiscoverTitleFont())
                        .foregroundStyle(InkPaper.ink)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(InkPaper.inkSecondary)
                }
                .padding(.horizontal, 14)
                .frame(height: 36)
                .background(Capsule(style: .continuous).fill(Self.inkHeaderFill))
                .frame(maxWidth: metrics.discoverTitleMaxWidth)
                .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityLabel("当前书源\(discoverSourceName)，切换书源")
            .accessibilityIdentifier(discoverSourceIdentifier)

            HStack(spacing: 8) {
                inkHeaderCircle("chevron.left", label: String(localized: "返回书架"), identifier: "root.discover.back.button") {
                    guard !isDiscoverBackGuarded(trigger: "button") else { return }
                    homeMode = .bookshelf
                }
                Spacer()
                inkHeaderCircle("magnifyingglass", label: String(localized: "搜索"), identifier: "root.search.button") {
                    presentSearch()
                }
                DiscoverSourceLoginButton(
                    source: discoverViewModel.selectedSource,
                    container: container,
                    viewModel: discoverViewModel,
                    authCoordinator: container.sourceAuthCoordinator
                ) { source in
                    SourceLoginStatusLabel(source: source, iconOnly: true)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(InkPaper.ink)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Self.inkHeaderFill))
                        .contentShape(Rectangle())
                }
            }
        }
        .frame(minHeight: metrics.discoverMinHeight)
        .padding(.horizontal, metrics.discoverHorizontalPadding)
        .padding(.top, metrics.discoverTopPadding)
        .padding(.bottom, metrics.discoverBottomPadding)
        .background(InkPaper.canvas)
    }

    /// 纸墨的顶栏按钮底；灯下不铺底，只留图标和字。
    private static var inkHeaderFill: Color {
        HomeHeaderAppearanceKind.active.headerButtonFill
    }

    /// 灯下顶栏：左菜单、中间「书架 / 发现」胶囊、右搜索；书架和发现两页共用，铺在山水底上。
    private func dengxiaHomeHeader(metrics: RootHomeHeaderMetrics, menuWidth: CGFloat) -> some View {
        HStack(spacing: 0) {
            Button {
                if homeMode != .bookshelf {
                    homeMode = .bookshelf
                    Task { @MainActor in
                        await Task.yield()
                        toggleDrawer(menuWidth: menuWidth)
                    }
                } else {
                    toggleDrawer(menuWidth: menuWidth)
                }
            } label: {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 19, weight: .regular))
                    .foregroundStyle(InkPaper.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityLabel("打开菜单")
            .accessibilityIdentifier("root.drawer.button")
            Spacer(minLength: 8)
            dengxiaModeSwitch
            Spacer(minLength: 8)
            Button { presentSearch() } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(InkPaper.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityLabel("搜索")
            .accessibilityIdentifier("root.search.button")
        }
        .frame(minHeight: 50)
        .padding(.horizontal, 10)
        .padding(.top, 2)
    }

    /// 「书架 / 发现」胶囊：选中项白底轻投影。
    private var dengxiaModeSwitch: some View {
        HStack(spacing: 0) {
            ForEach(HomeMode.allCases) { mode in
                let selected = homeMode == mode
                Button {
                    withAnimation(AppSkinTokens.active.standard.animation) { homeMode = mode }
                } label: {
                    Text(mode.title)
                        .appFont(size: 15, weight: selected ? .medium : .regular)
                        .foregroundStyle(selected ? InkPaper.ink : InkPaper.inkSecondary)
                        .padding(.horizontal, 20)
                        .frame(height: 34)
                        .background {
                            if selected {
                                Capsule().fill(InkPaper.surface)
                                    .shadow(color: .black.opacity(0.10), radius: 1.5, x: 0, y: 1)
                                    .matchedGeometryEffect(id: "dengxia.mode", in: dengxiaModeNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("home.mode.\(mode == .bookshelf ? "bookshelf" : "discover")")
            }
        }
        .padding(3)
        .background(Capsule().fill(InkPaper.surface.opacity(0.6)))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("home.mode.picker")
    }

    private func inkHeaderCircle(_ systemImage: String, label: String, identifier: String,
                                 action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(InkPaper.ink)
                .frame(width: 36, height: 36)
                .background(Circle().fill(Self.inkHeaderFill))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }

    private func classicDiscoverHeader(metrics: RootHomeHeaderMetrics) -> some View {
        ZStack {
            // Center title: the source name as imported.
            Button {
                discoverViewModel.isSourceSheetPresented = true
            } label: {
                Text(discoverSourceName)
                    .appFont(size: metrics.discoverTitleSize, weight: .bold)
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                // Reserve both action areas; the overlaid title must not draw or receive taps there.
                .frame(width: metrics.discoverTitleMaxWidth, height: metrics.touchTarget)
                .clipped()
                .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityLabel("当前书源\(discoverSourceName)，切换书源")
            .accessibilityIdentifier(discoverSourceIdentifier)

            HStack {
                // Left: < 返回
                AppBackButton(title: String(localized: "返回"), tint: AppPalette.navigationTint) {
                    guard !isDiscoverBackGuarded(trigger: "button") else { return }
                    homeMode = .bookshelf
                }
                .accessibilityLabel("返回书架")
                .accessibilityIdentifier("root.discover.back.button")

                Spacer()

                // Right: 搜索  登录
                HStack(spacing: AppSpacing.standard) {
                    Button {
                        presentSearch()
                    } label: {
                        Text("搜索")
                            .appFont(size: 17, weight: .regular)
                            .foregroundStyle(AppPalette.navigationTint)
                            .frame(minHeight: metrics.touchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(AppPressableButtonStyle())
                    .accessibilityLabel("搜索")
                    .accessibilityIdentifier("root.search.button")

                    // 点书源名已经能切换书源，这里放登录入口（原「切换」按钮）。
                    DiscoverSourceLoginButton(
                        source: discoverViewModel.selectedSource,
                        container: container,
                        viewModel: discoverViewModel,
                        authCoordinator: container.sourceAuthCoordinator
                    ) { source in
                        SourceLoginStatusLabel(source: source, iconOnly: true)
                            .font(.system(size: 17, weight: .regular))
                            .foregroundStyle(AppPalette.navigationTint)
                            .frame(minWidth: metrics.touchTarget, minHeight: metrics.touchTarget)
                            .contentShape(Rectangle())
                    }
                }
            }
        }
        .frame(minHeight: metrics.discoverMinHeight)
        .padding(.horizontal, metrics.discoverHorizontalPadding)
        .padding(.top, metrics.discoverTopPadding)
        .padding(.bottom, metrics.discoverBottomPadding)
        .background(Color(.systemBackground))
    }

    @ViewBuilder
    private func homeHeaderLeading(metrics: RootHomeHeaderMetrics, menuWidth: CGFloat) -> some View {
        if homeMode == .bookshelf {
            AppTopBarIconButton(
                systemImage: HomeHeaderAppearanceKind.active.drawerButtonSymbol,
                accessibilityLabel: String(localized: "打开菜单"),
                accessibilityIdentifier: "root.drawer.button",
                iconSize: metrics.folderIconSize
            ) {
                toggleDrawer(menuWidth: menuWidth)
            }
        } else {
            Color.clear
                .frame(width: metrics.touchTarget, height: metrics.touchTarget)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func homeHeaderTrailing(metrics: RootHomeHeaderMetrics, tint: Color = AppPalette.navigationTint) -> some View {
        AppTopBarIconButton(
            systemImage: "magnifyingglass",
            accessibilityLabel: String(localized: "搜索"),
            accessibilityIdentifier: "root.search.button",
            tint: tint,
            iconSize: metrics.actionIconSize
        ) {
            presentSearch()
        }

        if homeMode == .bookshelf {
            Menu {
                Button { showsDocumentImport = true } label: { Label("导入书籍或书源", systemImage: "square.and.arrow.down") }
                Button { showsWiFiTransfer = true } label: { Label("WiFi 传书与字体", systemImage: "wifi") }
                Button { navigationCoordinator.present(.siteManager) } label: { Label("管理书源", systemImage: "globe") }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: metrics.actionIconSize + 1, weight: .regular))
                    .foregroundStyle(tint)
                    .frame(width: metrics.touchTarget, height: metrics.touchTarget)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("导入与书源管理")
            .accessibilityIdentifier("root.siteManager.button")
        }
    }

    private var sourcePickerPage: some View {
        DiscoverSourcePickerView(
            sections: sourcePickerSections.map {
                DiscoverSourcePickerView.Section(id: $0.id, title: $0.title, symbol: Self.sourcePickerSymbol($0.id), sources: $0.sources)
            },
            current: sourcePickerSearchText.isEmpty ? discoverViewModel.selectedSource.map(SourceSummary.init) : nil,
            selectedAlias: pendingDiscoverSourceAlias,
            isSearching: !sourcePickerSearchText.isEmpty
        ) { source in
            pendingDiscoverSourceAlias = source.alias
            // 选中就关页，不等新书源加载完：书源慢时选择页停着不动，用户会去点左上角「<」，
            // 选择页自己关掉的瞬间这一下就落到发现页同一位置的「< 返回」上，直接回了书架。
            sourcePickerClosedAt = ProcessInfo.processInfo.systemUptime
            discoverViewModel.isSourceSheetPresented = false
            navigationCoordinator.dismissPresentedRoute()
            discoverViewModel.startSourceSwitch(source)
        }
        .searchable(text: $sourcePickerSearchText, prompt: String(localized: "搜索名称与 host"))
        .navigationTitle("切换书源")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            pendingDiscoverSourceAlias = discoverViewModel.selectedSource?.alias
        }
        .onDisappear {
            discoverViewModel.isSourceSheetPresented = false
            // 点「<」或左滑关掉也一样记下：保护期从选择页真正离开屏幕时算起。
            sourcePickerClosedAt = ProcessInfo.processInfo.systemUptime
        }
    }

    /// 切换书源页刚关上的一小会儿里，发现页不回书架，见 DiscoverBackGuard。
    /// 挡下时记一行日志，误触回书架这类问题能直接从 app.log 里对上。
    private func isDiscoverBackGuarded(trigger: String) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard let closedAt = sourcePickerClosedAt,
              !DiscoverBackGuard.allowsBack(now: now, pickerClosedAt: closedAt) else { return false }
        container.logger.log(
            "discover back ignored trigger=\(trigger) sincePickerClosed=\(String(format: "%.2f", now - closedAt))s",
            category: "page"
        )
        return true
    }

    private func handleDrawerItem(_ item: DrawerMenuItem) {
        closeDrawer(animated: true)
        switch item {
        case .readingHistory:
            navigationCoordinator.present(.readingHistory)
        case .cloudBackup:
            navigationCoordinator.present(.cloudBackup)
        case .siteManager:
            navigationCoordinator.present(.siteManager)
        case .coverMode:
            isBookshelfEditing = false
            let nextMode: BookshelfDisplayMode = (bookshelfDisplayMode == .cover ? .list : .cover)
            bookshelfDisplayModeRaw = nextMode.rawValue
            appState.showToast(String(localized: "已切换到\(nextMode.title)模式"))
        case .defaultShelf:
            homeMode = .bookshelf
            selectedShelfRaw = BookshelfShelfSelection.primary.rawValue
        case .customShelf(let group):
            homeMode = .bookshelf
            selectedShelfRaw = BookshelfShelfSelection.custom(group.id).rawValue
        case .selectBooks:
            homeMode = .bookshelf
            isBookshelfEditing = true
        case .manageGroups:
            navigationCoordinator.present(.shelfGroups)
        case .announcement:
            navigationCoordinator.present(.announcement)
        case .about:
            navigationCoordinator.present(.about)
        case .settings:
            navigationCoordinator.present(.meSettings(initialDestination: nil))
        }
    }

    @MainActor
    private func createGroupAndMove(name: String, target: QuickGroupMoveTarget) async throws {
        var groups = try BookshelfCustomGroups(json: customGroupsJSON)
        let created = try groups.add(name: name)
        customGroupsJSON = try groups.encoded()
        do {
            switch target {
            case .online(let bookID):
                try await bookshelfViewModel.move(bookID: bookID, toGroupID: created.id)
            case .local(let bookID):
                try await localBookLibrary.move(id: bookID, toGroupID: created.id)
            }
        } catch {
            if var latest = try? BookshelfCustomGroups(json: customGroupsJSON) {
                latest.remove(id: created.id)
                if let restored = try? latest.encoded() { customGroupsJSON = restored }
            }
            throw error
        }
        appState.showToast(String(localized: "已新建「\(created.name)」并移入书籍"))
    }

    @MainActor
    private func deleteCustomGroup(_ groupID: String) async {
        if case .custom(let activeID) = BookshelfShelfSelection(rawValue: selectedShelfRaw),
           activeID == groupID {
            selectedShelfRaw = BookshelfShelfSelection.primary.rawValue
        }
        try? await bookshelfViewModel.clearGroupID(groupID)
        try? await localBookLibrary.clearGroupID(groupID)
    }

    private func handleOpenURL(_ url: URL) {
        #if !SELF_SIGNED_FULL_ACCESS
        if let link = ReadingWidgetLink(url: url) {
            widgetOpeningTask?.cancel()
            pendingWidgetLink = link
            openPendingWidgetItem()
            return
        }
        if url.scheme == "mtsk", url.host == "listening", url.pathComponents.count == 2,
           #available(iOS 16.1, *), let owner = ListeningActivityController.shared.activeOwner(sessionID: url.lastPathComponent) {
            if owner.kind == .audioBook { audioBookSession.openFullPlayer() }
            else { readAloudSession.isFullPlayerPresented = true }
            return
        }
        #endif
        if url.isFileURL {
            guard !externalSourceFiles.contains(where: { $0.url == url }) else { return }
            let access = url.startAccessingSecurityScopedResource()
            if ExternalFileImportKind(fileURL: url) == .chapterRules {
                presentChapterRuleImport(from: url)
                if access { url.stopAccessingSecurityScopedResource() }
                return
            }
            if SharedSourceDocument.accepts(url) {
                sharedSources.configure(library: sourceLibraryViewModel)
                sharedSources.acceptDocument(SharedSourceDocument(url, didAccess: access))
                return
            }
            #if SELF_SIGNED_FULL_ACCESS
            if [LocalBackupArchive.fileExtension, "mtskbackup"].contains(url.pathExtension.lowercased()) {
                sharedSources.enqueueBackup(url, didAccess: access)
                return
            }
            #endif
            guard let kind = ExternalFileImportKind(fileURL: url) else {
                if access { url.stopAccessingSecurityScopedResource() }
                appState.showToast(String(localized: "支持 PDF、EPUB、TXT 书籍、JSON/JS/XBS 书源、TTF/OTF/TTC 字体、XMS 阅读主题、MTSKTHEME 界面主题及语音包。"))
                return
            }
            externalSourceFiles.append((url, access, kind))
            processExternalSourceFilesIfNeeded()
            return
        }
        if VoicePackImportParser.isSupportedVoicePackDeepLink(url) {
            Task { @MainActor in
                await voicePackCoordinator.importFromDeepLink(url)
            }
            return
        }
        let routeKey = (url.host ?? url.pathComponents.dropFirst().first ?? "").lowercased()
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let queryItems = components?.queryItems ?? []
        func queryValue(for keys: [String]) -> String? {
            for key in keys {
                if let item = queryItems.first(where: { $0.name.lowercased() == key.lowercased() }),
                   let value = item.value, !value.isEmpty {
                    return value
                }
            }
            return nil
        }

        switch routeKey {
        case "bookshelf", "shelf":
            homeMode = .bookshelf
            navigationCoordinator.resetPath()
        case "discover":
            homeMode = .discover
            navigationCoordinator.resetPath()
        case "search":
            let query = queryValue(for: ["q", "query", "keyWord", "keyword"])
            let scopeID = queryValue(for: ["source", "sourceID", "scopeID", "scope"])
            presentSearch(query: query, sourceID: scopeID, external: true)
        case "book", "bookdetail", "detail":
            if let sourceID = queryValue(for: ["source", "sourceID"]),
               let detailURL = queryValue(for: ["detailUrl", "url", "detailURL"]) {
                let bookID = queryValue(for: ["bookID", "bookId", "id"])
                navigationCoordinator.present(.bookDetail(sourceID: sourceID, detailURL: detailURL, bookID: bookID))
            }
        case "chapterlist", "toc", "catalog":
            if let sourceID = queryValue(for: ["source", "sourceID"]),
               let detailURL = queryValue(for: ["detailUrl", "url", "detailURL"]) {
                let bookID = queryValue(for: ["bookID", "bookId", "id"])
                navigationCoordinator.present(.chapterList(sourceID: sourceID, detailURL: detailURL, bookID: bookID))
            }
        case "reader", "read":
            if let bookID = queryValue(for: ["bookID", "bookId", "id"]),
               let sourceID = queryValue(for: ["source", "sourceID"]) {
                presentReaderRoute(bookID: bookID, sourceID: sourceID)
            }
        case "import":
            // `mtsk://import?src=https://…/书源.json`：下载、解析，弹出预览由用户确认，不会直接写入。
            guard let src = queryValue(for: ["src", "url"]) else {
                appState.showToast(String(localized: "导入链接缺少书源地址。"))
                return
            }
            let links = SourceQRLinks.parse(url.absoluteString)
            sharedSources.enqueue(links: links.isEmpty ? src : links.joined(separator: "\n"), library: sourceLibraryViewModel)
        case "sources", "site", "site-manager":
            navigationCoordinator.present(.siteManager)
        case "settings":
            navigationCoordinator.present(.meSettings(initialDestination: nil))
        case "reading-history", "reading_history", "history", "footprint":
            navigationCoordinator.present(.readingHistory)
        case "cloudbackup", "cloud-backup", "cloud_backup":
            navigationCoordinator.present(.cloudBackup)
        case "about":
            navigationCoordinator.present(.about)
        case "announcement", "announcements":
            navigationCoordinator.present(.announcement)
        default:
            break
        }
    }

    /// Spotlight 搜索 PR5：系统搜索结果点击后回调。只认 SpotlightBookIdentifier 编码过的
    /// identifier；解不出来（比如书已经被删、或来自其它来源的活动）就提示一下，不静默失败。
    private func handleSpotlightActivity(_ activity: NSUserActivity) {
        pendingSpotlightIdentifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String
        openPendingSpotlightItem()
    }

    #if !SELF_SIGNED_FULL_ACCESS
    private func openPendingWidgetItem() {
        guard didCompleteBootstrap, localBookLibrary.hasLoadedOnce, let link = pendingWidgetLink else { return }
        pendingWidgetLink = nil
        widgetOpeningTask = Task { @MainActor in
            do {
                switch link.library {
                case .local:
                    await localBookLibrary.load()
                    guard !Task.isCancelled else { return }
                    if let book = localBookLibrary.books.first(where: { ReadingWidgetLink.digest($0.id) == link.token }) {
                        audioBookSession.isFullPlayerPresented = false
                        readAloudSession.isFullPlayerPresented = false
                        openLocalBook(bookID: book.id, replacingCurrent: true)
                        return
                    }
                case .online:
                    guard let entry = try await container.progressRepository.widgetEntry(token: link.token) else { break }
                    let item = await container.fetchBookshelfUseCase.itemForResuming(entry)
                    guard !Task.isCancelled else { return }
                    historyLocalOpeningBookID = nil
                    historyLocalReader = nil
                    readAloudSession.isFullPlayerPresented = false
                    if readerDestinationKind(for: item) == .audio {
                        audioBookSession.presentFullPlayer(with: bookshelfViewModel.makeAudioPlayerViewModel(for: item, isInBookshelf: entry.isInBookshelf))
                    } else {
                        audioBookSession.isFullPlayerPresented = false
                        widgetTrialItem = entry.isInBookshelf ? nil : item
                        navigationCoordinator.present(.reader(bookID: entry.bookID, sourceID: item.sourceID, locator: entry.locator))
                    }
                    return
                }
                if !Task.isCancelled { appState.showToast(String(localized: "这本书的阅读记录已移除")) }
            } catch {
                if !Task.isCancelled { appState.showToast(String(localized: "无法读取这本书的进度")) }
            }
        }
    }

    #endif

    private func openPendingSpotlightItem() {
        #if !SELF_SIGNED_FULL_ACCESS
        openPendingWidgetItem()
        #endif
        guard didCompleteBootstrap, localBookLibrary.hasLoadedOnce, let identifier = pendingSpotlightIdentifier else { return }
        pendingSpotlightIdentifier = nil
        if let bookID = SpotlightBookIdentifier.onlineBookID(from: identifier) {
            guard let item = bookshelfViewModel.books.first(where: { $0.bookID == bookID }) else {
                appState.showToast(String(localized: "这本书可能已被移出书架"))
                return
            }
            presentReaderRoute(bookID: item.bookID, sourceID: item.sourceID)
            return
        }
        if let bookID = SpotlightBookIdentifier.localBookID(from: identifier) {
            openLocalBook(bookID: bookID)
        }
    }

    private var hasPendingStartupExternalOpen: Bool {
        if pendingSpotlightIdentifier != nil { return true }
        #if !SELF_SIGNED_FULL_ACCESS
        if pendingWidgetLink != nil || widgetOpeningTask != nil { return true }
        #endif
        return !externalSourceFiles.isEmpty || externalSourceImportTask != nil
    }

    /// 启动自动续读：等启动导航/深链/本地书架都落定后再决定，且只尝试一次。
    private func scheduleStartupAutoResumeIfNeeded() {
        guard autoReadAtLaunch, !didAttemptStartupAutoResume else { return }
        didAttemptStartupAutoResume = true
        Task { @MainActor in
            // 给 SceneStorage 恢复和外部打开留出一拍；期间如果已有路由则不抢。
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard StartupAutoResumePolicy.shouldAttempt(
                enabled: autoReadAtLaunch,
                alreadyAttempted: false,
                hasRestoredNavigation: navigationCoordinator.route != nil || !navigationCoordinator.path.isEmpty,
                hasPendingExternalOpen: hasPendingStartupExternalOpen
            ) else { return }

            await localBookLibrary.load()
            let snapshots = (try? await container.progressRepository.fetchAllProgress(limit: 1)) ?? []
            let localBook: LocalBook?
            do {
                localBook = try await localBookLibrary.lastReadBook()
            } catch {
                localBook = nil
            }
            guard let target = StartupAutoResumePolicy.preferredTarget(
                online: snapshots.first?.entry,
                localBook: localBook
            ) else { return }
            guard navigationCoordinator.route == nil, navigationCoordinator.path.isEmpty,
                  !hasPendingStartupExternalOpen else { return }

            switch target {
            case .online(let bookID, let sourceID, let locator):
                if bookshelfViewModel.books.contains(where: { $0.bookID == bookID }) {
                    presentReaderRoute(bookID: bookID, sourceID: sourceID, locator: locator)
                } else {
                    let sourceType = BookRuntimeKindStore.shared.sourceType(
                        sourceID: sourceID,
                        urls: [locator?.chapterURL].compactMap { $0 }
                    )
                    guard ReaderDestinationKind(sourceType: sourceType) == .text else { return }
                    navigationCoordinator.present(.reader(bookID: bookID, sourceID: sourceID, locator: locator))
                }
            case .local(let bookID):
                openLocalBook(bookID: bookID)
            }
        }
    }

    /// Spotlight 搜索 PR5：书架或本地书库变化后调用；内部自带防抖，连续触发只会在
    /// 最后一次改动后真正索引一次。
    private func scheduleSpotlightReindex() {
        guard didCompleteBootstrap, localBookLibrary.hasLoadedOnce,
              !bookshelfViewModel.isShowingProvisionalBooks else { return }
        SpotlightBookIndexer.shared.scheduleReindex(
            bookshelfItems: bookshelfViewModel.books,
            localBooks: localBookLibrary.books,
            coverStore: container.coverStore
        )
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseHomeShareFixture() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("共享书源 (1).JSON")
        do {
            let data = Data(#"[{"bookSourceName":"主界面分享","bookSourceUrl":"https://home-share.invalid/"}]"#.utf8)
            try data.write(to: url, options: .atomic)
            handleOpenURL(url)
        } catch { appState.showToast(error.localizedDescription) }
    }

    private func exerciseCatalogShareFixture() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("catalog-share.xbs")
        do {
            let json = Data(#"{"目录分享测试":{"sourceName":"目录分享测试","sourceUrl":"https://catalog-share.invalid","sourceType":"text","searchBook":{"validConfig":true,"requestInfo":"https://catalog-share.invalid/search","parserID":"DOM","list":"//li","bookName":"//a/text()","detailUrl":"//a/@href"}}}"#.utf8)
            try XBSEncoder.encode(json).write(to: url, options: .atomic)
            handleOpenURL(url)
        } catch { appState.showToast(error.localizedDescription) }
    }

    private func exerciseExternalSourceQueueFixture() {
        Task { @MainActor in
            guard let link = URL(string: "mtsk://import?src=https%3A%2F%2Fqueue-fail.invalid%2Fsources.json") else { return }
            handleOpenURL(link)
            do {
                let folder = FileManager.default.temporaryDirectory.appendingPathComponent("queue-fixture-\(UUID())", isDirectory: true)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                for index in 1...2 {
                    let url = folder.appendingPathComponent("source-\(index).json")
                    let object = ["bookSourceName": "队列书源\(index)", "bookSourceUrl": "https://queue-book.invalid/\(index)"]
                    try JSONSerialization.data(withJSONObject: object).write(to: url)
                    handleOpenURL(url)
                }
            } catch { appState.showToast(error.localizedDescription) }
        }
    }
    #endif

    /// Some providers hand back a copied EPUB URL without its filename
    /// extension. Recover it from the resource content type before routing.
    private func normalizedLocalImportURL(_ url: URL) -> URL {
        let ext = url.pathExtension.lowercased()
        if ["pdf", "epub", "txt"].contains(ext) { return url }
        guard let contentType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType,
              let preferredExtension = contentType.preferredFilenameExtension else {
            return url
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-import-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let baseName = url.deletingPathExtension().lastPathComponent
        let target = folder.appendingPathComponent(
            (baseName.isEmpty ? "book" : baseName) + "." + preferredExtension
        )
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            try FileManager.default.copyItem(at: url, to: target)
            return target
        } catch {
            return url
        }
    }

    private func processExternalSourceFilesIfNeeded() {
        guard didCompleteBootstrap, externalSourceImportTask == nil, !externalSourceFiles.isEmpty,
              scenePhase == .active || UIApplication.shared.applicationState == .active else { return }
        externalSourceImportTask = Task { @MainActor in
            defer { externalSourceImportTask = nil }
            while let file = externalSourceFiles.first {
                closeDrawer(animated: false)
                let kind = file.kind
                if kind == .chapterRules {
                    let temp = FileManager.default.temporaryDirectory
                        .appendingPathComponent("chapter-rules-\(UUID().uuidString).json")
                    try? FileManager.default.copyItem(at: file.url, to: temp)
                    chapterRuleURL = temp
                    showsChapterRuleImport = true
                } else if kind == .appTheme {
                    // 先确认再安装：确认页会列出主题信息，或把校验问题列出来供复制给 AI。
                    // 读取在后台进行；外部文件的安全访问在本循环末尾才结束，读完前一直有效。
                    await skinStore.readImport(from: file.url)
                } else if kind == .voicePack {
                    appState.showToast("正在解析语音包…")
                    await voicePackCoordinator.importFromFileURL(file.url)
                } else if kind == .appearance {
                    do {
                        let isTheme = file.url.pathExtension.lowercased() == "xms"
                        let result = try await ReaderAppearanceLibrary.shared.importAndSelectSharedFile(file.url)
                        if isTheme {
                            appState.showToast(String(localized: "主题已导入并设为当前阅读主题。"))
                        } else if let font = result.font {
                            appState.showToast(result.isNew ? String(localized: "已导入并应用字体：\(font.title)") : String(localized: "已切换为字体：\(font.title)"))
                        } else {
                            appState.showToast(String(localized: "字体已导入并设为正文字体。"))
                        }
                    } catch { appState.showToast(error.localizedDescription) }
                } else {
                    appState.showToast(String(localized: "正在导入 \(file.url.lastPathComponent)…"))
                    do {
                        let count = localBookLibrary.books.count
                        try await localBookLibrary.importFile(file.url)
                        container.logger.log("local publication import completed format=\(file.url.pathExtension.lowercased()) duplicate=\(localBookLibrary.books.count == count)", category: "storage")
                        homeMode = .bookshelf
                        selectedShelfRaw = BookshelfShelfSelection.primary.rawValue
                        navigationCoordinator.resetPath()
                        appState.showToast(localBookLibrary.books.count == count ? String(localized: "本地书架已存在这本书。") : String(localized: "已导入本地书架，可离线阅读。"))
                    } catch {
                        container.logger.log("local publication import failed: \(error.localizedDescription)", category: "storage", level: .error)
                        let message = "\(file.url.lastPathComponent)：\(error.localizedDescription)"
                        localBookLibrary.errorMessage = [localBookLibrary.errorMessage, message].compactMap { $0 }.joined(separator: "\n")
                        appState.showToast(message)
                    }
                }
                if file.didAccess { file.url.stopAccessingSecurityScopedResource() }
                externalSourceFiles.removeFirst()
            }
        }
    }

    private func presentChapterRuleImport(from url: URL) {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("chapter-rules-\(UUID().uuidString).json")
        try? FileManager.default.copyItem(at: url, to: temp)
        chapterRuleURL = temp
        showsChapterRuleImport = true
    }

    private func syncDrawerState(menuWidth: CGFloat) {
        drawerMenuWidth = menuWidth
        if drawerOffset > menuWidth {
            drawerOffset = menuWidth
        }
        if drawerDragStartOffset > menuWidth {
            drawerDragStartOffset = menuWidth
        }
    }

    private func toggleDrawer(menuWidth: CGFloat) {
        syncDrawerState(menuWidth: menuWidth)
        let target: CGFloat = drawerOffset < menuWidth * 0.5 ? menuWidth : 0
        AppHaptics.light()
        withAnimation(AppMotion.drawer(reduceMotion: reduceMotion)) {
            drawerOffset = target
        }
        drawerDragStartOffset = target
    }

    private func closeDrawer(animated: Bool) {
        if animated {
            withAnimation(AppMotion.drawer(reduceMotion: reduceMotion)) {
                drawerOffset = 0
            }
        } else {
            drawerOffset = 0
        }
        drawerDragStartOffset = 0
        drawerDragAnchorX = 0
        isDrawerHorizontalDrag = false
        drawerAxisDecision = .undecided
        BookshelfSwipeGate.isDrawerDragging = false
    }

    private func drawerGesture(menuWidth: CGFloat) -> BookshelfHorizontalDrag {
        // SwiftUI 与 UIKit 的旧手势都可能在换肤后才收到取消/结束回调。
        let themeRevision = skinStore.revision
        return BookshelfHorizontalDrag(isActive: $isDrawerGestureActive, canBegin: { velocity in
            themeRevision == skinStore.revision && homeMode == .bookshelf && BookshelfDrawerPolicy.classifyDrawerDrag(
                drawerOffset: drawerOffset, translation: velocity,
                isBlockingDrawer: BookshelfSwipeGate.isBlockingDrawer) == .horizontal
        }, onChanged: { value in
                guard themeRevision == skinStore.revision, homeMode == .bookshelf else { return }
                if drawerAxisDecision == .undecided {
                    let decision = BookshelfDrawerPolicy.classifyDrawerDrag(
                        drawerOffset: drawerOffset,
                        translation: value.translation,
                        isBlockingDrawer: BookshelfSwipeGate.isBlockingDrawer
                    )
                    drawerAxisDecision = decision
                    if decision == .horizontal {
                        isDrawerHorizontalDrag = true
                        drawerDragStartOffset = drawerOffset
                        drawerDragAnchorX = value.translation.width
                        BookshelfSwipeGate.isDrawerDragging = true
                    }
                }

                guard drawerAxisDecision == .horizontal, isDrawerHorizontalDrag else { return }
                let deltaX = value.translation.width - drawerDragAnchorX
                let newOffset = drawerDragStartOffset + deltaX
                drawerOffset = min(max(newOffset, 0), menuWidth)
        }, onEnded: { value in
                guard themeRevision == skinStore.revision else { return }
                let wasHorizontal = drawerAxisDecision == .horizontal && isDrawerHorizontalDrag
                let anchorX = drawerDragAnchorX
                drawerAxisDecision = .undecided
                drawerDragAnchorX = 0
                guard homeMode == .bookshelf, wasHorizontal else {
                    isDrawerHorizontalDrag = false
                    BookshelfSwipeGate.isDrawerDragging = false
                    return
                }
                settleDrawer(
                    menuWidth: menuWidth,
                    translation: value.translation.width - anchorX,
                    predicted: value.predictedEndTranslation.width - anchorX
                )
        })
    }

    private func settleDrawer(menuWidth: CGFloat, translation: CGFloat, predicted: CGFloat) {
        let target = BookshelfDrawerPolicy.target(width: menuWidth, start: drawerDragStartOffset,
                                                  translation: translation, predicted: predicted)
        drawerAxisDecision = .undecided
        drawerDragAnchorX = 0
        isDrawerHorizontalDrag = false
        BookshelfSwipeGate.isDrawerDragging = false
        BookshelfSwipeGate.noteHorizontalDragEnded()
        withAnimation(AppMotion.drawer(reduceMotion: reduceMotion)) { drawerOffset = target }
        drawerDragStartOffset = target
    }

    /// Discover is a home mode rather than a pushed navigation destination.
    /// Its edge gesture follows the same route as its existing back button.
    private var discoverBackGesture: some Gesture {
        DragGesture(minimumDistance: 20)
            .onEnded { value in
                guard homeMode == .discover,
                      value.translation.width >= 72,
                      value.translation.width > abs(value.translation.height) * 1.5,
                      !discoverViewModel.isSourceSheetPresented,
                      !container.sourceAuthCoordinator.isPrompting,
                      !isDiscoverBackGuarded(trigger: "edgeSwipe") else { return }
                withAnimation(AppMotion.navigation(reduceMotion: reduceMotion)) {
                    homeMode = .bookshelf
                }
            }
    }

    private func showRootToast(_ message: String) {
        appState.showToast(message)
    }

    private func loadDiscoverUITestFixture() async {
        let fixture = """
        {
          "ui-test-discover": {
            "sourceName": "发现测试书源",
            "sourceUrl": "https://10.255.255.1",
            "sourceType": "text",
            "enable": 1,
            "weight": "100",
            "searchBook": {
              "actionID": "searchBook",
              "parserID": "DOM",
              "host": "https://10.255.255.1",
              "requestInfo": "https://10.255.255.1/search?q=%@keyWord",
              "responseFormatType": "html",
              "list": "//li",
              "bookName": "//a/text()",
              "detailUrl": "//a/@href"
            },
            "bookDetail": {
              "actionID": "bookDetail",
              "parserID": "DOM",
              "host": "https://10.255.255.1",
              "requestInfo": "https://10.255.255.1/book/1",
              "responseFormatType": "html",
              "title": "//h1/text()",
              "chapterListUrl": "//a/@href"
            },
            "chapterList": {
              "actionID": "chapterList",
              "parserID": "DOM",
              "host": "https://10.255.255.1",
              "requestInfo": "https://10.255.255.1/book/1/list",
              "responseFormatType": "html",
              "list": "//a",
              "title": "//text()",
              "url": "//@href"
            },
            "chapterContent": {
              "actionID": "chapterContent",
              "parserID": "DOM",
              "host": "https://10.255.255.1",
              "requestInfo": "https://10.255.255.1/book/1/1",
              "responseFormatType": "html",
              "content": "//div[@id='content']"
            },
            "bookWorld": {
              "category": {
                "actionID": "category",
                "parserID": "DOM",
                "host": "https://10.255.255.1",
                "requestInfo": "https://10.255.255.1/category?page=%@page",
                "responseFormatType": "html",
                "list": "//li",
                "bookName": "//a/text()",
                "detailUrl": "//a/@href",
                "moreKeys": {
                  "legadoDisplayName": "分类",
                  "requestFilters": "[{'key':'cat','title':'分类','items':[{'title':'全部','value':''},{'title':'玄幻','value':'1'},{'title':'奇幻','value':'2'},{'title':'武侠','value':'3'},{'title':'仙侠','value':'4'},{'title':'都市','value':'5'},{'title':'现实','value':'6'},{'title':'军事','value':'7'},{'title':'历史','value':'8'},{'title':'游戏','value':'9'},{'title':'体育','value':'10'},{'title':'科幻','value':'11'},{'title':'诸天无限','value':'12'},{'title':'悬疑','value':'13'},{'title':'轻小说','value':'14'},{'title':'短篇','value':'15'}]},{'key':'size','title':'字数','items':[{'title':'全部','value':''},{'title':'30万字以下','value':'1'},{'title':'30-50万字','value':'2'},{'title':'50-100万字','value':'3'},{'title':'100-200万字','value':'4'},{'title':'200万字以上','value':'5'}]},{'key':'status','title':'状态','items':[{'title':'全部','value':''},{'title':'连载','value':'1'},{'title':'完本','value':'2'}]},{'key':'vip','title':'属性','items':[{'title':'全部','value':''},{'title':'免费','value':'1'},{'title':'VIP','value':'2'}]},{'key':'sign','title':'品质','items':[{'title':'全部','value':''},{'title':'签约作品','value':'1'},{'title':'精品小说','value':'2'}]},{'key':'period','title':'更新','items':[{'title':'更新时间','value':''},{'title':'三日内','value':'1'},{'title':'七日内','value':'2'},{'title':'半月内','value':'3'},{'title':'一月内','value':'4'}]},{'key':'order','title':'排序','items':[{'title':'人气排序','value':''},{'title':'总收藏','value':'1'},{'title':'总字数','value':'2'},{'title':'总推荐票','value':'3'},{'title':'月推荐票','value':'4'},{'title':'周推荐票','value':'5'}]}]"
                }
              },
              "ranking": {
                "actionID": "ranking",
                "parserID": "DOM",
                "host": "https://10.255.255.1",
                "requestInfo": "https://10.255.255.1/ranking?page=%@page",
                "responseFormatType": "html",
                "list": "//li",
                "bookName": "//a/text()",
                "detailUrl": "//a/@href",
                "moreKeys": {
                  "legadoDisplayName": "榜单"
                }
              }
            }
          }
        }
        """

        do {
            let rawJSON: String
            if ProcessInfo.processInfo.arguments.contains("-ui-test-discover-category-index"),
               var sources = try JSONSerialization.jsonObject(with: Data(fixture.utf8)) as? [String: [String: Any]],
               let sample = sources["ui-test-discover"] {
                for index in 1...15 {
                    var source = sample
                    source["sourceName"] = "文本测试来源 \(index)"
                    source["sourceUrl"] = "https://text-\(index).example"
                    sources["ui-test-discover-text-\(index)"] = source
                }
                var audio = sample
                audio["sourceName"] = "音频测试来源"
                audio["sourceUrl"] = "https://audio.example"
                audio["sourceType"] = "audio"
                sources["ui-test-discover-audio"] = audio
                rawJSON = String(decoding: try JSONSerialization.data(withJSONObject: sources), as: UTF8.self)
            } else if ProcessInfo.processInfo.arguments.contains(C15EarlyShelfFixture.argument) {
                rawJSON = C15EarlyShelfFixture.sourceJSON
            } else {
                rawJSON = fixture
            }
            let report = try await container.importSourcesUseCase.execute(rawJSON: rawJSON)
            guard report.failedCount == 0 else {
                throw ReaderError.invalidSource("UI test discover fixture import failed")
            }
            await sourceLibraryViewModel.loadSources()
            await discoverViewModel.loadSourceCatalogIfNeeded()
        } catch {
            container.logger.log(
                "discover UI fixture failed: \(error.localizedDescription)",
                category: "test"
            )
            appState.showToast(String(localized: "发现测试数据加载失败"))
        }
    }

    private func loadComicUITestFixture() async {
        #if DEBUG
        do {
            let report = try await container.importSourcesUseCase.execute(
                rawJSON: C15ComicReaderFixture.sourceJSON
            )
            container.logger.log(
                "comic UI fixture imported=\(report.importedCount) failed=\(report.failedCount)",
                category: "test"
            )
        } catch {
            container.logger.log(
                "comic UI fixture failed: \(error.localizedDescription)",
                category: "test"
            )
        }
        #endif
    }

    private func loadAliceHouseToastUITestFixture() async {
        #if DEBUG
        do {
            let report = try await container.importSourcesUseCase.execute(
                rawJSON: C15AliceHouseToastFixture.sourceJSON
            )
            guard report.failedCount == 0 else {
                throw ReaderError.invalidSource("Alice House toast UI fixture import failed")
            }
            container.logger.log(
                "Alice House toast UI fixture imported=\(report.importedCount) updated=\(report.updatedCount)",
                category: "test"
            )
            await sourceLibraryViewModel.loadSources()
        } catch {
            container.logger.log(
                "Alice House toast UI fixture failed: \(error.localizedDescription)",
                category: "test"
            )
            appState.showToast(String(localized: "重试提示测试数据加载失败"))
        }
        #endif
    }

    private func loadReadingUITestFixture() async {
        #if DEBUG
        do {
            let report = try await container.importSourcesUseCase.execute(
                rawJSON: C15ReadingFlowFixture.sourceJSON
            )
            let reportDetails = report.reports.map { item in
                "\(item.sourceAlias): passed=\(item.passed), errors=\(item.errors.joined(separator: ";")), warnings=\(item.warnings.joined(separator: ";"))"
            }.joined(separator: " | ")
            container.logger.log(
                "reading flow UI fixture report imported=\(report.importedCount) updated=\(report.updatedCount) failed=\(report.failedCount) details=\(reportDetails)",
                category: "test"
            )
            guard report.failedCount == 0 else {
                throw ReaderError.invalidSource("UI test reading fixture import failed")
            }
            if ProcessInfo.processInfo.arguments.contains("-ui-test-widget-trial") {
                try await C15ReadingFlowFixture.seedWidgetTrial(repository: container.progressRepository)
            }
            if ProcessInfo.processInfo.arguments.contains("-ui-test-catalog-cache-marks") {
                try await C15ReadingFlowFixture.cacheSecondChapter(using: container.fetchChapterContentUseCase)
            }
            if ProcessInfo.processInfo.arguments.contains("-ui-test-saved-listening-position") {
                try await C15ReadingFlowFixture.seedSavedListeningPosition(repository: container.readAloudProgressRepository)
            }
            await sourceLibraryViewModel.loadSources()
        } catch {
            container.logger.log(
                "reading flow UI fixture failed: \(error.localizedDescription)",
                category: "test"
            )
            appState.showToast(String(localized: "阅读闭环测试数据加载失败"))
        }
        #endif
    }

    private var canOpenDiscoverAction: Bool {
        !container.sourceAuthCoordinator.isPrompting && navigationCoordinator.route == nil
    }

    private func presentSearch(query: String? = nil, sourceID: String? = nil, external: Bool = false) {
        // A second tap during presentation must not reset an active search or
        // tear down discovery underneath a pending login. Keep deep links intact.
        guard external || canOpenDiscoverAction else { return }
        discoverViewModel.cancelActiveLoads()
        let effectiveSourceID: String?
        if let sourceID, !sourceID.isEmpty {
            effectiveSourceID = sourceID
        } else if homeMode == .discover, let currentID = discoverViewModel.selectedSource?.id, !currentID.isEmpty {
            effectiveSourceID = currentID
        } else {
            effectiveSourceID = nil
        }
        if let effectiveSourceID {
            searchViewModel.prepareForPresentation(
                sourceID: effectiveSourceID,
                sourceName: sourceDisplayName(for: effectiveSourceID)
            )
        } else {
            searchViewModel.prepareForPresentation(source: nil)
        }
        navigationCoordinator.present(.search(query: query, scopeID: effectiveSourceID))
    }

    private func sourceMatchesPickerQuery(_ source: SourceSummary) -> Bool {
        let query = sourcePickerSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }

        let haystacks = [
            source.name,
            source.sourceURL,
            source.alias
        ]
        let normalizedQuery = query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return haystacks.contains {
            $0.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                .contains(normalizedQuery)
        }
    }

    private func normalizedSourceType(_ source: SourceSummary) -> String {
        source.sourceType
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    private func makeBookDetailView(
        _ item: SearchBookItem,
        preferredBookID: String? = nil,
        autoPresentSourceSwitch: Bool = false,
        onSourceSwitchCompleted: ((PreparedSourceSwitch) -> Void)? = nil
    ) -> BookDetailView {
        BookDetailView(
            viewModel: BookDetailViewModel(
                item: item,
                searchBooksUseCase: container.searchBooksUseCase,
                fetchBookDetailUseCase: container.fetchBookDetailUseCase,
                fetchChapterListUseCase: container.fetchChapterListUseCase,
                fetchChapterContentUseCase: container.fetchChapterContentUseCase,
                saveReadingProgressUseCase: container.saveReadingProgressUseCase,
                progressRepository: container.progressRepository,
                bookExtraRepository: container.bookExtraRepository,
                removeBookFromBookshelfUseCase: container.removeBookFromBookshelfUseCase,
                sourceRepository: container.sourceRepository,
                switchBookSourceUseCase: container.switchBookSourceUseCase,
                commitPreparedSourceSwitchUseCase: container.commitPreparedSourceSwitchUseCase,
                preferredBookID: preferredBookID,
                appLogger: container.logger,
                comicProgressRepository: container.comicReadingProgressRepository
            ),
            autoPresentSourceSwitch: autoPresentSourceSwitch,
            onSourceSwitchCompleted: onSourceSwitchCompleted
        )
    }

    private func makeBookDetailView(
        sourceID: String,
        detailURL: String,
        bookID: String? = nil
    ) -> BookDetailView {
        let name = sourceDisplayName(for: sourceID)
        let placeholderItem = SearchBookItem(
            sourceID: sourceID,
            sourceName: name,
            sourceType: nil,
            weight: 0,
            bookName: "书籍详情",
            author: nil,
            detailUrl: detailURL,
            url: detailURL,
            cover: nil,
            desc: nil,
            category: nil,
            status: nil,
            lastChapterTitle: nil,
            wordCount: nil
        )
        return makeBookDetailView(placeholderItem, preferredBookID: bookID)
    }

    private func makeChapterListView(
        sourceID: String,
        detailURL: String,
        bookID: String?
    ) -> ChapterListView {
        let name = sourceDisplayName(for: sourceID)
        let resolvedBookID = bookID ?? "\(sourceID)::\(detailURL)"
        let shelfItem = bookshelfViewModel.books.first { $0.bookID == resolvedBookID }
        let sourceType = BookRuntimeKindStore.shared.sourceType(sourceID: sourceID, urls: [detailURL])
            ?? shelfItem?.sourceType ?? sourceLibraryViewModel.sources.first { $0.alias == sourceID }?.sourceType
        let detail = BookDetailModel(
            sourceID: sourceID,
            sourceName: name,
            title: shelfItem?.title ?? String(localized: "目录"),
            author: shelfItem?.author,
            cover: shelfItem?.coverURL,
            chapterListUrl: detailURL,
            url: shelfItem?.detailURL ?? detailURL
        )
        let vm = ChapterListViewModel(
            detail: detail,
            bookID: resolvedBookID,
            sourceType: sourceType ?? "",
            isPersistedBookshelfEntry: shelfItem != nil,
            fetchChapterListUseCase: container.fetchChapterListUseCase,
            searchBooksUseCase: container.searchBooksUseCase,
            fetchBookDetailUseCase: container.fetchBookDetailUseCase,
            fetchChapterContentUseCase: container.fetchChapterContentUseCase,
            saveReadingProgressUseCase: container.saveReadingProgressUseCase,
            progressRepository: container.progressRepository,
            bookExtraRepository: container.bookExtraRepository,
            switchBookSourceUseCase: container.switchBookSourceUseCase,
            appLogger: container.logger,
            commitPreparedSourceSwitchUseCase: container.commitPreparedSourceSwitchUseCase
        )
        return ChapterListView(viewModel: vm)
    }

    @ViewBuilder
    private func makeReaderView(
        bookID: String,
        sourceID: String,
        locator: ReaderLocator?
    ) -> some View {
        if let item = bookshelfViewModel.books.first(where: { $0.bookID == bookID }) {
            readerDestination(for: item, onSourceSwitch: { routedReaderSourceSwitchItem = item })
                .compatibleNavigationDestination(item: $routedReaderSourceSwitchItem) { switching in
                    makeBookshelfDetailView(switching, autoPresentSourceSwitch: true) { prepared in
                        routedReaderSourceSwitchItem = nil
                        Task { @MainActor in
                            await bookshelfViewModel.load()
                            guard bookshelfViewModel.books.contains(where: { $0.bookID == prepared.targetBookID }) else { return }
                            presentReaderRoute(bookID: prepared.targetBookID, sourceID: prepared.targetSourceID)
                        }
                    }
                }
        } else if let item = widgetTrialItem, item.bookID == bookID {
            readerDestination(for: item, isInBookshelf: false)
        } else {
            let chapterURL = locator?.chapterURL ?? ""
            let chapterTitle = locator?.chapterTitle ?? String(localized: "正文")
            let chapterIndex = locator?.chapterIndex ?? 0
            let chapter = ChapterItem(
                sourceID: sourceID,
                title: chapterTitle,
                url: chapterURL,
                detailUrl: ReadingDataHealth.detailURL(from: bookID),
                bookUrl: ReadingDataHealth.detailURL(from: bookID),
                index: chapterIndex
            )
            let detailURL = ReadingDataHealth.detailURL(from: bookID)
            let isBookshelf = bookshelfViewModel.books.contains(where: { $0.bookID == bookID })
            let vm = ReaderViewModel(
                bookID: bookID,
                bookTitle: chapterTitle,
                bookDetailURL: detailURL,
                chapter: chapter,
                chapterListLoader: { forceRefresh, refreshContext in
                    guard let detailURL else { return [] }
                    let context = ["bookUrl": detailURL, "url": detailURL]
                    let detail = try await container.fetchBookDetailUseCase.execute(
                        sourceID: sourceID, detailURL: detailURL, book: context).0
                    let tocURL = preferredChapterListURL(for: detail, fallback: detailURL)
                    var tocContext = context
                    tocContext["tocUrl"] = tocURL
                    tocContext["chapterListUrl"] = tocURL
                    tocContext["bookName"] = detail.displayTitle
                    return try await container.fetchChapterListUseCase.execute(
                        sourceID: sourceID, chapterListURL: tocURL, forceRefresh: forceRefresh,
                        refreshContext: refreshContext, bookContext: tocContext).0
                },
                searchBooksUseCase: container.searchBooksUseCase,
                fetchBookDetailUseCase: container.fetchBookDetailUseCase,
                fetchChapterListUseCase: container.fetchChapterListUseCase,
                fetchChapterContentUseCase: container.fetchChapterContentUseCase,
                saveReadingProgressUseCase: container.saveReadingProgressUseCase,
                progressRepository: container.progressRepository,
                bookExtraRepository: container.bookExtraRepository,
                restoreSavedProgress: true,
                isPersistedBookshelfEntry: isBookshelf,
                switchBookSourceUseCase: container.switchBookSourceUseCase,
                commitPreparedSourceSwitchUseCase: container.commitPreparedSourceSwitchUseCase
            )
            ReaderView(viewModel: vm)
        }
    }

    @ViewBuilder
    private func makeReadingHistoryView() -> some View {
        ReadingHistoryView(
            viewModel: ReadingHistoryViewModel(
                progressRepository: container.progressRepository,
                sourceRepository: container.sourceRepository,
                bookExtraRepository: container.bookExtraRepository,
                localBookLibrary: localBookLibrary
            ),
            onOpenBook: { item in
                openReadingHistoryItem(item)
            },
            onOpenDetail: { item in
                openReadingHistoryDetail(item)
            },
            refreshRevision: historyRefreshRevision
        )
        .compatibleNavigationDestination(item: $historyTrialReaderItem) { item in
            makeHistoryTrialReaderView(for: item)
        }
        .compatibleNavigationDestination(item: $historyDetailItem) { item in
            makeHistoryDetailView(for: item)
        }
    }

    private func localReader(for presentation: HistoryLocalReaderPresentation) -> some View {
        Group {
            if presentation.isComic {
                LocalComicReaderView(book: presentation.book, library: localBookLibrary)
            } else {
                LocalBookReaderView(
                    book: presentation.book,
                    library: localBookLibrary,
                    epubSpineLayout: presentation.epubSpineLayout
                )
            }
        }
        .environment(\.bookCloseAction, BookCloseAction {
            historyLocalReader = nil
            return true
        })
        .readerSystemStatusBarHost(defaultColorScheme: nil)
    }

    private func openReadingHistoryItem(_ item: ReadingHistoryItem) {
        switch item.origin {
        case .online(let bookID, let sourceID, _, let detailURL, let chapterURL, _, let locator):
            if bookshelfViewModel.books.contains(where: { $0.bookID == bookID }) {
                presentReaderRoute(bookID: bookID, sourceID: sourceID, locator: locator)
                return
            }
            let resolvedSourceType = BookRuntimeKindStore.shared.sourceType(
                sourceID: sourceID,
                urls: [detailURL, chapterURL].compactMap { $0 }
            ) ?? item.sourceType
            let kind = ReaderDestinationKind(sourceType: resolvedSourceType)
            if kind == .text, !chapterURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                historyTrialReaderItem = item
            } else if let resolvedDetail = detailURL ?? ReadingDataHealth.detailURL(from: bookID),
                      !resolvedDetail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                historyDetailItem = item
            } else {
                appState.showToast(String(localized: "该记录缺少章节或详情链接，无法打开"))
            }

        case .local(let bookID, _):
            openLocalBook(bookID: bookID)
        }
    }

    /// Spotlight 搜索 PR5：原来只在"阅读足迹"的 `.local` 分支里内联；现在搜索结果点击
    /// 也要走同一条打开逻辑，抽成独立方法，两处共用、行为不变。
    private func openLocalBook(bookID: String, replacingCurrent: Bool = false) {
        guard let book = localBookLibrary.books.first(where: { $0.id == bookID }) else {
            appState.showToast(String(localized: "本地书籍已被移除"))
            return
        }
        if replacingCurrent { historyLocalOpeningBookID = nil }
        else if historyLocalOpeningBookID != nil || historyLocalReader != nil { return }
        guard book.format == .epub else {
            historyLocalReader = HistoryLocalReaderPresentation(
                book: book,
                epubSpineLayout: .unknown,
                isComic: false
            )
            return
        }
        let preference = UserDefaults.standard.object(forKey: book.originalEPUBPreferenceKey) as? Bool
        let root = LocalBookReaderView.contentRoot(for: book, in: localBookLibrary)
        historyLocalOpeningBookID = book.id
        Task {
            let (layout, isComic) = await Task.detached(priority: .userInitiated) {
                let layout = (try? EPUBPublicationParser.spineLayout(in: root)) ?? .unknown
                let isComic = preference != true && !layout.containsFixedPage && LocalComicPages.isComic(book, root: root)
                return (layout, isComic)
            }.value
            guard historyLocalOpeningBookID == bookID else { return }
            historyLocalOpeningBookID = nil
            historyLocalReader = HistoryLocalReaderPresentation(
                book: book,
                epubSpineLayout: layout,
                isComic: isComic
            )
        }
    }

    private func openReadingHistoryDetail(_ item: ReadingHistoryItem) {
        guard case .online(let bookID, _, _, let detailURL, _, _, _) = item.origin else { return }
        if let bookshelfItem = bookshelfViewModel.books.first(where: { $0.bookID == bookID }) {
            let resolvedDetail = bookshelfItem.detailURL ?? detailURL ?? ReadingDataHealth.detailURL(from: bookID)
            guard let resolvedDetail, !resolvedDetail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                appState.showToast(String(localized: "该书籍缺少详情链接"))
                return
            }
            historyDetailItem = item
            return
        }
        guard let resolvedDetail = detailURL ?? ReadingDataHealth.detailURL(from: bookID),
              !resolvedDetail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            appState.showToast(String(localized: "该记录缺少详情链接"))
            return
        }
        historyDetailItem = item
    }

    @ViewBuilder
    private func makeHistoryTrialReaderView(for item: ReadingHistoryItem) -> some View {
        if case .online(let bookID, let sourceID, _, let detailURL, let chapterURL, let chapterTitle, let locator) = item.origin {
            let resolvedDetailURL = detailURL ?? ReadingDataHealth.detailURL(from: bookID)
            let chapter = ChapterItem(
                sourceID: sourceID,
                title: chapterTitle.isEmpty ? String(localized: "正文") : chapterTitle,
                url: chapterURL,
                detailUrl: resolvedDetailURL,
                bookUrl: resolvedDetailURL,
                index: locator?.chapterIndex ?? 0
            )
            let isBookshelf = bookshelfViewModel.books.contains(where: { $0.bookID == bookID })
            let vm = ReaderViewModel(
                bookID: bookID,
                bookTitle: item.title,
                bookAuthor: item.author == String(localized: "未知作者") ? nil : item.author,
                bookCoverURL: item.coverURL,
                bookDetailURL: resolvedDetailURL,
                sourceType: item.sourceType ?? "text",
                chapter: chapter,
                chapterListLoader: { forceRefresh, refreshContext in
                    guard let resolvedDetailURL else { return [] }
                    let context = ["bookUrl": resolvedDetailURL, "url": resolvedDetailURL]
                    let detail = try await container.fetchBookDetailUseCase.execute(
                        sourceID: sourceID, detailURL: resolvedDetailURL, book: context).0
                    let tocURL = preferredChapterListURL(for: detail, fallback: resolvedDetailURL)
                    var tocContext = context
                    tocContext["tocUrl"] = tocURL
                    tocContext["chapterListUrl"] = tocURL
                    tocContext["bookName"] = detail.displayTitle
                    return try await container.fetchChapterListUseCase.execute(
                        sourceID: sourceID, chapterListURL: tocURL, forceRefresh: forceRefresh,
                        refreshContext: refreshContext, bookContext: tocContext).0
                },
                searchBooksUseCase: container.searchBooksUseCase,
                fetchBookDetailUseCase: container.fetchBookDetailUseCase,
                fetchChapterListUseCase: container.fetchChapterListUseCase,
                fetchChapterContentUseCase: container.fetchChapterContentUseCase,
                saveReadingProgressUseCase: container.saveReadingProgressUseCase,
                progressRepository: container.progressRepository,
                bookExtraRepository: container.bookExtraRepository,
                restoreSavedProgress: true,
                isPersistedBookshelfEntry: isBookshelf,
                switchBookSourceUseCase: container.switchBookSourceUseCase,
                commitPreparedSourceSwitchUseCase: container.commitPreparedSourceSwitchUseCase
            )
            ReaderView(viewModel: vm)
        }
    }

    @ViewBuilder
    private func makeHistoryDetailView(for item: ReadingHistoryItem) -> some View {
        if case .online(let bookID, let sourceID, let sourceName, let detailURL, _, let chapterTitle, _) = item.origin {
            if let bookshelfItem = bookshelfViewModel.books.first(where: { $0.bookID == bookID }) {
                makeBookshelfDetailView(bookshelfItem, autoPresentSourceSwitch: false)
            } else {
                let resolvedDetailURL = detailURL ?? ReadingDataHealth.detailURL(from: bookID) ?? ""
                let searchItem = SearchBookItem(
                    sourceID: sourceID,
                    sourceName: sourceName,
                    sourceType: item.sourceType,
                    weight: 0,
                    bookName: item.title,
                    author: item.author == String(localized: "未知作者") ? nil : item.author,
                    detailUrl: resolvedDetailURL,
                    url: resolvedDetailURL,
                    cover: item.coverURL,
                    desc: nil,
                    category: nil,
                    status: nil,
                    lastChapterTitle: chapterTitle.isEmpty ? nil : chapterTitle,
                    wordCount: nil
                )
                makeBookDetailView(searchItem, preferredBookID: bookID)
            }
        }
    }

    private func readerDestinationKind(for item: BookshelfItemViewData) -> ReaderDestinationKind {
        ReaderDestinationKind(sourceType: BookRuntimeKindStore.shared.sourceType(
            sourceID: item.sourceID, urls: [item.detailURL]
        ) ?? item.sourceType)
    }

    /// 有声书统一由根视图全屏呈现（与悬浮球、详情页、目录同一入口）。返回 false 时照常推阅读页。
    private func presentAudioBookIfNeeded(_ item: BookshelfItemViewData) -> Bool {
        guard readerDestinationKind(for: item) == .audio else { return false }
        audioBookSession.presentFullPlayer(with: bookshelfViewModel.makeAudioPlayerViewModel(for: item))
        return true
    }

    /// 应用内跳转到阅读器：有声书改为全屏播放器，其余照常走 `.reader` 路由。
    private func presentReaderRoute(bookID: String, sourceID: String, locator: ReaderLocator? = nil) {
        if let item = bookshelfViewModel.books.first(where: { $0.bookID == bookID }),
           presentAudioBookIfNeeded(item) {
            return
        }
        navigationCoordinator.present(.reader(bookID: bookID, sourceID: sourceID, locator: locator))
    }

    @ViewBuilder
    private func readerDestination(
        for item: BookshelfItemViewData,
        isInBookshelf: Bool = true,
        onSourceSwitch: (() -> Void)? = nil
    ) -> some View {
        switch readerDestinationKind(for: item) {
        case .audio:
            // 兜底：书架、详情、目录和链接都已改走全屏播放器，只有直接恢复的 `.reader` 路由会落到这里。
            StableViewModelHost(make: {
                audioBookSession.resolveSession(
                    with: bookshelfViewModel.makeAudioPlayerViewModel(for: item, isInBookshelf: isInBookshelf)
                )
            }) {
                AudioBookPlayerView(viewModel: $0)
            }
            .id(item.bookID)
        case .comic:
            ComicReaderBootstrapView(
                context: ComicLaunchContext(bookshelfItem: item),
                container: container,
                bookshelfItem: item,
                onRequestSourceSwitch: onSourceSwitch
            )
        case .video:
            BookshelfVideoReaderView(item: item, container: container, bookshelfViewModel: bookshelfViewModel, isInBookshelf: isInBookshelf)
        case .text:
            StableViewModelHost(make: { bookshelfViewModel.makeReaderViewModel(for: item, isInBookshelf: isInBookshelf) }) {
                ReaderView(viewModel: $0)
            }
            .id(item.bookID)
        }
    }

    @ViewBuilder
    private func makeBookshelfDetailView(
        _ item: BookshelfItemViewData,
        autoPresentSourceSwitch: Bool,
        onSourceSwitchCompleted: ((PreparedSourceSwitch) -> Void)? = nil
    ) -> some View {
        if let searchItem = item.asSearchBookItem(sourceName: sourceDisplayName(for: item.sourceID)) {
            makeBookDetailView(
                searchItem,
                preferredBookID: item.bookID,
                autoPresentSourceSwitch: autoPresentSourceSwitch,
                onSourceSwitchCompleted: onSourceSwitchCompleted
            )
        } else {
            Text("这本书缺少详情地址，暂时无法打开详情或换源。")
                .appFont(size: 15)
                .foregroundStyle(.secondary)
                .padding()
        }
    }

    private func sourceDisplayName(for sourceID: String) -> String {
        if let name = sourceLibraryViewModel.sources.first(where: { $0.alias == sourceID })?.name,
           !name.isEmpty {
            return name
        }
        if let name = discoverViewModel.sources.first(where: { $0.alias == sourceID })?.name,
           !name.isEmpty {
            return name
        }
        return sourceID
    }
}

// MARK: - Helper Functions

/// 目的地的 view model 只在首次出现时创建一次。父视图每次刷新都会重新求值导航目的地，
/// 直接在闭包里 make 会反复构造：文字阅读每次都要按缓存目录重新定位章节；
/// 有声书页面用 @ObservedObject 持有，会被换成一个没在播放的新播放器。
private struct StableViewModelHost<Model: ObservableObject, Content: View>: View {
    @StateObject private var model: Model
    private let content: (Model) -> Content

    init(make: @escaping () -> Model, @ViewBuilder content: @escaping (Model) -> Content) {
        _model = StateObject(wrappedValue: make())
        self.content = content
    }

    var body: some View { content(model) }
}

/// 书架保存的是书源别名；与请求执行路径一样解析出书源（网页兜底地址、Cookie 分区），再打开原生播放页。
private struct BookshelfVideoReaderView: View {
    let item: BookshelfItemViewData
    let container: DependencyContainer
    let bookshelfViewModel: BookshelfViewModel
    var isInBookshelf = true
    @State private var playerViewModel: VideoPlayerViewModel?

    var body: some View {
        Group {
            if let playerViewModel {
                VideoPlayerView(viewModel: playerViewModel)
            } else {
                ProgressView("正在打开视频…")
            }
        }
        .task(id: item) {
            guard playerViewModel == nil else { return }
            let source = try? await container.sourceRepository.resolveBookSource(alias: item.sourceID)
            guard !Task.isCancelled else { return }
            let route = VideoReaderRoute(
                title: item.title,
                sourceURL: item.detailURL,
                baseURL: source?.normalized.sourceUrl,
                coverURL: item.coverURL ?? item.localCoverPath,
                sourceKey: source?.cookiePartitionKey
            )
            playerViewModel = bookshelfViewModel.makeVideoPlayerViewModel(
                for: item,
                sourceRepository: container.sourceRepository,
                webFallback: route,
                isInBookshelf: isInBookshelf
            )
        }
    }
}

// MARK: - View Extensions

extension View {
    @ViewBuilder
    func compatibleNavigationDestination<Item, Destination: View>(
        item: Binding<Item?>,
        @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        if #available(iOS 16.0, *) {
            self.navigationDestination(
                isPresented: Binding(
                    get: { item.wrappedValue != nil },
                    set: { isPresented in
                        if !isPresented {
                            item.wrappedValue = nil
                        }
                    }
                )
            ) {
                if let value = item.wrappedValue {
                    destination(value)
                } else {
                    EmptyView()
                }
            }
        } else {
            self.background(
                NavigationLink(
                    destination: Group {
                        if let value = item.wrappedValue {
                            destination(value)
                        } else {
                            EmptyView()
                        }
                    },
                    isActive: Binding(
                        get: { item.wrappedValue != nil },
                        set: { isPresented in
                            if !isPresented {
                                item.wrappedValue = nil
                            }
                        }
                    )
                ) {
                    EmptyView()
                }
                .allowsHitTesting(false)
                .frame(width: 0, height: 0)
                .opacity(0)
            )
        }
    }

    @ViewBuilder
    func hidesTabBarOnPush() -> some View {
        if #available(iOS 16.0, *) {
            toolbar(.hidden, for: .tabBar)
        } else {
#if canImport(UIKit)
            background(
                LegacyTabBarVisibilityBridge(hidden: true)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
            )
#else
            self
#endif
        }
    }

    @ViewBuilder
    func hidesNavigationBarCompat(
        _ hidden: Bool = true,
        allowsBackGesture: Bool = true,
        onInterceptedBack: (() -> Void)? = nil,
        isNavigationRoot: Bool = false,
        onBodySwipeBack: (() -> Void)? = nil
    ) -> some View {
        // 栈底页没有可返回的地方，照旧真隐藏：它的安全区会随首页内容自己变，透明栏的高度校正跟不住。
        if #available(iOS 26.0, *), hidden, !isNavigationRoot {
            // iOS 26 起栏一隐藏（或藏掉返回键），系统返回手势（边缘与正文左侧）就收不到触摸，左滑返回整页失效。
            // 栏和返回键都留着但看不见：NavigationBackGesture 把栏调成全透明、不接触摸，并把栏占的高度退回给页面。
            toolbar(.visible, for: .navigationBar)
                .toolbarBackground(.hidden, for: .navigationBar)
                .scrollEdgeEffectHidden(true, for: .top)
                .background {
                    navigationBackGesture(isEnabled: allowsBackGesture, onInterceptedBack: onInterceptedBack,
                                          keepsInvisibleBar: true,
                                          onBodySwipeBack: onBodySwipeBack)
                }
        } else if #available(iOS 16.0, *) {
            toolbar(hidden ? .hidden : .visible, for: .navigationBar)
                .background {
                    navigationBackGesture(isEnabled: allowsBackGesture, onInterceptedBack: onInterceptedBack,
                                          onBodySwipeBack: onBodySwipeBack)
                }
        } else {
            navigationBarHidden(hidden)
                .background {
                    navigationBackGesture(isEnabled: allowsBackGesture, onInterceptedBack: onInterceptedBack,
                                          onBodySwipeBack: onBodySwipeBack)
                }
        }
    }

    @ViewBuilder
    private func navigationBackGesture(isEnabled: Bool, onInterceptedBack: (() -> Void)?,
                                       keepsInvisibleBar: Bool = false,
                                       onBodySwipeBack: (() -> Void)? = nil) -> some View {
        #if canImport(UIKit)
        NavigationBackGesture(isEnabled: isEnabled, onInterceptedBack: onInterceptedBack,
                              keepsInvisibleBar: keepsInvisibleBar,
                              onBodySwipeBack: onBodySwipeBack)
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        #endif
    }

    @ViewBuilder
    func onChangeCompat<Value: Equatable>(
        of value: Value,
        perform action: @escaping (Value) -> Void
    ) -> some View {
        if #available(iOS 17.0, *) {
            onChange(of: value) { _, newValue in
                action(newValue)
            }
        } else {
            onChange(of: value) { newValue in
                action(newValue)
            }
        }
    }
}

#if canImport(UIKit)
private struct LegacyTabBarVisibilityBridge: UIViewRepresentable {
    let hidden: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        guard hidden, let tabBarController = uiView.nearestTabBarController else {
            return
        }
        context.coordinator.apply(tabBarController)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.release()
    }

    final class Coordinator {
        private weak var tabBarController: UITabBarController?
        private var isActive = false

        func apply(_ tabBarController: UITabBarController) {
            guard !isActive else { return }
            self.tabBarController = tabBarController
            isActive = true
            LegacyTabBarVisibilityRegistry.retainHidden(for: tabBarController)
        }

        func release() {
            guard isActive else { return }
            isActive = false
            LegacyTabBarVisibilityRegistry.releaseHidden(for: tabBarController)
            tabBarController = nil
        }
    }
}

private enum LegacyTabBarVisibilityRegistry {
    private static var retainCount = 0
    private static var originalHiddenState: Bool?

    static func retainHidden(for tabBarController: UITabBarController) {
        if retainCount == 0 {
            originalHiddenState = tabBarController.tabBar.isHidden
        }
        retainCount += 1
        setTabBar(hidden: true, for: tabBarController)
    }

    static func releaseHidden(for tabBarController: UITabBarController?) {
        retainCount = max(0, retainCount - 1)
        guard retainCount == 0, let tabBarController else { return }
        setTabBar(hidden: originalHiddenState ?? false, for: tabBarController)
        originalHiddenState = nil
    }

    private static func setTabBar(hidden: Bool, for tabBarController: UITabBarController) {
        guard tabBarController.tabBar.isHidden != hidden else { return }
        tabBarController.tabBar.isHidden = hidden
        tabBarController.view.setNeedsLayout()
        tabBarController.view.layoutIfNeeded()
    }
}

private extension UIView {
    var nearestTabBarController: UITabBarController? {
        var view: UIView? = self
        while let currentView = view {
            var responder: UIResponder? = currentView
            while let currentResponder = responder {
                if let tabBarController = currentResponder as? UITabBarController {
                    return tabBarController
                }
                responder = currentResponder.next
            }
            view = currentView.superview
        }
        return nil
    }
}
#endif

/// 发现页顶栏书源名：纸墨圆体粗字，灯下宋体。
private struct InkDiscoverTitleFont: ViewModifier {
    func body(content: Content) -> some View {
        if HomeHeaderAppearanceKind.active.usesSerifDiscoverTitle {
            content.dengxiaSerif(size: 17, bold: true)
        } else {
            content.appFont(size: 15.5, weight: .semibold)
        }
    }
}

/// 持有 `SearchViewModel` 生命周期但不向 `RootView.body` 转发 `@Published` 变更，
/// 避免全书源搜索每 0.65s 进度刷新时连带重算主页与发现页顶栏。
private final class RootSearchViewModelHolder: ObservableObject {
    let searchViewModel: SearchViewModel

    init(_ searchViewModel: SearchViewModel) {
        self.searchViewModel = searchViewModel
    }
}

#if DEBUG
private struct RootSkinStateDiagnosticProbe: View {
    @ObservedObject var bookshelfViewModel: BookshelfViewModel
    @ObservedObject var searchViewModel: SearchViewModel
    let rootObjectIDs: [String]
    let listeningSessionID: String

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel("皮肤状态诊断")
            .accessibilityValue(AppSkinStateSnapshot(
                rootObjectIDs: rootObjectIDs,
                searchKeyword: searchViewModel.keyword,
                searchResultTitles: searchViewModel.results.map(\.bookName),
                shelfTitles: bookshelfViewModel.books.map(\.title),
                listeningSessionID: listeningSessionID
            ).encoded)
            .accessibilityIdentifier("app.skin.state")
    }
}
#endif

// Shared deep-link notification (previously declared in the removed RSS reader page).
extension Notification.Name {
    static let mtskOpenAppDeepLink = Notification.Name("mtsk.openAppDeepLink")
}
