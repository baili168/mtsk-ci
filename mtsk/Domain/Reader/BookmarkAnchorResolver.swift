import Foundation

/// 书签锚点：章节路径 + UTF-16 位置 + 摘录/上下文。
///
/// 与划线笔记共用 `BookAnnotationAnchorResolver` 的重定位算法；当排版、正文清洗或
/// 繁简转换导致原始 offset 漂移时，按摘录和上下文找回原位置。
enum BookmarkAnchorResolver {
    static func capture(
        chapterText: String,
        textOffset: Int,
        quoteUTF16Length: Int? = nil
    ) -> (quote: String, prefix: String, suffix: String) {
        let length = chapterText.utf16.count
        guard length > 0 else { return ("", "", "") }
        let offset = min(max(0, textOffset), max(0, length - 1))
        let requested = quoteUTF16Length ?? 64
        let quoteLength = min(max(1, requested), length - offset)
        return BookAnnotationAnchorResolver.captureContext(
            in: chapterText,
            range: NSRange(location: offset, length: quoteLength)
        )
    }

    static func resolveOffset(for bookmark: BookmarkEntry, in chapterText: String) -> Int? {
        guard !chapterText.isEmpty else {
            return bookmark.textOffset.map { max(0, $0) }
        }
        if bookmark.quoteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let offset = bookmark.textOffset, offset <= chapterText.utf16.count else { return nil }
            return offset
        }
        return BookAnnotationAnchorResolver.resolveRange(
            utf16Location: bookmark.textOffset ?? 0,
            quoteText: bookmark.quoteText,
            prefixContext: bookmark.prefixContext,
            suffixContext: bookmark.suffixContext,
            in: chapterText
        )?.location
    }
}
