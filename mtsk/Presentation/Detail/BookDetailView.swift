//
//  BookDetailView.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import SwiftUI

struct BookDetailView: View {
    private enum ActiveReader: Identifiable {
        case text(ReaderViewModel)
        case comic(ComicLaunchContext)
        case video(VideoReaderRoute)
        case videoPlayer(VideoPlayerViewModel)

        var id: String {
            switch self {
            case .text:
                return "text"
            case .comic:
                return "comic"
            case .video:
                return "video"
            case .videoPlayer:
                return "videoPlayer"
            }
        }
    }

    private struct SourceSwitchPresentation: Hashable, Identifiable {
        var id: String { "source-switch" }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var container: DependencyContainer
    @AppStorage("fanjianZi") private var globalFanjianMode = 0
    @StateObject var viewModel: BookDetailViewModel
    @State private var showActionTips = false
    @State private var actionTipMessage = ""
    @State private var actionTipAllowsAuthRetry = false
    @State private var actionTipAllowsCatalogRecovery = false
    @State private var bookshelfNotice: String?
    @AppStorage(BookshelfCustomGroups.storageKey) private var bookshelfGroupsJSON = ""
    @State private var activeReader: ActiveReader?
    @State private var presentedCatalog: CatalogPresentation?

    private struct CatalogPresentation: Identifiable {
        let list: ChapterListViewModel
        var id: ObjectIdentifier { ObjectIdentifier(list) }
    }
    @State private var isOpeningReader = false
    @State private var isMediaCatalogPresented = false
    @State private var pendingCatalogChapter: ChapterItem?
    @State private var sourceSwitchPresentation: SourceSwitchPresentation?
    /// 从本页打开的漫画阅读器里点「换源」：换源页挂在阅读器的导航目标里面，叠在阅读器上。
    /// 和 sourceSwitchPresentation 并列挂在本页时，两个 isPresented 目标同时为真，SwiftUI 会把阅读器连同本页一起退掉。
    @State private var readerSourceSwitchPresentation: SourceSwitchPresentation?
    /// 新版：简介展开状态。
    @State private var isIntroExpanded = false
    /// 原生香色书源配了 `shupingList` 时才有值：详情页的「书评」入口。
    @State private var reviewContext: XBSCommunityContext?
    @State private var legadoContentSource: LegadoBookSource?
    @State private var isOpeningSourceReviews = false
    @State private var isReviewSheetPresented = false
    @State private var showsCoverPicker = false
    private let autoPresentSourceSwitch: Bool
    /// 书架上的阅读器请求换源时推入本页：换源成功后交回结果，由书架原地换掉下面那个阅读器，
    /// 而不是在本页上再推一个新阅读器（那样返回会回到换源前的旧阅读器）。
    private let onSourceSwitchCompleted: ((PreparedSourceSwitch) -> Void)?

    private var detailCoverAnchorID: String { "detail:\(viewModel.bookID)" }

    private var effectiveFanjianMode: Int {
        viewModel.bookExtra?.effectiveFanjianMode(global: globalFanjianMode) ?? globalFanjianMode
    }

    init(
        viewModel: BookDetailViewModel,
        autoPresentSourceSwitch: Bool = false,
        onSourceSwitchCompleted: ((PreparedSourceSwitch) -> Void)? = nil
    ) {
        _viewModel = StateObject(wrappedValue: viewModel)
        self.autoPresentSourceSwitch = autoPresentSourceSwitch
        self.onSourceSwitchCompleted = onSourceSwitchCompleted
    }

    var body: some View {
        bodyContent
            .overlay(alignment: .top) {
                if let bookshelfNotice {
                    AppToastBanner(message: bookshelfNotice)
                        .padding(.top, AppSpacing.compact)
                        .allowsHitTesting(false)
                }
            }
            .task(id: bookshelfNotice) {
                guard bookshelfNotice != nil else { return }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if !Task.isCancelled { bookshelfNotice = nil }
            }
            .task(id: viewModel.item.sourceID) {
                guard !autoPresentSourceSwitch else { return }
                legadoContentSource = nil
                reviewContext = nil
                guard let stored = try? await container.sourceRepository.fetchSource(alias: viewModel.item.sourceID) else { return }
                let context = await XBSCommunityContext.load(stored: stored, container: container)
                guard !Task.isCancelled else { return }
                legadoContentSource = stored.normalized.legadoSource
                reviewContext = context?.source.supportsBookReviews == true ? context : nil
            }
            .sheet(isPresented: $isMediaCatalogPresented, onDismiss: {
                // 等目录收起再推阅读页：iOS 15/16 在 sheet 收起途中 push 会被吞掉。
                guard let chapter = pendingCatalogChapter else {
                    if viewModel.supportsVideoReader { Task { await viewModel.refreshReadingProgress() } }
                    return
                }
                pendingCatalogChapter = nil
                startReading(at: chapter)
            }) {
                if viewModel.supportsVideoReader, let list = viewModel.chapterListViewModel {
                    // Present from the visible catalog; do not race its dismissal on iOS 16.
                    CompatibleNavigationRoot { ChapterListView(viewModel: list) }
                } else {
                    MediaCatalogSheet(
                        title: viewModel.detail?.displayTitle ?? viewModel.item.bookName,
                        fanjianMode: effectiveFanjianMode,
                        currentChapterURL: viewModel.currentProgress?.chapterURL,
                        currentChapterTitle: viewModel.currentProgress?.chapterTitle,
                        load: { await viewModel.loadMediaCatalog() },
                        onSelect: { chapter in
                            pendingCatalogChapter = chapter
                            isMediaCatalogPresented = false
                        }
                    )
                }
            }
            .sheet(isPresented: $isReviewSheetPresented) {
                if let reviewContext {
                    XBSBookReviewSheet(
                        context: reviewContext,
                        detailURL: viewModel.detail?.url ?? viewModel.item.detailUrl,
                        book: [
                            "bookName": viewModel.detail?.bookName ?? viewModel.item.bookName,
                            "author": viewModel.detail?.author ?? viewModel.item.author ?? "",
                            "coverUrl": viewModel.detail?.cover ?? viewModel.item.cover ?? "",
                            "intro": viewModel.detail?.desc ?? viewModel.item.desc ?? ""
                        ],
                        title: viewModel.detail?.displayTitle ?? viewModel.item.bookName
                    )
                }
            }
            #if canImport(UIKit)
            .sheet(isPresented: $showsCoverPicker) {
                if let detail = viewModel.detail, viewModel.isInBookshelf {
                    SourceCoverPickerSheet(
                        initialTitle: detail.displayTitle,
                        author: detail.author,
                        currentSourceID: detail.sourceID,
                        currentCoverURL: detail.cover,
                        preferredSourceType: viewModel.currentSourceType,
                        useCase: container.searchBookCoversUseCase
                    ) { data in
                        try await viewModel.updateCustomCover(data)
                        bookshelfNotice = String(localized: "已更新书籍封面")
                    }
                }
            }
            #endif
    }

