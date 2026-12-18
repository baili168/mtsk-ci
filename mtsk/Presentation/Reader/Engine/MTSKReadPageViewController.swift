//
//  MTSKReadPageViewController.swift
//  mtsk
//
//  Ported from 香色闺阁 (TextRPageContainerPage).
//  Individual page view controller with CoreText canvas, header/footer widgets,
//  and selection magnifier/cursors.
//

import UIKit

public struct MTSKTextSlice: Equatable {
    public let attributedString: NSAttributedString
    public let sourceUTF16Range: NSRange

    public init(attributedString: NSAttributedString, sourceUTF16Range: NSRange) {
        self.attributedString = attributedString
        self.sourceUTF16Range = sourceUTF16Range
    }
}

public struct MTSKPageViewModel: Equatable {
    public let chapterIndex: Int
    public let chapterTitle: String
    public let titleMediaSource: String
    public let chapterID: String
    public let chapterURL: String
    public let sourceID: String
    public let pageIndex: Int
    public let totalPages: Int
    public let attributedString: NSAttributedString
    public let secondaryAttributedString: NSAttributedString? // iPad 双栏右侧文字
    public let sourceUTF16Range: NSRange
    public let secondarySourceUTF16Range: NSRange?
    /// 即使章末双栏页只有左半栏正文（`secondaryAttributedString == nil`），也保持双栏布局与中脊阴影。
    public let isDoubleColumnSpread: Bool
    /// 章首页（第一页）顶部的大号标题块；其它页为 nil。
    public let titleBlock: MTSKChapterTitleBlock?

    public init(
        chapterIndex: Int,
        chapterTitle: String,
        titleMediaSource: String = "",
        chapterID: String = "",
        chapterURL: String = "",
        sourceID: String = "",
        pageIndex: Int,
        totalPages: Int,
        attributedString: NSAttributedString,
        secondaryAttributedString: NSAttributedString? = nil,
        sourceUTF16Range: NSRange = NSRange(location: 0, length: 0),
        secondarySourceUTF16Range: NSRange? = nil,
        isDoubleColumnSpread: Bool? = nil,
        titleBlock: MTSKChapterTitleBlock? = nil
    ) {
        self.titleBlock = titleBlock
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.titleMediaSource = titleMediaSource
        self.chapterID = chapterID
        self.chapterURL = chapterURL
        self.sourceID = sourceID
        self.pageIndex = pageIndex
        self.totalPages = totalPages
        self.attributedString = attributedString
        self.secondaryAttributedString = secondaryAttributedString
        self.sourceUTF16Range = sourceUTF16Range
        self.secondarySourceUTF16Range = secondarySourceUTF16Range
        self.isDoubleColumnSpread = isDoubleColumnSpread ?? (secondaryAttributedString != nil)
    }
}

public protocol MTSKReadPageViewControllerDelegate: AnyObject {
    func pageViewControllerDidTapCenter(_ controller: MTSKReadPageViewController)
    func pageViewControllerDidTapPrevious(_ controller: MTSKReadPageViewController)
    func pageViewControllerDidTapNext(_ controller: MTSKReadPageViewController)
    func pageViewController(_ controller: MTSKReadPageViewController, didSelectText text: String)
    func pageViewController(_ controller: MTSKReadPageViewController, configureRole selection: ReaderRoleSelection)
    func pageViewController(_ controller: MTSKReadPageViewController, didPerformAction context: ReaderSelectionActionContext)
}

public extension MTSKReadPageViewControllerDelegate {
    func pageViewController(_ controller: MTSKReadPageViewController, configureRole selection: ReaderRoleSelection) {}
    func pageViewController(_ controller: MTSKReadPageViewController, didPerformAction context: ReaderSelectionActionContext) {}
}

public final class MTSKReadPageViewController: UIViewController, UIGestureRecognizerDelegate {
    public weak var delegate: MTSKReadPageViewControllerDelegate?
    var onInlineAction: ((String, String, String, String) -> Void)?
    private let titleMediaButton = ReaderInlineMediaButton()

    public var pageModel: MTSKPageViewModel? {
        didSet {
            applyPageModel()
        }
    }

    public var isDoubleColumn: Bool = false {
        didSet {
            guard oldValue != isDoubleColumn else { return }
            updateLayout()
        }
    }

