// Shared by online and local publication readers.
import SwiftUI
import UIKit

struct ReaderQuickThemeChoice: Identifiable, Equatable {
    let title: String
    let theme: ReaderThemeOption
    var opensThemePanel = false

    var id: String {
        "\(theme.id)-\(title)"
    }
}

struct ReaderDrawerHeader: View {
    let title: String
    let onBack: () -> Void

    var body: some View {
        HStack {
            Button(action: onBack) {
                HStack(spacing: AppSpacing.xSmall) {
                    Image(systemName: "chevron.left")
                        .appChromeFont(size: 15, weight: .semibold)
                    Text("设置")
                        .appChromeFont(size: 15)
                }
                .foregroundStyle(ReaderSettingsStyle.accent)
                .frame(minWidth: 60, alignment: .leading)
            }
            .buttonStyle(.plain)

            Spacer()

            Text(title)
                .appChromeFont(size: 16, weight: .medium)
                .foregroundStyle(ReadingChromeStyle.onChrome(0.88))

            Spacer()

            Color.clear
                .frame(width: 60, height: 20)
        }
        .padding(.horizontal, AppSpacing.standard)
        .frame(height: 44)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color.black.opacity(0.40))
                .frame(height: 1)
        }
    }
}

struct ReaderQuickSettingsPanel: View {
    @Binding var fontSize: Double
    @Binding var fontWeight: Double
    /// 新版面板的「边距」「行距」微调；不传时不显示。
    var horizontalPadding: Binding<Double>? = nil
    var lineSpacing: Binding<Double>? = nil
    @Binding var brightness: Double
    let selectedTheme: ReaderThemeOption
    let themeChoices: [ReaderQuickThemeChoice]
    let onThemeSelect: (ReaderQuickThemeChoice) -> Void
    let onOpenPageSettings: () -> Void
    let onOpenLayoutSettings: () -> Void
    let onOpenFontSettings: () -> Void
    let onOpenMoreSettings: () -> Void
    let onBrightnessChange: (Double) -> Void
    var showsThemeStrip = true

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerSettings.isInk {
            inkBody
        } else {
            classicBody
        }
    }

    /// 字号与间距使用加减微调；亮度保留连续滑动。
    private var inkBody: some View {
        VStack(spacing: 18) {
            ReaderTypographyStepperRow(title: "字号", value: fontSize,
                range: ReaderTypographyLimits.fontSize, step: 1,
                onCommit: { fontSize = $0 }, onEditingChanged: { _ in })

            if let horizontalPadding, let lineSpacing {
                ReaderTypographyStepperRow(title: "左右边距", value: horizontalPadding.wrappedValue,
                    range: ReaderTypographyLimits.horizontalPadding, step: 2,
                    onCommit: { horizontalPadding.wrappedValue = $0 }, onEditingChanged: { _ in })
                ReaderTypographyStepperRow(title: "行距", value: lineSpacing.wrappedValue,
                    range: 0...20, step: 1,
                    onCommit: { lineSpacing.wrappedValue = $0 }, onEditingChanged: { _ in })
            }

            if showsThemeStrip {
                ReaderSettingsThemeStrip(
                    choices: themeChoices,
                    selectedTheme: selectedTheme,
                    onSelect: onThemeSelect
                )
            }

            HStack(spacing: 10) {
                inkPill("字体样式", action: onOpenFontSettings)
                inkPill("排版", action: onOpenLayoutSettings)
                inkPill("翻页方式", action: onOpenPageSettings)
            }

            InkCapsuleSlider(
                value: Binding(get: { brightness * 100 }, set: { value in
                    brightness = value / 100
                    onBrightnessChange(value / 100)
                }),
                range: 0...100,
                leading: AnyView(Image(systemName: "sun.min").font(.system(size: 14, weight: .medium))),
                trailing: AnyView(Image(systemName: "sun.max").font(.system(size: 17, weight: .medium))),
                thumbTitle: "亮度",
                commitsOnRelease: false,
                accessibilityLabel: "亮度"
            )
        }
        .padding(.horizontal, 22)
        .padding(.top, 18)
        .padding(.bottom, 14)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    private func inkPill(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            AppHaptics.light()
            action()
        } label: {
            HStack(spacing: 3) {
                Text(title)
                    .appChromeFont(size: 14, weight: .medium)
                Image(systemName: "chevron.right")
                    .appChromeFont(size: 10, weight: .bold)
                    .foregroundStyle(InkReader.tertiary)
            }
            .foregroundStyle(ReadingChromeStyle.onChrome(0.85))
            .frame(maxWidth: .infinity)
            .frame(height: 42)
            .background(Capsule(style: .continuous).fill(InkReader.fill))
            .contentShape(Capsule())
        }
        .buttonStyle(InkReaderPressStyle())
        .accessibilityLabel(title)
    }

    private var classicBody: some View {
        VStack(spacing: 0) {
            // 字号与字重（加粗/变细）统一控制区
            VStack(spacing: 10) {
                ReaderTypographyStepperRow(title: "字号", value: fontSize,
                    range: ReaderTypographyLimits.fontSize, step: 1,
                    onCommit: { fontSize = $0 }, onEditingChanged: { _ in })
                ReaderTypographyStepperRow(title: "字重", value: fontWeight,
                    range: ReaderTypographyLimits.fontWeight, step: 1,
                    onCommit: { fontWeight = $0 }, onEditingChanged: { _ in })
            }
            .padding(.horizontal, AppSpacing.large)
            .padding(.top, AppSpacing.standard)
            .padding(.bottom, 14)

            ReaderSettingsDivider()

            if showsThemeStrip {
                ReaderSettingsThemeStrip(
                    choices: themeChoices,
                    selectedTheme: selectedTheme,
                    onSelect: onThemeSelect
                )
                .padding(.vertical, 14)
            }

            if showsThemeStrip {
                ReaderSettingsDivider()
            }

            ReaderSettingsModeRow(
                onOpenPageSettings: onOpenPageSettings,
                onOpenLayoutSettings: onOpenLayoutSettings,
                onOpenFontSettings: onOpenFontSettings,
                onOpenMoreSettings: onOpenMoreSettings
            )
            .padding(.horizontal, AppSpacing.large)
            .padding(.vertical, 14)

            ReaderSettingsDivider()

            ReaderSettingsBrightnessControl(
                brightness: $brightness,
                onChange: onBrightnessChange
            )
            .padding(.horizontal, AppSpacing.large)
            .padding(.vertical, 10)
        }
        // 宽屏（iPad/横屏）上控件保持手机比例居中，底色仍铺满。
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
        .background(ReaderSettingsStyle.panelBackground)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(ReadingChromeStyle.wellFill)
                .frame(height: 1)
        }
    }
}

