import SwiftUI

@MainActor
final class RootAppStateController: ObservableObject {
    @Published var toastMessage: String?

    private var toastTask: Task<Void, Never>?

    func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run {
                guard self?.toastMessage == message else { return }
                self?.toastMessage = nil
            }
        }
    }

    func handleSourceMutationNotification(
        _ notification: Notification,
        action: LegadoSourceMutation,
        container: DependencyContainer,
        sourceLibraryViewModel: SourceLibraryViewModel,
        discoverViewModel: DiscoverViewModel
    ) {
        guard let key = notification.userInfo?["sourceKey"] as? String else { return }
        Task {
            do {
                let displayName = try await container.sourceRepository.applyLegadoMutation(action, sourceKey: key)
                showToast(action.successMessage(sourceName: displayName))
                if sourceLibraryViewModel.isLoaded {
                    // RootView refreshes an already-opened discovery catalog on publication.
                    await sourceLibraryViewModel.loadSources()
                } else if discoverViewModel.hasLoadedSourceCatalog {
                    await discoverViewModel.refreshSourceCatalog()
                }
            } catch {
                showToast(action.failureMessage(error.localizedDescription))
            }
        }
    }
}

private extension LegadoSourceMutation {
    func successMessage(sourceName: String) -> String {
        switch self {
        case .disable:
            String(localized: "已禁用书源：\(sourceName)")
        case .delete:
            String(localized: "已删除书源：\(sourceName)")
        }
    }

    func failureMessage(_ reason: String) -> String {
        switch self {
        case .disable:
            String(localized: "禁用书源失败：\(reason)")
        case .delete:
            String(localized: "删除书源失败：\(reason)")
        }
    }
}
