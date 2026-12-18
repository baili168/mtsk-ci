import Foundation
import XCTest
@testable import mtsk

final class BookmarkAnchorPersistenceTests: XCTestCase {
    func testMultipleBookmarksInTheSameChapterKeepDistinctIdentity() throws {
        let first = BookmarkEntry(
            bookID: "book-1",
            bookTitle: "Book",
            chapterURL: "https://example.invalid/chapter/1",
            chapterTitle: "第一章",
            chapterIndex: 1,
            pageIndex: 2,
            textOffset: 120,
            quoteText: "第一处摘录",
            noteText: "第一条备注"
        )
        let second = BookmarkEntry(
            bookID: "book-1",
            bookTitle: "Book",
            chapterURL: "https://example.invalid/chapter/1",
            chapterTitle: "第一章",
            chapterIndex: 1,
            pageIndex: 5,
            textOffset: 900,
            quoteText: "第二处摘录",
            noteText: "第二条备注"
        )

        XCTAssertNotEqual(first.id, second.id)
        let data = try JSONEncoder().encode([first, second])
        let decoded = try JSONDecoder().decode([BookmarkEntry].self, from: data)
        XCTAssertEqual(decoded.map(\.id), [first.id, second.id])
        XCTAssertEqual(decoded.map(\.pageIndex), [2, 5])
        XCTAssertEqual(decoded.compactMap(\.trimmedNote), ["第一条备注", "第二条备注"])
    }

