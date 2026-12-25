import Foundation
import XCTest
@testable import mtsk

@MainActor
final class ReaderCacheProgressPersistenceTests: XCTestCase {
    private func databaseFixture(_ label: String) throws -> String {
        let filename = "reader-persistence-\(label)-\(UUID().uuidString).sqlite"
        let root = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: root.appendingPathComponent(filename + suffix))
            }
        }
        return filename
    }

    private func importSource(database: Database, alias: String = "cache-source") async throws -> SQLiteSourceRepository {
        let repository = SQLiteSourceRepository(database: database)
        let importer = ImportSourcesUseCase(
            validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
            repository: repository, logger: AppLogger(), xbsDecoder: XBSDecoder())
        let raw = try JSONSerialization.data(withJSONObject: [
            "bookSourceName": alias,
            "bookSourceUrl": "https://cache.example",
            "searchUrl": "https://cache.example/search?key={{key}}"
        ])
        let report = try await importer.execute(rawData: raw, fileExtension: "json")
        XCTAssertEqual(report.importedCount, 1)
        return repository
    }

    func testProgressSurvivesDatabaseActorReopenWithLocator() async throws {
        let filename = try databaseFixture("progress")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let locator = ReaderLocator(
            bookID: "cache-source::https://cache.example/book",
            sourceID: "cache-source",
            chapterID: "chapter-2",
            chapterURL: "https://cache.example/chapter/2",
            chapterTitle: "第二章",
            chapterIndex: 2,
            paragraphIndex: 4,
            textOffset: 88,
            scrollOffset: 12.5,
            pageIndex: 7,
            totalPages: 20,
            progressPercent: 0.35,
            fontSize: 18,
            lineHeight: 26,
            screenSize: ReaderScreenSize(width: 390, height: 844),
            readingMode: .paged,
            updatedAt: date)
        let entry = ReadingProgressEntry(
            bookID: locator.bookID,
            bookTitle: "持久化测试",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: locator.chapterURL,
            chapterTitle: locator.chapterTitle,
            offset: 7,
            createdAt: date,
            updatedAt: date,
            locator: locator)
        do {
            let database = Database(filename: filename)
            let first = SQLiteProgressRepository(database: database)
            try await first.save(entry)
        }

        let reopened = Database(filename: filename)
        let second = SQLiteProgressRepository(database: reopened)
        let restored = try await second.fetch(bookID: entry.bookID)
        XCTAssertEqual(restored?.offset, 7)
        XCTAssertEqual(restored?.locator?.chapterID, "chapter-2")
        XCTAssertEqual(restored?.locator?.textOffset, 88)
        XCTAssertEqual(restored?.locator?.pageIndex, 7)
        XCTAssertEqual(restored?.locator?.progressPercent, 0.35)
    }

    func testChapterAndCatalogCachesSurviveDatabaseActorReopenIncludingCatalogState() async throws {
        let filename = try databaseFixture("cache")
        let now = Date(timeIntervalSince1970: 1_700_000_100)
        let chapterURL = "https://cache.example/chapter/1"
        let chapter = ChapterCacheEntry(
            sourceID: "cache-source", chapterURL: chapterURL, bookURL: "https://cache.example/book",
            title: "第一章", rawContent: "原始正文", cleanContent: "清洁正文",
            fetchedAt: now, preservesSourceParagraphs: true)
        do {
            let database = Database(filename: filename)
            _ = try await importSource(database: database)
            let cache = SQLiteCacheRepository(database: database)
            try await cache.save(chapter)
            let catalog = ChapterListCacheEntry(
            sourceID: "cache-source", chapterListURL: "https://cache.example/toc",
            chapters: [ChapterItem(sourceID: "cache-source", title: "第一章", url: chapterURL, index: 0)],
            fetchedAt: now, tocHtml: "<ol>目录</ol>", contextScope: "book-scope",
            catalogState: .truncated)
            try await cache.saveChapterList(catalog)
        }

        let reopened = Database(filename: filename)
        let second = SQLiteCacheRepository(database: reopened)
        let restoredChapter = try await second.fetch(
            sourceID: "cache-source", chapterURL: chapterURL, bookURL: "https://cache.example/book")
        let restoredCatalog = try await second.fetchChapterList(
            sourceID: "cache-source", chapterListURL: "https://cache.example/toc")
        XCTAssertEqual(restoredChapter?.rawContent, "原始正文")
        XCTAssertEqual(restoredChapter?.cleanContent, "清洁正文")
        XCTAssertEqual(restoredChapter?.preservesSourceParagraphs, true)
        XCTAssertEqual(restoredCatalog?.tocHtml, "<ol>目录</ol>")
        XCTAssertEqual(restoredCatalog?.contextScope, "book-scope")
        XCTAssertEqual(restoredCatalog?.catalogState, .truncated)
    }

    func testSourceUpsertInvalidatesChapterAndCatalogCachesAfterDatabaseReopen() async throws {
        let filename = try databaseFixture("invalidation")
        let chapterURL = "https://cache.example/chapter/invalidation"
        do {
            let database = Database(filename: filename)
            let repository = try await importSource(database: database, alias: "mutable-source")
            let cache = SQLiteCacheRepository(database: database)
            try await cache.save(ChapterCacheEntry(
            sourceID: "mutable-source", chapterURL: chapterURL, title: "旧正文",
            rawContent: "old", cleanContent: "old", fetchedAt: Date()))
            try await cache.saveChapterList(ChapterListCacheEntry(
            sourceID: "mutable-source", chapterListURL: "https://cache.example/toc",
            chapters: [ChapterItem(sourceID: "mutable-source", title: "旧章", url: chapterURL, index: 0)],
            fetchedAt: Date(), tocHtml: nil, catalogState: .complete))
            let cachedChapter = try await cache.fetch(sourceID: "mutable-source", chapterURL: chapterURL)
            let cachedCatalog = try await cache.fetchChapterList(sourceID: "mutable-source", chapterListURL: "https://cache.example/toc")
            XCTAssertNotNil(cachedChapter)
            XCTAssertNotNil(cachedCatalog)

            let originalSource = try await repository.fetchSource(alias: "mutable-source")
            let original = try XCTUnwrap(originalSource)
        let changedJSON = "{\"bookSourceName\":\"mutable-source-new\",\"bookSourceUrl\":\"https://cache.example\",\"searchUrl\":\"https://cache.example/new?key={{key}}\"}"
        let changedBook = try LegadoSourceAdapter.decodeBookSource(fromRawJSON: changedJSON)
        let changed = StoredSource(alias: original.alias, rawJSON: changedJSON, importedAt: original.importedAt,
            updatedAt: original.updatedAt.addingTimeInterval(10), source: changedBook,
            normalized: SourceNormalizer().normalize(alias: original.alias, source: changedBook))
            _ = try await repository.upsert(changed)
        }

        let reopened = Database(filename: filename)
        let second = SQLiteCacheRepository(database: reopened)
        let invalidatedChapter = try await second.fetch(sourceID: "mutable-source", chapterURL: chapterURL)
        let invalidatedCatalog = try await second.fetchChapterList(sourceID: "mutable-source", chapterListURL: "https://cache.example/toc")
        XCTAssertNil(invalidatedChapter)
        XCTAssertNil(invalidatedCatalog)
    }
}
