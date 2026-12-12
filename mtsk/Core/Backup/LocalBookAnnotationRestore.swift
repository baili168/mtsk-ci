import Foundation

/// A TXT catalogue's UUID is a cache revision, not a durable annotation identity.
/// Never guess from a chapter number when the existing book uses a different catalogue.
enum LocalBookAnnotationRestore {
    struct Result: Sendable {
        let entries: [BookAnnotationEntry]
        let unresolvedCount: Int
    }

    static func remap(entries: [BookAnnotationEntry], archivedBooks: [LocalBook],
                      restoredBooks: [LocalBook], root: URL) async throws -> Result {
        guard !entries.isEmpty else { return Result(entries: [], unresolvedCount: 0) }
        let archived = Dictionary(archivedBooks.map { (LocalBookReadAloudSource.bookID(for: $0), $0) }, uniquingKeysWith: { first, _ in first })
        var output = entries
        var unresolved = 0
        for book in restoredBooks where book.format == .txt && book.pendingArchiveRestore != true {
            try Task.checkCancellation()
            let bookID = LocalBookReadAloudSource.bookID(for: book)
            let indices = entries.indices.filter { entries[$0].bookID == bookID && ["", "local"].contains(entries[$0].sourceID) }
            guard !indices.isEmpty else { continue }
            let saved = archived[bookID]
            let sameCatalogue = saved.map { sameStructure($0, book) } ?? false
            let reader = LocalBookPublicationReader(book: book, directoryURL: root.appendingPathComponent(book.id))
            var pending = Set(indices)
            var matches: [Int: (chapter: Int, range: NSRange)] = [:]
            var ambiguous = Set<Int>()
            for chapter in book.chapters.indices {
                try Task.checkCancellation()
                let relevant = pending.filter { index in
                    guard sameCatalogue, let saved else { return true }
                    return savedChapter(of: entries[index], in: saved) == chapter
                }
                guard !relevant.isEmpty else { continue }
                let text = try await reader.chapter(at: chapter).text as NSString
                for index in relevant {
                    try Task.checkCancellation()
                    let entry = entries[index]
                    let ranges = exactMatches(entry, in: text,
                                              trustedOffset: sameCatalogue ? entry.utf16Location : nil)
                    if ranges.count != 1 {
                        if ranges.count > 1 { ambiguous.insert(index) }
                        continue
                    }
                    if matches[index] != nil { ambiguous.insert(index) }
                    else { matches[index] = (chapter, ranges[0]) }
                    // Identical chapter boundaries plus exact quote/context do not need a whole-book search.
                    if sameCatalogue { pending.remove(index) }
                }
            }
            for index in indices {
                let entry = entries[index]
                guard !ambiguous.contains(index), let match = matches[index] else {
                    unresolved += 1
                    continue // Preserve the original note for export/manual recovery, never attach it to guessed text.
                }
                let chapter = book.chapters[match.chapter]
                output[index] = BookAnnotationEntry(id: entry.id, bookID: entry.bookID, sourceID: "local",
                    chapterID: bookID + "::" + chapter.path, chapterURL: chapter.path,
                    chapterTitle: chapter.title, chapterIndex: match.chapter,
                    utf16Location: match.range.location, utf16Length: match.range.length,
                    quoteText: entry.quoteText, prefixContext: entry.prefixContext, suffixContext: entry.suffixContext,
                    style: entry.style, color: entry.color, noteText: entry.noteText,
                    createdAt: entry.createdAt, updatedAt: entry.updatedAt)
            }
        }
        return Result(entries: output, unresolvedCount: unresolved)
    }

    private static func sameStructure(_ saved: LocalBook, _ current: LocalBook) -> Bool {
        guard saved.id == current.id, saved.format == .txt,
              saved.txtChapterPattern == current.txtChapterPattern,
              saved.txtChapterTitleReplacement == current.txtChapterTitleReplacement,
              saved.chapters.count == current.chapters.count else { return false }
        return zip(saved.chapters, current.chapters).allSatisfy { old, new in
            old.title == new.title && old.sourceUTF16Offset == new.sourceUTF16Offset
                && old.txtByteRange == new.txtByteRange
        }
    }

    private static func savedChapter(of entry: BookAnnotationEntry, in book: LocalBook) -> Int? {
        let bookID = LocalBookReadAloudSource.bookID(for: book)
        let byURL = entry.chapterURL.isEmpty ? nil : book.chapters.firstIndex { $0.path == entry.chapterURL }
        let byID = entry.chapterID.isEmpty ? nil : book.chapters.firstIndex { bookID + "::" + $0.path == entry.chapterID }
        if !entry.chapterURL.isEmpty && byURL == nil { return nil }
        if !entry.chapterID.isEmpty && byID == nil { return nil }
        if let byURL, let byID, byURL != byID { return nil }
        if let index = byURL ?? byID { return index }
        return book.chapters.indices.contains(entry.chapterIndex) ? entry.chapterIndex : nil
    }

    /// Exact context comparison is deliberately stricter than the display resolver's fuzzy scoring.
    private static func exactMatches(_ entry: BookAnnotationEntry, in text: NSString, trustedOffset: Int?) -> [NSRange] {
        let length = entry.quoteText.utf16.count
        guard length > 0, length <= text.length else { return [] }
        func matches(_ range: NSRange) -> Bool {
            guard range.location >= 0, range.location <= text.length - length,
                  text.substring(with: range) == entry.quoteText else { return false }
            let prefixLength = entry.prefixContext.utf16.count
            let suffixLength = entry.suffixContext.utf16.count
            guard range.location >= prefixLength, NSMaxRange(range) <= text.length - suffixLength else { return false }
            return text.substring(with: NSRange(location: range.location - prefixLength, length: prefixLength)) == entry.prefixContext
                && text.substring(with: NSRange(location: NSMaxRange(range), length: suffixLength)) == entry.suffixContext
        }
        if let trustedOffset {
            let range = NSRange(location: trustedOffset, length: length)
            if matches(range) { return [range] }
        }
        var found: [NSRange] = []
        var start = 0
        while start <= text.length - length {
            let range = text.range(of: entry.quoteText, options: [.literal], range: NSRange(location: start, length: text.length - start))
            guard range.location != NSNotFound else { break }
            if matches(range) {
                found.append(range)
                if found.count == 2 { return found } // A tie must not select an arbitrary passage.
            }
            start = range.location + 1
        }
        return found
    }
}
