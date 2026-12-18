//
//  ReaderToolbarCoordinator.swift
//  mtsk
//
//  阅读页工具栏状态协调器 - 从 ReaderView 拆分出来减少状态管理复杂度
//

import SwiftUI
import Combine

/// 阅读页工具栏状态管理
@MainActor
final class ReaderToolbarCoordinator: ObservableObject {
    // MARK: - Sheet States (从 ReaderView 迁移过来的 @State)
    
    @Published var showsAppearanceManager = false
    @Published var showsContentFilter = false
    @Published var showsUnifiedSettings = false  // 新增：统一设置Sheet
    @Published var showsBookFanjianDialog = false
    @Published var showsDictionaryRules = false
    
    // MARK: - TTS States
    
    @Published var isShowingTTSConfigSheet = false
    @Published var readAloudPositionChoice: ReadAloudPositionChoice?
    @Published var listeningRequest: SpeechListeningRequest?
    @Published var pendingCloudConsent: TTSProviderProfile?
    @Published var afterCloudConsent: (() -> Void)?
    @Published var cloudConsentApproved = false
    
    // MARK: - Export States
    
    @Published var exportMode: ReaderExportMode?
    @Published var exportTask: Task<Void, Never>?
    @Published var exportProgress: Double = 0
    
    enum ReaderExportMode {
        case currentChapter
        case fullBook
        case partialBook
    }
    
    // MARK: - Active Panel
    
    @Published var activeSettingsTab: ReaderSettingsTab?
    
    enum ReaderSettingsTab {
        case appearance   // 外观
        case filter       // 内容过滤
        case speech       // 语音
        case advanced     // 高级
    }
    
    // MARK: - Convenience Computed Properties
    
    var hasActiveSheet: Bool {
        showsAppearanceManager ||
        showsContentFilter ||
        showsUnifiedSettings ||
        showsBookFanjianDialog ||
        showsDictionaryRules ||
        isShowingTTSConfigSheet ||
        readAloudPositionChoice != nil ||
        listeningRequest != nil ||
        exportMode != nil
    }
    
    // MARK: - Actions
    
    func openUnifiedSettings(tab: ReaderSettingsTab) {
        activeSettingsTab = tab
        showsUnifiedSettings = true
    }
    
    func closeAllSheets() {
        showsAppearanceManager = false
        showsContentFilter = false
        showsUnifiedSettings = false
        showsBookFanjianDialog = false
        showsDictionaryRules = false
        isShowingTTSConfigSheet = false
        readAloudPositionChoice = nil
        listeningRequest = nil
        exportMode = nil
        activeSettingsTab = nil
    }
    
    func startExport(mode: ReaderExportMode) {
        exportMode = mode
        exportProgress = 0
        
        exportTask?.cancel()
        exportTask = Task {
            await performExport(mode: mode)
        }
    }
    
    func cancelExport() {
        exportTask?.cancel()
        exportMode = nil
        exportProgress = 0
    }
    
    private func performExport(mode: ReaderExportMode) async {
        // TODO: 实际导出逻辑
        for progress in stride(from: 0.0, through: 1.0, by: 0.1) {
            guard !Task.isCancelled else { return }
            exportProgress = progress
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        exportMode = nil
    }
}

/// 统一设置Sheet（整合外观、过滤、TTS）
struct ReaderUnifiedSettingsSheet: View {
    @ObservedObject var coordinator: ReaderToolbarCoordinator
    var bookPreferences: ReaderPreferencesStore? = nil
    @AppStorage("tr_fontName") private var fontName = ""
    @AppStorage("reader.theme.index") private var themeIndex = 0
    @Environment(\.dismiss) private var dismiss
    
    var body: some View {
        CompatibleNavigationRoot {
            TabView(selection: $coordinator.activeSettingsTab) {
                // 外观设置
                ReaderAppearanceManager(
                    fontName: $fontName,
                    themeIndex: $themeIndex,
                    bookPreferences: bookPreferences
                )
                    .tabItem {
                        Label("外观", systemImage: "textformat.size")
                    }
                    .tag(Optional(ReaderToolbarCoordinator.ReaderSettingsTab.appearance))
                
                // 内容过滤
                ReaderContentFilterView()
                    .tabItem {
                        Label("过滤", systemImage: "line.3.horizontal.decrease.circle")
                    }
                    .tag(Optional(ReaderToolbarCoordinator.ReaderSettingsTab.filter))
                
                // 语音设置
                TTSConfigSettingsView()
                    .tabItem {
                        Label("语音", systemImage: "waveform")
                    }
                    .tag(Optional(ReaderToolbarCoordinator.ReaderSettingsTab.speech))
                
                // 高级选项
                ReaderAdvancedSettingsView()
                    .tabItem {
                        Label("高级", systemImage: "gearshape.2")
                    }
                    .tag(Optional(ReaderToolbarCoordinator.ReaderSettingsTab.advanced))
            }
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                        coordinator.closeAllSheets()
                    }
                }
            }
        }
    }
}

/// 高级设置视图（占位）
struct ReaderAdvancedSettingsView: View {
    @AppStorage("tr_useLongPress") private var longPressSelectText = true
    @AppStorage("autoRead") private var autoRead = false
    
    var body: some View {
        Form {
            Section("选择文字") {
                Toggle("长按选择文字", isOn: $longPressSelectText)
            }
            
            Section {
                Toggle("启动后继续上次阅读", isOn: $autoRead)
            } header: {
                Text("自动阅读")
            } footer: {
                Text("默认关闭。开启后，App 启动时自动打开上次阅读的书并从保存的进度继续。")
            }
            
            Section("词典") {
                NavigationLink("词典规则管理") {
                    ReaderDictionaryRulesView()
                }
            }
        }
    }
}