struct ReaderSettingsFontStepper: View {
    @Binding var fontSize: Double

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerSettings.isInk {
            inkBody
        } else {
            classicBody
        }
    }

    /// 新版：左小「A」右大「A」，中间字号数字带「字号」小标。
    private var inkBody: some View {
        HStack(spacing: 0) {
            inkStep(size: 14, isEnabled: fontSize > ReaderTypographyLimits.fontSize.lowerBound, label: "减小字号") {
                fontSize = max(ReaderTypographyLimits.fontSize.lowerBound, fontSize - 1)
            }
            VStack(spacing: 1) {
                Text("\(Int(fontSize.rounded()))")
                    .appChromeFont(size: 20, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(InkReader.text)
                Text("字号")
                    .appChromeFont(size: 10.5)
                    .foregroundStyle(InkReader.tertiary)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("字号 \(Int(fontSize.rounded()))")
            inkStep(size: 22, isEnabled: fontSize < ReaderTypographyLimits.fontSize.upperBound, label: "增大字号") {
                fontSize = min(ReaderTypographyLimits.fontSize.upperBound, fontSize + 1)
            }
        }
        .frame(height: 52)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(InkReader.fill))
    }

    private func inkStep(size: CGFloat, isEnabled: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button {
            AppHaptics.light()
            action()
        } label: {
            Text("A")
                .font(.system(size: size, weight: .medium, design: .serif))
                .foregroundStyle(isEnabled ? InkReader.text : InkReader.tertiary)
                .frame(width: 64, height: 40)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(InkReader.fillStrong))
                .padding(.horizontal, 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(InkReaderPressStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(label)
        .accessibilityValue("\(Int(fontSize.rounded()))")
    }

    private var classicBody: some View {
        HStack(spacing: 0) {
            stepButton(title: "A-", isEnabled: fontSize > ReaderTypographyLimits.fontSize.lowerBound, accessibilityLabel: "减小字号") {
                fontSize = max(ReaderTypographyLimits.fontSize.lowerBound, fontSize - 1)
            }

            ReaderSettingsVerticalDivider()

            Text("\(Int(fontSize.rounded()))")
                .appChromeFont(size: 22, weight: .medium)
                .monospacedDigit()
                .foregroundStyle(ReadingChromeStyle.iconTint)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel("字号 \(Int(fontSize.rounded()))")

            ReaderSettingsVerticalDivider()

            stepButton(title: "A+", isEnabled: fontSize < ReaderTypographyLimits.fontSize.upperBound, accessibilityLabel: "增大字号") {
                fontSize = min(ReaderTypographyLimits.fontSize.upperBound, fontSize + 1)
            }
        }
        .frame(height: 48)
        .background(ReaderSettingsStyle.controlChromeBackground)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.black.opacity(0.52), lineWidth: 1.2)
        )
    }

    private func stepButton(
        title: String,
        isEnabled: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .appChromeFont(size: 22, weight: .light)
                .foregroundStyle(ReadingChromeStyle.onChrome(isEnabled ? 0.5 : 0.18))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
        // 调节后 VoiceOver 要能直接读出当前字号（改版前的图片按钮就带这个值）。
        .accessibilityValue("\(Int(fontSize.rounded()))")
    }
}

