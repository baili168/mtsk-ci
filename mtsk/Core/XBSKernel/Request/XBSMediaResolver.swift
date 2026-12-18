//
//  XBSMediaResolver.swift
//  mtsk
//
//  视频源的可选 `mediaResolver` / `webViewFollow` 配置：外层播放页返回的是 iframe/player
//  地址（不是媒体文件）时，在同一个书源 Cookie 分区里再加载一次该地址，从 player 页的
//  `webViewJs` 结果或 `sourceRegex` 嗅探结果里取最终媒体地址。
//
//  只允许一层 follow（`maxDepth` 一律夹到 1）；未声明时完全不影响原有行为。
//

import Foundation

struct XBSMediaResolverOptions: Sendable, Equatable {
    /// 协议允许书写 `maxDepth`，但实现只 follow 一层，超过 1 的值一律按 1 处理。
    static let maximumDepth = 1

    /// 页面加载完、等过延迟后执行，返回值是媒体地址；可以返回纯字符串、JSON 字符串或 `{"url":…}`。
    var script: String?
    /// 已去掉 `/…/` 包裹，不区分大小写。配了它优先用嗅探结果；有 `script` 时未命中可回退到脚本结果。
    var sourceRegex: String?
    /// 秒。`webViewJsDelay` 是数字或字符串就取它的 doubleValue，否则配了 `sourceRegex` 为 3、没配为 1。
    var scriptDelay: TimeInterval
    /// 用嗅探池；`sourceRegex` 非空时也为真（与 `XBSWebViewOptions` 一致）。
    var sniff: Bool
    /// 解析到的请求深度，固定不超过 1。
    var maxDepth: Int

    init(
        script: String? = nil,
        sourceRegex: String? = nil,
        scriptDelay: TimeInterval = 1,
        sniff: Bool = false,
        maxDepth: Int = 1
    ) {
        self.script = script
        self.sourceRegex = sourceRegex
        self.scriptDelay = scriptDelay
        self.sniff = sniff
        self.maxDepth = maxDepth
    }

    /// 取值顺序与普通请求参数一致：`requestInfo` 返回的字典 > 动作顶层 / `moreKeys` > 书源顶层。
    /// 同一层里 `mediaResolver` 优先于更小的 `webViewFollow`。
    static func resolve(
        requestInfo: [String: Any]?,
        config: XBSActionConfig,
        source: XBSSource
    ) -> XBSMediaResolverOptions? {
        for key in ["mediaResolver", "webViewFollow"] {
            if let value = requestInfo?[key], !(value is NSNull), let options = parse(value) {
                return options
            }
        }
        for key in ["mediaResolver", "webViewFollow"] {
            if let value = config.setting(key), let options = parse(value.foundationValue) {
                return options
            }
        }
        for key in ["mediaResolver", "webViewFollow"] {
            if let value = source.raw[key], value != .null, let options = parse(value.foundationValue) {
                return options
            }
        }
        return nil
    }

    /// 接受字典（JSON 解码后的对象）或可解析为字典的 JSON 字符串；空字典视为未声明。
    static func parse(_ value: Any?) -> XBSMediaResolverOptions? {
        let dictionary: [String: Any]
        switch value {
        case let object as [String: Any]:
            dictionary = object
        case let text as String:
            guard let data = text.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return nil
            }
            dictionary = object
        default:
            return nil
        }
        guard !dictionary.isEmpty else { return nil }

        let rawScript: String? = dictionary["webViewJs"].flatMap { XBSValue.string($0) }
        var script = rawScript?.trimmingCharacters(in: .whitespacesAndNewlines)
        if script?.isEmpty == true { script = nil }
        let rawSourceRegex: String? = dictionary["sourceRegex"].flatMap { XBSValue.string($0) }
        var sourceRegex = rawSourceRegex?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pattern = sourceRegex, pattern.count >= 2, pattern.hasPrefix("/"), pattern.hasSuffix("/") {
            sourceRegex = String(pattern.dropFirst().dropLast())
        }
        if sourceRegex?.isEmpty == true { sourceRegex = nil }
        guard script != nil || sourceRegex != nil else { return nil }

