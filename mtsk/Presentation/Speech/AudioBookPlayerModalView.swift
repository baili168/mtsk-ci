//
//  AudioBookPlayerModalView.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import SwiftUI

/// 听书播放器（听书舞台）：
/// - 封面 / 文稿两种视图，封面在两者之间做 matched geometry 形变，不再 3D 翻转
/// - 当前句逐字扫光（系统朗读按 willSpeakRange，AI 听书按字权重估算）
/// - 背景取封面主色缓慢流动；系统朗读与 AI 听书共用界面，只在音色胶囊上区分
/// - 切换视图、打开设置都不重启播放
struct AudioBookPlayerModalView: View {
    @ObservedObject var sessionStore: ReadAloudSessionStore = .shared
    @EnvironmentObject private var container: DependencyContainer
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage("com.mtsk.audiobook.display_mode")
    private var displayMode: AudiobookDisplayMode = .lyrics

    @State private var isShowingTimerDialog = false
    @State private var isShowingSettings = false
    @State private var listeningRequest: SpeechListeningRequest?
    @State private var isShowingDirectory = false
    @State private var clock = ListeningCueClock()
    @State private var sourceToastScope: UUID?
    @State private var sourceToastScopeKey: String?
    @Namespace private var coverNamespace

    var body: some View {
        let tint = ListeningCoverTint.color(for: sessionStore.coverImage)
        ZStack {
            ListeningAmbientBackground(tint: tint, isAnimating: sessionStore.isPlaying && !reduceMotion)

            VStack(spacing: 0) {
                ListeningHeader(mode: modeBinding, onClose: close, menu: AnyView(moreMenu))
                    .padding(.horizontal, AppSpacing.compact)
                    .padding(.top, AppSpacing.xSmall)

                ListeningVoiceChip(session: sessionStore) { openListeningSetup() }
                    .padding(.top, 4)

                ZStack {
                    if displayMode == .cover {
                        ListeningCoverStage(
                            session: sessionStore,
                            tint: tint,
                            clock: clock,
                            namespace: coverNamespace,
                            onOpenTranscript: { switchMode(.lyrics) }
                        )
                        .transition(.opacity)
                    } else {
                        ListeningTranscriptView(
                            session: sessionStore,
                            clock: clock,
                            namespace: coverNamespace,
                            onOpenCover: { switchMode(.cover) }
                        )
                        .padding(.top, AppSpacing.compact)
                        .transition(.opacity)
                    }
                }
                .frame(maxHeight: .infinity)

                VStack(spacing: 2) {
                    ListeningScrubber(session: sessionStore)
                        .padding(.horizontal, AppSpacing.extraLarge)
                    ListeningTransport(session: sessionStore)
                        .padding(.horizontal, AppSpacing.compact)
                    ListeningToolbar(
                        session: sessionStore,
                        onShowTimer: { isShowingTimerDialog = true },
                        onShowDirectory: { isShowingDirectory = true },
                        onShowSettings: { isShowingSettings = true }
                    )
                    .padding(.horizontal, AppSpacing.large)
                }
                .padding(.bottom, AppSpacing.small)
            }
        }
        .onAppear {
            // onChangeCompat 不投递初值；暂停中打开时 ticker 已停，不在这里取样当前句会一直显示未读。
            clock = ListeningCueClock(sampleTime: sessionStore.currentTime, sampleDate: Date())
        }
        .onChangeCompat(of: sessionStore.currentTime) { time in
            clock = ListeningCueClock(sampleTime: time, sampleDate: Date())
        }
        .onChangeCompat(of: sessionStore.isPlaying) { _ in
            clock = ListeningCueClock(sampleTime: sessionStore.currentTime, sampleDate: Date())
        }
        .task(id: sessionStore.foregroundSourceID) {
            await refreshSourceToastScope()
        }
        .onDisappear {
            endSourceToastScope()
        }
        .confirmationDialog("定时停止朗读", isPresented: $isShowingTimerDialog, titleVisibility: .visible) {
            sleepTimerDialogButtons
        }
        .sheet(isPresented: $isShowingSettings, onDismiss: { isShowingSettings = false }) {
            CompatibleNavigationRoot {
                TTSConfigSettingsView()
            }
        }
        .sheet(isPresented: $isShowingDirectory, onDismiss: { isShowingDirectory = false }) {
            AudiobookChapterDirectorySheet(session: sessionStore, isPresented: $isShowingDirectory)
        }
        .listeningSetup($listeningRequest)
        .playerFollowsSystemAppearance()
    }

