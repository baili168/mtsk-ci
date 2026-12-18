//
//  ChapterListView.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import SwiftUI

struct ChapterListView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: DependencyContainer
    @State private var cachedChapterIDs: Set<String> = []
    @ObservedObject var viewModel: ChapterListViewModel
    @ObservedObject private var audioBookSession = AudioBookSessionStore.shared
    @AppStorage("fanjianZi") private var globalFanjianMode = 0
    @State private var isReversed = false
    @State private var catalogSearchText = ""
    @State private var catalogSegmentSelection = 0
    @State private var selectedChapter: ChapterItem?
    @State private var resolvedSourceType: String?
    @State private var isSourceSwitchPresented = false

    init(viewModel: ChapterListViewModel) {
        self.viewModel = viewModel
    }

    private var isVideo: Bool {
        ReaderDestinationKind(sourceType: resolvedSourceType ?? viewModel.sourceType).isVideo
    }

    var body: some View {
        CatalogPageView(
            bookTitle: viewModel.detail.displayTitle,
            chapters: viewModel.chapters,
            currentChapterID: currentChapter?.id,
            cachedChapterIDs: cachedChapterIDs,
            bookmarks: [],
            showsBookmarks: false,
            isLoading: viewModel.isLoading,
            errorMessage: viewModel.errorMessage,
            continuationTitle: viewModel.progress?.chapterTitle,
            isReversed: $isReversed,
            selectedSegment: $catalogSegmentSelection,
            searchText: $catalogSearchText,
            onClose: dismiss.callAsFunction,
            onSelectChapter: { chapter in
                if isVideo {
                    guard !chapter.isVolume, trimmedNonEmptyString(chapter.url) != nil else { return }
                    selectedChapter = chapter
                } else if viewModel.supportsAudioPlayer {
                    // 有声书统一由根视图全屏呈现，不推进目录所在的导航栈。
                    audioBookSession.presentFullPlayer(
                        with: viewModel.makeAudioPlayerViewModel(for: chapter),
                        switchingToSelectedChapter: true
                    )
                } else {
                    selectedChapter = chapter
                }
            },
            onSelectBookmark: { _ in },
            onRefresh: {
                Task { await viewModel.load(forceRefresh: true) }
            },
            onSwitchSource: isVideo ? nil : {
                isSourceSwitchPresented = true
            },
            catalogSnapshot: viewModel.catalogSnapshot,
            accent: XiangseStyle.accent,
            conversionMode: viewModel.bookExtra?.effectiveFanjianMode(global: globalFanjianMode) ?? globalFanjianMode,
            allowsEdgeSwipeBack: true
        )
        .task {
            if viewModel.sourceType.isEmpty {
                let source = try? await container.sourceRepository.resolveBookSource(alias: viewModel.detail.sourceID)
                resolvedSourceType = source?.normalized.sourceType
            }
            await viewModel.loadIfNeeded()
        }
        .modifier(CatalogCacheMarks(
            snapshot: viewModel.catalogSnapshot, bookID: viewModel.bookID, sourceID: viewModel.detail.sourceID,
            bookURL: viewModel.catalogCacheBookURL, cachedIDs: $cachedChapterIDs
        ))
        .onAppear {
            Task { await viewModel.refreshProgress() }
        }
        .sheet(isPresented: $isSourceSwitchPresented) {
            CompatibleNavigationRoot {
                SourceSwitchPage(
                    sources: viewModel.availableSources,
                    currentSourceID: viewModel.detail.sourceID,
                    currentSourceName: viewModel.detail.sourceName,
                    currentSourceType: viewModel.sourceType,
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
                    onRate: { source, score in viewModel.rateAlternativeSource(source, score: score) },
                    closeStyle: .close
                )
                .task {
                    await viewModel.loadAvailableSources()
                }
            }
        }
        // iOS 16 retains this catalog behind the full-screen reader. VoiceOver
        // must target only the reader's live catalog, not the covered copy.
        .accessibilityHidden(selectedChapter != nil)
        .readingFlowDestination(item: $selectedChapter) { chapter in
            if isVideo {
                CatalogVideoDestination(list: viewModel, chapter: chapter)
            } else {
                ReaderView(viewModel: viewModel.makeReaderViewModel(for: chapter))
            }
        }
        .onChangeCompat(of: selectedChapter?.id) { id in
            if id == nil { Task { await viewModel.refreshProgress() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookshelfDidChange)) { notification in
            guard notification.object as? String == viewModel.bookID else { return }
            Task { await viewModel.refreshProgress() }
        }
        .hidesNavigationBarCompat()
        .hidesTabBarOnPush()
        .pageLifecycleLog("ChapterListView") {
            "chapters=\(viewModel.chapters.count) loading=\(viewModel.isLoading) reversed=\(isReversed)"
        }
    }

    private var currentChapter: ChapterItem? {
        Self.resolvedCurrentChapter(
            bookID: viewModel.bookID,
            supportsAudioPlayer: viewModel.supportsAudioPlayer,
            catalogSnapshot: viewModel.catalogSnapshot,
            progress: viewModel.progress,
            activeAudioSession: audioBookSession.activeViewModel
        )
    }

    static func resolvedCurrentChapter(
        bookID: String,
        supportsAudioPlayer: Bool,
        catalogSnapshot: ChapterCatalogSnapshot,
        progress: ReadingProgressEntry?,
        activeAudioSession: AudioBookPlayerViewModel?
    ) -> ChapterItem? {
        if supportsAudioPlayer,
           let activeAudio = activeAudioSession,
           !activeAudio.hasLeftSession,
           activeAudio.bookID == bookID {
            let playing = activeAudio.currentChapter
            if let matched = AudioBookPlayerViewModel.matchingChapter(for: playing, in: catalogSnapshot.chapters) {
                return matched
            }
            if let matched = catalogSnapshot.firstProgressMatch(url: playing.url, title: playing.title, includingEmptyURL: false) {
                return matched
            }
        }
        guard let progress else { return nil }
        if let chapterID = progress.locator?.chapterID,
           let offset = catalogSnapshot.firstOffsetByID[chapterID],
           catalogSnapshot.chapters.indices.contains(offset) {
            return catalogSnapshot.chapters[offset]
        }
        if let matched = catalogSnapshot.firstProgressMatch(url: progress.chapterURL, title: progress.chapterTitle, includingEmptyURL: false) {
            return matched
        }
        if supportsAudioPlayer, let locator = progress.locator {
            let synthetic = ChapterItem(
                sourceID: locator.sourceID,
                title: progress.chapterTitle,
                url: progress.chapterURL,
                index: locator.chapterIndex
            )
            return AudioBookPlayerViewModel.matchingChapter(for: synthetic, in: catalogSnapshot.chapters)
        }
        return nil
    }
}

