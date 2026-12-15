import SwiftUI
import UIKit

/// 新版「纸墨」阅读器外围：随阅读主题明暗变化的玻璃（浅色主题纸色、夜间主题墨色），
/// 悬浮圆角卡片，朱砂强调。
///
/// 只在纸墨阅读器外框（`AppSkinLayout.readerChrome == .ink`）里使用；经典阅读器外围走原有组件与色板，不读这里。
/// 阅读器已把整棵视图的 colorScheme 设成阅读主题的日夜，这里的颜色都是动态色。
enum InkReader {
    // MARK: - 色彩（动态）

    /// 玻璃上叠的底色。
    static var glassTint: Color { InkChrome.glassTint }
    static var text: Color { ReadingChromeStyle.onChrome(0.92) }
    static var secondary: Color { ReadingChromeStyle.onChrome(0.56) }
    static var tertiary: Color { ReadingChromeStyle.onChrome(0.32) }
    /// 卡片内的控件底。
    static var fill: Color { ReadingChromeStyle.onChrome(0.06) }
    static var fillStrong: Color { ReadingChromeStyle.onChrome(0.11) }
    static var hairline: Color { ReadingChromeStyle.onChrome(0.08) }
    static var accent: Color { InkPaper.accent }
    static let accentSoft = Color(uiColor: UIColor { traits in
        UIColor(red: 219.0 / 255.0, green: 89.0 / 255.0, blue: 60.0 / 255.0,
                alpha: traits.userInterfaceStyle == .dark ? 0.24 : 0.13)
    })

    // MARK: - 尺寸

    /// 悬浮卡片离屏幕边缘的距离。
    static let cardInset: CGFloat = 10
    static let cardRadius: CGFloat = 26
    /// 面板卡片与底部工具卡片之间的间隙。
    static let stackGap: CGFloat = 8

    // MARK: - 动效

    static let pressSpring = Animation.spring(response: 0.28, dampingFraction: 0.72)
    static let selectSpring = Animation.spring(response: 0.36, dampingFraction: 0.78)

    /// 底栏旧图片图标 → 新版 SF Symbols（文字、漫画、本地阅读器共用）。没有映射的回落到原图片。
    static func symbol(forAsset asset: String) -> String? {
        switch asset {
        case "target_mulu", "target_mulu_hl": return "list.bullet"
        case "target_yudu", "target_yudu_hl": return "arrow.down.circle"
        case "target_zihao", "target_zihao_hl": return "textformat.size"
        case "target_shuaxin", "target_shuaxin_hl": return "arrow.triangle.2.circlepath"
        case "target_fanye", "target_fanye_hl": return "book.pages"
        default: return nil
        }
    }
}

extension View {
    /// 玻璃底：系统毛玻璃（随明暗）+ 纸色/墨色底 + 一圈极细高光 + 柔和投影。
    /// 灯下不用毛玻璃：一张几乎不透明的纸，发丝描边，投影很淡。
    func inkGlass<S: InsettableShape>(_ shape: S, shadow: Bool = true) -> some View {
        let appearance = ReaderChromeAppearanceKind.active
        return background {
            ZStack {
                if !appearance.usesOpaquePaperGlass { shape.fill(.ultraThinMaterial) }
                shape.fill(InkReader.glassTint)
                shape.strokeBorder(InkChrome.rim, lineWidth: appearance.glassRimWidth)
            }
            .shadow(color: .black.opacity(shadow ? appearance.glassShadowOpacity : 0),
                    radius: appearance.glassShadowRadius, x: 0, y: appearance.glassShadowY)
        }
    }
}

/// 新版阅读器里所有可点控件的按压：轻微缩小 + 变暗，松手弹回。
struct InkReaderPressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        // 灯下按下只变淡，不缩放。
        let appearance = ReaderChromeAppearanceKind.active
        return configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion && appearance.scalesWhenPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? appearance.pressedOpacity : 1)
            .animation(reduceMotion ? nil : (configuration.isPressed ? .easeOut(duration: 0.08) : InkReader.pressSpring),
                       value: configuration.isPressed)
    }
}

/// 新版面板里的分组卡片底。
struct InkReaderSection<Content: View>: View {
    var title: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .appChromeFont(size: 12.5, weight: .semibold)
                    .foregroundStyle(InkReader.secondary)
                    .padding(.leading, 4)
            }
            content
        }
    }
}

/// 新版分段控件（深色）：一条圆角轨道，选中段浮起一枚浅色滑块。
struct InkReaderSegmented<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    let selection: Value
    let onSelect: (Value) -> Void

    @Namespace private var thumb
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.value) { option in
                let isSelected = option.value == selection
                Button {
                    guard !isSelected else { return }
                    AppHaptics.selection()
                    withAnimation(reduceMotion ? nil : InkReader.selectSpring) { onSelect(option.value) }
                } label: {
                    Text(option.title)
                        .appChromeFont(size: 14.5, weight: isSelected ? .semibold : .regular)
                        .foregroundStyle(isSelected ? InkReader.text : InkReader.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(InkReader.fillStrong)
                                    .padding(3)
                                    .matchedGeometryEffect(id: "thumb", in: thumb)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(InkReader.fill))
    }
}

