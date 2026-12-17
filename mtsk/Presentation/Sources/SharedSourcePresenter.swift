import SwiftUI
import UIKit

/// Bound to the receiving WindowGroup, not a particular navigation route. The anchor
/// remembers its window even when UIKit removes the root view behind a full screen cover.
struct SharedSourceWindowAnchor: UIViewRepresentable {
    let presenter: SharedSourcePresenter
    final class Anchor: UIView {
        weak var presenter: SharedSourcePresenter?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { presenter?.attach(window) }
        }
    }
    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.presenter = presenter
        anchor.isUserInteractionEnabled = false
        return anchor
    }
    func updateUIView(_ uiView: Anchor, context: Context) {
        uiView.presenter = presenter
        if let window = uiView.window { presenter.attach(window) }
    }
}

@MainActor
final class SharedSourcePresenter: NSObject, ObservableObject {
    private final class FileLease {
        let url: URL
        let didAccess: Bool
        init(_ url: URL, didAccess: Bool) { self.url = url; self.didAccess = didAccess }
        deinit { if didAccess { url.stopAccessingSecurityScopedResource() } }
    }
    private enum Input {
        case files([SharedSourceDocument])
        case links(String)
        case backup(FileLease)
    }
    private weak var owner: UIWindow?
    private weak var receivingScene: UIWindowScene?
    private weak var previousKey: UIWindow?
    private var overlay: UIWindow?
    private let container: DependencyContainer
    private var queue: [Input] = []
    private var active: UUID?
    private var ready = false
    private var onImported: (() -> Void)?
    private var scheduled = false

