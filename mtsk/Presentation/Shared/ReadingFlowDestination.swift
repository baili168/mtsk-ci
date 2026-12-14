import SwiftUI

extension View {
    /// On iOS 16.2 a nested navigation push can leave the previous screen
    /// laying out indefinitely. Give each reading step its own presentation
    /// boundary while keeping the parent (and its scroll position) alive.
    @ViewBuilder
    func readingFlowDestination<Item: Identifiable, Destination: View>(
        item: Binding<Item?>,
        @ViewBuilder destination: @escaping (Item) -> Destination
    ) -> some View {
        if #available(iOS 17, *) {
            compatibleNavigationDestination(item: item, destination: destination)
        } else {
            fullScreenCover(item: item) { value in
                CompatibleNavigationRoot { destination(value) }
            }
        }
    }
}
