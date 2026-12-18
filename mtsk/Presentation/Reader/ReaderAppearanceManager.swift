import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let readerTheme = UTType(importedAs: "xsreader.config.xms", conformingTo: .data)
}

/// The system photo picker supports iOS 15 without requesting access to the whole library.
private struct ReaderBackgroundPhotoPicker: UIViewControllerRepresentable {
    let onSelection: @MainActor (Result<Data, Error>?) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var configuration = PHPickerConfiguration()
        configuration.filter = .images
        configuration.selectionLimit = 1
        configuration.preferredAssetRepresentationMode = .current
        let picker = PHPickerViewController(configuration: configuration)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onSelection: onSelection) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let onSelection: @MainActor (Result<Data, Error>?) -> Void

        init(onSelection: @escaping @MainActor (Result<Data, Error>?) -> Void) {
            self.onSelection = onSelection
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            guard let provider = results.first?.itemProvider else {
                Task { @MainActor in onSelection(nil) }
                return
            }
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                // The provider's temporary file is valid only inside this callback.
                let result = Result<Data, Error> {
                    if let error { throw error }
                    guard let url else { throw ReaderAppearanceError.invalid("无法读取照片。") }
                    return try ReaderAppearanceLibrary.readFile(url)
                }
                Task { @MainActor in self.onSelection(result) }
            }
        }
    }
}

/// SwiftUI honors only one file importer per view on iOS 15/16, so every import goes through one target.
private enum ReaderAppearanceImportTarget {
    case font, image, theme

    var contentTypes: [UTType] {
        switch self {
        case .font:
            // 第三方来源（微信/QQ/网盘等）给的字体常带不到标准字体类型，只列字体类型时会整个变灰、选不了。
            // 所以同时放开 .data，由导入时按扩展名与文件头校验。
            let types = [UTType("public.truetype-font"), UTType("public.truetype-collection-font"),
                         UTType("public.opentype-font"), UTType.font,
                         UTType(filenameExtension: "ttf"), UTType(filenameExtension: "otf"),
                         UTType(filenameExtension: "ttc")].compactMap { $0 }
            return types + [.data]
        case .image: return [.image]
        case .theme: return [.readerTheme]
        }
    }
}

private struct ReaderThemeDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.readerTheme] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct ReaderAppearanceManager: View {
    @Binding var fontName: String
    @Binding var themeIndex: Int
    var bookPreferences: ReaderPreferencesStore? = nil
    @ObservedObject private var library = ReaderAppearanceLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var tab = 0
    @State private var importTarget: ReaderAppearanceImportTarget = .font
    @State private var importing = false
    @State private var importingPhoto = false
    @State private var pickedPhoto: Result<Data, Error>?
    @State private var busy = false
    @State private var premiumActionTask: Task<Void, Never>?
    @State private var message: String?
    @State private var exportDocument: ReaderThemeDocument?
    @State private var exportName = "阅读主题"
    @State private var exporting = false
    @State private var paywallFeature: PremiumFeature?
    @State private var bookAppearanceDraft: ReaderBookAppearanceDraft?
    @State private var showsWiFiFontTransfer = false
    @State private var showsReadingConfigTransfer = false
    @AppStorage("reader.dayNight.mode") private var dayNightModeRaw = ""

