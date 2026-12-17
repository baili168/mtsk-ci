//
//  MTSKReadPageContainer.swift
//  mtsk
//
//  Ported from 香色闺阁 (ReadPageContainer).
//  UIPageViewController reading container with PageCurl simulation, double-sided reflection,
//  horizontal/vertical scroll, and object pool recycling.
//

import UIKit

public enum ReaderPositionChangeReason: Equatable {
    case userNavigation
    case repagination
    case chapterChange
    case programmaticSeek
    case speechFollow
}

public protocol MTSKReadPageContainerDelegate: AnyObject {
    func pageContainer(_ container: MTSKReadPageContainer, didChangeToPageIndex pageIndex: Int, inChapter chapterIndex: Int)
    func pageContainer(_ container: MTSKReadPageContainer, didChangeToPageIndex pageIndex: Int, inChapter chapterIndex: Int, reason: ReaderPositionChangeReason)
    func pageContainerDidBeginUserNavigation(_ container: MTSKReadPageContainer)
    func pageContainerDidRequestPreviousChapter(_ container: MTSKReadPageContainer)
    func pageContainerDidRequestNextChapter(_ container: MTSKReadPageContainer)
    func pageContainerDidTapCenter(_ container: MTSKReadPageContainer)
    func pageContainer(_ container: MTSKReadPageContainer, didSelectText text: String)
    func pageContainer(_ container: MTSKReadPageContainer, configureRole selection: ReaderRoleSelection)
    func pageContainer(_ container: MTSKReadPageContainer, didPerformAction context: ReaderSelectionActionContext)
}

public extension MTSKReadPageContainerDelegate {
    func pageContainer(_ container: MTSKReadPageContainer, didChangeToPageIndex pageIndex: Int, inChapter chapterIndex: Int, reason: ReaderPositionChangeReason) {
        pageContainer(container, didChangeToPageIndex: pageIndex, inChapter: chapterIndex)
    }
    func pageContainer(_ container: MTSKReadPageContainer, configureRole selection: ReaderRoleSelection) {}
    func pageContainer(_ container: MTSKReadPageContainer, didPerformAction context: ReaderSelectionActionContext) {}
    func pageContainerDidBeginUserNavigation(_ container: MTSKReadPageContainer) {}
}

public final class MTSKReadPageContainer: UIPageViewController, UIPageViewControllerDataSource, UIPageViewControllerDelegate, MTSKReadPageViewControllerDelegate, UIGestureRecognizerDelegate {
    public weak var pageDelegate: MTSKReadPageContainerDelegate?

    public var turnPageType: Int = 0 {
        didSet {
            // 翻页类型变更时需要重新配置容器（由父容器重建或切换）
        }
    }

    /// Controls tap and programmatic transitions. Swipes follow the system's Reduce Motion preference.
    public var pageTurnAnimationEnabled: Bool = true {
        didSet {
            guard oldValue != pageTurnAnimationEnabled else { return }
            updatePageTurnInteraction()
        }
    }

    public var themeBackgroundColor: UIColor = .systemBackground {
        didSet {
            guard oldValue != themeBackgroundColor else { return }
            view.backgroundColor = themeBackgroundColor
            currentVisiblePageVC?.themeBackgroundColor = themeBackgroundColor
            viewControllers?.forEach { ($0 as? MTSKReadPageContainerBg)?.view.backgroundColor = themeBackgroundColor }
            refreshWipeBackgroundLuminance()
        }
    }

    var themeSubTextColor: UIColor? {
        didSet { currentVisiblePageVC?.themeSubTextColor = themeSubTextColor }
    }

    public var themeTextColor: UIColor = .label {
        didSet {
            guard oldValue != themeTextColor else { return }
            currentVisiblePageVC?.themeTextColor = themeTextColor
            refreshWipeBackgroundLuminance()
        }
    }

    public var speakingColor: UIColor = UIColor.systemOrange.withAlphaComponent(0.18) {
        didSet {
            guard oldValue != speakingColor else { return }
            currentVisiblePageVC?.speakingColor = speakingColor
        }
    }

    var viewportLayout: ReaderViewportLayout? {
        didSet {
            guard oldValue != viewportLayout else { return }
            forEachKnownPageVC { $0.viewportLayout = viewportLayout }
        }
    }

    public var topMargin: CGFloat = 40
    public var bottomMargin: CGFloat = 40
    public var leftMargin: CGFloat = 20
    public var rightMargin: CGFloat = 20

    /// 页内信息可见性。变更时同步到容器已知的**所有**页，保证设置面板里
    /// 拨动开关后当前页立即生效。
    public var pageInfoVisibility = ReaderPageInfoVisibility() {
        didSet {
            guard oldValue != pageInfoVisibility else { return }
            forEachKnownPageVC { $0.pageInfoVisibility = pageInfoVisibility }
        }
    }

    /// 页内挂件位置契约。与可见性一样，变更时同步到所有已知页。
    public var widgetInsets = ReaderPageWidgetInsets() {
        didSet {
            guard oldValue != widgetInsets else { return }
            forEachKnownPageVC { $0.widgetInsets = widgetInsets }
        }
    }

    /// 当前全书章节数。目录变化时只分发给页刷新页脚，**不重新排版**。
    public var totalChapterCount: Int = 1 {
        didSet {
            guard oldValue != totalChapterCount else { return }
            forEachKnownPageVC { $0.totalChapterCount = totalChapterCount }
        }
    }

    /// 时钟与电量。由 SwiftUI 表层下发，容器只负责分发给页。
    public var pageInfoSnapshot = ReaderPageInfoSnapshot(clockText: "", batteryLevel: nil) {
        didSet {
            guard oldValue != pageInfoSnapshot else { return }
            forEachKnownPageVC { $0.pageInfoSnapshot = pageInfoSnapshot }
        }
    }

    /// 遍历容器已知的全部页：**在屏的每一张**（转场期间 `viewControllers` 里
    /// 可能同时挂着源页与目标页）+ 对象池。
    ///
    /// 只更新 `currentVisiblePageVC` 会漏掉正在参与交互式翻页、以及刚被转场
    /// 撤下还没回池的那一张——它们随后会被复用或重新显示，页脚就会停在旧值。
    private func forEachKnownPageVC(_ body: (MTSKReadPageViewController) -> Void) {
        var seen = Set<ObjectIdentifier>()
        let candidates = (viewControllers ?? []).compactMap { $0 as? MTSKReadPageViewController } + idlePageVCPool
        for vc in candidates where seen.insert(ObjectIdentifier(vc)).inserted {
            body(vc)
        }
    }

    // 章节内当前所有页面的模型数组
    public private(set) var currentChapterPageModels: [MTSKPageViewModel] = []
    public private(set) var currentChapterIndex: Int = 0
    public private(set) var currentPageIndex: Int = 0

    /// 工具栏是否处于可见状态（为 true 时点按任意正文区域均收起工具栏，不触发翻页）
    public var isChromeVisible: Bool = false

    // 相邻章节预排版缓存 (1:1 复刻香色闺阁 dicContents: [chapterIndex: [MTSKPageViewModel]])
    public private(set) var adjacentChapterPageModels: [Int: [MTSKPageViewModel]] = [:]

    // 控制器对象池：避免翻页过程中的内存频繁分配与释放
    private var idlePageVCPool: [MTSKReadPageViewController] = []
    private var idleBgVCPool: [MTSKReadPageContainerBg] = []

