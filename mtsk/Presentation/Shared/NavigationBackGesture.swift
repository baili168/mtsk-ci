import SwiftUI
#if canImport(UIKit)
import UIKit

/// Keep UIKit's interactive transition and SwiftUI's navigation binding together.
/// Custom navigation bars only replace the gesture's start policy, not its target.
struct NavigationBackGesture: UIViewControllerRepresentable {
    var isEnabled = true
    /// 非空时，系统返回手势只当作「用户想返回」的信号：不 pop，改为调用它（例如先问要不要加入书架）。
    /// 用系统手势而不是自己盖一层视图，点按照常落到下面的页面上。
    var onInterceptedBack: (() -> Void)? = nil
    /// 页面要「隐藏」导航栏、但栏和返回键实际保留着（全透明）：iOS 26 起栏一隐藏（或没有返回键），
    /// 系统返回手势就收不到触摸。这里把栏占的安全区退回给页面，并让触摸穿过栏落到页面自己的顶栏上。
    var keepsInvisibleBar = false
    var onBodySwipeBack: (() -> Void)? = nil

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.allowsBack = isEnabled
        controller.onInterceptedBack = onInterceptedBack
        controller.keepsInvisibleBar = keepsInvisibleBar
        controller.onBodySwipeBack = onBodySwipeBack
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.allowsBack = isEnabled
        controller.onInterceptedBack = onInterceptedBack
        controller.keepsInvisibleBar = keepsInvisibleBar
        controller.onBodySwipeBack = onBodySwipeBack
        controller.applyInvisibleBar()
        controller.installIfVisible()
    }

    static func dismantleUIViewController(_ controller: Controller, coordinator: ()) {
        controller.stopObservingBar()
        controller.restoreDelegate()
        controller.restoreInsets()
    }

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var allowsBack = true
        var onInterceptedBack: (() -> Void)?
        private var installations: [GestureDelegate] = []
        private var hasAppeared = false
        private var isInAppearanceCycle = false
        var keepsInvisibleBar = false
        var onBodySwipeBack: (() -> Void)?
        private var bodyBackPan: UIPanGestureRecognizer?
        /// 退回安全区的是本页在导航栈里的那一层控制器（不是 SwiftUI 插进来的中间层）。
        private weak var insetHost: UIViewController?
        private var originalAdditionalTop: CGFloat?
        private var lastKnownPositiveWindowTop: CGFloat = 0
        private var hasTransferredInsetOwnership = false
        private var isApplyingBar = false
        private var barOpacityObservation: NSKeyValueObservation?
        private weak var observedBar: UINavigationBar?
        /// 当前是哪一页把导航栏藏成透明的：只有它能在离开时把栏恢复。
        private static let barOwners = NSMapTable<UINavigationController, Controller>.weakToWeakObjects()
        private static let insetOwners = NSMapTable<UIViewController, Controller>.weakToWeakObjects()

        /// Only the visible destination may change its navigation container.
        /// Searching the window hierarchy can select a sibling stack or a sheet.
        private var visibleNavigationController: UINavigationController? {
            guard viewIfLoaded?.window != nil,
                  let navigation = navigationController,
                  let top = navigation.topViewController else { return nil }
            var ancestor: UIViewController? = self
            while let current = ancestor {
                if current === top { return navigation }
                ancestor = current.parent
            }
            // SwiftUI can interpose a hosting controller in the containment tree.
            if let topView = top.viewIfLoaded, view.isDescendant(of: topView) {
                return navigation
            }
            return nil
        }

        override func loadView() {
            view = UIView(frame: .zero)
            view.isUserInteractionEnabled = false
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            NotificationCenter.default.addObserver(self, selector: #selector(sceneWillDeactivate(_:)),
                name: UIScene.willDeactivateNotification, object: nil)
            NotificationCenter.default.addObserver(self, selector: #selector(sceneDidActivate(_:)),
                name: UIScene.didActivateNotification, object: nil)
        }

        @objc private func sceneWillDeactivate(_ notification: Notification) {
            guard let scene = notification.object as? UIScene,
                  viewIfLoaded?.window?.windowScene === scene,
                  let navigation = visibleNavigationController,
                  keepsInvisibleBar, Self.barOwners.object(forKey: navigation) === self else { return }
            // UIKit can restore the bar opacity while taking the app switcher snapshot.
            // Hide its layer without changing the navigation bar's layout or gesture state.
            Self.setSnapshotBarHidden(true, in: navigation)
        }

        @objc private func sceneDidActivate(_ notification: Notification) {
            guard let scene = notification.object as? UIScene,
                  viewIfLoaded?.window?.windowScene === scene,
                  hasAppeared, let navigation = visibleNavigationController else { return }
            // Returning from Control Center need not trigger viewDidAppear or a
            // layout pass. UIKit can restore the bar's alpha during that interval.
            applyInvisibleBar()
            if Self.barOwners.object(forKey: navigation) === self {
                Self.setSnapshotBarHidden(false, in: navigation)
            }
            installIfVisible()
            view.setNeedsLayout()
        }

        override func viewSafeAreaInsetsDidChange() {
            super.viewSafeAreaInsetsDidChange()
            applyInvisibleBar()
        }

        override func viewWillLayoutSubviews() {
            super.viewWillLayoutSubviews()
            applyInvisibleBar()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            isInAppearanceCycle = true
            // 推入/返回动画开始前就认领导航栏，跟着转场一起变透明，不会先闪出来。
            applyInvisibleBar(alongsideTransition: true)
            navigationController?.transitionCoordinator?.animate(alongsideTransition: nil) { [weak self] _ in
                self?.applyInvisibleBar()
                self?.installIfVisible()
            }
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            hasAppeared = true
            applyInvisibleBar()
            installIfVisible()
            DispatchQueue.main.async { [weak self] in
                self?.applyInvisibleBar()
                self?.installIfVisible()
            }
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            hasAppeared = false
            isInAppearanceCycle = false
            stopObservingBar()
            releaseBar()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            applyInvisibleBar()
            installIfVisible()
        }

        /// 栏还占着顶部：栏全透明、不接触摸（返回键得留着，系统返回手势才认）。栏是否计入本页安全区
        /// 因页而异（有的页面整体避开栏，有的不避），所以只按实测把多出的那段退掉，不按栏高硬减。
        /// 首次推入、尚未取得安全区时不动；已有补偿时则允许从 0 恢复，避免弹窗/外部打开后卡在顶部。
        /// 抵消量最多为导航栏自身高度：布局回调可能读到尚未反映 additionalSafeAreaInsets 的旧安全区，
        /// 不能把这份旧值反复当成新的栏占位，连状态栏安全区也一起扣掉。
        func applyInvisibleBar(alongsideTransition: Bool = false) {
            guard !isApplyingBar, !hasTransferredInsetOwnership, let navigation = navigationController,
                  let page = pageController(in: navigation),
                  navigation.topViewController === page else { return }
            isApplyingBar = true
            defer { isApplyingBar = false }
            if keepsInvisibleBar || insetHost === page {
                var insets = page.additionalSafeAreaInsets
                var target: CGFloat?
                if !keepsInvisibleBar {
                    target = originalAdditionalTop
                } else if let window = page.view.window,
                          window.windowScene?.activationState != .foregroundInactive,
                          window.windowScene?.activationState != .background,
                          (page.view.safeAreaInsets.top > 0 || insetHost === page) {
                    if insetHost !== page {
                        // SwiftUI can replace the bridge while keeping its page.
                        // Transfer the original baseline, never adopt a previous
                        // bridge's negative compensation as a new baseline.
                        let previous = Self.insetOwners.object(forKey: page)
                        originalAdditionalTop = previous?.originalAdditionalTop ?? insets.top
                        if let prevTop = previous?.lastKnownPositiveWindowTop, prevTop > lastKnownPositiveWindowTop {
                            lastKnownPositiveWindowTop = prevTop
                        }
                        previous?.hasTransferredInsetOwnership = true
                        previous?.stopObservingBar()
                        previous?.insetHost = nil
                        previous?.originalAdditionalTop = nil
                        insetHost = page
                        Self.insetOwners.setObject(self, forKey: page)
                    }
                    if window.safeAreaInsets.top > 0 {
                        lastKnownPositiveWindowTop = window.safeAreaInsets.top
                    } else if window.traitCollection.userInterfaceIdiom == .phone,
                              window.bounds.width > window.bounds.height {
                        // In iPhone landscape the top notch/status-bar clearance legitimately
                        // becomes zero; do not carry portrait safe-area compensation across rotation.
                        lastKnownPositiveWindowTop = 0
                    }
                    let effectiveWindowTop = max(window.safeAreaInsets.top, lastKnownPositiveWindowTop)
                    let baselineTop = originalAdditionalTop ?? 0
                    let bar = navigation.navigationBar
                    let barHeight = navigation.isNavigationBarHidden ? 0 : bar.bounds.height
                    // UIKit clamps safeAreaInsets at zero. When our negative
                    // compensation clamped the page's top inset to zero (for
                    // example when a modal sheet or status-bar transition
                    // strips the status-bar inset), temporarily restore the
                    // baseline so UIKit exposes the true uncompensated inset.
                    if page.view.safeAreaInsets.top <= 0, insets.top < 0 {
                        insets.top = 0
                        page.additionalSafeAreaInsets = insets
                        page.view.layoutIfNeeded()
                    }
                    let pageMinYInWindow = max(0, page.view.convert(page.view.bounds, to: window).minY - window.bounds.minY)
                    let physicalTop = max(0, effectiveWindowTop - pageMinYInWindow)
                    let systemSafeAreaTop = page.view.safeAreaInsets.top - insets.top
                    let compensation: CGFloat
                    if systemSafeAreaTop <= 0 {
                        compensation = 0
                    } else {
                        // When a modal sheet or transient status-bar update strips the
                        // status-bar inset from `page.view` while `page.view` still sits
                        // at the top of the window (`systemSafeAreaTop == barHeight`),
                        // keep the physical status-bar clearance instead of subtracting
                        // `barHeight` and collapsing `page.view.safeAreaInsets.top` to 0.
                        let maxPositiveCompensation = (!navigation.isNavigationBarHidden && pageMinYInWindow < effectiveWindowTop)
                            ? max(0, physicalTop - barHeight)
                            : 0
                        compensation = max(-barHeight, min(maxPositiveCompensation, physicalTop - systemSafeAreaTop))
                    }
                    target = baselineTop + compensation
                }
                if let target, abs(insets.top - target) > 0.5 {
                    insets.top = target
                    page.additionalSafeAreaInsets = insets
                }
                if !keepsInvisibleBar { restoreInsets() }
            }
            // 只有导航栈顶这一页能决定栏的样子（返回动画里下面那页也会收到 viewWillAppear，此时它已是栈顶）。
            guard navigation.topViewController === page else { return }
            let owners = Self.barOwners
            if keepsInvisibleBar {
                owners.setObject(self, forKey: navigation)
                observeBarRestyling(in: navigation)
                Self.setBar(of: navigation, visible: false, alongsideTransition: alongsideTransition)
            } else if owners.object(forKey: navigation) != nil {
                stopObservingBar()
                owners.removeObject(forKey: navigation)
                Self.setBar(of: navigation, visible: true, alongsideTransition: alongsideTransition)
            }
        }

        /// SwiftUI may restore the bar after its own appearance/layout update.
        /// Restore the active page's transparent bar in the same frame as the
        /// restyling, before the native bar or its extra inset can be drawn.
        private func observeBarRestyling(in navigation: UINavigationController) {
            let bar = navigation.navigationBar
            guard observedBar !== bar else { return }
            observedBar = bar
            let reconcile: @MainActor () -> Void = { [weak self, weak navigation] in
                guard let self, let navigation,
                      (self.hasAppeared || self.isInAppearanceCycle),
                      self.keepsInvisibleBar,
                      self.visibleNavigationController === navigation,
                      Self.barOwners.object(forKey: navigation) === self else { return }
                UIView.performWithoutAnimation {
                    self.applyInvisibleBar()
                    navigation.navigationBar.layer.removeAnimation(forKey: "opacity")
                }
            }
            barOpacityObservation = bar.layer.observe(\.opacity, options: .new) { _, change in
                guard let opacity = change.newValue, opacity > 0 else { return }
                if Thread.isMainThread {
                    MainActor.assumeIsolated { reconcile() }
                } else {
                    DispatchQueue.main.async { reconcile() }
                }
            }
        }

        func stopObservingBar() {
            barOpacityObservation = nil
            observedBar = nil
        }

        func restoreInsets() {
            if let page = insetHost, let originalAdditionalTop,
               Self.insetOwners.object(forKey: page) === self {
                var insets = page.additionalSafeAreaInsets
                insets.top = originalAdditionalTop
                page.additionalSafeAreaInsets = insets
                Self.insetOwners.removeObject(forKey: page)
            }
            insetHost = nil
            originalAdditionalTop = nil
        }

        /// 离开时不立刻把栏变回来：等转场结束，没有别的页面认领（例如推入的页面没有这套处理）才恢复。
        private func releaseBar() {
            guard let navigation = navigationController,
                  Self.barOwners.object(forKey: navigation) === self else { return }
            let restore = { [weak self, weak navigation] in
                // 返回手势中途取消时本页又回到栈顶，栏保持透明。
                guard let self, let navigation, Self.barOwners.object(forKey: navigation) === self,
                      navigation.topViewController !== self.pageController(in: navigation) else { return }
                Self.barOwners.removeObject(forKey: navigation)
                Self.setBar(of: navigation, visible: true, alongsideTransition: false)
            }
            if let coordinator = navigation.transitionCoordinator {
                coordinator.animate(alongsideTransition: nil) { _ in restore() }
            } else {
                restore()
            }
        }

        private static func setBar(of navigation: UINavigationController, visible: Bool, alongsideTransition: Bool) {
            let bar = navigation.navigationBar
            if visible { setSnapshotBarHidden(false, in: navigation) }
            bar.isUserInteractionEnabled = visible
            // 看不见的栏和返回键也不能让 VoiceOver 读到：页面有自己的顶栏和返回键。
            bar.accessibilityElementsHidden = !visible
            let alpha: CGFloat = visible ? 1 : 0
            if alongsideTransition, let coordinator = navigation.transitionCoordinator {
                bar.alpha = alpha
                _ = coordinator.animate(alongsideTransition: { _ in bar.alpha = alpha }) { _ in
                    if barOwners.object(forKey: navigation) != nil, !visible {
                        bar.alpha = 0
                    }
                }
                return
            }
            guard bar.alpha != alpha else { return }
            bar.alpha = alpha
        }

        private static func setSnapshotBarHidden(_ hidden: Bool, in navigation: UINavigationController) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            navigation.navigationBar.layer.isHidden = hidden
            CATransaction.commit()
        }

        private func pageController(in navigation: UINavigationController) -> UIViewController? {
            var current: UIViewController? = self
            while let candidate = current {
                if candidate.parent === navigation { return candidate }
                current = candidate.parent
            }
            return nil
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            restoreDelegate()
            // Covered pages must not retain compensation calculated for the
            // previous status-bar mode. Recompute when this page returns.
            restoreInsets()
        }

        func installIfVisible() {
            guard hasAppeared, !hasTransferredInsetOwnership,
                  let navigation = visibleNavigationController else { return }
            // 统一精简系统返回按钮，去掉「返回」文字，避免 iOS 26/27 玻璃胶囊进页时宽度重算左移。
            for vc in navigation.viewControllers where vc.navigationItem.backButtonDisplayMode != .minimal {
                vc.navigationItem.backButtonDisplayMode = .minimal
            }
            if let edge = navigation.interactivePopGestureRecognizer {
                install(on: edge, isContentGesture: false)
            }
            // Keep UIKit's transition targets and arbitration. No private KVC or
            // orphan pan recognizer is needed for a wider start region on iOS 26.
            if #available(iOS 26.0, *), let content = navigation.interactiveContentPopGestureRecognizer {
                install(on: content, isContentGesture: true)
            }
            installBodyBackPan(in: navigation)
        }

        private func install(on gesture: UIGestureRecognizer, isContentGesture: Bool) {
            let enabled = allowsBack && (!isContentGesture || onBodySwipeBack == nil)
            if let installed = gesture.delegate as? GestureDelegate, installed.owner === self {
                if gesture.isEnabled != enabled { gesture.isEnabled = enabled }
                return
            }
            let previous = gesture.delegate as? GestureDelegate
            let delegate = GestureDelegate(
                owner: self, gesture: gesture,
                original: previous != nil ? previous?.original : gesture.delegate,
                originalEnabled: previous?.originalEnabled ?? gesture.isEnabled,
                isContentGesture: isContentGesture
            )
            installations.removeAll { $0.gesture === gesture }
            installations.append(delegate)
            gesture.delegate = delegate
            if gesture.isEnabled != enabled { gesture.isEnabled = enabled }
        }

        private func installBodyBackPan(in navigation: UINavigationController) {
            guard allowsBack, onBodySwipeBack != nil else {
                removeBodyBackPan()
                return
            }
            guard bodyBackPan == nil, let body = navigation.topViewController?.viewIfLoaded else { return }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(finishBodyBack(_:)))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            if let edge = navigation.interactivePopGestureRecognizer {
                pan.require(toFail: edge)
            }
            body.addGestureRecognizer(pan)
            bodyBackPan = pan
        }

        private func removeBodyBackPan() {
            if let pan = bodyBackPan { pan.view?.removeGestureRecognizer(pan) }
            bodyBackPan = nil
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = bodyBackPan, gestureRecognizer === pan, let body = pan.view,
                  let navigation = visibleNavigationController, canUseBackGesture(in: navigation) else { return false }
            let initialX = pan.location(in: body).x - pan.translation(in: body).x
            let velocity = pan.velocity(in: body)
            return initialX >= 32 && velocity.x > abs(velocity.y) * 1.5
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            otherGestureRecognizer.view is UIScrollView
        }

        @objc private func finishBodyBack(_ pan: UIPanGestureRecognizer) {
            guard pan.state == .ended, let body = pan.view, let navigation = visibleNavigationController,
                  canUseBackGesture(in: navigation) else { return }
            let translation = pan.translation(in: body)
            guard translation.x >= 64, translation.x > abs(translation.y) * 1.5 else { return }
            onBodySwipeBack?()
        }

        func restoreDelegate() {
            removeBodyBackPan()
            for installation in installations {
                guard let gesture = installation.gesture else { continue }
                guard gesture.delegate === installation else { continue }
                gesture.delegate = installation.original
                if gesture.isEnabled != installation.originalEnabled { gesture.isEnabled = installation.originalEnabled }
            }
            installations.removeAll()
        }

        private func canUseBackGesture(in navigation: UINavigationController) -> Bool {
            allowsBack && navigation.viewControllers.count > 1 && navigation.transitionCoordinator == nil
                && navigation.presentedViewController == nil && navigation.topViewController?.presentedViewController == nil
        }

        private func canBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let navigation = visibleNavigationController, canUseBackGesture(in: navigation) else { return false }
            if let pan = gesture as? UIPanGestureRecognizer {
                let velocity = pan.velocity(in: gesture.view)
                let translation = pan.translation(in: gesture.view)
                guard velocity.x > 0, translation.x >= 0, abs(velocity.x) > abs(velocity.y) * 1.2 else { return false }
            }
            return beginOrIntercept()
        }

        /// 方向等条件都满足之后：要拦截就通知调用方并拒绝开始，否则放行系统返回。
        func beginOrIntercept() -> Bool {
            guard let onInterceptedBack else { return true }
            DispatchQueue.main.async(execute: onInterceptedBack)
            return false
        }

        /// Each system gesture has its own delegate and original state. A covered
        /// page cannot steal them back during a late SwiftUI update or teardown.
        private final class GestureDelegate: NSObject, UIGestureRecognizerDelegate {
            weak var owner: Controller?
            weak var gesture: UIGestureRecognizer?
            weak var original: UIGestureRecognizerDelegate?
            let originalEnabled: Bool
            let isContentGesture: Bool

            init(owner: Controller, gesture: UIGestureRecognizer, original: UIGestureRecognizerDelegate?,
                 originalEnabled: Bool, isContentGesture: Bool) {
                self.owner = owner
                self.gesture = gesture
                self.original = original
                self.originalEnabled = originalEnabled
                self.isContentGesture = isContentGesture
            }

            func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
                owner?.canBegin(gestureRecognizer) == true
            }

            func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
                guard let owner, owner.allowsBack,
                      let navigation = owner.visibleNavigationController,
                      navigation.viewControllers.count > 1 else { return false }
                if isContentGesture {
                    guard let container = gestureRecognizer.view ?? navigation.viewIfLoaded else { return false }
                    let location = touch.location(in: container)
                    let leadingWidth = min(180, max(140, container.bounds.width * 0.38))
                    guard location.x >= 0, location.x <= leadingWidth else { return false }
                }
                return original?.gestureRecognizer?(gestureRecognizer, shouldReceive: touch) ?? true
            }

            override func responds(to selector: Selector!) -> Bool {
                super.responds(to: selector) || original?.responds(to: selector) == true
            }

            override func forwardingTarget(for selector: Selector!) -> Any? {
                if original?.responds(to: selector) == true { return original }
                return super.forwardingTarget(for: selector)
            }
        }
    }
}
#endif

