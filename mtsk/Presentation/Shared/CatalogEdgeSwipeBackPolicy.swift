import CoreGraphics

/// Pure threshold policy for the full-screen catalog's edge swipe-back.
/// Keeping it separate makes the interaction testable without UIKit.
enum CatalogEdgeSwipeBackPolicy {
    static let dismissDistance: CGFloat = 80
    static let predictedDismissDistance: CGFloat = 160

    static func shouldDismiss(translation: CGFloat, predictedEndTranslation: CGFloat) -> Bool {
        translation >= dismissDistance || predictedEndTranslation >= predictedDismissDistance
    }
}
