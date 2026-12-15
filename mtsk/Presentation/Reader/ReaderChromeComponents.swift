//
//  ReaderChromeComponents.swift
//  mtsk
//
//  阅读器 chrome 共享组件（文字 / 漫画共用；自 ReaderView 纯移动，零逻辑改动）。
//

import SwiftUI

/// 仅当提供标识时才附加（保持旧调用方行为不变）。
extension View {
    @ViewBuilder
    func optionalAccessibilityIdentifier(_ id: String?) -> some View {
        if let id {
            accessibilityIdentifier(id)
        } else {
            self
        }
    }
}

struct ReaderBottomToolbarButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let title: String
    let assetName: String
    let selectedAssetName: String
    let isSelected: Bool
    let accent: Color
    let animation: Animation
    let action: () -> Void
    /// Optional stable accessibility target for UI automation and cross-screen callers.
    var accessibilityID: String? = nil

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerChrome.isInk {
            inkBody
        } else {
            classicBody
        }
    }

    /// 新版：线性 SF 图标 + 小字；选中时图标落在一枚朱砂浅底胶囊里。
    private var inkBody: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Group {
                    if let symbol = InkReader.symbol(forAsset: assetName) {
                        Image(systemName: symbol)
                            .font(.system(size: 18, weight: isSelected ? .semibold : .regular))
                    } else {
                        Image(isSelected ? selectedAssetName : assetName)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 24, height: 24)
                    }
                }
                .frame(width: 48, height: 28)
                .background(
                    Capsule(style: .continuous)
                        .fill(InkReader.accentSoft)
                        .opacity(isSelected ? 1 : 0)
                        .scaleEffect(isSelected ? 1 : 0.6)
                )
                Text(title)
                    .appChromeFont(size: 11, weight: isSelected ? .semibold : .regular)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(isSelected ? InkReader.accent : InkReader.secondary)
            .animation(reduceMotion ? nil : InkReader.selectSpring, value: isSelected)
            .contentShape(Rectangle())
        }
        .buttonStyle(InkReaderPressStyle())
        .frame(maxWidth: .infinity, minHeight: ReadingChromeStyle.toolbarHeight)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .optionalAccessibilityIdentifier(accessibilityID)
    }

    private var classicBody: some View {
        Button(action: action) {
            VStack(spacing: 2) {
                Image(isSelected ? selectedAssetName : assetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 30, height: 30)
                Text(title)
                    .appChromeFont(size: 11.5)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(isSelected ? accent : ReadingChromeStyle.iconTint)
            .background(alignment: .bottom) {
                Capsule()
                    .fill(accent.opacity(isSelected ? 0.92 : 0))
                    .frame(width: isSelected ? 18 : 4, height: 2)
                    .padding(.bottom, 2)
                    .animation(animation, value: isSelected)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(ReaderToolbarButtonStyle())
        .frame(maxWidth: .infinity, minHeight: ReadingChromeStyle.toolbarHeight)
        .accessibilityLabel(title)
        .optionalAccessibilityIdentifier(accessibilityID)
    }
}

struct ReaderBottomToolbar: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        let assetName: String
        let selectedAssetName: String
        let isSelected: Bool
        let action: () -> Void
        /// Optional stable accessibility target for UI automation and cross-screen callers.
        var accessibilityID: String? = nil
    }

    let items: [Item]
    let accent: Color
    let animation: Animation

    var body: some View {
        HStack(spacing: 0) {
            ForEach(items) { item in
                ReaderBottomToolbarButton(
                    title: item.title,
                    assetName: item.assetName,
                    selectedAssetName: item.selectedAssetName,
                    isSelected: item.isSelected,
                    accent: accent,
                    animation: animation,
                    action: item.action,
                    accessibilityID: item.accessibilityID
                )
            }
        }
        .frame(height: ReadingChromeStyle.toolbarHeight)
    }
}