        let delay: TimeInterval
        switch dictionary["webViewJsDelay"] {
        case let number as NSNumber: delay = number.doubleValue
        case let text as String: delay = (text as NSString).doubleValue
        default: delay = sourceRegex == nil ? 1 : 3
        }
        let depth = max(1, min(
            XBSValue.int(dictionary["maxDepth"]) ?? XBSMediaResolverOptions.maximumDepth,
            XBSMediaResolverOptions.maximumDepth
        ))
        return XBSMediaResolverOptions(
            script: script,
            sourceRegex: sourceRegex,
            scriptDelay: max(delay, 0),
            sniff: sourceRegex != nil || XBSValue.bool(dictionary["webViewSniff"]),
            maxDepth: depth
        )
    }

    /// 交给现有 `XBSWebViewLoader` 的选项；内容规则沿用内置的拦图片和样式表。
    var webViewOptions: XBSWebViewOptions {
        XBSWebViewOptions(
            script: script,
            scriptDelay: max(scriptDelay, 0),
            sourceRegex: sourceRegex,
            sniff: sniff,
            skipURLs: [],
            skipURLsUnless: [],
            contentRules: XBSWebViewOptions.defaultContentRules,
            scriptAfterSniffMiss: script != nil
        )
    }
}

enum XBSMediaResolverError: Error, Equatable, LocalizedError {
    case emptyResult
    case missingURL
    case nonMediaURL(String)

    var errorDescription: String? {
        switch self {
        case .emptyResult: return "WebView 没有返回内容"
        case .missingURL: return "WebView 脚本结果里没有 url"
        case .nonMediaURL(let url): return "解析结果不是媒体地址（.m3u8/.mpd/.mp4）：\(String(url.prefix(240)))"
        }
    }
}

enum XBSMediaResolver {
    /// 从 WebView 响应里取最终媒体地址。`sourceRegex` 实际命中时 data 是命中的网址；
    /// 否则 data 是 `webViewJs` 的结果（纯字符串、带引号的字符串或 `{"url":…}`）。
    static func mediaURL(from response: XBSWebViewResponse, options: XBSMediaResolverOptions, pageURL: String) throws -> String {
        let base = response.finalURL.isEmpty ? pageURL : response.finalURL
        return try mediaURL(
            from: response.data,
            options: options,
            pageURL: base,
            isSniffMatch: response.isSniffMatch
        )
    }

    static func mediaURL(
        from data: Data,
        options: XBSMediaResolverOptions,
        pageURL: String,
        isSniffMatch: Bool? = nil
    ) throws -> String {
        guard let raw = String(data: data, encoding: .utf8) else { throw XBSMediaResolverError.emptyResult }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw XBSMediaResolverError.emptyResult }
        let sniffed = isSniffMatch ?? (options.sourceRegex != nil)
        let candidate = sniffed ? text : try scriptResultURL(text)
        let absolute = resolvedURL(candidate, base: pageURL)
        guard XBSMediaContent.isMediaURL(absolute) else { throw XBSMediaResolverError.nonMediaURL(absolute) }
        return absolute
    }

    /// 相对地址按页面地址解析；绝对地址原样保留。`XBSURLResolver.fullURL` 只适合书源根地址，
    /// player 页的目录层级必须用 URL 自身的相对解析。
    static func resolvedURL(_ string: String, base: String) -> String {
        let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return text }
        guard let baseURL = URL(sourceString: base),
              let url = URL(sourceString: text, relativeTo: baseURL)?.absoluteURL,
              url.scheme != nil else {
            return XBSURLResolver.fullURL(host: base, url: text)
        }
        return url.absoluteString
    }

    /// `webViewJs` 返回 `{"url":"…"}` 时取该字段；返回带引号的 JSON 字符串时去掉引号；
    /// 其余按纯文本处理。
    private static func scriptResultURL(_ text: String) throws -> String {
        if text.hasPrefix("{"), let data = text.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let rawURL: String? = object["url"].flatMap { XBSValue.string($0) }
            guard let url = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else {
                throw XBSMediaResolverError.missingURL
            }
            return url
        }
        if text.hasPrefix("\""), let data = text.data(using: .utf8),
           let quoted = try? JSONDecoder().decode(String.self, from: data) {
            let url = quoted.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else { throw XBSMediaResolverError.missingURL }
            return url
        }
        return text
    }
}