struct ReaderSettingsFontWeightStepper: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Binding var fontWeight: Double

    private var currentWeightInt: Int {
        Int(fontWeight.rounded())
    }

    private var descriptionText: String {
        ReaderFontWeightResolver.weightDescription(for: fontWeight)
    }

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerSettings.isInk {
            inkBody
        } else {
            classicBody
        }
    }

    /// 新版：中间是一条 10 档的字重刻度，当前档位朱砂高亮；两端减/加，点中间恢复标准。
    private var inkBody: some View {
        let lower = Int(ReaderTypographyLimits.fontWeight.lowerBound)
        let upper = Int(ReaderTypographyLimits.fontWeight.upperBound)
        return HStack(spacing: 0) {
            inkWeightStep(icon: "minus", isEnabled: fontWeight > ReaderTypographyLimits.fontWeight.lowerBound,
                          label: "字体变细") {
                fontWeight = max(ReaderTypographyLimits.fontWeight.lowerBound, fontWeight - 1)
            }
            Button {
                if fontWeight != 0 {
                    AppHaptics.light()
                    withAnimation(reduceMotion ? nil : InkReader.selectSpring) { fontWeight = 0 }
                }
            } label: {
                VStack(spacing: 6) {
                    HStack(spacing: 3) {
                        ForEach(lower...upper, id: \.self) { step in
                            Capsule(style: .continuous)
                                .fill(step == currentWeightInt ? InkReader.accent
                                      : (step == 0 ? InkReader.secondary : InkReader.fillStrong))
                                .frame(width: step == currentWeightInt ? 10 : 4,
                                       height: step == 0 || step == currentWeightInt ? 14 : 9)
                        }
                    }
                    .animation(reduceMotion ? nil : InkReader.selectSpring, value: currentWeightInt)
                    Text(currentWeightInt == 0 ? descriptionText
                         : "\(descriptionText) \(currentWeightInt > 0 ? "+\(currentWeightInt)" : "\(currentWeightInt)")")
                        .appChromeFont(size: 11.5, weight: .medium)
                        .foregroundStyle(currentWeightInt == 0 ? InkReader.secondary : InkReader.accent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("字重：\(descriptionText)，点击恢复标准")
            inkWeightStep(icon: "plus", isEnabled: fontWeight < ReaderTypographyLimits.fontWeight.upperBound,
                          label: "字体加粗") {
                fontWeight = min(ReaderTypographyLimits.fontWeight.upperBound, fontWeight + 1)
            }
        }
        .frame(height: 52)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(InkReader.fill))
    }

    private func inkWeightStep(icon: String, isEnabled: Bool, label: String, action: @escaping () -> Void) -> some View {
        Button {
            AppHaptics.light()
            withAnimation(reduceMotion ? nil : InkReader.selectSpring) { action() }
        } label: {
            Image(systemName: icon)
                .appChromeFont(size: 14, weight: .bold)
                .foregroundStyle(isEnabled ? InkReader.text : InkReader.tertiary)
                .frame(width: 64, height: 40)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(InkReader.fillStrong))
                .padding(.horizontal, 6)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(InkReaderPressStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(label)
        .accessibilityValue(descriptionText)
    }

    private var classicBody: some View {
        HStack(spacing: 0) {
            stepButton(
                title: "变细",
                icon: "minus",
                isEnabled: fontWeight > ReaderTypographyLimits.fontWeight.lowerBound,
                accessibilityLabel: "字体变细"
            ) {
                AppHaptics.light()
                fontWeight = max(ReaderTypographyLimits.fontWeight.lowerBound, fontWeight - 1)
            }

            ReaderSettingsVerticalDivider()

            Button {
                if fontWeight != 0 {
                    AppHaptics.light()
                    fontWeight = 0
                }
            } label: {
                HStack(spacing: 4) {
                    Text(descriptionText)
                        .appChromeFont(size: 16, weight: fontWeight == 0 ? .medium : .semibold)
                        .foregroundStyle(fontWeight == 0 ? ReadingChromeStyle.iconTint : ReaderSettingsStyle.accent)
                    if currentWeightInt != 0 {
                        Text(currentWeightInt > 0 ? "+\(currentWeightInt)" : "\(currentWeightInt)")
                            .appChromeFont(size: 12, weight: .regular)
                            .foregroundStyle(ReaderSettingsStyle.accent.opacity(0.85))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("字重：\(descriptionText)，点击恢复标准")

            ReaderSettingsVerticalDivider()

            stepButton(
                title: "加粗",
                icon: "plus",
                isEnabled: fontWeight < ReaderTypographyLimits.fontWeight.upperBound,
                accessibilityLabel: "字体加粗"
            ) {
                AppHaptics.light()
                fontWeight = min(ReaderTypographyLimits.fontWeight.upperBound, fontWeight + 1)
            }
        }
        .frame(height: 44)
        .background(ReaderSettingsStyle.controlChromeBackground)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.black.opacity(0.52), lineWidth: 1.2)
        )
    }

    private func stepButton(
        title: String,
        icon: String,
        isEnabled: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .appChromeFont(size: 12, weight: .semibold)
                Text(title)
                    .appChromeFont(size: 15, weight: .regular)
            }
            .foregroundStyle(ReadingChromeStyle.onChrome(isEnabled ? 0.72 : 0.22))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(descriptionText)
    }
}

struct ReaderSettingsThemeStrip: View {
    let choices: [ReaderQuickThemeChoice]
    let selectedTheme: ReaderThemeOption
    let onSelect: (ReaderQuickThemeChoice) -> Void

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerSettings.isInk {
            HStack(alignment: .top, spacing: 0) {
                ForEach(choices) { choice in
                    ReaderSettingsThemeSwatch(
                        choice: choice,
                        isSelected: selectedTheme.id == choice.theme.id && !choice.opensThemePanel,
                        onSelect: onSelect
                    )
                }
            }
        } else {
            classicBody
        }
    }

    private var classicBody: some View {
        HStack(alignment: .top, spacing: 0) {
            ForEach(choices) { choice in
                ReaderSettingsThemeSwatch(
                    choice: choice,
                    isSelected: selectedTheme.id == choice.theme.id && !choice.opensThemePanel,
                    onSelect: onSelect
                )
            }
        }
        .padding(.horizontal, AppSpacing.compact)
    }
}

struct ReaderWallpaperBadge: View {
    var isRequired = true

    var body: some View {
        if isRequired, PremiumGate.current?.isEnforced == true {
            PremiumFeatureBadge()
        }
    }
}

struct ReaderSettingsThemeSwatch: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let choice: ReaderQuickThemeChoice
    let isSelected: Bool
    let onSelect: (ReaderQuickThemeChoice) -> Void

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerSettings.isInk {
            inkBody
        } else {
            classicBody
        }
    }

    /// 新版：一枚主题色圆点（带纹理），选中时外圈一道朱砂细环；名字在下方。
    private var inkBody: some View {
        Button {
            AppHaptics.selection()
            onSelect(choice)
        } label: {
            VStack(spacing: 7) {
                ZStack {
                    ReaderThemeTextureView(theme: choice.theme, isThumbnail: true)
                        .background(choice.theme.fallbackBackgroundColor)
                    if choice.opensThemePanel {
                        Image(systemName: "ellipsis")
                            .appChromeFont(size: 13, weight: .bold)
                            .foregroundStyle(choice.theme.textColor.opacity(0.75))
                    }
                }
                .frame(width: 42, height: 42)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(ReadingChromeStyle.onChrome(0.1), lineWidth: 0.6))
                .padding(4)
                .overlay(
                    Circle()
                        .strokeBorder(InkReader.accent, lineWidth: 1.8)
                        .opacity(isSelected ? 1 : 0)
                )
                .animation(reduceMotion ? nil : InkReader.selectSpring, value: isSelected)
                .overlay(alignment: .topTrailing) {
                    ReaderWallpaperBadge(isRequired: !choice.opensThemePanel && choice.theme.requiresProWallpaper)
                }

                Text(choice.title)
                    .appChromeFont(size: 11.5, weight: isSelected ? .semibold : .regular)
                    .foregroundStyle(isSelected ? ReadingChromeStyle.onChrome(0.88) : InkReader.secondary)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(InkReaderPressStyle())
        .accessibilityLabel(choice.opensThemePanel ? "更多主题" : "\(choice.title)主题")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var classicBody: some View {
        Button {
            onSelect(choice)
        } label: {
            VStack(spacing: 7) {
                ReaderThemeTextureView(theme: choice.theme, isThumbnail: true)
                    .frame(width: 54, height: 54)
                    .background(choice.theme.fallbackBackgroundColor)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.black.opacity(0.35), lineWidth: 1)
                    )
                    .overlay(alignment: .bottomTrailing) {
                        if isSelected {
                            Circle()
                                .fill(ReaderSettingsStyle.accent)
                                .frame(width: 22, height: 22)
                                .overlay(
                                    Image(systemName: "checkmark")
                                        .appChromeFont(size: 12, weight: .bold)
                                        .foregroundStyle(.white)
                                )
                                .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                                .offset(x: 7, y: 7)
                                .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .animation(AppMotion.spring, value: isSelected)
                    .overlay(alignment: .topTrailing) {
                        ReaderWallpaperBadge(isRequired: !choice.opensThemePanel && choice.theme.requiresProWallpaper)
                    }

                Text(choice.title)
                    .appChromeFont(size: 13)
                    .foregroundStyle(ReadingChromeStyle.onChrome(0.5))
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(choice.opensThemePanel ? "更多主题" : "\(choice.title)主题")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct ReaderSettingsModeRow: View {
    let onOpenPageSettings: () -> Void
    let onOpenLayoutSettings: () -> Void
    let onOpenFontSettings: () -> Void
    let onOpenMoreSettings: () -> Void

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerSettings.isInk {
            HStack(spacing: 8) {
                inkTile(title: "翻页", systemImage: "book.pages", action: onOpenPageSettings)
                inkTile(title: "排版", systemImage: "text.alignleft", action: onOpenLayoutSettings)
                inkTile(title: "字体", systemImage: "textformat", action: onOpenFontSettings)
                inkTile(title: "更多", systemImage: "slider.horizontal.3", action: onOpenMoreSettings)
            }
        } else {
            classicBody
        }
    }

    /// 新版四宫格入口：图标在上、文字在下的圆角小卡。
    private func inkTile(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button {
            AppHaptics.light()
            action()
        } label: {
            VStack(spacing: 5) {
                Image(systemName: systemImage)
                    .appChromeFont(size: 17, weight: .medium)
                    .foregroundStyle(InkReader.text.opacity(0.9))
                Text(title)
                    .appChromeFont(size: 12, weight: .medium)
                    .foregroundStyle(InkReader.secondary)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 62)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(InkReader.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(InkReaderPressStyle())
        .accessibilityLabel(title)
    }

    private var classicBody: some View {
        HStack(spacing: 0) {
            segmentButton(title: "翻页", accent: false, action: onOpenPageSettings)
            ReaderSettingsVerticalDivider()
            segmentButton(title: "排版", accent: false, action: onOpenLayoutSettings)
            ReaderSettingsVerticalDivider()
            segmentButton(title: "字体", accent: false, action: onOpenFontSettings)
            ReaderSettingsVerticalDivider()
            segmentButton(title: "更多>", accent: true, action: onOpenMoreSettings)
        }
        .frame(height: 48)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(ReaderSettingsStyle.controlBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color.black.opacity(0.52), lineWidth: 1.2)
                )
                .shadow(color: ReadingChromeStyle.subtleFill, radius: 0, y: 1)
                .shadow(color: Color.black.opacity(0.48), radius: 0, y: -1)
        )
    }

    private func segmentButton(title: String, accent: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .appChromeFont(size: 18, weight: .regular)
                .foregroundStyle(accent ? ReaderSettingsStyle.accent : ReadingChromeStyle.onChrome(0.58))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ReaderSettingsBrightnessControl: View {
    @Binding var brightness: Double
    let onChange: (Double) -> Void

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerSettings.isInk {
            HStack(spacing: 12) {
                Image(systemName: "sun.min.fill")
                    .appChromeFont(size: 15, weight: .medium)
                    .foregroundStyle(InkReader.secondary)
                ReaderSettingsValueSlider(
                    value: brightness,
                    onChange: { value in
                        brightness = value
                        onChange(value)
                    },
                    accessibilityLabelText: "亮度",
                    accessibilityValueText: "\(Int((min(max(brightness, 0), 1) * 100).rounded()))%"
                )
                .frame(height: 36)
                Image(systemName: "sun.max.fill")
                    .appChromeFont(size: 19, weight: .medium)
                    .foregroundStyle(InkReader.text.opacity(0.85))
            }
            .padding(.horizontal, 14)
            .frame(height: 50)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(InkReader.fill))
        } else {
            classicBody
        }
    }

    private var classicBody: some View {
        HStack(spacing: 18) {
            Image(systemName: "sun.min")
                .appChromeFont(size: 27, weight: .regular)
                .foregroundStyle(ReadingChromeStyle.onChrome(0.28))
                .frame(width: 34)

            ReaderSettingsValueSlider(
                value: brightness,
                onChange: { value in
                    brightness = value
                    onChange(value)
                },
                accessibilityLabelText: "亮度",
                accessibilityValueText: "\(Int((min(max(brightness, 0), 1) * 100).rounded()))%"
            )
            .frame(height: 42)

            Image(systemName: "sun.max")
                .appChromeFont(size: 31, weight: .regular)
                .foregroundStyle(ReadingChromeStyle.onChrome(0.30))
                .frame(width: 34)
        }
    }
}

struct ReaderSettingsValueSlider: View {
    let value: Double
    let onChange: (Double) -> Void
    let accessibilityLabelText: String
    let accessibilityValueText: String
    var previewInterval: TimeInterval = 0
    var onEditingChanged: (Bool) -> Void = { _ in }

    var body: some View {
        ReaderSettingsNativeSlider(value: value, onChange: onChange,
            accessibilityLabelText: accessibilityLabelText, accessibilityValueText: accessibilityValueText,
            previewInterval: previewInterval, onEditingChanged: onEditingChanged)
    }
}

/// Stepper-style typography setting row (1:1 香色闺阁 / 图一参考).
/// Title on left, numerical value on right, and a [ － | ＋ ] capsule stepper.
struct ReaderTypographyStepperRow: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let onCommit: (Double) -> Void
    let onEditingChanged: (Bool) -> Void
    var accessibilityLabelText: String? = nil

    private var canDecrease: Bool {
        value > range.lowerBound + 0.001
    }

    private var canIncrease: Bool {
        value < range.upperBound - 0.001
    }

    private var valueText: String {
        if step < 1.0 {
            return String(format: "%.1f", value)
        } else {
            return "\(Int(value.rounded()))"
        }
    }

    private var titleTint: Color {
        if AppSkinLayout.active.readerSettings.isInk {
            return InkReader.text
        }
        return ReadingChromeStyle.onChrome(0.92)
    }

    private var valueTint: Color {
        if AppSkinLayout.active.readerSettings.isInk {
            return InkReader.text.opacity(0.85)
        }
        return ReadingChromeStyle.onChrome(0.82)
    }

    private var stepperBackground: Color {
        if AppSkinLayout.active.readerSettings.isInk {
            return InkReader.fillStrong
        }
        return Color.white.opacity(0.14)
    }

    private var stepperIconTint: Color {
        if AppSkinLayout.active.readerSettings.isInk {
            return InkReader.text
        }
        return Color.white
    }

    private var stepperDividerTint: Color {
        if AppSkinLayout.active.readerSettings.isInk {
            return InkReader.hairline
        }
        return Color.white.opacity(0.16)
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(title)
                .appChromeFont(size: 15, weight: .regular)
                .foregroundStyle(titleTint)

            Spacer()

            Text(valueText)
                .accessibilityIdentifier("reader.typography.value.\(title)")
                .appChromeFont(size: 15, weight: .regular)
                .monospacedDigit()
                .foregroundStyle(valueTint)
                .frame(minWidth: 40, alignment: .trailing)
                .padding(.trailing, 16)

            HStack(spacing: 0) {
                Button {
                    adjust(by: -step)
                } label: {
                    Image(systemName: "minus")
                        .appChromeFont(size: 13, weight: .semibold)
                        .foregroundStyle(canDecrease ? stepperIconTint : stepperIconTint.opacity(0.25))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!canDecrease)
                .buttonStyle(.plain)
                .accessibilityLabel("减少\(accessibilityLabelText ?? title)")

                Rectangle()
                    .fill(stepperDividerTint)
                    .frame(width: 0.5, height: 18)

                Button {
                    adjust(by: step)
                } label: {
                    Image(systemName: "plus")
                        .appChromeFont(size: 13, weight: .semibold)
                        .foregroundStyle(canIncrease ? stepperIconTint : stepperIconTint.opacity(0.25))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .disabled(!canIncrease)
                .buttonStyle(.plain)
                .accessibilityLabel("增加\(accessibilityLabelText ?? title)")
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(stepperBackground)
            )
        }
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityValue(valueText)
    }

    private func adjust(by delta: Double) {
        AppHaptics.light()
        let next = InkSliderValuePolicy.stepped(value + delta, in: range, step: step)
        guard next != value else { return }
        onEditingChanged(true)
        onCommit(next)
        onEditingChanged(false)
    }
}

/// A typography edit stays local until the touch ends. A measured chapter
/// reflow can exceed the frame budget even after coalescing preview updates.
struct ReaderTypographySliderRow: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let onCommit: (Double) -> Void
    let onEditingChanged: (Bool) -> Void
    var accessibilityLabelText: String? = nil
    var step: Double = 1
    @State private var draft: Double?
    @State private var isEditing = false

    private var displayedValue: Double { draft ?? value }

    var body: some View {
        HStack(spacing: AppSpacing.compact) {
            Text(title).appChromeFont(size: 14).foregroundStyle(ReadingChromeStyle.onChrome(0.68))
                .lineLimit(1).minimumScaleFactor(0.8)
                .frame(width: 58, alignment: .leading)
            ReaderSettingsValueSlider(
                value: (displayedValue - range.lowerBound) / (range.upperBound - range.lowerBound),
                onChange: { normalized in
                    let raw = range.lowerBound + normalized * (range.upperBound - range.lowerBound)
                    let next = min(max((raw / step).rounded() * step, range.lowerBound), range.upperBound)
                    if isEditing { draft = next } else { onCommit(next) }
                },
                accessibilityLabelText: accessibilityLabelText ?? title,
                accessibilityValueText: displayedValue.formatted(.number.precision(.fractionLength(0...1))),
                onEditingChanged: { editing in
                    if editing {
                        isEditing = true
                        draft = value
                        onEditingChanged(true)
                    } else {
                        finishEditing()
                    }
                }
            )
            ReaderNumericValueField(
                value: Binding(get: { displayedValue }, set: { typed in
                    // 与拖动滑块同一套提交流程：先进入"排版调整中"，写入后结束并落盘、触发重新分页。
                    onEditingChanged(true)
                    onCommit(typed)
                    onEditingChanged(false)
                }),
                range: range, step: step, accessibilityLabelText: "\(accessibilityLabelText ?? title)数值"
            )
        }
        .frame(height: 36)
        .onDisappear(perform: finishEditing)
    }

    private func finishEditing() {
        guard isEditing else { return }
        if let draft { onCommit(draft) }
        draft = nil
        isEditing = false
        onEditingChanged(false)
    }
}

/// Native slider arbitration lets a vertical scroll cancel the control's touch.
/// Keep the thumb local to UIKit so expensive text previews cannot stall it.
private struct ReaderSettingsNativeSlider: UIViewRepresentable {
    let value: Double
    let onChange: (Double) -> Void
    let accessibilityLabelText: String
    let accessibilityValueText: String
    let previewInterval: TimeInterval
    let onEditingChanged: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// 新版圆钮：白色实心圆 + 柔和投影。
    private static let inkThumb: UIImage = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 30)).image { context in
        let rect = CGRect(x: 4, y: 3, width: 22, height: 22)
        context.cgContext.setShadow(offset: CGSize(width: 0, height: 1.5), blur: 3,
                                    color: UIColor.black.withAlphaComponent(0.35).cgColor)
        UIColor.white.setFill()
        context.cgContext.fillEllipse(in: rect)
    }

    func makeUIView(context: Context) -> UISlider {
        let slider = UISlider()
        slider.minimumValue = 0
        slider.maximumValue = 1
        slider.minimumTrackTintColor = UIColor(ReadingChromeStyle.accent)
        slider.maximumTrackTintColor = AppSkinLayout.active.readerSettings.isInk
            ? UIColor.white.withAlphaComponent(0.14) : UIColor.black.withAlphaComponent(0.34)
        let thumb = AppSkinLayout.active.readerSettings.isInk ? Self.inkThumb : UIGraphicsImageRenderer(size: CGSize(width: 34, height: 34)).image { context in
            let rect = CGRect(x: 1, y: 1, width: 32, height: 32)
            UIColor(white: 0.33, alpha: 1).setFill()
            context.cgContext.fillEllipse(in: rect)
            UIColor.white.withAlphaComponent(0.15).setStroke()
            context.cgContext.strokeEllipse(in: rect)
        }
        slider.setThumbImage(thumb, for: .normal)
        slider.setThumbImage(thumb, for: .highlighted)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .valueChanged)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.began(_:)), for: .touchDown)
        slider.addTarget(context.coordinator, action: #selector(Coordinator.ended(_:)),
                         for: [.touchUpInside, .touchUpOutside, .touchCancel])
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return slider
    }

    func updateUIView(_ slider: UISlider, context: Context) {
        context.coordinator.parent = self
        if !context.coordinator.isEditing { slider.value = Float(min(max(value, 0), 1)) }
        slider.accessibilityLabel = accessibilityLabelText
        slider.accessibilityValue = accessibilityValueText
    }

    static func dismantleUIView(_ slider: UISlider, coordinator: Coordinator) {
        coordinator.ended(slider)
    }

    final class Coordinator: NSObject {
        var parent: ReaderSettingsNativeSlider
        var isEditing = false
        private var lastPreviewTime: TimeInterval = 0
        init(_ parent: ReaderSettingsNativeSlider) { self.parent = parent }

        @objc func began(_ slider: UISlider) {
            guard !isEditing else { return }
            isEditing = true
            lastPreviewTime = 0
            parent.onEditingChanged(true)
        }

        @objc func changed(_ slider: UISlider) {
            // VoiceOver changes arrive without a touch and commit immediately.
            let now = ProcessInfo.processInfo.systemUptime
            if !isEditing || parent.previewInterval == 0 || now - lastPreviewTime >= parent.previewInterval {
                lastPreviewTime = now
                parent.onChange(Double(slider.value))
            }
        }

        @objc func ended(_ slider: UISlider) {
            guard isEditing else { return }
            isEditing = false
            parent.onChange(Double(slider.value))
            parent.onEditingChanged(false)
        }
    }
}

