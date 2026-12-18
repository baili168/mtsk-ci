import SwiftUI
import UIKit

@MainActor
enum ReaderDictionaryPresenter {
    /// `contextText` 来自选区菜单所在的 UIKit 容器，已经用
    /// `ReadingAIContextBuilder.boundedPrecedingContext` 截断到选区为止。
    static func present(term: String, contextText: String? = nil, from presenter: UIViewController) {
        let offersAI = contextText != nil && OnDeviceReadingAIService.isAvailable
        guard offersAI else {
            presenter.present(UIReferenceLibraryViewController(term: term), animated: true)
            return
        }
        presenter.present(
            UIHostingController(rootView: ReaderDictionaryLookupView(term: term, contextText: contextText)),
            animated: true
        )
    }
}

private struct ReaderDictionaryLookupView: View {
    let term: String
    let contextText: String?
    @Environment(\.dismiss) private var dismiss
    @State private var response: String?
    @State private var isLoading = false
    @State private var showsNative = false

    var body: some View {
        CompatibleNavigationRoot {
            List {
                Section {
                    Button("系统词典") { showsNative = true }
                    if let contextText {
                        Button {
                            response = nil
                            lookupAI()
                        } label: {
                            Label("AI 解释（结合上文）", systemImage: "sparkles")
                        }
                        .accessibilityIdentifier("reader.dictionary.ai")
                        .disabled(contextText.isEmpty)
                    }
                } footer: {
                    Text("AI 解释仅使用本机已读取的上下文，完全在设备端运行。")
                }
                if isLoading { ProgressView() }
                if let response { Text(response).textSelection(.enabled) }
            }
            .navigationTitle("词典")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
        .sheet(isPresented: $showsNative) { NativeDictionary(term: term) }
    }

    private func lookupAI() {
        guard let contextText, !contextText.isEmpty else { return }
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                let text = try await OnDeviceReadingAIService.explainTerm(term, context: contextText)
                if !Task.isCancelled { response = text }
            } catch {
                if !Task.isCancelled { response = error.localizedDescription }
            }
        }
    }
}

private struct NativeDictionary: UIViewControllerRepresentable {
    let term: String

    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }

    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}