struct ReaderBottomChapterStepper: View {
    let canGoPrevious: Bool
    let canGoNext: Bool
    let progress: Double
    let currentPage: Int
    let totalPages: Int
    let onPrevious: () -> Void
    let onNext: () -> Void
    let onScrub: (Double) -> Void
    var previousTitle: String = "上一章"
    var nextTitle: String = "下一章"

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerChrome.isInk {
            inkBody
        } else {
            classicBody
        }
    }

    /// 新版：没有凹槽分隔，两端是带箭头的轻按钮，中间细进度条。
    private var inkBody: some View {
        HStack(spacing: 4) {
            inkStepButton(previousTitle, systemImage: "chevron.left", leading: true,
                          isEnabled: canGoPrevious, action: onPrevious)
            ReaderToolbarProgressSlider(
                progress: progress,
                isEnabled: totalPages > 1,
                currentPage: currentPage,
                totalPages: totalPages,
                onChange: onScrub
            )
            .padding(.horizontal, 6)
            inkStepButton(nextTitle, systemImage: "chevron.right", leading: false,
                          isEnabled: canGoNext, action: onNext)
        }
        .padding(.horizontal, 6)
    }

    private func inkStepButton(_ title: String, systemImage: String, leading: Bool,
                               isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if leading { Image(systemName: systemImage).font(.system(size: 11, weight: .bold)) }
                Text(title).appChromeFont(size: 13.5, weight: .medium)
                if !leading { Image(systemName: systemImage).font(.system(size: 11, weight: .bold)) }
            }
            .foregroundStyle(isEnabled ? InkReader.text.opacity(0.86) : InkReader.tertiary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background(Capsule(style: .continuous).fill(InkReader.fill).opacity(isEnabled ? 1 : 0.5))
            .frame(height: ReadingChromeStyle.stepperHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(InkReaderPressStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(title)
    }

    private var classicBody: some View {
        HStack(spacing: 0) {
            stepButton(previousTitle, isEnabled: canGoPrevious, action: onPrevious)
            ReaderStepperDivider()
            ReaderToolbarProgressSlider(
                progress: progress,
                isEnabled: totalPages > 1,
                currentPage: currentPage,
                totalPages: totalPages,
                onChange: onScrub
            )
            .padding(.horizontal, 14)
            ReaderStepperDivider()
            stepButton(nextTitle, isEnabled: canGoNext, action: onNext)
        }
    }

    private func stepButton(_ title: String, isEnabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .appChromeFont(size: 15)
                .foregroundStyle(isEnabled ? ReadingChromeStyle.iconTint : .white.opacity(0.25))
                .frame(width: 66, height: ReadingChromeStyle.stepperHeight)
        }
        .disabled(!isEnabled)
        .contentShape(Rectangle())
        .accessibilityLabel(title)
    }
}

struct ReaderToolbarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(AppMotion.fast, value: configuration.isPressed)
    }
}

struct ReaderAssetButtonStyle: ButtonStyle {
    let highlightedAssetName: String
    let imageSize: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0 : 1)
            .overlay {
                if configuration.isPressed {
                    Image(highlightedAssetName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: imageSize, height: imageSize)
                }
            }
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(AppMotion.fast, value: configuration.isPressed)
    }
}

