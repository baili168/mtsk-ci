//
//  ContentCleaner.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation
#if canImport(WebKit)
import WebKit
#endif

struct ContentCleaner {

    // MARK: - Static compiled regex (avoid recompilation on every chapter load)

    private static let scriptRegex = try! NSRegularExpression(pattern: "(?is)<script.*?>.*?</script>")
    private static let styleRegex = try! NSRegularExpression(pattern: "(?is)<style.*?>.*?</style>")
    private static let imageTagRegex = try! NSRegularExpression(pattern: "(?is)<img\\b[^>]*>")
    private static let brRegex = try! NSRegularExpression(pattern: "(?i)<br\\s*/?>")
    private static let markupRegex = try! NSRegularExpression(pattern: #"</?[A-Za-z][^>]*>"#)
    private static let blockClosingTagRegex = try! NSRegularExpression(pattern: #"(?i)</(?:p|div|section|article|li|h[1-6])\s*>"#)
    private static let tagRegex = try! NSRegularExpression(pattern: #"(?s)<[^>]+>"#)
    private static let multiSpaceRegex = try! NSRegularExpression(pattern: "[ \\t]+")
    private static let multiNewlineRegex = try! NSRegularExpression(pattern: "\n{3,}")
    private static let leadingWhitespaceRegex = try! NSRegularExpression(pattern: "(?m)^\\s+")
    private static let whitespaceOnlyLineRegex = try! NSRegularExpression(
        pattern: "(?m)^[ \t\u{3000}]+$"
    )
    private static let orphanClosingUnitSet: Set<unichar> = Set("”’」』）】》〉〕〗］｝\"')]".utf16)
    private static let orphanTrailingUnitSet: Set<unichar> = Set("。！？，、；：.!?;:".utf16)
    private static let chineseSentenceBreakRegex = try! NSRegularExpression(
        // Use an atomic group + negative lookahead so existing line breaks after closing
        // quotes/brackets never backtrack to split between sentence-ending punctuation and
        // its closing delimiter, and allow horizontal whitespace before fullwidth closers.
        pattern: #"([。！？!?](?>(?:[ \t\u00A0\u3000]*[”’」』）】》〉〕〗］｝]|["'\)\]]){0,4}))(?!\n)(?![.…—-])(?![ \t\u00A0\u3000]*[”’」』）】》〉〕〗］｝])(?![”’」』）】》〉〕〗］｝"'\)\]])"#
    )

    private static let noisePatterns: [NSRegularExpression] = [
        #"(?i)将\s*[^。\n]{0,40}?设为首页\s*收藏[^。\n]{0,40}?"#,
        #"(?i)首页\s*我的书架\s*玄幻小说\s*修真小说\s*都市小说\s*穿越小说\s*网游小说\s*科幻小说\s*灵异小说\s*女生小说\s*其他小说\s*排行榜\s*(?:全本小说|全部小说)"#,
        #"(?i)投推荐票\s*>\s*本页设置\s*>\s*手机阅读"#,
        #"(?i)[^\n]{0,24}www\.[^\n]{0,80}?最快更新[^\n]{0,140}?最新章节[！!]"#,
        #"(?m)^\s*精华书阁\s*$"#,
        #"(?m)^[^\n]{0,120}>\s*[^\n]{0,160}?在线阅读\s*$"#,
        #"(?m)^『章节有误？[^\n]*$"#,
        #"(?m)^温馨提示：方向键[^\n]*$"#,
        #"(?m)^本站所有小说为转\*码作品[^\n]*$"#,
        #"(?im)^copyright\s*©?[^\n]*$"#,
        #"(?m)^欢迎收藏本站[^\n]*$"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    private static let leadingNavRegex = try! NSRegularExpression(
        pattern: #"(?s)^\s*将[^。\n]{0,80}?设为首页\s*收藏[^。\n]{0,80}?(?:首页\s*我的书架\s*玄幻小说\s*修真小说\s*都市小说\s*穿越小说\s*网游小说\s*科幻小说\s*灵异小说\s*女生小说\s*其他小说\s*排行榜\s*全部小说)?\s*"#
    )
    private static let menuHeaderRegex = try! NSRegularExpression(
        pattern: #"(?s)^\s*(?:\S+\s+){0,8}首页\s*我的书架\s*玄幻小说\s*修真小说\s*都市小说\s*穿越小说\s*网游小说\s*科幻小说\s*灵异小说\s*女生小说\s*其他小说\s*排行榜\s*全本小说\s*(?:[^>\n]{0,200}>\s*)?"#
    )
    private static let navButtonsRegex = try! NSRegularExpression(pattern: #"(?m)^\s*(?:(?:上一页|下一页|上一章|下一章|章节目录|加入书签)\s*)+"#)
    private static let separatorRegex = try! NSRegularExpression(pattern: #"(?m)^\s*[·•…\.]{2,}\s*"#)

    // MARK: -

    func clean(html: String) -> String {
        normalizeText(stripHTMLToPlainText(html))
    }

    /// Cleans chapter markup while retaining inline image elements for comic
    /// sources. The normal `clean(html:)` contract remains plain text.
    func cleanPreservingImages(html: String) -> String {
        let ns = html as NSString
        let range = NSRange(location: 0, length: ns.length)
        let matches = Self.imageTagRegex.matches(in: html, range: range)
        guard !matches.isEmpty else {
            return clean(html: html)
        }

        var protected = html
        var images: [String] = []
        for (index, match) in matches.enumerated().reversed() {
            guard let imageRange = Range(match.range, in: protected) else { continue }
            let image = String(protected[imageRange])
            let placeholder = String(UnicodeScalar(0xE000)!) + "mtsk-image-\(index)" + String(UnicodeScalar(0xE001)!)
            images.insert(image, at: 0)
            protected.replaceSubrange(imageRange, with: placeholder)
        }

        var cleaned = clean(html: protected)
        for (index, image) in images.enumerated() {
            let placeholder = String(UnicodeScalar(0xE000)!) + "mtsk-image-\(index)" + String(UnicodeScalar(0xE001)!)
            cleaned = cleaned.replacingOccurrences(of: placeholder, with: image)
        }
        return cleaned
    }

    /// 图片标签不进入可显示正文。
    ///
    /// 文字引擎渲染不了 `<img>`，原样分页只会把标签当正文显示：Legado 的
    /// `formatKeepImg` 会剥掉除 img 外的全部标签，所以漫画章节落到文字阅读器时
    /// 正文剩下的**只有**图片标签——用户看到的就是一屏 HTML 源码。
    /// 剥离后没有可读文字时返回提示文案：正文确实是图片，不是解析失败。
    static func displayTextWithoutImageMarkup(_ text: String) -> String {
        guard text.range(of: "<img", options: .caseInsensitive) != nil else {
            return mergeOrphanClosingPunctuationLines(text)
        }
        #if canImport(UIKit)
        let text = ReaderInlineMedia.protectingImages(in: text)
        #endif
        let ns = text as NSString
        // 用换行而不是空串替换：`上一段<img …>下一段` 直接删掉会粘成 `上一段下一段`，
        // 两个段落被合成一句。
        var stripped = Self.imageTagRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: "\n"
        )
        // 图片原来独占一行时，替换后会留下只有空白/全角空格的行，先清掉再收敛换行。
        stripped = Self.whitespaceOnlyLineRegex.stringByReplacingMatches(
            in: stripped,
            range: NSRange(location: 0, length: (stripped as NSString).length),
            withTemplate: ""
        )
        stripped = Self.multiNewlineRegex.stringByReplacingMatches(
            in: stripped,
            range: NSRange(location: 0, length: (stripped as NSString).length),
            withTemplate: "\n\n"
        )
        stripped = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped.isEmpty {
            return Self.imageOnlyChapterNotice
        }
        return mergeOrphanClosingPunctuationLines(stripped)
    }

    /// 纯图片章节落到文字阅读器时的占位说明（正文没有文字可显示）。
    static let imageOnlyChapterNotice = "本章正文为图片，文字阅读器无法显示。请在书籍详情页选择「开始看漫画」。"

    func cleanToAttributedString(html: String) -> NSAttributedString {
        let stripped = attributedHTMLInput(html)

        guard Self.containsHTMLMarkup(stripped), let data = stripped.data(using: .utf8) else {
            return NSAttributedString(string: normalizeText(stripped))
        }

        if let attributed = try? NSAttributedString(
            data: data,
            options: [.documentType: NSAttributedString.DocumentType.html, .characterEncoding: String.Encoding.utf8.rawValue],
            documentAttributes: nil
        ) {
            return normalizeAttributedString(attributed)
        }
        return NSAttributedString(string: normalizeText(stripped))
    }

    /// Plain chapter text has already been cleaned by the source pipeline. It
    /// needs no WebKit import, and must retain its original UTF-16 positions.
    static func containsHTMLMarkup(_ text: String) -> Bool {
        markupRegex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    func cleanToAttributedStringAsync(html: String) async throws -> NSAttributedString {
        try Task.checkCancellation()
        let stripped = attributedHTMLInput(html)
        guard Self.containsHTMLMarkup(stripped) else {
            return NSAttributedString(string: clean(html: stripped))
        }
        #if canImport(WebKit)
        let pending = ReaderHTMLImportContinuation()
        let imported = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard pending.install(continuation) else { return }
                Task { @MainActor in
                    guard !pending.isFinished else { return }
                    // The asynchronous importer does not synchronously enlist
                    // the UI thread as Foundation's legacy HTML initializer does.
                    NSAttributedString.loadFromHTML(
                        data: Data(stripped.utf8),
                        options: [
                            .characterEncoding: String.Encoding.utf8.rawValue,
                            NSAttributedString.DocumentReadingOptionKey(rawValue: "Timeout"): 8
                        ]
                    ) { value, _, error in
                        if let value { pending.finish(.success(value)) }
                        else { pending.finish(.failure(error ?? ReaderError.parserFailure("富文本解析失败"))) }
                    }
                }
                // Bound our wait even if the framework fails to call back. Late
                // callbacks are ignored, as are results after caller cancellation.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 9) {
                    pending.finish(.failure(ReaderError.parserFailure("富文本解析超时")))
                }
            }
        } onCancel: {
            pending.finish(.failure(CancellationError()))
        }
        try Task.checkCancellation()
        return normalizeAttributedString(imported)
        #else
        return NSAttributedString(string: clean(html: stripped))
        #endif
    }

    private func attributedHTMLInput(_ html: String) -> String {
        let ns = html as NSString
        let range = NSRange(location: 0, length: ns.length)
        var stripped = Self.scriptRegex.stringByReplacingMatches(in: html, range: range, withTemplate: "")
        stripped = Self.styleRegex.stringByReplacingMatches(in: stripped, range: NSRange(location: 0, length: (stripped as NSString).length), withTemplate: "")
        return stripped
    }

    private func stripHTMLToPlainText(_ html: String) -> String {
        let ns = html as NSString
        let range = NSRange(location: 0, length: ns.length)
        var stripped = Self.scriptRegex.stringByReplacingMatches(in: html, range: range, withTemplate: "")
        stripped = Self.styleRegex.stringByReplacingMatches(
            in: stripped,
            range: NSRange(location: 0, length: (stripped as NSString).length),
            withTemplate: ""
        )
        stripped = Self.brRegex.stringByReplacingMatches(
            in: stripped,
            range: NSRange(location: 0, length: (stripped as NSString).length),
            withTemplate: "\n"
        )
        stripped = Self.blockClosingTagRegex.stringByReplacingMatches(
            in: stripped,
            range: NSRange(location: 0, length: (stripped as NSString).length),
            withTemplate: "\n"
        )
        stripped = Self.tagRegex.stringByReplacingMatches(
            in: stripped,
            range: NSRange(location: 0, length: (stripped as NSString).length),
            withTemplate: ""
        )
        return decodeBasicHTMLEntities(stripped)
    }

    private func decodeBasicHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&#160;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#34;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
    }

    func normalizeAttributedString(_ attributed: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: attributed)
        stripNavigationBoilerplate(from: result)
        replaceOccurrences(in: result, of: "\u{00A0}", with: " ")
        replaceOccurrences(in: result, of: "\u{3000}", with: " ")
        replaceOccurrences(in: result, of: "\u{200B}", with: "")
        replaceOccurrences(in: result, of: "\r\n", with: "\n")
        replaceOccurrences(in: result, of: "\r", with: "\n")
        // Foundation's HTML importer represents <br> as a Unicode line separator.
        replaceOccurrences(in: result, of: "\u{2028}", with: "\n")
        replaceOccurrences(in: result, of: "\u{2029}", with: "\n")
        replaceMatches(in: result, regex: Self.multiSpaceRegex, with: " ")
        replaceMatches(in: result, regex: Self.multiNewlineRegex, with: "\n\n")
        replaceMatches(in: result, regex: Self.leadingWhitespaceRegex, with: "")
        Self.mergeOrphanClosingPunctuationLines(in: result)
        replaceMatches(in: result, regex: Self.multiNewlineRegex, with: "\n\n")
        trimWhitespaceAndNewlines(in: result)
        return result.copy() as? NSAttributedString ?? NSAttributedString(attributedString: result)
    }