/// The reader's toolbar-open body surface. A drag may begin anywhere in the
/// left portion of the body; this is deliberately wider than an edge gesture.
struct ReaderChromeInteractionSurface: View {
    let allowsReturn: Bool
    let onHideChrome: () -> Void
    let onReturn: () -> Void

    var body: some View {
        GeometryReader { geometry in
            Color.black.opacity(0.001)
                .contentShape(Rectangle())
                .onTapGesture(perform: onHideChrome)
                .gesture(
                    DragGesture(minimumDistance: 18)
                        .onEnded { value in
                            let shouldReturn = allowsReturn && value.startLocation.x >= 0
                                && value.startLocation.x <= geometry.size.width * 0.37
                                && value.translation.width >= 56
                                && value.translation.width > abs(value.translation.height) * 1.5
                            if shouldReturn {
                                onReturn()
                            }
                        }
                )
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

extension View {
    /// Attach only to a visible reader header, so vertical reading remains scrollable.
    func readerHeaderPullDown(isEnabled: Bool, onExit: @escaping () -> Void) -> some View {
        simultaneousGesture(
            DragGesture(minimumDistance: 18)
                .onEnded { value in
                    guard isEnabled,
                          value.translation.height >= 72,
                          value.translation.height > abs(value.translation.width) * 1.5 else { return }
                    onExit()
                }
        )
    }
}