    public var currentVisiblePageVC: MTSKReadPageViewController? {
        if let first = viewControllers?.first as? MTSKReadPageViewController {
            return first
        }
        return viewControllers?.compactMap { $0 as? MTSKReadPageViewController }.first
    }

    // MARK: - 工厂方法

    public static func create(turnPageType: Int) -> MTSKReadPageContainer {
        let style: UIPageViewController.TransitionStyle
        let orientation: UIPageViewController.NavigationOrientation

        switch turnPageType {
        // 4: 纸页、5: 微光 —— 建在左右平移容器上，滚动时由 contentOffset 驱动叠放或光影渐隐效果（见下）。
        case 1: // 仿真翻页
            style = .pageCurl
            orientation = .horizontal
        case 2: // 上下平移
            style = .scroll
            orientation = .vertical
        default: // 0: 左右平移
            style = .scroll
            orientation = .horizontal
        }

        let options: [UIPageViewController.OptionsKey: Any] = [
            .spineLocation: NSNumber(value: UIPageViewController.SpineLocation.min.rawValue)
        ]

        let container = MTSKReadPageContainer(
            transitionStyle: style,
            navigationOrientation: orientation,
            options: options
        )
        container.turnPageType = turnPageType

        if turnPageType == 1 {
            container.isDoubleSided = true // 仿真翻页必须开启双面渲染
        }

        container.dataSource = container
        container.delegate = container
        return container
    }

