import Foundation
import XCTest
@testable import mtsk

final class SourceUpdateHistoryTests: XCTestCase {
    @MainActor private func library() throws -> (Database, SQLiteSourceRepository, ImportSourcesUseCase) {
        let file = "source-history-\(UUID().uuidString).sqlite"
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
        return (db, repository, importer)
    }

    private static func rows(_ entries: [(String, String)]) throws -> Data {
        try JSONSerialization.data(withJSONObject: entries.map { name, key in
            ["bookSourceName": name, "bookSourceUrl": "https://books.example/\(key)", "bookSourceGroup": "远程"]
        })
    }

    private static func response(_ url: URL, _ data: Data) throws -> (Data, URLResponse) {
        (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
    }

    @MainActor private func subscribe(_ address: String, data: Data, using importer: ImportSourcesUseCase,
                                      db: Database) async throws -> SourceSubscription {
        let batch = try await SourceBatchImport.prepare(address, using: importer, scanned: [address], download: {
            try Self.response($0, data)
        }, progress: { _ in })
        let report = try await batch.confirm(Set(batch.preview.items.map(\.selectionAlias)), using: importer)
        XCTAssertEqual(report.failedCount, 0)
        let feeds = try await db.sourceSubscriptions()
        return try XCTUnwrap(feeds.first)
    }

    @MainActor func testHistoryRecordsOnlyActualUpdates() async throws {
        let (db, repository, importer) = try library()
        let address = "https://feed.example/history"
        let feed = try await subscribe(address, data: Self.rows([("旧版", "1")]), using: importer, db: db)
        let initialSource = try await repository.fetchSource(alias: "旧版")
        let initial = try XCTUnwrap(initialSource)
        let initialHistory = try await db.sourceUpdateHistory(sourceID: "旧版")
        XCTAssertTrue(initialHistory.isEmpty)

        let changed = await SourceBatchImport.updateAll([feed], using: importer, download: { url in
            try Self.response(url, Self.rows([("新版", "1")]))
        }, progress: { _ in })
        XCTAssertEqual(changed.updated, 1)

        let history = try await db.sourceUpdateHistory(sourceID: "旧版")
        let recorded = try XCTUnwrap(history.first)
        XCTAssertEqual(recorded.sourceID, "旧版")
        XCTAssertEqual(recorded.sourceName, "旧版")
        XCTAssertEqual(recorded.kind, .update)
        XCTAssertTrue(recorded.reason.contains("订阅更新"))
        XCTAssertEqual(recorded.ruleUpdatedAt.timeIntervalSince1970, initial.updatedAt.timeIntervalSince1970, accuracy: 0.001)

        let refreshedFeeds = try await db.sourceSubscriptions()
        let refreshed = try XCTUnwrap(refreshedFeeds.first)
        let unchanged = await SourceBatchImport.updateAll([refreshed], using: importer, download: { url in
            try Self.response(url, Self.rows([("新版", "1")]))
        }, progress: { _ in })
        XCTAssertEqual(unchanged.updated, 0)
        XCTAssertEqual(unchanged.unchanged, 1)
        let historyAfterUnchanged = try await db.sourceUpdateHistory(sourceID: "旧版")
        XCTAssertEqual(historyAfterUnchanged.count, 1)
    }

    @MainActor func testHistoryCapKeepsLatestTwentyPerSource() async throws {
        let (db, _, importer) = try library()
        _ = try await subscribe("https://feed.example/cap", data: Self.rows([("v0", "1")]),
                                using: importer, db: db)
        for index in 1...25 {
            let currentFeeds = try await db.sourceSubscriptions()
            let current = try XCTUnwrap(currentFeeds.first)
            let summary = await SourceBatchImport.updateAll([current], using: importer, download: { url in
                try Self.response(url, Self.rows([("v\(index)", "1")]))
            }, progress: { _ in })
            XCTAssertEqual(summary.updated, 1, "update \(index)")
        }

        let history = try await db.sourceUpdateHistory(sourceID: "v0")
        XCTAssertEqual(history.count, SourceUpdateHistoryPolicy.limitPerSource)
        XCTAssertEqual(history.first?.sourceName, "v24")
        XCTAssertEqual(history.last?.sourceName, "v5")
    }

    @MainActor func testRollbackRestoresRulesPreservesEnableGroupAndBindingAndRecordsHistory() async throws {
        let (db, repository, importer) = try library()
        let address = "https://feed.example/rollback"
        _ = try await subscribe(address, data: Self.rows([("旧版", "1")]), using: importer, db: db)
        let originalSource = try await repository.fetchSource(alias: "旧版")
        let original = try XCTUnwrap(originalSource)
        let changed = try await repository.commitSourceCheck(source: original, group: "本地", disable: true)
        XCTAssertTrue(changed)

        let beforeUpdateSource = try await repository.fetchSource(alias: "旧版")
        let beforeUpdate = try XCTUnwrap(beforeUpdateSource)
        XCTAssertEqual(beforeUpdate.source.sourceGroup, "本地")
        XCTAssertEqual(beforeUpdate.source.enable, 0)

        let feeds = try await db.sourceSubscriptions()
        let feed = try XCTUnwrap(feeds.first)
        let summary = await SourceBatchImport.updateAll([feed], using: importer, download: { url in
            try Self.response(url, Self.rows([("新版", "1")]))
        }, progress: { _ in })
        XCTAssertEqual(summary.updated, 1)

        let updatedSource = try await repository.fetchSource(alias: "旧版")
        let updated = try XCTUnwrap(updatedSource)
        XCTAssertEqual(updated.source.sourceName, "新版")
        XCTAssertEqual(updated.source.sourceGroup, "本地")
        XCTAssertEqual(updated.source.enable, 0)

        let history = try await db.sourceUpdateHistory(sourceID: "旧版")
        let target = try XCTUnwrap(history.first)
        XCTAssertEqual(target.sourceName, "旧版")
        XCTAssertEqual(target.kind, .update)

        let bindingsBefore = try await db.query(
            "SELECT source_id, file_id, native_key, revision FROM source_subscriptions ORDER BY source_id;"
        )
        try await db.execute("""
            INSERT INTO chapter_cache(id, source_id, chapter_url, title, raw_content, clean_content, fetched_at)
            VALUES('chapter-1', '旧版', 'https://books.example/1', '旧', 'raw', 'clean', 1);
            """)
        try await db.execute("""
            INSERT INTO chapter_list_cache(id, source_id, chapter_list_url, chapters_json, fetched_at)
            VALUES('list-1', '旧版', 'https://books.example/1', '[]', 1);
            """)

        let result = try await repository.rollbackSourceUpdate(historyID: target.id)
        XCTAssertTrue(result.message.contains("回退"))

        let restoredSource = try await repository.fetchSource(alias: "旧版")
        let restored = try XCTUnwrap(restoredSource)
        XCTAssertEqual(restored.source.sourceName, "旧版")
        XCTAssertEqual(restored.source.sourceGroup, "本地")
        XCTAssertEqual(restored.source.enable, 0)
        XCTAssertEqual(restored.normalized.sourceName, "旧版")
        XCTAssertEqual(restored.normalized.isEnabled, false)
        XCTAssertEqual(restored.rawJSON, beforeUpdate.rawJSON)

        let chapterRows = try await db.query("SELECT COUNT(*) AS count FROM chapter_cache WHERE source_id = '旧版';")
        XCTAssertEqual(chapterRows.first?.integer("count"), Int64(0))
        let listRows = try await db.query("SELECT COUNT(*) AS count FROM chapter_list_cache WHERE source_id = '旧版';")
        XCTAssertEqual(listRows.first?.integer("count"), Int64(0))

        let bindingsAfter = try await db.query(
            "SELECT source_id, file_id, native_key, revision FROM source_subscriptions ORDER BY source_id;"
        )
        XCTAssertEqual(bindingsBefore.map { $0.string("source_id") }, bindingsAfter.map { $0.string("source_id") })
        XCTAssertEqual(bindingsBefore.map { $0.string("file_id") }, bindingsAfter.map { $0.string("file_id") })
        XCTAssertEqual(bindingsBefore.map { $0.string("native_key") }, bindingsAfter.map { $0.string("native_key") })
        XCTAssertEqual(bindingsBefore.map { $0.string("revision") }, bindingsAfter.map { $0.string("revision") })

        let historyAfter = try await db.sourceUpdateHistory(sourceID: "旧版")
        XCTAssertEqual(historyAfter.count, 2)
        XCTAssertEqual(historyAfter.first?.kind, .rollback)
        XCTAssertTrue(historyAfter.first?.reason.contains("回退") == true)
        XCTAssertEqual(historyAfter.dropFirst().first?.id, target.id)
    }

    @MainActor func testRollbackOnlyAffectsOneMemberOfFeed() async throws {
        let (db, repository, importer) = try library()
        let address = "https://feed.example/two-members"
        _ = try await subscribe(address, data: Self.rows([("甲", "1"), ("乙", "2")]), using: importer, db: db)
        let feeds = try await db.sourceSubscriptions()
        let feed = try XCTUnwrap(feeds.first)
        let summary = await SourceBatchImport.updateAll([feed], using: importer, download: { url in
            try Self.response(url, Self.rows([("新甲", "1"), ("新乙", "2")]))
        }, progress: { _ in })
        XCTAssertEqual(summary.updated, 2)

        let firstHistory = try await db.sourceUpdateHistory(sourceID: "甲")
        let target = try XCTUnwrap(firstHistory.first)
        let bindingsBefore = try await db.query(
            "SELECT source_id, file_id, native_key, revision FROM source_subscriptions ORDER BY source_id;"
        )
        _ = try await repository.rollbackSourceUpdate(historyID: target.id)

        let restoredFirstSource = try await repository.fetchSource(alias: "甲")
        let restoredFirst = try XCTUnwrap(restoredFirstSource)
        let untouchedSecondSource = try await repository.fetchSource(alias: "乙")
        let untouchedSecond = try XCTUnwrap(untouchedSecondSource)
        XCTAssertEqual(restoredFirst.source.sourceName, "甲")
        XCTAssertEqual(untouchedSecond.source.sourceName, "新乙")
        let secondHistory = try await db.sourceUpdateHistory(sourceID: "乙")
        XCTAssertEqual(secondHistory.count, 1)

        let bindingsAfter = try await db.query(
            "SELECT source_id, file_id, native_key, revision FROM source_subscriptions ORDER BY source_id;"
        )
        XCTAssertEqual(bindingsBefore.map { $0.string("revision") }, bindingsAfter.map { $0.string("revision") })
        let feedsAfter = try await db.sourceSubscriptions()
        let feedAfter = try XCTUnwrap(feedsAfter.first)
        XCTAssertEqual(Set(feedAfter.members.keys), Set(["甲", "乙"]))
    }
}
