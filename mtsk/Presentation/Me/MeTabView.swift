//
//  MeTabView.swift
//  mtsk
//
//  Created by Codex on 2026/3/20.
//

import SwiftUI
import UniformTypeIdentifiers
import JavaScriptCore
import UIKit
#if canImport(AVFoundation)
import AVFoundation
#endif

struct MeTabView: View {
    @EnvironmentObject private var container: DependencyContainer
    @StateObject var viewModel: MeViewModel
    let initialDestination: MeDestination?
    /// 云备份页里的「本地书库」用；为 nil 时不显示该分区。
    let localLibrary: LocalBookLibrary?
    @State private var selectedDestination: MeDestination?
    @State private var showsDictionaryRules = false
    @AppStorage("bs_autoAddOnRead") private var autoAddOnRead = false
    @AppStorage("bs_shiDu") private var showTrialHint = false
    @AppStorage("changLiang") private var keepScreenOn = false
    @AppStorage("bs_sortType") private var sortTypeRaw = BookshelfSortMode.mixed.rawValue
    @AppStorage("bs_updateType") private var updateTypeRaw = BookshelfUpdatePolicy.everyHalfHour.rawValue
    @AppStorage("autoRead") private var autoRead = false
    @AppStorage("bs_tapCoverOpensDetail") private var tapCoverOpensDetail = false
    @AppStorage("bs_showUpdateBadge") private var showsUpdateBadge = true
    @AppStorage("tr_useLongPress") private var longPressSelectText = true
    @AppStorage("sourceCheck.showBanner") private var showSourceCheckBanner = false
    @AppStorage(AppHaptics.userDefaultsKey) private var hapticsEnabled = true
    @AppStorage(BookOpenAnimationPreference.key) private var bookOpenAnimation = true

    init(viewModel: MeViewModel, initialDestination: MeDestination? = nil, localLibrary: LocalBookLibrary? = nil) {
        _viewModel = StateObject(wrappedValue: viewModel)
        self.initialDestination = initialDestination
        self.localLibrary = localLibrary
    }