struct ReaderSettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(
                LinearGradient(
                    colors: [
                        Color.black.opacity(0.46),
                        ReadingChromeStyle.onChrome(0.04),
                        Color.black.opacity(0.22)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .frame(height: 1)
    }
}

struct ReaderSettingsVerticalDivider: View {
    var body: some View {
        Rectangle()
            .fill(
                LinearGradient(
                    colors: [
                        Color.black.opacity(0.52),
                        ReadingChromeStyle.subtleFill,
                        Color.black.opacity(0.34)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .frame(width: 1)
    }
}

enum ReaderSettingsStyle {
    /// 计算属性：皮肤切换后要读到新值（存储属性会冻结在第一次读取时）。
    static var accent: Color { ReadingChromeStyle.accent }

    /// 新版面板本身是墨玻璃卡片，内容不再铺实色底。
    static var panelBackground: Color {
        Color.skin(.readerPanelBackground)
    }

    static var controlBackground: Color {
        Color.skin(.readerPanelControl)
    }

    static var controlChromeBackground: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.28, green: 0.28, blue: 0.28),
                Color(red: 0.19, green: 0.19, blue: 0.19)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static var accentGradient: Color {
        accent
    }

    static var thumbGradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(red: 0.38, green: 0.38, blue: 0.38),
                Color(red: 0.24, green: 0.24, blue: 0.24)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
}

struct ReaderThemeTextureView: View {
    let theme: ReaderThemeOption
    var isThumbnail = false

    var body: some View {
        let library = ReaderAppearanceLibrary.shared
        if let image = isThumbnail ? library.thumbnailImage(for: theme) : library.image(for: theme) {
            ReaderBackgroundImage(image: Image(uiImage: image),
                                  style: theme.backgroundStyle ?? (theme.shouldTileImage ? .tile : .fill))
        }
    }
}

struct ReaderBackgroundImage: View {
    let image: Image
    let style: ReaderBackgroundStyle

    var body: some View {
        GeometryReader { proxy in
            switch style {
            case .tile:
                image
                    .resizable(resizingMode: .tile)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            case .fill:
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
            case .stretch:
                image.resizable().frame(width: proxy.size.width, height: proxy.size.height)
            }
        }
        .allowsHitTesting(false)
    }
}

extension View {
    @ViewBuilder
    func readerPersistentOverlaysHidden(_ hidden: Bool) -> some View {
        if #available(iOS 16.0, *) {
            persistentSystemOverlays(hidden ? .hidden : .visible)
        } else {
            self
        }
    }

}

/// Shared background/tint for every reader settings form, including comic.
struct ReaderSettingsFormBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(ReaderSettingsStyle.panelBackground.ignoresSafeArea())
            .tint(ReaderSettingsStyle.accent)
    }
}

