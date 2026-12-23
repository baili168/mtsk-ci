import SwiftUI
import PDFKit
import UniformTypeIdentifiers
import WebKit

struct LocalBookReaderView: View {
    @Environment(\.colorScheme) private var inheritedColorScheme
    @Environment(\.readerSystemColorScheme) private var readerSystemColorScheme
    let book: LocalBook
    @ObservedObject var library: LocalBookLibrary
    private let epubSpineLayout: EPUBPublicationParser.SpineLayout
    @EnvironmentObject private var container: DependencyContainer
    @StateObject private var speech = LocalBookSpeechController()
    @State private var listeningRequest: SpeechListeningRequest?
    @StateObject private var paging: LocalBookPagingStore
    @AppStorage private var prefersOriginalEPUB: Bool?
    @AppStorage private var pdfDisplayModeRaw: Int
    @State private var textOffset: Int?
    @State private var initialTextOffset: Int
    @State private var jumpToLastPage = false
    @State private var legacyProgress: Double?
    @State private var followsSpeech = true
    @State private var originalPresented = false
    @State private var tutorialPresented = false
    @ObservedObject private var speechSession = ReadAloudSessionStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.bookCloseAction) private var bookCloseAction
    @Environment(\.scenePhase) private var scenePhase
    @State private var chapter: Int
    @State private var progression: Double
    @StateObject private var preferences = ReaderPreferencesStore()
    @StateObject private var autoReadSession = ReaderAutoReadSession()
    @ObservedObject private var appearance = ReaderAppearanceLibrary.shared
    @State private var allowsDialogueHighlight = PremiumGate.current?.allows(.dialogueHighlight) ?? true
    @State private var showsAppearanceManager = false
    @State private var wallpaperPaywallFeature: PremiumFeature?
    @State private var wallpaperActionTask: Task<Void, Never>?
    @State private var showsChapterEditor = false
    @State private var catalogWasRebuilt = false
    @State private var appearanceMessage: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var barsVisible = false
    @State private var panel: Panel?
    @State private var catalogReversed = false
    @State private var catalogSegment = 0
    @State private var catalogSearch = ""
    @State private var catalogChapters: [ChapterItem] = []
    @State private var bookmarks: [BookmarkEntry] = []
    @State private var bookmarkDraft: ReaderBookmarkDraft?
    @State private var isBookmarked = false
    @State private var currentPageText = ""
    @State private var brightness = Double(UIScreen.main.brightness)
    @State private var navigationRevision = 0
    @State private var visiblePage = 0
    @State private var visiblePageCount = 1
    @State private var currentPageUTF16Length = 1
    @State private var previousIdleTimer = false
    private enum Panel { case contents, settings, layout, fonts, theme, paging, more }
    @State private var pdf: PDFDocument?
    @State private var pdfOutline: [PDFOutlineRow] = []
    @State private var loadingError: String?
    @State private var webError: String?
    @State private var retryRevision = 0
    @State private var targetPath: String?
    @State private var resourcePath: String?
    @State private var originalResourcePath: String?
    @State private var originalPDFPageIndex: Int?
    @State private var originalTargetPath: String?
    @State private var originalImagePreview: LocalEPUBImageReference?
    @State private var originalImageGallery: [LocalEPUBImageReference] = []
    private enum ToolbarMedia {
        case originalImage(LocalEPUBImageReference)
        case inlineImage(String, [LocalBookPublicationChapter.ChapterImage])
        case pdfPage(Int)
    }
    @State private var toolbarMedia: ToolbarMedia?
    @State private var originalFootnote: LocalEPUBFootnote?
    @State private var nativeFootnote: LocalBookPublicationChapter.FootnoteData?
    @State private var pendingNativeFootnote: LocalBookPublicationChapter.FootnoteData?
    @State private var nativeTable: LocalBookPublicationChapter.TableData?
    @State private var deferredFootnoteLink: String?
    @State private var footnoteFocusRevision = 0
    @State private var originalLinkOrigin: OriginalLinkOrigin?
    @State private var isClosingEPUB = false
    @StateObject private var annotationController = ReaderAnnotationController()
    /// 划线导出 PR3：本地书阅读器没有现成的 .fileExporter，单独开一套（在线阅读器复用的是
    /// 整本导出已有的 readerExportDocument / isReaderExporterPresented）。
    @State private var annotationExportDocument: ReaderExportDocument?
    @State private var isAnnotationExporterPresented = false

    private struct OriginalLinkOrigin {
        let chapter: Int
        let progression: Double
        let resourcePath: String?
        let textOffset: Int?
    }

    private var annotationBookID: String {
        LocalBookReadAloudSource.bookID(for: book)
    }

    private var bookAppearanceScope: ReaderBookAppearanceScope? {
        guard !usesPDFImageLayout, !usesOriginalEPUB else { return nil }
        return .init(bookID: annotationBookID, systemIsDark: effectiveReaderColorScheme == .dark)
    }

    private var effectiveReaderColorScheme: ColorScheme? {
        preferences.sessionAppearanceOverride ?? readerSystemColorScheme
    }

    init(book: LocalBook, library: LocalBookLibrary, epubSpineLayout: EPUBPublicationParser.SpineLayout,
         preloadedPaging: LocalBookPagingStore? = nil) {
        self.book = book
        self.library = library
        self.epubSpineLayout = epubSpineLayout
        _prefersOriginalEPUB = AppStorage(book.originalEPUBPreferenceKey)
        _pdfDisplayModeRaw = AppStorage(wrappedValue: LocalPDFDisplayMode.original.rawValue, book.pdfDisplayModePreferenceKey)
        _paging = StateObject(wrappedValue: preloadedPaging ?? LocalBookPagingStore(book: book))
        let epubResume = book.format == .epub ? LocalEPUBResumePosition(book: book, root: Self.contentRoot(for: book, in: library)) : nil
        let offset = epubResume == nil ? book.textOffset : epubResume?.textOffset
        let path = epubResume == nil ? book.lastResourcePath : epubResume?.path
        let progress = epubResume?.progression ?? book.progression
        let chapter = book.format == .pdf ? max(0, book.chapterIndex) : min(max(0, book.chapterIndex), max(0, book.chapters.count - 1))
        _textOffset = State(initialValue: book.format == .epub ? offset : (offset ?? 0))
        _initialTextOffset = State(initialValue: offset ?? 0)
        _legacyProgress = State(initialValue: offset == nil && progress > 0 && book.format != .pdf ? progress : nil)
        _chapter = State(initialValue: epubResume?.chapter ?? chapter)
        _progression = State(initialValue: progress)
        _targetPath = State(initialValue: path)
        _resourcePath = State(initialValue: path)
        _originalTargetPath = State(initialValue: epubResume?.path)
    }
    private var usesOriginalEPUB: Bool {
        book.format == .epub && (prefersOriginalEPUB ?? epubSpineLayout.isEntirelyFixed)
    }
    private var pdfDisplayMode: LocalPDFDisplayMode {
        book.format == .pdf ? (LocalPDFDisplayMode(rawValue: pdfDisplayModeRaw) ?? .original) : .original
    }
    private var usesPDFReflow: Bool {
        book.format == .pdf && pdfDisplayMode == .reflow
    }
    private var usesPDFImageLayout: Bool { book.format == .pdf && !usesPDFReflow }
    private var originalEPUBURL: URL? {
        guard let path = originalTargetPath ?? book.chapters[safeLocal: chapter]?.path else { return nil }
        return try? LocalBookFiles.resource(path, in: root)
    }
    private var showsFixedEPUBPage: Bool {
        guard usesOriginalEPUB, let url = originalEPUBURL else { return false }
        return epubSpineLayout[url] == .fixed
    }
    private var usesPageControls: Bool { book.format == .pdf || showsFixedEPUBPage }
    private var locationKey: String { "\(chapter):\(textOffset.map(String.init) ?? ""):\(progression):\(resourcePath ?? ""):\(pdf != nil)" }
    private var chapterCount: Int { book.format == .pdf ? (pdf?.pageCount ?? 0) : book.chapters.count }
    private var root: URL { Self.contentRoot(for: book, in: library) }

    static func contentRoot(for book: LocalBook, in library: LocalBookLibrary) -> URL {
        library.rootURL.appendingPathComponent(book.id, isDirectory: true).appendingPathComponent("contents", isDirectory: true)
    }

    private var theme: ReaderThemeOption {
        appearance.readingTheme(for: preferences, systemScheme: usesPDFImageLayout ? nil : effectiveReaderColorScheme)
    }
    private var title: String {
        usesPageControls ? "第 \(chapter + 1) 页" : (book.chapters[safeLocal: chapter]?.title ?? book.title)
    }
    private var bookProgress: Double {
        if usesPageControls { return Double(chapter) / Double(max(chapterCount - 1, 1)) }
        return book.wholeBookProgress(chapterCount: max(chapterCount, 0),
                                      chapterProgression: progression,
                                      chapter: chapter)
    }
    private var allowsReturn: Bool {
        let mode = ReaderPopGestureMode(rawValue: preferences.popGestureType) ?? .guarded
        return mode != .disabled && (mode == .always || barsVisible)
    }

    @State private var viewportSafeAreaInsets = EdgeInsets()
    @State private var hasMeasuredViewport = false

    var body: some View {
        readerAnnotationPresentation
    }

    private var readerLayout: some View {
        GeometryReader { geometry in
            let safeTop = geometry.safeAreaInsets.top
            let safeBottom = geometry.safeAreaInsets.bottom
            let chromeVisible = barsVisible && panel == nil
            let topBarHeight = safeTop + ReadingChromeStyle.topBarHeight
            let bottomBarHeight = safeBottom + ReadingChromeStyle.stepperHeight + ReadingChromeStyle.toolbarHeight
            let footerHeight = ReaderViewportLayout.footerHeight
            ZStack {
                theme.fallbackBackgroundColor.ignoresSafeArea()
                ReaderThemeTextureView(theme: theme).ignoresSafeArea()
                if usesOriginalEPUB {
                    originalEPUBContent
                } else {
                    // The native engine applies its own viewport insets.
                    readerContent.ignoresSafeArea()
                }
                if !usesOriginalEPUB && preferences.turnPageType == 3 {
                    VStack {
                        Spacer()
                        footer.frame(height: footerHeight)
                            .padding(.bottom, ReaderViewportLayout.footerSafeAreaPadding(CGFloat(preferences.widgetBottom), safeAreaBottom: safeBottom))
                    }
                        .allowsHitTesting(false)
                }
                if barsVisible && panel == nil {
                    ReaderChromeInteractionSurface(allowsReturn: allowsReturn,
                        onHideChrome: { setBars(false) }, onReturn: finish)
                }
                if !usesOriginalEPUB && !barsVisible && panel == nil {
                    ReaderAutoReadControls(session: autoReadSession, onStart: startAutoRead)
                        .padding(.bottom, 32)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                VStack(spacing: 0) {
                    topBar.padding(.leading, geometry.safeAreaInsets.leading)
                        .padding(.trailing, geometry.safeAreaInsets.trailing).padding(.top, safeTop).background(ReadingChromeStyle.background)
                        .readerHeaderPullDown(isEnabled: allowsReturn && chromeVisible, onExit: finish)
                        .offset(y: chromeVisible || reduceMotion ? 0 : -topBarHeight)
                        .opacity(chromeVisible ? 1 : 0)
                        .animation(AppMotion.panel(reduceMotion: reduceMotion), value: chromeVisible)
                    Spacer()
                    VStack(spacing: 0) {
                        ReaderBottomChapterStepper(canGoPrevious: chapter > 0, canGoNext: chapter + 1 < chapterCount,
                            progress: usesPageControls ? bookProgress : progression,
                            currentPage: usesPageControls ? chapter : visiblePage,
                            totalPages: usesPageControls ? chapterCount : visiblePageCount,
                            onPrevious: { changeChapter(-1) }, onNext: { changeChapter(1) }, onScrub: seek,
                            previousTitle: usesPageControls ? "上一页" : "上一章",
                            nextTitle: usesPageControls ? "下一页" : "下一章")
                        ReaderBottomToolbar(
                            items: localBottomToolbarItems,
                            accent: ReadingChromeStyle.accent,
                            animation: AppMotion.panel(reduceMotion: reduceMotion)
                        )
                    }
                    .frame(height: ReadingChromeStyle.stepperHeight + ReadingChromeStyle.toolbarHeight)
                    .padding(.leading, geometry.safeAreaInsets.leading)
                    .padding(.trailing, geometry.safeAreaInsets.trailing)
                    .padding(.bottom, safeBottom).background(ReadingChromeStyle.background)
                    .offset(y: chromeVisible || reduceMotion ? 0 : bottomBarHeight)
                    .opacity(chromeVisible ? 1 : 0)
                    .animation(AppMotion.panel(reduceMotion: reduceMotion), value: chromeVisible)
                }.ignoresSafeArea()
                .allowsHitTesting(chromeVisible)
                .accessibilityHidden(!chromeVisible)
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        VStack(spacing: AppSpacing.large) {
                            if !usesOriginalEPUB {
                                ReaderFloatingCircleButton(systemImage: "headphones",
                                    accessibilityLabel: speechSession.readAloudBookID == LocalBookReadAloudSource.bookID(for: book) && speechSession.isPlaying ? "听书中" : "听书",
                                    action: { chooseListeningMode() })
                                    .accessibilityIdentifier("reader.floating.listen")
                                    .disabled(speech.isStarting || chapterCount == 0)
                                    .contextMenu {
                                        Button("从当前位置听", systemImage: "headphones") { chooseListeningMode(fromCurrentChapter: true) }
                                    }
                            }
                            ReaderFloatingCircleButton(systemImage: theme.isDark ? "sun.max" : "moon.stars",
                                accessibilityLabel: theme.isDark ? "白天模式" : "夜间模式", action: toggleNight)
                        }
                    }
                }.padding(.trailing, AppSpacing.compact).padding(.bottom, ReadingChromeStyle.stepperHeight + ReadingChromeStyle.toolbarHeight + 18)
                .offset(x: chromeVisible || reduceMotion ? 0 : 60)
                .opacity(chromeVisible ? 1 : 0)
                .animation(AppMotion.panel(reduceMotion: reduceMotion), value: chromeVisible)
                .allowsHitTesting(chromeVisible)
                .accessibilityHidden(!chromeVisible)
                if usesOriginalEPUB && originalLinkOrigin != nil && panel == nil {
                    ReaderFloatingCircleButton(systemImage: "arrow.uturn.backward", accessibilityLabel: "返回原处",
                        action: returnFromOriginalLink)
                        .accessibilityIdentifier("local.reader.original.return")
                        .padding(.leading, AppSpacing.compact)
                        .padding(.bottom, chromeVisible ? ReadingChromeStyle.stepperHeight + ReadingChromeStyle.toolbarHeight + 18 : AppSpacing.standard)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                }
                if panel == .contents {
                    catalog
                        .environment(\.colorScheme, theme.isDark ? .dark : .light)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .ignoresSafeArea(edges: .bottom)
                        .transition(.appMove(edge: .leading))
                } else if let panel {
                    Color.black.opacity(0.25).ignoresSafeArea().onTapGesture { closePanel() }
                    VStack(spacing: 0) {
                        panelHeader(panel)
                        ScrollView { panelContent(panel) }
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: min(geometry.size.height * 0.72, panel == .settings ? 368 : (panel == .more ? 420 : 480)))
                    .padding(.bottom, safeBottom)
                    .modifier(InkPanelCardShell())
                    .accessibilityIdentifier("local.reader.panel")
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(edges: .bottom)
                    .transition(.appMove(edge: .bottom))
                }
            }
        }
    }

    private var readerLifecycle: some View {
        readerLayout
        .environment(\.colorScheme, AppSkinBehavior.active.readerFollowsThemeColorScheme ? (theme.isDark ? .dark : .light) : inheritedColorScheme)
        .readerSystemStatusBar(
            followsSystemAppearance: preferences.autoDarkMode && !usesPDFImageLayout,
            isFullPlayerPresented: speech.isPlayerPresented,
            menuVisible: barsVisible || panel != nil,
            backgroundColor: theme.fallbackBackgroundColor
        )
        .readerPersistentOverlaysHidden(preferences.autoHideHomeIndicator && !barsVisible && panel == nil)
        .task(id: bookAppearanceScope) { preferences.bindBookAppearance(to: bookAppearanceScope) }
        .onChangeCompat(of: readerSystemColorScheme) { _ in
            preferences.clearSessionAppearanceOverride()
        }
        .onAppear {
            UIDevice.current.isBatteryMonitoringEnabled = true
            previousIdleTimer = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = preferences.keepScreenOn
        }
        .onChangeCompat(of: preferences.keepScreenOn) {
            UIApplication.shared.isIdleTimerDisabled = $0 || autoReadSession.phase.isAdvancing
        }
        .onChangeCompat(of: autoReadSession.phase.isAdvancing) { advancing in
            UIApplication.shared.isIdleTimerDisabled = preferences.keepScreenOn || advancing
        }
        .onChangeCompat(of: preferences.turnPageType) { autoReadSession.readingModeChanged(to: $0) }
        .onAppear { catalogChapters = makeCatalogChapters() }
        .task(id: book.id) {
            await annotationController.load(bookID: annotationBookID, repository: container.bookAnnotationRepository)
            await loadBookmarks()
        }
        .onChangeCompat(of: pdf != nil) { _ in catalogChapters = makeCatalogChapters() }
        .task(id: retryRevision) {
            guard book.format == .pdf else { return }
            let url = LocalBookFiles.directory(book.id).appendingPathComponent("original.pdf")
            let document = await Task.detached(priority: .userInitiated) { PDFDocument(url: url) }.value
            if let document, !document.isLocked, document.pageCount > 0 {
                pdf = document
                pdfOutline = Self.outlineRows(document)
                chapter = min(chapter, document.pageCount - 1)
            } else { loadingError = "PDF 无法打开，请重新导入。" }
        }
        .task(id: "\(chapter):\(chapterCount):\(retryRevision):\(preferences.fanjianMode):\(navigationRevision):\(usesOriginalEPUB):\(pdfDisplayModeRaw)") {
            guard !usesOriginalEPUB, chapterCount > 0 else { return }
            let index = chapter, revision = navigationRevision, target = targetPath
            await paging.load(
                index: index,
                count: chapterCount,
                transform: ReadAloudTextTransform(rawValue: preferences.fanjianMode) ?? .original,
                pdfDisplayMode: pdfDisplayMode
            )
            guard book.format != .epub, !Task.isCancelled, chapter == index, navigationRevision == revision, targetPath == target,
                  let target, let url = try? LocalBookFiles.resource(target, in: root), let fragment = url.fragment,
                  let offset = paging.chapters[index]?.anchors[fragment.removingPercentEncoding ?? fragment],
                  initialTextOffset != offset else { return }
            initialTextOffset = offset; textOffset = offset; navigationRevision += 1
        }
        .modifier(ReaderSafeAreaObserver(insets: $viewportSafeAreaInsets, hasMeasured: $hasMeasuredViewport))
        .onChangeCompat(of: speechSession.activeSpeechPosition) { position in
            guard !usesOriginalEPUB, followsSpeech, let position, position.bookID == LocalBookReadAloudSource.bookID(for: book),
                  (0..<chapterCount).contains(position.chapterIndex), position.chapterIndex != chapter else { return }
            goToChapter(position.chapterIndex, offset: usesPDFImageLayout ? 0 : position.range.location)
        }
    }

    private var readerAppearancePresentation: some View {
        readerLifecycle
        .alert("字体与背景", isPresented: Binding(get: { appearanceMessage != nil }, set: { if !$0 { appearanceMessage = nil } })) {
            Button("确定", role: .cancel) { appearanceMessage = nil }
        } message: { Text(appearanceMessage ?? "") }
        .premiumPaywallSheet(feature: $wallpaperPaywallFeature)
        .sheet(isPresented: $showsAppearanceManager) {
            ReaderAppearanceManager(fontName: $preferences.fontName, themeIndex: $preferences.themeIndex,
                                    bookPreferences: preferences)
        }
        .sheet(isPresented: $showsChapterEditor) {
            LocalTXTChapterEditor(book: book, library: library) {
                catalogWasRebuilt = true
                dismiss()
            }
        }
        .sheet(isPresented: $originalPresented, onDismiss: { originalResourcePath = nil; originalPDFPageIndex = nil; webError = nil }) {
            CompatibleNavigationRoot {
                originalContent
                    .navigationTitle(originalSheetTitle).navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { originalPresented = false }
                        }
                        if book.format != .pdf, !usesOriginalEPUB, chapterCount > 0 {
                            ToolbarItemGroup(placement: .bottomBar) {
                                Button {
                                    stepOriginalChapter(-1)
                                } label: {
                                    Label("上一章", systemImage: "chevron.left")
                                }
                                .disabled(originalResourcePath == nil && chapter <= 0)
                                .accessibilityIdentifier("local.original.prevChapter")

                                Spacer()
                                Text(originalResourcePath == nil ? "\(chapter + 1) / \(chapterCount)" : "原书浏览")
                                    .font(.footnote.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Spacer()

                                Button {
                                    stepOriginalChapter(1)
                                } label: {
                                    Label("下一章", systemImage: "chevron.right")
                                }
                                .disabled(originalResourcePath == nil && chapter >= chapterCount - 1)
                                .accessibilityIdentifier("local.original.nextChapter")
                            }
                        }
                    }
            }
        }
    }

    private var readerFootnotePresentation: some View {
        readerAppearancePresentation
        .sheet(item: $originalFootnote, onDismiss: finishOriginalFootnote) { footnote in
            LocalEPUBFootnoteSheet(
                footnote: footnote,
                root: root,
                style: LocalPublicationStyle(preferences: preferences, theme: theme, preservesPublisherStyles: true),
                background: theme.fallbackBackgroundColor,
                onClose: { originalFootnote = nil },
                onOpenLink: { path in
                    deferredFootnoteLink = path
                    originalFootnote = nil
                }
            )
        }
        .task(id: pendingNativeFootnote) {
            guard let note = pendingNativeFootnote else { return }
            let revision = navigationRevision
            let resolved = await paging.resolveFootnote(note)
            guard !Task.isCancelled, pendingNativeFootnote == note else { return }
            pendingNativeFootnote = nil
            guard navigationRevision == revision, !usesOriginalEPUB else { return }
            if let resolved { nativeFootnote = resolved }
            else { followOriginalLink(note.targetPath) }
        }
        .sheet(item: $nativeFootnote, onDismiss: finishOriginalFootnote) { footnote in
            CompatibleNavigationRoot {
                ScrollView {
                    Text(footnote.body ?? "")
                        .appFont(size: 16)
                        .lineSpacing(6)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(20)
                }
                .navigationTitle(footnote.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if footnote.canNavigate {
                            Button("跳转原处") {
                                deferredFootnoteLink = footnote.targetPath
                                nativeFootnote = nil
                            }
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("关闭") { nativeFootnote = nil }
                            .accessibilityIdentifier("local.reader.footnote.close")
                    }
                }
            }
        }
        .sheet(item: $nativeTable) { table in
            LocalEPUBTableSheet(table: table)
        }
        .fullScreenCover(item: $originalImagePreview, onDismiss: { originalImageGallery = [] }) { image in
            LocalEPUBImagePreview(image: image, gallery: originalImageGallery, background: theme.fallbackBackgroundColor)
        }
    }

    private var readerProgressAndSpeechPresentation: some View {
        readerFootnotePresentation
        .onChangeCompat(of: navigationRevision) { _ in toolbarMedia = nil }
        .alert("翻页区域", isPresented: $tutorialPresented) {
            Button("知道了", role: .cancel) {}
        } message: { Text("轻触中间显示工具栏；轻触左侧翻上一页、右侧翻下一页。工具栏打开后，从左侧向右滑动可退出阅读。") }
        .task(id: locationKey) {
            guard !catalogWasRebuilt else { return }
            guard book.format != .pdf || pdf != nil else { return }
            do { try await Task.sleep(nanoseconds: 800_000_000) }
            catch { return }
            guard !catalogWasRebuilt else { return }
            await library.saveProgress(id: book.id, chapter: chapter, progression: progression, resourcePath: resourcePath, textOffset: textOffset)
        }
        .onDisappear {
            autoReadSession.end()
            wallpaperActionTask?.cancel()
            if !isClosingEPUB { save() }
            speech.cancelPendingStart()
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimer
        }
        .onReceive(PremiumGate.observedAccess(for: .dialogueHighlight)) { allowsDialogueHighlight = $0 }
        .onChangeCompat(of: scenePhase) { phase in
            if phase != .active {
                autoReadSession.pause()
                save()
            }
        }
        .alert("书籍页面无法打开", isPresented: Binding(get: { webError != nil && !originalPresented }, set: { if !$0 { webError = nil } })) {
            Button("确定", role: .cancel) { webError = nil }
        } message: { Text(webError ?? "") }
        .overlay {
            if let choice = speech.positionChoice {
                ReadAloudPositionChoiceCard(choice: choice,
                    onResume: { speech.positionChoice = nil; startListening(useStored: true) },
                    onFromReading: { speech.positionChoice = nil; startListening(fromCurrentChapter: true) },
                    onCancel: { speech.positionChoice = nil })
            }
        }
        .fullScreenCover(isPresented: $speech.isPlayerPresented) {
            AudioBookPlayerModalView(sessionStore: speechSession).environmentObject(container)
        }
        .listeningSetup($listeningRequest)
        .sheet(isPresented: $speech.needsConfiguration) {
            CompatibleNavigationRoot { TTSConfigSettingsView() }
        }
        .sheet(item: $speech.pendingCloudConsent, onDismiss: speech.cloudConsentPresentationDidDismiss) { profile in
            CloudTTSConsentView(profile: profile) { speech.approveCloudConsent() }
        }
    }

    private var readerAnnotationPresentation: some View {
        readerProgressAndSpeechPresentation
        .fileExporter(
            isPresented: $isAnnotationExporterPresented,
            document: annotationExportDocument,
            contentType: annotationExportDocument?.contentType ?? .plainText,
            defaultFilename: annotationExportDocument?.suggestedFilename ?? "reader-export.md"
        ) { result in
            switch result {
            case .success:
                annotationController.notify("导出完成")
            case .failure(let error):
                annotationController.notify("导出失败：\(error.localizedDescription)")
            }
            annotationExportDocument = nil
        }
        .overlay {
            if let notice = annotationController.statusNotice {
                VStack {
                    Spacer()
                    Text(notice)
                        .appFont(size: 14, weight: .medium)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.78)))
                        .padding(.bottom, 90)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .sheet(item: $annotationController.activeNoteDraft) { draft in
            ReaderNoteEditorSheet(
                draft: draft,
                onSave: { updated in
                    Task {
                        await annotationController.saveDraft(
                            updated,
                            repository: container.bookAnnotationRepository,
                            onToast: { _ in }
                        )
                    }
                },
                onDelete: { id in
                    Task {
                        await annotationController.delete(
                            id: id,
                            bookID: annotationBookID,
                            repository: container.bookAnnotationRepository,
                            onToast: { _ in }
                        )
                    }
                }
            )
        }
        .sheet(item: $annotationController.activeSharePayload) { payload in
            ReaderQuoteShareSheet(payload: payload) {
                appearanceMessage = "已复制到剪贴板"
            }
        }
        .sheet(item: $bookmarkDraft) { draft in
            ReaderBookmarkEditorSheet(
                draft: draft,
                onSave: { updated in
                    Task { await saveBookmarkDraft(updated) }
                },
                onDelete: { id in
                    Task { await deleteBookmark(id: id) }
                }
            )
        }
        .alert("听书", isPresented: Binding(get: { speech.errorMessage != nil }, set: { if !$0 { speech.errorMessage = nil } })) {
            Button("确定", role: .cancel) { speech.errorMessage = nil }
        } message: { Text(speech.errorMessage ?? "") }
    }

    private func chooseListeningMode(fromCurrentChapter: Bool = false) {
        guard listeningRequest == nil else { return }
        autoReadSession.pause()
        if let profile = SpeechListeningQuickStart.readyProfile(forBook: LocalBookReadAloudSource.bookID(for: book)) {
            TTSProfileStore.shared.selectProfile(profile)
            startListening(fromCurrentChapter: fromCurrentChapter)
            return
        }
        if panel == nil { setBars(false) }
        let source = LocalBookReadAloudSource.make(book: book, pdfPageCount: pdf?.pageCount ?? 0,
            transform: ReadAloudTextTransform(rawValue: preferences.fanjianMode) ?? .original)
        listeningRequest = SpeechListeningRequest(bookID: source.context.bookID, source: source, chapter: chapter) {
            startListening(fromCurrentChapter: fromCurrentChapter)
        }
    }

    private func startListening(fromCurrentChapter: Bool = false, useStored: Bool = false) {
        autoReadSession.pause()
        followsSpeech = true
        speech.start(book: book, currentChapter: chapter, pdfPageCount: pdf?.pageCount ?? 0,
                     transform: ReadAloudTextTransform(rawValue: preferences.fanjianMode) ?? .original,
                     repository: container.readAloudProgressRepository, fromCurrentChapter: fromCurrentChapter, currentTextOffset: usesPDFImageLayout ? 0 : (textOffset ?? 0),
                     currentPageLength: currentPageUTF16Length, checkPositionConflict: !useStored)
    }

    private var topBar: some View {
        HStack(spacing: 0) {
            Button(action: finish) {
                Image("target_back").resizable().scaledToFit().frame(width: 30, height: 30).frame(width: 44, height: 44)
            }.accessibilityLabel("返回")
                .accessibilityIdentifier("local.reader.back")
            Text(book.title)
                .appChromeFont(size: 17)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(0)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { toggleBookmark() } label: {
                Image(isBookmarked ? "target_shoucang_hl" : "target_shoucang")
                    .resizable().scaledToFit().frame(width: 30, height: 30).frame(width: 44, height: 44)
            }
            .layoutPriority(1)
            .accessibilityLabel(isBookmarked ? "取消书签" : "添加书签")
            .accessibilityIdentifier("local.reader.bookmark")
            Button { open(.more) } label: {
                Image("target_more").resizable().scaledToFit().frame(width: 30, height: 30).frame(width: 44, height: 44)
            }
            .layoutPriority(1)
            .accessibilityLabel("更多")
            .accessibilityIdentifier("local.reader.more")
        }
        .padding(.horizontal, 6).foregroundStyle(ReadingChromeStyle.iconTint)
        .buttonStyle(ReaderToolbarButtonStyle())
        .frame(height: ReadingChromeStyle.topBarHeight)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            if preferences.showTime {
                TimelineView(.everyMinute) { context in
                    Text(context.date, style: .time)
                }
            }
            if preferences.showBatteryView && UIDevice.current.batteryLevel >= 0 {
                WKJBatteryView(level: Double(UIDevice.current.batteryLevel), tintColor: theme.subTextColor)
            }
            if preferences.showBatteryLabel && UIDevice.current.batteryLevel >= 0 {
                Text("\(Int(UIDevice.current.batteryLevel * 100))%")
            }
            Spacer()
            if preferences.showChapterProgress {
                Text(usesPageControls ? "\(chapter + 1)/\(max(chapterCount, 1))" : "\(visiblePage + 1)/\(visiblePageCount)")
            }
            if preferences.showBookProgress { Text(String(format: "· %.1f%%", bookProgress * 100)) }
        }
        .appChromeFont(size: 11).foregroundStyle(theme.subTextColor)
        .padding(.leading, max(preferences.widgetLeft - viewportSafeAreaInsets.leading, viewportSafeAreaInsets.leading > 0 ? 8 : 0))
        .padding(.trailing, max(preferences.widgetRight - viewportSafeAreaInsets.trailing, viewportSafeAreaInsets.trailing > 0 ? 8 : 0))
    }
    private func setBars(_ visible: Bool) {
        if visible { autoReadSession.pause() }
        else { toolbarMedia = nil }
        withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) { barsVisible = visible }
    }
    private func open(_ target: Panel) {
        autoReadSession.pause()
        brightness = Double(UIScreen.main.brightness)
        withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) { panel = target; barsVisible = true }
    }

    private func localToolbarItem(for slot: ReaderBottomToolbarSlot) -> ReaderBottomToolbar.Item {
        switch slot {
        case .catalog:
            return slot.item(isSelected: panel == .contents) { open(.contents) }
        case .theme:
            return slot.item(isSelected: panel == .theme) { open(.theme) }
        case .settings:
            let isSettings = panel.map {
                $0 == .settings || $0 == .layout || $0 == .fonts || $0 == .paging
            } ?? false
            return slot.item(isSelected: isSettings) { open(.settings) }
        case .more:
            return slot.item(isSelected: panel == .more) { open(.more) }
        case .cache, .sourceSwitch:
            return slot.item(isSelected: false) {}
        }
    }

    private var localBottomToolbarItems: [ReaderBottomToolbar.Item] {
        ReaderBottomToolbarStandardLayout.local
            .filter { $0 == .catalog || $0 == .settings }
            .map { localToolbarItem(for: $0) }
    }

    private func closePanel() {
        withAnimation(AppMotion.panel(reduceMotion: reduceMotion)) { panel = nil }
    }
    private func seek(_ value: Double) {
        if usesPageControls {
            followsSpeech = false
            goToChapter(Int((value * Double(max(chapterCount - 1, 0))).rounded()))
        } else if usesOriginalEPUB {
            originalTargetPath = nil
            resourcePath = book.chapters[safeLocal: chapter]?.path
            textOffset = nil
            progression = value
            navigationRevision += 1
        }
        else { legacyProgress = nil; visiblePage = Int((value * Double(max(visiblePageCount - 1, 0))).rounded()); progression = value }
    }
    private func toggleNight() {
        wallpaperActionTask?.cancel()
        if !usesPDFImageLayout, preferences.toggleSessionAppearanceIfFollowingSystem(isDark: theme.isDark) { return }
        if preferences.toggleBookAppearance() { return }
        preferences.dayNightMode = theme.isDark ? .day : .night
        preferences.clearSessionAppearanceOverride()
    }

    private func selectTheme(_ selected: ReaderThemeOption) {
        wallpaperActionTask?.cancel()
        wallpaperActionTask = Task {
            do {
                try await appearance.selectReadingTheme(selected, for: preferences,
                    systemScheme: usesPDFImageLayout ? nil : readerSystemColorScheme)
                preferences.clearSessionAppearanceOverride()
            } catch is CancellationError {
            } catch let required as PremiumRequiredError {
                wallpaperPaywallFeature = required.feature
            } catch {
                appearanceMessage = error.localizedDescription
            }
        }
    }

    @ViewBuilder private var readerContent: some View {
        if let error = loadingError ?? paging.error {
            VStack(spacing: AppSpacing.compact) {
                Text(error)
                Button("重试") { loadingError = nil; retryRevision += 1 }
                Button("原书页面") { openOriginal() }
                Button("返回书架", action: finish)
            }.padding().background(theme.fallbackBackgroundColor)
        } else if let content = paging.chapters[chapter], content.pdfDisplayMode == pdfDisplayMode {
            TimelineView(.everyMinute) { context in
                nativeReader(content, date: context.date)
            }
        } else {
            ProgressView("正在打开书籍…").frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle()).onTapGesture { setBars(true) }
        }
    }

    private func nativeReader(_ content: LocalBookPublicationChapter, date: Date) -> some View {
        ReaderRendererHost(
            bookID: LocalBookReadAloudSource.bookID(for: book), chapterID: localChapterID(chapter),
            chapterIndex: chapter, chapterURL: content.path, chapterSourceID: "local",
            bookTitle: book.title, chapterTitle: title,
            text: content.text, contentRevision: content.contentRevision(bookID: book.id, textTransform: preferences.fanjianMode, retry: retryRevision),
            attributedText: nil, adjacentPageCandidates: adjacentCandidates,
            initialPage: visiblePage, initialTextOffset: restoredNativeOffset(in: content), jumpToLastPage: jumpToLastPage,
            gesturesEnabled: panel == nil, fontName: preferences.fontName,
            fontSize: preferences.fontSize, lineSpacing: preferences.lineSpacing, alignment: readerAlignment,
            typography: .init(headIndentCharacters: preferences.headIndentCharacters, fontWeight: preferences.fontWeight,
                wordSpacing: preferences.wordSpacing, paragraphSpacing: preferences.paragraphSpacing,
                titleWordSpacing: preferences.titleWordSpacing, titleLineSpacing: preferences.titleLineSpacing,
                titleParagraphSpacing: preferences.titleParagraphSpacing, titleFontWeight: preferences.titleFontWeight,
                titleFontSizeOffset: preferences.titleFontSizeOffset, titleAlignmentRaw: preferences.titleAlignmentRaw),
            typesetStyle: preferences.typesetStyle,
            dialogueHighlight: preferences.effectiveDialogueHighlight(for: annotationBookID, allowed: allowsDialogueHighlight),
            pageTurnAnimationEnabled: preferences.pageTurnAnimationEnabled && !reduceMotion,
            pageInfoVisibility: .init(showChapterTitle: preferences.showChapterTitle,
                showChapterProgress: preferences.showChapterProgress, showBookProgress: preferences.showBookProgress,
                showTime: preferences.showTime, showBattery: preferences.showBatteryView, showBatteryLevel: preferences.showBatteryLabel),
            pageInfoSnapshot: .init(clockText: date.formatted(date: .omitted, time: .shortened),
                batteryLevel: UIDevice.current.batteryLevel >= 0 ? UIDevice.current.batteryLevel : nil),
            useDoubleColumnOnPad: !usesPDFImageLayout && preferences.iPadDoubleCol, horizontalPadding: preferences.horizontalPadding,
            verticalPadding: preferences.verticalPadding, topMargin: preferences.topMargin, bottomMargin: preferences.bottomMargin,
            widgetInsets: .init(left: preferences.widgetLeft, right: preferences.widgetRight, bottom: preferences.widgetBottom,
                titleLeft: preferences.widgetTitleLeft, titleTop: preferences.widgetTitleTop),
            turnPageType: preferences.turnPageType, totalChapterCount: chapterCount,
            textColor: theme.textColor, readerBackgroundColor: theme.fallbackBackgroundColor,
            currentPage: $visiblePage, totalPages: $visiblePageCount,
            onConsumeJumpToLast: { jumpToLastPage = false },
            onPageSelectionChange: receivePage,
            onPaginationComplete: { total in
                if book.format != .epub, let ratio = legacyProgress {
                    legacyProgress = nil
                    DispatchQueue.main.async { visiblePage = Int((ratio * Double(max(total - 1, 0))).rounded()) }
                }
            },
            isChromeVisible: barsVisible || panel != nil, onCenterTap: {
                if !barsVisible, panel == nil, autoReadSession.revealCollapsedControls() { return }
                setBars(!barsVisible)
            },
            onReachLeadingEdge: { changeChapter(-1, lastPage: true) }, onReachTrailingEdge: { changeChapter(1) },
            speechPosition: usesPDFImageLayout ? nil : localSpeechPosition,
            speechFollowMode: followsSpeech ? .following : .browsing,
            onUserPageNavigation: { followsSpeech = false },
            restoreTextOffset: true, navigationRevision: navigationRevision,
            mediaHTML: content.mediaHTML,
            onInlineAction: { action, _, chapterPath, _ in
                let owner = paging.chapters.values.first { $0.path == chapterPath }
                if action.hasPrefix("local-footnote:") {
                    let noteID = String(action.dropFirst("local-footnote:".count))
                    if let note = owner?.footnotes[noteID] {
                        if note.body != nil { nativeFootnote = note }
                        else { pendingNativeFootnote = note }
                    }
                } else if action.hasPrefix("local-table:") {
                    let tableID = String(action.dropFirst("local-table:".count))
                    if let table = owner?.tables[tableID] {
                        nativeTable = table
                    }
                } else if action.hasPrefix("local-link:") {
                    selectCatalogChapter(.init(sourceID: "local", title: "书内链接", url: String(action.dropFirst("local-link:".count)), bookUrl: book.id, index: 0))
                } else if action.hasPrefix("local-image:") {
                    let relativePath = String(action.dropFirst("local-image:".count))
                    toolbarMedia = .inlineImage(relativePath, owner?.chapterImages ?? [])
                    setBars(true)
                } else if action == "local-epub-media" {
                    webError = nil
                    originalResourcePath = chapterPath
                    originalPresented = true
                } else if action.hasPrefix("local-pdf:") {
                    // 满页图片也要能呼出返回、目录；工具栏打开后由顶部按钮查看原页。
                    toolbarMedia = .pdfPage(owner?.index ?? chapter)
                    setBars(true)
                }
            },
            backgroundTheme: theme,
            viewportInsets: UIEdgeInsets(top: viewportSafeAreaInsets.top, left: viewportSafeAreaInsets.leading,
                bottom: viewportSafeAreaInsets.bottom, right: viewportSafeAreaInsets.trailing),
            isViewportReady: hasMeasuredViewport,
            defersAdjacentPagination: preferences.isAdjustingTypography,
            onReadFromSelection: { selection, _ in
                followsSpeech = true
                speech.start(book: book, currentChapter: selection.chapterIndex, pdfPageCount: pdf?.pageCount ?? 0,
                    transform: ReadAloudTextTransform(rawValue: preferences.fanjianMode) ?? .original,
                    repository: container.readAloudProgressRepository, fromCurrentChapter: true,
                    currentTextOffset: selection.range.location, currentPageLength: selection.range.length,
                    checkPositionConflict: false)
            },
            annotations: annotationController.annotations,
            onSelectionAction: { context, chapterText in
                if context.action == .addBookmark {
                    let selection = context.selection
                    let captured = BookAnnotationAnchorResolver.captureContext(in: chapterText, range: selection.range)
                    bookmarkDraft = ReaderBookmarkController.makeDraft(
                        bookID: annotationBookID,
                        bookTitle: book.title,
                        chapterURL: context.chapterURL,
                        chapterTitle: context.chapterTitle,
                        chapterIndex: selection.chapterIndex,
                        pageIndex: visiblePage,
                        textOffset: selection.range.location,
                        quoteText: captured.quote.isEmpty ? selection.text : captured.quote,
                        prefixContext: captured.prefix,
                        suffixContext: captured.suffix
                    )
                    return
                }
                annotationController.handleSelectionAction(
                    context,
                    chapterText: chapterText,
                    bookID: annotationBookID,
                    bookTitle: book.title,
                    author: book.author,
                    repository: container.bookAnnotationRepository,
                    onReadFromHere: { selection, _ in
                        followsSpeech = true
                        speech.start(book: book, currentChapter: selection.chapterIndex, pdfPageCount: pdf?.pageCount ?? 0,
                            transform: ReadAloudTextTransform(rawValue: preferences.fanjianMode) ?? .original,
                            repository: container.readAloudProgressRepository, fromCurrentChapter: true,
                            currentTextOffset: selection.range.location, currentPageLength: selection.range.length,
                            checkPositionConflict: false)
                    },
                    onToast: { _ in }
                )
            },
            autoReadNavigation: book.format == .pdf ? nil : ReaderAutoReadNavigation(
                session: autoReadSession,
                nextChapter: { index in (index + 1 < chapterCount) ? index + 1 : nil },
                openChapter: { _, index, _ in await openAutoReadChapter(index) }
            )
        )
    }

    private var localSpeechPosition: ReadAloudSpeechPosition? {
        guard let position = speechSession.activeSpeechPosition,
              position.bookID == LocalBookReadAloudSource.bookID(for: book) else { return nil }
        return position
    }
    private func localChapterID(_ index: Int) -> String {
        LocalBookReadAloudSource.bookID(for: book) + "::" + (book.format == .pdf ? "pdf-page-\(index)" : book.chapters[index].path)
    }
    private var adjacentCandidates: [ReaderAdjacentChapterPageCandidate] {
        [chapter - 1, chapter + 1].compactMap { index in
            guard let content = paging.chapters[index], (0..<chapterCount).contains(index) else { return nil }
            let item = ChapterItem(sourceID: "local", title: book.format == .pdf ? "第 \(index + 1) 页" : book.chapters[index].title,
                url: content.path, bookUrl: book.id, index: index)
            return .init(id: localChapterID(index), bookID: LocalBookReadAloudSource.bookID(for: book), chapter: item,
                chapterIndex: index, contentRevision: content.contentRevision(bookID: book.id, textTransform: preferences.fanjianMode, retry: retryRevision),
                sourceID: "local", finalURL: nil, cleanContent: content.mediaHTML, nativeDisplayText: content.text, nativeChapterID: localChapterID(index))
        }
    }
    private func receivePage(_ selection: ReaderVisiblePageSelection) {
        guard !usesOriginalEPUB, selection.bookID == LocalBookReadAloudSource.bookID(for: book),
              (0..<chapterCount).contains(selection.chapterIndex), selection.chapterID == localChapterID(selection.chapterIndex) else { return }
        if book.format == .epub { legacyProgress = nil }
        chapter = selection.chapterIndex
        resourcePath = book.chapters[safeLocal: chapter]?.path
        visiblePage = selection.pageIndex; visiblePageCount = selection.totalPages
        let offset = selection.location.textOffset
        textOffset = offset
        currentPageUTF16Length = max(1, selection.location.pageText.utf16.count)
        currentPageText = selection.location.pageText
        initialTextOffset = offset
        if let targetPath, let fragment = try? LocalBookFiles.resource(targetPath, in: root).fragment,
           let anchor = paging.chapters[chapter]?.anchors[fragment], offset <= anchor, anchor < offset + currentPageUTF16Length {
            self.targetPath = nil
        }
        progression = Double(selection.pageIndex) / Double(max(selection.totalPages - 1, 1))
        syncBookmarkState()
    }

    private func restoredNativeOffset(in content: LocalBookPublicationChapter) -> Int {
        guard book.format == .epub else { return initialTextOffset }
        if let targetPath, let fragment = try? LocalBookFiles.resource(targetPath, in: root).fragment,
           let anchor = content.anchors[fragment] {
            return anchor
        }
        if let legacyProgress {
            return Int((legacyProgress * Double(max(0, content.text.utf16.count - 1))).rounded())
        }
        return initialTextOffset
    }
    @ViewBuilder private var originalEPUBContent: some View {
        if let loadingError {
            VStack(spacing: AppSpacing.compact) {
                Text(loadingError).multilineTextAlignment(.center)
                Button("重试", action: retryReading)
                Button("简洁阅读", action: switchEPUBMode)
                Button("返回书架", action: finish)
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let url = originalEPUBURL {
            let layout = epubSpineLayout[url]
            let fixed = layout == .fixed
            LocalEPUBReader(url: url, root: root, initialProgression: progression,
                style: LocalPublicationStyle(preferences: preferences, theme: theme, preservesPublisherStyles: true),
                navigationRevision: navigationRevision,
                onTap: { setBars(!barsVisible) },
                onPosition: receiveOriginalPosition,
                onLink: followOriginalLink,
                onError: { loadingError = $0 },
                onFootnote: showOriginalFootnote,
                footnoteFocusRevision: footnoteFocusRevision,
                adaptsWideTables: layout == .reflowable,
                onImage: showOriginalImage,
                fixedPageBackground: fixed ? UIColor(theme.fallbackBackgroundColor) : nil)
                .id("\(retryRevision):\(fixed)")
        } else {
            Button("返回书架", action: finish)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func receiveOriginalPosition(_ position: LocalEPUBScrollPosition) {
        guard usesOriginalEPUB, !originalPresented, originalFootnote == nil,
              originalImagePreview == nil, !isClosingEPUB else { return }
        if showsFixedEPUBPage {
            if position.restored {
                progression = 0
                textOffset = nil
            }
            return
        }
        if !position.restored, progression != position.progression {
            // The native UTF-16 offset no longer describes the current WebKit position.
            textOffset = nil
            if !position.isAtAnchor { resourcePath = book.chapters[safeLocal: chapter]?.path }
        }
        progression = position.progression
        visiblePage = position.page
        visiblePageCount = position.totalPages
        currentPageText = ""
        syncBookmarkState()
    }

    private func openOriginal() {
        if book.format == .epub { switchEPUBMode() }
        else { originalPresented = true }
    }

    private func switchEPUBMode() {
        guard book.format == .epub else { return }
        autoReadSession.end()
        speech.cancelPendingStart()
        followsSpeech = false
        originalLinkOrigin = nil
        if usesOriginalEPUB {
            targetPath = resourcePath
            initialTextOffset = textOffset ?? 0
            legacyProgress = textOffset == nil && progression > 0 ? progression : nil
        } else {
            originalTargetPath = targetPath ?? resourcePath
        }
        visiblePage = 0
        visiblePageCount = 1
        jumpToLastPage = false
        loadingError = nil
        webError = nil
        navigationRevision += 1
        prefersOriginalEPUB = !usesOriginalEPUB
        closePanel()
        setBars(false)
    }

    @ViewBuilder private var originalContent: some View {
        if let webError {
            VStack(spacing: AppSpacing.standard) {
                Text(webError).multilineTextAlignment(.center)
                Button("重试") { self.webError = nil }
            }.padding()
        } else if book.format == .pdf, let pdf {
            LocalPDFReader(document: pdf, pageIndex: originalPDFPageIndex ?? chapter, background: UIColor(theme.fallbackBackgroundColor),
                onToggleChrome: {}) { _ in }
        } else if let item = book.chapters[safeLocal: chapter], let url = try? LocalBookFiles.resource(originalResourcePath ?? targetPath ?? item.path, in: root) {
            LocalEPUBReader(url: url, root: root, initialProgression: originalResourcePath == nil ? progression : 0,
                style: LocalPublicationStyle(preferences: preferences, theme: theme), navigationRevision: navigationRevision,
                onTap: {},
                onPosition: { position in
                    if book.format != .epub && originalResourcePath == nil { progression = position.progression }
                },
                onLink: followOriginalLink,
                onError: { webError = $0 })
        }
    }
    @ViewBuilder private func panelHeader(_ target: Panel) -> some View {
        if target != .settings {
            ReaderDrawerHeader(title: panelTitle(target)) { open(.settings) }
                .simultaneousGesture(panelDragDown)
        } else {
        HStack {
            Button { target == .settings || target == .contents ? closePanel() : open(.settings) } label: {
                Image(systemName: target == .contents || target == .settings ? "xmark" : "chevron.left")
                    .frame(width: 44, height: 44)
            }.accessibilityLabel(target == .contents || target == .settings ? "关闭" : "返回设置")
            Spacer()
            Text(panelTitle(target)).appChromeFont(size: 16, weight: .medium)
            Spacer()
            Color.clear.frame(width: 44, height: 44)
        }.foregroundStyle(ReadingChromeStyle.iconTint)
        .overlay(alignment: .bottom) { ReaderSettingsDivider() }
        .simultaneousGesture(panelDragDown)
        }
    }

    private var panelDragDown: some Gesture {
        DragGesture(minimumDistance: 10)
            .onEnded { value in
                guard value.translation.height > 50,
                      abs(value.translation.height) > abs(value.translation.width) else { return }
                closePanel()
            }
    }
    private func panelTitle(_ target: Panel) -> String {
        switch target {
        case .contents: return "目录"
        case .settings: return "阅读设置"
        case .layout: return "排版方案"
        case .fonts: return "字体"
        case .theme: return "主题"
        case .paging: return "翻页方式"
        case .more: return "更多功能"
        }
    }
    @ViewBuilder private func panelContent(_ target: Panel) -> some View {
        switch target {
        case .contents: EmptyView()
        case .settings:
            settingsThemeRow
            ReaderSettingsDivider()
            if book.format == .pdf {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("PDF 阅读模式")
                            .appChromeFont(size: 13, weight: .medium)
                            .foregroundStyle(ReadingChromeStyle.iconTint.opacity(0.8))
                        Picker("PDF 阅读模式", selection: $pdfDisplayModeRaw) {
                            ForEach(LocalPDFDisplayMode.allCases) { mode in
                                Text(mode.title).tag(mode.rawValue)
                            }
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("local.pdf.displayMode")
                    }
                    .padding(.horizontal, AppSpacing.large)
                    .padding(.vertical, 10)
                    ReaderSettingsDivider()
                    if usesPDFReflow {
                        ReaderQuickSettingsPanel(fontSize: $preferences.fontSize, fontWeight: $preferences.fontWeight, brightness: $brightness,
                            selectedTheme: theme, themeChoices: quickThemes,
                            onThemeSelect: { choice in
                                if choice.opensThemePanel { open(.theme) }
                                else { selectTheme(choice.theme) }
                            }, onOpenPageSettings: { open(.paging) }, onOpenLayoutSettings: { open(.layout) },
                            onOpenFontSettings: { open(.fonts) }, onOpenMoreSettings: { open(.more) },
                            onBrightnessChange: { UIScreen.main.brightness = CGFloat($0) }, showsThemeStrip: false)
                    } else {
                        Text(pdfDisplayMode == .trimmed ? "已自动裁剪页面四周留白，点按页面可缩放查看。" : "PDF 保留原书版面，点按页面可缩放查看。")
                            .appChromeFont(size: 13)
                            .foregroundStyle(ReadingChromeStyle.iconTint)
                            .padding()
                        settingsAction("翻页方式") { open(.paging) }
                        settingsAction("更多设置") { open(.more) }
                    }
                }
            } else if usesOriginalEPUB {
                settingsAction("更多设置") { open(.more) }
            } else {
                ReaderQuickSettingsPanel(fontSize: $preferences.fontSize, fontWeight: $preferences.fontWeight, brightness: $brightness,
                    selectedTheme: theme, themeChoices: quickThemes,
                    onThemeSelect: { choice in
                        if choice.opensThemePanel { open(.theme) }
                        else { selectTheme(choice.theme) }
                    }, onOpenPageSettings: { open(.paging) }, onOpenLayoutSettings: { open(.layout) },
                    onOpenFontSettings: { open(.fonts) }, onOpenMoreSettings: { open(.more) },
                    onBrightnessChange: { UIScreen.main.brightness = CGFloat($0) }, showsThemeStrip: false)
            }
        case .layout:
            VStack(spacing: 0) {
                ForEach(ReaderLayoutPreset.presets(for: ReaderPreferencesStore.defaultDeviceClass)) { preset in
                    settingsAction(preset.title, selected: preferences.layoutPresetID == preset.id) { preferences.applyLayoutPreset(preset) }
                }
                ReaderTypographyAdjustmentRows(preferences: preferences, theme: theme,
                                               bookID: usesPDFImageLayout ? nil : annotationBookID,
                                               viewportInsets: viewportSafeAreaInsets,
                                               allowsDialogueHighlight: allowsDialogueHighlight)
                    .padding(.horizontal, AppSpacing.large)
            }
        case .fonts:
            let selected = ReaderFontOption.normalizedFontName(preferences.fontName)
            VStack(spacing: 0) {
                appearanceManagementButton
                ReaderSettingsFontWeightStepper(fontWeight: $preferences.fontWeight)
                    .padding(.horizontal, AppSpacing.large)
                    .padding(.vertical, AppSpacing.compact)
                ReaderSettingsDivider()
                ForEach(appearance.fontOptions) { font in
                    settingsAction(font.title, selected: selected == font.fontName) { preferences.fontName = font.fontName }
                }
            }
        case .theme: themeStrip
        case .paging:
            ReaderPagingPanel(progress: usesPageControls ? bookProgress : progression,
                totalPages: usesPageControls ? chapterCount : visiblePageCount,
                currentPage: usesPageControls ? chapter : visiblePage,
                turnPageType: preferences.turnPageType, pageTurnAnimationEnabled: preferences.pageTurnAnimationEnabled,
                onTurnPageTypeChange: { preferences.turnPageType = $0 },
                onPageTurnAnimationChange: { preferences.pageTurnAnimationEnabled = $0 },
                onProgressChange: seek, onPreviousChapter: { changeChapter(-1) }, onNextChapter: { changeChapter(1) },
                onShowTutorial: { tutorialPresented = true })
        case .more: moreTools
        }
    }
    private var moreTools: some View {
        VStack(spacing: 0) {
            if book.format == .txt {
                Button(action: openChapterEditor) {
                    HStack(spacing: 8) {
                        Image(systemName: "list.bullet.rectangle")
                        Text("重新识别目录")
                        Spacer()
                    }
                        .appChromeFont(size: 14, weight: .medium)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .padding(.horizontal, 18)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("local.catalog.edit")
                ReaderSettingsDivider()
            }

            moreSectionTitle("功能")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 4), spacing: 0) {
                if book.format != .pdf && !usesOriginalEPUB {
                    ReaderToolbarActionButton(title: String(localized: "自动阅读"), systemImage: "play.circle", action: startAutoRead)
                        .accessibilityIdentifier("reader.autoRead.start")
                        .disabled(!canStartAutoRead)
                }
                ReaderToolbarActionButton(title: "刷新", systemImage: "arrow.clockwise") {
                    retryReading()
                    closePanel()
                    setBars(false)
                }
                .accessibilityIdentifier("local.reader.more.refresh")
                if let toolbarMedia {
                    ReaderToolbarActionButton(title: book.format == .pdf ? "查看原页" : "查看图片",
                                              systemImage: "photo") {
                        openToolbarMedia(toolbarMedia)
                    }
                }
                ReaderToolbarActionButton(title: usesOriginalEPUB ? "简洁阅读" : "原书", systemImage: "doc.text", action: openOriginal)
                    .accessibilityIdentifier("local.reader.original")
                ReaderToolbarActionButton(title: "阅读设置", systemImage: "slider.horizontal.3") { open(.settings) }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 8)

            ReaderSettingsDivider()
            moreSectionTitle("阅读显示")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 4), spacing: 0) {
                ReaderToolbarToggleButton(title: "常亮", systemImage: "sun.max",
                                          isOn: preferences.keepScreenOn) { preferences.keepScreenOn.toggle() }
                ReaderToolbarToggleButton(title: "隐藏小横条", systemImage: "rectangle.compress.vertical",
                                          isOn: preferences.autoHideHomeIndicator) { preferences.autoHideHomeIndicator.toggle() }
                ReaderToolbarToggleButton(title: "章名", systemImage: "textformat",
                                          isOn: preferences.showChapterTitle) { preferences.showChapterTitle.toggle() }
                ReaderToolbarToggleButton(title: "进度", systemImage: "number",
                                          isOn: preferences.showChapterProgress) { preferences.showChapterProgress.toggle() }
                ReaderToolbarToggleButton(title: "百分比", systemImage: "percent",
                                          isOn: preferences.showBookProgress) { preferences.showBookProgress.toggle() }
                ReaderToolbarToggleButton(title: "时间", systemImage: "clock",
                                          isOn: preferences.showTime) { preferences.showTime.toggle() }
                ReaderToolbarToggleButton(title: "电池", systemImage: "battery.75",
                                          isOn: preferences.showBatteryView) { preferences.showBatteryView.toggle() }
                ReaderToolbarToggleButton(title: "电量", systemImage: "battery.100",
                                          isOn: preferences.showBatteryLabel) { preferences.showBatteryLabel.toggle() }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)

        }
        .background(ReaderSettingsStyle.panelBackground)
    }

    private func moreSectionTitle(_ title: String) -> some View {
        Text(title)
            .appChromeFont(size: 12, weight: .medium)
            .foregroundStyle(ReadingChromeStyle.onChrome(0.55))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 2)
    }

    private var quickThemes: [ReaderQuickThemeChoice] {
        [3, 0, 1, 9, 8].map { index in
            let option = ReaderThemeOption.option(forStorageIndex: index)
            return ReaderQuickThemeChoice(title: option.title, theme: option)
        } + [ReaderQuickThemeChoice(title: "更多", theme: theme, opensThemePanel: true)]
    }
    private var themeStrip: some View {
        VStack {
            appearanceManagementButton
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 80))], spacing: 20) {
            ForEach(appearance.themeOptions) { option in
                ReaderSettingsThemeSwatch(choice: .init(title: option.title, theme: option), isSelected: theme.id == option.id) {
                    selectTheme($0.theme)
                }
            }
            }.padding(AppSpacing.large)
        }
    }
    private var appearanceManagementButton: some View {
        Button("导入与管理字体、背景", systemImage: "square.and.arrow.down") { showsAppearanceManager = true }
            .padding(AppSpacing.compact).foregroundStyle(ReadingChromeStyle.accent)
            .accessibilityIdentifier("reader.appearance.manage")
    }
    private func settingsAction(_ title: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack { Text(title); Spacer(); if selected { Image(systemName: "checkmark") } }
                .foregroundStyle(selected ? ReadingChromeStyle.accent : ReadingChromeStyle.iconTint)
                .padding(.horizontal, AppSpacing.large).frame(minHeight: 48).contentShape(Rectangle())
        }.buttonStyle(.plain).overlay(alignment: .bottom) { ReaderSettingsDivider() }
    }

    private var settingsThemeRow: some View {
        Button { open(.theme) } label: {
            HStack(spacing: 8) {
                Text("主题")
                Spacer()
                Text(theme.title)
                    .foregroundStyle(ReadingChromeStyle.iconTint.opacity(0.6))
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ReadingChromeStyle.iconTint.opacity(0.5))
            }
            .appChromeFont(size: 15)
            .foregroundStyle(ReadingChromeStyle.iconTint)
            .padding(.horizontal, AppSpacing.large)
            .frame(minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { ReaderSettingsDivider() }
    }
    private var catalog: some View {
        VStack(spacing: 0) {
        CatalogPageView(bookTitle: book.title, chapters: catalogChapters,
            currentChapterID: CatalogReadingPosition.chapterID(
                visibleChapterID: currentCatalogChapterID, bookID: LocalBookReadAloudSource.bookID(for: book),
                sourceID: "", speech: speechSession.activeChapterPosition, followsSpeech: followsSpeech,
                chapters: catalogChapters), cachedChapterIDs: Set(catalogChapters.map(\.id)),
            bookmarks: bookmarks, showsBookmarks: book.format != .pdf,
            isLoading: book.format == .pdf && pdf == nil,
            errorMessage: loadingError, continuationTitle: nil,
            isReversed: $catalogReversed, selectedSegment: $catalogSegment, searchText: $catalogSearch,
            onClose: closePanel, onSelectChapter: selectCatalogChapter,
            onSelectBookmark: { bookmark in jumpToBookmark(bookmark) },
            onRefresh: nil, onSwitchSource: nil,
            conversionMode: preferences.fanjianMode,
            annotations: annotationController.annotations,
            showsAnnotations: book.format != .pdf && !usesOriginalEPUB,
            onSelectAnnotation: { entry in jumpToAnnotation(entry) },
            onDeleteAnnotation: { entry in
                Task {
                    await annotationController.delete(
                        id: entry.id,
                        bookID: annotationBookID,
                        repository: container.bookAnnotationRepository,
                        onToast: { _ in }
                    )
                }
            },
            onDeleteBookmark: { bookmark in
                Task { await deleteBookmark(id: bookmark.id) }
            },
            onEditBookmark: { bookmark in
                bookmarkDraft = ReaderBookmarkController.makeDraft(from: bookmark)
            },
            onExportAnnotations: exportAnnotations,
            allowsEdgeSwipeBack: true,
            allowsPullDownToClose: true)
        }
    }

    /// 划线导出 PR3：本地书用独立的一套 .fileExporter（见上方 annotationExportDocument）。
    private func exportAnnotations() {
        let entries = annotationController.annotations
        guard !entries.isEmpty else {
            annotationController.notify("暂无划线或笔记")
            return
        }
        let markdown = BookAnnotationExportFormatter.markdown(
            bookTitle: book.title, author: book.author, entries: entries
        )
        guard let data = markdown.data(using: .utf8) else { return }
        annotationExportDocument = ReaderExportDocument(
            data: data,
            suggestedFilename: BookAnnotationExportFormatter.suggestedFilename(bookTitle: book.title),
            contentType: UTType(filenameExtension: "md") ?? .plainText
        )
        isAnnotationExporterPresented = true
    }

    private func jumpToAnnotation(_ entry: BookAnnotationEntry) {
        let targetIndex: Int
        if (0..<chapterCount).contains(entry.chapterIndex),
           entry.chapterURL.isEmpty || book.chapters[safeLocal: entry.chapterIndex]?.path == entry.chapterURL {
            targetIndex = entry.chapterIndex
        } else if !entry.chapterURL.isEmpty,
                  let matched = book.chapters.firstIndex(where: { $0.path == entry.chapterURL }) {
            targetIndex = matched
        } else if (0..<chapterCount).contains(entry.chapterIndex) {
            targetIndex = entry.chapterIndex
        } else {
            return
        }
        followsSpeech = false
        if targetIndex == chapter {
            let chapterText = paging.chapters[targetIndex]?.text ?? ""
            let resolvedOffset = chapterText.isEmpty
                ? entry.utf16Location
                : (BookAnnotationAnchorResolver.resolveRange(for: entry, in: chapterText)?.location ?? entry.utf16Location)
            textOffset = resolvedOffset
            initialTextOffset = resolvedOffset
            navigationRevision += 1
        } else {
            goToChapter(targetIndex, offset: entry.utf16Location)
        }
        catalogSearch = ""
        closePanel()
        setBars(false)
    }

    private var currentBookmarkChapterURL: String {
        if book.format == .pdf { return "pdf-page-\(chapter)" }
        return book.chapters[safeLocal: chapter]?.path ?? ""
    }

    private func bookmarkMatches(
        _ bookmark: BookmarkEntry,
        chapterURL: String,
        pageIndex: Int,
        textOffset: Int?
    ) -> Bool {
        guard normalizedChapterURLMatchText(bookmark.chapterURL) == normalizedChapterURLMatchText(chapterURL) else {
            return false
        }
        if let bookmarkOffset = bookmark.textOffset {
            return bookmarkOffset == textOffset
        }
        return bookmark.pageIndex == max(0, pageIndex)
    }

    private func toggleBookmark() {
        guard book.format != .pdf else {
            annotationController.notify("PDF 暂不支持书签")
            return
        }
        let bookID = annotationBookID
        let chapterURL = currentBookmarkChapterURL
        let chapterTitle = book.chapters[safeLocal: chapter]?.title ?? title
        let pageIndex = visiblePage
        let chapterIndex = chapter
        let textOffset = usesOriginalEPUB ? nil : (textOffset ?? initialTextOffset)
        let progress = usesOriginalEPUB ? progression : nil
        let chapterText = paging.chapters[chapter]?.text ?? ""
        let captured = BookmarkAnchorResolver.capture(
            chapterText: chapterText,
            textOffset: textOffset ?? 0,
            quoteUTF16Length: currentPageText.utf16.count
        )
        let quoteText = captured.quote.isEmpty
            ? String(currentPageText.prefix(64))
            : captured.quote
        let wasBookmarked = isBookmarked
        isBookmarked.toggle()
        Task {
            do {
                let entries = try await container.bookmarkRepository.fetch(bookID: bookID)
                if let existing = entries.first(where: {
                    bookmarkMatches($0, chapterURL: chapterURL, pageIndex: pageIndex, textOffset: textOffset)
                }) {
                    try await container.bookmarkRepository.remove(id: existing.id)
                    await loadBookmarks()
                    annotationController.notify("已移除书签")
                } else {
                    try await container.bookmarkRepository.save(
                        ReaderBookmarkController.makeEntry(
                            bookID: bookID,
                            bookTitle: book.title,
                            chapterURL: chapterURL,
                            chapterTitle: chapterTitle,
                            pageIndex: pageIndex,
                            chapterIndex: chapterIndex,
                            textOffset: textOffset,
                            progress: progress,
                            quoteText: quoteText,
                            prefixContext: captured.prefix,
                            suffixContext: captured.suffix
                        )
                    )
                    await loadBookmarks()
                    annotationController.notify("已添加书签")
                }
            } catch {
                isBookmarked = wasBookmarked
                annotationController.notify("书签保存失败：\(error.localizedDescription)")
            }
        }
    }

    private func syncBookmarkState() {
        guard book.format != .pdf else { return }
        let chapterURL = currentBookmarkChapterURL
        let pageIndex = visiblePage
        let targetOffset = usesOriginalEPUB ? nil : (textOffset ?? initialTextOffset)
        Task {
            let entries = (try? await container.bookmarkRepository.fetch(bookID: annotationBookID)) ?? []
            await MainActor.run {
                guard visiblePage == pageIndex else { return }
                bookmarks = entries
                isBookmarked = entries.contains {
                    bookmarkMatches($0, chapterURL: chapterURL, pageIndex: pageIndex, textOffset: targetOffset)
                }
            }
        }
    }

    private func loadBookmarks() async {
        guard book.format != .pdf else {
            bookmarks = []
            return
        }
        let entries = (try? await container.bookmarkRepository.fetch(bookID: annotationBookID)) ?? []
        await MainActor.run {
            bookmarks = entries
            isBookmarked = entries.contains {
                bookmarkMatches($0, chapterURL: currentBookmarkChapterURL, pageIndex: visiblePage, textOffset: textOffset)
            }
        }
    }

    private func saveBookmarkDraft(_ draft: ReaderBookmarkDraft) async {
        do {
            try await container.bookmarkRepository.save(draft.makeEntry())
            await loadBookmarks()
            annotationController.notify(draft.isExisting ? "书签已更新" : "已添加书签")
        } catch {
            annotationController.notify("书签保存失败：\(error.localizedDescription)")
        }
    }

    private func deleteBookmark(id: String) async {
        do {
            try await container.bookmarkRepository.remove(id: id)
            await loadBookmarks()
            annotationController.notify("已删除书签")
        } catch {
            annotationController.notify("书签删除失败：\(error.localizedDescription)")
        }
    }

    private func jumpToBookmark(_ bookmark: BookmarkEntry) {
        guard book.format != .pdf else { return }
        let targetIndex: Int
        if let matched = book.chapters.firstIndex(where: {
            $0.path == bookmark.chapterURL
                || LocalBookFiles.documentPath($0.path) == LocalBookFiles.documentPath(bookmark.chapterURL)
        }) {
            targetIndex = matched
        } else if (0..<book.chapters.count).contains(bookmark.chapterIndex) {
            targetIndex = bookmark.chapterIndex
        } else {
            annotationController.notify("书签章节不存在")
            return
        }
        followsSpeech = false
        if usesOriginalEPUB {
            goToChapter(targetIndex, path: bookmark.chapterURL)
            progression = min(max(bookmark.progress ?? 0, 0), 1)
            navigationRevision += 1
        } else {
            Task {
                let transform = ReadAloudTextTransform(rawValue: preferences.fanjianMode) ?? .original
                _ = await paging.prepareChapter(targetIndex, transform: transform, pdfDisplayMode: pdfDisplayMode)
                let chapterText = paging.chapters[targetIndex]?.text ?? ""
                let offset = BookmarkAnchorResolver.resolveOffset(for: bookmark, in: chapterText)
                    ?? bookmark.textOffset
                    ?? 0
                goToChapter(targetIndex, offset: offset)
            }
        }
        catalogSearch = ""
        closePanel()
        setBars(false)
    }

    private func openChapterEditor() {
        Task {
            await library.saveProgress(id: book.id, chapter: chapter, progression: progression, resourcePath: resourcePath, textOffset: textOffset)
            showsChapterEditor = true
        }
    }
    private var currentCatalogChapterID: String? {
        if book.format == .pdf {
            return catalogChapters.first(where: { $0.url == "pdf-page-\(chapter)" })?.id
        }
        let current = resourcePath ?? book.chapters[safeLocal: chapter]?.path
        if book.format == .txt, let item = catalogChapters[safeLocal: chapter], item.url == current {
            return item.id
        }
        let exact = catalogChapters.first(where: { $0.url == current || (!usesOriginalEPUB && $0.url == targetPath) })
        if let exact { return exact.id }
        guard let current else { return nil }
        let document = LocalBookFiles.documentPath(current)
        if let entry = catalogChapters.first(where: { LocalBookFiles.documentPath($0.url) == document }) {
            return entry.id
        }
        guard let path = try? LocalBookFiles.relativeURL(current, in: root).standardizedFileURL.path else { return nil }
        return catalogChapters.first(where: {
            (try? LocalBookFiles.relativeURL($0.url, in: root).standardizedFileURL.path) == path
        })?.id
    }
    private func makeCatalogChapters() -> [ChapterItem] {
        if book.format == .pdf {
            let titles = Dictionary(pdfOutline.map { ($0.page, $0.title) }, uniquingKeysWith: { first, _ in first })
            return (0..<chapterCount).map { page in
                ChapterItem(sourceID: "local", title: titles[page] ?? "第 \(page + 1) 页", url: "pdf-page-\(page)", bookUrl: book.id, index: page)
            }
        }
        return book.catalogEntries.enumerated().map { index, item in
            ChapterItem(sourceID: "local", title: item.title, url: item.path, bookUrl: book.id, index: index)
        }
    }
    private func selectCatalogChapter(_ item: ChapterItem) {
        followsSpeech = false
        if book.format == .pdf || book.format == .txt { goToChapter(item.index) }
        else if !openBookResource(item.url) { return }
        catalogSearch = ""; closePanel(); setBars(false)
    }

    private func followOriginalLink(_ path: String) {
        followsSpeech = false
        let origin = usesOriginalEPUB && !originalPresented
            ? OriginalLinkOrigin(chapter: chapter, progression: progression, resourcePath: resourcePath, textOffset: textOffset)
            : nil
        if openBookResource(path), usesOriginalEPUB && originalResourcePath == nil {
            originalPresented = false
            originalLinkOrigin = origin
        }
    }

    private func returnFromOriginalLink() {
        guard let origin = originalLinkOrigin else { return }
        goToChapter(origin.chapter, path: origin.resourcePath)
        progression = origin.progression
        textOffset = origin.textOffset
    }

    private func showOriginalFootnote(_ path: String) {
        guard usesOriginalEPUB, originalFootnote == nil, originalImagePreview == nil,
              !originalPresented, !isClosingEPUB else { return }
        if let url = try? LocalBookFiles.resource(path, in: root), url.fragment?.isEmpty == false,
           FileManager.default.isReadableFile(atPath: url.path) {
            originalFootnote = LocalEPUBFootnote(path: path, url: url)
        } else {
            followOriginalLink(path)
        }
    }

    private func finishOriginalFootnote() {
        if let deferredFootnoteLink {
            self.deferredFootnoteLink = nil
            followOriginalLink(deferredFootnoteLink)
        } else {
            footnoteFocusRevision += 1
        }
    }

    private func openToolbarMedia(_ media: ToolbarMedia) {
        setBars(false)
        switch media {
        case .originalImage(let image):
            originalImagePreview = image
        case .inlineImage(let path, let images):
            let alt = images.first { $0.path == path }?.alt ?? ""
            if let tapped = LocalEPUBImageReference(path: path, root: root, alternativeText: alt) {
                originalImageGallery = images.compactMap {
                    LocalEPUBImageReference(path: $0.path, root: root, alternativeText: $0.alt)
                }
                originalImagePreview = tapped
            } else {
                originalPresented = true
            }
        case .pdfPage(let index):
            originalPDFPageIndex = index
            originalPresented = true
        }
    }

    private func showOriginalImage(_ image: LocalEPUBImageReference?, fillsViewport: Bool) {
        guard usesOriginalEPUB, panel == nil, !originalPresented, originalFootnote == nil,
              originalImagePreview == nil, !isClosingEPUB else { return }
        if fillsViewport || image == nil {
            toolbarMedia = image.map { .originalImage($0) }
            setBars(true)
        } else {
            setBars(false)
            originalImagePreview = image
        }
    }

    private func openBookResource(_ path: String) -> Bool {
        do {
            switch try LocalBookNavigationTarget.resolve(path, book: book, root: root) {
            case .chapter(let index):
                goToChapter(index, path: path)
            case .resource:
                webError = nil
                originalResourcePath = path
                originalPresented = true
            }
            return true
        } catch {
            webError = error.localizedDescription
            return false
        }
    }

    private var canStartAutoRead: Bool {
        book.format != .pdf && !usesOriginalEPUB && paging.chapters[chapter] != nil && paging.error == nil && loadingError == nil
    }

    private func startAutoRead() {
        guard canStartAutoRead, scenePhase == .active else { return }
        followsSpeech = false
        closePanel()
        setBars(false)
        autoReadSession.start()
    }

    private func openAutoReadChapter(_ index: Int) async -> Bool {
        let transform = ReadAloudTextTransform(rawValue: preferences.fanjianMode) ?? .original
        guard (0..<chapterCount).contains(index), await paging.prepareChapter(index, transform: transform, pdfDisplayMode: pdfDisplayMode),
              !Task.isCancelled else { return false }
        goToChapter(index, fromAutoRead: true)
        return true
    }

    private func goToChapter(_ index: Int, path: String? = nil, offset: Int = 0, lastPage: Bool = false, fromAutoRead: Bool = false) {
        guard (0..<chapterCount).contains(index) else { return }
        if !fromAutoRead { autoReadSession.pause() }
        if book.format != .epub { save() }
        chapter = index
        targetPath = path
        originalTargetPath = path
        originalResourcePath = nil
        originalLinkOrigin = nil
        resourcePath = path ?? book.chapters[safeLocal: index]?.path
        textOffset = usesOriginalEPUB ? nil : offset
        initialTextOffset = offset
        legacyProgress = nil
        currentPageText = ""
        jumpToLastPage = lastPage; progression = 0; visiblePage = 0; visiblePageCount = 1
        navigationRevision += 1; webError = nil
        if usesOriginalEPUB { loadingError = nil }
    }
    private var originalSheetTitle: String {
        if originalResourcePath == nil, let currentTitle = book.chapters[safeLocal: chapter]?.title, !currentTitle.isEmpty {
            return currentTitle
        }
        return "原书页面"
    }
    private func stepOriginalChapter(_ delta: Int) {
        originalResourcePath = nil
        if (0..<chapterCount).contains(chapter + delta) {
            changeChapter(delta)
        } else if delta < 0 {
            goToChapter(0)
        } else {
            goToChapter(max(0, chapterCount - 1))
        }
    }
    private func changeChapter(_ delta: Int, lastPage: Bool = false) {
        guard (0..<chapterCount).contains(chapter + delta) else { return }
        followsSpeech = false
        goToChapter(chapter + delta, lastPage: lastPage)
    }

    private func retryReading() {
        if usesOriginalEPUB { originalTargetPath = resourcePath }
        loadingError = nil
        webError = nil
        retryRevision += 1
    }

    private func save() {
        guard !catalogWasRebuilt else { return }
        guard book.format != .pdf || pdf != nil else { return }
        let savedChapter = chapter, savedProgress = progression, savedPath = resourcePath, savedOffset = textOffset
        var backgroundTask: UIBackgroundTaskIdentifier = .invalid
        func finishBackgroundTask() {
            guard backgroundTask != .invalid else { return }
            let task = backgroundTask
            backgroundTask = .invalid
            UIApplication.shared.endBackgroundTask(task)
        }
        if UIApplication.shared.applicationState != .active {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "mtsk.localreader.flush") {
                finishBackgroundTask()
            }
        }
        Task {
            await library.saveProgress(id: book.id, chapter: savedChapter, progression: savedProgress, resourcePath: savedPath, textOffset: savedOffset, refreshShelf: true)
            finishBackgroundTask()
        }
    }
    private func finish() {
        autoReadSession.end()
        AppHaptics.light()
        if book.format == .epub {
            guard !isClosingEPUB else { return }
            isClosingEPUB = true
            // Do not make the reader wait for progress persistence. Start the
            // save and close immediately; the shelf refreshes when it lands.
            Task {
                await library.saveProgress(id: book.id, chapter: chapter, progression: progression,
                    resourcePath: resourcePath, textOffset: textOffset, refreshShelf: true)
            }
            closeReader()
            return
        }
        save()
        closeReader()
    }

    private func closeReader() {
        // 从书架进入的先交由外层关闭。
        if bookCloseAction?() == true { return }
        dismiss()
    }
    private var readerAlignment: NSTextAlignment {
        switch preferences.alignmentRaw {
        case 1: return .center
        case 2: return .right
        case 3: return .justified
        default: return .left
        }
    }
    private struct PDFOutlineRow: Identifiable {
        let id: String
        let title: String
        let page: Int
        let depth: Int
    }
    private static func outlineRows(_ document: PDFDocument) -> [PDFOutlineRow] {
        var result: [PDFOutlineRow] = []
        func visit(_ node: PDFOutline, depth: Int, path: String) {
            guard depth < 32, result.count < 10_000 else { return }
            if let destination = node.destination, let page = destination.page {
                let index = document.index(for: page)
                if index >= 0, index < document.pageCount {
                    result.append(PDFOutlineRow(id: path, title: node.label ?? "第 \(index + 1) 页", page: index, depth: max(depth - 1, 0)))
                }
            }
            for index in 0..<min(node.numberOfChildren, 10_000) {
                if let child = node.child(at: index) { visit(child, depth: depth + 1, path: path + ".\(index)") }
            }
        }
        if let outline = document.outlineRoot { visit(outline, depth: 0, path: "root") }
        return result
    }
}