    func testLegacyBookmarkWithoutIDStillDecodes() throws {
        let json = """
        {
          "bookID": "book-1",
          "bookTitle": "旧书",
          "chapterURL": "https://example.invalid/chapter/1",
          "chapterTitle": "第一章",
          "pageIndex": 3,
          "createdAt": 0,
          "updatedAt": 0
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(BookmarkEntry.self, from: json)

        XCTAssertEqual(
            decoded.id,
            BookmarkEntry.legacyID(bookID: "book-1", chapterURL: "https://example.invalid/chapter/1")
        )
        XCTAssertEqual(decoded.pageIndex, 3)
        XCTAssertNil(decoded.textOffset)
        XCTAssertEqual(decoded.quoteText, "")
    }

    func testAnchorRelocatesAfterTextShift() {
        let chapter = String(repeating: "a", count: 60) + "目标摘录" + String(repeating: "b", count: 60)
        let captured = BookmarkAnchorResolver.capture(
            chapterText: chapter,
            textOffset: 60,
            quoteUTF16Length: 4
        )
        XCTAssertEqual(captured.quote, "目标摘录")

        let bookmark = BookmarkEntry(
            bookID: "book-1",
            bookTitle: "Book",
            chapterURL: "chapter",
            chapterTitle: "第一章",
            chapterIndex: 0,
            pageIndex: 0,
            textOffset: 12,
            quoteText: captured.quote,
            prefixContext: captured.prefix,
            suffixContext: captured.suffix
        )
        let shifted = "新增开头" + chapter
        let insertedPrefixLength = "新增开头".utf16.count
        XCTAssertEqual(
            BookmarkAnchorResolver.resolveOffset(for: bookmark, in: shifted),
            insertedPrefixLength + 60
        )
    }

    func testLocalTXTBookmarkKeepsLocalBookIdentityAndChapterPath() throws {
        var book = LocalBook(
            id: "local-txt-book",
            title: "本地 TXT",
            author: "",
            format: .txt,
            chapters: [
                LocalBook.Chapter(path: "chapter-1.txt", title: "第一章", sourceUTF16Offset: 0),
                LocalBook.Chapter(path: "chapter-2.txt", title: "第二章", sourceUTF16Offset: 500)
            ],
            navigation: [],
            coverPath: nil,
            importedAt: Date(timeIntervalSince1970: 0)
        )
        book.chapterIndex = 1
        book.textOffset = 42
        let entry = BookmarkEntry(
            bookID: LocalBookReadAloudSource.bookID(for: book),
            bookTitle: book.title,
            chapterURL: book.chapters[1].path,
            chapterTitle: book.chapters[1].title,
            chapterIndex: 1,
            pageIndex: 0,
            textOffset: 42,
            quoteText: "本地摘录"
        )
        let decoded = try JSONDecoder().decode(
            BookmarkEntry.self,
            from: JSONEncoder().encode(entry)
        )
        XCTAssertTrue(decoded.bookID.hasPrefix("local-book::"))
        XCTAssertEqual(decoded.chapterURL, "chapter-2.txt")
        XCTAssertEqual(decoded.textOffset, 42)
        XCTAssertEqual(decoded.quoteText, "本地摘录")
    }

    func testRepositoryStoresMultipleBookmarksPerChapterAndKeepsLegacyRowsReadable() async throws {
        let filename = "bookmark-persistence-\(UUID().uuidString).sqlite"
        defer { Self.removeDatabase(named: filename) }
        let database = Database(filename: filename)
        let repository = SQLiteBookmarkRepository(database: database)
        let now = Date(timeIntervalSince1970: 100)

        let first = BookmarkEntry(
            bookID: "book-1", bookTitle: "Book", chapterURL: "chapter-1",
            chapterTitle: "第一章", chapterIndex: 0, pageIndex: 1,
            textOffset: 10, quoteText: "第一段", noteText: "第一条",
            createdAt: now, updatedAt: now
        )
        let second = BookmarkEntry(
            bookID: "book-1", bookTitle: "Book", chapterURL: "chapter-1",
            chapterTitle: "第一章", chapterIndex: 0, pageIndex: 4,
            textOffset: 300, quoteText: "第二段", noteText: "第二条",
            createdAt: now.addingTimeInterval(1), updatedAt: now.addingTimeInterval(1)
        )
        try await repository.save(first)
        try await repository.save(second)

        let fetched = try await repository.fetch(bookID: "book-1")
        XCTAssertEqual(Set(fetched.map(\.id)), Set([first.id, second.id]))
        let chapterExists = try await repository.exists(bookID: "book-1", chapterURL: "chapter-1")
        let pageExists = try await repository.exists(bookID: "book-1", chapterURL: "chapter-1", pageIndex: 4)
        let otherPageExists = try await repository.exists(bookID: "book-1", chapterURL: "chapter-1", pageIndex: 9)
        XCTAssertTrue(chapterExists)
        XCTAssertTrue(pageExists)
        XCTAssertFalse(otherPageExists)

        // 旧版本的行没有新列，迁移后仍能按原 id 读出来。
        let legacyID = BookmarkEntry.legacyID(bookID: "book-2", chapterURL: "legacy-chapter")
        try await database.execute(
            """
            INSERT INTO bookmarks (id, book_id, book_title, chapter_url, chapter_title, page_index, created_at, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(legacyID), .text("book-2"), .text("Legacy"), .text("legacy-chapter"),
                .text("旧章"), .integer(2), .double(now.timeIntervalSince1970), .double(now.timeIntervalSince1970)
            ]
        )
        let legacy = try await repository.fetch(bookID: "book-2")
        XCTAssertEqual(legacy.map(\.id), [legacyID])
        XCTAssertEqual(legacy.first?.pageIndex ?? -1, 2)

        try await repository.remove(id: first.id)
        let remaining = try await repository.fetch(bookID: "book-1")
        XCTAssertEqual(remaining.map(\.id), [second.id])
        try await repository.remove(bookID: "book-1", chapterURL: "chapter-1")
        let cleared = try await repository.fetch(bookID: "book-1")
        XCTAssertTrue(cleared.isEmpty)
    }

    private static func removeDatabase(named name: String) {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return
        }
        let directory = base.appendingPathComponent("mtsk", isDirectory: true)
        for suffix in ["", "-shm", "-wal"] {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name + suffix))
        }
    }
}
