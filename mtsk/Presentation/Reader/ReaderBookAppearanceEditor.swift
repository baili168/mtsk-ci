import SwiftUI

struct ReaderBookAppearanceEditor: View {
    @ObservedObject var appearance: ReaderAppearanceLibrary
    let preferences: ReaderPreferencesStore

    @Environment(\.dismiss) private var dismiss
    @State private var draft: ReaderBookAppearanceDraft
    @State private var previewIsDark: Bool
    @State private var saveTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var paywallFeature: PremiumFeature?

    init(draft: ReaderBookAppearanceDraft, preferences: ReaderPreferencesStore, appearance: ReaderAppearanceLibrary) {
        self.preferences = preferences
        self.appearance = appearance
        _draft = State(initialValue: draft)
        _previewIsDark = State(initialValue: draft.profile.mode.isDark(systemIsDark: draft.systemIsDark))
    }

    var body: some View {
        CompatibleNavigationRoot {
            VStack(spacing: 0) {
                AppChromeBar(title: "本书阅读方案", leading: {
                    Button("取消") { dismiss() }
                        .frame(minHeight: AppControlMetrics.minimumTouchTarget)
                }, trailing: {
                    Button("保存", action: save)
                        .frame(minHeight: AppControlMetrics.minimumTouchTarget)
                        .disabled(saveTask != nil)
                        .accessibilityIdentifier("reader.bookAppearance.save")
                })
                Form {
                    Section {
                        Toggle("启用本书方案", isOn: $draft.profile.enabled)
                            .accessibilityIdentifier("reader.bookAppearance.enabled")
                        if draft.profile.enabled {
                            Picker("阅读时", selection: $draft.profile.mode) {
                                ForEach(ReaderBookAppearanceProfile.Mode.allCases, id: \.self) { mode in
                                    Text(mode.title).tag(mode)
                                }
                            }
                            .pickerStyle(.menu)
                            .accessibilityIdentifier("reader.bookAppearance.mode")
                        }
                    }
                    if draft.profile.enabled {
                        Section {
                            Picker("预览", selection: $previewIsDark) {
                                Text("白天").tag(false)
                                Text("夜间").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .accessibilityIdentifier("reader.bookAppearance.previewMode")
                            preview
                            variantControls
                        }
                    }
                }
                .disabled(saveTask != nil)
            }
            .tint(XiangseStyle.accent)
            .hidesNavigationBarCompat(isNavigationRoot: true)
        }
        .alert("本书阅读方案", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("确定", role: .cancel) { errorMessage = nil }
        } message: { Text(errorMessage ?? "") }
        .premiumPaywallSheet(feature: $paywallFeature)
        .onDisappear { saveTask?.cancel() }
    }

    private var variant: ReaderBookAppearanceProfile.Variant { draft.profile[previewIsDark] }

    private var previewTheme: ReaderThemeOption {
        appearance.bookAppearanceTheme(for: variant.themeIndex, isDark: previewIsDark)
    }

    private var preview: some View {
        let font = ReaderFontOption.normalizedFontName(variant.layout.fontName)
        let size = variant.layout.fontSize
        return Text("翻过这一页，故事继续。\n窗外是另一番光景。")
            .font(font.isEmpty ? .system(size: size) : .custom(font, size: size))
            .foregroundStyle(previewTheme.textColor)
            .lineSpacing(variant.layout.lineSpacing)
            .padding(AppSpacing.standard)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    previewTheme.fallbackBackgroundColor
                    ReaderThemeTextureView(theme: previewTheme)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .accessibilityIdentifier("reader.bookAppearance.preview")
    }

    private var variantControls: some View {
        let fontOptions = appearance.fontOptions
        let themeOptions = appearance.themeOptions.filter { $0.isDark == previewIsDark }
        let themeSelection = Binding(
            get: { previewTheme.storageIndex },
            set: { draft.profile[previewIsDark].themeIndex = $0 }
        )
        let fontSelection = Binding(
            get: { fontOptions.contains(where: { $0.fontName == variant.layout.fontName }) ? variant.layout.fontName : "" },
            set: { draft.profile[previewIsDark].layout.fontName = $0 }
        )
        return Group {
            Picker("背景", selection: themeSelection) {
                ForEach(themeOptions) { theme in Text(theme.title).tag(theme.storageIndex) }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("reader.bookAppearance.background")
            Picker("字体", selection: fontSelection) {
                ForEach(fontOptions) { option in Text(option.title).tag(option.fontName) }
            }
            .pickerStyle(.menu)
            Stepper(value: variantLayoutBinding(\.fontSize), in: ReaderTypographyLimits.fontSize) {
                Text("字号 \(Int(variant.layout.fontSize))")
            }
            .accessibilityIdentifier("reader.bookAppearance.fontSize")
            Stepper(value: variantLayoutBinding(\.lineSpacing), in: 0...20) {
                Text("行距 \(Int(variant.layout.lineSpacing))")
            }
            .accessibilityIdentifier("reader.bookAppearance.lineSpacing")
            Stepper(value: variantLayoutBinding(\.paragraphSpacing), in: 0...40) {
                Text("段间距 \(Int(variant.layout.paragraphSpacing))")
            }
            .accessibilityIdentifier("reader.bookAppearance.paragraphSpacing")
            Stepper(value: variantLayoutBinding(\.horizontalPadding), in: ReaderTypographyLimits.horizontalPadding) {
                Text("左右边距 \(Int(variant.layout.horizontalPadding))")
            }
            .accessibilityIdentifier("reader.bookAppearance.horizontalPadding")
            Picker("对齐", selection: variantLayoutBinding(\.alignmentRaw)) {
                Text("左对齐").tag(0)
                Text("居中").tag(1)
                Text("右对齐").tag(2)
                Text("两端对齐").tag(3)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("reader.bookAppearance.alignment")
        }
    }

    private func variantLayoutBinding<Value>(_ keyPath: WritableKeyPath<ReaderLayoutPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { variant.layout[keyPath: keyPath] },
            set: { draft.profile[previewIsDark].layout[keyPath: keyPath] = $0 }
        )
    }

    private func save() {
        guard saveTask == nil else { return }
        saveTask = Task {
            defer { saveTask = nil }
            do {
                try await preferences.saveBookAppearance(draft)
                dismiss()
            } catch is CancellationError {
            } catch let required as PremiumRequiredError {
                paywallFeature = required.feature
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