extension View {
    func readerSettingsFormStyle() -> some View {
        modifier(ReaderSettingsFormBackground())
    }
}

struct ReaderToolbarActionButton: View {
    let title: String
    var assetName: String? = nil
    var systemImage: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    if let assetName {
                        Image(assetName)
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 22, height: 22)
                    } else if let systemImage {
                        Image(systemName: systemImage)
                            .appChromeFont(size: 21, weight: .regular)
                            .frame(width: 24, height: 24)
                    }
                }
                .frame(width: 32, height: 32)

                Text(title)
                    .appChromeFont(size: 12, weight: .regular)
            }
            .foregroundStyle(ReadingChromeStyle.onChrome(0.85))
            .frame(maxWidth: .infinity, minHeight: 66)
        }
        .buttonStyle(ReaderToolbarButtonStyle())
    }
}

/// Icon + label toggle that matches `ReaderToolbarActionButton` geometry.
struct ReaderToolbarToggleButton: View {
    let title: String
    let systemImage: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(ReaderSettingsStyle.accent.opacity(isOn ? 0.14 : 0))
                        .frame(width: 32, height: 32)
                    Image(systemName: systemImage)
                        .appChromeFont(size: 20, weight: .regular)
                }
                .frame(width: 32, height: 32)

                Text(title)
                    .appChromeFont(size: 11.5, weight: isOn ? .medium : .regular)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .foregroundStyle(isOn ? ReaderSettingsStyle.accent : ReadingChromeStyle.onChrome(0.85))
            .frame(maxWidth: .infinity, minHeight: 66)
        }
        .buttonStyle(ReaderToolbarButtonStyle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct ReaderToolbarTextButton: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .appChromeFont(size: 15, weight: isSelected ? .medium : .regular)
                .foregroundStyle(isSelected ? ReaderSettingsStyle.accent : ReadingChromeStyle.onChrome(0.58))
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(ReaderSettingsStyle.accent.opacity(isSelected ? 0.08 : 0))
        }.buttonStyle(ReaderToolbarButtonStyle())
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}