    func normalizeText(_ text: String) -> String {
        normalizeText(text, legacySentenceBreaks: false)
    }

    private func normalizeText(_ text: String, legacySentenceBreaks: Bool) -> String {
        var result = stripNavigationBoilerplate(text)
        result = result
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{3000}", with: " ")
            .replacingOccurrences(of: "\u{200B}", with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        if !legacySentenceBreaks {
            result = result.replacingOccurrences(of: "\u{2028}", with: "\n")
                .replacingOccurrences(of: "\u{2029}", with: "\n")
        }
        let ns = result as NSString
        let range = NSRange(location: 0, length: ns.length)
        result = Self.multiSpaceRegex.stringByReplacingMatches(in: result, range: range, withTemplate: " ")
        result = Self.multiNewlineRegex.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: (result as NSString).length), withTemplate: "\n\n")
        result = Self.leadingWhitespaceRegex.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: (result as NSString).length), withTemplate: "")
        if legacySentenceBreaks { result = insertChineseSentenceBreaks(in: result) }
        result = Self.mergeOrphanClosingPunctuationLines(result)
        result = Self.multiNewlineRegex.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: (result as NSString).length), withTemplate: "\n\n")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func stripNavigationBoilerplate(_ text: String) -> String {
        var cleaned = text
        for regex in Self.noisePatterns {
            let ns = cleaned as NSString
            let range = NSRange(location: 0, length: ns.length)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: "")
        }

        // Apply leading/menu regex
        let applyRegex: (NSRegularExpression, String) -> String = { regex, str in
            let ns = str as NSString
            let range = NSRange(location: 0, length: ns.length)
            return regex.stringByReplacingMatches(in: str, range: range, withTemplate: "")
        }
        cleaned = applyRegex(Self.leadingNavRegex, cleaned)
        cleaned = applyRegex(Self.menuHeaderRegex, cleaned)
        cleaned = applyRegex(Self.navButtonsRegex, cleaned)
        cleaned = applyRegex(Self.separatorRegex, cleaned)

        return stripLeadingNavigationLines(cleaned)
    }

    private func stripNavigationBoilerplate(from attributed: NSMutableAttributedString) {
        for regex in Self.noisePatterns {
            replaceMatches(in: attributed, regex: regex, with: "")
        }
        replaceMatches(in: attributed, regex: Self.leadingNavRegex, with: "")
        replaceMatches(in: attributed, regex: Self.menuHeaderRegex, with: "")
        replaceMatches(in: attributed, regex: Self.navButtonsRegex, with: "")
        replaceMatches(in: attributed, regex: Self.separatorRegex, with: "")

        let removalLength = leadingNavigationRemovalLength(in: attributed.string)
        if removalLength > 0 {
            attributed.deleteCharacters(in: NSRange(location: 0, length: removalLength))
        }
    }

    private func replaceOccurrences(in attributed: NSMutableAttributedString, of target: String, with replacement: String) {
        guard !target.isEmpty else { return }
        let replacementLength = (replacement as NSString).length
        var searchLocation = 0
        var replacementCount = 0
        let replacementLimit = max((attributed.string as NSString).length * 4, 32)

        while searchLocation <= (attributed.string as NSString).length {
            let current = attributed.string as NSString
            let searchRange = NSRange(
                location: searchLocation,
                length: max(current.length - searchLocation, 0)
            )
            let range = current.range(of: target, range: searchRange)
            guard range.location != NSNotFound else { break }
            attributed.replaceCharacters(in: range, with: replacement)
            replacementCount += 1
            guard replacementCount < replacementLimit else { break }
            if replacement.contains(target) {
                searchLocation = range.location + replacementLength
            } else {
                searchLocation = range.location
            }
        }
    }

    private func replaceMatches(in attributed: NSMutableAttributedString, regex: NSRegularExpression, with replacement: String) {
        let ns = attributed.string as NSString
        let matches = regex.matches(in: attributed.string, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            attributed.replaceCharacters(in: match.range, with: replacement)
        }
    }

    private func insertChineseSentenceBreaks(in text: String) -> String {
        let ns = text as NSString
        return Self.chineseSentenceBreakRegex.stringByReplacingMatches(
            in: text,
            range: NSRange(location: 0, length: ns.length),
            withTemplate: "$1\n"
        )
    }

    // Only for recognizing a stored chapter produced by the old formatter.
    func legacyClean(html: String) -> String {
        normalizeText(stripHTMLToPlainText(html), legacySentenceBreaks: true)
    }

    func legacyNormalizedText(_ text: String) -> String {
        normalizeText(text, legacySentenceBreaks: true)
    }

    private func trimWhitespaceAndNewlines(in attributed: NSMutableAttributedString) {
        let ns = attributed.string as NSString
        var start = 0
        var end = ns.length
        while start < end, isWhitespaceOrNewline(ns.character(at: start)) {
            start += 1
        }
        while end > start, isWhitespaceOrNewline(ns.character(at: end - 1)) {
            end -= 1
        }
        if end < ns.length {
            attributed.deleteCharacters(in: NSRange(location: end, length: ns.length - end))
        }
        if start > 0 {
            attributed.deleteCharacters(in: NSRange(location: 0, length: start))
        }
    }

    private func leadingNavigationRemovalLength(in text: String) -> Int {
        let ns = text as NSString
        var location = 0
        var removedAny = false

        while location < ns.length {
            var lineStart = 0
            var lineEnd = 0
            var contentsEnd = 0
            ns.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
            let lineRange = NSRange(location: lineStart, length: max(contentsEnd - lineStart, 0))
            let line = ns.substring(with: lineRange).trimmingCharacters(in: .whitespacesAndNewlines)

            if line.isEmpty || isLikelyNavigationLine(line) {
                location = lineEnd
                removedAny = true
                continue
            }
            if removedAny, looksLikeChapterHeading(line) {
                location = lineEnd
                continue
            }
            if removedAny, line.hasPrefix("精华书阁") {
                location = lineEnd
                continue
            }
            break
        }

        return location
    }

    private func isWhitespaceOrNewline(_ value: unichar) -> Bool {
        guard let scalar = UnicodeScalar(Int(value)) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    private func stripLeadingNavigationLines(_ text: String) -> String {
        let rawLines = text.components(separatedBy: .newlines)
        var startIndex = 0
        var removedAny = false
        while startIndex < rawLines.count {
            let line = rawLines[startIndex].trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty {
                startIndex += 1
                removedAny = true
                continue
            }
            if isLikelyNavigationLine(line) {
                startIndex += 1
                removedAny = true
                continue
            }
            if removedAny, looksLikeChapterHeading(line) {
                startIndex += 1
                continue
            }
            if removedAny, line.hasPrefix("精华书阁") {
                startIndex += 1
                continue
            }
            break
        }

        guard startIndex > 0 else { return text }
        return rawLines[startIndex...].joined(separator: "\n")
    }

    private func isLikelyNavigationLine(_ line: String) -> Bool {
        let pureNavLines: Set<String> = [
            "返回目录", "加入书签", "章节报错", "上一章", "下一章",
            "上一页", "下一页", "章节目录"
        ]
        if pureNavLines.contains(line) {
            return true
        }
        if line == "精华书阁" {
            return true
        }
        if line.hasPrefix("『章节有误？") || line.hasPrefix("温馨提示：方向键") {
            return true
        }
        if line.hasPrefix("本站所有小说为转*码作品") {
            return true
        }
        if line.lowercased().hasPrefix("copyright") {
            return true
        }
        if line.hasPrefix("欢迎收藏本站") || (line.contains("网站地图") && line.contains("网站导航")) {
            return true
        }
        if line.contains("在线阅读"), line.contains(">") {
            return true
        }
        if line.contains("投推荐票") || line.contains("本页设置") || line.contains("手机阅读") {
            return true
        }
        if line.contains("设为首页") || line.contains("我的书架") {
            return true
        }
        if line.contains("最快更新"), line.contains("最新章节") {
            return true
        }
        if line.contains(">"), line.count <= 80, line.contains("目录") {
            return true
        }
        return false
    }

    private func looksLikeChapterHeading(_ line: String) -> Bool {
        guard line.count <= 160, line.hasPrefix("第") else { return false }
        return line.contains("章") || line.contains("回") || line.contains("节")
    }

    // MARK: - Chapter headings

    private static let pageSuffix = try! NSRegularExpression(
        pattern: #"(?:[（(]第?[0-9]{1,3}[/／][0-9]{1,3}页?[）)]|第[0-9]{1,3}[/／][0-9]{1,3}页)$"#
    )

    /// Remote pages may include their own heading in the selected body. Compare whole
    /// lines only, retaining original indentation, line endings and inline media.
    static func removingRepeatedChapterTitle(from text: String, titles: [String]) -> String {
        applyingDeletions(chapterHeadingRanges(in: text, titles: titles, openingOnly: false), to: text)
    }

    /// Local publications and older caches use the original UTF-16 coordinates
    /// for bookmarks, annotations and speech. Start layout after the heading.
    static func chapterBodyStart(in text: String, titles: [String]) -> Int {
        chapterHeadingRanges(in: text, titles: titles, openingOnly: true).first?.length ?? 0
    }

    private static func chapterHeadingRanges(in text: String, titles: [String], openingOnly: Bool) -> [NSRange] {
        func key(_ title: String) -> String {
            title.filter { !$0.isWhitespace && $0 != "\u{FEFF}" && $0 != "\u{200B}" }
        }
        func withoutPageSuffix(_ value: String) -> String {
            let range = NSRange(value.startIndex..., in: value)
            guard let match = pageSuffix.firstMatch(in: value, range: range) else { return value }
            return (value as NSString).substring(to: match.range.location)
        }
        let headings = Set(titles.map { withoutPageSuffix(key($0)) }.filter { !$0.isEmpty })
        guard !headings.isEmpty else { return [] }

        let source = text as NSString
        var deletions: [NSRange] = []
        var offset = 0
        var atStart = true
        var foundOpeningTitle = false
        let mayHavePageNumbers = !openingOnly && (text.contains("/") || text.contains("／"))
        while offset < source.length {
            let start = offset
            var end = 0
            source.getLineStart(nil, end: &offset, contentsEnd: &end, for: NSRange(location: start, length: 0))
            let line = source.substring(with: NSRange(location: start, length: end - start))
            if !atStart && !line.contains("/") && !line.contains("／") { continue }
            let candidate = key(line)
            if candidate.isEmpty { continue }
            let heading = withoutPageSuffix(candidate)
            // Flattened caches have no page boundaries. After the opening lines,
            // require an explicit page number to avoid deleting a line of prose.
            if headings.contains(heading), atStart || heading != candidate {
                if atStart { foundOpeningTitle = true }
                else { deletions.append(NSRange(location: start, length: offset - start)) }
            } else if atStart {
                if foundOpeningTitle {
                    deletions.append(NSRange(location: 0, length: start))
                }
                atStart = false
                if !mayHavePageNumbers { break }
            }
        }
        // An empty or title-only response must not be turned into an empty chapter.
        return atStart ? [] : deletions
    }

    // MARK: - Orphan Closing Punctuation Folding

    /// Returns sorted, non-overlapping UTF-16 separator ranges to delete in order to merge
    /// lines containing only closing quotes/brackets back onto the preceding non-empty line.
    static func orphanClosingPunctuationDeletionRanges(in text: String) -> [NSRange] {
        guard !text.isEmpty, text.rangeOfCharacter(from: .newlines) != nil else { return [] }
        let ns = text as NSString
        let totalLength = ns.length
        var position = 0
        var previousNonEmptyTrimmedEnd: Int?
        var deletions: [NSRange] = []

        while position < totalLength {
            var lineStart = 0
            var lineEnd = 0
            var contentsEnd = 0
            ns.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: position, length: 0))

            var trimmedStart = lineStart
            while trimmedStart < contentsEnd, isHorizontalWhitespace(ns.character(at: trimmedStart)) {
                trimmedStart += 1
            }
            var trimmedEnd = contentsEnd
            while trimmedEnd > trimmedStart, isHorizontalWhitespace(ns.character(at: trimmedEnd - 1)) {
                trimmedEnd -= 1
            }

            if trimmedStart < trimmedEnd {
                if let prevEnd = previousNonEmptyTrimmedEnd,
                   isOrphanClosingPunctuation(in: ns, location: trimmedStart, length: trimmedEnd - trimmedStart) {
                    deletions.append(NSRange(location: prevEnd, length: trimmedStart - prevEnd))
                }
                previousNonEmptyTrimmedEnd = trimmedEnd
            }

            guard lineEnd > position else { break }
            position = lineEnd
        }

        return deletions
    }

    static func applyingDeletions(_ deletions: [NSRange], to text: String) -> String {
        guard !deletions.isEmpty else { return text }
        let mutable = NSMutableString(string: text)
        for deletion in deletions.reversed() {
            mutable.deleteCharacters(in: deletion)
        }
        return mutable as String
    }

    static func adjustedUTF16Offset(_ offset: Int, afterDeleting deletions: [NSRange]) -> Int {
        var shift = 0
        for deletion in deletions {
            if offset <= deletion.location { break }
            let overlap = min(offset, NSMaxRange(deletion)) - deletion.location
            shift += max(0, overlap)
        }
        return max(0, offset - shift)
    }

    static func mergeOrphanClosingPunctuationLines(_ text: String) -> String {
        applyingDeletions(orphanClosingPunctuationDeletionRanges(in: text), to: text)
    }

    private static func mergeOrphanClosingPunctuationLines(in attributed: NSMutableAttributedString) {
        let deletions = orphanClosingPunctuationDeletionRanges(in: attributed.string)
        guard !deletions.isEmpty else { return }
        for deletion in deletions.reversed() {
            attributed.deleteCharacters(in: deletion)
        }
    }

    private static func isOrphanClosingPunctuation(in string: NSString, location: Int, length: Int) -> Bool {
        guard length > 0, length <= 4 else { return false }
        var hasClosingDelimiter = false
        var firstASCII: unichar?
        var allSameASCII = true
        for offset in 0..<length {
            let unit = string.character(at: location + offset)
            if orphanClosingUnitSet.contains(unit) {
                hasClosingDelimiter = true
            } else if !orphanTrailingUnitSet.contains(unit) {
                return false
            }
            if unit < 0x80 {
                if let firstASCII {
                    if firstASCII != unit { allSameASCII = false }
                } else {
                    firstASCII = unit
                }
            } else {
                allSameASCII = false
            }
        }
        if length >= 3, allSameASCII, firstASCII != nil {
            return false
        }
        return hasClosingDelimiter
    }

    private static func isHorizontalWhitespace(_ unit: unichar) -> Bool {
        unit == 0x0020 || unit == 0x0009 || unit == 0x3000 || unit == 0x00A0 || unit == 0x2002 || unit == 0x2003 || unit == 0x2009
    }
}

