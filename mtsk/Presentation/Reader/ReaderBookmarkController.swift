import Foundation

enum ReaderBookmarkController {
    static func makeEntry(
        bookID: String,
        bookTitle: String,
        chapterURL: String,
        chapterTitle: String,
        pageIndex: Int,
        chapterIndex: Int = 0,
        textOffset: Int? = nil,
        progress: Double? = nil,
        quoteText: String = "",
        prefixContext: String = "",
        suffixContext: String = "",
        noteText: String? = nil
    ) -> BookmarkEntry {
        BookmarkEntry(
            bookID: bookID,
            bookTitle: bookTitle,
            chapterURL: chapterURL,
            chapterTitle: chapterTitle,
            chapterIndex: chapterIndex,
            pageIndex: pageIndex,
            textOffset: textOffset,
            progress: progress,
            quoteText: quoteText,
            prefixContext: prefixContext,
            suffixContext: suffixContext,
            noteText: noteText,
            createdAt: Date(),
            updatedAt: Date()
        )
    }

    static func makeDraft(
        bookID: String,
        bookTitle: String,
        chapterURL: String,
        chapterTitle: String,
        chapterIndex: Int,
        pageIndex: Int,
        textOffset: Int?,
        progress: Double? = nil,
        quoteText: String = "",
        prefixContext: String = "",
        suffixContext: String = "",
        noteText: String = "",
        existingID: String? = nil,
        createdAt: Date = Date()
    ) -> ReaderBookmarkDraft {
        ReaderBookmarkDraft(
            id: existingID ?? UUID().uuidString,
            bookID: bookID,
            bookTitle: bookTitle,
            chapterURL: chapterURL,
            chapterTitle: chapterTitle,
            chapterIndex: chapterIndex,
            pageIndex: pageIndex,
            textOffset: textOffset,
            progress: progress,
            quoteText: quoteText,
            prefixContext: prefixContext,
            suffixContext: suffixContext,
            noteText: noteText,
            createdAt: createdAt,
            isExisting: existingID != nil
        )
    }

    static func makeDraft(from entry: BookmarkEntry) -> ReaderBookmarkDraft {
        ReaderBookmarkDraft(
            id: entry.id,
            bookID: entry.bookID,
            bookTitle: entry.bookTitle,
            chapterURL: entry.chapterURL,
            chapterTitle: entry.chapterTitle,
            chapterIndex: entry.chapterIndex,
            pageIndex: entry.pageIndex,
            textOffset: entry.textOffset,
            progress: entry.progress,
            quoteText: entry.quoteText,
            prefixContext: entry.prefixContext,
            suffixContext: entry.suffixContext,
            noteText: entry.noteText ?? "",
            createdAt: entry.createdAt,
            isExisting: true
        )
    }
}

struct ReaderBookmarkDraft: Identifiable, Equatable {
    let id: String
    let bookID: String
    let bookTitle: String
    let chapterURL: String
    let chapterTitle: String
    let chapterIndex: Int
    let pageIndex: Int
    let textOffset: Int?
    let progress: Double?
    let quoteText: String
    let prefixContext: String
    let suffixContext: String
    var noteText: String
    let createdAt: Date
    let isExisting: Bool

    func makeEntry(updatedAt: Date = Date()) -> BookmarkEntry {
        BookmarkEntry(
            id: id,
            bookID: bookID,
            bookTitle: bookTitle,
            chapterURL: chapterURL,
            chapterTitle: chapterTitle,
            chapterIndex: chapterIndex,
            pageIndex: pageIndex,
            textOffset: textOffset,
            progress: progress,
            quoteText: quoteText,
            prefixContext: prefixContext,
            suffixContext: suffixContext,
            noteText: noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : noteText,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }
}