    init(container: DependencyContainer) {
        self.container = container
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(didActivate(_:)),
                                               name: UIScene.didActivateNotification, object: nil)
    }

    func attach(_ window: UIWindow) {
        owner = window
        if let scene = window.windowScene { receivingScene = scene }
        schedule()
    }
    func enable() { ready = true; schedule() }
    @objc private func didActivate(_ note: Notification) {
        if let scene = note.object as? UIWindowScene, scene === receivingScene { schedule() }
    }

    func receive(_ file: URL, didAccess: Bool, library: SourceLibraryViewModel,
                 routeOther: @escaping @MainActor (URL, ExternalFileImportKind) async -> Void) {
        // Capture the provider's bytes immediately, even when another preview
        // is open. The sender may remove the original as soon as we activate.
        let document = SharedSourceDocument(file, didAccess: didAccess, routeOther: routeOther)
        if case .files(let pending) = queue.last {
            guard !pending.contains(where: { $0.original == file }) else { return }
            queue[queue.count - 1] = .files(pending + [document])
        } else { queue.append(.files([document])) }
        container.logger.logRuntime("external document received type=\(file.pathExtension.lowercased())", category: "source")
        refreshAfterImport(library)
        schedule()
    }

    func enqueue(links: String, library: SourceLibraryViewModel) {
        queue.append(.links(links))
        refreshAfterImport(library)
        schedule()
    }

    func enqueueBackup(_ url: URL, didAccess: Bool) {
        queue.append(.backup(FileLease(url, didAccess: didAccess)))
        schedule()
    }

    private func refreshAfterImport(_ library: SourceLibraryViewModel) {
        onImported = { [weak library] in Task { await library?.loadSources() } }
    }

    private func schedule() {
        guard ready, active == nil, !queue.isEmpty, !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduled = false
            self?.showNext()
        }
    }

    private func showNext() {
        guard active == nil, !queue.isEmpty, let scene = owner?.windowScene ?? receivingScene,
              scene.activationState == .foregroundActive else { return }
        let input = queue.removeFirst()
        let token = UUID()
        active = token
        if case .backup(let lease) = input {
            let controller = container.localBackupController
            let page = CompatibleNavigationRoot {
                LocalBackupPage(controller: controller, incomingFile: lease.url,
                    finishExternal: { [weak self, lease] in
                        withExtendedLifetime(lease) { self?.finish(token, imported: false) }
                    })
            }
            present(page, in: scene)
            return
        }
        let model = SourceLibraryViewModel(importSourcesUseCase: container.importSourcesUseCase,
            sourceRepository: container.sourceRepository, logger: container.logger,
            fetchSourceBookWorldUseCase: container.fetchSourceBookWorldUseCase,
            replaySourceWorkflowUseCase: container.replaySourceWorkflowUseCase,
            discoverEntryResolver: container.discoverEntryResolver, sourceCheckService: container.sourceCheckService,
            checkCoordinator: container.sourceCheckCoordinator)
        let page = SharedSourcePage(library: model, prepare: { [weak self] in
            switch input {
            case .files(let files):
                var sources: [URL] = []
                var failures = 0
                for document in files {
                    guard !Task.isCancelled else { return }
                    do {
                        if let source = try await document.sourceURL() { sources.append(source) }
                    } catch { failures += 1 }
                }
                guard !Task.isCancelled else { return }
                self?.container.logger.logRuntime("external document ready count=\(sources.count) unreadable=\(failures)", category: "source")
                if sources.isEmpty && failures == 0 { self?.finish(token, imported: false); return }
                if !sources.isEmpty { await model.previewFileImport(at: sources) }
                if failures > 0 { model.reportUnreadableSharedFiles(failures) }
                self?.container.logger.logRuntime("external source preview items=\(model.importPreview?.items.count ?? 0)", category: "source")
            case .links(let text):
                await model.importFromURL(text, subscribeAll: true)
            case .backup: return
            }
        }, finish: { [weak self] imported in self?.finish(token, imported: imported) })
        present(page, in: scene)
    }

    private func present<Page: View>(_ content: Page, in scene: UIWindowScene) {
        let page = content
            .environmentObject(container)
            .environment(\.appSkin, container.skinStore.skin)
            .environment(\.appTheme, container.skinStore.theme)
            .tint(container.skinStore.theme.palette.optional(.appTint))
            .providesWindowMetrics()
        let window = UIWindow(windowScene: scene)
        previousKey = scene.windows.first(where: { $0.isKeyWindow })
        window.windowLevel = .normal + 1
        window.rootViewController = UIHostingController(rootView: page)
        window.accessibilityViewIsModal = true
        overlay = window
        window.makeKeyAndVisible()
        container.logger.log("external source preview opened", category: "source")
    }

    private func finish(_ token: UUID, imported: Bool) {
        guard active == token else { return }
        let wasKey = overlay?.isKeyWindow == true
        overlay?.isHidden = true
        overlay?.rootViewController = nil
        overlay = nil
        if wasKey { (previousKey?.isHidden == false ? previousKey : owner)?.makeKey() }
        previousKey = nil
        active = nil
        if imported { onImported?() }
        if queue.isEmpty { onImported = nil }
        container.logger.log("external source preview finished imported=\(imported)", category: "source")
        schedule()
    }
}

private struct SharedSourcePage: View {
    @ObservedObject var library: SourceLibraryViewModel
    let prepare: @MainActor () async -> Void
    let finish: (Bool) -> Void
    @State private var draft = SourceImportDraft()
    @State private var prepared = false

    var body: some View {
        Group {
            if prepared, library.importPreview != nil || library.isCommittingImport {
                SourceImportSheet(viewModel: library, draft: draft, onExternalFinish: finish)
            } else {
                VStack(spacing: 20) {
                    if prepared {
                        Image(systemName: "doc.badge.ellipsis").font(.largeTitle)
                        Text("共享文件未导入").font(.headline)
                        Text(library.errorMessage ?? "未识别到可导入的书源，请检查文件或链接。")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    } else {
                        ProgressView("正在解析共享书源…")
                    }
                    Button(prepared ? "关闭" : "取消") {
                        library.cancelImportPreview()
                        finish(false)
                    }.buttonStyle(.bordered).accessibilityIdentifier("source.external.cancel")
                }.padding(24)
            }
        }
        .task {
            // A presentation interrupted during activation may cancel the first
            // SwiftUI task. Only a completed preview should suppress a retry.
            guard !prepared else { return }
            await prepare()
            guard !Task.isCancelled else { return }
            prepared = true
        }
    }
}