private struct CatalogVideoDestination: View {
    @EnvironmentObject private var container: DependencyContainer
    let list: ChapterListViewModel
    let chapter: ChapterItem
    @State private var player: VideoPlayerViewModel?

    var body: some View {
        Group {
            if let player {
                VideoPlayerView(viewModel: player)
            } else {
                ProgressView("正在打开视频…")
            }
        }
        .task(id: chapter.id) {
            guard player == nil else { return }
            let source = try? await container.sourceRepository.resolveBookSource(alias: chapter.sourceID)
            guard !Task.isCancelled else { return }
            let detail = list.detail
            let fallback = VideoReaderRoute(title: detail.displayTitle, sourceURL: detail.url,
                baseURL: source?.normalized.sourceUrl, coverURL: detail.cover, sourceKey: source?.cookiePartitionKey)
            player = VideoPlayerViewModel.fromCatalog(
                bookID: list.bookID, detail: detail, chapter: chapter, chapters: list.chapters,
                webFallback: fallback, isInBookshelf: list.isPersistedBookshelfEntry,
                resolver: ResolveVideoStreamUseCase(fetchChapterContentUseCase: container.fetchChapterContentUseCase,
                                                    sourceRepository: container.sourceRepository),
                saveProgress: container.saveReadingProgressUseCase
            )
        }
    }
}