struct ReaderToolbarProgressSlider: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let progress: Double
    let isEnabled: Bool
    let currentPage: Int
    let totalPages: Int
    let onChange: (Double) -> Void
    @State private var isDragging: Bool = false

    var body: some View {
        sliderBody
            .frame(height: 36)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("阅读进度")
            .accessibilityValue("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
            .accessibilityHint(isEnabled ? "上下轻扫调整阅读进度" : "当前章节尚未加载完成")
            .accessibilityAdjustableAction { direction in
                guard isEnabled else { return }
                let step = 0.05
                switch direction {
                case .increment:
                    onChange(min(1, progress + step))
                case .decrement:
                    onChange(max(0, progress - step))
                @unknown default:
                    break
                }
            }
    }

    @ViewBuilder
    private var sliderBody: some View {
        if AppSkinLayout.active.readerChrome.isInk {
            inkSlider
        } else {
            classicSlider
        }
    }

    /// 新版：4pt 细轨道 + 朱砂进度 + 白色圆钮；拖动时圆钮放大，上方浮出墨玻璃页码气泡。
    private var inkSlider: some View {
        GeometryReader { proxy in
            let thumbSize: CGFloat = 20
            let trackWidth = max(proxy.size.width - thumbSize, 1)
            let clampedProgress = min(max(progress, 0), 1)
            let thumbX = thumbSize / 2 + trackWidth * clampedProgress
            ZStack(alignment: .leading) {
                if isDragging && totalPages > 0 {
                    let pageNum = min(currentPage + 1, max(totalPages, 1))
                    let percent = Int((clampedProgress * 100).rounded())
                    HStack(spacing: 6) {
                        Text("\(pageNum) / \(max(totalPages, 1))")
                            .appChromeFont(size: 13, weight: .semibold)
                            .monospacedDigit()
                            .foregroundStyle(InkReader.text)
                        Text("\(percent)%")
                            .appChromeFont(size: 12, weight: .medium)
                            .monospacedDigit()
                            .foregroundStyle(InkReader.accent)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .inkGlass(Capsule(style: .continuous))
                    .position(x: min(max(thumbX, 60), proxy.size.width - 60), y: -26)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.85, anchor: .bottom).combined(with: .opacity))
                }

                Capsule()
                    .fill(InkReader.fillStrong)
                    .frame(height: 4)
                    .padding(.horizontal, thumbSize / 2)

                Capsule()
                    .fill(LinearGradient(colors: [InkReader.accent.opacity(0.85), InkReader.accent],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(trackWidth * clampedProgress, 0), height: 4)
                    .padding(.leading, thumbSize / 2)

                Circle()
                    .fill(Color.white)
                    .frame(width: thumbSize, height: thumbSize)
                    .shadow(color: .black.opacity(0.35), radius: 4, x: 0, y: 2)
                    .overlay(Circle().fill(InkReader.accent).frame(width: 6, height: 6).opacity(isDragging ? 1 : 0))
                    .scaleEffect(isDragging && !reduceMotion ? 1.25 : 1)
                    .position(x: thumbX, y: proxy.size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard isEnabled else { return }
                        if !isDragging {
                            AppHaptics.selection()
                            withAnimation(reduceMotion ? nil : InkReader.selectSpring) { isDragging = true }
                        }
                        let adjustedX = min(max(value.location.x - thumbSize / 2, 0), trackWidth)
                        onChange(adjustedX / trackWidth)
                    }
                    .onEnded { _ in
                        withAnimation(reduceMotion ? nil : InkReader.selectSpring) { isDragging = false }
                    }
            )
            .opacity(isEnabled ? 1 : 0.45)
        }
    }

    private var classicSlider: some View {
        GeometryReader { proxy in
            let thumbSize: CGFloat = 26
            let trackWidth = max(proxy.size.width - thumbSize, 1)
            let clampedProgress = min(max(progress, 0), 1)
            let thumbX = thumbSize / 2 + trackWidth * clampedProgress
            ZStack(alignment: .leading) {
                // 拖拽浮动气泡提示 (香色闺阁 1:1 resetPageSliderTip 动效)
                if isDragging && totalPages > 0 {
                    let pageNum = min(currentPage + 1, max(totalPages, 1))
                    let percent = Int((clampedProgress * 100).rounded())
                    Text("第 \(pageNum)/\(max(totalPages, 1)) 页  (\(percent)%)")
                        .appChromeFont(size: 13, weight: .semibold)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color.black.opacity(0.88))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
                                )
                                .shadow(color: Color.black.opacity(0.55), radius: 5, x: 0, y: 2)
                        )
                        .position(x: min(max(thumbX, 55), proxy.size.width - 55), y: -22)
                        .transition(.opacity)
                }

                Capsule()
                    .fill(Color.black.opacity(0.36))
                    .frame(height: 8)
                    .overlay(
                        Capsule()
                            .stroke(ReadingChromeStyle.hairline, lineWidth: 1)
                    )
                    .shadow(color: ReadingChromeStyle.hairline, radius: 0, y: -1)
                    .shadow(color: Color.black.opacity(0.46), radius: 0, y: 1)
                    .padding(.horizontal, thumbSize / 2)

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.76, green: 0.22, blue: 0.15),
                                Color(red: 0.57, green: 0.13, blue: 0.10)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: max(trackWidth * clampedProgress, 0), height: 6)
                    .padding(.leading, thumbSize / 2)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.38, green: 0.38, blue: 0.38),
                                Color(red: 0.22, green: 0.22, blue: 0.22)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .frame(width: thumbSize, height: thumbSize)
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.13), lineWidth: 1)
                    )
                    .shadow(color: Color.black.opacity(0.58), radius: 3, x: 0, y: 2)
                    .position(x: thumbX, y: proxy.size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard isEnabled else { return }
                        if !isDragging {
                            withAnimation(AppMotion.fast) { isDragging = true }
                        }
                        let adjustedX = min(max(value.location.x - thumbSize / 2, 0), trackWidth)
                        onChange(adjustedX / trackWidth)
                    }
                    .onEnded { _ in
                        withAnimation(AppMotion.standard) { isDragging = false }
                    }
            )
            .opacity(isEnabled ? 1 : 0.45)
        }
    }
}