/// A single asynchronous HTML import. Cancellation may precede registration or
/// race the WebKit callback; exactly one result is delivered in all cases.
private final class ReaderHTMLImportContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<NSAttributedString, Error>?
    private var continuation: CheckedContinuation<NSAttributedString, Error>?

    var isFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return result != nil
    }

    func install(_ continuation: CheckedContinuation<NSAttributedString, Error>) -> Bool {
        lock.lock()
        if let result {
            lock.unlock()
            continuation.resume(with: result)
            return false
        }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    func finish(_ result: Result<NSAttributedString, Error>) {
        lock.lock()
        guard self.result == nil else { lock.unlock(); return }
        self.result = result
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }
}

extension ReaderAdjacentChapterPageCandidate {
    /// 呈现层正文（分页 / 文字指纹 / 缓存键 / 最终渲染都用它）。
    ///
    /// 与当前章节的 `ChapterContentModel.readerDisplayableText` 是同一份清理结果：
    /// 跨章预排若直接用原始 `cleanContent`，相邻章节会把 `<img>` 源码排进分页。
    /// 原始 `cleanContent` 一个字都不改 —— 漫画清单解析与 Android 对照依赖它。
    var displayContent: String {
        ContentCleaner.displayTextWithoutImageMarkup(cleanContent)
    }
}

