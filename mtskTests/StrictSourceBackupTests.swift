import Foundation
import XCTest
@testable import mtsk

final class StrictSourceBackupTests: XCTestCase {
    @MainActor private func populate(_ repository: SQLiteSourceRepository) async throws {
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
            repository: repository, logger: AppLogger(), xbsDecoder: XBSDecoder())
        let result = try await importer.execute(rawData: Data(#"[{"bookSourceName":"完整","bookSourceUrl":"https://good.example"},{"bookSourceName":"损坏候选","bookSourceUrl":"https://bad.example"}]"#.utf8), fileExtension: "json")
        XCTAssertEqual(result.importedCount, 2)
    }

    @MainActor func testBackupReportsUnreadableRawAndNormalizedRowsInsteadOfSkippingThem() async throws {
        for column in ["raw_json", "normalized_json"] {
            let database = Database(filename: "strict-backup-\(UUID().uuidString).sqlite")
            let repository = SQLiteSourceRepository(database: database)
            try await populate(repository)
            // Fill the tolerant execution cache before corruption: strict reads must not reuse it.
            let cached = try await repository.fetchAll()
            XCTAssertEqual(cached.count, 2)
            try await database.execute("UPDATE sources SET \(column) = 'broken json' WHERE alias = ?;", bindings: [.text("损坏候选")])
            let visible = try await repository.fetchSummaries()
            XCTAssertEqual(visible.count, 2, "Valid list metadata can still display the unreadable source")
            await repository.dropDecodedSourceList()
            let tolerant = try await repository.fetchAll()
            XCTAssertEqual(tolerant.count, 1)
            do {
                _ = try await repository.fetchAllForBackup()
                XCTFail("A complete backup must not silently lose a database source")
            } catch ReaderError.storageFailure(let message) {
                XCTAssertTrue(message.contains("损坏候选"), message)
                XCTAssertTrue(message.contains("未生成不完整"), message)
            }
            let count = try await database.query("SELECT count(*) AS n FROM sources;")
            XCTAssertEqual(count.first?.integer("n"), 2)
        }
    }

    @MainActor func testStrictReadMatchesValidPersistedRowsAndDoesNotMutateThem() async throws {
        let database = Database(filename: "strict-valid-\(UUID().uuidString).sqlite")
        let repository = SQLiteSourceRepository(database: database)
        try await populate(repository)
        let before = try await repository.fetchAllForBackup()
        let again = try await repository.fetchAllForBackup()
        XCTAssertEqual(Set(before.map(\.alias)), ["完整", "损坏候选"])
        XCTAssertEqual(before.map(\.rawJSON), again.map(\.rawJSON))
        XCTAssertEqual(before.map(\.updatedAt), again.map(\.updatedAt))
    }

    @MainActor func testUnreadableExistingIdentityCannotBeSilentlyReplacedByImport() async throws {
        let database = Database(filename: "strict-import-\(UUID().uuidString).sqlite")
        let repository = SQLiteSourceRepository(database: database)
        try await populate(repository)
        try await database.execute("UPDATE sources SET normalized_json = 'broken json' WHERE alias = ?;", bindings: [.text("损坏候选")])
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
            repository: repository, logger: AppLogger(), xbsDecoder: XBSDecoder())
        let result = try await importer.execute(rawData: Data(#"{"bookSourceName":"another name","bookSourceUrl":"https://bad.example"}"#.utf8), fileExtension: "json")
        XCTAssertEqual(result.failedCount, 1)
        XCTAssertEqual(result.importedCount, 0)
        XCTAssertEqual(result.updatedCount, 0)
        let rows = try await database.query("SELECT alias, normalized_json FROM sources WHERE book_source_url = ?;", bindings: [.text("https://bad.example")])
        XCTAssertEqual(rows.first?.string("alias"), "损坏候选")
        XCTAssertEqual(rows.first?.string("normalized_json"), "broken json")
    }
}