private extension Array {
    subscript(safeLocal index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

private struct LocalPDFReader: UIViewRepresentable {
    let document: PDFDocument
    let pageIndex: Int
    let background: UIColor
    let onToggleChrome: () -> Void
    let onPage: (Int) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(onPage: onPage, onToggleChrome: onToggleChrome) }
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = background
        view.document = document
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        context.coordinator.token = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak view, weak coordinator = context.coordinator] _ in
            guard let view, let page = view.currentPage, let document = view.document else { return }
            coordinator?.onPage(document.index(for: page))
        }
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.onPage = onPage
        context.coordinator.onToggleChrome = onToggleChrome
        view.backgroundColor = background
        if let current = view.currentPage, document.index(for: current) == pageIndex { return }
        if let page = document.page(at: pageIndex) { view.go(to: page) }
    }
    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) {
        if let token = coordinator.token { NotificationCenter.default.removeObserver(token) }
    }
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onToggleChrome: () -> Void
        var onPage: (Int) -> Void
        var token: NSObjectProtocol?
        init(onPage: @escaping (Int) -> Void, onToggleChrome: @escaping () -> Void) {
            self.onPage = onPage; self.onToggleChrome = onToggleChrome
        }
        @objc func tap(_ recognizer: UITapGestureRecognizer) {
            guard let view = recognizer.view else { return }
            let x = recognizer.location(in: view).x / max(view.bounds.width, 1)
            if x >= 0.3 && x <= 0.7 { onToggleChrome() }
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// A value snapshot keeps WebKit updates independent of scrolling and chrome changes.
private struct LocalPublicationStyle: Equatable {
    let css: String
    @MainActor init(preferences: ReaderPreferencesStore, theme: ReaderThemeOption, preservesPublisherStyles: Bool = false) {
        let color = UIColor(theme.textColor)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 1
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        let ink = "rgba(\(Int(r * 255)),\(Int(g * 255)),\(Int(b * 255)),\(a))"
        let selectionCSS = ReaderLongPressSelectionPreference.isEnabled
            ? ""
            : ":where(body){-webkit-user-select:none!important;user-select:none!important;}"
        if preservesPublisherStyles {
            css = ":where(html){color-scheme:\(theme.isDark ? "dark" : "light");}:where(body){color:\(ink);}\(selectionCSS)"
            return
        }
        let size = min(max(preferences.fontSize, 14), 32)
        let fontName = ReaderFontOption.normalizedFontName(preferences.fontName)
        let font = UIFont(name: fontName, size: size) ?? UIFont.systemFont(ofSize: size)
        let imported = ReaderAppearanceLibrary.shared.fonts.first { $0.postScriptName == fontName }
        let safeName = fontName.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
        let family = imported != nil ? "'MTSKImportedFont'" : (fontName.isEmpty ? "-apple-system" : "'\(safeName)'")
        let fontFace = imported.map {
            "@font-face{font-family:'MTSKImportedFont';src:url('mtsk-reader-font://resource/\($0.id.uuidString)');font-weight:normal;font-style:normal;}"
        } ?? ""
        let align = ["left", "center", "right", "justify"][min(max(preferences.alignmentRaw, 0), 3)]
        let cssWeight = max(100, min(900, 400 + Int(preferences.fontWeight.rounded() * 100)))
        css = """
        \(fontFace)
        html,body{background:transparent!important;color:\(ink)!important;-webkit-text-size-adjust:100%!important;}
        body{margin:0!important;padding:0 \(preferences.horizontalPadding)px!important;font-family:\(family)!important;font-size:\(size)px!important;font-weight:\(cssWeight)!important;line-height:\(font.lineHeight + preferences.lineSpacing)px!important;overflow-wrap:break-word;text-align:\(align)!important;}
        p,div,span,li{color:inherit!important;font-size:inherit!important;font-family:inherit!important;font-weight:inherit!important;line-height:inherit!important;letter-spacing:\(preferences.wordSpacing)px!important;}
        p{margin:0 0 \(preferences.paragraphSpacing)px!important;text-indent:\(preferences.headIndentCharacters)em!important;}
        h1,h2,h3{text-align:\(preferences.titleAlignmentRaw == 1 ? "center" : (preferences.titleAlignmentRaw == 2 ? "right" : "left"))!important;color:\(ink)!important;font-family:\(family)!important;font-size:\(size + preferences.titleFontSizeOffset)px!important;line-height:\(font.lineHeight + preferences.titleLineSpacing)px!important;margin:0 0 \(preferences.titleParagraphSpacing)px!important;}
        img,svg{max-width:100%;}img{height:auto;}
        \(selectionCSS)
        """
    }
}

private struct LocalEPUBFootnote: Identifiable {
    let path: String
    let url: URL
    var id: String { path }
}

private struct LocalEPUBFootnoteSheet: View {
    let footnote: LocalEPUBFootnote
    let root: URL
    let style: LocalPublicationStyle
    let background: Color
    let onClose: () -> Void
    let onOpenLink: (String) -> Void
    @State private var loaded = false
    @State private var error: String?

    var body: some View {
        if #available(iOS 16, *) {
            content.presentationDetents([.medium, .large])
        } else {
            content
        }
    }

    private var content: some View {
        CompatibleNavigationRoot {
            ZStack {
                background.ignoresSafeArea()
                if let error {
                    VStack(spacing: AppSpacing.compact) {
                        Text(error).multilineTextAlignment(.center)
                        Button("打开原页") { onOpenLink(footnote.path) }
                    }
                    .padding()
                } else {
                    LocalEPUBReader(url: footnote.url, root: root, initialProgression: 0, style: style, navigationRevision: 0,
                        onTap: {}, onPosition: { _ in loaded = true }, onLink: onOpenLink,
                        onError: { error = $0 }, isolatesFootnote: true)
                        .accessibilityHidden(!loaded)
                        .allowsHitTesting(loaded)
                    if !loaded { background.overlay { ProgressView("正在打开脚注…") } }
                }
            }
            .navigationTitle("脚注")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭", action: onClose)
                        .accessibilityIdentifier("local.reader.footnote.close")
                }
            }
        }
    }
}