    var body: some View {
        CompatibleNavigationRoot {
            VStack(spacing: 0) {
                AppChromeBar(
                    title: "字体与背景",
                    leading: { Color.clear.frame(width: AppControlMetrics.minimumTouchTarget, height: AppControlMetrics.minimumTouchTarget) },
                    trailing: {
                        Button("完成") { dismiss() }
                            .buttonStyle(AppPressableButtonStyle())
                            .appChromeFont(size: 16, weight: .medium)
                            .foregroundStyle(XiangseStyle.accent)
                            .frame(minWidth: 44, minHeight: AppControlMetrics.minimumTouchTarget)
                            .accessibilityIdentifier("reader.appearance.done")
                    }
                )
                List {
                    Picker("管理", selection: $tab) {
                        Text("字体").tag(0)
                        Text("背景与主题").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .listRowSeparator(.hidden)
                    if let warning = library.loadError { Text(warning).foregroundStyle(.red) }
                    if !library.resourceWarnings.isEmpty {
                        Text(library.resourceWarnings.joined(separator: "\n")).foregroundStyle(.secondary)
                    }
                    if !fontName.isEmpty, UIFont(name: fontName, size: 20) == nil {
                        Text("原字体当前不可用，正文使用系统字体。可切换字体或重新导入。").foregroundStyle(.secondary)
                    }
                    if busy { ProgressView("正在处理…") }
                    if tab == 0 { fontSections } else { themeSections }
                }
                .listStyle(.plain)
                .tint(XiangseStyle.accent)
                .disabled(busy)
            }
            .background(Color(.systemBackground).ignoresSafeArea())
            .hidesNavigationBarCompat(isNavigationRoot: true)
            // The exporter lives on a different view than the importer so neither shadows the other.
            .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .readerTheme, defaultFilename: exportName) { result in
                if case .failure(let error) = result { message = error.localizedDescription }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: importTarget.contentTypes) { result in
            let target = importTarget
            receiveFile(result) { url in
                switch target {
                case .font:
                    let font = try await library.importFont(url)
                    fontName = font.postScriptName
                case .theme:
                    let theme = try await library.importTheme(url)
                    themeIndex = theme.storageIndex
                case .image:
                    let data = try await Task.detached { try ReaderAppearanceLibrary.readFile(url) }.value
                    try await importBackground(data, title: url.deletingPathExtension().lastPathComponent)
                }
            }
        }
        .sheet(isPresented: $importingPhoto, onDismiss: preparePickedPhoto) {
            ReaderBackgroundPhotoPicker { result in
                pickedPhoto = result
                importingPhoto = false
            }
        }
        .sheet(item: $bookAppearanceDraft) { draft in
            if let bookPreferences {
                ReaderBookAppearanceEditor(draft: draft, preferences: bookPreferences, appearance: library)
            }
        }
        .sheet(isPresented: $showsWiFiFontTransfer) {
            LocalWiFiTransferSheet(
                initialTab: .font,
                onImportedFont: { importedName in
                    fontName = importedName
                }
            )
        }
        .sheet(isPresented: $showsReadingConfigTransfer) {
            ReaderReadingConfigTransferView(appearance: library)
        }
        .alert("字体与背景", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button("确定", role: .cancel) { message = nil }
        } message: { Text(message ?? "") }
        .premiumPaywallSheet(feature: $paywallFeature)
        .onDisappear { premiumActionTask?.cancel() }
    }

    private func performAppearanceAction(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        premiumActionTask = Task {
            defer { busy = false }
            do {
                try Task.checkCancellation()
                try await action()
            } catch is CancellationError {
            } catch let required as PremiumRequiredError {
                paywallFeature = required.feature
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func beginImport(_ target: ReaderAppearanceImportTarget) {
        guard !importing, !importingPhoto else { return }
        performAppearanceAction {
            switch target {
            case .font: try await PremiumGate.current?.requireResolved(.customFonts)
            case .image: try await library.requireWallpaperAccess()
            case .theme: break
            }
            importTarget = target
            importing = true
        }
    }

    private func beginPhotoImport() {
        guard !importingPhoto, !importing else { return }
        performAppearanceAction {
            try await library.requireWallpaperAccess()
            importingPhoto = true
        }
    }

    private func preparePickedPhoto() {
        guard let result = pickedPhoto else { return }
        pickedPhoto = nil
        performAppearanceAction { try await importBackground(result.get()) }
    }

    private func importBackground(_ data: Data, title: String = "") async throws {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let theme = try await library.addTheme(
            title: name.isEmpty ? String(localized: "导入的背景") : String(name.prefix(40)),
            imageData: data
        )
        themeIndex = theme.storageIndex
    }

    private func appearanceActionLabel(_ title: String, systemImage: String) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(systemName: systemImage).foregroundStyle(XiangseStyle.accent)
        }
    }

    private func sectionHeading(_ text: String) -> some View {
        Text(text)
            .appChromeFont(size: 13, weight: .medium)
            .foregroundStyle(.secondary)
            .textCase(nil)
    }

    private func sectionFootnote(_ text: String) -> some View {
        Text(text)
            .appChromeFont(size: 12)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var availableFontOptions: [ReaderFontOption] {
        library.allFontOptions.filter(\.isAvailable)
    }

    private var unavailableFontOptions: [ReaderFontOption] {
        library.allFontOptions.filter { !$0.isAvailable }
    }

    @ViewBuilder
    private func fontRow(_ option: ReaderFontOption, available: Bool) -> some View {
        Button {
            let isImported = library.fonts.contains { $0.postScriptName == option.fontName }
            guard option.fontName != fontName else { return }
            performAppearanceAction {
                if isImported { try await PremiumGate.current?.requireResolved(.customFonts) }
                fontName = option.fontName
            }
        } label: {
            HStack {
                Text(option.title)
                    .font(option.fontName.isEmpty ? .body : .custom(option.fontName, size: 17))
                Spacer()
                if fontName == option.fontName {
                    Image(systemName: "checkmark").foregroundStyle(XiangseStyle.accent)
                }
            }
        }
        .disabled(!available)
        .accessibilityIdentifier("reader.appearance.font.\(option.fontName)")
        .accessibilityValue(fontName == option.fontName ? "已选择" : "未选择")
        .swipeActions {
            if let font = library.fonts.first(where: { $0.postScriptName == option.fontName }) {
                Button("删除", role: .destructive) {
                    do { try library.deleteFont(font, selectedName: fontName) }
                    catch { message = error.localizedDescription }
                }
            }
        }
    }

    private var fontSections: some View {
        Group {
            Section {
                Button { beginImport(.font) } label: {
                    HStack {
                        appearanceActionLabel("从文件导入字体", systemImage: "square.and.arrow.down")
                        Spacer()
                        if PremiumGate.current?.isEnforced == true { PremiumFeatureBadge() }
                    }
                }
                    .accessibilityIdentifier("reader.appearance.importFont")
                Button {
                    performAppearanceAction {
                        try await PremiumGate.current?.requireResolved(.customFonts)
                        showsWiFiFontTransfer = true
                    }
                } label: {
                    HStack {
                        appearanceActionLabel("WiFi 传字体", systemImage: "wifi")
                        Spacer()
                        if PremiumGate.current?.isEnforced == true { PremiumFeatureBadge() }
                    }
                }
                    .accessibilityIdentifier("reader.appearance.wifiImportFont")
            } footer: { sectionFootnote("支持 TTF、OTF、TTC。导入成功后立即用于正文，重启后保留。") }
            Section {
                ForEach(availableFontOptions) { option in
                    fontRow(option, available: true)
                }
            } header: { sectionHeading("可选字体") }
            if !unavailableFontOptions.isEmpty {
                Section {
                    ForEach(unavailableFontOptions) { option in
                        fontRow(option, available: false)
                    }
                } header: {
                    sectionHeading("需重新导入")
                } footer: {
                    sectionFootnote("这些已导入的字体当前无法加载，可以删除记录后重新导入。")
                }
            }
        }
    }

    private var themeSections: some View {
        Group {
            Section {
                Picker("全局昼夜模式", selection: globalDayNightBinding) {
                    ForEach(ReaderDayNightMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("reader.appearance.dayNightMode")
            } header: {
                sectionHeading("全局阅读方案")
            } footer: {
                sectionFootnote("白天/夜间会同步应用到正文、目录和阅读面板；本书设置了独立方案时以单书为准。")
            }
            if let bookPreferences, bookPreferences.isBookAppearanceAvailable {
                Section {
                    Button {
                        performAppearanceAction {
                            bookAppearanceDraft = try await bookPreferences.editBookAppearance(using: library)
                        }
                    } label: {
                        HStack {
                            appearanceActionLabel("本书阅读方案", systemImage: "circle.lefthalf.filled")
                            Spacer()
                            if PremiumGate.current?.isEnforced == true { PremiumFeatureBadge() }
                        }
                    }
                    .accessibilityIdentifier("reader.bookAppearance.open")
                }
            }
            Section {
                Button(action: beginPhotoImport) {
                    wallpaperImportLabel("从相册导入背景", systemImage: "photo")
                }
                .accessibilityIdentifier("reader.appearance.importPhoto")
                Button { beginImport(.image) } label: {
                    wallpaperImportLabel("从文件导入背景", systemImage: "folder")
                }
                .accessibilityIdentifier("reader.appearance.importBackground")
                Button { beginImport(.theme) } label: {
                    appearanceActionLabel("导入 XMS 主题", systemImage: "square.and.arrow.down")
                }
                .accessibilityIdentifier("reader.appearance.importTheme")
            } footer: {
                if PremiumGate.current?.isEnforced == true {
                    sectionFootnote("含图片的 XMS 主题需要 Pro。")
                }
            }
            Section {
                ForEach(library.themeOptions) { option in
                    Button {
                        performAppearanceAction {
                            try await library.requireThemeSelection(option)
                            themeIndex = option.storageIndex
                        }
                    } label: {
                        HStack {
                            ReaderThemeTextureView(theme: option, isThumbnail: true)
                                .background(option.fallbackBackgroundColor)
                                .frame(width: 44, height: 44).clipShape(RoundedRectangle(cornerRadius: 6))
                            Text(option.title)
                            Spacer()
                            ReaderWallpaperBadge(isRequired: option.requiresProWallpaper)
                            if themeIndex == option.storageIndex { Image(systemName: "checkmark").foregroundStyle(XiangseStyle.accent) }
                        }
                    }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("reader.appearance.theme.\(option.storageIndex)")
                    .accessibilityValue(themeIndex == option.storageIndex ? "已选择" : "未选择")
                    .contextMenu {
                        if let theme = library.themes.first(where: { $0.storageIndex == option.storageIndex }) {
                            Button("导出 XMS 主题") {
                                do {
                                    exportDocument = ReaderThemeDocument(data: try library.exportTheme(theme))
                                    exportName = theme.title
                                    exporting = true
                                } catch { message = error.localizedDescription }
                            }
                            Button("删除", role: .destructive) {
                                do { try library.deleteTheme(theme, selectedIndex: themeIndex) }
                                catch { message = error.localizedDescription }
                            }
                        }
                    }
                }
            } header: { sectionHeading("阅读主题") }
            Section {
                Button {
                    showsReadingConfigTransfer = true
                } label: {
                    appearanceActionLabel("导出 / 导入阅读配置", systemImage: "square.and.arrow.up.on.square")
                }
                .accessibilityIdentifier("reader.appearance.readingConfig")
            } footer: {
                sectionFootnote("用 JSON 迁移全局阅读设置、单书方案、选字工具栏和自定义主题。")
            }
        }
    }

    private var globalDayNightBinding: Binding<ReaderDayNightMode> {
        Binding(
            get: {
                if let mode = ReaderDayNightMode(rawValue: dayNightModeRaw) { return mode }
                let legacyAutoDark = UserDefaults.standard.object(forKey: "tr_autoDarkModel") as? Bool ?? false
                if legacyAutoDark { return .system }
                return ReaderThemeOption.option(forStorageIndex: themeIndex).isDark ? .night : .day
            },
            set: { mode in
                dayNightModeRaw = mode.rawValue
                UserDefaults.standard.set(mode == .system, forKey: "tr_autoDarkModel")
            }
        )
    }

    private func wallpaperImportLabel(_ title: String, systemImage: String) -> some View {
        HStack {
            appearanceActionLabel(title, systemImage: systemImage)
            Spacer()
            ReaderWallpaperBadge()
        }
    }

    private func receiveFile(_ result: Result<URL, Error>, action: @escaping @MainActor (URL) async throws -> Void) {
        switch result {
        case .success(let url):
            performAppearanceAction { try await action(url) }
        case .failure(let error): message = error.localizedDescription
        }
    }
}
