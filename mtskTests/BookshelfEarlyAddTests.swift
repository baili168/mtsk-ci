import XCTest
@testable import mtsk

final class BookshelfEarlyAddTests: XCTestCase {
    private let detail = "https://shelf.invalid/book/42"
    private let toc = "https://shelf.invalid/catalog/42"
    private var id: String { "A::" + detail }

    private func chapter(_ i: Int) -> ChapterItem {
        ChapterItem(sourceID: "A", title: "第\(i + 1)章", url: "https://shelf.invalid/read/42/chapter-\(i).html",
                    detailUrl: toc, bookUrl: detail, index: i)
    }

    @MainActor
    func testLateFullCatalogSupersedesDetailSeedAndKeepsChapterNineteen() async throws {
        let file = "early-shelf-\(UUID()).sqlite"
        let folder = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(file + suffix)) }
        }
        let app = DependencyContainer(databaseFilename: file)
        let chapters = (0..<168).map { chapter($0) }
        let current = chapters[18]
        let now = Date()
        let locator = ReaderLocator.legacy(bookID: id, sourceID: "A", chapterID: current.id, chapterURL: current.url,
                                           chapterTitle: current.title, chapterIndex: 18, offset: 3, updatedAt: now)
        try await app.progressRepository.save(ReadingProgressEntry(bookID: id, bookTitle: "书架回归", author: "作者",
            coverURL: "", coverLocalPath: "", chapterURL: current.url, chapterTitle: current.title, offset: 3,
            createdAt: now, updatedAt: now, locator: locator))
        try await app.cacheRepository.saveChapterList(ChapterListCacheEntry(sourceID: "A", chapterListURL: detail,
            chapters: [current], fetchedAt: now, tocHtml: nil))
        let before = try await app.fetchBookshelfUseCase.execute()
        XCTAssertEqual(before.first?.cachedChapterCount, 1)
        try await app.cacheRepository.saveChapterList(ChapterListCacheEntry(sourceID: "A", chapterListURL: toc,
            chapters: chapters, fetchedAt: now.addingTimeInterval(1), tocHtml: nil))
        let wrong = await app.fetchChapterListUseCase.bindShelfCatalog(bookID: "B::" + detail, sourceID: "A",
            chapterListURL: toc, bookContext: [:], expectedChapterURL: current.url)
        XCTAssertFalse(wrong)
        let missing = await app.fetchChapterListUseCase.bindShelfCatalog(bookID: id, sourceID: "A",
            chapterListURL: toc, bookContext: [:], expectedChapterURL: "https://shelf.invalid/read/42/missing")
        XCTAssertFalse(missing)
        let bound = await app.fetchChapterListUseCase.bindShelfCatalog(bookID: id, sourceID: "A",
            chapterListURL: toc, bookContext: [:], expectedChapterURL: current.url)
        XCTAssertTrue(bound)
        let reopened = DependencyContainer(databaseFilename: file)
        let items = try await reopened.fetchBookshelfUseCase.execute()
        let item = try XCTUnwrap(items.first)
        XCTAssertEqual(item.chapterTitle, current.title)
        XCTAssertEqual(item.cachedChapterCount, 168)
        XCTAssertEqual(item.latestCachedChapterTitle, chapters.last?.title)
        XCTAssertEqual(item.asSearchBookItem()?.lastChapterTitle, chapters.last?.title)
        XCTAssertEqual(item.cachedChapterListURL, toc)
        let shelf = reopened.makeBookshelfViewModel()
        let ready = await shelf.itemReadyForOpening(item)
        XCTAssertEqual(ready.cachedChapters?.count, 168)
        let reader = shelf.makeReaderViewModel(for: ready)
        XCTAssertEqual(reader.currentChapter.url, current.url)
        let position = try await reopened.progressRepository.fetch(bookID: id)
        XCTAssertEqual(position?.offset, 3)
        XCTAssertEqual(position?.locator?.chapterIndex, 18)
    }

    func testLegacyUnstartedShelfRowDoesNotRestoreTheAdvertisedLastChapter() {
        let row: [String: SQLiteValue] = ["book_id": .text(id), "source_id": .text("A"),
            "chapter_id": .text("A::::"), "chapter_url": .text(""), "chapter_title": .text("第168章"),
            "offset": .double(0), "updated_at": .double(1), "chapter_index": .integer(0)]
        let entry = SQLiteProgressRepository.makeProgressEntry(from: row)
        XCTAssertEqual(entry.chapterTitle, "开始阅读")
        XCTAssertEqual(entry.locator?.chapterTitle, "开始阅读")
        let first = ReaderCatalogCoordinator.relocatedChapter(for: entry, in: [chapter(0), chapter(167)], fallbackIndex: 0)
        XCTAssertEqual(first?.url, chapter(0).url)
        var genuine = row
        genuine["chapter_url"] = .text(chapter(167).url)
        XCTAssertEqual(SQLiteProgressRepository.makeProgressEntry(from: genuine).chapterTitle, "第168章")
    }
}
