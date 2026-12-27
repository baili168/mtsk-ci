import Foundation
import XCTest
@testable import mtsk

final class SourceMutationIsolationTests: XCTestCase {
    private let sharedURL = "https://shared.invalid/"

    /// Build real, isolated SQLite rows through the standard import path. In one fixture
    /// the Legado ID is the shared URL; in the other that ID belongs to an XBS member.
    @MainActor private func library(legadoID: String, xbsID: String) async throws -> (Database, SQLiteSourceRepository) {
        let file = "source-mutations-\(UUID().uuidString).sqlite"
        let directory = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(file + suffix))
            }
        }
        let db = Database(filename: file)
        let repository = SQLiteSourceRepository(database: db)
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
                                            repository: repository, logger: AppLogger(), xbsDecoder: XBSDecoder())
        let xbs: [String: Any] = ["sourceName": "香色甲", "sourceUrl": sharedURL, "searchBook": [:]]
        let other: [String: Any] = ["sourceName": "香色乙", "sourceUrl": sharedURL, "searchBook": [:]]
        let native = try JSONSerialization.data(withJSONObject: [xbsID: xbs, "乙": other])
        let nativeReport = try await importer.execute(rawData: XBSEncoder.encode(native), fileExtension: "xbs")
        XCTAssertEqual(nativeReport.importedCount, 2)
        let legado = try JSONSerialization.data(withJSONObject: ["bookSourceName": legadoID, "bookSourceUrl": sharedURL])
        let report = try await importer.execute(rawData: legado, fileExtension: "json")
        XCTAssertEqual(report.importedCount, 1)
        let rows = try await db.query("SELECT id, alias FROM sources;")
        XCTAssertEqual(Set(rows.map { $0.string("id") }), Set([legadoID, xbsID, "乙"]))
        XCTAssertTrue(rows.allSatisfy { $0.string("alias") == $0.string("id") })
        return (db, repository)
    }

    private func assertRows(_ db: Database, _ expected: [String: Bool], file: StaticString = #filePath, line: UInt = #line) async throws {
        let rows = try await db.query("SELECT id, enable FROM sources;")
        let actual = Dictionary(uniqueKeysWithValues: rows.map { ($0.string("id"), $0.integer("enable") != 0) })
        XCTAssertEqual(actual, expected, file: file, line: line)
    }

    @MainActor func testURLShapedManagerIDOnlyChangesOneRowAndNeverFallsBackToSite() async throws {
        let (db, repository) = try await library(legadoID: sharedURL, xbsID: "甲")
        let source = try await repository.fetchSourceByID(sharedURL)
        XCTAssertEqual(source?.normalized.ruleEngine, "legado")
        try await repository.disableSource(sharedURL)
        try await assertRows(db, [sharedURL: false, "甲": true, "乙": true])
        try await repository.setSourceEnabled("甲", enabled: false)
        try await repository.setSourceEnabled(sharedURL, enabled: true)
        try await assertRows(db, [sharedURL: true, "甲": false, "乙": true])
        try await repository.deleteSource(sharedURL)
        try await assertRows(db, ["甲": false, "乙": true])
        let missing = try await repository.fetchSourceByID(sharedURL)
        XCTAssertNil(missing)
        try await repository.deleteSources([sharedURL, "乙", "乙"])
        try await assertRows(db, ["甲": false])
    }

    @MainActor func testBatchDeleteOnlyTouchesSelectedIDsEvenIfXBSIDIsURL() async throws {
        let (db, repository) = try await library(legadoID: "阅读", xbsID: sharedURL)
        let exact = try await repository.fetchSource(alias: sharedURL)
        let owner = try await repository.fetchSource(bookSourceUrl: sharedURL)
        let stamp = try await repository.fetchSourceStamp(alias: sharedURL)
        XCTAssertEqual(exact?.alias, sharedURL)
        XCTAssertEqual(owner?.alias, "阅读")
        XCTAssertEqual(stamp?.ruleEngine, exact?.normalized.ruleEngine)
        try await repository.deleteSources([sharedURL, sharedURL, "", " 不存在 "])
        try await assertRows(db, ["阅读": true, "乙": true])
    }

    @MainActor func testNotificationTargetsLegadoInsteadOfSameSiteOrSameIDNativeSources() async throws {
        let (db, repository) = try await library(legadoID: "阅读", xbsID: sharedURL)
        let source = try await repository.fetchSourceByID(sharedURL)
        XCTAssertEqual(source?.source.sourceName, "香色甲")
        let name = try await repository.applyLegadoMutation(.disable, sourceKey: sharedURL)
        XCTAssertEqual(name, "阅读")
        try await assertRows(db, ["阅读": false, sharedURL: true, "乙": true])
        _ = try await repository.applyLegadoMutation(.delete, sourceKey: sharedURL)
        try await assertRows(db, [sharedURL: true, "乙": true])
        // A later delivery must not fall back to XBS, even with legacy stale index data.
        try await db.execute("UPDATE sources SET book_source_url = ? WHERE id = ?;", bindings: [.text(sharedURL), .text(sharedURL)])
        do {
            _ = try await repository.applyLegadoMutation(.delete, sourceKey: sharedURL)
            XCTFail("A stale native row is not a Legado mutation target")
        } catch ReaderError.invalidSource { }
        try await assertRows(db, [sharedURL: true, "乙": true])
    }

    @MainActor func testLegadoDeleteNotificationInvalidatesItsPersistedCaches() async throws {
        let (db, repository) = try await library(legadoID: "阅读", xbsID: "甲")
        let cache = SQLiteCacheRepository(database: db)
        let chapterURL = "https://shared.invalid/chapter/one"
        try await cache.save(ChapterCacheEntry(sourceID: "阅读", chapterURL: chapterURL,
            title: "旧正文", rawContent: "old", cleanContent: "old", fetchedAt: Date()))
        try await cache.saveChapterList(ChapterListCacheEntry(sourceID: "阅读",
            chapterListURL: "https://shared.invalid/toc", chapters: [], fetchedAt: Date(), tocHtml: nil))

        _ = try await repository.applyLegadoMutation(.delete, sourceKey: sharedURL)

        let chapter = try await cache.fetch(sourceID: "阅读", chapterURL: chapterURL)
        let catalog = try await cache.fetchChapterList(sourceID: "阅读", chapterListURL: "https://shared.invalid/toc")
        XCTAssertNil(chapter)
        XCTAssertNil(catalog)
        try await assertRows(db, ["甲": true, "乙": true])
    }

    @MainActor func testAmbiguousNotificationIsRejectedWithoutMutation() async throws {
        let (db, repository) = try await library(legadoID: "阅读", xbsID: "甲")
        // Simulate a legacy duplicate in this test's isolated DB, never the app library.
        try await db.execute("DROP INDEX idx_sources_book_source_url;")
        try await db.execute("""
            INSERT INTO sources (id, alias, book_source_url, source_name, source_url, enable, weight,
                                 raw_json, normalized_json, created_at, updated_at)
            SELECT '重复', '重复', book_source_url, source_name, source_url, enable, weight,
                   raw_json, normalized_json, created_at, updated_at FROM sources WHERE id = '阅读';
            """)
        do {
            _ = try await repository.applyLegadoMutation(.disable, sourceKey: sharedURL)
            XCTFail("Ambiguous notification must not silently select the first row")
        } catch ReaderError.invalidSource { }
        try await assertRows(db, ["阅读": true, "重复": true, "甲": true, "乙": true])
    }
}