private struct LocalEPUBScrollPosition {
    let progression: Double
    let page: Int
    let totalPages: Int
    let restored: Bool
    let isAtAnchor: Bool
}

private struct LocalEPUBReader: UIViewRepresentable {
    let url: URL
    let root: URL
    let initialProgression: Double
    let style: LocalPublicationStyle
    let navigationRevision: Int
    let onTap: () -> Void
    let onPosition: (LocalEPUBScrollPosition) -> Void
    let onLink: (String) -> Void
    let onError: (String) -> Void
    var onFootnote: ((String) -> Void)? = nil
    var footnoteFocusRevision = 0
    var isolatesFootnote = false
    var adaptsWideTables = false
    var onImage: ((LocalEPUBImageReference?, Bool) -> Void)? = nil
    var fixedPageBackground: UIColor? = nil

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.setURLSchemeHandler(ReaderFontURLSchemeHandler(), forURLScheme: "mtsk-reader-font")
        config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "localProgress")
        config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "localTap")
        config.userContentController.addUserScript(WKUserScript(source: Self.observationScript,
            injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        if onFootnote != nil {
            config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "localBookLink")
            config.userContentController.addUserScript(WKUserScript(source: Self.bookLinkScript,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
            config.userContentController.addUserScript(WKUserScript(source: Self.wideTableScript,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
        if onImage != nil {
            config.userContentController.add(context.coordinator, contentWorld: .defaultClient, name: "localBookImage")
            config.userContentController.addUserScript(WKUserScript(source: Self.bookImageScript,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
        if fixedPageBackground != nil {
            config.userContentController.addUserScript(WKUserScript(source: Self.fixedPageScript,
                injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
        }
        let view = WKWebView(frame: .zero, configuration: config)
        view.navigationDelegate = context.coordinator
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.contentInsetAdjustmentBehavior = .never
        let fixedSurface = fixedPageBackground.map { LocalEPUBFixedPageSurface(webView: view, loadingBackground: $0) }
        context.coordinator.fixedSurface = fixedSurface
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "mtsk-local-publication-offline",
            encodedContentRuleList: #"[{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]"#) {
                [weak view, weak coordinator = context.coordinator] list, error in
                guard let view, let coordinator, view.navigationDelegate === coordinator else { return }
                guard let list else {
                    coordinator.parent.onError("离线阅读配置失败：\(error?.localizedDescription ?? "未知错误")")
                    return
                }
                view.configuration.userContentController.add(list)
                coordinator.isReady = true
                coordinator.loadIfNeeded(view)
            }
        return fixedSurface.map { $0 as UIView } ?? view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let coordinator = context.coordinator
        guard let webView = coordinator.fixedSurface?.webView ?? view as? WKWebView else { return }
        if let fixedPageBackground { coordinator.fixedSurface?.loadingBackground = fixedPageBackground }
        let refocus = coordinator.parent.footnoteFocusRevision != footnoteFocusRevision
        coordinator.parent = self
        coordinator.loadIfNeeded(webView)
        if refocus {
            webView.evaluateJavaScript("globalThis.mtskLocalReading?.footnoteReference?.focus({preventScroll: true})",
                in: nil, in: .defaultClient) { _ in }
        }
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.isReady = false
        guard let view = coordinator.fixedSurface?.webView ?? view as? WKWebView else { return }
        view.navigationDelegate = nil
        view.stopLoading()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "localProgress", contentWorld: .defaultClient)
        view.configuration.userContentController.removeScriptMessageHandler(forName: "localTap", contentWorld: .defaultClient)
        if coordinator.parent.onFootnote != nil {
            view.configuration.userContentController.removeScriptMessageHandler(forName: "localBookLink", contentWorld: .defaultClient)
        }
        if coordinator.parent.onImage != nil {
            view.configuration.userContentController.removeScriptMessageHandler(forName: "localBookImage", contentWorld: .defaultClient)
        }
    }

    private static let observationScript = #"""
    (() => {
        if (document.head && !document.querySelector('meta[name=viewport]')) {
            const viewport = document.createElementNS('http://www.w3.org/1999/xhtml', 'meta');
            viewport.name = 'viewport';
            viewport.content = 'width=device-width,initial-scale=1';
            document.head.appendChild(viewport);
        }
        // Some publications leave their media controls to scripts that are
        // disabled for offline reading. Expose WebKit's built-in controls.
        for (const media of document.querySelectorAll('audio, video')) {
            media.removeAttribute('autoplay');
            media.setAttribute('controls', '');
            if (media.localName === 'video') media.setAttribute('playsinline', '');
        }
        function epubTypes(element) {
            const value = element.getAttributeNS('http://www.idpf.org/2007/ops', 'type')
                ?? element.getAttribute('epub:type') ?? '';
            return value.split(/\s+/);
        }
        function roles(element) {
            return (element.getAttribute('role') ?? '').split(/\s+/);
        }
        const reading = {
            revision: 0,
            isNoteReference(link) {
                return epubTypes(link).includes('noteref') || roles(link).includes('doc-noteref');
            },
            isolateFootnote(anchor) {
                const body = document.body;
                if (!anchor || !body?.contains(anchor) || anchor === body) return false;
                let note = anchor.matches('a:empty') ? anchor.closest('p,li,dd,aside') ?? anchor : anchor;
                for (let target = anchor; target !== body; target = target.parentElement) {
                    if (epubTypes(target).some(type => type === 'footnote' || type === 'endnote' || type === 'rearnote') ||
                        roles(target).some(role => role === 'doc-footnote' || role === 'doc-endnote')) {
                        note = target;
                        break;
                    }
                }
                // Leave the note in its author-styled ancestors and keep its original base URL.
                for (let branch = note; branch !== body; branch = branch.parentElement) {
                    for (const sibling of Array.from(branch.parentElement.childNodes)) {
                        if (sibling === branch) continue;
                        if (sibling.style) sibling.style.setProperty('display', 'none', 'important');
                        else if (sibling.nodeType === Node.TEXT_NODE) sibling.remove();
                    }
                    branch.removeAttribute('hidden');
                    if (branch.getAttribute('aria-hidden') === 'true') branch.removeAttribute('aria-hidden');
                    if (getComputedStyle(branch).display === 'none')
                        branch.style.setProperty('display', 'block', 'important');
                    if (getComputedStyle(branch).visibility === 'hidden')
                        branch.style.setProperty('visibility', 'visible', 'important');
                }
                this.noteIsolated = true;
                return true;
            },
            metrics() {
                if (this.fixedLayout) {
                    return { revision: this.revision, progress: 0, total: 1, page: 0, isAtAnchor: !!this.anchor };
                }
                const surface = document.scrollingElement || document.documentElement;
                const height = Math.max(0, surface.scrollHeight - innerHeight);
                const total = Math.max(1, Math.ceil(surface.scrollHeight / Math.max(1, innerHeight)));
                const progress = height > 0 ? Math.min(1, Math.max(0, scrollY / height)) : 0;
                const isAtAnchor = !!this.anchor?.isConnected &&
                    Math.abs(this.anchor.getBoundingClientRect().top - this.anchorTop) <= 2;
                return { revision: this.revision, progress, total, isAtAnchor, page: Math.round(progress * (total - 1)) };
            }
        };
        globalThis.mtskLocalReading = reading;
        function report() {
            if (!reading.revision || reading.restoring || reading.fixedLayout) return;
            const metrics = reading.metrics();
            reading.lastReportedAtAnchor = metrics.isAtAnchor;
            window.webkit.messageHandlers.localProgress.postMessage(metrics);
        }
        reading.report = report;
        function reportLayout() {
            reading.resizeWideTables?.();
            report();
        }
        let start;
        addEventListener('touchstart', event => {
            const touch = event.touches[0];
            start = touch ? { x: touch.clientX, y: touch.clientY, time: Date.now() } : null;
        }, { passive: true });
        addEventListener('touchend', event => {
            const touch = event.changedTouches[0], origin = start;
            start = null;
            report();
            if (!origin || !touch || Date.now() - origin.time > 350 ||
                Math.hypot(touch.clientX - origin.x, touch.clientY - origin.y) > 12) return;
            if (event.target.closest?.('a,button,input,textarea,select,video,audio') || reading.previewImageForTarget?.(event.target) ||
                String(getSelection()).length) return;
            if (touch.clientX >= innerWidth * 0.2 && touch.clientX <= innerWidth * 0.8)
                window.webkit.messageHandlers.localTap.postMessage(true);
        }, { passive: true });
        let timer;
        addEventListener('scroll', () => {
            clearTimeout(timer);
            timer = setTimeout(report, 150);
        }, { passive: true });
        addEventListener('resize', reportLayout);
        new ResizeObserver(reportLayout).observe(document.documentElement);
    })();
    """#

    private static let fixedPageScript = #"""
    globalThis.mtskLocalReading.prepareFixedCanvas = () => {
        function size(width, height) {
            // WebKit caps numeric viewport dimensions at 10,000 CSS pixels.
            return Number.isFinite(width) && Number.isFinite(height) &&
                width > 0 && height > 0 && width <= 10000 && height <= 10000 ? { width, height } : null;
        }
        const root = document.documentElement;
        if (root.localName === 'svg' && root.namespaceURI === 'http://www.w3.org/2000/svg') {
            const box = root.getAttribute('viewBox')?.trim().split(/[\s,]+/).map(Number);
            const canvas = box?.length === 4 && box.every(Number.isFinite) ? size(box[2], box[3]) : null;
            if (canvas) {
                root.setAttribute('width', '100%');
                root.setAttribute('height', '100%');
            }
            return canvas ?? {};
        }
        if (!document.head) return {};
        const [viewport, ...additionalViewports] = document.head.querySelectorAll('meta[name="viewport" i]');
        if (!viewport) return {};
        const dimensions = {};
        for (const match of viewport.content.matchAll(/(?:^|[,\s;])(width|height)\s*=\s*([^,\s;]+)/gi)) {
            dimensions[match[1].toLowerCase()] ??= Number(match[2]);
        }
        const canvas = size(dimensions.width, dimensions.height);
        const width = canvas?.width ?? 'device-width';
        const height = canvas?.height ?? 'device-height';
        for (const additional of additionalViewports) additional.remove();
        viewport.content = "width=" + width + ",height=" + height + ",initial-scale=1,minimum-scale=1,maximum-scale=1";
        return canvas ?? {};
    };
    """#

    private static let bookLinkScript = """
    document.addEventListener('click', event => {
        if (event.defaultPrevented || event.button > 0) return;
        const link = event.target.closest?.('a');
        const reading = globalThis.mtskLocalReading;
        if (!link || !reading) return;
        const href = link.getAttribute('href') ?? link.getAttributeNS('http://www.w3.org/1999/xlink', 'href');
        if (href === null) return;
        let destination;
        try { destination = new URL(href, link.baseURI); }
        catch { return; }
        if (destination.protocol !== 'file:') return;
        event.preventDefault();
        const isFootnote = !!destination.hash && reading.isNoteReference(link);
        if (isFootnote) reading.footnoteReference = link;
        window.webkit.messageHandlers.localBookLink.postMessage({
            url: destination.href, isFootnote, position: reading.metrics()
        });
    }, true);
    """

    private static let bookImageScript = """
    (() => {
        const reading = globalThis.mtskLocalReading;
        function previewImageForTarget(target) {
            const image = target.closest?.('img,image');
            if (!image || image.closest('a,button,input,textarea,select,video,audio,[contenteditable=true]')) return null;
            const svg = image.namespaceURI === 'http://www.w3.org/2000/svg';
            const href = svg ? image.getAttribute('href') || image.getAttributeNS('http://www.w3.org/1999/xlink', 'href')
                : image.currentSrc || image.getAttribute('src');
            if (!href) return null;
            try {
                const url = new URL(href, image.baseURI);
                return url.protocol === 'file:' ? { image, url } : null;
            } catch {
                return null;
            }
        }
        reading.previewImageForTarget = previewImageForTarget;
        document.addEventListener('click', event => {
            if (event.defaultPrevented || event.button > 0 || reading.restoring ||
                !reading.revision || String(getSelection()).length) return;
            const target = previewImageForTarget(event.target);
            if (!target) return;
            const { image, url } = target;
            const bounds = image.getBoundingClientRect();
            const visibleWidth = Math.min(innerWidth, bounds.right) - Math.max(0, bounds.left);
            const visibleHeight = Math.min(innerHeight, bounds.bottom) - Math.max(0, bounds.top);
            const alt = image.getAttribute('alt') || image.getAttribute('aria-label') ||
                image.closest('figure')?.querySelector('figcaption')?.textContent || '';
            event.preventDefault();
            window.webkit.messageHandlers.localBookImage.postMessage({
                url: url.href, alt: alt.trim(), fillsViewport: visibleWidth >= innerWidth * 0.8 && visibleHeight >= innerHeight * 0.8,
                position: reading.metrics()
            });
        }, true);
    })();
    """

    private static let wideTableScript = #"""
    (() => {
        const reading = globalThis.mtskLocalReading;
        const html = 'http://www.w3.org/1999/xhtml';
        let refreshTables;
        reading.prepareWideTables = label => {
            if (refreshTables) {
                refreshTables();
                return;
            }
            const tables = Array.from(document.getElementsByTagNameNS(html, 'table'))
                .filter(table => !table.parentElement.closest('table'));
            if (!tables.length) return;
            const wrappers = new Map();
            let viewportWidth, viewportHeight;
            const pixels = value => parseFloat(value) || 0;

            function measure(table) {
                const parent = table.parentElement;
                const style = getComputedStyle(parent);
                const bounds = parent.getBoundingClientRect();
                const left = pixels(style.paddingLeft), right = pixels(style.paddingRight);
                const contentWidth = parent.clientWidth - left - right;
                const viewportSpace = style.direction === 'rtl'
                    ? bounds.right - right - pixels(style.borderRightWidth)
                    : viewportWidth - bounds.left - left - pixels(style.borderLeftWidth);
                const available = Math.floor(Math.min(contentWidth, viewportSpace));
                const width = table.getBoundingClientRect().width;
                const margins = getComputedStyle(table);
                const occupied = width + Math.max(0, pixels(margins.marginLeft)) + Math.max(0, pixels(margins.marginRight));
                if (width <= 0 || available <= 0 || occupied <= available + 1) return null;
                for (let ancestor = parent; ancestor && ancestor !== document.body; ancestor = ancestor.parentElement) {
                    if (/^(auto|scroll)$/.test(getComputedStyle(ancestor).overflowX)
                        && ancestor.scrollWidth > ancestor.clientWidth + 1) return null;
                }
                return { table, width, available };
            }

            const sizing = document.createElementNS(html, 'style');
            sizing.textContent = 'mtsk-table-scroll > table { min-width:var(--mtsk-author-table-width)!important; }';
            document.head?.appendChild(sizing);
            refreshTables = () => {
                viewportWidth = document.documentElement.clientWidth;
                viewportHeight = innerHeight;
                if (viewportWidth <= 0) return;
                const anchor = !reading.restoring && reading.lastReportedAtAnchor ? reading.anchor : null;
                const focused = document.activeElement;
                const offsets = new Map();
                // Measure in the publisher's original hierarchy before deciding which tables need scrolling.
                for (const [table, wrapper] of wrappers) {
                    offsets.set(table, wrapper.scrollLeft);
                    wrapper.replaceWith(table);
                }
                wrappers.clear();
                const wideTables = tables.map(measure).filter(Boolean);
                for (const { table, width, available } of wideTables) {
                    const wrapper = document.createElementNS(html, 'mtsk-table-scroll');
                    wrapper.style.cssText = 'display:block;box-sizing:border-box;min-width:0;width:100%;overflow-x:auto';
                    wrapper.style.maxWidth = `${available}px`;
                    wrapper.style.setProperty('--mtsk-author-table-width', `${width}px`);
                    wrapper.setAttribute('role', 'region');
                    wrapper.setAttribute('aria-label', table.caption?.textContent.trim() || label);
                    wrapper.tabIndex = 0;
                    table.replaceWith(wrapper);
                    wrapper.appendChild(table);
                    wrappers.set(table, wrapper);
                }
                for (const [table, wrapper] of wrappers) wrapper.scrollLeft = offsets.get(table) ?? 0;
                if (focused !== document.activeElement) focused?.focus({ preventScroll: true });
                if (anchor?.isConnected) {
                    scrollTo(scrollX, scrollY + anchor.getBoundingClientRect().top - reading.anchorTop);
                    reading.anchorTop = anchor.getBoundingClientRect().top;
                }
            };
            reading.resizeWideTables = () => {
                if (document.documentElement.clientWidth !== viewportWidth || innerHeight !== viewportHeight) refreshTables();
            };
            let scheduled = false;
            function refreshAfterLoad() {
                if (scheduled) return;
                scheduled = true;
                requestAnimationFrame(() => {
                    scheduled = false;
                    refreshTables();
                    reading.report();
                });
            }
            document.fonts?.addEventListener('loadingdone', refreshAfterLoad);
            document.addEventListener('load', event => {
                if (event.target.closest?.('table')) refreshAfterLoad();
            }, true);
            refreshTables();
        };
    })();
    """#

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        private struct Request: Equatable {
            let document: URL
            let fragment: String?
            let revision: Int

            init(url: URL, revision: Int) {
                var components = URLComponents(url: url, resolvingAgainstBaseURL: true)
                fragment = components?.fragment
                components?.fragment = nil
                components?.query = nil
                document = components?.url ?? url
                self.revision = revision
            }
        }

        var parent: LocalEPUBReader
        var isReady = false
        weak var fixedSurface: LocalEPUBFixedPageSurface?
        private var request: Request?
        private var navigation: WKNavigation?
        private var appliedStyle: LocalPublicationStyle?
        private var positionRevision = 0
        private var restoredRevision: Int?

        init(_ parent: LocalEPUBReader) { self.parent = parent }

        func loadIfNeeded(_ view: WKWebView) {
            guard isReady else { return }
            let next = Request(url: parent.url, revision: parent.navigationRevision)
            let previous = request
            request = next
            if previous?.document != next.document {
                positionRevision += 1
                restoredRevision = nil
                appliedStyle = nil
                fixedSurface?.beginPageLoad()
                navigation = view.loadFileURL(next.document, allowingReadAccessTo: parent.root)
            } else if navigation == nil, previous != next || appliedStyle != parent.style {
                applyPosition(view, request: next, preservePosition: previous == next)
            }
        }

        private func applyPosition(_ view: WKWebView, request: Request, preservePosition: Bool) {
            positionRevision += 1
            let revision = positionRevision
            restoredRevision = nil
            appliedStyle = parent.style
            let arguments: [String: Any] = [
                "revision": revision, "fragment": request.fragment ?? "", "css": parent.style.css,
                "progression": parent.initialProgression, "preservePosition": preservePosition,
                "isolatesFootnote": parent.isolatesFootnote, "adaptsWideTables": parent.adaptsWideTables,
                "fixedLayout": fixedSurface != nil,
                "tableScrollLabel": String(localized: "可横向滚动的表格")
            ]
            view.callAsyncJavaScript("""
                const reading = globalThis.mtskLocalReading;
                reading.revision = revision;
                reading.restoring = true;
                reading.fixedLayout = fixedLayout;
                const html = 'http://www.w3.org/1999/xhtml';
                if (document.head) {
                    if (!reading.style) {
                        reading.style = document.createElementNS(html, 'style');
                        document.head.appendChild(reading.style);
                    }
                    reading.style.textContent = css;
                }
                const target = fragment ? document.getElementById(fragment) || document.getElementsByName?.(fragment)?.[0] : null;
                if (fixedLayout) {
                    // The native viewport is about to change. Report the page before waiting on layout in WebKit.
                    reading.pageCanvas ??= reading.prepareFixedCanvas();
                    reading.anchor = target;
                    reading.restoring = false;
                    return { ...reading.metrics(), canvas: reading.pageCanvas };
                }
                const ratio = preservePosition ? reading.metrics().progress : progression;
                if (isolatesFootnote && !reading.noteIsolated && !reading.isolateFootnote(target)) return null;
                await document.fonts?.ready;
                await new Promise(resolve => requestAnimationFrame(resolve));
                if (reading.revision !== revision) return null;
                if (adaptsWideTables) reading.prepareWideTables(tableScrollLabel);
                const anchor = !preservePosition && !isolatesFootnote ? target : null;
                if (anchor) {
                    anchor.scrollIntoView();
                } else {
                    const surface = document.scrollingElement || document.documentElement;
                    scrollTo(0, Math.max(0, surface.scrollHeight - innerHeight) * Math.min(1, Math.max(0, ratio)));
                }
                await new Promise(resolve => requestAnimationFrame(resolve));
                if (reading.revision !== revision) return null;
                if (!preservePosition) {
                    reading.anchor = anchor;
                    reading.anchorTop = anchor?.getBoundingClientRect().top;
                }
                const metrics = reading.metrics();
                reading.lastReportedAtAnchor = metrics.isAtAnchor;
                reading.restoring = false;
                return metrics;
                """, arguments: arguments, in: nil, in: .defaultClient) { [weak self] result in
                guard let self, self.isReady, self.positionRevision == revision else { return }
                switch result {
                case .success(let metrics):
                    if self.parent.isolatesFootnote && !(metrics is [String: Any]) {
                        self.parent.onError("书中找不到这条脚注。")
                        return
                    }
                    if let fixedSurface = self.fixedSurface {
                        let coordinates = (metrics as? [String: Any])?["canvas"] as? [String: Any]
                        let size: CGSize?
                        if let width = coordinates?["width"] as? Double, let height = coordinates?["height"] as? Double,
                           width.isFinite, height.isFinite, width > 0, height > 0 {
                            size = CGSize(width: width, height: height)
                        } else { size = nil }
                        fixedSurface.showPage(canvas: size, resetZoom: !preservePosition)
                    }
                    self.restoredRevision = revision
                    self.publishPosition(metrics, restored: true)
                case .failure(let error):
                    self.parent.onError("阅读位置无法恢复：\(error.localizedDescription)")
                }
            }
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard isReady, message.frameInfo.isMainFrame else { return }
            if message.name == "localTap" {
                parent.onTap()
            } else if message.name == "localProgress" {
                publishPosition(message.body, restored: false)
            } else if message.name == "localBookImage", let onImage = parent.onImage,
                      let data = message.body as? [String: Any], let position = data["position"] as? [String: Any],
                      let restoredRevision, position["revision"] as? Int == restoredRevision,
                      let value = data["url"] as? String, let url = URL(string: value) {
                let image = relativeBookLink(url).flatMap {
                    LocalEPUBImageReference(path: $0, root: parent.root, alternativeText: data["alt"] as? String ?? "")
                }
                publishPosition(position, restored: false)
                onImage(image, data["fillsViewport"] as? Bool == true)
            } else if message.name == "localBookLink", let link = message.body as? [String: Any],
                      let value = link["url"] as? String, let url = URL(string: value), let path = relativeBookLink(url) {
                if let position = link["position"] { publishPosition(position, restored: false) }
                if link["isFootnote"] as? Bool == true { parent.onFootnote?(path) }
                else { parent.onLink(path) }
            }
        }

        private func publishPosition(_ value: Any, restored: Bool) {
            guard let restoredRevision, let metrics = value as? [String: Any],
                  metrics["revision"] as? Int == restoredRevision,
                  let progress = metrics["progress"] as? Double, progress.isFinite,
                  let page = metrics["page"] as? Int, let total = metrics["total"] as? Int, total > 0 else { return }
            parent.onPosition(LocalEPUBScrollPosition(progression: min(max(progress, 0), 1),
                page: min(max(page, 0), total - 1), totalPages: total,
                restored: restored, isAtAnchor: metrics["isAtAnchor"] as? Bool == true))
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard navigation === self.navigation, let request else { return }
            self.navigation = nil
            applyPosition(webView, request: request, preservePosition: false)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard let url = action.request.url, let path = relativeBookLink(url) else {
                decisionHandler(.cancel)
                return
            }
            if action.navigationType == .linkActivated, action.targetFrame?.isMainFrame != false {
                decisionHandler(.cancel)
                parent.onLink(path)
            } else {
                decisionHandler(.allow)
            }
        }

        private func relativeBookLink(_ url: URL) -> String? {
            guard url.isFileURL else { return nil }
            let prefix = parent.root.standardizedFileURL.resolvingSymlinksInPath().path + "/"
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard path.hasPrefix(prefix) else { return nil }
            let relative = String(path.dropFirst(prefix.count))
            let encoded = relative.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "%#?"))) ?? relative
            let fragment = URLComponents(url: url, resolvingAgainstBaseURL: true)?.percentEncodedFragment
            return encoded + (fragment.map { "#" + $0 } ?? "")
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            guard navigation === self.navigation else { return }
            self.navigation = nil
            let failure = error as NSError
            guard failure.domain != NSURLErrorDomain || failure.code != NSURLErrorCancelled else { return }
            parent.onError("章节打开失败：\(error.localizedDescription)")
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            self.webView(webView, didFail: navigation, withError: error)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            parent.onError("阅读页面已释放，轻点重试。")
        }
    }
}
