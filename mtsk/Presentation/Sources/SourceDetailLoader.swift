import SwiftUI

extension View {
    @MainActor
    @ViewBuilder
    func sourceDetailPresentation(item: Binding<SourceSummary?>, library: SourceLibraryViewModel) -> some View {
        let detail = { (source: SourceSummary) in
            CompatibleNavigationRoot {
                SourceDetailLoader(alias: source.alias, library: library, onBack: { item.wrappedValue = nil })
            }
            .sourceAuthenticationScope()
        }
        if #available(iOS 17, *) {
            sheet(item: item, content: detail)
        } else {
            // Keep the iOS 16 list's navigation stack out of the detail transition.
            fullScreenCover(item: item, content: detail)
        }
    }
}

/// Navigation can resolve an alias even before either source list has been opened.
struct SourceDetailLoader: View {
    let alias: String
    let library: SourceLibraryViewModel
    var onBack: (() -> Void)? = nil
    @EnvironmentObject private var container: DependencyContainer
    @State private var model: SourceDetailViewModel?
    @State private var message: String?

    @ViewBuilder
    private var content: some View {
        if let model {
            SourceDetailView(viewModel: model, library: library).id(ObjectIdentifier(model))
        } else if let message {
            Text(message).foregroundStyle(.secondary).padding()
        } else {
            ProgressView("读取书源")
        }
    }

    var body: some View {
        ZStack {
            if let onBack {
                // A modal root has no previous controller for UIKit's interactive pop.
                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .simultaneousGesture(DragGesture(minimumDistance: 18).onEnded { value in
                        guard value.startLocation.x <= 32,
                              value.translation.width >= 64,
                              value.translation.width > abs(value.translation.height) * 1.5 else { return }
                        onBack()
                    })
                    .accessibilityAction(.escape, onBack)
            } else {
                content
            }
        }
        .navigationTitle(model?.source.source.sourceName ?? alias)
        .navigationBarTitleDisplayMode(.inline)
        .hidesNavigationBarCompat(false)
        .toolbar {
            if let onBack {
                ToolbarItem(placement: .navigationBarLeading) {
                    AppBackButton(title: "返回", action: onBack)
                        .accessibilityIdentifier("source.detail.back.button")
                }
            }
            if let model {
                ToolbarItem(placement: .navigationBarTrailing) {
                    NavigationLink {
                        SourceDebuggerSettingsPage(container: container, sourceAlias: model.source.alias)
                    } label: {
                        Image(systemName: "ladybug")
                    }
                    .accessibilityLabel("调试当前书源")
                    .accessibilityIdentifier("source.detail.debugger")
                }
            }
        }
        .task(id: alias) {
            await library.reloadSubscriptions()
            guard model?.source.alias != alias else { return }
            model = nil
            message = nil
            do {
                guard let source = try await container.sourceRepository.fetchSourceByID(alias) else {
                    message = "未找到对应书源：\(alias)"
                    return
                }
                try Task.checkCancellation()
                model = library.makeSourceDetailViewModel(source: source)
            } catch is CancellationError {
            } catch {
                message = "书源读取失败：\(error.localizedDescription)"
            }
        }
    }
}