    /// 音色胶囊：打开本书的听书设置（单人 / 多人、音色、角色配音）。起播不再每次弹设置页，
    /// 这里是播放中改模式的入口；保存后会话按新配置从当前句接着读（角色表与服务变更都会热切换）。
    /// 没有章节来源（旧回调路径）时退回语音服务设置。
    private func openListeningSetup() {
        guard let bookID = sessionStore.readAloudBookID, let source = sessionStore.chapterSource else {
            isShowingSettings = true
            return
        }
        listeningRequest = SpeechListeningRequest(
            bookID: bookID,
            source: source,
            chapter: sessionStore.currentChapterIndex,
            startPlayback: { [sessionStore] in
                if !sessionStore.isPlaying { sessionStore.resume() }
            }
        )
    }

    private var modeBinding: Binding<AudiobookDisplayMode> {
        Binding(get: { displayMode }, set: { switchMode($0) })
    }

    private func switchMode(_ mode: AudiobookDisplayMode) {
        guard displayMode != mode else { return }
        AppHaptics.light()
        withAnimation(reduceMotion ? AppMotion.content : .spring(response: 0.55, dampingFraction: 0.86)) {
            displayMode = mode
        }
    }

    private func close() {
        AppHaptics.light()
        sessionStore.isFullPlayerPresented = false
        dismiss()
    }

    private func refreshSourceToastScope() async {
        guard let sourceID = sessionStore.foregroundSourceID else {
            updateSourceToastScope(nil)
            return
        }

        let stored: StoredSource?
        do {
            if let byAlias = try await container.sourceRepository.fetchSource(alias: sourceID) {
                stored = byAlias
            } else {
                stored = try await container.sourceRepository.fetchSource(bookSourceUrl: sourceID)
            }
        } catch {
            stored = nil
        }

        guard !Task.isCancelled, sessionStore.foregroundSourceID == sourceID else { return }
        let key = stored.map {
            SourceScriptToastCenter.scopeKey(
                bookSourceUrl: $0.source.legadoSource?.bookSourceUrl ?? $0.bookSourceUrl,
                bookSourceName: $0.source.legadoSource?.bookSourceName ?? $0.source.sourceName
            )
        }
        updateSourceToastScope(key)
    }

    private func updateSourceToastScope(_ key: String?) {
        let trimmed = key?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let desired = trimmed.isEmpty ? nil : trimmed
        guard desired != sourceToastScopeKey else { return }
        endSourceToastScope()
        guard let desired else { return }
        sourceToastScope = container.sourceScriptToastCenter.beginForegroundScope(sourceKey: desired)
        sourceToastScopeKey = desired
    }

    private func endSourceToastScope() {
        if let sourceToastScope {
            container.sourceScriptToastCenter.endForegroundScope(sourceToastScope)
        }
        sourceToastScope = nil
        sourceToastScopeKey = nil
    }

    // MARK: - More Menu

    private var moreMenu: some View {
        Menu {
            Button {
                sessionStore.previousChapter()
            } label: {
                Label("上一章", systemImage: "backward.end")
            }
            .disabled(!sessionStore.canGoPreviousChapter)
            Button {
                sessionStore.nextChapter()
            } label: {
                Label("下一章", systemImage: "forward.end")
            }
            .disabled(!sessionStore.canGoNextChapter)
            Button {
                isShowingTimerDialog = true
            } label: {
                Label(timerMenuTitle, systemImage: "moon.zzz")
            }
            Button {
                openListeningSetup()
            } label: {
                Label("听书设置（单人 / 多人）", systemImage: "person.2")
            }
            Divider()
            Button(role: .destructive) {
                sessionStore.stop()
            } label: {
                Label("结束听书", systemImage: "xmark")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(AudiobookTheme.controlForeground)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("更多")
    }

    private var timerMenuTitle: String {
        switch sessionStore.sleepTimerOption {
        case .off: return "定时停止"
        case .minutes15, .minutes30, .minutes60:
            if let remaining = sessionStore.sleepTimerRemainingSeconds {
                return "定时 \(remaining / 60) 分钟后"
            }
            return "定时停止"
        case .endOfSegment: return "播完当前句"
        case .endOfChapter: return "播完当前章"
        }
    }

    // MARK: - Sleep Timer Dialog

    @ViewBuilder
    private var sleepTimerDialogButtons: some View {
        ForEach(timerOptions, id: \.option) { item in
            Button {
                sessionStore.setSleepTimer(item.option)
            } label: {
                if sessionStore.sleepTimerOption == item.option {
                    Label(item.title, systemImage: "checkmark")
                } else {
                    Text(item.title)
                }
            }
        }
        Button("取消", role: .cancel) {}
    }

    private var timerOptions: [(option: ReadAloudSleepTimerOption, title: String)] {
        [
            (.minutes15, "15 分钟"),
            (.minutes30, "30 分钟"),
            (.minutes60, "60 分钟"),
            (.endOfSegment, "播完当前句"),
            (.endOfChapter, "播完当前章"),
            (.off, "关闭定时"),
        ]
    }
}