/// 步进行里的竖向分隔：暗线 + 一像素高光（香色底栏的凹槽感）。
struct ReaderStepperDivider: View {
    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(Color.black.opacity(0.45)).frame(width: 1)
            Rectangle().fill(ReadingChromeStyle.hairline).frame(width: 0.5)
        }
        .frame(height: ReadingChromeStyle.stepperHeight)
        .accessibilityHidden(true)
    }
}

/// 正文右侧的悬浮圆钮（香色：段评、夜间）。只在工具栏可见且没有面板时出现。
struct ReaderFloatingActionColumn: View {
    struct Item: Identifiable {
        let id: String
        let systemImage: String
        let accessibilityLabel: String
        let action: () -> Void
    }

    let items: [Item]

    var body: some View {
        VStack(spacing: AppSpacing.large) {
            ForEach(items) { item in
                ReaderFloatingCircleButton(
                    systemImage: item.systemImage,
                    accessibilityLabel: item.accessibilityLabel,
                    action: item.action
                )
                .accessibilityIdentifier("reader.floating.\(item.id)")
            }
        }
    }
}

/// 纸墨：深灰实心圆、白字；灯下：一枚纸色圆片、墨色字、发丝描边，和正文同一张纸。
private struct FloatingCircleFace: ViewModifier {
    let paper: Bool
    func body(content: Content) -> some View {
        if paper {
            content
                .foregroundStyle(InkReader.text)
                .frame(width: 48, height: 48)
                .background(Circle().fill(InkReader.glassTint))
                .overlay(Circle().strokeBorder(InkChrome.rim, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.08), radius: 8, x: 0, y: 3)
        } else {
            content
                .foregroundStyle(InkReader.text)
                .frame(width: 52, height: 52)
                .background(Circle().fill(InkReader.glassTint))
                .overlay(Circle().strokeBorder(InkChrome.rim, lineWidth: 0.5))
                .shadow(color: .black.opacity(0.14), radius: 8, x: 0, y: 3)
        }
    }
}

struct ReaderFloatingCircleButton: View {
    let systemImage: String
    let accessibilityLabel: String
    let action: () -> Void

    @ViewBuilder
    var body: some View {
        if AppSkinLayout.active.readerChrome.isInk {
            // 新版（微信读书式）：深灰实心大圆钮、白色字形；听书直接写「听」。
            Button(action: action) {
                Group {
                    if systemImage == "headphones" {
                        Text("听").font(.system(size: 22, weight: .medium))
                    } else {
                        Image(systemName: systemImage).font(.system(size: 19, weight: .medium))
                    }
                }
                .modifier(FloatingCircleFace(paper: ReaderChromeAppearanceKind.active.usesPaperFloatingButtons))
                .frame(width: 56, height: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(InkReaderPressStyle())
            .accessibilityLabel(accessibilityLabel)
        } else {
            classicBody
        }
    }

    private var classicBody: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .appChromeFont(size: 18, weight: .regular)
                .foregroundStyle(Color.white.opacity(0.78))
                .frame(width: ReadingChromeStyle.floatingButtonSize, height: ReadingChromeStyle.floatingButtonSize)
                .background(ReadingChromeStyle.floatingButtonBackground, in: Circle())
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(ReaderToolbarButtonStyle())
        .accessibilityLabel(accessibilityLabel)
    }
}

/// 对标香色原生 WKJBatteryView 的自绘电池小部件。
/// 精确规格：外框 19x9pt，边框 0.9pt，圆角 1.8pt；正极凸起 1.6x4.2pt；内部电量填充 16x6.2pt。
struct WKJBatteryView: View {
    let level: Double
    let tintColor: Color

    var body: some View {
        HStack(spacing: 1.2) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                    .stroke(tintColor, lineWidth: 0.9)
                    .frame(width: 19, height: 9)
                RoundedRectangle(cornerRadius: 0.9, style: .continuous)
                    .fill(tintColor)
                    .frame(width: max(1.5, 16 * CGFloat(max(0, min(1, level)))), height: 6.2)
                    .padding(.leading, 1.4)
            }
            RoundedRectangle(cornerRadius: 0.6, style: .continuous)
                .fill(tintColor)
                .frame(width: 1.6, height: 4.2)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("电池电量")
        .accessibilityValue("\(Int((max(0, min(1, level)) * 100).rounded()))%")
    }
}
