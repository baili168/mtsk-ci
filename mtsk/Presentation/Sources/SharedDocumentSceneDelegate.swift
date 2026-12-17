import UIKit

/// Keep the system's configuration for all other roles, in particular CarPlay.
/// SwiftUI still owns the WindowGroup, navigation, and non-document URL handling.
@MainActor
final class SharedDocumentAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = session.configuration
        if session.role == .windowApplication { configuration.delegateClass = SharedDocumentSceneDelegate.self }
        return configuration
    }
}

@MainActor
final class SharedDocumentSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        receive(options.urlContexts, in: scene)
    }

    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        receive(contexts, in: scene)
    }

    private func receive(_ contexts: Set<UIOpenURLContext>, in scene: UIScene) {
        guard let scene = scene as? UIWindowScene else { return }
        for context in contexts where SharedSourceDocument.accepts(context.url) {
            SharedDocumentInbox.shared.receive(context.url, in: scene)
        }
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        SharedDocumentInbox.shared.disconnect(scene)
    }
}

/// Cold launches may deliver URL contexts before the SwiftUI window even
/// exists. Hold the scope granted to the original URL until its presenter
/// takes ownership. Never route an inactive session's files to a different one.
@MainActor
final class SharedDocumentInbox {
    static let shared = SharedDocumentInbox()

    private final class Slot {
        weak var recipient: SharedSourcePresenter?
        var pending: [SharedSourceDocument] = []
    }
    private var slots: [ObjectIdentifier: Slot] = [:]

    private func slot(_ scene: UIWindowScene) -> Slot {
        let key = ObjectIdentifier(scene)
        if let slot = slots[key] { return slot }
        let created = Slot()
        slots[key] = created
        return created
    }

    func receive(_ url: URL, in scene: UIWindowScene) {
        guard SharedSourceDocument.accepts(url) else { return }
        let slot = slot(scene)
        let document = SharedSourceDocument(url, didAccess: url.startAccessingSecurityScopedResource())
        if let recipient = slot.recipient { recipient.acceptDocument(document) }
        else if !slot.pending.contains(where: { $0.original == url }) { slot.pending.append(document) }
    }

    func bind(_ recipient: SharedSourcePresenter, to scene: UIWindowScene) {
        let slot = slot(scene)
        slot.recipient = recipient
        let pending = slot.pending
        slot.pending.removeAll()
        for document in pending { recipient.acceptDocument(document) }
    }

    func disconnect(_ scene: UIScene) { slots.removeValue(forKey: ObjectIdentifier(scene)) }
}