    public var themeBackgroundColor: UIColor = .systemBackground {
        didSet {
            guard oldValue != themeBackgroundColor else { return }
            view.backgroundColor = themeBackgroundColor
            updateSpineGutterAppearance()
        }
    }

    var themeSubTextColor: UIColor? {
        didSet {
            guard oldValue != themeSubTextColor else { return }
            applyThemeTextColor()
        }
    }

    public var themeTextColor: UIColor = .label {
        didSet {
            guard oldValue != themeTextColor else { return }
            applyThemeTextColor()
        }
    }

    /// 页内信息可见性。六个开关的唯一真相来源，与 SwiftUI 外层状态栏共用同一份配置。
    public var pageInfoVisibility = ReaderPageInfoVisibility() {
        didSet {
            guard oldValue != pageInfoVisibility else { return }
            applyChromeContent()
        }
    }

    /// 页内挂件位置契约（相对页面边缘的绝对距离）。
    public var widgetInsets = ReaderPageWidgetInsets() {
        didSet {
            guard oldValue != widgetInsets else { return }
            view.setNeedsLayout()
        }
    }

    /// 当前全书章节数。属于**显示元数据**：目录变化时只刷新页脚百分比，
    /// 不重新排版正文、不动滚动位置。分页模型里不再固化这个值——相邻章节的
    /// 排版缓存因此不会带着旧分母复活。
    public var totalChapterCount: Int = 1 {
        didSet {
            guard oldValue != totalChapterCount else { return }
            applyChromeContent()
        }
    }

    /// 时钟与电量。由 SwiftUI 表层下发，本类不自起 timer、不读 UIDevice。
    public var pageInfoSnapshot = ReaderPageInfoSnapshot(clockText: "", batteryLevel: nil) {
        didSet {
            guard oldValue != pageInfoSnapshot else { return }
            applyChromeContent()
        }
    }

    // 页面边距与挂件位置
    var viewportLayout: ReaderViewportLayout? { didSet { viewIfLoaded?.setNeedsLayout() } }

    public var topMargin: CGFloat = 40
    public var bottomMargin: CGFloat = 40
    public var leftMargin: CGFloat = 20
    public var rightMargin: CGFloat = 20

    // 视图组件
    public let titleLabel = UILabel()
    /// 章首页正文顶部的大号标题（只在第一页出现）。
    private let chapterHeadingLabel = UILabel()
    public let textViewL = MTSKTextReadTV()
    public let textViewR = MTSKTextReadTV()

    public var speakingColor: UIColor = UIColor.systemOrange.withAlphaComponent(0.18) {
        didSet {
            guard oldValue != speakingColor else { return }
            textViewL.speakingColor = speakingColor
            textViewR.speakingColor = speakingColor
        }
    }

    // 底部状态栏挂件
    public let footerWidget = UIView()
    public let timeLabel = UILabel()
    public let progressLabel = UILabel()
    public let batteryLabel = UILabel()
    let batteryIndicator = MTSKBatteryIndicatorView()

    // 选词交互组件
    private var selectionOverlay: ReaderSelectionOverlayController?
    private var editingAnnotation: ReaderTextAnnotationItem?
    private var longPressGesture: UILongPressGestureRecognizer?
    private var longPressSettingObserver: NSObjectProtocol?

    /// 最近一次选词手势（长按/拖光标）结束的时间。九宫格点按已上移到容器，
    /// 用它排除“长按松手”被误判成一次点按翻页。
    static var lastSelectionGestureEnd = Date.distantPast

    private var currentActiveCanvas: MTSKTextReadTV?
    private var selectionAnchor: Int?
    private var isDraggingCursor = false
    private var draggingLeftCursor = false

