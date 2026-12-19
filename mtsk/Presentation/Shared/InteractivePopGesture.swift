import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// SwiftUI hides the navigation bar on most screens, which also disables the
/// system interactive pop gesture. This re-enables it once the stack has more
/// than one screen, without touching single-root screens (drawer/bookshelf).
#if canImport(UIKit)
private struct InteractivePopGestureEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.enableIfPossible()
    }

    final class Controller: UIViewController {
        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            enableIfPossible()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            enableIfPossible()
        }

        func enableIfPossible() {
            var candidate: UIViewController? = self
            while let controller = candidate {
                if let navigation = controller.navigationController,
                   navigation.viewControllers.count > 1,
                   let gesture = navigation.interactivePopGestureRecognizer {
                    gesture.isEnabled = true
                    gesture.delegate = nil
                    return
                }
                candidate = controller.parent
            }
        }
    }
}
#endif

extension View {
    /// Keeps the native left-edge swipe-back available on screens with a hidden
    /// navigation bar. Safe on the root screen: the gesture stays disabled there.
    @ViewBuilder
    func enablesInteractivePopGesture() -> some View {
        #if canImport(UIKit)
        background(InteractivePopGestureEnabler().frame(width: 0, height: 0))
        #else
        self
        #endif
    }
}
