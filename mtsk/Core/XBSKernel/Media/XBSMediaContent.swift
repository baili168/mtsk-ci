//
//  XBSMediaContent.swift
//  mtsk
//
//  漫画、视频源的正文不是文字，是图片或媒体地址。格式以 StandarReader 二进制为准：
//
//  - 漫画 `-[ComicReadVC formatUrl:arrHeight:]`（`0x100043a10`）：
//    `{` 开头按 JSON 取 `urls`（数组或换行串），没有再取 `url`，`httpHeaders` 给全部图片；
//    `[` 开头按 JSON 数组；否则整串按 `\n` 切。空行也占一页。
//    语料里常见的写法：XPath 多结果（内核以 `\n` 相接）、`@js` 的 `join('\n')`、
//    `JSON.stringify({urls, httpHeaders})`。
//  - 视频 `-[VideoReadPlayerCon lpNetWorkDelegateQueryFinish:config:userInfo:]`（`0x1000250c8`）：
//    `{` 开头按 JSON 取 `url` 与 `httpHeaders`，否则整串就是地址；
//    `playUrl:cpIndex:httpHeaders:`（`0x100024580`）要求 `http` 前缀，先 URL 解码再编码后交给 `AVURLAsset`。
//
import Foundation

enum XBSMediaContent {
    enum Syntax {
        case nativeXBS
        case extended
    }

    /// StandarReader's fallback art. The internal reference also identifies old saved manifests.
    static let unavailableComicPage = "https://commonres.cdn.bcebos.com/normal/404.jpeg"
    static let unavailableComicReference = "about:blank#xbs-comic-unavailable"
    private static let unavailableItem = Item(url: unavailableComicPage, headers: [:], isUnavailablePage: true)

    /// 一张漫画图片或一个视频的请求。
    struct Item: Equatable {
        let url: String
        let headers: [String: String]
        var isUnavailablePage = false
    }

    // MARK: - 漫画

    static func comicImages(from content: String, host: String, syntax: Syntax) -> [Item] {
        let input = syntax == .nativeXBS ? content : content.trimmingCharacters(in: .whitespacesAndNewlines)
        var headers: [String: String] = [:]
        var entries: [Any] = []
        if input.hasPrefix("{") {
            let records: [[String: Any]]
            if let object = jsonObject(input) as? [String: Any] {
                records = [object]
            } else {
                // Some chapters return one JSON object per line, each listing one or more pages.
                records = input.split(whereSeparator: \.isNewline).compactMap { jsonObject(String($0)) as? [String: Any] }
            }
            headers = stringHeaders(records.lazy.compactMap { $0["httpHeaders"] }.first)
            entries = records.isEmpty ? lines(input) : records.flatMap(comicURLs)
        } else if input.hasPrefix("["), let list = jsonObject(input) as? [Any] {
            entries = list
        } else if syntax == .extended,
                  input.range(of: "<img", options: .caseInsensitive) != nil,
                  let imgURLs = extractedImageTagURLs(from: input), !imgURLs.isEmpty {
            entries = imgURLs
        } else {
            entries = lines(input)
        }
        return entries.compactMap { entry -> Item? in
            if syntax == .extended, let dict = entry as? [String: Any] {
                guard let url = (dict["url"] as? String).flatMap({ resolved($0, host: host, syntax: syntax) }) else { return nil }
                return Item(url: url, headers: headers.merging(stringHeaders(dict["httpHeaders"])) { $1 })
            }
            guard let text = entry as? String, let url = resolved(text, host: host, syntax: syntax) else {
                return syntax == .nativeXBS ? unavailableItem : nil
            }
            return Item(url: url, headers: headers)
        }
    }

    /// 转成现有漫画清单认的 `<img>` 标签：请求头以 Legado 的 `url,{"headers":{…}}` 选项带上，
    /// 由 `ComicImageRequestBuilder` 解析。属性值用单引号包住，JSON 里的双引号不用转义。
    static func comicHTML(from content: String, host: String, syntax: Syntax) -> String? {
        let items = comicImages(from: content, host: host, syntax: syntax)
        return comicHTML(items: items)
    }

    /// Older native chapters cached the generated HTML and lost the source list. Keep its
    /// absolute image addresses (and page IDs) usable offline, without resolving new URLs.
    static func cachedComicHTML(_ html: String) -> String {
        guard case .success(let pages) = ComicImageListExtractor.extract(from: html, chapterURL: "") else { return "" }
        let items = pages.map { page -> Item in
            let reference = LegadoURLOptionSplitter.splitRawURLOptions(page.originalReference)
            guard let url = playableURL(reference.url) else { return unavailableItem }
            let options = reference.options.flatMap { jsonObject($0) as? [String: Any] }
            return Item(url: url.absoluteString, headers: stringHeaders(options?["headers"]))
        }
        if items.allSatisfy({ !$0.isUnavailablePage }) { return html }
        return comicHTML(items: items) ?? ""
    }