    var body: some View {
        List {
            if PremiumAvailability.isEntryVisible() {
                PremiumEntrySection(store: container.entitlementStore)
            }

            AppearanceSettingsSection(store: container.skinStore, premiumGate: container.premiumGate)

            Section {
                Toggle("振动反馈", isOn: $hapticsEnabled)
                    .accessibilityIdentifier("settings.haptics.enabled")
            } header: {
                Text("操作反馈")
            } footer: {
                Text("关闭后，App 内的按键、目录和列表操作均不触发振动。")
            }

            Section("阅读") {
                Toggle("试读提示", isOn: $showTrialHint)
                Toggle("开始阅读自动加入书架", isOn: $autoAddOnRead)
                Toggle("阅读时屏幕常亮", isOn: $keepScreenOn)
                Toggle("文本阅读界面长按选择文字", isOn: $longPressSelectText)
                settingsRow(title: String(localized: "阅读统计"), destination: .readingStats)
            }

            Section("书架与搜索") {
                Picker("书架排序方式", selection: $sortTypeRaw) {
                    ForEach(BookshelfSortMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                Picker("书架更新策略", selection: $updateTypeRaw) {
                    ForEach(BookshelfUpdatePolicy.allCases) { policy in
                        Text(policy.title).tag(policy.rawValue)
                    }
                }
                Toggle("启动后继续上次阅读", isOn: $autoRead)
                Toggle("点击书封进入详情页", isOn: $tapCoverOpensDetail)
                    .accessibilityIdentifier("settings.bookshelf.tapDetail")
                Toggle("显示书架更新标记", isOn: $showsUpdateBadge)
                    .accessibilityIdentifier("settings.bookshelf.updateBadge")
                Toggle("打开书籍时播放翻书动画", isOn: $bookOpenAnimation)
                    .accessibilityIdentifier("settings.bookshelf.openAnimation")
                settingsRow(title: String(localized: "书本搜索界面设置"), destination: .searchSettings)
            }

            Section {
                settingsRow(title: String(localized: "漫画阅读界面设置"), destination: .comicReaderSettings)
                settingsRow(title: String(localized: "文本阅读界面设置"), destination: .readerSettings)
                Button("词典规则") { showsDictionaryRules = true }
                Toggle("显示书源检测进度条", isOn: $showSourceCheckBanner)
            } header: {
                Text("书源与内容")
            } footer: {
                Text("默认关闭。关闭时，书架顶部不显示“快速检测中”，检测完成后只提示一下“检测成功”。")
            }

            Section {
                settingsRow(title: String(localized: "清理缓存"), destination: .cacheManagement)
            } header: {
                Text("缓存管理")
            } footer: {
                Text("经常看漫画或听书的用户可以偶尔清理一下，释放设备存储空间。")
            }

            DiagnosticExportSection(logger: container.logger)
        }
        .appReadableListWidth()
        .compatibleNavigationDestination(item: $selectedDestination) { destination in
            destinationView(for: destination)
        }
        .inkScrollBackground()
        .sheet(isPresented: $showsDictionaryRules) { ReaderDictionaryRulesView() }
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(.inline)
        .hidesNavigationBarCompat(false)
        .task {
            await viewModel.loadSummary()
        }
        .onAppear {
            if selectedDestination == nil {
                selectedDestination = initialDestination
            }
        }
        .alert("提示", isPresented: Binding(
            get: { viewModel.actionMessage != nil },
            set: { newValue in
                if !newValue {
                    viewModel.dismissMessage()
                }
            }
        )) {
            Button("知道了", role: .cancel) {
                viewModel.dismissMessage()
            }
        } message: {
            Text(viewModel.actionMessage ?? "")
        }
        .pageLifecycleLog("MeTabView") {
            "destination=\(selectedDestination?.rawValue ?? "root")"
        }
    }

    private var currentSortTitle: String {
        BookshelfSortMode.fromPersistedValue(sortTypeRaw).title
    }

    private var currentUpdateTitle: String {
        BookshelfUpdatePolicy.fromPersistedValue(updateTypeRaw).title
    }

    private func settingsRow(title: String, value: String? = nil, destination: MeDestination) -> some View {
        Button {
            selectedDestination = destination
        } label: {
            HStack {
                Text(title)
                    .foregroundStyle(.primary)
                Spacer()
                if let value, !value.isEmpty {
                    Text(value)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppRowHighlightButtonStyle())
    }

    @ViewBuilder
    private func destinationView(for destination: MeDestination) -> some View {
        Group {
            switch destination {
            case .readerSettings:
                ReaderSettingsPage()
            case .searchSettings:
                SearchSettingsPage()
            case .bookshelfSettings:
                BookshelfSettingsPage()
            case .comicReaderSettings:
                ComicReaderSettingsPage()
            case .cacheManagement:
                CacheManagementPage(viewModel: viewModel)
            case .cloudBackup:
                #if SELF_SIGNED_FULL_ACCESS
                LocalBackupPage(controller: container.localBackupController)
                #else
                CloudBackupPage(viewModel: viewModel, localLibrary: localLibrary)
                #endif
            case .about:
                AboutPage()
            case .readingStats:
                ReadingStatsPage(viewModel: ReadingStatsViewModel(repository: container.readingStatsRepository))
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .hidesNavigationBarCompat(false)
    }
}

private struct ReaderSettingsPage: View {
    @ObservedObject private var appearance = ReaderAppearanceLibrary.shared
    @State private var showsAppearanceManager = false
    @State private var showsSelectionToolbarSettings = false
    @State private var showsReadingConfigTransfer = false
    @AppStorage("reader.theme.index") private var themeIndex = 0
    @AppStorage("tr_fontName") private var fontName = ""
    @AppStorage("tr_fontSize") private var fontSize = 20.0
    @AppStorage("reader.line.spacing") private var lineSpacing = 8.0
    @AppStorage("reader.typography.paragraphSpacing") private var paragraphSpacing = 14.0
    @AppStorage("reader.typography.headIndentCharacters") private var headIndentCharacters = 2.0
    @AppStorage("reader.alignment") private var alignmentRaw = ReaderLayoutPreset.defaultAlignmentRaw
    @AppStorage("reader.typeset.style") private var typesetStyleRaw = ReaderTypesetStyle.classic.rawValue
    @AppStorage("tr_speakType") private var speakType = 0
    @AppStorage("tr_speechRate") private var speechRate = 0.45
    @AppStorage("tr_speechPitch") private var speechPitch = 1.0
    @ObservedObject private var ttsProfiles = TTSProfileStore.shared
    @AppStorage("tr_speechEngine") private var speechEngine = 0
    @AppStorage("tr_speechHTTPEndpoint") private var speechHTTPEndpoint = ""
    @AppStorage("tr_speechHTTPMethod") private var speechHTTPMethod = CustomTTSHTTPMethod.post.rawValue
    @AppStorage("tr_speechHTTPContentType") private var speechHTTPContentType = CustomTTSEnginePreset.genericJSON.contentType
    @AppStorage("tr_speechHTTPAuthTemplate") private var speechHTTPAuthTemplate = ""
    @State private var speechHTTPAuthToken = SensitiveCredentialMigration.loadSpeechHTTPAuthToken()
    @AppStorage("tr_speechHTTPVoice") private var speechHTTPVoice = ""
    @AppStorage("tr_speechHTTPVoiceListURL") private var speechHTTPVoiceListURL = ""
    @AppStorage("tr_speechHTTPVoiceListCache") private var speechHTTPVoiceListCache = ""
    @AppStorage("tr_speechHTTPBodyTemplate") private var speechHTTPBodyTemplate = CustomTTSEnginePreset.genericJSON.bodyTemplate
    @AppStorage("fanjianZi") private var fanjianMode = 0
    @AppStorage("tr_iPadDoubleCol") private var iPadDoubleCol = false
    @AppStorage("changLiang") private var keepScreenOn = false
    @AppStorage("tr_autoDarkModel") private var autoDarkMode = false
    @AppStorage("reader.dayNight.mode") private var dayNightModeRaw = ""
    @AppStorage("tr_autoHomeIndicator") private var autoHideHomeIndicator = true
    @AppStorage("r_popGestureType") private var popGestureType = ReaderPopGestureMode.guarded.rawValue
    @AppStorage("reader.page.turn.animation") private var pageTurnAnimationEnabled = true
    @AppStorage(ReaderPrefetchPolicy.forwardCountKey) private var prefetchForwardCount = ReaderPrefetchPolicy.normalForwardCount
    @AppStorage(AppHaptics.userDefaultsKey) private var hapticsEnabled = true
    @AppStorage("tr_showTime") private var showTime = false
    @AppStorage("tr_showBatView") private var showBatteryView = false
    @AppStorage("tr_showBatLabel") private var showBatteryLabel = false
    @AppStorage("reader.header.fontSize") private var headerFontSize = 12.0
    @AppStorage("reader.header.fontWeight") private var headerFontWeight = 0.0
    @AppStorage("tr_showCpTitle") private var showChapterTitle = false
    @AppStorage("tr_showProgress") private var showChapterProgress = true
    @AppStorage("tr_showFProgress") private var showBookProgress = false
    @AppStorage("tr_useLongPress") private var longPressSelectText = true
    @AppStorage(ReaderPreferencesStore.readerTutorialNeverShowKey) private var hidesReaderTutorial = false
    @State private var speechHTTPPreset = CustomTTSEnginePreset.genericJSON
    @State private var speechHTTPVoices: [CustomTTSVoice] = []
    @State private var isLoadingSpeechVoices = false
    @State private var speechVoiceMessage: String?

    var body: some View {
        Form {
            Section("字体与排版") {
                Button("导入与管理字体、背景") { showsAppearanceManager = true }
                Picker("字体", selection: $fontName) {
                    ForEach(appearance.fontOptions.filter { $0.fontName.isEmpty || UIFont(name: $0.fontName, size: 20) != nil }) { option in
                        Text(option.title).tag(option.fontName)
                    }
                }
                HStack {
                    Text("字号")
                    Slider(value: $fontSize, in: ReaderTypographyLimits.fontSize, step: 1)
                    Text("\(Int(fontSize))")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack {
                    Text("行距")
                    Slider(value: $lineSpacing, in: 2...16, step: 1)
                    Text("\(Int(lineSpacing))")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack {
                    Text("段间距")
                    Slider(value: $paragraphSpacing, in: 0...40, step: 1)
                    Text("\(Int(paragraphSpacing))")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack {
                    Text("首行缩进")
                    Slider(value: $headIndentCharacters, in: ReaderTypographyLimits.headIndentCharacters, step: 1)
                    Text("\(Int(headIndentCharacters))字")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Text("0 字为不缩进，默认 2 字。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("对齐", selection: $alignmentRaw) {
                    Text("左对齐").tag(0)
                    Text("居中").tag(1)
                    Text("右对齐").tag(2)
                    Text("两端对齐").tag(3)
                }
                Picker("排版算法", selection: $typesetStyleRaw) {
                    ForEach(ReaderTypesetStyle.allCases) { style in
                        Text("\(style.title) · \(style.detail)").tag(style.rawValue)
                    }
                }
            }

            Section("阅读外观") {
                Picker("昼夜模式", selection: dayNightModeBinding) {
                    ForEach(ReaderDayNightMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("reader.settings.dayNightMode")
                Text("全局模式会同步应用到正文、目录和阅读面板。单本书设置了独立阅读方案时，以单书方案为准。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("阅读配置导入/导出") {
                    showsReadingConfigTransfer = true
                }
            }

            Section("朗读与转换") {
                NavigationLink {
                    TTSConfigSettingsView()
                } label: {
                    HStack {
                        Label("AI 听书与服务商配置 (BYOK)", systemImage: "headphones")
                        Spacer()
                        Text(TTSProfileStore.shared.activeProfile.name)
                            .appFont(size: 14)
                            .foregroundStyle(.secondary)
                    }
                }

                Picker("朗读模式", selection: $speakType) {
                    Text("按段落无缝朗读").tag(0)
                    Text("按全章朗读").tag(1)
                }
                Picker("朗读引擎", selection: $speechEngine) {
                    Text("系统 TTS").tag(0)
                    Text("自定义 HTTP").tag(1)
                }
                #if canImport(AVFoundation)
                if speechEngine == 0 {
                    SystemSpeechVoicePicker(identifier: Binding(
                        get: { ttsProfiles.systemVoiceIdentifier },
                        set: { ttsProfiles.updateSystemVoice($0) }
                    ), defaultIdentifier: "")
                    .accessibilityIdentifier("reader.settings.systemVoice")
                }
                #endif
                if speechEngine == 1 {
                    Picker("HTTP 预设", selection: $speechHTTPPreset) {
                        ForEach(CustomTTSEnginePreset.allCases) { preset in
                            Text(preset.title).tag(preset)
                        }
                    }
                    Button {
                        applySpeechHTTPPreset(speechHTTPPreset)
                    } label: {
                        Label("套用预设模板", systemImage: "wand.and.stars")
                    }
                    TextField("自定义 TTS 接口", text: $speechHTTPEndpoint)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                    Picker("请求方法", selection: $speechHTTPMethod) {
                        ForEach(CustomTTSHTTPMethod.allCases) { method in
                            Text(method.rawValue).tag(method.rawValue)
                        }
                    }
                    TextField("Content-Type", text: $speechHTTPContentType)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                    TextField("Header 模板，如 Authorization: Bearer {{token}}", text: $speechHTTPAuthTemplate)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                    SecureField("鉴权 Token（不进入备份）", text: $speechHTTPAuthToken)
                        .textContentType(.password)
                    TextField("语音 ID", text: $speechHTTPVoice)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                    if !speechHTTPVoices.isEmpty {
                        Picker("远端语音", selection: $speechHTTPVoice) {
                            Text("不指定").tag("")
                            ForEach(speechHTTPVoices) { voice in
                                Text(voice.title).tag(voice.id)
                            }
                        }
                    }
                    TextField("语音列表接口", text: $speechHTTPVoiceListURL)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .keyboardType(.URL)
                    Button {
                        Task { await loadSpeechHTTPVoices() }
                    } label: {
                        if isLoadingSpeechVoices {
                            HStack(spacing: AppSpacing.small) {
                                ProgressView()
                                Text("正在拉取语音列表…")
                            }
                        } else {
                            Label("拉取远端语音列表", systemImage: "waveform")
                        }
                    }
                    .disabled(isLoadingSpeechVoices || speechHTTPVoiceListURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    TextField("Body 模板", text: $speechHTTPBodyTemplate)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .font(.system(.caption, design: .monospaced))
                    if let speechVoiceMessage {
                        Text(speechVoiceMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Text("朗读语速")
                    Slider(value: $speechRate, in: 0.25...0.65, step: 0.01)
                    Text(String(format: "%.2f", speechRate))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                HStack {
                    Text("朗读音调")
                    Slider(value: $speechPitch, in: 0.5...2.0, step: 0.1)
                    Text(String(format: "%.1f", speechPitch))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Picker("繁简转换", selection: $fanjianMode) {
                    ForEach(ReaderChineseConversionMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
            }

            Section("设备行为") {
                Toggle("阅读时屏幕常亮", isOn: $keepScreenOn)
                Toggle("阅读时自动隐藏小横条", isOn: $autoHideHomeIndicator)
                Toggle("振动反馈（全局）", isOn: $hapticsEnabled)
                ReaderStatusBarSettings()
                Text("控制系统时间、信号和电量。章节标题、阅读时间等请在阅读设置的「页内信息」中调整。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("阅读时侧滑返回方式", selection: $popGestureType) {
                    ForEach(ReaderPopGestureMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                Text("默认先轻点正文中间显示工具栏，再从正文左侧约三分之一区域向右滑，返回打开阅读器的页面。工具栏顶部下滑也可退出阅读；隐藏工具栏后滑动用于翻页。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("轻点翻页动画", isOn: $pageTurnAnimationEnabled)
                Text("关闭后，轻点直接翻页，手指滑动仍跟手翻页。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker("小说自动预缓存", selection: $prefetchForwardCount) {
                    ForEach(ReaderPrefetchPolicy.forwardCountChoices, id: \.self) { count in
                        Text("后续 \(count) 章").tag(count)
                    }
                }
                Toggle("宽屏时双栏阅读", isOn: $iPadDoubleCol)
            }

            Section("页脚信息") {
                Toggle("显示章节标题", isOn: $showChapterTitle)
                ReaderHeaderTypographyControls(fontSize: $headerFontSize, fontWeight: $headerFontWeight)
                Toggle("显示章节页进度", isOn: $showChapterProgress)
                Toggle("显示全书百分比进度", isOn: $showBookProgress)
                Toggle("显示时间", isOn: $showTime)
                Toggle("显示电池", isOn: $showBatteryView)
                Toggle("显示电池电量", isOn: $showBatteryLabel)
            }

            Section("交互") {
                Toggle("长按选择文字", isOn: $longPressSelectText)
                Toggle("显示阅读提示按钮", isOn: Binding(
                    get: { !hidesReaderTutorial },
                    set: { hidesReaderTutorial = !$0 }
                ))
                .accessibilityIdentifier("reader.settings.tutorial.button")
                Button("选字工具栏") {
                    showsSelectionToolbarSettings = true
                }
            }
        }
        .appReadableListWidth()
        .sheet(isPresented: $showsAppearanceManager) {
            ReaderAppearanceManager(fontName: $fontName, themeIndex: $themeIndex)
        }
        .sheet(isPresented: $showsSelectionToolbarSettings) {
            ReaderSelectionToolbarSettingsView()
        }
        .sheet(isPresented: $showsReadingConfigTransfer) {
            ReaderReadingConfigTransferView(appearance: appearance)
        }
        .inkScrollBackground()
        .navigationTitle("设置")
        .onAppear(perform: loadCachedSpeechHTTPVoices)
        .onChange(of: speechHTTPAuthToken) { token in
            _ = SensitiveCredentialMigration.saveSpeechHTTPAuthToken(token)
        }
        .pageLifecycleLog("ReaderSettingsPage") {
            "fontSize=\(Int(fontSize)) lineSpacing=\(Int(lineSpacing)) headIndent=\(Int(headIndentCharacters))"
        }
    }

    private var dayNightModeBinding: Binding<ReaderDayNightMode> {
        Binding(
            get: {
                if let mode = ReaderDayNightMode(rawValue: dayNightModeRaw) { return mode }
                if autoDarkMode { return .system }
                return ReaderThemeOption.option(forStorageIndex: themeIndex).isDark ? .night : .day
            },
            set: { mode in
                dayNightModeRaw = mode.rawValue
                autoDarkMode = mode == .system
            }
        )
    }

    private func applySpeechHTTPPreset(_ preset: CustomTTSEnginePreset) {
        speechHTTPMethod = preset.method.rawValue
        speechHTTPContentType = preset.contentType
        speechHTTPAuthTemplate = preset.authTemplate
        speechHTTPBodyTemplate = preset.bodyTemplate
    }

    private func loadCachedSpeechHTTPVoices() {
        guard let data = speechHTTPVoiceListCache.data(using: .utf8),
              let voices = try? JSONDecoder().decode([CustomTTSVoice].self, from: data) else {
            speechHTTPVoices = []
            return
        }
        speechHTTPVoices = voices
    }

    private func loadSpeechHTTPVoices() async {
        let trimmedURL = speechHTTPVoiceListURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURL) else {
            speechVoiceMessage = String(localized: "语音列表接口地址无效。")
            return
        }
        isLoadingSpeechVoices = true
        speechVoiceMessage = nil
        defer { isLoadingSpeechVoices = false }

        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            applySpeechAuthHeaders(to: &request)
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                throw ReaderError.networkFailure(String(localized: "语音列表接口返回异常"))
            }
            let voices = CustomTTSVoiceListParser.parse(data: data)
            speechHTTPVoices = voices
            if let encoded = try? JSONEncoder().encode(voices),
               let json = String(data: encoded, encoding: .utf8) {
                speechHTTPVoiceListCache = json
            }
            speechVoiceMessage = voices.isEmpty ? String(localized: "没有识别到语音列表。") : String(localized: "已读取 \(voices.count) 个语音。")
        } catch {
            speechVoiceMessage = String(localized: "语音列表读取失败：\(error.localizedDescription)")
        }
    }

    private func applySpeechAuthHeaders(to request: inout URLRequest) {
        for line in speechHTTPAuthTemplate.components(separatedBy: .newlines) {
            let resolved = line.replacingOccurrences(of: "{{token}}", with: speechHTTPAuthToken)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let separator = resolved.firstIndex(of: ":") else { continue }
            let name = String(resolved[..<separator]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(resolved[resolved.index(after: separator)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !value.isEmpty else { continue }
            request.setValue(value, forHTTPHeaderField: name)
        }
    }
}

private struct SearchSettingsPage: View {
    @AppStorage("search_showHis") private var showSearchHistory = true
    @AppStorage("search_showRel") private var showSearchRel = true
    @AppStorage("search_showFilterTip") private var showFilterTip = true
    @AppStorage("search_filterResultT") private var resultFilterRaw = SearchResultFilterMode.noFilter.rawValue
    @AppStorage("search_filterSourceT") private var sourceTypeFilterRaw = SearchSourceTypeFilter.all.rawValue
    @AppStorage("search.global.sourceLimit") private var globalSearchSourceLimit = 8
    @AppStorage("search.prioritizeUsedSources") private var prioritizeUsedSources = true

    var body: some View {
        Form {
            Section("展示内容") {
                Toggle("显示搜索历史", isOn: $showSearchHistory)
                Toggle("显示搜索热词", isOn: $showSearchRel)
                Toggle("过滤提示", isOn: $showFilterTip)
            }

            Section {
                Picker("书源类型筛选", selection: $sourceTypeFilterRaw) {
                    ForEach(SearchSourceTypeFilter.allCases) { filter in
                        Text(filter.title).tag(filter.rawValue)
                    }
                }
                Picker("搜索结果过滤方式", selection: $resultFilterRaw) {
                    ForEach(SearchResultFilterMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
            } header: {
                Text("过滤方式")
            } footer: {
                Text("重要提示：书太多或找不到书时请尝试更改过滤方式")
            }

            Section {
                Toggle("优先常用书源", isOn: $prioritizeUsedSources)
            } header: {
                Text("搜索顺序")
            } footer: {
                Text("先按书源权重，同权重时优先本机阅读过书籍较多的书源；不缩减搜索范围。此排序不使用其他用户的数据。")
            }

            Section("搜索范围") {
                Stepper("全局搜索书源数：\(globalSearchSourceLimit)", value: $globalSearchSourceLimit, in: 4...24, step: 1)
            }
        }
        .appReadableListWidth()
        .inkScrollBackground()
        .navigationTitle("设置")
        .pageLifecycleLog("SearchSettingsPage") {
            "history=\(showSearchHistory) related=\(showSearchRel)"
        }
    }
}

private struct BookshelfSettingsPage: View {
    @AppStorage("bs_autoAddOnRead") private var autoAddOnRead = false
    @AppStorage("bs_shiDu") private var showTrialHint = false
    @AppStorage("autoRead") private var autoRead = false
    @AppStorage("bs_sortType") private var sortTypeRaw = BookshelfSortMode.mixed.rawValue
    @AppStorage("bs_updateType") private var updateTypeRaw = BookshelfUpdatePolicy.everyHalfHour.rawValue
    @AppStorage("bs_notifyOnUpdate") private var notifyOnUpdate = false

    var body: some View {
        Form {
            Section {
                Toggle("试读提示", isOn: $showTrialHint)
                Toggle("开始阅读自动加入书架", isOn: $autoAddOnRead)
                Picker("书架排序方式", selection: $sortTypeRaw) {
                    ForEach(BookshelfSortMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                Picker("书架更新策略", selection: $updateTypeRaw) {
                    ForEach(BookshelfUpdatePolicy.allCases) { policy in
                        Text(policy.title).tag(policy.rawValue)
                    }
                }
                .onChange(of: updateTypeRaw) { _ in
                    BookshelfBackgroundRefreshScheduler.shared.scheduleFromCurrentSettings()
                }
                Toggle("更新提醒", isOn: $notifyOnUpdate)
                    .onChange(of: notifyOnUpdate) { enabled in
                        if enabled { BookshelfUpdateNotificationService.shared.requestAuthorizationIfNeeded() }
                    }
                Toggle("启动后继续上次阅读", isOn: $autoRead)
            } header: {
                Text("书架界面")
            } footer: {
                Text("列表模式书架可左滑置顶以达到手动排序功能\n‘按更新排’需站点规则中的‘最后一章节更新时间’配合\n更新提醒：按上面的更新策略检查到新章节时发系统通知，点击直达该书")
            }
        }
        .appReadableListWidth()
        .inkScrollBackground()
        .navigationTitle("设置")
        .pageLifecycleLog("BookshelfSettingsPage") {
            "autoRead=\(autoRead) sort=\(sortTypeRaw) update=\(updateTypeRaw) notify=\(notifyOnUpdate)"
        }
    }
}

private struct ComicReaderSettingsPage: View {
    @AppStorage("r_popGestureType") private var popGestureType = ReaderPopGestureMode.guarded.rawValue
    @AppStorage("comic.chapter.fontSize") private var chapterFontSize = 15.0
    @AppStorage("comic.chapter.fontWeight") private var chapterFontWeight = 2.0
    @AppStorage("cr_showCpTitle") private var showChapterTitle = true
    @AppStorage("cr_showPProgress") private var showChapterProgress = true
    @AppStorage("cr_showFProgress") private var showBookProgress = false
    @AppStorage("cr_fastS") private var fastScroll = false
    @AppStorage("cr_showS") private var showDivider = false
    @AppStorage("cr_showSI") private var showScrollIndicator = false

    var body: some View {
        Form {
            Section {
                Picker("阅读时侧滑返回方式", selection: $popGestureType) {
                    ForEach(ReaderPopGestureMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
            }

            Section("进度信息") {
                Toggle("显示章节标题", isOn: $showChapterTitle)
                ReaderHeaderTypographyControls(fontSize: $chapterFontSize, fontWeight: $chapterFontWeight, title: String(localized: "章节标题"))
                Toggle("显示章节页进度", isOn: $showChapterProgress)
                Toggle("显示全书百分比进度", isOn: $showBookProgress)
            }

            Section("滚动模式") {
                Toggle("快速滚动", isOn: $fastScroll)
                Text("开启后，松手滑行距离更长，适合快速浏览长条漫画。")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("显示分割线", isOn: $showDivider)
                Toggle("显示滚动条", isOn: $showScrollIndicator)
            }
        }
        .appReadableListWidth()
        .inkScrollBackground()
        .navigationTitle("设置")
        .pageLifecycleLog("ComicReaderSettingsPage") {
            "fastScroll=\(fastScroll) showDivider=\(showDivider)"
        }
    }
}

private struct CacheManagementPage: View {
    @ObservedObject var viewModel: MeViewModel
    @State private var pendingClear: CacheClearAction?

    /// 清理前先确认：正文与漫画缓存里含离线下载的内容，误点一下就要重新下载。
    private enum CacheClearAction: String, Identifiable {
        case chapters, covers, comicImages, speechAudio, searchHistory, all
        var id: String { rawValue }

        var title: String {
            switch self {
            case .chapters: return String(localized: "清理正文缓存？")
            case .covers: return String(localized: "清理封面缓存？")
            case .comicImages: return String(localized: "清理漫画图片缓存？")
            case .speechAudio: return String(localized: "清理朗读音频缓存？")
            case .searchHistory: return String(localized: "清理搜索历史？")
            case .all: return String(localized: "全部清理？")
            }
        }

        var message: String {
            switch self {
            case .chapters: return String(localized: "已缓存和离线下载的章节正文（含正文里的图片）都会删除，之后阅读需要重新联网下载。")
            case .covers: return String(localized: "封面会在下次显示时重新下载。")
            case .comicImages: return String(localized: "已缓存和离线下载的漫画图片都会删除，之后阅读需要重新联网下载。")
            case .speechAudio: return String(localized: "正在使用的音频会保留。其余音频会在需要时重新生成，在线音色需要联网。")
            case .searchHistory: return String(localized: "搜索历史将被清空。")
            case .all: return String(localized: "将清理正文、封面、漫画图片、朗读音频缓存和搜索历史，其中包括离线下载内容。正在使用的朗读音频会保留。")
            }
        }
    }

    var body: some View {
        List {
            Section("缓存概览") {
                statRow(String(localized: "正文缓存"), value: String(localized: "\(viewModel.cacheSummary.chapterCacheCount) 章 · \(ByteCountFormatter.string(fromByteCount: viewModel.cacheSummary.chapterCacheBytes, countStyle: .file))"))
                statRow(String(localized: "封面缓存"), value: String(localized: "\(viewModel.cacheSummary.coverCacheCount) 张"))
                statRow(String(localized: "封面大小"), value: ByteCountFormatter.string(fromByteCount: viewModel.cacheSummary.coverCacheBytes, countStyle: .file))
                statRow(String(localized: "漫画图片"), value: ByteCountFormatter.string(fromByteCount: viewModel.cacheSummary.comicImageBytes, countStyle: .file))
                statRow(String(localized: "正文图片"), value: ByteCountFormatter.string(fromByteCount: viewModel.cacheSummary.contentImageBytes, countStyle: .file))
                statRow(String(localized: "朗读音频缓存"), value: ByteCountFormatter.string(fromByteCount: viewModel.cacheSummary.speechCacheBytes, countStyle: .file))
                statRow(String(localized: "搜索历史"), value: String(localized: "\(viewModel.cacheSummary.searchHistoryCount) 条"))
            }

            Section {
                actionButton(String(localized: "清理正文缓存"), role: .destructive) { pendingClear = .chapters }
                actionButton(String(localized: "清理封面缓存"), role: .destructive) { pendingClear = .covers }
                actionButton(String(localized: "清理漫画图片缓存"), role: .destructive) { pendingClear = .comicImages }
                actionButton(String(localized: "清理朗读音频缓存"), role: .destructive) { pendingClear = .speechAudio }
                actionButton(String(localized: "清理搜索历史"), role: .destructive) { pendingClear = .searchHistory }
                actionButton(String(localized: "全部清理"), role: .destructive) { pendingClear = .all }
            } header: {
                Text("清理操作")
            } footer: {
                Text("漫画图片缓存超过 512 MB 会自动清理较早的页；手动清理会连同离线下载的漫画一起删除。清理正文缓存时，正文里的图片也会一起清掉。")
            }
        }
        .appReadableListWidth()
        .inkScrollBackground()
        .navigationTitle("缓存管理")
        .task { await viewModel.loadSummary() }
        .alert(
            pendingClear?.title ?? "",
            isPresented: Binding(get: { pendingClear != nil }, set: { if !$0 { pendingClear = nil } }),
            presenting: pendingClear
        ) { action in
            Button("取消", role: .cancel) { pendingClear = nil }
            Button("清理", role: .destructive) {
                pendingClear = nil
                Task { await perform(action) }
            }
        } message: { action in
            Text(action.message)
        }
        .overlay {
            if viewModel.isClearing {
                ProgressView("处理中…")
                    .padding(AppSpacing.standard)
                    .appBlurBackground(in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .pageLifecycleLog("CacheManagementPage") {
            "chapterCache=\(viewModel.cacheSummary.chapterCacheCount) coverCache=\(viewModel.cacheSummary.coverCacheCount) clearing=\(viewModel.isClearing)"
        }
    }

    private func statRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private func perform(_ action: CacheClearAction) async {
        switch action {
        case .chapters: await viewModel.clearChapterCache()
        case .covers: await viewModel.clearCoverCache()
        case .comicImages: await viewModel.clearComicImageCache()
        case .speechAudio: await viewModel.clearSpeechCache()
        case .searchHistory: await viewModel.clearSearchHistory()
        case .all: await viewModel.clearAllCache()
        }
    }

    @ViewBuilder
    private func actionButton(_ title: String, role: ButtonRole?, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            HStack {
                Text(title)
                Spacer()
                if viewModel.isClearing {
                    ProgressView()
                        .scaleEffect(0.75)
                }
            }
        }
        .disabled(viewModel.isClearing)
    }
}

struct CloudBackupPage: View {
    @EnvironmentObject private var container: DependencyContainer
    @StateObject var viewModel: MeViewModel
    var localLibrary: LocalBookLibrary? = nil
    /// Embedded below the local complete-backup page: expose only the advanced
    /// category and WebDAV tools there, never a second full-backup surface.
    var isAdvancedOnly = false
    @AppStorage("webdav.endpoint") private var webDAVEndpoint = ""
    @AppStorage("webdav.username") private var webDAVUsername = ""
    @AppStorage("webdav.autoSync") private var webDAVAutoSync = false
    @AppStorage("webdav.autoSyncIntervalHours") private var webDAVAutoSyncIntervalHours = 24
    @AppStorage("bookshelf.batchExportFormat") private var batchExportFormatRaw = ReaderExportFormat.txt.rawValue
    @AppStorage("webdav.restoreStrategy") private var webDAVRestoreStrategyRaw = BackupRestoreMergeStrategy.keepNewer.rawValue
    @State private var webDAVPassword = ""
    @State private var exportSelectionExpanded = false
    @State private var webDAVHistoryExpanded = false
    @State private var exportDocument: BackupFileDocument?
    @State private var bookshelfArchiveDocument: BinaryFileDocument?
    @State private var isExporterPresented = false
    @State private var isBookshelfArchiveExporterPresented = false
    private enum BackupPicker: String, Identifiable {
        case data, library, folder
        var id: String { rawValue }
        var types: [UTType] {
            switch self {
            case .data: return [.json, BackupFileDocument.backupType]
            case .library: return [.zip]
            case .folder: return [.folder]
            }
        }
    }
    @State private var picker: BackupPicker?
    @State private var restoringLibrary = false
    @State private var isICloudWorking = false
    @State private var exportPaywallFeature: PremiumFeature?

    var body: some View {
        backupList
        .appReadableListWidth()
        .inkScrollBackground()
        .navigationTitle(isAdvancedOnly ? "分类备份与 WebDAV" : (PremiumBuildPolicy.current == .selfSigned ? "备份与恢复" : "云备份"))
        .navigationBarTitleDisplayMode(.inline)
        .hidesNavigationBarCompat(false)
        .disabled(isICloudWorking || restoringLibrary)
        .onReceive(container.iCloudBackupController.$isWorking) { isICloudWorking = $0 }
        .premiumPaywallSheet(feature: $exportPaywallFeature)
        .tint(XiangseStyle.accent)
        .onAppear {
            webDAVPassword = WebDAVCredentialStore.password(for: webDAVEndpoint)
            Task {
                await viewModel.loadSummary()
                if !isAdvancedOnly { await viewModel.loadBookshelfExportItems() }
                await viewModel.performWebDAVAutoSyncIfNeeded(
                    configuration: webDAVConfiguration,
                    enabled: webDAVAutoSync,
                    intervalHours: webDAVAutoSyncIntervalHours
                )
            }
        }
        .onChangeCompat(of: webDAVEndpoint) { endpoint in
            webDAVPassword = WebDAVCredentialStore.password(for: endpoint)
            WebDAVBackgroundSyncScheduler.shared.scheduleFromCurrentSettings()
        }
        .onChangeCompat(of: webDAVAutoSync) { _ in
            WebDAVBackgroundSyncScheduler.shared.scheduleFromCurrentSettings()
        }
        .onChangeCompat(of: webDAVAutoSyncIntervalHours) { _ in
            WebDAVBackgroundSyncScheduler.shared.scheduleFromCurrentSettings()
        }
        .fileExporter(
            isPresented: $isExporterPresented,
            document: exportDocument,
            contentType: .json,
            defaultFilename: exportDocument?.suggestedFilename ?? "mtsk-backup.json"
        ) { result in
            switch result {
            case .success:
                viewModel.markBackupExported()
            case .failure(let error):
                viewModel.actionMessage = String(localized: "导出失败：\(error.localizedDescription)")
            }
            exportDocument = nil
        }
        .fileExporter(
            isPresented: $isBookshelfArchiveExporterPresented,
            document: bookshelfArchiveDocument,
            contentType: UTType(filenameExtension: "zip") ?? .data,
            defaultFilename: bookshelfArchiveDocument?.suggestedFilename ?? "mtsk-bookshelf.zip"
        ) { result in
            switch result {
            case .success:
                viewModel.actionMessage = String(localized: "书架整本 ZIP 已导出。")
            case .failure(let error):
                viewModel.actionMessage = String(localized: "书架整本导出失败：\(error.localizedDescription)")
            }
            bookshelfArchiveDocument = nil
        }
        // Keep a single picker on the page, outside the List's transient sections.
        .sheet(item: $picker) { destination in
            LocalDocumentImportPicker(allowedContentTypes: destination.types, allowsMultipleSelection: false,
                                      asCopy: false, onPick: { result in
                picker = nil
                Task { await handleSelection(result, for: destination) }
            }, onCancel: { picker = nil })
        }
        .overlay {
            if viewModel.isSyncingBackup || restoringLibrary {
                ProgressView("处理中…")
                    .padding(AppSpacing.standard)
                    .appBlurBackground(in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .pageLifecycleLog("CloudBackupPage") {
            "syncing=\(viewModel.isSyncingBackup) webdavAutoSync=\(webDAVAutoSync) webdavFiles=\(viewModel.webDAVRemoteFiles.count)"
        }
    }

    @MainActor private func handleSelection(_ result: Result<[URL], Error>, for destination: BackupPicker) async {
        do {
            guard let url = try result.get().first else { throw CocoaError(.fileReadUnknown) }
            switch destination {
            case .folder:
                #if SELF_SIGNED_FULL_ACCESS
                await container.iCloudBackupController.chooseFolder(url)
                #else
                return
                #endif
            case .library:
                guard let localLibrary else { return }
                restoringLibrary = true
                defer { restoringLibrary = false }
                await LocalLibraryBackupSection.restore(from: url, into: localLibrary) { viewModel.actionMessage = $0 }
            case .data:
                restoringLibrary = true
                defer { restoringLibrary = false }
                let data = try await BackupFileDocument.read(from: url)
                await viewModel.restoreBackup(from: data)
            }
        } catch {
            if destination == .folder { container.iCloudBackupController.message = error.localizedDescription }
            else { viewModel.actionMessage = String(localized: "读取备份失败：\(error.localizedDescription)") }
        }
    }

    private var backupList: some View {
        List {
            if !isAdvancedOnly {
                #if !SELF_SIGNED_FULL_ACCESS
                ICloudBackupSection(controller: container.iCloudBackupController)
                    .disabled(viewModel.isSyncingBackup)
                CloudReadingSyncSection()
                    .disabled(viewModel.isSyncingBackup)
                #endif
            }
            Section {
                NavigationLink {
                    CloudBackupCategoryPage(
                        viewModel: viewModel,
                        category: .sources,
                        count: viewModel.librarySummary.sourceCount
                    )
                } label: {
                    cloudCategoryRow(.sources, count: viewModel.librarySummary.sourceCount)
                }
                NavigationLink {
                    CloudBackupCategoryPage(
                        viewModel: viewModel,
                        category: .bookshelf,
                        count: viewModel.librarySummary.bookshelfCount
                    )
                } label: {
                    cloudCategoryRow(.bookshelf, count: viewModel.librarySummary.bookshelfCount)
                }
                NavigationLink {
                    CloudBackupCategoryPage(
                        viewModel: viewModel,
                        category: .readingHistory,
                        count: viewModel.librarySummary.readingHistoryCount
                    )
                } label: {
                    cloudCategoryRow(.readingHistory, count: viewModel.librarySummary.readingHistoryCount)
                }
            } header: {
                Text("分类备份")
            } footer: {
                Text(isAdvancedOnly
                     ? "站点、书架和阅读足迹可分别迁移；此处分类文件不包含本地书原件。完整备份请返回上一级。"
                     : "站点、书架和阅读足迹可分别导入或导出。导出文件可保存到 iCloud Drive。上方的整套备份可同时包含本地书籍。")
            }

            if !isAdvancedOnly, let localLibrary {
                LocalLibraryBackupSection(library: localLibrary, chooseArchive: { picker = .library }) {
                    viewModel.actionMessage = $0
                }
            }

            if !isAdvancedOnly {
                Section("备份操作") {
                    Button {
                        Task {
                            do {
                                let artifact = try await viewModel.exportBackupData()
                                exportDocument = BackupFileDocument(
                                    data: artifact.data,
                                    suggestedFilename: artifact.suggestedFilename
                                )
                                isExporterPresented = true
                            } catch {
                                handleExportError(error, prefix: String(localized: "备份生成失败"))
                            }
                        }
                    } label: {
                        Label("导出备份到文件", systemImage: "square.and.arrow.up")
                    }
                    .disabled(viewModel.isSyncingBackup)

                    Button {
                        picker = .data
                    } label: {
                        Label("从备份文件恢复", systemImage: "square.and.arrow.down")
                    }
                    .disabled(viewModel.isSyncingBackup)
                }
                bookshelfBatchExportSection
            }

            Section {
                TextField("WebDAV 地址", text: $webDAVEndpoint)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .keyboardType(.URL)
                TextField("用户名", text: $webDAVUsername)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                SecureField("密码", text: $webDAVPassword)
                    .textContentType(.password)
                Toggle("自动同步到 WebDAV", isOn: $webDAVAutoSync)
                if webDAVAutoSync {
                    Stepper("同步间隔 \(webDAVAutoSyncIntervalHours) 小时", value: $webDAVAutoSyncIntervalHours, in: 1...168)
                }
                Picker("恢复冲突策略", selection: webDAVRestoreStrategyBinding) {
                    ForEach(BackupRestoreMergeStrategy.allCases) { strategy in
                        Text(strategy.title).tag(strategy)
                    }
                }

                Button {
                    Task {
                        do {
                            try await PremiumBackupAccess.requireExport(using: container.premiumGate)
                            WebDAVCredentialStore.save(password: webDAVPassword, for: webDAVEndpoint)
                            await viewModel.uploadBackupToWebDAV(configuration: webDAVConfiguration)
                        } catch { handleExportError(error, prefix: String(localized: "WebDAV 备份未执行")) }
                    }
                } label: {
                    Label("上传备份到 WebDAV", systemImage: "icloud.and.arrow.up")
                }
                .disabled(viewModel.isSyncingBackup || !webDAVConfigurationIsUsable)

                Button {
                    WebDAVCredentialStore.save(password: webDAVPassword, for: webDAVEndpoint)
                    Task {
                        await viewModel.refreshWebDAVBackups(configuration: webDAVConfiguration)
                    }
                } label: {
                    if viewModel.isRefreshingWebDAV {
                        HStack(spacing: AppSpacing.small) {
                            ProgressView()
                            Text("正在读取云端列表…")
                        }
                    } else {
                        Label("读取云端备份列表", systemImage: "list.bullet.rectangle")
                    }
                }
                .disabled(viewModel.isRefreshingWebDAV || !webDAVConfigurationIsUsable)
            } header: {
                Text("WebDAV")
            } footer: {
                Text("上传的是应用数据快照，不包含 EPUB、PDF、TXT 原件；原书文件请使用主备份选项或本地书库 ZIP 单独迁移。地址填写到目录即可，密码存入系统钥匙串，不进入备份文件；自动同步会注册 iOS 后台刷新任务。")
            }

            Section("云端备份") {
                if viewModel.webDAVRemoteFiles.isEmpty {
                    Label("尚未读取云端备份列表", systemImage: "tray")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.webDAVRemoteFiles) { file in
                        remoteFileRow(file)
                    }
                }
            }

            if let preview = viewModel.webDAVRestorePreview {
                Section("恢复预览") {
                    Text(preview.file.name)
                        .font(.subheadline.weight(.semibold))
                    Text(preview.conflictSummary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    infoRow(String(localized: "本地较新"), value: "\(preview.localNewerCount)")
                    infoRow(String(localized: "云端较新"), value: "\(preview.remoteNewerCount)")
                    infoRow(String(localized: "云端新增"), value: "\(preview.onlyRemoteCount)")
                    if preview.conflictDetails.isEmpty {
                        Text("没有需要人工判断的书架冲突。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        DisclosureGroup("逐条冲突 \(preview.conflictDetails.count)") {
                            ForEach(preview.conflictDetails.prefix(80)) { detail in
                                webDAVConflictRow(detail)
                            }
                            if preview.conflictDetails.count > 80 {
                                Text("仅显示前 80 条，其余会按当前恢复策略自动处理。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if !viewModel.webDAVRetryQueue.isEmpty {
                Section("失败重试") {
                    ForEach(viewModel.webDAVRetryQueue) { item in
                        HStack(alignment: .top, spacing: 10) {
                            VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                                Text(item.kind.title)
                                    .font(.subheadline.weight(.semibold))
                                if let file = item.file {
                                    Text(file.name)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Text(item.message)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Button("重试") {
                                Task {
                                    await viewModel.retryWebDAVOperation(item, configuration: webDAVConfiguration)
                                }
                            }
                            .buttonStyle(.borderless)
                            .disabled(viewModel.isSyncingBackup || viewModel.isRefreshingWebDAV || !webDAVConfigurationIsUsable)
                        }
                    }
                }
            }

            Section("同步状态") {
                if let lastBackupAt = viewModel.lastBackupAt {
                    infoRow(String(localized: "最近备份"), value: lastBackupAt.formatted(date: .abbreviated, time: .shortened))
                } else {
                    Label("尚未导出备份", systemImage: "icloud.slash")
                        .foregroundStyle(.secondary)
                }
                Text("恢复会合并书源与书架记录，并覆盖已备份的阅读设置、搜索历史与书签。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if !viewModel.webDAVSyncHistory.isEmpty {
                Section {
                    DisclosureGroup("同步历史 \(viewModel.webDAVSyncHistory.count)", isExpanded: $webDAVHistoryExpanded) {
                        ForEach(viewModel.webDAVSyncHistory) { entry in
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: entry.success ? "checkmark.circle" : "exclamationmark.triangle")
                                    .foregroundStyle(entry.success ? .green : .orange)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.operation.title)
                                    Text(entry.message)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                    Text(entry.date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private var bookshelfBatchExportSection: some View {
        Section {
            Picker("导出格式", selection: batchExportFormatBinding) {
                ForEach(ReaderExportFormat.allCases) { format in
                    Text(format.title).tag(format)
                }
            }
            DisclosureGroup(isExpanded: $exportSelectionExpanded) {
                HStack {
                    Button("全选") { viewModel.selectAllBookshelfExportItems() }
                    Spacer()
                    Button("清空") { viewModel.clearBookshelfExportSelection() }
                    if !viewModel.bookshelfBatchExportFailures.isEmpty {
                        Spacer()
                        Button("选择失败项") { viewModel.selectFailedBookshelfExportItems() }
                    }
                }
                .buttonStyle(.borderless)

                ForEach(viewModel.bookshelfExportItems) { item in
                    bookshelfExportSelectionRow(for: item)
                }
            } label: {
                Text("选择书籍：\(viewModel.selectedBookshelfExportIDs.count) / \(viewModel.bookshelfExportItems.count)")
            }

            if viewModel.bookshelfBatchExportProgress.total > 0 {
                VStack(alignment: .leading, spacing: AppSpacing.small) {
                    ProgressView(value: viewModel.bookshelfBatchExportProgress.fraction)
                    Text("正在导出 \(viewModel.bookshelfBatchExportProgress.current)/\(viewModel.bookshelfBatchExportProgress.total)：\(viewModel.bookshelfBatchExportProgress.title)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("取消批量导出") {
                        viewModel.cancelBookshelfBatchExport()
                    }
                    .disabled(viewModel.bookshelfBatchExportProgress.isCancelling)
                }
            }

            if !viewModel.bookshelfBatchExportFailures.isEmpty {
                DisclosureGroup("失败项 \(viewModel.bookshelfBatchExportFailures.count)") {
                    ForEach(viewModel.bookshelfBatchExportFailures) { failure in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(failure.title)
                            Text(failure.message)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            Button {
                Task {
                    do {
                        let artifact = try await viewModel.exportBookshelfArchiveData(format: batchExportFormat)
                        bookshelfArchiveDocument = BinaryFileDocument(
                            data: artifact.data,
                            suggestedFilename: artifact.suggestedFilename
                        )
                        isBookshelfArchiveExporterPresented = true
                    } catch is CancellationError {
                        viewModel.actionMessage = String(localized: "批量导出已取消。")
                    } catch {
                        handleExportError(error, prefix: String(localized: "书架整本导出失败"))
                    }
                }
            } label: {
                Label("批量导出书架整本 ZIP", systemImage: "archivebox")
            }
            .disabled(viewModel.isSyncingBackup || viewModel.selectedBookshelfExportIDs.isEmpty)
        } header: {
            Text("书架整本导出")
        } footer: {
            Text("可多选书架书籍，逐本刷新目录并导出整本 TXT 或 EPUB，最终打包为 ZIP。导出中可取消，失败项会保留用于重试。")
        }
    }

    private func handleExportError(_ error: Error, prefix: String) {
        if let required = error as? PremiumRequiredError { exportPaywallFeature = required.feature }
        else { viewModel.actionMessage = String(localized: "\(prefix)：\(error.localizedDescription)") }
    }

    private func cloudCategoryRow(_ category: BackupContentCategory, count: Int) -> some View {
        HStack(spacing: AppSpacing.compact) {
            Image(systemName: category == .sources ? "globe" : (category == .bookshelf ? "books.vertical" : "clock.arrow.circlepath"))
                .foregroundStyle(XiangseStyle.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(category.title)
                    .foregroundStyle(.primary)
                Text(category.countText(count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
    }

    private func batchExportSubtitle(for item: BookshelfBatchExportItem) -> String {
        [
            trimmedNonEmpty(item.author),
            trimmedNonEmpty(item.chapterTitle)
        ]
        .compactMap { $0 }
        .joined(separator: " · ")
    }

    private func bookshelfExportSelectionRow(for item: BookshelfBatchExportItem) -> some View {
        let isSelected = viewModel.selectedBookshelfExportIDs.contains(item.id)

        return Button {
            viewModel.setBookshelfExportSelection(bookID: item.id, selected: !isSelected)
        } label: {
            HStack(spacing: AppSpacing.compact) {
                AppSelectionCheckmark(isSelected: isSelected, style: .circle, size: 20)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(batchExportSubtitle(for: item))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppRowHighlightButtonStyle())
        .accessibilityValue(isSelected ? String(localized: "已选中") : String(localized: "未选中"))
        .accessibilityHint("双击切换是否导出这本书")
    }

    private func trimmedNonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private func infoRow(_ title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private var webDAVConfigurationIsUsable: Bool {
        webDAVConfiguration.isUsable
    }

    private var batchExportFormat: ReaderExportFormat {
        ReaderExportFormat(rawValue: batchExportFormatRaw) ?? .txt
    }

    private var batchExportFormatBinding: Binding<ReaderExportFormat> {
        Binding(
            get: { batchExportFormat },
            set: { batchExportFormatRaw = $0.rawValue }
        )
    }

    private var webDAVRestoreStrategy: BackupRestoreMergeStrategy {
        BackupRestoreMergeStrategy(rawValue: webDAVRestoreStrategyRaw) ?? .keepNewer
    }

    private var webDAVRestoreStrategyBinding: Binding<BackupRestoreMergeStrategy> {
        Binding(
            get: { webDAVRestoreStrategy },
            set: { webDAVRestoreStrategyRaw = $0.rawValue }
        )
    }

    private var webDAVConfiguration: WebDAVBackupConfiguration {
        WebDAVBackupConfiguration(
            endpoint: webDAVEndpoint,
            username: webDAVUsername,
            password: webDAVPassword
        )
    }

    private func remoteFileRow(_ file: WebDAVBackupRemoteFile) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.small) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "doc.badge.clock")
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 3) {
                    Text(file.name)
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 10) {
                        if let modifiedAt = file.modifiedAt {
                            Text(modifiedAt.formatted(date: .abbreviated, time: .shortened))
                        }
                        if let size = file.size {
                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
            }

            HStack {
                Button {
                    Task {
                        await viewModel.previewWebDAVBackup(file, configuration: webDAVConfiguration)
                    }
                } label: {
                    Label("预览冲突", systemImage: "doc.text.magnifyingglass")
                }
                .disabled(viewModel.isRefreshingWebDAV)

                Spacer()

                Button {
                    Task {
                        await viewModel.restoreWebDAVBackup(
                            file,
                            configuration: webDAVConfiguration,
                            strategy: webDAVRestoreStrategy
                        )
                    }
                } label: {
                    Label("按策略恢复", systemImage: "arrow.triangle.merge")
                }
                .disabled(viewModel.isSyncingBackup)

                Spacer()

                Button(role: .destructive) {
                    Task {
                        await viewModel.deleteWebDAVBackup(file, configuration: webDAVConfiguration)
                    }
                } label: {
                    Label("删除远端", systemImage: "trash")
                }
                .disabled(viewModel.isSyncingBackup)
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, AppSpacing.xSmall)
    }

    private func webDAVConflictRow(_ detail: WebDAVRestoreConflictDetail) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
            HStack {
                Text(detail.title.isEmpty ? detail.id : detail.title)
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(detail.recordKind.title)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                Text(detail.kind.title)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
            }
            if !detail.author.isEmpty {
                Text(detail.author)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("云端：\(detail.remoteUpdatedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption2)
                .foregroundStyle(.secondary)
            if let localUpdatedAt = detail.localUpdatedAt {
                Text("本地：\(localUpdatedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                Text("本地：不存在")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Picker(
                "恢复决策",
                selection: Binding(
                    get: { viewModel.webDAVRestoreDecisions[detail.id] ?? .useGlobal },
                    set: { viewModel.setWebDAVRestoreDecision(recordKey: detail.id, decision: $0) }
                )
            ) {
                ForEach(WebDAVRestoreRecordDecision.allCases) { decision in
                    Text(decision.title).tag(decision)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(.vertical, AppSpacing.xSmall)
    }

}

private struct CloudBackupCategoryPage: View {
    @ObservedObject var viewModel: MeViewModel
    let category: BackupContentCategory
    let count: Int
    @State private var document: BackupFileDocument?
    @State private var isExporterPresented = false
    @State private var isImporterPresented = false
    @State private var exportPaywallFeature: PremiumFeature?

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("本地记录")
                    Spacer()
                    Text(category.countText(count))
                        .foregroundStyle(.secondary)
                }
                Text(categoryDescription)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section {
                Button {
                    Task {
                        do {
                            let artifact = try await viewModel.exportBackupData(category: category)
                            document = BackupFileDocument(data: artifact.data, suggestedFilename: artifact.suggestedFilename)
                            isExporterPresented = true
                        } catch {
                            if let required = error as? PremiumRequiredError { exportPaywallFeature = required.feature }
                            else { viewModel.actionMessage = String(localized: "\(category.title)导出失败：\(error.localizedDescription)") }
                        }
                    }
                } label: {
                    Label("导出\(category.title)", systemImage: "square.and.arrow.up")
                }
                .disabled(viewModel.isSyncingBackup)

                Button {
                    isImporterPresented = true
                } label: {
                    Label("恢复\(category.title)", systemImage: "square.and.arrow.down")
                }
                .disabled(viewModel.isSyncingBackup)
            } header: {
                Text("分类备份")
            } footer: {
                Text("导出的 .mtskbackup 文件只包含本分类数据。选择保存位置时可选 iCloud Drive；恢复会合并本分类记录，不修改其他分类。")
            }
        }
        .appReadableListWidth()
        .inkScrollBackground()
        .navigationTitle(category.title)
        .premiumPaywallSheet(feature: $exportPaywallFeature)
        .fileExporter(
            isPresented: $isExporterPresented,
            document: document,
            contentType: BackupFileDocument.backupType,
            defaultFilename: document?.suggestedFilename ?? "mtsk-\(category.fileNameComponent).mtskbackup"
        ) { result in
            switch result {
            case .success:
                viewModel.markBackupExported()
            case .failure(let error):
                viewModel.actionMessage = String(localized: "\(category.title)导出失败：\(error.localizedDescription)")
            }
            document = nil
        }
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: [.json, BackupFileDocument.backupType],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    do {
                        let data = try await BackupFileDocument.read(from: url)
                        await viewModel.restoreBackup(from: data, expectedCategory: category)
                    } catch {
                        viewModel.actionMessage = String(localized: "读取\(category.title)备份失败：\(error.localizedDescription)")
                    }
                }
            case .failure(let error):
                viewModel.actionMessage = String(localized: "打开\(category.title)备份失败：\(error.localizedDescription)")
            }
        }
        .overlay {
            if viewModel.isSyncingBackup {
                ProgressView("处理中…")
                    .padding(AppSpacing.standard)
                    .appBlurBackground(in: RoundedRectangle(cornerRadius: 14))
            }
        }
    }

    private var categoryDescription: String {
        switch category {
        case .sources:
            return String(localized: "单独管理导入的书源站点。恢复后按更新时间合并站点。")
        case .bookshelf:
            return String(localized: "单独管理书架条目和当前阅读进度。恢复后按更新时间合并。")
        case .readingHistory:
            return String(localized: "单独管理不在书架中的阅读足迹，并一并备份搜索历史。")
        }
    }

}

private struct BackupFileDocument: FileDocument {
    static func read(from url: URL) async throws -> Data {
        try await Task.detached(priority: .userInitiated) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            return try CoordinatedBackupAccess().coordinate(url) { source in
                try ICloudBackupPackage.readBounded(source, maximumBytes: ICloudBackupPackage.maximumDataBytes)
            }
        }.value
    }

    static let backupType = UTType(filenameExtension: "mtskbackup") ?? .json
    static var readableContentTypes: [UTType] { [.json, backupType] }

    let data: Data
    let suggestedFilename: String

    init(data: Data, suggestedFilename: String) {
        self.data = data
        self.suggestedFilename = suggestedFilename
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw ReaderError.storageFailure(String(localized: "备份文件为空。"))
        }
        self.data = data
        self.suggestedFilename = configuration.file.filename ?? "mtsk-backup.json"
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct BinaryFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }

    let data: Data
    let suggestedFilename: String

    init(
        data: Data,
        suggestedFilename: String
    ) {
        self.data = data
        self.suggestedFilename = suggestedFilename
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
        suggestedFilename = configuration.file.filename ?? "export.bin"
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private let redJianDisclaimerText = """
红笺墨语提醒您：在使用红笺墨语前，请您务必仔细阅读并充分理解本声明内容。您可以选择不使用红笺墨语，但如果您使用红笺墨语，您的使用行为表示您知悉、理解并同意接受本声明的全部内容。

红笺墨语是一款可编程的网络浏览器（Web Browser），可通过编程浏览网络内容，包括但不限于文字、图片、音频和视频等。红笺墨语本身不提供任何数字内容，也不会对网络内容自动转码阅读，亦不会在服务器端保存任何数据。

您可以通过本地导入或通过访问网络的方式来使用红笺墨语。红笺墨语对其概不负责，亦不承担任何法律责任。任何通过使用红笺墨语而链接到第三方网页将视为附件或提供，您可能从这些网页中获取相关信息或服务，红笺墨语对其合法性概不负责，亦不承担任何责任。
"""

struct AboutPage: View {
    @Environment(\.openURL) private var openURL
    @State private var isDisclaimerPresented = false

    private var appShortVersionText: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
        return "v\(short)"
    }

    /// 版本号后面带括号标出 build，方便区分同版本的不同构建。
    private var appVersionText: String {
        guard let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String, !build.isEmpty else {
            return appShortVersionText
        }
        return "\(appShortVersionText) (\(build))"
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: AppSpacing.compact) {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(XiangseStyle.accent)
                        .frame(width: 60, height: 60)
                        .overlay {
                            Image(systemName: "books.vertical.fill")
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(.white)
                        }
                    Text(appVersionText)
                        .appFont(size: 18)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("about.version")
                    if let revision = Bundle.main.infoDictionary?["MTSKBuildRevision"] as? String,
                       !revision.isEmpty, !revision.hasPrefix("$(") {
                        Text(verbatim: String(revision.prefix(12)))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("about.revision")
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, AppSpacing.large)
            }

            Section {
                actionRow("隐私政策") { openURL(AppAnnouncements.privacyPolicyURL) }
                    .accessibilityIdentifier("about.privacy")
                actionRow("用户协议") { openURL(AppAnnouncements.termsOfServiceURL) }
                    .accessibilityIdentifier("about.terms")
                actionRow("免责申明") { isDisclaimerPresented = true }
                    .accessibilityIdentifier("about.disclaimer")
            }
        }
        .accessibilityIdentifier("about.list")
        .appReadableListWidth()
        .listStyle(.insetGrouped)
        .inkScrollBackground()
        .navigationTitle("关于我们")
        .sheet(isPresented: $isDisclaimerPresented) {
            DisclaimerSheet()
        }
        .pageLifecycleLog("AboutPage")
    }

    private func actionRow(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppRowHighlightButtonStyle())
    }
}

/// 原生 sheet 展示的免责声明页面
private struct DisclaimerSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CompatibleNavigationRoot {
            ScrollView {
                Text(redJianDisclaimerText)
                    .appFont(size: 15)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .lineSpacing(6)
                    .frame(maxWidth: 560, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.vertical, AppSpacing.large)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
            .inkScrollBackground()
            .navigationTitle("免责申明")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("知晓并同意") { dismiss() }
                        .accessibilityIdentifier("about.disclaimer.done")
                        .buttonStyle(AppPressableButtonStyle())
                        .appFont(size: 16, weight: .medium)
                        .foregroundStyle(XiangseStyle.readerAccent)
                }
            }
        }
    }
}

/// 切换内置或导入主题后刷新首页，保留当前设置页的导航。
private struct AppearanceSettingsSection: View {
    @Environment(\.readerSystemColorScheme) private var readerSystemColorScheme
    @ObservedObject var store: AppSkinStore
    let premiumGate: PremiumGate
    @State private var isSwitching = false
    @State private var switchTask: Task<Void, Never>?
    @State private var pendingThemeID: String?
    @State private var showsConfirmation = false
    @State private var applyError: String?
    @State private var paywallFeature: PremiumFeature?
    /// 被付费拦下的主题：在付费页解锁后直接切过去。
    @State private var blockedThemeID: String?

    private struct Option: Identifiable {
        let id: String
        let title: String
    }

    private var options: [Option] {
        AppTheme.builtins.map { Option(id: $0.id, title: $0.requiredFeature == nil ? $0.title : "\($0.title)（Pro）") }
            + store.installed.filter(\.isUsable).map { Option(id: $0.id, title: $0.title) }
    }

    private var currentTitle: String { store.theme.title }

    private var brokenThemes: [ThemeLibrary.Entry] { store.installed.filter { !$0.isUsable } }

    private func switchTheme(to themeID: String) {
        guard !isSwitching else { return }
        isSwitching = true
        switchTask = Task {
            defer { isSwitching = false }
            do {
                try await store.applyResolved(themeID: themeID, systemScheme: readerSystemColorScheme)
            } catch is CancellationError {
                return
            } catch {
                if let feature = error.premiumRequiredFeature {
                    blockedThemeID = themeID
                    paywallFeature = feature
                } else {
                    applyError = error.localizedDescription
                }
            }
        }
    }

    var body: some View {
        Section {
            Picker("界面风格", selection: Binding(
                get: { store.theme.id },
                set: { selection in
                    guard selection != store.theme.id else { return }
                    pendingThemeID = selection
                    showsConfirmation = true
                }
            )) {
                ForEach(options) { option in
                    Text(option.title).tag(option.id)
                }
            }
            .pickerStyle(.menu)
            .disabled(isSwitching)
            .onDisappear { switchTask?.cancel() }
            .accessibilityIdentifier("app.skin.picker")
            .accessibilityValue(currentTitle)
            .premiumPaywallSheet(feature: $paywallFeature) { _ in
                guard let themeID = blockedThemeID else { return }
                blockedThemeID = nil
                switchTheme(to: themeID)
            }
            .alert("切换界面风格？", isPresented: $showsConfirmation) {
                Button("取消", role: .cancel) { pendingThemeID = nil }
                Button("切换") {
                    guard let selection = pendingThemeID else { return }
                    pendingThemeID = nil
                    switchTheme(to: selection)
                }
            } message: {
                Text("切换后界面会重新加载")
            }
            .alert("主题无法使用", isPresented: Binding(
                get: { applyError != nil },
                set: { if !$0 { applyError = nil } }
            )) {
                Button("好", role: .cancel) { applyError = nil }
            } message: {
                Text(applyError ?? "")
            }

            if isSwitching { ProgressView("正在确认购买权益…") }

            NavigationLink {
                ThemeManagerView(store: store)
            } label: {
                HStack(spacing: 12) {
                    Text("管理与导入主题")
                    Spacer(minLength: 8)
                    if store.isReadingImport {
                        ProgressView()
                    } else if !store.installed.isEmpty {
                        Text("已导入 \(store.installed.count) 个").foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityIdentifier("app.theme.installed")

            #if !SELF_SIGNED_FULL_ACCESS
            NavigationLink {
                AppIconSettingsView(gate: premiumGate)
            } label: {
                HStack {
                    Text("应用图标")
                    PremiumFeatureBadge()
                }
            }
            .accessibilityIdentifier("settings.appIcons")
            #endif
        } header: {
            Text("外观")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("切换后界面会重新加载。")
                if let reason = store.fallbackReason {
                    (Text(Image(systemName: "exclamationmark.triangle.fill")) + Text(" " + reason))
                        .foregroundStyle(.orange)
                }
                if !brokenThemes.isEmpty {
                    Text("有 \(brokenThemes.count) 个导入的主题无法使用，可在「管理与导入主题」里查看原因或删除。")
                }
            }
        }
        .task { await store.reloadInstalledInBackground() }
    }
}

private extension BackupContentCategory {
    func countText(_ count: Int) -> String {
        switch self {
        case .sources: String(localized: "\(count) 个站点")
        case .bookshelf: String(localized: "\(count) 本")
        case .readingHistory: String(localized: "\(count) 条")
        }
    }
}