/// 设置面板里滑块旁的数值输入框：点开直接键入精确值，提交时夹到范围内并按步长取整。
struct ReaderNumericValueField: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var accessibilityLabelText: String

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .focused($focused)
            .keyboardType(.numbersAndPunctuation)
            .submitLabel(.done)
            .multilineTextAlignment(.trailing)
            .appChromeFont(size: 13, weight: .semibold)
            .monospacedDigit()
            .foregroundStyle(Color.orange)
            .frame(width: 56)
            .padding(.vertical, 2)
            .padding(.horizontal, 6)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(ReadingChromeStyle.onChrome(focused ? 0.16 : 0.08)))
            .accessibilityLabel(accessibilityLabelText)
            .onAppear { text = Self.format(value, step: step) }
            .onChangeCompat(of: value) { newValue in
                if !focused { text = Self.format(newValue, step: step) }
            }
            .onChangeCompat(of: focused) { isFocused in
                if !isFocused { commit() }
            }
            .onSubmit(commit)
            // 点进输入框即全选，直接键入新数值覆盖旧值，不用先删。
            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                guard let field = note.object as? UITextField else { return }
                DispatchQueue.main.async { field.selectAll(nil) }
            }
    }

    private func commit() {
        // 直接用刚算出的值回填文本：绑定写回后外部状态要等下一轮渲染才更新，
        // 此时再读 `value` 会拿到旧值，随后失焦触发的第二次提交就会把旧值写回去。
        guard let parsed = Self.parse(text) else {
            text = Self.format(value, step: step)
            return
        }
        let snapped = Self.snapped(parsed, range: range, step: step)
        if snapped != value { value = snapped }
        text = Self.format(snapped, step: step)
    }

    static func parse(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard !trimmed.isEmpty, let number = Double(trimmed), number.isFinite else { return nil }
        return number
    }

    static func snapped(_ value: Double, range: ClosedRange<Double>, step: Double) -> Double {
        let clamped = min(max(value, range.lowerBound), range.upperBound)
        guard step > 0 else { return clamped }
        let snapped = (range.lowerBound + ((clamped - range.lowerBound) / step).rounded() * step)
        return min(max(snapped, range.lowerBound), range.upperBound)
    }

    static func format(_ value: Double, step: Double) -> String {
        step < 1 ? value.formatted(.number.precision(.fractionLength(1))) : String(Int(value.rounded()))
    }
}