/// 阅读器二级面板外壳：经典铺实色底；新版和底栏连成一整张纸（微信读书式），
/// 只有上沿是圆角，向上投一点柔影。
struct InkPanelCardShell: ViewModifier {
    func body(content: Content) -> some View {
        if ReaderChromeAppearanceKind.active.usesInkLayout {
            content
                .background(InkChrome.paperBar)
                .clipShape(InkTopRoundedShape(radius: ReaderChromeAppearanceKind.active.panelCornerRadius))
                .shadow(color: .black.opacity(ReaderChromeAppearanceKind.active.panelShadowOpacity),
                        radius: 16, x: 0, y: -4)
        } else {
            content
                .background(ReaderSettingsStyle.panelBackground)
        }
    }
}

// MARK: - 微信读书式胶囊滑条

/// 一整条圆角轨道，两端是小字标签（如「A … A」「小 … 大」），中间一枚白色圆钮写着当前值。
/// `commitsOnRelease` 为真时拖动只更新圆钮上的显示，松手才写回绑定——字号、边距、行距
/// 一改就要整章重新分页，逐帧写回会卡顿。
struct InkCapsuleSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    let leading: AnyView
    let trailing: AnyView
    /// 圆钮上的文字；nil 时显示当前数值。
    var thumbTitle: String? = nil
    var commitsOnRelease = true
    var accessibilityLabel: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragValue: Double?
    private let height: CGFloat = 46
    private let thumb: CGFloat = 40

    private var shown: Double { dragValue ?? value }

    var body: some View {
        GeometryReader { proxy in
            let usable = max(proxy.size.width - thumb - 6, 1)
            let fraction = (min(max(shown, range.lowerBound), range.upperBound) - range.lowerBound)
                / max(range.upperBound - range.lowerBound, 0.0001)
            ZStack(alignment: .leading) {
                Capsule(style: .continuous).fill(InkReader.fill)
                HStack {
                    leading
                    Spacer()
                    trailing
                }
                .foregroundStyle(InkReader.secondary)
                .padding(.horizontal, 18)
                Text(thumbTitle ?? "\(Int(shown.rounded()))")
                    .appChromeFont(size: thumbTitle == nil ? 15 : 13, weight: .semibold)
                    .monospacedDigit()
                    .foregroundStyle(ReadingChromeStyle.onChrome(0.88))
                    .frame(width: thumb, height: thumb)
                    .background(Circle().fill(InkChrome.thumb))
                    .shadow(color: .black.opacity(0.12), radius: 5, x: 0, y: 2)
                    .scaleEffect(dragValue == nil || reduceMotion ? 1 : 1.08)
                    .offset(x: 3 + usable * fraction)
                    .animation(reduceMotion ? nil : InkReader.pressSpring, value: dragValue == nil)
            }
            .contentShape(Capsule())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let raw = range.lowerBound + Double((gesture.location.x - thumb / 2 - 3) / usable)
                            * (range.upperBound - range.lowerBound)
                        let stepped = InkSliderValuePolicy.stepped(raw, in: range, step: step)
                        if stepped != dragValue { AppHaptics.selection() }
                        dragValue = stepped
                        if !commitsOnRelease { value = stepped }
                    }
                    .onEnded { _ in
                        if let dragValue, dragValue != value { value = dragValue }
                        dragValue = nil
                    }
            )
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue("\(Int(value.rounded()))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = InkSliderValuePolicy.stepped(value + step, in: range, step: step)
            case .decrement: value = InkSliderValuePolicy.stepped(value - step, in: range, step: step)
            @unknown default: break
            }
        }
    }
}

/// Clamp after snapping too: fractional steps can otherwise round past an endpoint.
enum InkSliderValuePolicy {
    static func stepped(_ raw: Double, in range: ClosedRange<Double>, step: Double) -> Double {
        let clamped = ReaderTypographyLimits.clamped(raw, to: range)
        guard step.isFinite, step > 0 else { return clamped }
        let snapped = range.lowerBound + ((clamped - range.lowerBound) / step).rounded() * step
        return ReaderTypographyLimits.clamped(snapped, to: range)
    }
}

extension InkChrome {
    /// 胶囊滑条的圆钮：浅色主题纯白、深色主题浅墨灰。
    static let thumb = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.32, alpha: 1)
            : .white
    })
}

/// 新版阅读器底栏里的一个纯图标按钮（微信读书式，无文字）；选中时朱砂色。
struct InkReaderBarIcon: View {
    let systemImage: String?
    var text: String? = nil
    let accessibilityLabel: String
    var accessibilityID: String? = nil
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button {
            AppHaptics.light()
            action()
        } label: {
            Group {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: ReaderChromeAppearanceKind.active.barIconSize,
                                      weight: ReaderChromeAppearanceKind.active.barIconWeight))
                } else if let text {
                    Text(text)
                        .appChromeFont(size: 25, weight: .regular)
                }
            }
            .foregroundStyle(isSelected ? InkReader.accent : ReadingChromeStyle.onChrome(0.78))
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(InkReaderPressStyle())
        .accessibilityLabel(accessibilityLabel)
        // 与经典底栏一致：标识就是按钮名（UI 测试按「设置」「目录」查找）。
        .accessibilityIdentifier(accessibilityID ?? accessibilityLabel)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// 只有上面两个角是圆角的矩形（面板与底栏连成一片时用）。
struct InkTopRoundedShape: Shape {
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: rect, byRoundingCorners: [.topLeft, .topRight],
                          cornerRadii: CGSize(width: radius, height: radius)).cgPath)
    }
}