    public override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        setupGestures()
        longPressSettingObserver = ReaderLongPressSelectionPreference.observe { [weak self] enabled in
            guard let self else { return }
            self.longPressGesture?.isEnabled = enabled
            if !enabled { self.clearSelection() }
        }
    }

    deinit {
        if let longPressSettingObserver {
            NotificationCenter.default.removeObserver(longPressSettingObserver)
        }
    }

    private func setupUI() {
        view.backgroundColor = themeBackgroundColor
        textViewL.speakingColor = speakingColor
        textViewR.speakingColor = speakingColor

        // 顶部章节标题
        titleLabel.font = pageInfoVisibility.headerStyle.font
        titleLabel.accessibilityIdentifier = "reader.page.title"
        view.addSubview(titleLabel)

        chapterHeadingLabel.numberOfLines = 0
        chapterHeadingLabel.accessibilityIdentifier = "reader.page.heading"
        chapterHeadingLabel.isHidden = true
        view.addSubview(chapterHeadingLabel)
        view.addSubview(titleMediaButton)
        titleMediaButton.onAction = { [weak self] action in
            guard let self, let model = self.pageModel else { return }
            self.onInlineAction?(action, model.sourceID, model.chapterURL, model.chapterTitle)
        }

        // 正文画布
        textViewL.accessibilityIdentifier = "reader.canvas.left"
        textViewR.accessibilityIdentifier = "reader.canvas.right"
        view.addSubview(textViewL)
        view.addSubview(textViewR)
        textViewR.isHidden = true

        // iPad 双栏书脊折痕阴影（仅在双栏模式下显示）
        spineGutterView.isUserInteractionEnabled = false
        spineGutterView.isHidden = true
        spineGutterView.accessibilityIdentifier = "reader.canvas.spine"
        spineGutterGradient.startPoint = CGPoint(x: 0, y: 0.5)
        spineGutterGradient.endPoint = CGPoint(x: 1, y: 0.5)
        spineGutterGradient.locations = [0, 0.42, 0.5, 0.58, 1]
        spineGutterView.layer.addSublayer(spineGutterGradient)
        view.addSubview(spineGutterView)
        updateSpineGutterAppearance()

        // 底部挂件
        footerWidget.backgroundColor = .clear
        view.addSubview(footerWidget)

        timeLabel.font = .systemFont(ofSize: 11, weight: .regular)
        footerWidget.addSubview(timeLabel)

        progressLabel.font = .systemFont(ofSize: 11, weight: .regular)
        // 分页模式下 SwiftUI 外层状态栏整体关闭，页内信息只此一份；UI 测试
        // 依赖这个标识读取进度，所以由阅读内核的页脚继续提供。
        progressLabel.accessibilityIdentifier = "reader.progress"
        footerWidget.addSubview(progressLabel)

        batteryLabel.font = .systemFont(ofSize: 11, weight: .regular)
        footerWidget.addSubview(batteryLabel)

        footerWidget.addSubview(batteryIndicator)

        applyThemeTextColor()

        // 选区浮层（左右水滴光标 + 放大镜 + 深色胶囊菜单）
        let overlay = ReaderSelectionOverlayController(hostView: view)
        overlay.onAction = { [weak self] action in
            self?.handleMenuAction(action)
        }
        selectionOverlay = overlay

        applyChromeContent()
    }

    private func applyThemeTextColor() {
        let color = themeSubTextColor ?? themeTextColor.withAlphaComponent(0.6)
        titleLabel.textColor = color
        chapterHeadingLabel.textColor = themeTextColor
        titleMediaButton.commentColor = color
        textViewL.inlineMediaColor = color
        textViewR.inlineMediaColor = color
        timeLabel.textColor = color
        progressLabel.textColor = color
        batteryLabel.textColor = color
        batteryIndicator.tint = color
    }


    /// 顶部标题与底部页脚的行高。页脚坐标依赖它，故作为常量单独声明。
    static let titleHeight = ReaderPageLayout.titleHeight
    static let footerHeight: CGFloat = 18

    private var cursorPanGesture: UIPanGestureRecognizer?

    private func setupGestures() {
        // 九宫格点按已上移到容器（翻页动画中页 VC 会被换下，挂在这里连续
        // 点按只有第一下有效）。本页只保留长按选词与光标拖拽。
        // 长按：选词与放大镜
        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handleLongPress(_:)))
        longPress.minimumPressDuration = 0.4
        longPress.delegate = self
        longPress.isEnabled = ReaderLongPressSelectionPreference.isEnabled
        view.addGestureRecognizer(longPress)
        self.longPressGesture = longPress

        // 拖拽手势：仅用于光标滑动选区（严格受限，严禁拦截正文翻页）
        let panGesture = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        panGesture.delegate = self
        view.addGestureRecognizer(panGesture)
        self.cursorPanGesture = panGesture
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !ReaderInlineMedia.isControlTouch(touch) && !(selectionOverlay?.isMenuTouch(touch) ?? false)
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        if gestureRecognizer === longPressGesture {
            return ReaderLongPressSelectionPreference.isEnabled
        }
        if gestureRecognizer == cursorPanGesture {
            // 必须在光标显示且触摸点在光标把手感应范围内时才允许触发，其余滑动均放行给翻页容器
            guard let overlay = selectionOverlay, overlay.isShowingCursors else { return false }
            let point = gestureRecognizer.location(in: view)
            return overlay.hitTestCursorHandle(at: point, radiusPadding: 30) != nil
        }
        return true
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateLayout()
    }

    private func updateLayout() {
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1 else { return }

        let layout = viewportLayout ?? ReaderViewportLayout(
            bounds: bounds, safeAreaInsets: ReaderViewportLayout.safeAreaInsets(in: view),
            horizontalPadding: leftMargin, topMargin: topMargin, bottomMargin: bottomMargin,
            widgetInsets: widgetInsets, visibility: pageInfoVisibility,
            allowsDoubleColumn: isDoubleColumn, fontSize: 20)
        let columnSize = viewportLayout?.columnSize ?? CGSize(
            width: isDoubleColumn ? (layout.body.width - ReaderViewportLayout.columnSpacing) / 2 : layout.body.width,
            height: layout.body.height)
        let headingHeight = pageInfoVisibility.showChapterTitle
            ? min(pageModel?.titleBlock?.height ?? 0, max(columnSize.height - 40, 0)) : 0
        // Keep the page geometry and any interactive title attachment even when
        // the chapter heading already displays the same text on this page.
        let showsHeader = pageInfoVisibility.showChapterTitle && !(titleLabel.text ?? "").isEmpty
        let repeatsHeading = headingHeight > 0 && pageModel?.titleBlock?.text == titleLabel.text
        titleLabel.isHidden = !showsHeader || repeatsHeading
        titleLabel.frame = layout.title

        titleMediaButton.isHidden = !showsHeader || titleMediaButton.media == nil
        if !titleMediaButton.isHidden, let media = titleMediaButton.media {
            let size = media.size(fontSize: CGFloat(pageInfoVisibility.headerStyle.fontSize), maxWidth: 44, maxHeight: layout.title.height)
            titleLabel.frame.size.width = max(0, titleLabel.frame.width - size.width - 6)
            let titleWidth = repeatsHeading ? 0 : min(titleLabel.frame.width, titleLabel.sizeThatFits(titleLabel.frame.size).width) + 6
            titleMediaButton.frame = CGRect(x: titleLabel.frame.minX + titleWidth, y: titleLabel.frame.midY - size.height / 2, width: size.width, height: size.height)
        }

        footerWidget.frame = layout.footer
        layoutFooterItems()

        // 章首页：标题块占掉正文顶部一段高度，正文整体下移（切页时第一页已按同样高度少排）。
        if let block = pageModel?.titleBlock, headingHeight > 0 {
            chapterHeadingLabel.attributedText = block.attributedText
            chapterHeadingLabel.isHidden = false
            chapterHeadingLabel.frame = CGRect(x: layout.body.minX, y: layout.body.minY, width: columnSize.width, height: headingHeight)
            chapterHeadingLabel.textColor = themeTextColor
        } else {
            chapterHeadingLabel.attributedText = nil
            chapterHeadingLabel.isHidden = true
        }
        textViewL.frame = CGRect(
            x: layout.body.minX,
            y: layout.body.minY + headingHeight,
            width: columnSize.width,
            height: columnSize.height - headingHeight
        )
        if isDoubleColumn {
            textViewR.frame = textViewL.frame.offsetBy(dx: columnSize.width + ReaderViewportLayout.columnSpacing, dy: 0)
            textViewR.isHidden = false
            let gutterWidth: CGFloat = 24
            spineGutterView.frame = CGRect(x: layout.body.midX - gutterWidth / 2, y: 0, width: gutterWidth, height: bounds.height)
            spineGutterGradient.frame = spineGutterView.bounds
            spineGutterView.isHidden = false
        } else {
            textViewR.frame = .zero
            textViewR.isHidden = true
            spineGutterView.isHidden = true
        }
    }

    private let spineGutterView = UIView()
    private let spineGutterGradient = CAGradientLayer()

    private func updateSpineGutterAppearance() {
        var white: CGFloat = 0.5
        var alpha: CGFloat = 1
        let resolved = themeBackgroundColor.resolvedColor(with: traitCollection)
        if !resolved.getWhite(&white, alpha: &alpha) {
            var r: CGFloat = 0.5, g: CGFloat = 0.5, b: CGFloat = 0.5
            if resolved.getRed(&r, green: &g, blue: &b, alpha: &alpha) {
                white = 0.299 * r + 0.587 * g + 0.114 * b
            }
        }
        let peakAlpha: CGFloat = white < 0.35 ? 0.28 : 0.09
        let midAlpha: CGFloat = white < 0.35 ? 0.12 : 0.035
        spineGutterGradient.colors = [
            UIColor.black.withAlphaComponent(0).cgColor,
            UIColor.black.withAlphaComponent(midAlpha).cgColor,
            UIColor.black.withAlphaComponent(peakAlpha).cgColor,
            UIColor.black.withAlphaComponent(midAlpha).cgColor,
            UIColor.black.withAlphaComponent(0).cgColor
        ]
    }

    private func applyPageModel() {
        guard let model = pageModel else {
            titleLabel.text = nil
            titleMediaButton.media = nil
            textViewL.onInlineAction = nil
            textViewR.onInlineAction = nil
            progressLabel.text = nil
            textViewL.attributedString = nil
            textViewR.attributedString = nil
            applyChromeContent()
            return
        }

        let action: (String) -> Void = { [weak self] script in self?.onInlineAction?(script, model.sourceID, model.chapterURL, model.chapterTitle) }
        textViewL.onInlineAction = action
        textViewR.onInlineAction = action
        titleMediaButton.media = ReaderInlineMedia.titleAttachment(model.titleMediaSource)
        textViewL.attributedString = model.attributedString
        if isDoubleColumn, let rightText = model.secondaryAttributedString {
            textViewR.attributedString = rightText
        } else {
            textViewR.attributedString = nil
        }

        clearSelection()
        applyChromeContent()
    }

    /// 按 `pageInfoVisibility` 重建页内标题与页脚。
    ///
    /// 这里是页内信息的唯一渲染点：每一项都严格跟随开关，关闭即不渲染、不占位，
    /// 不做任何兜底回退。分页模式下 SwiftUI 外层状态栏已整体关闭，因此不会有
    /// 第二套 UI 与这里重复。
    private func applyChromeContent() {
        let model = pageModel
        titleLabel.font = pageInfoVisibility.headerStyle.font
        viewIfLoaded?.setNeedsLayout()

        // updateLayout decides whether the heading actually fits. A clock or
        // battery refresh must not unhide a duplicate header between layouts.
        titleLabel.text = pageInfoVisibility.showChapterTitle ? model?.chapterTitle : nil
        if (titleLabel.text ?? "").isEmpty {
            titleLabel.isHidden = true
            titleMediaButton.isHidden = true
        }
        // The transition pool may keep an old first page visible until the next layout.
        if !pageInfoVisibility.showChapterTitle || model?.titleBlock == nil {
            chapterHeadingLabel.isHidden = true
            chapterHeadingLabel.attributedText = nil
            chapterHeadingLabel.frame = .zero
        }

        // 页脚右侧进度：章节页进度 / 全书百分比，两个开关都关则为空。
        // 两项都取自这一页自己的 model —— 阅读容器会为转场预加载目标页，
        // 目标页必须显示自己的页序与自己的百分比，而不是源页那一份。
        let chapterPageText = model.map {
            ReaderPageInfoText.chapterPage(pageIndex: $0.pageIndex, totalPages: $0.totalPages)
        } ?? ""
        let bookProgressText = model.map {
            ReaderPageInfoText.bookProgress(
                chapterIndex: $0.chapterIndex,
                pageIndex: $0.pageIndex,
                totalPages: $0.totalPages,
                chapterCount: totalChapterCount
            )
        } ?? ""
        let progressText = ReaderPageInfoText.progress(
            chapterPageText: chapterPageText,
            bookProgressText: bookProgressText,
            visibility: pageInfoVisibility
        )
        progressLabel.text = progressText.isEmpty ? nil : progressText
        progressLabel.isHidden = progressText.isEmpty

        // 页脚左侧：时间 / 电池图标 / 电量，三个独立开关。
        // 时钟与电量由 SwiftUI 表层下发（唯一来源），本类不自起 timer。
        if pageInfoVisibility.showTime, !pageInfoSnapshot.clockText.isEmpty {
            timeLabel.text = pageInfoSnapshot.clockText
            timeLabel.isHidden = false
        } else {
            timeLabel.text = nil
            timeLabel.isHidden = true
        }

        // 电量未知时不渲染图标与百分比：画一个 0% 的空电池比不画更容易误导。
        if let level = pageInfoSnapshot.batteryLevel {
            batteryIndicator.level = level
            batteryLabel.text = ReaderPageInfoText.batteryLevel(level)
        } else {
            batteryLabel.text = nil
        }

        batteryIndicator.isHidden = !pageInfoVisibility.showBattery || pageInfoSnapshot.batteryLevel == nil
        batteryLabel.isHidden = !pageInfoVisibility.showBatteryLevel
            || pageInfoSnapshot.batteryLevel == nil
            || (batteryLabel.text ?? "").isEmpty

        // 页脚全空时整块不渲染。
        footerWidget.isHidden = !pageInfoVisibility.showsFooter
            || (timeLabel.isHidden && batteryIndicator.isHidden && batteryLabel.isHidden && progressLabel.isHidden)

        view.setNeedsLayout()
    }

    /// 页脚从左到右排布当前可见的项：时间 → 电池图标 → 电量，进度靠右。
    /// 隐藏项不占位，因此任一项关闭后其余项会自然左移贴合。
    private func layoutFooterItems() {
        let rowHeight: CGFloat = 18
        let spacing: CGFloat = 6
        var cursorX: CGFloat = 0

        for item in [timeLabel, batteryIndicator, batteryLabel] as [UIView] where !item.isHidden {
            if cursorX > 0 { cursorX += spacing }
            if let label = item as? UILabel {
                label.sizeToFit()
                label.frame = CGRect(x: cursorX, y: 0, width: label.frame.width, height: rowHeight)
            } else {
                let size = item.intrinsicContentSize
                item.frame = CGRect(
                    x: cursorX,
                    y: (rowHeight - size.height) / 2,
                    width: size.width,
                    height: size.height
                )
            }
            cursorX = item.frame.maxX
        }

        progressLabel.sizeToFit()
        progressLabel.frame = CGRect(
            x: footerWidget.frame.width - progressLabel.frame.width,
            y: 0,
            width: progressLabel.frame.width,
            height: rowHeight
        )
    }

    // MARK: - 长按选词与放大镜 (Long Press & Loupe)

    @objc private func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard ReaderLongPressSelectionPreference.isEnabled else {
            gesture.isEnabled = false
            return
        }
        let point = gesture.location(in: view)
        let canvas = hitCanvas(at: point)

        switch gesture.state {
        case .began:
            guard let canvas, let frameRef = canvas.frameRef else { return }
            editingAnnotation = nil
            selectionOverlay?.hideMenu()
            currentActiveCanvas = canvas
            selectionAnchor = nil
            let canvasPoint = gesture.location(in: canvas)
            let fullString = canvas.attributedString?.string ?? ""

            if let hit = MTSKCoreTextUtil.shared.paragraphSelection(
                at: canvasPoint,
                in: frameRef,
                viewHeight: canvas.bounds.height,
                text: fullString,
                layout: canvas.laidOutLines
            ) {
                let range = MTSKCoreTextUtil.shared.trimmedSelectionRange(hit.range, in: fullString)
                selectionAnchor = hit.anchor
                canvas.selectedRange = range
                updateCursors(for: canvas, range: range)
                showMagnifier(at: point)
            }

        case .changed:
            if currentActiveCanvas?.selectedRange != nil {
                showMagnifier(at: point)
            }

        case .ended, .cancelled:
            if currentActiveCanvas?.selectedRange != nil {
                Self.lastSelectionGestureEnd = Date()
                hideMagnifier()
                showCustomMenu()
            } else {
                hideMagnifier()
            }

        default:
            break
        }
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: view)

        switch gesture.state {
        case .began:
            if let side = selectionOverlay?.hitTestCursorHandle(at: point, radiusPadding: 24) {
                isDraggingCursor = true
                draggingLeftCursor = (side == .left)
                editingAnnotation = nil
                selectionOverlay?.hideMenu()
            } else {
                isDraggingCursor = false
            }

        case .changed:
            guard isDraggingCursor, let canvas = currentActiveCanvas, let frameRef = canvas.frameRef,
                  let selectedRange = canvas.selectedRange else { return }
            let canvasPoint = gesture.location(in: canvas)
            guard let hitIndex = MTSKCoreTextUtil.shared.nearestCharacterIndex(
                at: canvasPoint,
                in: frameRef,
                viewHeight: canvas.bounds.height,
                layout: canvas.laidOutLines
            ) else { return }

            let maxLen = (canvas.attributedString?.string as NSString?)?.length ?? 0
            guard maxLen > 0 else { return }
            var newRange = selectedRange
            if draggingLeftCursor {
                let end = min(NSMaxRange(selectedRange), maxLen)
                let newLoc = min(max(0, hitIndex), max(0, end - 1))
                newRange = NSRange(location: newLoc, length: max(1, end - newLoc))
            } else {
                let start = max(0, min(selectedRange.location, maxLen - 1))
                let clampedHit = min(max(hitIndex, start + 1), maxLen)
                newRange = NSRange(location: start, length: max(1, clampedHit - start))
            }

            selectionAnchor = nil
            canvas.selectedRange = newRange
            updateCursors(for: canvas, range: newRange)
            showMagnifier(at: point)

        case .ended, .cancelled:
            if isDraggingCursor {
                Self.lastSelectionGestureEnd = Date()
                isDraggingCursor = false
                hideMagnifier()
                showCustomMenu()
            } else {
                hideMagnifier()
            }

        default:
            break
        }
    }

    private func showMagnifier(at point: CGPoint) {
        selectionOverlay?.showMagnifier(at: point, backgroundColor: themeBackgroundColor)
    }

    private func hideMagnifier() {
        selectionOverlay?.hideMagnifier()
    }

    private func hitCanvas(at point: CGPoint) -> MTSKTextReadTV? {
        if isDoubleColumn && textViewR.frame.contains(point) {
            return textViewR
        }
        if textViewL.frame.contains(point) {
            return textViewL
        }
        return nil
    }

    private func selectionRectsInView(for canvas: MTSKTextReadTV, range: NSRange) -> [CGRect] {
        guard let frameRef = canvas.frameRef else { return [] }
        let rects = MTSKCoreTextUtil.shared.rects(
            for: range,
            in: frameRef,
            viewHeight: canvas.bounds.height,
            layout: canvas.laidOutLines
        )
        return rects.map { canvas.convert($0, to: view) }
    }

    private func updateCursors(for canvas: MTSKTextReadTV, range: NSRange) {
        let rectsInView = selectionRectsInView(for: canvas, range: range)
        guard let firstInView = rectsInView.first, let lastInView = rectsInView.last else {
            selectionOverlay?.updateCursors(firstRect: nil, lastRect: nil)
            return
        }
        selectionOverlay?.updateCursors(firstRect: firstInView, lastRect: lastInView)
    }

    /// 供容器识别菜单内按钮点击，防止外层翻页点按手势截断按钮响应。
    func isMenuTouch(_ touch: UITouch) -> Bool {
        selectionOverlay?.isMenuTouch(touch) ?? false
    }

    /// 更新当前页左右的持久化划线与笔记装饰。
    func applyAnnotations(left: [ReaderTextAnnotationItem], right: [ReaderTextAnnotationItem]) {
        textViewL.annotations = left
        textViewR.annotations = right
    }

    /// 轻点已有划线区域时选中该标注并展示编辑条；未命中返回 false 以便继续常规翻页/呼出菜单。
    func handleTapOnExistingAnnotation(at pointInView: CGPoint) -> Bool {
        guard let canvas = hitCanvas(at: pointInView) else { return false }
        let pointInCanvas = view.convert(pointInView, to: canvas)
        guard let item = canvas.annotation(at: pointInCanvas) else { return false }

        clearSelection()
        currentActiveCanvas = canvas
        editingAnnotation = item
        selectionAnchor = nil
        canvas.selectedRange = item.range
        updateCursors(for: canvas, range: item.range)
        let rectsInView = selectionRectsInView(for: canvas, range: item.range)
        selectionOverlay?.presentMenu(mode: .existingAnnotation(item), rects: rectsInView)
        return true
    }

    /// 有选区或光标/菜单显示（长按选词、拖光标、已有划线菜单中）。
    var hasTextSelection: Bool {
        textViewL.selectedRange != nil
            || textViewR.selectedRange != nil
            || (selectionOverlay?.isShowingCursors ?? false)
            || (selectionOverlay?.isShowingMenu ?? false)
    }

    public func clearSelection() {
        textViewL.selectedRange = nil
        textViewR.selectedRange = nil
        editingAnnotation = nil
        selectionOverlay?.clearAll()
        currentActiveCanvas = nil
        selectionAnchor = nil
    }

    public func updateSpeakingRanges(left: NSRange?, right: NSRange?) {
        textViewL.speakingRange = left
        textViewR.speakingRange = right
    }

    private var roleSelection: ReaderRoleSelection? {
        guard let canvas = currentActiveCanvas, let range = canvas.selectedRange,
              let text = canvas.attributedString?.string, let model = pageModel else { return nil }
        let base = canvas === textViewR ? model.secondarySourceUTF16Range : model.sourceUTF16Range
        guard let base, range.location >= 0, range.length > 0, NSMaxRange(range) <= (text as NSString).length else { return nil }
        return ReaderRoleSelection(chapterID: model.chapterID, sourceID: model.sourceID,
            chapterIndex: model.chapterIndex,
            range: NSRange(location: base.location + range.location, length: range.length),
            text: (text as NSString).substring(with: range), touchUTF16Offset: selectionAnchor.map { base.location + $0 })
    }

    private func handleMenuAction(_ action: ReaderSelectionMenuAction) {
        guard let selection = roleSelection, let model = pageModel else {
            clearSelection()
            return
        }
        // 端侧 AI 查词 PR6：在 clearSelection() 清空选区之前，先把"本页已显示文字 + 选区结束位置"
        // 存一份快照——这是本页已经渲染出来的文字，选区之后的内容永远不会被截进去。
        let dictionaryContextText = currentActiveCanvas.flatMap { canvas -> String? in
            guard let range = canvas.selectedRange, let text = canvas.attributedString?.string else { return nil }
            return ReadingAIContextBuilder.boundedPrecedingContext(fullText: text, uptoUTF16Offset: NSMaxRange(range))
        }
        var underlinePlan: ReaderUnderlineMenuPlan?
        if action == .underline, let canvas = currentActiveCanvas, let range = canvas.selectedRange {
            underlinePlan = ReaderUnderlineMenuPlanner.plan(
                selectedRange: range,
                chapterID: selection.chapterID,
                chapterIndex: selection.chapterIndex,
                annotations: canvas.annotations
            )
        }
        let context = ReaderSelectionActionContext(
            selection: selection,
            chapterTitle: model.chapterTitle,
            chapterURL: model.chapterURL,
            action: action,
            pendingAnnotationID: underlinePlan?.presentedItem?.id
        )

        switch action {
        case .lookupDictionary:
            clearSelection()
            ReaderDictionaryPresenter.present(term: selection.text, contextText: dictionaryContextText, from: self)

        case .copy:
            UIPasteboard.general.string = selection.text
            clearSelection()
            delegate?.pageViewController(self, didPerformAction: context)

        case .configureRole:
            clearSelection()
            delegate?.pageViewController(self, configureRole: selection)

        case .updateAnnotationStyle:
            delegate?.pageViewController(self, didPerformAction: context)

        case .underline:
            if let item = underlinePlan?.presentedItem, let canvas = currentActiveCanvas, let range = canvas.selectedRange,
               range == item.range {
                // 保留选区，菜单就地切换为颜色 / 样式条，用户可立即调整。
                editingAnnotation = item
                selectionOverlay?.presentMenu(
                    mode: .existingAnnotation(item),
                    rects: selectionRectsInView(for: canvas, range: range)
                )
            } else {
                clearSelection()
            }
            delegate?.pageViewController(self, didPerformAction: context)

        case .readFromHere, .share, .writeNote, .addBookmark, .deleteAnnotation:
            clearSelection()
            delegate?.pageViewController(self, didPerformAction: context)
        }
    }

    private func showCustomMenu() {
        guard let canvas = currentActiveCanvas, let range = canvas.selectedRange,
              let text = canvas.attributedString?.string else { return }
        let selectedSubstring = (text as NSString).substring(with: range)
        delegate?.pageViewController(self, didSelectText: selectedSubstring)
        let rectsInView = selectionRectsInView(for: canvas, range: range)
        let mode: ReaderSelectionMenuBar.Mode = editingAnnotation.map { .existingAnnotation($0) }
            ?? .newSelection
        selectionOverlay?.presentMenu(mode: mode, rects: rectsInView)
    }
}