/// Shared online/local typography controls. Every tap commits one bounded reflow.
struct ReaderTypographyAdjustmentRows: View {
    @ObservedObject var preferences: ReaderPreferencesStore
    let theme: ReaderThemeOption
    var bookID: String? = nil
    var viewportInsets = EdgeInsets()
    var allowsDialogueHighlight = true
    @Environment(\.colorScheme) private var inheritedScheme
    @State private var paywallFeature: PremiumFeature?
    @State private var premiumMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            pageInfoToggle("显示章节标题", $preferences.showChapterTitle, id: "showChapterTitle")
                .accessibilityHint("关闭后隐藏章首大标题和页眉章名，直接显示正文。")
            sectionTitle("排版算法")
            typesetStylePicker
            if let bookID {
                if allowsDialogueHighlight {
                    sectionTitle("对话高亮")
                    ReaderDialogueHighlightControls(preferences: preferences, bookID: bookID, theme: theme)
                } else {
                    dialogueHighlightUpgrade
                }
            }
            sectionTitle("正文")
            row("字号", \.fontSize, ReaderTypographyLimits.fontSize)
            row("字距", \.wordSpacing, ReaderTypographyLimits.wordSpacing, step: 0.5)
            row("行距", \.lineSpacing, 0...20)
            row("段距", \.paragraphSpacing, 0...40)
            row("首行缩进", \.headIndentCharacters, ReaderTypographyLimits.headIndentCharacters)
            row("左右边距", \.horizontalPadding, ReaderTypographyLimits.horizontalPadding, step: 2)
            row("上边距", \.topMargin, ReaderTypographyLimits.topMargin)
            row("下边距", \.bottomMargin, ReaderTypographyLimits.bottomMargin)
            row("字重", \.fontWeight, ReaderTypographyLimits.fontWeight)
            sectionTitle("页眉页脚位置")
            ReaderPageInfoPreview(preferences: preferences, theme: theme, viewportInsets: viewportInsets)
            ReaderHeaderTypographyControls(fontSize: $preferences.headerFontSize, fontWeight: $preferences.headerFontWeight)
            row("页眉上边距", \.widgetTitleTop, ReaderTypographyLimits.widgetTitleTop)
            row("页眉左边距", \.widgetTitleLeft, 0...200)
            row("页脚下边距", \.widgetBottom, ReaderTypographyLimits.widgetBottom)
            row("页脚左边距", \.widgetLeft, 0...200)
            row("页脚右边距", \.widgetRight, 0...200)
            Text("负数让页眉上移、页脚下移，直到页面边缘。")
                .appChromeFont(size: 11)
                .foregroundStyle(ReadingChromeStyle.onChrome(0.5))
            sectionTitle("标题")
            Picker("标题对齐", selection: $preferences.titleAlignmentRaw) {
                Text("靠左").tag(0)
                Text("居中").tag(1)
                Text("靠右").tag(2)
            }.pickerStyle(.segmented)
            row("标题大小（相对正文）", \.titleFontSizeOffset, ReaderTypographyLimits.titleFontSizeOffset)
            row("标题字距", \.titleWordSpacing, ReaderTypographyLimits.wordSpacing, step: 0.5)
            row("标题行距", \.titleLineSpacing, 0...24)
            row("标题段距", \.titleParagraphSpacing, 0...28)
            row("标题字重", \.titleFontWeight, 0...6)
            sectionTitle("页内信息")
            Group {
                pageInfoToggle("显示章节页进度", $preferences.showChapterProgress, id: "showChapterProgress")
                pageInfoToggle("显示全书百分比进度", $preferences.showBookProgress, id: "showBookProgress")
                pageInfoToggle("显示时间", $preferences.showTime, id: "showTime")
                pageInfoToggle("显示电池", $preferences.showBatteryView, id: "showBatteryView")
                pageInfoToggle("显示电池电量", $preferences.showBatteryLabel, id: "showBatteryLabel")
            }
            sectionTitle("系统状态栏")
            ReaderStatusBarSettings()
            Text("控制系统时间、信号和电量，与上方的页内信息开关独立。")
                .appChromeFont(size: 11)
                .foregroundStyle(ReadingChromeStyle.onChrome(0.5))
                .padding(.top, 6)
        }
        // Classic chrome stays dark even over a light reading background.
        // Keep native picker labels legible without changing the system bar.
        .environment(\.colorScheme, AppSkinBehavior.active.readerFollowsThemeColorScheme ? inheritedScheme : .dark)
        .premiumPaywallSheet(feature: $paywallFeature)
        .alert("对话高亮", isPresented: Binding(get: { premiumMessage != nil }, set: { if !$0 { premiumMessage = nil } })) {
            Button("确定", role: .cancel) { premiumMessage = nil }
        } message: { Text(premiumMessage ?? "") }
    }

    private var dialogueHighlightUpgrade: some View {
        Button {
            Task {
                do { try await PremiumGate.current?.requireResolved(.dialogueHighlight) }
                catch is CancellationError {}
                catch let required as PremiumRequiredError { paywallFeature = required.feature }
                catch { premiumMessage = error.localizedDescription }
            }
        } label: {
            HStack {
                Text("对话高亮")
                    .appChromeFont(size: 14, weight: .medium)
                    .foregroundStyle(ReadingChromeStyle.onChrome(0.88))
                Spacer()
                PremiumFeatureBadge()
            }
            .frame(minHeight: AppControlMetrics.minimumTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("reader.dialogueHighlight.pro")
    }

    private func pageInfoToggle(_ title: String, _ value: Binding<Bool>, id: String) -> some View {
        Toggle(title, isOn: value)
            .toggleStyle(.switch)
            .tint(ReaderSettingsStyle.accent)
            .appChromeFont(size: 14)
            .foregroundStyle(ReadingChromeStyle.onChrome(0.88))
            .padding(.vertical, 6)
            .accessibilityIdentifier("reader.pageInfo.\(id)")
    }

    /// 经典 / 精排即时切换：重新分页，阅读位置按 UTF-16 锚点保留。
    private var typesetStylePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ForEach(ReaderTypesetStyle.allCases) { style in
                    let selected = preferences.typesetStyle == style
                    Button {
                        guard !selected else { return }
                        AppHaptics.selection()
                        preferences.typesetStyle = style
                    } label: {
                        Text(style.title)
                            .appChromeFont(size: 14, weight: selected ? .semibold : .regular)
                            .foregroundStyle(selected ? ReadingChromeStyle.accent : ReadingChromeStyle.onChrome(0.75))
                            .frame(maxWidth: .infinity)
                            .frame(height: 36)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(selected ? ReadingChromeStyle.accent.opacity(0.14) : ReadingChromeStyle.wellFill)
                            )
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(selected ? ReadingChromeStyle.accent.opacity(0.6) : Color.clear, lineWidth: 1)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? [.isSelected] : [])
                    .accessibilityIdentifier("reader.typesetStyle.\(style.rawValue)")
                }
            }
            Text(preferences.typesetStyle.detail)
                .appChromeFont(size: 11)
                .foregroundStyle(ReadingChromeStyle.onChrome(0.5))
        }
        .padding(.bottom, 4)
        .animation(AppMotion.fast, value: preferences.typesetStyle)
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .appChromeFont(size: 13, weight: .medium)
            .foregroundStyle(ReadingChromeStyle.onChrome(0.6))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 16)
            .padding(.bottom, 6)
    }

    private func row(_ title: String, _ keyPath: ReferenceWritableKeyPath<ReaderPreferencesStore, Double>,
                     _ range: ClosedRange<Double>, step: Double = 1) -> some View {
        ReaderTypographyStepperRow(title: title, value: preferences[keyPath: keyPath], range: range, step: step,
            onCommit: { preferences[keyPath: keyPath] = $0 }, onEditingChanged: preferences.setTypographyEditing)
            .overlay(alignment: .bottom) { ReaderSettingsDivider() }
    }
}

/// 小说页眉与漫画章节信息共用的可访问设置控件。
struct ReaderHeaderTypographyControls: View {
    @Binding var fontSize: Double
    @Binding var fontWeight: Double
    var title = "页眉章节标题"

    var body: some View {
        Stepper("\(title)字号：\(Int(ReaderPageHeaderStyle(fontSize: fontSize).fontSize))",
                value: $fontSize, in: ReaderPageHeaderStyle.fontSizeRange, step: 1)
            .accessibilityIdentifier("reader.header.fontSize")
        Picker("\(title)字重", selection: $fontWeight) {
            ForEach(-3...5, id: \.self) { weight in
                Text(ReaderFontWeightResolver.weightDescription(for: Double(weight))).tag(Double(weight))
            }
        }
        .accessibilityIdentifier("reader.header.fontWeight")
    }
}
