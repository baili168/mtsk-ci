//
//  RSSArticleReaderPage.swift
//  mtsk
//
//  Created by Codex on 2026/5/10.
//

import SwiftUI
import JavaScriptCore
import WebKit

extension Notification.Name {
    static let mtskOpenAppDeepLink = Notification.Name("mtsk.openAppDeepLink")
}

enum RSSArticleNavigationPolicy {
    static func isLegadoScheme(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return scheme == "legado" || scheme == "yuedu"
    }

    static func shouldOpenAppDeepLink(
        url: URL,
        navigationType: WKNavigationType,
        isMainFrame: Bool
    ) -> Bool {
        isLegadoScheme(url) && isMainFrame && navigationType == .linkActivated
    }
}

struct RSSArticleReaderPage: View {
    let article: RSSArticleRecord
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        CompatibleNavigationRoot {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(article.title.isEmpty ? "无标题" : article.title)
                        .font(.title3.weight(.semibold))
                    if let author = article.author, !author.isEmpty {
                        Text(author)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let publishedAt = article.publishedAt, !publishedAt.isEmpty {
                        Text(publishedAt)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    if article.prefersHTMLRendering {
                        RSSArticleWebView(article: article) { url in
                            if url.host?.lowercased() != "import" { dismiss() }
                            Task { @MainActor in
                                NotificationCenter.default.post(name: .mtskOpenAppDeepLink, object: url)
                            }
                        }
                        .frame(minHeight: 420)
                    } else {
                        Text(article.displayText.isEmpty ? "该条目没有正文内容。" : article.displayText)
                            .font(.body)
                            .lineSpacing(7)
                            .textSelection(.enabled)
                    }
                    if let link = article.link, !link.isEmpty, let url = URL(string: link) {
                        Link(link, destination: url)
                            .font(.caption)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(18)
            }
            .navigationTitle("RSS 阅读")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

private struct RSSArticleWebView: UIViewRepresentable {
    let article: RSSArticleRecord
    let onOpenAppDeepLink: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(article: article, onOpenAppDeepLink: onOpenAppDeepLink)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.scrollView.backgroundColor = .clear
        webView.isOpaque = false
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.article = article
        context.coordinator.onOpenAppDeepLink = onOpenAppDeepLink
        let html = article.htmlDocument
        let baseURL = article.link.flatMap(URL.init(string:))
        context.coordinator.loadTask?.cancel()
        context.coordinator.loadTask = Task { @MainActor [weak webView] in
            // 这个页面仍用 `.default()`；升级后首次启动它正被一次性清理，等清完再写数据。
            await SourceWebsiteDataStoreProvider.shared.waitForLegacyDefaultStoreCleanup()
            guard !Task.isCancelled, let webView else { return }
            webView.loadHTMLString(html, baseURL: baseURL)
        }
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.loadTask?.cancel()
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var article: RSSArticleRecord
        var onOpenAppDeepLink: (URL) -> Void
        var loadTask: Task<Void, Never>?

        init(article: RSSArticleRecord, onOpenAppDeepLink: @escaping (URL) -> Void) {
            self.article = article
            self.onOpenAppDeepLink = onOpenAppDeepLink
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard let js = article.injectJS?.nonEmpty else { return }
            webView.evaluateJavaScript(js)
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let url = navigationAction.request.url else {
                return .allow
            }
            let absolute = url.absoluteString
            if shouldOverrideNavigation(to: absolute) {
                return .cancel
            }
            if matchesAny(absolute, rawRules: article.contentBlacklist) {
                return .cancel
            }
            if let whitelist = article.contentWhitelist?.nonEmpty,
               !matchesAny(absolute, rawRules: whitelist) {
                return .cancel
            }
            if RSSArticleNavigationPolicy.isLegadoScheme(url) {
                // 仅放行用户主动点击主文档里的 legado:// / yuedu:// 链接；
                // 发布页里用于预加载的隐藏 <iframe src="legado://..."> 会被拦截，避免打开文章即误弹导入。
                if RSSArticleNavigationPolicy.shouldOpenAppDeepLink(
                    url: url,
                    navigationType: navigationAction.navigationType,
                    isMainFrame: navigationAction.targetFrame?.isMainFrame ?? true
                ) {
                    onOpenAppDeepLink(url)
                }
                return .cancel
            }
            if let scheme = url.scheme?.lowercased(),
               !["http", "https", "about", "file", "jsbridge"].contains(scheme) {
                return .cancel
            }
            return .allow
        }

        private func shouldOverrideNavigation(to url: String) -> Bool {
            guard let script = article.shouldOverrideUrlLoading?.nonEmpty,
                  let context = JSContext() else {
                return false
            }
            context.exceptionHandler = { _, _ in }
            context.setObject(url, forKeyedSubscript: "url" as NSString)
            context.setObject([String: Any](), forKeyedSubscript: "java" as NSString)
            let wrapped = """
            (function() {
            \(navigationOverrideScriptBody(script))
            })()
            """
            guard let value = context.evaluateScript(wrapped), !value.isUndefined, !value.isNull else {
                return false
            }
            if value.isBoolean {
                return value.toBool()
            }
            let result = value.toString()?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return result == "true" || result == "1"
        }

        private func navigationOverrideScriptBody(_ script: String) -> String {
            let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return #"return false;"# }
            if trimmed.hasPrefix("return ")
                || trimmed.contains("\n")
                || trimmed.contains(";") {
                return trimmed
            }
            return "return (\(trimmed));"
        }

        private func matchesAny(_ url: String, rawRules: String?) -> Bool {
            guard let rawRules = rawRules?.nonEmpty else { return false }
            return rawRules
                .split(separator: ",")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .contains { rule in
                    if url.hasPrefix(rule) {
                        return true
                    }
                    return url.range(of: rule, options: .regularExpression) != nil
                }
        }
    }
}

private extension RSSArticleRecord {
    var prefersHTMLRendering: Bool {
        rawHTML.nonEmpty != nil && (
            rawHTML.range(of: "<[a-zA-Z][^>]*>", options: .regularExpression) != nil
                || renderStyle?.nonEmpty != nil
                || injectJS?.nonEmpty != nil
        )
    }

    var htmlDocument: String {
        let body = rawHTML.nonEmpty ?? displayText
        let style = renderStyle?.nonEmpty ?? """
        img{max-width:100% !important; width:auto; height:auto;}
        video{object-fit:fill; max-width:100% !important; width:auto; height:auto;}
        body{word-wrap:break-word; height:auto; max-width:100%; width:auto; font: -apple-system-body; padding: 16px;}
        """
        return """
        <!doctype html>
        <html>
        <head>
          <meta name="viewport" content="width=device-width, initial-scale=1.0">
          <meta charset="utf-8">
          <style>\(style)</style>
        </head>
        <body>
        \(body)
        </body>
        </html>
        """
    }

    private var rawHTML: String {
        content?.nonEmpty ?? summary?.nonEmpty ?? ""
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