    private var bodyContent: some View {
        Group {
        if autoPresentSourceSwitch {
            sourceSwitchPage
        } else if appearance.usesInkLayout {
            inkContent
        } else {
        VStack(spacing: 0) {
            topBar
            separator

            if viewModel.isLoading, viewModel.detail != nil {
                HStack(spacing: AppSpacing.small) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在刷新数据中...")
                        .appFont(size: 13, weight: .medium)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                separator
            }

            ScrollView {
                if let detail = viewModel.displayDetail {
                    VStack(alignment: .leading, spacing: 0) {
                        bookSummarySection(detail: detail)
                        if viewModel.detail != nil {
                            separator
                            detailSection(title: "简介") {
                                introSection(detail: detail)
                            }
                            separator
                            detailSection(title: sourceSectionTitle) {
                                sourceSection(detail: detail)
                            }
                            if viewModel.isInBookshelf {
                                separator
                                detailSection(title: "书架设置") {
                                    bookshelfSettingsSection
                                }
                            }
                            separator
                            detailSection(title: "目录") {
                                catalogSection(detail: detail)
                            }
                        } else {
                            initialDetailLoadingIndicator
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 10)
                    .padding(.bottom, 18)
                    .appReadableWidth()
                } else if let errorMessage = viewModel.errorMessage {
                    detailErrorStateView(message: errorMessage)
                }
            }
        }
        }
        }
        .background(InkPaper.pageCanvas)
        .bookDetailBottomActionBar {
            if !autoPresentSourceSwitch && !appearance.usesInkLayout {
                bottomActionBar
            }
        }
        .task {
            guard !autoPresentSourceSwitch else { return }
            if viewModel.detail == nil {
                await viewModel.load()
            } else {
                await viewModel.refreshReadingProgress()
            }
        }
        // 不再 navigationBarBackButtonHidden：iOS 26 起没有返回键的页面收不到系统左滑返回。
        // 栏本身已由 hidesNavigationBarCompat 隐藏（iOS 26 起是全透明、不接触摸），返回键不会露出来。
        .hidesNavigationBarCompat(
            !autoPresentSourceSwitch || AppSkinLayout.active.sourceSwitchPage.isInk,
            onBodySwipeBack: autoPresentSourceSwitch ? nil : { dismiss() }
        )
        .hidesTabBarOnPush()
        .alert("功能提示", isPresented: $showActionTips) {
            if actionTipAllowsAuthRetry {
                Button("登录后重试") {
                    presentAuthLoginForDetail(reason: actionTipMessage)
                }
                Button("取消", role: .cancel) {}
            } else if actionTipAllowsCatalogRecovery {
                Button("重新加载目录") {
                    Task {
                        await viewModel.chapterListViewModel?.load(forceRefresh: true)
                        startReading()
                    }
                }
                Button("换一个书源") { sourceSwitchPresentation = SourceSwitchPresentation() }
                Button("取消", role: .cancel) {}
            } else {
                Button("知道了", role: .cancel) {}
            }
        } message: {
            Text(actionTipMessage)
        }
        .onChangeCompat(of: viewModel.errorMessage ?? "") { message in
            guard !message.isEmpty, viewModel.detail != nil else { return }
            showTip(message, allowAuthRetry: viewModel.accessFailure?.kind == .authentication)
        }
        .onChangeCompat(of: activeReader?.id) { id in
            if id == nil {
                BookOpenAnimator.shared.forgetCover(bookID: detailCoverAnchorID)
                Task { await viewModel.refreshReadingProgress() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookshelfDidChange)) { notification in
            guard notification.object as? String == viewModel.bookID else { return }
            Task { await viewModel.refreshReadingProgress() }
        }
        // 有声书播放器在根视图全屏呈现：收起后刷新「收听至」。
        .onReceive(AudioBookSessionStore.shared.$isFullPlayerPresented.removeDuplicates().dropFirst()) { presented in
            guard !presented, viewModel.supportsAudioPlayer else { return }
            Task { await viewModel.refreshReadingProgress() }
        }
        .onChangeCompat(of: viewModel.lastCompletedSwitch) { prepared in
            // 漫画换源闭环：新源提交成功后，用新 context 重建漫画 session。
            // Bootstrap 侧按 bookID 变化丢弃旧 VM/autosave 并按 ComicProgressMigration
            // 恢复 mappedChapter 位置；旧 session 已在换源入口冻结，不会写回旧书。
            guard let prepared, BookSourceKind.isComic(viewModel.currentSourceType) else { return }
            if let onSourceSwitchCompleted {
                onSourceSwitchCompleted(prepared)
                return
            }
            activeReader = .comic(ComicReaderBootstrapView.switchedContext(from: prepared))
        }
        .fullScreenCover(item: $presentedCatalog, onDismiss: {
            Task { await viewModel.refreshReadingProgress() }
        }) { catalog in
            CompatibleNavigationRoot { ChapterListView(viewModel: catalog.list) }
        }
        .readingFlowDestination(item: $activeReader) { presentation in
            switch presentation {
            case .text(let vm):
                ReaderView(viewModel: vm)
                    .environment(\.bookCloseAction, BookCloseAction { closeTextReader() })
                    .environment(\.bookInteractiveCloseAction, BookInteractiveCloseAction(
                        canBegin: { BookOpenAnimator.shared.canBeginInteractiveClose(bookID: detailCoverAnchorID) },
                        begin: { BookOpenAnimator.shared.beginInteractiveClose(bookID: detailCoverAnchorID, onFinish: {
                            BookOpenAnimator.shared.forgetCover(bookID: detailCoverAnchorID)
                        }) },
                        update: { BookOpenAnimator.shared.updateInteractiveClose(progress: $0) },
                        finish: { BookOpenAnimator.shared.finishInteractiveClose() },
                        commit: {
                            BookOpenAnimator.shared.commitInteractiveClose {
                                var transaction = Transaction()
                                transaction.disablesAnimations = true
                                withTransaction(transaction) { activeReader = nil }
                            }
                        },
                        cancel: { BookOpenAnimator.shared.cancelInteractiveClose() }
                    ))
            case .comic(let context):
                ComicReaderBootstrapView(
                    context: context,
                    container: container,
                    onRequestSourceSwitch: { readerSourceSwitchPresentation = SourceSwitchPresentation() },
                    onDismiss: { activeReader = nil }
                )
                .compatibleNavigationDestination(item: $readerSourceSwitchPresentation) { _ in
                    sourceSwitchPage
                }
            case .video(let route):
                VideoReaderView(route: route)
            case .videoPlayer(let vm):
                VideoPlayerView(viewModel: vm)
            }
        }
        .compatibleNavigationDestination(item: $sourceSwitchPresentation) { _ in
            sourceSwitchPage
        }
        .pageLifecycleLog("BookDetailView") {
            "bookID=\(viewModel.bookID) loading=\(viewModel.isLoading) hasDetail=\(viewModel.detail != nil)"
        }
    }

    // MARK: - 新版「纸墨」详情页（参考墨卷 / 微信读书）

    /// 墨绿主操作色（参考图里的「继续阅读」）。
    /// 纸墨详情页的墨绿；灯下换成陶土色（全 App 只有一个强调色）。
    private static var inkGreen: Color { BookDetailAppearanceKind.active.primaryActionColor }
    /// 详情页外观，取值见 AppComponentAppearanceKinds.swift。
    private var appearance: BookDetailAppearanceKind { BookDetailAppearanceKind.active }
    /// 平纸、发丝线、宋体标题，不铺卡片、不画色雾和彩色投影（灯下）。
    private var flat: Bool { appearance.usesFlatPaper }
    /// 顶栏按钮是半透明圆片（灯下）。
    private var roundTopBar: Bool { appearance.usesCircularTopBarButtons }

    /// 封面模糊作底；封面在左，右侧标签 + 大号宋体书名 + 作者；下面主按钮、进度、
    /// 三栏数据、简介、书源、目录。所有操作与经典完全一致。
    private var inkContent: some View {
        ZStack(alignment: .top) {
            ScrollView {
                if let detail = viewModel.displayDetail {
                    if appearance.usesSpreadCoverHero {
                        yelanHero(detail: detail)
                            .background(alignment: .top) { yelanAmbient(detail: detail) }
                    } else if appearance.usesCenteredCoverHero { dengxiaHero(detail: detail) }
                    VStack(alignment: .leading, spacing: 16) {
                        if !appearance.usesCenteredCoverHero && !appearance.usesSpreadCoverHero {
                            inkHero(detail: detail)
                            inkActionRow(detail: detail)
                        }
                        if viewModel.detail != nil {
                            if let list = viewModel.chapterListViewModel {
                                InkDetailReadingProgress(list: list, progress: viewModel.currentProgress, accent: Self.inkGreen)
                            }
                            inkCard(title: "简介") { inkIntro(detail: detail) }
                            inkSourceRow(detail: detail)
                            if viewModel.isInBookshelf {
                                inkCard(title: "书架设置") { bookshelfSettingsSection }
                            }
                            inkCatalogBlock(detail: detail)
                            if viewModel.isLoading {
                                HStack(spacing: AppSpacing.small) {
                                    ProgressView().controlSize(.small)
                                    Text("正在刷新数据…")
                                        .appFont(size: 13, weight: .medium)
                                        .foregroundStyle(InkPaper.inkSecondary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        } else {
                            initialDetailLoadingIndicator
                        }
                    }
                    .padding(.horizontal, flat ? 16 : 20)
                    .padding(.top, flat ? 26 : 0)
                    .padding(.bottom, 30)
                    .appReadableWidth()
                    .background(alignment: .top) {
                        if appearance.showsCoverBackdrop { inkBackdrop(detail: detail) }
                    }
                } else if let errorMessage = viewModel.errorMessage {
                    detailErrorStateView(message: errorMessage)
                        .padding(.top, 80)
                }
            }
            .ignoresSafeArea(.container, edges: appearance.usesSpreadCoverHero ? .top : [])
            inkTopBar
        }
        .background { if appearance.usesPaperBackdrop { DengxiaBackdrop() } }
    }

    private var initialDetailLoadingIndicator: some View {
        HStack(spacing: AppSpacing.small) {
            ProgressView().controlSize(.small)
            Text("正在加载书籍详情…")
                .appFont(size: 13, weight: .medium)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.compact)
    }

    // MARK: 夜阑详情顶部（封面铺开）

    /// 可见的铺开区域高度；封面图比它高一截，裁切锚点偏上，主体不被裁掉。
    private let yelanSpreadHeroHeight: CGFloat = 360
    private let yelanSpreadCoverHeight: CGFloat = 452

    /// 封面保持固定的可见高度，书名和作者按内容高度撑开操作区。
    private func yelanHero(detail: BookDetailModel) -> some View {
        VStack(spacing: 8) {
            ZStack(alignment: .top) {
                GeometryReader { proxy in
                    ZStack(alignment: .top) {
                        yelanSpreadCover(detail: detail, width: proxy.size.width)
                        LinearGradient(colors: [Color.black.opacity(0.42), .clear],
                                       startPoint: .top, endPoint: .bottom)
                            .frame(height: 110)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                    .mask(yelanSpreadMask)
                }
                .frame(height: yelanSpreadHeroHeight)

                LinearGradient(
                    colors: [.clear, .black.opacity(heroTitleScrim), .black.opacity(heroTitleScrim), .clear],
                    startPoint: .top, endPoint: .bottom
                )
                .frame(height: 150)
                .blur(radius: 22)
                .offset(y: 216)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

                VStack(spacing: 10) {
                    Text(detail.displayTitle)
                        .appFont(size: 32, weight: .heavy)
                        .foregroundStyle(YelanStyle.heroText)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .shadow(color: .black.opacity(0.62), radius: 26, x: 0, y: 2)
                        .accessibilityIdentifier("detail.yelan.title")
                    Text(yelanMetaLine(detail: detail))
                        .appFont(size: 12.5, weight: .medium)
                        .foregroundStyle(YelanStyle.heroSecondaryText)
                        .lineLimit(1)
                        .accessibilityIdentifier("detail.yelan.metadata")
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 22)
                .padding(.top, 262)
            }
            yelanActionRow
                .padding(.horizontal, 20)
        }
    }

    private func yelanSpreadCover(detail: BookDetailModel, width: CGFloat) -> some View {
        let image = DecodedCoverImageView(
            sourceID: detail.sourceID,
            coverURL: detail.cover,
            localPath: viewModel.customCoverLocalPath,
            width: width,
            height: yelanSpreadCoverHeight,
            cornerRadius: 0,
            showsSpine: false
        ) {
            YelanDefaultCoverView(seed: detail.sourceID + detail.title, width: width, height: yelanSpreadCoverHeight)
        }
        .frame(width: width, height: yelanSpreadHeroHeight, alignment: .top)
        .clipped()
        .accessibilityHidden(true)

        return Group {
            if viewModel.isInBookshelf {
                Button {
                    showsCoverPicker = true
                } label: {
                    image.contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更换封面")
                .accessibilityIdentifier("detail.changeCover.button")
            } else {
                image
            }
        }
        .bookCoverAnchor(detailCoverAnchorID)
    }

    /// 书名区压暗强度：日间封面偏亮，要多补一点；夜间已经有暗色雾。
    private var heroTitleScrim: Double { colorScheme == .dark ? 0.16 : 0.3 }

    /// 封面向下溶解：上 58% 不透明，之后逐渐透明，底部完全化进页面。
    private var yelanSpreadMask: some View {
        LinearGradient(
            stops: [
                .init(color: .black, location: 0),
                .init(color: .black, location: 0.58),
                .init(color: .black.opacity(0.62), location: 0.76),
                .init(color: .black.opacity(0.2), location: 0.92),
                .init(color: .clear, location: 1)
            ],
            startPoint: .top, endPoint: .bottom
        )
    }

    /// 铺开封面后面的封面色雾：模糊后的封面，上浓下淡，封面溶解下来正好接上。
    private func yelanAmbient(detail: BookDetailModel) -> some View {
        GeometryReader { proxy in
            DecodedCoverImageView(
                sourceID: detail.sourceID,
                coverURL: detail.cover,
                localPath: viewModel.customCoverLocalPath,
                width: proxy.size.width,
                height: 520,
                cornerRadius: 0,
                showsSpine: false
            ) {
                YelanDefaultCoverView(
                    seed: detail.sourceID + detail.title,
                    width: proxy.size.width,
                    height: 520
                )
            }
            .frame(width: proxy.size.width, height: 520, alignment: .top)
            .blur(radius: 64)
            .saturation(1.7)
            .brightness(-0.38)
            .opacity(0.72)
            .mask(
                LinearGradient(colors: [.black, .black.opacity(0.62), .clear],
                               startPoint: .top, endPoint: .bottom)
            )
        }
        .frame(height: 520)
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func yelanMetaLine(detail: BookDetailModel) -> String {
        var parts: [String] = []
        if let author = detail.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            parts.append(author)
        }
        if let category = inkCategoryText(detail: detail) { parts.append(category) }
        if let status = inkStatusText(detail: detail) { parts.append(status) }
        if let words = viewModel.item.wordCount?.nonEmptySingleLine { parts.append(words) }
        return parts.isEmpty ? " " : parts.joined(separator: " · ")
    }

    /// 白底墨字（夜间）/ 墨底纸字（日间）的胶囊主按钮 + 两枚圆片。
    private var yelanActionRow: some View {
        let side = appearance.mediaCatalogButtonSize
        let radius = appearance.actionButtonRadius
        let catalogIcon = Image(systemName: "list.bullet.indent")
            .font(.system(size: 19, weight: .semibold))
            .foregroundStyle(InkPaper.ink)
            .frame(width: side, height: side)
            .background(Circle().fill(InkPaper.surface))
            .overlay(Circle().strokeBorder(InkPaper.outline, lineWidth: 0.6))
            .contentShape(Circle())
        return HStack(spacing: 10) {
            Button { startReading() } label: {
                HStack(spacing: 8) {
                    Image(systemName: viewModel.supportsAudioPlayer ? "headphones" : "book.pages")
                        .font(.system(size: 17, weight: .semibold))
                    Text(readTitle)
                        .appFont(size: 16, weight: .bold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundStyle(appearance.primaryActionTextColor)
                .frame(maxWidth: .infinity)
                .frame(height: appearance.actionButtonHeight)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(canRead ? appearance.primaryActionColor : Color(.systemGray4))
                )
                .shadow(color: .black.opacity(0.3), radius: 12, x: 0, y: 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .disabled(isOpeningReader || viewModel.detail == nil)
            .accessibilityIdentifier("detail.startReading.button")

            Button(action: toggleBookshelf) {
                Image(systemName: viewModel.isInBookshelf ? "checkmark" : "plus")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(viewModel.isInBookshelf ? YelanStyle.accent : InkPaper.ink)
                    .frame(width: side, height: side)
                    .background(Circle().fill(InkPaper.surface))
                    .overlay(Circle().strokeBorder(InkPaper.outline, lineWidth: 0.6))
                    .contentShape(Circle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .disabled(viewModel.isBookshelfActionRunning || viewModel.detail == nil)
            .contextMenu { bookshelfDestinationActions }
            .accessibilityLabel(bookshelfActionTitle)
            .accessibilityIdentifier(
                viewModel.isInBookshelf
                    ? "detail.removeFromBookshelf.button"
                    : "detail.addToBookshelf.button"
            )

            if let chapterListViewModel = viewModel.chapterListViewModel,
               viewModel.supportsTextReader || viewModel.supportsAudioPlayer {
                catalogLink(chapterListViewModel) {
                    catalogIcon
                }
                .buttonStyle(AppPressableButtonStyle())
                .accessibilityLabel("目录")
                .accessibilityIdentifier("detail.hero.catalog.button")
            } else if viewModel.detail != nil, viewModel.supportsComicReader || viewModel.supportsVideoReader {
                Button {
                    isMediaCatalogPresented = true
                } label: {
                    catalogIcon
                }
                .buttonStyle(AppPressableButtonStyle())
                .accessibilityLabel("目录")
                .accessibilityIdentifier("detail.hero.catalog.button")
            }
        }
    }

    // MARK: 灯下详情顶部

    private var canRead: Bool {
        viewModel.supportsTextReader || viewModel.supportsAudioPlayer || viewModel.supportsComicReader || viewModel.supportsVideoReader
    }

    private var readTitle: String {
        isOpeningReader ? "正在打开…"
            : (viewModel.supportsVideoReader ? "播放视频"
               : (viewModel.supportsAudioPlayer ? "开始收听"
                  : (viewModel.supportsComicReader ? "开始看漫画"
                     : (viewModel.currentProgress != nil ? "继续阅读" : "开始阅读"))))
    }

    /// 整本封面立在页面正中，带柔和投影；下面墨色宋体书名、「作者 著」、
    /// 暖色标签，陶土色开始阅读 + 半透明白底加入书架。不裁封面、不压暗。
    private func dengxiaHero(detail: BookDetailModel) -> some View {
        let tags = [inkTags(detail: detail).prefix(2).joined(separator: " · "),
                    viewModel.item.wordCount?.nonEmptySingleLine].compactMap { $0 }.filter { !$0.isEmpty }
        let coverWidth: CGFloat = 164
        let coverHeight: CGFloat = 233
        return VStack(spacing: 0) {
            DengxiaCover(sourceID: detail.sourceID, coverURL: detail.cover, localPath: viewModel.customCoverLocalPath, title: detail.displayTitle,
                         author: detail.author, width: coverWidth, height: coverHeight, cornerRadius: 7, shadow: false)
                .modifier(DengxiaLiftedShadow())
                .bookCoverAnchor(detailCoverAnchorID)
                .contentShape(Rectangle())
                .onTapGesture { if viewModel.isInBookshelf { showsCoverPicker = true } }
            .padding(.top, 70)
            Text(detail.displayTitle)
                .kerning(2)
                .dengxiaSerif(size: 28, bold: true)
                .foregroundStyle(InkPaper.ink)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .padding(.top, 26)
            Text("\(detail.author ?? "未知作者")　著")
                .appFont(size: 14)
                .foregroundStyle(InkPaper.inkSecondary)
                .lineLimit(1)
                .padding(.top, 6)
            if !tags.isEmpty {
                Text(tags.joined(separator: " · "))
                    .kerning(1)
                    .appFont(size: 12, weight: .medium)
                    .foregroundStyle(Dengxia.link)
                    .lineLimit(1)
                    .padding(.top, 8)
            }
            HStack(spacing: 10) {
                Button { startReading() } label: {
                    Text(readTitle)
                        .appFont(size: 16, weight: .medium)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .background(Capsule().fill(canRead ? InkPaper.accent : Color(.systemGray3)))
                        .contentShape(Capsule())
                }
                .buttonStyle(AppPressableButtonStyle())
                .disabled(isOpeningReader || viewModel.detail == nil)
                .accessibilityIdentifier("detail.startReading.button")
                Button(action: toggleBookshelf) {
                    Text(viewModel.isInBookshelf ? "已在书架" : "加入书架")
                        .appFont(size: 15)
                        .foregroundStyle(InkPaper.ink)
                        .padding(.horizontal, 20)
                        .frame(height: 48)
                        .background(Capsule().fill(InkPaper.surface.opacity(0.8)))
                        .contentShape(Capsule())
                }
                .buttonStyle(AppPressableButtonStyle())
                .disabled(viewModel.isBookshelfActionRunning || viewModel.detail == nil)
                .contextMenu { bookshelfDestinationActions }
                .accessibilityLabel(bookshelfActionTitle)
                .accessibilityIdentifier(viewModel.isInBookshelf
                                         ? "detail.removeFromBookshelf.button" : "detail.addToBookshelf.button")
            }
            .padding(.top, 22)
            .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity)
    }

    /// 悬浮顶栏：左「‹ 返回」，右侧圆形「⋯」（切换书源 / 加入书架）。
    private var inkTopBar: some View {
        HStack {
            UnifiedBackButton(
                title: roundTopBar ? nil : "返回",
                style: roundTopBar ? .glassmorphic : .standard,
                tint: roundTopBar ? nil : InkPaper.accent
            ) {
                dismiss()
            }
            .accessibilityIdentifier("detail.back.button")

            Spacer()

            // 「切换书源」在书源卡片里，「加入书架」在下方操作按钮里，顶栏不再放 ⋯ 菜单。
            // 书评入口只在书源提供书评时保留在右上角。
            if hasReviewsEntry {
                UnifiedToolButton(
                    icon: "text.bubble",
                    style: .glassmorphic
                ) {
                    openReviews()
                }
                .accessibilityLabel(reviewButtonTitle)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 2)
    }

    /// 封面在左；右侧从顶部起依次为：书名、作者、类别、状态，各占一行。
    private func inkHero(detail: BookDetailModel) -> some View {
        HStack(alignment: .top, spacing: 18) {
            AppBookCoverView(
                sourceID: detail.sourceID,
                coverURL: detail.cover,
                localPath: viewModel.customCoverLocalPath,
                title: detail.title,
                sourceType: viewModel.currentSourceType,
                preset: appearance.heroCoverPreset
            )
            .bookCoverAnchor(detailCoverAnchorID)
            .shadow(color: .black.opacity(appearance.heroCoverShadowOpacity), radius: appearance.heroCoverShadowRadius, x: 0, y: appearance.heroCoverShadowY)
            .contentShape(Rectangle())
            .onTapGesture { if viewModel.isInBookshelf { showsCoverPicker = true } }

            VStack(alignment: .leading, spacing: 8) {
                Text(detail.displayTitle)
                    .modifier(DetailTitleFont(dengxia: appearance.usesSerifTitle))
                    .foregroundStyle(InkPaper.ink)
                    .lineLimit(3)
                    .minimumScaleFactor(0.75)
                Text(detail.author ?? "未知作者")
                    .appFont(size: 15)
                    .foregroundStyle(InkPaper.inkSecondary)
                    .lineLimit(1)
                if let category = inkCategoryText(detail: detail) {
                    Text(category)
                        .appFont(size: 13.5)
                        .foregroundStyle(InkPaper.accent)
                        .lineLimit(1)
                }
                if let status = inkStatusText(detail: detail) {
                    Text(status)
                        .appFont(size: 13.5)
                        .foregroundStyle(InkPaper.inkSecondary)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.top, 62)
    }

    /// 类别（逗号、斜杠等分隔符拆开后用「 · 」连接），没有则为 nil。
    private func inkCategoryText(detail: BookDetailModel) -> String? {
        guard let category = detail.category else { return nil }
        let parts = category.components(separatedBy: CharacterSet(charactersIn: ",，|/、 "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var seen = Set<String>()
        let unique = parts.filter { seen.insert($0).inserted }
        return unique.isEmpty ? nil : unique.joined(separator: " · ")
    }

    private func inkStatusText(detail: BookDetailModel) -> String? {
        guard let status = detail.status?.trimmingCharacters(in: .whitespacesAndNewlines), !status.isEmpty else {
            return nil
        }
        return status
    }

    /// 墨绿主按钮 + 加入书架方钮 + 目录方钮。
    private func inkActionRow(detail: BookDetailModel) -> some View {
        let buttonHeight: CGFloat = appearance.actionButtonHeight
        let radius: CGFloat = appearance.actionButtonRadius
        return HStack(spacing: 12) {
            Button { startReading() } label: {
                HStack(spacing: 8) {
                    Image(systemName: viewModel.supportsAudioPlayer ? "headphones" : "book.pages")
                        .font(.system(size: 17, weight: .semibold))
                    Text(readTitle)
                        .appFont(size: 17, weight: .bold)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .foregroundStyle(appearance.primaryActionTextColor)
                .frame(maxWidth: .infinity)
                .frame(height: buttonHeight)
                .background(
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(canRead ? Self.inkGreen : Color(.systemGray4))
                )
                .shadow(color: Self.inkGreen.opacity(canRead && appearance.primaryActionGlows ? 0.28 : 0), radius: 12, x: 0, y: 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .disabled(isOpeningReader || viewModel.detail == nil)
            .accessibilityIdentifier("detail.startReading.button")

            Button(action: toggleBookshelf) {
                Image(systemName: viewModel.isInBookshelf ? "checkmark" : "plus")
                    .font(.system(size: 19, weight: flat ? .light : .semibold))
                    .foregroundStyle(viewModel.isInBookshelf ? Self.inkGreen : InkPaper.ink)
                    .frame(width: buttonHeight, height: buttonHeight)
                    .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(flat ? Color.clear : InkPaper.surface))
                    .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(flat ? InkPaper.outline : InkPaper.hairline, lineWidth: 0.6))
                    .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .disabled(viewModel.isBookshelfActionRunning || viewModel.detail == nil)
            .contextMenu { bookshelfDestinationActions }
            .accessibilityLabel(bookshelfActionTitle)
            .accessibilityIdentifier(
                viewModel.isInBookshelf
                    ? "detail.removeFromBookshelf.button"
                    : "detail.addToBookshelf.button"
            )

            if let chapterListViewModel = viewModel.chapterListViewModel,
               viewModel.supportsTextReader || viewModel.supportsAudioPlayer {
                catalogLink(chapterListViewModel) {
                    Image(systemName: "list.bullet.indent")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(InkPaper.ink)
                        .frame(width: buttonHeight, height: buttonHeight)
                        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(flat ? Color.clear : InkPaper.surface))
                        .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(flat ? InkPaper.outline : InkPaper.hairline, lineWidth: 0.6))
                }
                .buttonStyle(AppPressableButtonStyle())
                .accessibilityLabel("目录")
            } else if viewModel.detail != nil, viewModel.supportsComicReader || viewModel.supportsVideoReader {
                Button {
                    isMediaCatalogPresented = true
                } label: {
                    Image(systemName: "list.bullet.indent")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(InkPaper.ink)
                        .frame(width: appearance.mediaCatalogButtonSize, height: appearance.mediaCatalogButtonSize)
                        .background(RoundedRectangle(cornerRadius: appearance.mediaCatalogButtonRadius, style: .continuous).fill(flat ? Color.clear : InkPaper.surface))
                        .overlay(RoundedRectangle(cornerRadius: appearance.mediaCatalogButtonRadius, style: .continuous).strokeBorder(flat ? InkPaper.outline : InkPaper.hairline, lineWidth: 0.6))
                }
                .buttonStyle(AppPressableButtonStyle())
                .accessibilityLabel("目录")
            }
        }
    }

    /// 书源一行：书源名 · 可用数量 · 切换 ›（整行可点，进入换源页）。
    private func inkSourceRow(detail: BookDetailModel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                sourceSwitchPresentation = SourceSwitchPresentation()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "globe.asia.australia")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Self.inkGreen)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(detail.sourceName)
                            .appFont(size: 16, weight: .semibold)
                            .foregroundStyle(InkPaper.ink)
                            .lineLimit(1)
                        Text(viewModel.isLoadingSources ? "正在查找其他书源…"
                             : (viewModel.availableSources.isEmpty ? "当前书源" : "可用 \(viewModel.availableSources.count + 1) 个书源"))
                            .appFont(size: 12.5)
                            .foregroundStyle(InkPaper.inkTertiary)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 2) {
                        Text("切换")
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                    }
                    .appFont(size: 14, weight: .medium)
                    .foregroundStyle(InkPaper.inkSecondary)
                }
                .padding(.horizontal, flat ? 0 : 18)
                .frame(minHeight: 64)
                .modifier(DetailSurface(dengxia: flat, padded: false))
                .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityLabel("书源：\(detail.sourceName)，切换书源")
            .accessibilityIdentifier("detail.switchSource.button")
            if let message = viewModel.unsupportedReaderMessage {
                Text(message)
                    .appFont(size: 13)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
            }
        }
    }

    /// 顶部模糊封面色雾，向下渐隐到纸色。
    private func inkBackdrop(detail: BookDetailModel) -> some View {
        GeometryReader { proxy in
            AppBookCoverView(
                sourceID: detail.sourceID,
                coverURL: detail.cover,
                title: detail.title,
                sourceType: viewModel.currentSourceType,
                preset: .custom(width: proxy.size.width + 80, height: 420, cornerRadius: 0)
            )
            .blur(radius: 50)
            .opacity(0.45)
            .frame(width: proxy.size.width + 80, height: 420)
            .offset(x: -40, y: -140)
            .mask(
                LinearGradient(colors: [.black, .black.opacity(0.7), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 420)
                    .offset(y: -140)
            )
            .allowsHitTesting(false)
        }
        .frame(height: 280)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func catalogLink<Label: View>(_ list: ChapterListViewModel, @ViewBuilder label: () -> Label) -> some View {
        if #available(iOS 17, *) {
            NavigationLink { ChapterListView(viewModel: list) } label: { label() }
        } else {
            Button { presentedCatalog = CatalogPresentation(list: list) } label: {
                label().contentShape(Rectangle())
            }
        }
    }

    /// 「目录 共 N 章」标题 + 带序号的章节卡片（只用已缓存的目录，不额外发起网络请求）。
    @ViewBuilder
    private func inkCatalogBlock(detail: BookDetailModel) -> some View {
        if let list = viewModel.chapterListViewModel,
           viewModel.supportsTextReader || viewModel.supportsAudioPlayer {
            catalogLink(list) {
                InkDetailCatalogCard(list: list, progress: viewModel.currentProgress,
                                     latestTitle: detail.lastChapterTitle, conversionMode: effectiveFanjianMode)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("detail.catalog.button")
        } else {
            inkCard(title: "目录") { catalogSection(detail: detail) }
        }
    }

    /// 分类按常见分隔符拆成标签，再补上状态；最多四个。
    private func inkTags(detail: BookDetailModel) -> [String] {
        var tags: [String] = []
        if let category = detail.category {
            let separators = CharacterSet(charactersIn: ",，|/、 ")
            tags += category.components(separatedBy: separators)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
        }
        if let status = detail.status?.trimmingCharacters(in: .whitespacesAndNewlines), !status.isEmpty {
            tags.append(status)
        }
        var seen = Set<String>()
        return Array(tags.filter { seen.insert($0).inserted }.prefix(4))
    }

    private func inkCard<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .modifier(DetailSectionTitleFont(dengxia: flat))
                .foregroundStyle(InkPaper.ink)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(DetailSurface(dengxia: flat, padded: true))
    }

    /// 简介默认四行，较长时可展开 / 收起。
    private func inkIntro(detail: BookDetailModel) -> some View {
        let text = detail.desc?.isEmpty == false ? detail.desc! : "暂无简介"
        let isLong = text.count > 90
        return VStack(alignment: .leading, spacing: 8) {
            Text(text)
                .modifier(DetailIntroFont(dengxia: flat))
                .foregroundStyle(flat ? InkPaper.ink.opacity(0.82) : InkPaper.inkSecondary)
                .lineSpacing(flat ? 8 : 5)
                .lineLimit(isIntroExpanded || !isLong ? nil : 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isLong {
                Button {
                    AppHaptics.light()
                    withAnimation(reduceMotion ? nil : AppMotion.standard) { isIntroExpanded.toggle() }
                } label: {
                    HStack(spacing: 3) {
                        Text(isIntroExpanded ? "收起" : "展开全部")
                        Image(systemName: isIntroExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                    }
                    .appFont(size: 13, weight: .semibold)
                    .foregroundStyle(Self.inkGreen)
                }
                .buttonStyle(AppPressableButtonStyle())
            }
        }
    }

    private var topBar: some View {
        AppTopBar(title: "", showsBottomDivider: false) {
            AppBackButton(title: viewModel.detail?.sourceName) {
                dismiss()
            }
            .accessibilityIdentifier("detail.back.button")
        } trailing: {
            if hasReviewsEntry {
                Button(action: openReviews) {
                    Label(reviewButtonTitle, systemImage: "text.bubble")
                        .appFont(size: 15)
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier(reviewContext == nil ? "detail.legado.reviews" : "detail.xbs.reviews")
            }
        }
    }

    private func bookSummarySection(detail: BookDetailModel) -> some View {
        HStack(alignment: .top, spacing: 14) {
            AppBookCoverView(
                sourceID: detail.sourceID,
                coverURL: detail.cover,
                localPath: viewModel.customCoverLocalPath,
                title: detail.title,
                sourceType: viewModel.currentSourceType,
                preset: .detailHeader
            )
            .bookCoverAnchor(detailCoverAnchorID)
            .contentShape(Rectangle())
            .onTapGesture { if viewModel.isInBookshelf { showsCoverPicker = true } }
            VStack(alignment: .leading, spacing: 6) {
                Text(detail.displayTitle)
                    .appFont(size: 18, weight: .semibold)
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                Text(detail.author ?? "未知作者")
                    .appFont(size: 16)
                    .foregroundStyle(XiangseStyle.accent)
                    .lineLimit(1)
                if let category = detail.category, !category.isEmpty {
                    Text(category)
                        .appFont(size: 13)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 6)
        .padding(.bottom, AppSpacing.compact)
    }

    private func detailSection<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .appFont(size: 16, weight: .semibold)
                .foregroundStyle(.primary)
            content()
        }
        .padding(.vertical, 14)
    }

    private var sourceSectionTitle: String {
        "书源(\(max(1, viewModel.availableSources.count + 1))+)"
    }

    private func introSection(detail: BookDetailModel) -> some View {
        Text(detail.desc?.isEmpty == false ? detail.desc! : "暂无简介")
            .appFont(size: 15)
            .foregroundStyle(.secondary)
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sourceSection(detail: BookDetailModel) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.small) {
            Text("当前书源：\(detail.sourceName)")
                .appFont(size: 15)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let message = viewModel.unsupportedReaderMessage {
                Text(message)
                    .appFont(size: 13)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if viewModel.isLoadingSources {
                HStack(spacing: AppSpacing.small) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在读取书源信息…")
                        .appFont(size: 14)
                        .foregroundStyle(.secondary)
                }
            } else {
                Button {
                    sourceSwitchPresentation = SourceSwitchPresentation()
                } label: {
                    detailNavigationRow(
                        title: "切换书源",
                        subtitle: "当前书源：\(detail.sourceName)",
                        trailing: viewModel.availableSources.isEmpty ? nil : "可用 \(viewModel.availableSources.count + 1) 个"
                    )
                }
                .buttonStyle(AppRowHighlightButtonStyle())
                .accessibilityLabel("书源：\(detail.sourceName)，切换书源")
                .accessibilityIdentifier("detail.switchSource.button")
            }
        }
    }

    private var bookshelfSettingsSection: some View {
        VStack(alignment: .leading, spacing: AppSpacing.compact) {
            Toggle(isOn: Binding(
                get: { viewModel.bookExtra?.stopUpdate ?? false },
                set: { value in
                    Task {
                        await viewModel.setStopUpdate(value)
                    }
                }
            )) {
                Text("停止更新本书")
                    .appFont(size: 15)
                    .foregroundStyle(.primary)
            }
            .toggleStyle(.switch)

            Divider()

            HStack {
                Text("繁简转换")
                    .appFont(size: 15)
                    .foregroundStyle(.primary)
                Spacer()
                Picker("繁简转换", selection: Binding(
                    get: { viewModel.bookExtra?.fanjianMode ?? -1 },
                    set: { value in
                        Task {
                            await viewModel.setFanjianMode(value >= 0 ? value : nil)
                        }
                    }
                )) {
                    ForEach(ChineseConversionMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("detail.fanjianMode.picker")
            }
        }
    }

    @ViewBuilder
    private func catalogSection(detail: BookDetailModel) -> some View {
        if viewModel.supportsVideoReader || viewModel.supportsComicReader {
            if let list = viewModel.chapterListViewModel {
                MediaDetailCatalogSummary(list: list, progress: viewModel.currentProgress,
                    isVideo: viewModel.supportsVideoReader, conversionMode: effectiveFanjianMode,
                    onPlay: { startReading(at: $0) },
                    onShowAll: { isMediaCatalogPresented = true })
            } else {
                Text("正在准备目录…")
                    .foregroundStyle(.secondary)
            }
        } else {
            standardCatalogSection(detail: detail)
        }
    }

    private func standardCatalogSection(detail: BookDetailModel) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.small) {
            if let lastChapter = detail.lastChapterTitle, !lastChapter.isEmpty {
                Text(ChineseConverter.convert(lastChapter, mode: effectiveFanjianMode))
                    .appFont(size: 15)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Text("无目录信息")
                    .appFont(size: 15)
                    .foregroundStyle(.secondary)
            }
            if let progress = viewModel.currentProgress {
                Text("\(viewModel.supportsAudioPlayer ? "收听至" : "阅读至")：\(ChineseConverter.convert(progress.chapterTitle, mode: effectiveFanjianMode))")
                    .appFont(size: 15)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("detail.readingProgress")
            }
            if viewModel.supportsTextReader || viewModel.supportsAudioPlayer {
                if let chapterListViewModel = viewModel.chapterListViewModel {
                    catalogLink(chapterListViewModel) {
                        detailNavigationRow(
                            title: "查看所有目录",
                            subtitle: detail.lastChapterTitle.flatMap { $0.isEmpty ? nil : ChineseConverter.convert($0, mode: effectiveFanjianMode) }
                        )
                    }
                    .buttonStyle(AppRowHighlightButtonStyle())
                    .accessibilityIdentifier("detail.catalog.button")
                } else {
                    Text("目录准备中…")
                        .appFont(size: 15)
                        .foregroundStyle(.secondary)
                }
            } else if viewModel.supportsComicReader || viewModel.supportsVideoReader {
                Button {
                    isMediaCatalogPresented = true
                } label: {
                    detailNavigationRow(
                        title: "查看所有目录",
                        subtitle: detail.lastChapterTitle.flatMap { $0.isEmpty ? nil : ChineseConverter.convert($0, mode: effectiveFanjianMode) }
                    )
                }
                .buttonStyle(AppRowHighlightButtonStyle())
                .accessibilityIdentifier("detail.catalog.button")
            } else {
                Button {
                    showTip(viewModel.unsupportedReaderMessage ?? "当前书源类型暂不支持目录阅读。")
                } label: {
                    detailNavigationRow(
                        title: "查看所有目录",
                        subtitle: viewModel.unsupportedReaderMessage ?? "当前书源类型暂不支持目录阅读。",
                        showsChevron: false
                    )
                }
                .buttonStyle(AppRowHighlightButtonStyle())
            }
        }
    }

    private func detailNavigationRow(
        title: String,
        subtitle: String? = nil,
        trailing: String? = nil,
        showsChevron: Bool = true
    ) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                Text(title)
                    .appFont(size: 15, weight: .semibold)
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .appFont(size: 13)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            if let trailing, !trailing.isEmpty {
                Text(trailing)
                    .appFont(size: 13)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, AppSpacing.compact)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: BookDetailAppearanceKind.active.usesInkLayout ? 14 : 10, style: .continuous)
                .fill(InkPaper.fieldFill)
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// 底部操作条：悬浮的两枚胶囊（iOS 26 为玻璃，开始阅读带主色），不再整宽贴底。
    private var bottomActionBar: some View {
        let canRead = viewModel.supportsTextReader || viewModel.supportsAudioPlayer || viewModel.supportsComicReader || viewModel.supportsVideoReader
        return AppGlassGroup(spacing: 12) {
            HStack(spacing: 12) {
                Button {
                    toggleBookshelf()
                } label: {
                    Text(bookshelfActionTitle)
                        .appFont(size: 16, weight: .medium)
                        .foregroundStyle(Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .appGlass(in: Capsule(), fallback: Color(.secondarySystemFill), interactive: true)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isBookshelfActionRunning || viewModel.detail == nil)
                .contextMenu { bookshelfDestinationActions }
                .accessibilityIdentifier(
                    viewModel.isInBookshelf
                        ? "detail.removeFromBookshelf.button"
                        : "detail.addToBookshelf.button"
                )

                Button {
                    startReading()
                } label: {
                    Text(isOpeningReader ? "正在打开…" : (viewModel.supportsVideoReader ? "播放视频" : (viewModel.supportsAudioPlayer ? "开始收听" : (viewModel.supportsComicReader ? "开始看漫画" : "开始阅读"))))
                        .appFont(size: 16, weight: .semibold)
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 48)
                        .appGlass(
                            in: Capsule(),
                            tint: canRead ? XiangseStyle.readerAccent : nil,
                            fallback: canRead ? XiangseStyle.readerAccent : Color(.systemGray4),
                            interactive: true
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isOpeningReader || viewModel.detail == nil)
                .accessibilityIdentifier("detail.startReading.button")
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var bookshelfDestinationActions: some View {
        let groups = BookshelfCustomGroups.decode(bookshelfGroupsJSON)
        if !viewModel.isInBookshelf, !groups.isEmpty {
            Button("默认书架") { updateBookshelf(addingTo: .primary) }
            ForEach(groups) { group in
                Button(group.name) { updateBookshelf(addingTo: .custom(group.id)) }
            }
        }
    }

    /// 加入 / 移出书架（经典与新版底栏共用）。
    private func toggleBookshelf() {
        updateBookshelf(addingTo: nil)
    }

    private func updateBookshelf(addingTo destination: BookshelfShelfSelection?) {
        Task {
            container.logger.log(
                "bookshelf button tapped bookID=\(viewModel.bookID) inShelf=\(viewModel.isInBookshelf) detailLoaded=\(viewModel.detail != nil)",
                category: "bookshelf"
            )
            let succeeded: Bool
            if viewModel.isInBookshelf {
                succeeded = await viewModel.removeFromBookshelf()
            } else {
                succeeded = await viewModel.addToBookshelf(destination: destination)
            }
            container.logger.log(
                "bookshelf button finished bookID=\(viewModel.bookID) succeeded=\(succeeded) inShelf=\(viewModel.isInBookshelf) error=\(viewModel.errorMessage ?? "nil")",
                category: "bookshelf"
            )
            guard succeeded else { return }
            bookshelfNotice = viewModel.isInBookshelf ? String(localized: "已加入书架") : String(localized: "已移出书架")
            if viewModel.isInBookshelf, let source = legadoContentSource {
                container.legadoAccessActionService.enqueueBookshelfEvent(.addBookShelf, source: source, book: legadoContentBook)
            }
        }
    }

    private var hasReviewsEntry: Bool {
        reviewContext != nil || (viewModel.detail != nil && legadoContentSource?.hasContentCustomButton == true)
    }

    private var reviewButtonTitle: String {
        if reviewContext != nil || legadoContentSource.map(ShushanLoginProfile.isV6) == true {
            return String(localized: "书评")
        }
        return String(localized: "书源功能")
    }

    private var legadoContentBook: [String: String] {
        [
            "bookUrl": viewModel.detail?.url ?? viewModel.item.detailRequestUrl ?? viewModel.item.detailUrl,
            "name": viewModel.detail?.bookName ?? viewModel.item.bookName,
            "author": viewModel.detail?.author ?? viewModel.item.author ?? "",
            "coverUrl": viewModel.detail?.cover ?? viewModel.item.cover ?? "",
            "tocUrl": viewModel.detail?.chapterListUrl ?? ""
        ]
    }

    private func openReviews() {
        if reviewContext != nil {
            isReviewSheetPresented = true
            return
        }
        guard !isOpeningSourceReviews, let source = legadoContentSource else { return }
        let service = container.legadoAccessActionService
        let book = legadoContentBook
        let failure = ShushanLoginProfile.isV6(source)
            ? String(localized: "暂时无法打开书评") : String(localized: "暂时无法打开书源功能")
        isOpeningSourceReviews = true
        Task {
            defer { isOpeningSourceReviews = false }
            let handled = (try? await Task.detached(priority: .userInitiated) {
                try service.performContentEvent(.clickCustomButton, source: source, book: book)
            }.value) == true
            if !handled { showTip(failure) }
        }
    }

    /// 详情页自己的「切换书源」和本页打开的漫画阅读器里的「换源」共用同一个换源页。
    private var sourceSwitchPage: some View {
        SourceSwitchPage(
            sources: viewModel.availableSources,
            currentSourceID: viewModel.detail?.sourceID ?? viewModel.item.sourceID,
            currentSourceName: viewModel.detail?.sourceName,
            currentSourceType: viewModel.currentSourceType,
            isLoading: viewModel.isLoadingSources,
            progress: viewModel.sourceSearchProgress,
            errorMessage: viewModel.sourceSearchErrorMessage ?? viewModel.errorMessage,
            conflict: $viewModel.sourceSwitchConflict,
            onOpenExisting: { conflict in
                await viewModel.openExistingTargetBook(conflict)
            },
            onForceOverwrite: { conflict in
                await viewModel.forceSwitchToSource(conflict)
            },
            onSelect: { source in
                await viewModel.switchToSource(source)
            },
            onRetry: {
                await viewModel.loadAvailableSources(forceRefresh: true)
            },
            onStop: { viewModel.cancelAlternativeSourceSearch() },
            onDisable: { source in
                (try? await viewModel.disableAlternativeSource(source)) != nil
            },
            onRate: { source, score in viewModel.rateAlternativeSource(source, score: score) }
        )
        .task {
            await viewModel.loadSourceSwitchPage()
        }
    }

    /// The same prepared cover also serves the back button and trial-exit
    /// confirmation; the original route remains the fallback when unavailable.
    private func closeTextReader() -> Bool {
        guard case .text? = activeReader else { return false }
        let anchorID = detailCoverAnchorID
        return BookOpenAnimator.shared.close(bookID: anchorID, pop: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { activeReader = nil }
        }, onFinish: {
            BookOpenAnimator.shared.forgetCover(bookID: anchorID)
        })
    }

    /// 开始阅读：按书源类型选择阅读器（经典与新版底栏共用）。
    /// - Parameter chapter: 漫画/视频目录里点选的项；nil 时按进度或首章。
    private func startReading(at chapter: ChapterItem? = nil) {
                    Task {
                        guard !isOpeningReader else { return }
                        guard viewModel.supportsTextReader || viewModel.supportsAudioPlayer || viewModel.supportsComicReader || viewModel.supportsVideoReader else {
                            actionTipMessage = viewModel.unsupportedReaderMessage ?? "当前书源类型暂不支持阅读。"
                            showActionTips = true
                            return
                        }
                        isOpeningReader = true
                        defer { isOpeningReader = false }
                        // 聚合源的书可能由目录脚本标成听书：先确定类型再选阅读器。
                        await viewModel.resolveRuntimeMediaTypeBeforeOpening()
                        if viewModel.supportsVideoReader {
                            let source = try? await viewModel.sourceRepository.resolveBookSource(
                                alias: viewModel.detail?.sourceID ?? viewModel.item.sourceID
                            )
                            let route = VideoReaderRoute(
                                title: viewModel.detail?.displayTitle ?? viewModel.item.bookName,
                                sourceURL: viewModel.detail?.url ?? (viewModel.item.url ?? viewModel.item.detailUrl),
                                baseURL: source?.normalized.sourceUrl,
                                coverURL: viewModel.detail?.cover,
                                sourceKey: source?.cookiePartitionKey
                            )
                            // 有选集就原生播放；目录取不到时退回网页。
                            if let playerVM = await viewModel.makeVideoPlayerViewModel(webFallback: route, startingAt: chapter) {
                                activeReader = .videoPlayer(playerVM)
                            } else if let route {
                                activeReader = .video(route)
                            } else {
                                showTip("当前视频书源没有可打开的详情地址。")
                            }
                        } else if viewModel.supportsAudioPlayer {
                            if let playerVM = await viewModel.makeAudioPlayerViewModel(startingAt: chapter) {
                                container.logger.log(
                                    "reader seed \(viewModel.lastSeedDiagnostic ?? "nil")",
                                    category: "reader"
                                )
                                // 有声书统一由根视图全屏呈现，详情页不再推播放页。
                                AudioBookSessionStore.shared.presentFullPlayer(
                                    with: playerVM,
                                    switchingToSelectedChapter: chapter != nil
                                )
                            } else {
                                container.logger.log(
                                    "reader seed blocked \(viewModel.lastSeedDiagnostic ?? "nil") error=\(viewModel.errorMessage ?? "nil")",
                                    category: "reader"
                                )
                                showTip(
                                    viewModel.errorMessage ?? "暂时无法进入阅读，请稍后重试。",
                                    allowAuthRetry: viewModel.accessFailure?.kind == .authentication
                                )
                            }
                        } else if viewModel.supportsComicReader {
                            if let context = await viewModel.makeComicLaunchContext(startingAt: chapter) {
                                container.logger.log(
                                    "reader seed \(viewModel.lastSeedDiagnostic ?? "nil")",
                                    category: "reader"
                                )
                                activeReader = .comic(context)
                            } else {
                                container.logger.log(
                                    "reader seed blocked \(viewModel.lastSeedDiagnostic ?? "nil") error=\(viewModel.errorMessage ?? "nil")",
                                    category: "reader"
                                )
                                showTip(
                                    viewModel.errorMessage ?? "暂时无法进入阅读，请稍后重试。",
                                    allowAuthRetry: viewModel.accessFailure?.kind == .authentication
                                )
                            }
                        } else if let readerVM = await viewModel.makeReaderViewModel() {
                            container.logger.log(
                                "reader seed \(viewModel.lastSeedDiagnostic ?? "nil")",
                                category: "reader"
                            )
                            let anchorID = detailCoverAnchorID
                            let animated = BookOpenAnimator.shared.open(bookID: anchorID) {
                                var transaction = Transaction()
                                transaction.disablesAnimations = true
                                withTransaction(transaction) { activeReader = .text(readerVM) }
                            }
                            if !animated {
                                activeReader = .text(readerVM)
                            }
                        } else {
                            container.logger.log(
                                "reader seed blocked \(viewModel.lastSeedDiagnostic ?? "nil") error=\(viewModel.errorMessage ?? "nil")",
                                category: "reader"
                            )
                            showTip(
                                viewModel.errorMessage ?? "暂时无法进入阅读，请稍后重试。",
                                allowAuthRetry: viewModel.accessFailure?.kind == .authentication
                            )
                        }
                    }
    }

    private var bookshelfActionTitle: String {
        if viewModel.detail == nil {
            return "加载中…"
        }
        if viewModel.isBookshelfActionRunning {
            return "处理中…"
        }
        return viewModel.isInBookshelf ? "移出书架" : "加入书架"
    }

    private var separator: some View {
        Divider()
    }

    private func detailErrorStateView(message: String) -> some View {
        AppPageStateView(
            kind: .error,
            title: "书籍详情加载失败",
            message: message,
            actionTitle: "重试",
            action: {
                Task { await viewModel.load() }
            },
            secondaryActionTitle: viewModel.accessFailure?.kind == .authentication ? "登录后重试" : nil,
            secondaryAction: viewModel.accessFailure?.kind == .authentication ? {
                presentAuthLoginForDetail(reason: message)
            } : nil
        )
    }

    private func showTip(_ message: String, allowAuthRetry: Bool = false) {
        actionTipAllowsAuthRetry = allowAuthRetry
        actionTipAllowsCatalogRecovery = viewModel.hasTextCatalogFailure && message == viewModel.errorMessage
        actionTipMessage = message
        showActionTips = true
    }

    private func presentAuthLoginForDetail(reason: String) {
        SourceAuthRecoveryLauncher.requestLoginAndResume(
            sourceID: viewModel.currentSourceID,
            reason: reason,
            kind: .reloadBookDetail,
            bookID: viewModel.bookID,
            container: container,
            onUnavailable: { showTip($0) },
            resume: { await viewModel.reloadAfterAuthentication() }
        )
    }
}

private extension View {
    @ViewBuilder
    func bookDetailBottomActionBar<Bar: View>(@ViewBuilder _ bar: @escaping () -> Bar) -> some View {
        if #available(iOS 15.2, *) {
            safeAreaInset(edge: .bottom, content: bar)
        } else {
            padding(.bottom, 61)
                .overlay(alignment: .bottom, content: bar)
        }
    }
}

/// 详情页书名：纸墨系统衬线，灯下宋体。
private struct DetailTitleFont: ViewModifier {
    let dengxia: Bool
    func body(content: Content) -> some View {
        if dengxia { content.dengxiaSerif(size: 25, bold: true) }
        else { content.font(.system(size: 28, weight: .bold, design: .serif)) }
    }
}

private struct DetailSectionTitleFont: ViewModifier {
    let dengxia: Bool
    func body(content: Content) -> some View {
        if dengxia { content.dengxiaSerif(size: 17, bold: true) }
        else { content.appFont(size: 18, weight: .bold) }
    }
}

private struct DetailIntroFont: ViewModifier {
    let dengxia: Bool
    func body(content: Content) -> some View {
        if dengxia { content.dengxiaSerif(size: 15.5) }
        else { content.appFont(size: 15.5) }
    }
}

/// 纸墨：圆角卡片；灯下：山水底上的半透明白卡。
struct DetailSurface: ViewModifier {
    let dengxia: Bool
    let padded: Bool
    func body(content: Content) -> some View {
        if dengxia {
            content
                .padding(.horizontal, 18)
                .padding(.vertical, padded ? 16 : 0)
                .modifier(DengxiaGlassCard())
        } else {
            content
                .padding(padded ? 18 : 0)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(InkPaper.surface.opacity(0.92)))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(InkPaper.hairline, lineWidth: 0.6))
        }
    }
}
