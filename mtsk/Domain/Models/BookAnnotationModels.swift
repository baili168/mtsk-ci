import Foundation

/// 正文划线视觉样式。
public enum BookHighlightStyle: String, Codable, CaseIterable, Sendable, Hashable {
    case underline
    case wave
    case highlight

    public var title: String {
        switch self {
        case .underline: return "直线"
        case .wave: return "波浪线"
        case .highlight: return "荧光底"
        }
    }
}

/// 正文划线与笔记配色预设（RGBA 分量由表现层配色表映射，保证跨明暗主题可辨识）。
public enum BookHighlightColor: String, Codable, CaseIterable, Sendable, Hashable {
    case terracotta
    case amber
    case sage
    case cerulean
    case plum

    public var title: String {
        switch self {
        case .terracotta: return "朱砂橙"
        case .amber: return "琥珀金"
        case .sage: return "竹青绿"
        case .cerulean: return "霁天蓝"
        case .plum: return "丁香紫"
        }
    }
}

/// 书内划线与阅读笔记持久化实体（基于全章 UTF-16 坐标 + 上下文锚点文本，兼容字号重排与切分页/滚动）。
public struct BookAnnotationEntry: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let bookID: String
    public let sourceID: String
    public let chapterID: String
    public let chapterURL: String
    public let chapterTitle: String
    public let chapterIndex: Int
    public let utf16Location: Int
    public let utf16Length: Int
    public let quoteText: String
    public let prefixContext: String
    public let suffixContext: String
    public var style: BookHighlightStyle
    public var color: BookHighlightColor
    public var noteText: String?
    public let createdAt: Date
    public var updatedAt: Date

    public init(
        id: String = UUID().uuidString,
        bookID: String,
        sourceID: String = "",
        chapterID: String = "",
        chapterURL: String = "",
        chapterTitle: String = "",
        chapterIndex: Int = 0,
        utf16Location: Int,
        utf16Length: Int,
        quoteText: String,
        prefixContext: String = "",
        suffixContext: String = "",
        style: BookHighlightStyle = .wave,
        color: BookHighlightColor = .terracotta,
        noteText: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.bookID = bookID
        self.sourceID = sourceID
        self.chapterID = chapterID
        self.chapterURL = chapterURL
        self.chapterTitle = chapterTitle
        self.chapterIndex = chapterIndex
        self.utf16Location = max(0, utf16Location)
        self.utf16Length = max(0, utf16Length)
        self.quoteText = quoteText
        self.prefixContext = prefixContext
        self.suffixContext = suffixContext
        self.style = style
        self.color = color
        self.noteText = noteText
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var hasNote: Bool {
        !(noteText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    public var utf16Range: NSRange {
        NSRange(location: max(utf16Location, 0), length: max(utf16Length, 0))
    }

    public var trimmedNote: String? {
        guard let trimmed = noteText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// 传入 UIKit 阅读排版引擎的轻量级标注投影，供 CoreText 绘制划线与点按命中。
public struct ReaderTextAnnotationItem: Equatable, Sendable {
    public let id: String
    public let chapterID: String
    public let chapterIndex: Int
    public let range: NSRange
    public let style: BookHighlightStyle
    public let color: BookHighlightColor
    public let hasNote: Bool

    public init(
        id: String,
        chapterID: String,
        chapterIndex: Int,
        range: NSRange,
        style: BookHighlightStyle,
        color: BookHighlightColor,
        hasNote: Bool
    ) {
        self.id = id
        self.chapterID = chapterID
        self.chapterIndex = chapterIndex
        self.range = range
        self.style = style
        self.color = color
        self.hasNote = hasNote
    }
}

/// 划线/笔记坐标提取与重定位工具：
/// 1) 创建标注时截取选中前后最多 24 个 UTF-16 字符作锚点；
/// 2) 渲染/回跳时优先 O(1) 校验原 UTF-16 区间，若章节内容微调漂移则按上下文重定位。
public enum BookAnnotationAnchorResolver {
    public static let contextWindowUTF16Length = 24

    public static func captureContext(
        in chapterText: String,
        range: NSRange
    ) -> (quote: String, prefix: String, suffix: String) {
        let nsText = chapterText as NSString
        guard range.location >= 0,
              range.length > 0,
              NSMaxRange(range) <= nsText.length else {
            return ("", "", "")
        }
        let quote = nsText.substring(with: range)
        let prefixStart = max(0, range.location - contextWindowUTF16Length)
        let prefixRange = NSRange(location: prefixStart, length: range.location - prefixStart)
        let prefix = prefixRange.length > 0 ? nsText.substring(with: prefixRange) : ""

        let suffixStart = NSMaxRange(range)
        let suffixLen = min(contextWindowUTF16Length, nsText.length - suffixStart)
        let suffixRange = NSRange(location: suffixStart, length: max(0, suffixLen))
        let suffix = suffixRange.length > 0 ? nsText.substring(with: suffixRange) : ""
        return (quote, prefix, suffix)
    }

    public static func belongs(
        _ entry: BookAnnotationEntry,
        toChapterID chapterID: String,
        chapterURL: String,
        chapterIndex: Int,
        sourceID: String
    ) -> Bool {
        if !entry.chapterID.isEmpty, !chapterID.isEmpty, entry.chapterID == chapterID {
            if entry.sourceID.isEmpty || sourceID.isEmpty || entry.sourceID == sourceID {
                return true
            }
        }
        let entryURL = normalizedChapterURLMatchText(entry.chapterURL)
        let targetURL = normalizedChapterURLMatchText(chapterURL)
        if !entryURL.isEmpty, !targetURL.isEmpty, entryURL == targetURL {
            return true
        }
        if entry.chapterIndex == chapterIndex,
           !entry.sourceID.isEmpty, !sourceID.isEmpty, entry.sourceID == sourceID,
           entry.chapterID.isEmpty, entryURL.isEmpty {
            return true
        }
        return false
    }

    public static func resolveRange(for entry: BookAnnotationEntry, in chapterText: String) -> NSRange? {
        resolveRange(
            utf16Location: entry.utf16Location,
            utf16Length: entry.utf16Length,
            quoteText: entry.quoteText,
            prefixContext: entry.prefixContext,
            suffixContext: entry.suffixContext,
            in: chapterText
        )
    }

    /// 与 `resolveRange(for:in:)` 共用同一套「原区间校验 + 上下文重定位」，供书签锚点复用。
    public static func resolveRange(
        utf16Location: Int,
        utf16Length: Int? = nil,
        quoteText: String,
        prefixContext: String,
        suffixContext: String,
        in chapterText: String
    ) -> NSRange? {
        let nsText = chapterText as NSString
        let totalLength = nsText.length
        guard totalLength > 0, !quoteText.isEmpty else { return nil }

        let saved = NSRange(
            location: max(utf16Location, 0),
            length: utf16Length ?? quoteText.utf16.count
        )
        if saved.length > 0, NSMaxRange(saved) <= totalLength,
           nsText.substring(with: saved) == quoteText {
            return saved
        }

        // 上下文兜底重定位（正文清洗/空格调整或轻度繁简差异下依旧找回准确位置）。
        let targetQuote = quoteText
        let candidates = matchRanges(of: targetQuote, in: nsText)
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 {
            return candidates[0]
        }

        var bestRange = candidates[0]
        var bestScore = Int.min
        for candidate in candidates {
            var score = 0
            if !prefixContext.isEmpty {
                let prefixStart = max(0, candidate.location - prefixContext.utf16.count)
                let slice = nsText.substring(with: NSRange(location: prefixStart, length: candidate.location - prefixStart))
                score += commonSuffixLength(slice, prefixContext) * 10
            }
            if !suffixContext.isEmpty {
                let start = NSMaxRange(candidate)
                let len = min(suffixContext.utf16.count, totalLength - start)
                let slice = nsText.substring(with: NSRange(location: start, length: max(0, len)))
                score += commonPrefixLength(slice, suffixContext) * 10
            }
            let distancePenalty = abs(candidate.location - max(utf16Location, 0)) / 32
            score -= distancePenalty
            if score > bestScore {
                bestScore = score
                bestRange = candidate
            }
        }
        return bestRange
    }

    public static func resolvedChapterItems(
        from entries: [BookAnnotationEntry],
        chapterID: String,
        chapterURL: String,
        chapterIndex: Int,
        sourceID: String,
        chapterText: String
    ) -> [ReaderTextAnnotationItem] {
        guard !entries.isEmpty, !chapterText.isEmpty else { return [] }
        return entries.compactMap { entry in
            guard belongs(
                entry,
                toChapterID: chapterID,
                chapterURL: chapterURL,
                chapterIndex: chapterIndex,
                sourceID: sourceID
            ),
            let resolvedRange = resolveRange(for: entry, in: chapterText),
            resolvedRange.length > 0 else {
                return nil
            }
            return ReaderTextAnnotationItem(
                id: entry.id,
                chapterID: chapterID,
                chapterIndex: chapterIndex,
                range: resolvedRange,
                style: entry.style,
                color: entry.color,
                hasNote: entry.hasNote
            )
        }
    }

    private static func matchRanges(of needle: String, in haystack: NSString) -> [NSRange] {
        var results: [NSRange] = []
        var searchStart = 0
        let totalLength = haystack.length
        while searchStart < totalLength {
            let found = haystack.range(
                of: needle,
                options: [.literal],
                range: NSRange(location: searchStart, length: totalLength - searchStart)
            )
            guard found.location != NSNotFound, found.length > 0 else { break }
            results.append(found)
            searchStart = found.location + max(1, found.length)
            if results.count >= 64 { break }
        }
        return results
    }

    private static func commonPrefixLength(_ lhs: String, _ rhs: String) -> Int {
        var count = 0
        for (a, b) in zip(lhs, rhs) {
            if a == b { count += 1 } else { break }
        }
        return count
    }

    private static func commonSuffixLength(_ lhs: String, _ rhs: String) -> Int {
        var count = 0
        for (a, b) in zip(lhs.reversed(), rhs.reversed()) {
            if a == b { count += 1 } else { break }
        }
        return count
    }
}