    private var boundaryPanGesture: UIPanGestureRecognizer?
    private var zoneTapGesture: UITapGestureRecognizer?
    private var pageTurnPanGesture: UIPanGestureRecognizer?
    private var lastBoundaryRequestTime: Date = .distantPast

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = themeBackgroundColor
        refreshWipeBackgroundLuminance()
        setupBoundaryPanGesture()
        NotificationCenter.default.addObserver(
            self, selector: #selector(reduceMotionDidChange(_:)),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil
        )
        updatePageTurnInteraction()
        if turnPageType == Self.paperTurnPageType || turnPageType == Self.lightWipeTurnPageType
            || turnPageType == Self.waterRippleTurnPageType {
            installScrollEffect()
        }
    }

    public override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        refreshWipeBackgroundLuminance()
    }

    // MARK: - 纸页（turnPageType 4）与微光（turnPageType 5）

    /// 「纸页」：左边那张纸盖在右边那张上。往后翻时当前页带着纸边阴影滑走、下一页原地不动；
    /// 往前翻时上一页从左边盖回来。手势、点按区域、分页数据全部沿用左右平移，只改滚动中各页的位置。
    public static let paperTurnPageType = 4

    /// 「微光」：双页原地不动，柔和羽化渐变伴随明暗光带水平扫过。
    /// 手势、点按区域、分页数据全部沿用左右平移，只改滚动中各页的合成与光影。
    public static let lightWipeTurnPageType = 5
    public static let waterRippleTurnPageType = 6

    private var scrollOffsetObservation: NSKeyValueObservation?
    private lazy var lightWipeCoordinator = MTSKLightWipeLayerCoordinator()
    private var waterRipple: MTSKWaterRippleLayer?
    private var waterRippleUpdateScheduled = false
    private var cachedWipeBackgroundLuminance: CGFloat = 0.85

    private var horizontalScrollView: UIScrollView? {
        view.subviews.compactMap { $0 as? UIScrollView }.first
    }

    private func refreshWipeBackgroundLuminance() {
        cachedWipeBackgroundLuminance = MTSKLightWipeTransitionSpec.estimatedBackgroundLuminance(
            backgroundColor: themeBackgroundColor,
            fallbackTextColor: themeTextColor,
            traitCollection: traitCollection
        )
    }

    private func installScrollEffect() {
        guard let scrollView = horizontalScrollView else { return }
        scrollOffsetObservation = scrollView.observe(\.contentOffset, options: [.new]) { [weak self] scrollView, _ in
            // UIScrollView 的 contentOffset 只在主线程变化。
            MainActor.assumeIsolated { self?.applyScrollEffect(in: scrollView) }
        }
    }

    private func applyScrollEffect(in scrollView: UIScrollView) {
        if turnPageType == Self.paperTurnPageType {
            applyPaperEffect(in: scrollView)
        } else if turnPageType == Self.lightWipeTurnPageType {
            lightWipeCoordinator.apply(
                in: scrollView,
                backgroundLuminance: cachedWipeBackgroundLuminance,
                currentVisibleVCView: currentVisiblePageVC?.view,
                reduceMotion: UIAccessibility.isReduceMotionEnabled
            )
        } else if turnPageType == Self.waterRippleTurnPageType {
            scheduleWaterRippleUpdate(in: scrollView)
        }
    }

    private func scheduleWaterRippleUpdate(in scrollView: UIScrollView) {
        guard !waterRippleUpdateScheduled else { return }
        waterRippleUpdateScheduled = true
        // Drawing inside UIKit's offset observer can reenter page layout and
        // reset the interactive scroll before the next page is committed.
        DispatchQueue.main.async { [weak self, weak scrollView] in
            guard let self else { return }
            self.waterRippleUpdateScheduled = false
            guard let scrollView, self.horizontalScrollView === scrollView else { return }
            self.updateWaterRipple(in: scrollView)
        }
    }

    private func updateWaterRipple(in scrollView: UIScrollView) {
        let width = scrollView.bounds.width
        guard !UIAccessibility.isReduceMotionEnabled,
              currentVisiblePageVC?.viewIfLoaded?.superview != nil, width > 1 else {
            waterRipple?.reset()
            return
        }
        // The horizontal page queue rests on its middle slot.
        let departure = scrollView.contentOffset.x - width
        let progress = abs(departure) / width
        guard progress > 0, progress < 1 else {
            waterRipple?.reset()
            return
        }
        let layer = waterRipple ?? MTSKWaterRippleLayer()
        waterRipple = layer
        layer.update(in: view, progress: progress, forwards: departure > 0, color: themeTextColor)
    }

    private func applyPaperEffect(in scrollView: UIScrollView) {
        let width = scrollView.bounds.width
        guard width > 1 else { return }
        let stacks = !UIAccessibility.isReduceMotionEnabled
        let originX = scrollView.contentOffset.x
        for page in scrollView.subviews where abs(page.bounds.width - width) < 1 {
            // 用 center 而不是 frame：frame 会把我们自己加的 transform 算进去。
            let position = (page.center.x - page.bounds.width / 2 - originX) / width
            let layer = page.layer
            if stacks, position > 0.0005, position < 1 {
                // 右边那张：钉在原位，垫在下面。
                page.transform = CGAffineTransform(translationX: -position * width, y: 0)
                layer.zPosition = 0
                layer.shadowOpacity = 0
            } else {
                page.transform = .identity
                layer.zPosition = 1
                let travel = abs(position)
                guard stacks, travel > 0.0005, travel < 1 else {
                    layer.shadowOpacity = 0
                    continue
                }
                // 左边那张：右缘投一道柔影，起步时迅速出现，快翻完时变淡；iPad 双栏页阴影略深更有书页厚度感。
                let isDoubleSpread = currentVisiblePageVC?.isDoubleColumn == true
                layer.masksToBounds = false
                layer.shadowColor = UIColor.black.cgColor
                layer.shadowRadius = isDoubleSpread ? 16 : 12
                layer.shadowOffset = CGSize(width: isDoubleSpread ? 6 : 4, height: 0)
                layer.shadowPath = UIBezierPath(rect: CGRect(x: page.bounds.width - 2, y: 0,
                                                             width: 2, height: page.bounds.height)).cgPath
                let maxOpacity = isDoubleSpread ? 0.34 : 0.28
                layer.shadowOpacity = Float(maxOpacity * min(travel * 8, 1) * (1 - travel * 0.6))
            }
        }
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updatePageTurnInteraction()
        if turnPageType == Self.lightWipeTurnPageType, let scrollView = horizontalScrollView {
            applyScrollEffect(in: scrollView)
        }
    }

    public override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        // UIKit can temporarily make the *entire* page controller unhittable
        // while animating. Keep a single tap recognizer on the stable reader
        // host, not on the outgoing page or the moving scroll/curl hierarchy.
        // Moving the recognizer back also unregisters it when changing modes.
        if let tap = zoneTapGesture,
           let surface = (parent as? MTSKReaderEngineHostViewController)?.viewIfLoaded ?? viewIfLoaded {
            if tap.view !== surface { surface.addGestureRecognizer(tap) }
        }
        updatePageTurnInteraction()
    }

    @objc private func reduceMotionDidChange(_ notification: Notification) {
        updatePageTurnInteraction()
    }

    func updatePageTurnInteraction(reduceMotion: Bool? = nil) {
        guard isViewLoaded else { return }
        let animatesSwipes = !(reduceMotion ?? UIAccessibility.isReduceMotionEnabled)
        if !animatesSwipes { waterRipple?.reset() }

        let pageScrollView = view.subviews.compactMap { $0 as? UIScrollView }.first
        // The system curl edge tap is not delegated to us. Let only the
        // reader's configured zones react; keep UIKit's interactive pans.
        for case let tap as UITapGestureRecognizer in gestureRecognizers where tap !== zoneTapGesture {
            tap.isEnabled = false
        }
        pageScrollView?.isScrollEnabled = animatesSwipes
        boundaryPanGesture?.isEnabled = animatesSwipes
        if transitionStyle == .pageCurl {
            for gesture in gestureRecognizers where gesture is UIPanGestureRecognizer && gesture.isEnabled != animatesSwipes {
                gesture.isEnabled = animatesSwipes
            }
        }

        // 边缘返回优先；其失败后正文翻页才开始。不能相互 require(toFail:)，
        // 否则会形成环，使两个手势都不能及时响应。
        if let pageScrollView, let popGesture = navigationController?.interactivePopGestureRecognizer {
            pageScrollView.panGestureRecognizer.require(toFail: popGesture)
        }
        if let popGesture = navigationController?.interactivePopGestureRecognizer {
            boundaryPanGesture?.require(toFail: popGesture)
            // PageCurl uses its own recognizers rather than the scroll view.
            for gesture in gestureRecognizers where gesture is UIPanGestureRecognizer {
                gesture.require(toFail: popGesture)
            }
        }

        if animatesSwipes {
            if let pageTurnPanGesture {
                view.removeGestureRecognizer(pageTurnPanGesture)
            }
            pageTurnPanGesture = nil
            return
        }

        if pageTurnPanGesture == nil {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePageTurnPan(_:)))
            pan.delegate = self
            pan.cancelsTouchesInView = true
            view.addGestureRecognizer(pan)
            pageTurnPanGesture = pan
        }
        pageTurnPanGesture?.isEnabled = true
        if let popGesture = navigationController?.interactivePopGestureRecognizer {
            pageTurnPanGesture?.require(toFail: popGesture)
        }
    }

    private func setupBoundaryPanGesture() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleBoundaryPan(_:)))
        pan.delegate = self
        pan.cancelsTouchesInView = false
        view.addGestureRecognizer(pan)
        self.boundaryPanGesture = pan

        // Standalone containers own this tap until attached to the reader host.
        let zoneTap = UITapGestureRecognizer(target: self, action: #selector(handleZoneTap(_:)))
        zoneTap.delegate = self
        zoneTap.cancelsTouchesInView = false
        view.addGestureRecognizer(zoneTap)
        self.zoneTapGesture = zoneTap
    }

    @objc private func handleZoneTap(_ gesture: UITapGestureRecognizer) {
        guard gesture.state == .ended else { return }
        // 长按选词/拖光标刚结束的抬手不能触发翻页（此前靠页 VC 侧的
        // require(toFail:) 保证，手势上移后改用时间窗）。
        if Date().timeIntervalSince(MTSKReadPageViewController.lastSelectionGestureEnd) < 0.35 {
            return
        }

        // 若有选区或操作条展开，轻点正文任意处先收起选区，不误触发翻页或工具栏。
        if let visibleVC = currentVisiblePageVC, visibleVC.hasTextSelection {
            visibleVC.clearSelection()
            return
        }

        // 关键体验：工具栏/菜单处于呼出展示状态时，点击页面任意正文区域均统一作为收起工具栏交互，绝不误触翻页！
        if isChromeVisible {
            pageDelegate?.pageContainerDidTapCenter(self)
            return
        }

        // 轻点已有划线正文时激活该条划线，弹出改色/记笔记/删除栏。
        if !programmaticTransition, let visibleVC = currentVisiblePageVC,
           visibleVC.handleTapOnExistingAnnotation(at: gesture.location(in: visibleVC.view)) {
            return
        }

        guard let surface = gesture.view else { return }
        let point = gesture.location(in: surface)
        let bounds = surface.bounds
        guard bounds.contains(point) else { return }

        let configuration = ReaderTapZoneConfiguration(rawValue:
            UserDefaults.standard.string(forKey: ReaderTapZoneConfiguration.key) ?? ReaderTapZoneConfiguration.standard)
        let gridAction = configuration.action(at: point, size: bounds.size)

        switch gridAction {
        case .menu:
            pageDelegate?.pageContainerDidTapCenter(self)
        case .previous:
            pageDelegate?.pageContainerDidBeginUserNavigation(self)
            gotoPreviousPage(animated: animateTapTurn())
        case .next:
            pageDelegate?.pageContainerDidBeginUserNavigation(self)
            gotoNextPage(animated: animateTapTurn())
        case .none:
            break
        }
    }

    /// Rapid consecutive taps skip the curl animation. Queueing an animated
    /// turn behind every tap made the visible page lag several taps behind and
    /// then catch up in bursts, which looked like a freeze/jump.
    private func animateTapTurn() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let animate = ReaderPageTurnPolicy.shouldAnimateTap(now: now, lastTap: lastTapTurnUptime)
        lastTapTurnUptime = now
        return animate && pageTurnAnimationEnabled
    }

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 插图自带点按手势，但仍允许从图上滑动翻页。
        if gestureRecognizer === zoneTapGesture {
            guard let touched = touch.view, let surface = gestureRecognizer.view,
                  touched === surface || touched.isDescendant(of: view) else { return false }
            if touched is ReaderPublicationMediaView { return false }
        }
        return !ReaderInlineMedia.isControlTouch(touch) && !(currentVisiblePageVC?.isMenuTouch(touch) ?? false)
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // 只放行自研九宫格点按，不启用 UIPageViewController 的默认点击翻页。
        if gestureRecognizer is UITapGestureRecognizer {
            return gestureRecognizer === zoneTapGesture
        }
        if gestureRecognizer == boundaryPanGesture {
            guard !currentChapterPageModels.isEmpty else { return false }
            // 若存在相邻章节的预排版缓存，由 UIPageViewController 原生手势处理，边界手势不应拦截
            if currentPageIndex <= 0 && adjacentChapterPageModels[currentChapterIndex - 1] == nil {
                return true
            }
            if currentPageIndex >= currentChapterPageModels.count - 1 && adjacentChapterPageModels[currentChapterIndex + 1] == nil {
                return true
            }
            return false
        }
        if gestureRecognizer == pageTurnPanGesture {
            guard !isChromeVisible else { return false }
            let velocity = (gestureRecognizer as? UIPanGestureRecognizer)?.velocity(in: view) ?? .zero
            if turnPageType == 2 {
                return abs(velocity.y) >= abs(velocity.x)
            }
            return abs(velocity.x) >= abs(velocity.y)
        }
        return true
    }

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // 仅在边界 Pan 手势与滑动翻页手势之间协同，避免任意手势竞争造成掉帧
        if gestureRecognizer == boundaryPanGesture, otherGestureRecognizer is UIPanGestureRecognizer {
            return true
        }
        return false
    }

    @objc func handleBoundaryPan(_ gesture: UIPanGestureRecognizer) {
        guard gesture.state == .ended || gesture.state == .cancelled else { return }
        // A missing neighbor may arrive during a boundary drag, without a
        // UIPageViewController transition (and thus without a finish callback).
        DispatchQueue.main.async { [weak self] in self?.refreshAdjacentBoundaryIfPossible() }
        guard gesture.state == .ended else { return }
        guard !currentChapterPageModels.isEmpty else { return }

        let now = Date()
        guard now.timeIntervalSince(lastBoundaryRequestTime) > 0.8 else { return }

        let translation = gesture.translation(in: view)

        let axis = turnPageType == 2 ? translation.y : translation.x
        let crossAxis = turnPageType == 2 ? translation.x : translation.y
        guard abs(axis) > abs(crossAxis), abs(axis) >= 32 else { return }
        if axis < 0, currentPageIndex >= currentChapterPageModels.count - 1,
           adjacentChapterPageModels[currentChapterIndex + 1]?.isEmpty != false {
            lastBoundaryRequestTime = now
            pageDelegate?.pageContainerDidBeginUserNavigation(self)
            pageDelegate?.pageContainerDidRequestNextChapter(self)
        } else if axis > 0, currentPageIndex <= 0,
                  adjacentChapterPageModels[currentChapterIndex - 1]?.isEmpty != false {
            lastBoundaryRequestTime = now
            pageDelegate?.pageContainerDidBeginUserNavigation(self)
            pageDelegate?.pageContainerDidRequestPreviousChapter(self)
        }
    }

    @objc private func handlePageTurnPan(_ gesture: UIPanGestureRecognizer) {
        guard UIAccessibility.isReduceMotionEnabled, gesture.state == .ended else { return }

        let translation = gesture.translation(in: view)
        let axisTranslation: CGFloat
        let axisLength: CGFloat
        if turnPageType == 2 {
            axisTranslation = translation.y
            axisLength = view.bounds.height
        } else {
            axisTranslation = translation.x
            axisLength = view.bounds.width
        }

        let threshold = max(32, axisLength * 0.5)
        let goesForward = axisTranslation <= -threshold
        let goesBackward = axisTranslation >= threshold
        guard goesForward || goesBackward else { return }

        pageDelegate?.pageContainerDidBeginUserNavigation(self)
        if goesForward {
            gotoNextPage(animated: false)
        } else {
            gotoPreviousPage(animated: false)
        }
    }

    // MARK: - 数据注入与翻页调度

    public func setAdjacentPages(_ pagesByChapter: [Int: [MTSKPageViewModel]]) {
        if isTransitionBusy {
            pendingAdjacentPages = pagesByChapter
            return
        }
        updateAdjacentPageSnapshot(pagesByChapter)
        refreshAdjacentBoundaryIfPossible()
    }

    private func updateAdjacentPageSnapshot(_ pagesByChapter: [Int: [MTSKPageViewModel]]) {
        let previous = adjacentChapterPageModels
        self.adjacentChapterPageModels = pagesByChapter
        let boundaryChanged = [-1, 1].contains { direction in
            let index = currentChapterIndex + direction
            let atBoundary = direction < 0 ? currentPageIndex == 0
                : currentPageIndex == currentChapterPageModels.count - 1
            return atBoundary && (previous[index]?.isEmpty != false) != (pagesByChapter[index]?.isEmpty != false)
        }
        if boundaryChanged { needsAdjacentBoundaryRefresh = true }
    }

    private(set) var needsAdjacentBoundaryRefresh = false

    private func refreshAdjacentBoundaryIfPossible() {
        guard needsAdjacentBoundaryRefresh, !isTransitionBusy,
              !currentChapterPageModels.isEmpty, let visible = currentVisiblePageVC,
              let model = visible.pageModel, model.chapterIndex == currentChapterIndex,
              model.pageIndex == currentPageIndex else { return }
        let pans = gestureRecognizers + view.subviews.compactMap { $0 as? UIScrollView }.map(\.panGestureRecognizer)
        guard !pans.contains(where: { $0.state == .began || $0.state == .changed }) else { return }
        needsAdjacentBoundaryRefresh = false
        // UIKit can remember a nil neighbor queried before prefetch finished.
        // Rebind the visible page without changing its model or reporting a turn.
        let transitionID = beginProgrammaticTransition()
        setViewControllers([visible], direction: .forward, animated: false) { [weak self] _ in
            self?.finishProgrammaticTransition(transitionID)
        }
    }

    public func setChapterPages(
        models: [MTSKPageViewModel],
        chapterIndex: Int,
        initialPageIndex: Int,
        animated: Bool = false,
        reason: ReaderPositionChangeReason = .chapterChange
    ) {
        if isTransitionBusy {
            animatedTurn = nil
            pendingChapter = ChapterPresentation(models: models, chapterIndex: chapterIndex,
                                                 pageIndex: initialPageIndex, animated: animated, reason: reason)
            pendingNavigation = nil
            pendingTurns = 0
            pendingHighlight = nil
            return
        }
        pendingSpeakingPageIndex = nil
        pendingSpeakingLeftRange = nil
        pendingSpeakingRightRange = nil
        self.currentChapterPageModels = models
        self.currentChapterIndex = chapterIndex
        let targetIndex = max(0, min(initialPageIndex, max(0, models.count - 1)))
        self.currentPageIndex = targetIndex
        self.adjacentChapterPageModels = self.adjacentChapterPageModels.filter { abs($0.key - chapterIndex) <= 1 }

        // 适时回收未挂载的过量缓存实例，保持内存轻量
        if idlePageVCPool.count > 6 {
            idlePageVCPool.removeAll(where: { $0.parent == nil && $0.viewIfLoaded?.superview == nil })
        }
        if idleBgVCPool.count > 4 {
            idleBgVCPool.removeAll(where: { $0.parent == nil && $0.viewIfLoaded?.superview == nil })
        }

        guard !models.isEmpty, targetIndex < models.count else { return }
        let targetModel = models[targetIndex]

        let pageVC = dequeueIdlePageVC()
        configurePageVC(pageVC, with: targetModel)

        programmaticTransition = true
        show(pageVC: pageVC, direction: .forward, animated: animated, reason: reason)
    }

    private var isAnimatingTransition: Bool = false
    private var programmaticTransition: Bool = false
    /// An animated setViewControllers has its own pan recognizers. The host
    /// accepts a second tap directly until UIKit releases the moving pages.
    private(set) var isAnimatingPagePresentation = false
    private var animatedTurn: (chapter: Int, page: Int, step: Int)?
    private var transitionID: UInt64 = 0
    private var drainScheduled = false
    private struct ChapterPresentation {
        let models: [MTSKPageViewModel]
        let chapterIndex: Int
        let pageIndex: Int
        let animated: Bool
        let reason: ReaderPositionChangeReason
    }
    private struct SpeechPresentation {
        let pageIndex: Int
        let left: NSRange?
        let right: NSRange?
        let autoFollow: Bool
        let animated: Bool
    }
    private enum NavigationRequest {
        case page(Int, Bool)
        case speech(SpeechPresentation)
    }
    private var pendingChapter: ChapterPresentation?
    private var pendingAdjacentPages: [Int: [MTSKPageViewModel]]?
    private var pendingNavigation: NavigationRequest?
    // Relative taps are not absolute seeks. Keep the net distance while UIKit
    // owns the transition, then resolve it against the page that actually won.
    private var pendingTurns = 0
    private var pendingHighlight: SpeechPresentation?
    private var lastTapTurnUptime: TimeInterval?
    private var needsPositionReport = false
    private var pendingPositionReportReason: ReaderPositionChangeReason = .userNavigation
    private var activeTransitionReason: ReaderPositionChangeReason = .userNavigation
    private var isTransitionBusy: Bool { isAnimatingTransition || programmaticTransition || drainScheduled }

    /// 过渡的兜底期限。UIPageViewController 偶尔只回调 willTransitionTo、不回调 didFinish
    /// （或丢掉 setViewControllers 的完成回调），过渡标记就永远不落，之后的翻页、换章、听书跟随
    /// 全部排队卡住。正常卷页/平移动画 0.3～0.5 秒，期限放宽到 2.5 秒，手指还按着就继续等。
    var transitionWatchdogInterval: TimeInterval = 2.5
    private var transitionWatchdog: DispatchWorkItem?

    private func armTransitionWatchdog() {
        transitionWatchdog?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.transitionWatchdogFired() }
        transitionWatchdog = item
        DispatchQueue.main.asyncAfter(deadline: .now() + transitionWatchdogInterval, execute: item)
    }

    private func disarmTransitionWatchdog() {
        transitionWatchdog?.cancel()
        transitionWatchdog = nil
    }

    private func transitionWatchdogFired() {
        transitionWatchdog = nil
        guard isAnimatingTransition || programmaticTransition else { return }
        if isPageTurnTouchActive {
            armTransitionWatchdog()
            return
        }
        // 作废在途的完成回调：它们迟到时按 transitionID 对不上，直接忽略。
        transitionID &+= 1
        isAnimatingTransition = false
        programmaticTransition = false
        isAnimatingPagePresentation = false
        waterRipple?.reset()
        if turnPageType == Self.lightWipeTurnPageType {
            lightWipeCoordinator.resetAll(in: horizontalScrollView)
        }
        // UIKit 可能已经换上了新页、只是没回调：以屏幕上实际那一页为准。
        if let model = currentVisiblePageVC?.pageModel {
            recoverInterruptedTurn(on: model)
            promoteChapterIfNeeded(to: model.chapterIndex, pageIndex: model.pageIndex)
            reportPositionUnlessSuperseded(reason: activeTransitionReason)
        }
        animatedTurn = nil
        schedulePendingPresentation()
    }

    /// A tap that started an animation is not in pendingTurns. If UIKit
    /// cancelled before moving off the original page, count that tap too.
    /// The replay is nonanimated and therefore cannot schedule another replay.
    private func recoverInterruptedTurn(on visible: MTSKPageViewModel) {
        guard let turn = animatedTurn, turn.chapter == visible.chapterIndex,
              turn.page == visible.pageIndex else { return }
        pendingTurns += turn.step
    }

    /// 手指还在拖、或页面还在惯性滚动：这不是卡住，是用户在慢慢翻。
    private var isPageTurnTouchActive: Bool {
        let scrollViews = view.subviews.compactMap { $0 as? UIScrollView }
        if scrollViews.contains(where: { $0.isTracking || $0.isDragging || $0.isDecelerating }) { return true }
        let pans = gestureRecognizers + scrollViews.map(\.panGestureRecognizer)
        return pans.contains { $0.state == .began || $0.state == .changed }
    }

    private func beginProgrammaticTransition() -> UInt64 {
        transitionID &+= 1
        programmaticTransition = true
        armTransitionWatchdog()
        return transitionID
    }

    private func finishProgrammaticTransition(_ id: UInt64) {
        guard programmaticTransition, transitionID == id else { return }
        programmaticTransition = false
        animatedTurn = nil
        isAnimatingPagePresentation = false
        isAnimatingTransition = false
        disarmTransitionWatchdog()
        schedulePendingPresentation()
    }

    private func schedulePendingPresentation() {
        guard !isTransitionBusy else { return }
        guard pendingChapter != nil || pendingAdjacentPages != nil || pendingNavigation != nil || pendingTurns != 0 || needsPositionReport ||
                pendingHighlight != nil || needsAdjacentBoundaryRefresh else { return }
        drainScheduled = true
        // UIKit must finish unwinding its delegate/completion before another bind.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.drainScheduled = false
            guard !self.isTransitionBusy else { return }
            if let pages = self.pendingAdjacentPages {
                self.pendingAdjacentPages = nil
                self.updateAdjacentPageSnapshot(pages)
            }
            if let chapter = self.pendingChapter {
                self.pendingChapter = nil
                self.setChapterPages(models: chapter.models, chapterIndex: chapter.chapterIndex,
                                     initialPageIndex: chapter.pageIndex, animated: chapter.animated,
                                     reason: chapter.reason)
                if self.isTransitionBusy { return }
            }
            if let navigation = self.pendingNavigation {
                self.pendingNavigation = nil
                switch navigation {
                case let .page(index, animated): self.gotoPageInternal(at: index, animated: animated)
                case let .speech(value): self.applySpeechPresentation(value)
                }
                if self.isTransitionBusy { return }
            }
            if self.pendingTurns != 0 {
                self.drainTapTurns()
                if self.isTransitionBusy { return }
            }
            if let highlight = self.pendingHighlight {
                self.pendingHighlight = nil
                self.applySpeechPresentation(highlight)
            }
            // A queued seek may be invalid after repagination. Still acknowledge
            // the installed chapter so the bridge doesn't wait forever for it.
            if self.needsPositionReport, !self.isTransitionBusy {
                self.reportPositionUnlessSuperseded(reason: self.pendingPositionReportReason)
            }
            self.refreshAdjacentBoundaryIfPossible()
        }
    }

    private func applySpeechPresentation(_ value: SpeechPresentation) {
        updateSpeakingRanges(forPage: value.pageIndex, left: value.left, right: value.right,
                             autoFollow: value.autoFollow, animated: value.animated)
    }

    private func drainTapTurns() {
        guard !currentChapterPageModels.isEmpty else { pendingTurns = 0; return }
        pendingSpeakingPageIndex = nil
        pendingSpeakingLeftRange = nil
        pendingSpeakingRightRange = nil
        let step = pendingTurns > 0 ? 1 : -1
        let remaining = step > 0 ? currentChapterPageModels.count - 1 - currentPageIndex : currentPageIndex
        if remaining > 0 {
            // Collapse a burst inside one chapter; do not play an animation backlog.
            let delta = min(abs(pendingTurns), remaining) * step
            pendingTurns -= delta
            gotoPageInternal(at: currentPageIndex + delta, animated: false, reason: .userNavigation)
        } else {
            // Cross prepared chapters one at a time so the host can promote their
            // identity. A cold boundary sends exactly one load, never skips a chapter.
            if adjacentChapterPageModels[currentChapterIndex + step]?.isEmpty == false {
                pendingTurns -= step
            } else { pendingTurns = 0 }
            if step > 0 { gotoNextPage(animated: false) } else { gotoPreviousPage(animated: false) }
        }
    }

    private func reportPositionUnlessSuperseded(reason: ReaderPositionChangeReason) {
        if pendingChapter != nil || pendingNavigation != nil {
            needsPositionReport = true
            pendingPositionReportReason = reason
            return
        }
        needsPositionReport = false
        pageDelegate?.pageContainer(self, didChangeToPageIndex: currentPageIndex, inChapter: currentChapterIndex, reason: reason)
    }
    private var pendingSpeakingPageIndex: Int?
    private var pendingSpeakingLeftRange: NSRange?
    private var pendingSpeakingRightRange: NSRange?

    public func gotoPage(at index: Int, animated: Bool) {
        animatedTurn = nil
        pendingTurns = 0
        if isTransitionBusy { pendingHighlight = nil }
        pendingSpeakingPageIndex = nil
        pendingSpeakingLeftRange = nil
        pendingSpeakingRightRange = nil
        gotoPageInternal(at: index, animated: animated)
    }

    private func gotoPageInternal(at index: Int, animated: Bool, reason: ReaderPositionChangeReason = .programmaticSeek) {
        if isTransitionBusy {
            pendingNavigation = .page(index, animated)
            return
        }
        guard index >= 0, index < currentChapterPageModels.count else { return }
        let direction: UIPageViewController.NavigationDirection = (index >= currentPageIndex) ? .forward : .reverse
        currentPageIndex = index
        let model = currentChapterPageModels[index]

        let pageVC = dequeueIdlePageVC()
        configurePageVC(pageVC, with: model)

        programmaticTransition = true
        show(pageVC: pageVC, direction: direction, animated: animated, reason: reason)
    }

    public func updateSpeakingRanges(
        forPage pageIndex: Int,
        left: NSRange?,
        right: NSRange?,
        autoFollow: Bool,
        animated: Bool
    ) {
        if autoFollow { animatedTurn = nil; pendingTurns = 0 }
        if isTransitionBusy {
            let value = SpeechPresentation(pageIndex: pageIndex, left: left, right: right,
                                           autoFollow: autoFollow, animated: animated)
            if autoFollow {
                pendingNavigation = .speech(value)
                pendingHighlight = nil
            } else {
                pendingHighlight = value
            }
            return
        }
        guard pageIndex >= 0, pageIndex < currentChapterPageModels.count else {
            pendingSpeakingPageIndex = nil
            currentVisiblePageVC?.updateSpeakingRanges(left: nil, right: nil)
            return
        }

        if currentPageIndex == pageIndex {
            pendingSpeakingPageIndex = nil
            pendingSpeakingLeftRange = nil
            pendingSpeakingRightRange = nil
            currentVisiblePageVC?.updateSpeakingRanges(left: left, right: right)
        } else if autoFollow {
            pendingSpeakingPageIndex = pageIndex
            pendingSpeakingLeftRange = left
            pendingSpeakingRightRange = right
            gotoPageInternal(at: pageIndex, animated: animated, reason: .speechFollow)
        } else {
            pendingSpeakingPageIndex = nil
            pendingSpeakingLeftRange = nil
            pendingSpeakingRightRange = nil
            currentVisiblePageVC?.updateSpeakingRanges(left: nil, right: nil)
        }
    }

    public func gotoPreviousPage(animated: Bool? = nil) {
        pendingSpeakingPageIndex = nil
        if isTransitionBusy { pendingHighlight = nil }
        let resolvedAnimation = animated ?? pageTurnAnimationEnabled
        if isTransitionBusy {
            pendingTurns -= 1
            return
        }
        if currentPageIndex > 0 {
            gotoPageInternal(at: currentPageIndex - 1, animated: resolvedAnimation, reason: .userNavigation)
        } else if let prevPages = adjacentChapterPageModels[currentChapterIndex - 1], !prevPages.isEmpty {
            let targetModel = prevPages[prevPages.count - 1]
            let pageVC = dequeueIdlePageVC()
            configurePageVC(pageVC, with: targetModel)
            show(pageVC: pageVC, direction: .reverse, animated: resolvedAnimation, reason: .userNavigation)
        } else {
            pageDelegate?.pageContainerDidRequestPreviousChapter(self)
        }
    }

    var canAdvanceAutomatically: Bool {
        !isTransitionBusy && !isPageTurnTouchActive && currentVisiblePageVC?.pageModel != nil
    }

    func hasPreparedAutomaticPage(nextChapterIndex: Int?) -> Bool {
        currentPageIndex < currentChapterPageModels.count - 1
            || (nextChapterIndex == currentChapterIndex + 1 && adjacentChapterPageModels[currentChapterIndex + 1]?.isEmpty == false)
    }

    public func gotoNextPage(animated: Bool? = nil) {
        pendingSpeakingPageIndex = nil
        if isTransitionBusy { pendingHighlight = nil }
        let resolvedAnimation = animated ?? pageTurnAnimationEnabled
        if isTransitionBusy {
            pendingTurns += 1
            return
        }
        if currentPageIndex < currentChapterPageModels.count - 1 {
            gotoPageInternal(at: currentPageIndex + 1, animated: resolvedAnimation, reason: .userNavigation)
        } else if let nextPages = adjacentChapterPageModels[currentChapterIndex + 1], !nextPages.isEmpty {
            let targetModel = nextPages[0]
            let pageVC = dequeueIdlePageVC()
            configurePageVC(pageVC, with: targetModel)
            show(pageVC: pageVC, direction: .forward, animated: resolvedAnimation, reason: .userNavigation)
        } else {
            pageDelegate?.pageContainerDidRequestNextChapter(self)
        }
    }

    private func show(
        pageVC: MTSKReadPageViewController,
        direction: UIPageViewController.NavigationDirection,
        animated: Bool,
        reason: ReaderPositionChangeReason
    ) {
        activeTransitionReason = reason
        let id = beginProgrammaticTransition()
        let presentedModel = pageVC.pageModel
        var viewControllersToShow: [UIViewController] = [pageVC]

        let isAppActive = UIApplication.shared.applicationState == .active
        let safeAnimated = animated && isAppActive && !UIAccessibility.isReduceMotionEnabled
        if !safeAnimated || pageVC.view.superview == nil {
            // Reused pages must use the current viewport before presentation.
            pageVC.view.frame = view.bounds
            pageVC.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        }

        // 核心：严格复刻香色闺阁 showPage:direction:animated: 机制
        // 1. 当 safeAnimated 为 true 且为仿真翻页 (transitionStyle == .pageCurl, isDoubleSided == true) 时，
        //    UIPageViewController 在执行卷页动画时强制要求提供两页 [pageVC, bgVC]（正面与反面镜像）。
        // 2. 当 safeAnimated 为 false（如初始化排版、跳章或后台切前台）时，
        //    UIPageViewControllerSpineLocationMin 强制要求只能提供一页 [pageVC]。
        if safeAnimated, isDoubleSided, transitionStyle == .pageCurl {
            let bgVC = dequeueIdleBgVC(excluding: pageVC)
            bgVC.chapterIndex = pageVC.pageModel?.chapterIndex ?? currentChapterIndex
            bgVC.pageIndex = pageVC.pageModel?.pageIndex ?? currentPageIndex
            bgVC.applyBackTint(themeBackgroundColor)
            if pageVC.view.bounds.width <= 1 || pageVC.view.bounds.height <= 1 {
                pageVC.view.frame = self.view.bounds
            }
            pageVC.view.layoutIfNeeded()
            bgVC.mirrored(by: pageVC.view)
            viewControllersToShow.append(bgVC)
        }

        if turnPageType == Self.lightWipeTurnPageType {
            if safeAnimated {
                lightWipeCoordinator.programmaticDirection = direction
                lightWipeCoordinator.programmaticTargetVCView = pageVC.view
            } else {
                lightWipeCoordinator.resetAll(in: horizontalScrollView)
            }
        }

        isAnimatingPagePresentation = safeAnimated
        if safeAnimated, reason == .userNavigation, let origin = currentVisiblePageVC?.pageModel {
            animatedTurn = (origin.chapterIndex, origin.pageIndex, direction == .forward ? 1 : -1)
        }
        setViewControllers(viewControllersToShow, direction: direction, animated: safeAnimated) { [weak self] completed in
            guard let self, self.programmaticTransition, self.transitionID == id else { return }
            defer {
                self.waterRipple?.reset()
                if self.turnPageType == Self.lightWipeTurnPageType {
                    self.lightWipeCoordinator.resetAll(in: self.horizontalScrollView)
                    if let scrollView = self.horizontalScrollView {
                        self.applyScrollEffect(in: scrollView)
                    }
                }
                self.finishProgrammaticTransition(id)
            }
            guard completed, let model = presentedModel else {
                // A cancelled/interrupted page transition may have already advanced
                // `currentPageIndex` before UIKit ran it (gotoPageInternal does that).
                // Keep the index tied to the page actually on screen; otherwise the
                // next tap starts one page ahead and the following position report
                // makes the reader jump back.
                if let visible = self.currentVisiblePageVC?.pageModel {
                    self.recoverInterruptedTurn(on: visible)
                    self.promoteChapterIfNeeded(to: visible.chapterIndex, pageIndex: visible.pageIndex)
                    self.reportPositionUnlessSuperseded(reason: reason)
                }
                return
            }
            self.promoteChapterIfNeeded(to: model.chapterIndex, pageIndex: model.pageIndex)
            self.reportPositionUnlessSuperseded(reason: reason)
        }
    }

    // MARK: - 对象池复用管理 (Object Pool, 严格遵从香色闺阁 idlePageVC: 规范)
    // 核心安全原则：仅当 vc.parent == nil 且 vc.viewIfLoaded?.superview == nil 时，
    // 且非当前参与查询/展示的控制器时，才允许取出复用。严禁复用正在参与转场或当前页面！

    private func dequeueIdlePageVC(excluding: UIViewController? = nil) -> MTSKReadPageViewController {
        let activeVCs: Set<UIViewController> = {
            var set = Set(viewControllers ?? [])
            if let excluding { set.insert(excluding) }
            return set
        }()
        if let idle = idlePageVCPool.first(where: {
            !activeVCs.contains($0) && $0.parent == nil && $0.viewIfLoaded?.superview == nil
        }) {
            return idle
        }

        let newVC = MTSKReadPageViewController()
        newVC.delegate = self
        idlePageVCPool.append(newVC)
        return newVC
    }

    private func dequeueIdleBgVC(excluding: UIViewController? = nil) -> MTSKReadPageContainerBg {
        let activeVCs: Set<UIViewController> = {
            var set = Set(viewControllers ?? [])
            if let excluding { set.insert(excluding) }
            return set
        }()
        if let idle = idleBgVCPool.first(where: {
            !activeVCs.contains($0) && $0.parent == nil && $0.viewIfLoaded?.superview == nil
        }) {
            return idle
        }

        let newBgVC = MTSKReadPageContainerBg()
        idleBgVCPool.append(newBgVC)
        return newBgVC
    }

    var onInlineAction: ((String, String, String, String) -> Void)?
    var annotationProvider: ((MTSKPageViewModel) -> (left: [ReaderTextAnnotationItem], right: [ReaderTextAnnotationItem]))?

    func refreshAnnotations() {
        forEachKnownPageVC { applyAnnotations(to: $0) }
    }

    private func applyAnnotations(to vc: MTSKReadPageViewController) {
        guard let model = vc.pageModel, let provider = annotationProvider else {
            vc.applyAnnotations(left: [], right: [])
            return
        }
        let resolved = provider(model)
        vc.applyAnnotations(left: resolved.left, right: resolved.right)
    }

    private func configurePageVC(_ vc: MTSKReadPageViewController, with model: MTSKPageViewModel) {
        vc.onInlineAction = { [weak self] action, sourceID, chapterURL, chapterTitle in self?.onInlineAction?(action, sourceID, chapterURL, chapterTitle) }
        vc.themeBackgroundColor = themeBackgroundColor
        vc.themeTextColor = themeTextColor
        vc.themeSubTextColor = themeSubTextColor
        vc.speakingColor = speakingColor
        vc.viewportLayout = viewportLayout
        vc.topMargin = topMargin
        vc.bottomMargin = bottomMargin
        vc.leftMargin = leftMargin
        vc.rightMargin = rightMargin
        vc.pageInfoVisibility = pageInfoVisibility
        vc.widgetInsets = widgetInsets
        vc.pageInfoSnapshot = pageInfoSnapshot
        vc.totalChapterCount = totalChapterCount
        vc.isDoubleColumn = model.isDoubleColumnSpread
        vc.pageModel = model
        applyAnnotations(to: vc)
        if pendingSpeakingPageIndex == model.pageIndex {
            vc.updateSpeakingRanges(left: pendingSpeakingLeftRange, right: pendingSpeakingRightRange)
        } else {
            vc.updateSpeakingRanges(left: nil, right: nil)
        }
    }

    private func pageInfo(for viewController: UIViewController) -> (chapterIndex: Int, pageIndex: Int)? {
        if let pageVC = viewController as? MTSKReadPageViewController, let model = pageVC.pageModel {
            return (model.chapterIndex, model.pageIndex)
        } else if let bgVC = viewController as? MTSKReadPageContainerBg {
            return (bgVC.chapterIndex, bgVC.pageIndex)
        }
        return nil
    }

    private func model(at pageIndex: Int, inChapter chapterIndex: Int) -> MTSKPageViewModel? {
        if chapterIndex == currentChapterIndex {
            guard pageIndex >= 0, pageIndex < currentChapterPageModels.count else { return nil }
            return currentChapterPageModels[pageIndex]
        }
        if let pages = adjacentChapterPageModels[chapterIndex] {
            guard pageIndex >= 0, pageIndex < pages.count else { return nil }
            return pages[pageIndex]
        }
        return nil
    }

    private func pageCount(inChapter chapterIndex: Int) -> Int {
        if chapterIndex == currentChapterIndex {
            return currentChapterPageModels.count
        }
        return adjacentChapterPageModels[chapterIndex]?.count ?? 0
    }

    private func promoteChapterIfNeeded(to newChapterIndex: Int, pageIndex: Int) {
        if newChapterIndex != currentChapterIndex {
            let oldChapterIndex = currentChapterIndex
            let oldPages = currentChapterPageModels
            if let newPages = adjacentChapterPageModels.removeValue(forKey: newChapterIndex) {
                adjacentChapterPageModels[oldChapterIndex] = oldPages
                currentChapterPageModels = newPages
            }
            currentChapterIndex = newChapterIndex
            currentPageIndex = pageIndex
        } else {
            currentPageIndex = pageIndex
        }
    }

    // MARK: - UIPageViewControllerDataSource (无状态跨章节页码推导，严格基于传入的 viewController)

    public func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        guard let info = pageInfo(for: viewController) else { return nil }
        let currentChap = info.chapterIndex
        let currentIdx = info.pageIndex

        if isDoubleSided {
            // 仿真翻页 (PageCurl 双面渲染):
            // 1. 如果传入的是背面背景页，其前一页是该页的正面内容
            if viewController is MTSKReadPageContainerBg {
                guard let targetModel = model(at: currentIdx, inChapter: currentChap) else { return nil }
                let pageVC = dequeueIdlePageVC(excluding: viewController)
                configurePageVC(pageVC, with: targetModel)
                return pageVC
            } else {
                // 2. 如果传入的是正面内容页，其前一页是 (prevChap, prevIdx) 的反面背景页
                let prevChap: Int
                let prevIdx: Int
                if currentIdx > 0 {
                    prevChap = currentChap
                    prevIdx = currentIdx - 1
                } else {
                    prevChap = currentChap - 1
                    let count = pageCount(inChapter: prevChap)
                    guard count > 0 else { return nil }
                    prevIdx = count - 1
                }

                guard let prevModel = model(at: prevIdx, inChapter: prevChap) else { return nil }
                let tempPageVC = dequeueIdlePageVC(excluding: viewController)
                configurePageVC(tempPageVC, with: prevModel)
                if tempPageVC.view.bounds.width <= 1 || tempPageVC.view.bounds.height <= 1 {
                    tempPageVC.view.frame = self.view.bounds
                }
                tempPageVC.view.layoutIfNeeded()

                let bgVC = dequeueIdleBgVC(excluding: viewController)
                bgVC.chapterIndex = prevChap
                bgVC.pageIndex = prevIdx
                bgVC.applyBackTint(themeBackgroundColor)
                bgVC.mirrored(by: tempPageVC.view)
                return bgVC
            }
        } else {
            // 左右平移 / 上下平移 (Scroll):
            let prevChap: Int
            let prevIdx: Int
            if currentIdx > 0 {
                prevChap = currentChap
                prevIdx = currentIdx - 1
            } else {
                prevChap = currentChap - 1
                let count = pageCount(inChapter: prevChap)
                guard count > 0 else { return nil }
                prevIdx = count - 1
            }

            guard let prevModel = model(at: prevIdx, inChapter: prevChap) else { return nil }
            let prevVC = dequeueIdlePageVC(excluding: viewController)
            configurePageVC(prevVC, with: prevModel)
            return prevVC
        }
    }

    public func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        guard let info = pageInfo(for: viewController) else { return nil }
        let currentChap = info.chapterIndex
        let currentIdx = info.pageIndex
        let currentChapterTotal = pageCount(inChapter: currentChap)

        if isDoubleSided {
            // 仿真翻页 (PageCurl 双面渲染):
            // 1. 如果传入的是正面内容页，其后一页是当前页面的背面透光反转页
            if !(viewController is MTSKReadPageContainerBg), let currentVC = viewController as? MTSKReadPageViewController {
                let bgVC = dequeueIdleBgVC(excluding: viewController)
                bgVC.chapterIndex = currentChap
                bgVC.pageIndex = currentIdx
                bgVC.applyBackTint(themeBackgroundColor)
                if currentVC.view.bounds.width <= 1 || currentVC.view.bounds.height <= 1 {
                    currentVC.view.frame = self.view.bounds
                }
                currentVC.view.layoutIfNeeded()
                bgVC.mirrored(by: currentVC.view)
                return bgVC
            } else {
                // 2. 如果传入的是背面透光反转页，其后一页是 (nextChap, nextIdx) 的正面内容
                let nextChap: Int
                let nextIdx: Int
                if currentIdx < currentChapterTotal - 1 {
                    nextChap = currentChap
                    nextIdx = currentIdx + 1
                } else {
                    nextChap = currentChap + 1
                    guard pageCount(inChapter: nextChap) > 0 else { return nil }
                    nextIdx = 0
                }

                guard let nextModel = model(at: nextIdx, inChapter: nextChap) else { return nil }
                let nextVC = dequeueIdlePageVC(excluding: viewController)
                configurePageVC(nextVC, with: nextModel)
                return nextVC
            }
        } else {
            // 左右平移 / 上下平移 (Scroll):
            let nextChap: Int
            let nextIdx: Int
            if currentIdx < currentChapterTotal - 1 {
                nextChap = currentChap
                nextIdx = currentIdx + 1
            } else {
                nextChap = currentChap + 1
                guard pageCount(inChapter: nextChap) > 0 else { return nil }
                nextIdx = 0
            }

            guard let nextModel = model(at: nextIdx, inChapter: nextChap) else { return nil }
            let nextVC = dequeueIdlePageVC(excluding: viewController)
            configurePageVC(nextVC, with: nextModel)
            return nextVC
        }
    }

    // MARK: - UIPageViewControllerDelegate

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        willTransitionTo pendingViewControllers: [UIViewController]
    ) {
        currentVisiblePageVC?.clearSelection()
        guard !programmaticTransition else { return }
        isAnimatingTransition = true
        armTransitionWatchdog()
        pageDelegate?.pageContainerDidBeginUserNavigation(self)
    }

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        guard !programmaticTransition else { return }
        defer {
            waterRipple?.reset()
            if turnPageType == Self.lightWipeTurnPageType {
                lightWipeCoordinator.resetAll(in: horizontalScrollView)
                if let scrollView = horizontalScrollView {
                    applyScrollEffect(in: scrollView)
                }
            }
            isAnimatingTransition = false
            disarmTransitionWatchdog()
            schedulePendingPresentation()
        }
        guard completed, let visibleVC = currentVisiblePageVC, let model = visibleVC.pageModel else { return }
        promoteChapterIfNeeded(to: model.chapterIndex, pageIndex: model.pageIndex)
        reportPositionUnlessSuperseded(reason: .userNavigation)
        if pendingSpeakingPageIndex == self.currentPageIndex {
            visibleVC.updateSpeakingRanges(left: pendingSpeakingLeftRange, right: pendingSpeakingRightRange)
            pendingSpeakingPageIndex = nil
            pendingSpeakingLeftRange = nil
            pendingSpeakingRightRange = nil
        }
    }

    // MARK: - MTSKReadPageViewControllerDelegate

    public func pageViewControllerDidTapCenter(_ controller: MTSKReadPageViewController) {
        pageDelegate?.pageContainerDidTapCenter(self)
    }

    public func pageViewControllerDidTapPrevious(_ controller: MTSKReadPageViewController) {
        pageDelegate?.pageContainerDidBeginUserNavigation(self)
        gotoPreviousPage(animated: pageTurnAnimationEnabled)
    }

    public func pageViewControllerDidTapNext(_ controller: MTSKReadPageViewController) {
        pageDelegate?.pageContainerDidBeginUserNavigation(self)
        gotoNextPage(animated: pageTurnAnimationEnabled)
    }

    public func pageViewController(_ controller: MTSKReadPageViewController, configureRole selection: ReaderRoleSelection) {
        pageDelegate?.pageContainer(self, configureRole: selection)
    }

    public func pageViewController(_ controller: MTSKReadPageViewController, didSelectText text: String) {
        pageDelegate?.pageContainer(self, didSelectText: text)
    }

    public func pageViewController(_ controller: MTSKReadPageViewController, didPerformAction context: ReaderSelectionActionContext) {
        pageDelegate?.pageContainer(self, didPerformAction: context)
    }
}