extension ChapterContentModel {
    /// 呈现给用户（文字分页 / 听书）的正文：图片标签不进入可读文本。
    ///
    /// 漫画章节落到文字阅读器时，Legado `formatKeepImg` 已经剥掉其余标签，
    /// `cleanContent` 只剩 `<img>` 标签，原样输出就是一屏 HTML 源码。
    /// 注意 `cleanContent` 本身必须保持原样：它是 Android 对齐的对照对象，
    /// 只有“呈现”这一步做剥离。
    var readerDisplayableText: String {
        ContentCleaner.displayTextWithoutImageMarkup(cleanContent)
    }
}

struct ContentProcessor {
    private let contentCleaner: ContentCleaner

    init(contentCleaner: ContentCleaner = ContentCleaner()) {
        self.contentCleaner = contentCleaner
    }

    func processCleanContent(_ text: String) -> String {
        let folded = collapseRepeatedLines(text)
        return contentCleaner.normalizeText(folded)
    }

    /// A cache can contain source-defined reformatting. Recover only when replaying the
    /// old pipeline reproduces the stored text exactly and the sole difference is newlines.
    func restoredSourceParagraphs(raw: String, cached: String) -> String? {
        guard raw != cached, cached.contains("\n"), !raw.isEmpty else { return nil }
        let sourceText = contentCleaner.clean(html: raw)
        let candidate = processCleanContent(LegadoContentPostProcessor.applyGlobalReplaceRules(sourceText))
        guard candidate != cached,
              candidate.replacingOccurrences(of: "\n", with: "") == cached.replacingOccurrences(of: "\n", with: "") else { return nil }
        let previous = LegadoContentPostProcessor.applyGlobalReplaceRules(contentCleaner.legacyClean(html: raw))
        guard contentCleaner.legacyNormalizedText(collapseRepeatedLines(previous)) == cached else { return nil }
        return candidate
    }

    func processAttributedContent(html: String) -> NSAttributedString {
        contentCleaner.cleanToAttributedString(html: html)
    }

    private func collapseRepeatedLines(_ text: String) -> String {
        var seenLongLines = Set<String>()
        var previousKey = ""
        var output: [String] = []

        for line in text.components(separatedBy: .newlines) {
            let key = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.count > 6, key == previousKey {
                continue
            }
            if key.count > 20, seenLongLines.contains(key) {
                continue
            }
            if key.count > 20 {
                seenLongLines.insert(key)
            }
            previousKey = key
            output.append(line)
        }

        return output.joined(separator: "\n")
    }
}
