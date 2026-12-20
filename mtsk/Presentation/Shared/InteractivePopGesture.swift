import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// SwiftUI hides the navigation bar on most screens, which also disables the
/// system interactive pop gesture. Re-enable it once the stack has more than
/// one screen; root screens keep it disabled.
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
    @ViewBuilder
    func enablesInteractivePopGesture() -> some View {
        #if canImport(UIKit)
        background(InteractivePopGestureEnabler().frame(width: 0, height: 0))
        #else
        self
        #endif
    }
}