    private static func comicHTML(items: [Item]) -> String? {
        guard !items.isEmpty else { return nil }
        return items.map { item -> String in
            let reference = item.isUnavailablePage ? unavailableComicReference : item.url
            let src = reference.replacingOccurrences(of: "'", with: "%27")
            guard !item.headers.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: ["headers": item.headers], options: [.sortedKeys]),
                  var json = String(data: data, encoding: .utf8) else {
                return "<img src='\(src)'>"
            }
            // 属性值里不能出现单引号和 `>`（清单正则在 `>` 处截断）。
            json = json.replacingOccurrences(of: "'", with: "\\u0027").replacingOccurrences(of: ">", with: "\\u003e")
            return "<img src='\(src),\(json)'>"
        }.joined(separator: "\n")
    }

    // MARK: - 视频

    static func video(from content: String, host: String, syntax: Syntax) -> Item? {
        var text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        if syntax == .extended, text.hasPrefix("【刷新正文】播放") || text.hasPrefix("【右上角刷新】开启播放") {
            let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            if let label = lines.firstIndex(where: { $0 == "直链:" || $0 == "播放直链：" || $0 == "播放直链:" }),
               lines.indices.contains(label + 1) {
                text = lines[label + 1]
            }
        }
        var headers: [String: String] = [:]
        if text.hasPrefix("{"), let object = jsonObject(text) as? [String: Any] {
            headers = stringHeaders(object["httpHeaders"] ?? (syntax == .extended ? object["headers"] : nil))
            text = (object["url"] as? String) ?? ""
        } else if syntax == .extended, let (url, options) = legadoOptions(text) {
            // Legado 写法 `url,{"headers":{…}}`。
            text = url
            headers = stringHeaders(options["headers"] ?? options["httpHeaders"])
        }
        guard let url = resolved(text, host: host, syntax: syntax) else { return nil }
        return Item(url: url, headers: headers)
    }

    /// 保留服务端已编码的签名和嵌套地址，只给含空格等字符的旧格式地址补编码。
    static func playableURL(_ string: String) -> URL? {
        let url = URL(string: string) ?? string.addingPercentEncoding(withAllowedCharacters: urlAllowed).flatMap { URL(string: $0) }
        guard let url, let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }

    /// 视频正文里能直接交给 AVPlayer 的媒体地址。带签名参数的 `.m3u8?...` 也算。
    static func isMediaURL(_ string: String) -> Bool {
        guard let url = playableURL(string) else { return false }
        switch url.pathExtension.lowercased() {
        case "m3u8", "mpd", "mp4": return true
        default: return false
        }
    }

    // MARK: - 工具

    private static let urlAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.insert(charactersIn: "#%")
        return set
    }()

    private static let htmlImgSrcRegex = try! NSRegularExpression(
        pattern: #"(?is)<img\b[^>]*\b(?:data-src|src)\s*=\s*(?:"([^"]+)"|'([^']+)'|([^\s"'<>]+))"#
    )

    private static func extractedImageTagURLs(from html: String) -> [String]? {
        let ns = html as NSString
        let matches = htmlImgSrcRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return nil }
        return matches.compactMap { match -> String? in
            for group in 1...3 {
                let range = match.range(at: group)
                if range.location != NSNotFound {
                    let raw = ns.substring(with: range)
                        .replacingOccurrences(of: "&amp;", with: "&")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    return raw.isEmpty ? nil : raw
                }
            }
            return nil
        }
    }

    private static func lines(_ text: String) -> [Any] {
        text.components(separatedBy: "\n")
    }

    private static func comicURLs(_ object: [String: Any]) -> [Any] {
        let value = object["urls"] ?? object["url"]
        if let list = value as? [Any] { return list }
        if let text = value as? String { return lines(text) }
        return []
    }

    /// 只认 http(s)、`//`、站内相对路径；`data:`、`javascript:` 和说明文字（比如「获取」）都不算。
    private static func resolved(_ raw: String, host: String, syntax: Syntax) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return syntax == .nativeXBS ? playableURL(text)?.absoluteString : text
        }
        guard syntax == .extended else { return nil }
        guard text.hasPrefix("/") || text.hasPrefix("./") || text.hasPrefix("../"),
              !host.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        if text.hasPrefix("//") { return XBSURLResolver.fullURL(host: host, url: text) }
        if let base = URL(string: host), let url = URL(string: text, relativeTo: base)?.absoluteURL,
           url.scheme?.lowercased().hasPrefix("http") == true {
            return url.absoluteString
        }
        return XBSURLResolver.fullURL(host: host, url: text)
    }

    private static func jsonObject(_ text: String) -> Any? {
        text.data(using: .utf8).flatMap { try? JSONSerialization.jsonObject(with: $0) }
    }

    private static func stringHeaders(_ value: Any?) -> [String: String] {
        guard let dict = value as? [String: Any] else { return [:] }
        var result: [String: String] = [:]
        for (key, value) in dict where !(value is NSNull) {
            result[key] = XBSRuleEvaluator.stringValue(value)
        }
        return result
    }

    private static func legadoOptions(_ text: String) -> (String, [String: Any])? {
        guard let range = text.range(of: ",{"),
              let object = jsonObject(String(text[text.index(after: range.lowerBound)...])) as? [String: Any] else {
            return nil
        }
        return (String(text[..<range.lowerBound]), object)
    }
}
