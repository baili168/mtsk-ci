import Foundation
import XCTest
@testable import mtsk

final class SourceSubscriptionTests: XCTestCase {
    @MainActor private func library() throws -> (Database, SQLiteSourceRepository, ImportSourcesUseCase) {
        let file = "subscriptions-\(UUID().uuidString).sqlite"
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
        try JSONSerialization.data(withJSONObject: entries.map { name, path in
            ["bookSourceName": name, "bookSourceUrl": "https://books.example/\(path)", "bookSourceGroup": "远程"]
        })
    }

    private static func response(_ url: URL, _ data: Data, status: Int = 200) throws -> (Data, URLResponse) {
        (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
    }

    @MainActor private func subscribe(_ address: String, data: Data, using importer: ImportSourcesUseCase) async throws {
        let batch = try await SourceBatchImport.prepare(address, using: importer, scanned: [address], download: {
            try Self.response($0, data)
        }, progress: { _ in })
        let report = try await batch.confirm(Set(batch.preview.items.map(\.selectionAlias)), using: importer)
        XCTAssertEqual(report.failedCount, 0)
    }

    func testCandidateIndexIsIdempotentAndExplicitRemovalOnlyDropsRequestedAddress() {
        let token = UUID().uuidString
        let alias = "candidate-\(token)"
        let otherAlias = "candidate-other-\(token)"
        let firstAddress = "https://feed.example/\(token)/first?signed=one"
        let secondAddress = "https://feed.example/\(token)/second?signed=two"
        let unrelatedAddress = "https://feed.example/\(token)/unrelated"
        defer {
            SourceSubscriptionCandidateStore.remove(address: firstAddress)
            SourceSubscriptionCandidateStore.remove(address: secondAddress)
            SourceSubscriptionCandidateStore.remove(address: unrelatedAddress)
        }

        SourceSubscriptionCandidateStore.record(alias: alias, address: firstAddress)
        SourceSubscriptionCandidateStore.record(alias: alias, address: firstAddress)
        SourceSubscriptionCandidateStore.record(alias: alias, address: secondAddress)
        SourceSubscriptionCandidateStore.record(alias: otherAlias, address: firstAddress)
        SourceSubscriptionCandidateStore.record(alias: otherAlias, address: unrelatedAddress)

        XCTAssertEqual(SourceSubscriptionCandidateStore.addresses(for: alias), [firstAddress, secondAddress])
        XCTAssertEqual(SourceSubscriptionCandidateStore.counts()[alias], 2,
                       "Repeated check/update references must not duplicate a candidate address")
        XCTAssertEqual(SourceSubscriptionCandidateStore.addresses(for: otherAlias), [firstAddress, unrelatedAddress])

        SourceSubscriptionCandidateStore.remove(address: firstAddress)
        XCTAssertEqual(SourceSubscriptionCandidateStore.addresses(for: alias), [secondAddress])
        XCTAssertEqual(SourceSubscriptionCandidateStore.addresses(for: otherAlias), [unrelatedAddress])
        XCTAssertEqual(SourceSubscriptionCandidateStore.counts()[alias], 1)

        SourceSubscriptionCandidateStore.remove(address: secondAddress)
        XCTAssertTrue(SourceSubscriptionCandidateStore.addresses(for: alias).isEmpty,
                      "An alias is removed when its final candidate address is explicitly removed")
        XCTAssertNil(SourceSubscriptionCandidateStore.counts()[alias])
        XCTAssertEqual(SourceSubscriptionCandidateStore.addresses(for: otherAlias), [unrelatedAddress])
    }

    @MainActor func testScanPersistsOnlyConfirmedRowsAndPreservesSignedQuery() async throws {
        let (db, repository, importer) = try library()
        let wrapped = "legado://import/bookSource?src=https%3A%2F%2Ffeed.example%2Fa%3Fx%3D1%26x%3D2%26q%3Da%252Bb%2Bc%253D"
        let address = try XCTUnwrap(SourceQRLinks.parse(wrapped).first)
        XCTAssertEqual(address, "https://feed.example/a?x=1&x=2&q=a%2Bb+c%3D")
        XCTAssertEqual(SourceQRLinks.parse("legado://import/bookSource?src=\(address)"), [address])
        let pasted = "https://feed.example/paste"
        let skipped = "https://feed.example/skip"
        let input = [address, address + "#again", pasted, skipped].joined(separator: "\n")
        var downloads = 0
        let batch = try await SourceBatchImport.prepare(input, using: importer, scanned: [address, skipped], download: { url in
            downloads += 1
            switch url.lastPathComponent {
            case "a": return try Self.response(url, Self.rows([("甲", "1"), ("乙", "2")]))
            case "paste": return try Self.response(url, Self.rows([("粘贴", "3")]))
            default: return try Self.response(url, Self.rows([("未选", "4")]))
            }
        }, progress: { _ in })
        XCTAssertEqual(downloads, 3)
        let before = try await db.sourceSubscriptions()
        XCTAssertTrue(before.isEmpty)
        let keys = Set(batch.preview.items.filter { ["甲", "粘贴"].contains($0.sourceName) }.map(\.selectionAlias))
        let draft = SourceImportDraft()
        draft.text = input
        draft.scanned = [address, skipped]
        let report = try await batch.confirm(keys, using: importer)
        draft.removeConfirmed(batch.scannedAddresses(for: keys))
        XCTAssertEqual(draft.text, [pasted, skipped].joined(separator: "\n"))
        XCTAssertEqual(draft.scanned, [skipped])
        XCTAssertEqual(report.importedCount, 2)
        let saved = try await db.sourceSubscriptions()
        XCTAssertEqual(saved.map(\.address), [address])
        let feed = try XCTUnwrap(saved.first)
        XCTAssertEqual(feed.members, ["甲": ""])
        XCTAssertEqual(feed.host, "feed.example")
        let update = try await SourceBatchImport.prepareUpdate(feed, using: importer, download: { url in
            XCTAssertEqual(url.absoluteString, address)
            return try Self.response(url, Self.rows([("改名", "1"), ("乙", "2"), ("覆盖粘贴", "3"), ("新增", "5")]))
        }, progress: { _ in })
        XCTAssertEqual(Set(update.preview.items.map(\.alias)), Set(["甲", "乙", "粘贴", "新增"]))
        let untouched = try await repository.fetchSource(alias: "甲")
        XCTAssertEqual(untouched?.source.sourceName, "甲")
        let result = try await update.confirm(["改名", "覆盖粘贴", "新增"], using: importer)
        XCTAssertEqual(result.updatedCount, 1)
        XCTAssertEqual(result.importedCount, 0)
        let rows = try await repository.fetchAllForBackup()
        XCTAssertEqual(Set(rows.map { $0.source.sourceName }), ["改名", "粘贴"])
        let refreshed = try await db.sourceSubscriptions()
        XCTAssertEqual(refreshed.first?.members, feed.members)
    }

    @MainActor func testUpdateAllContinuesAfterFailuresAndKeepsActualGroupsAndEnable() async throws {
        let (db, repository, importer) = try library()
        let addresses = ["a", "b", "c", "d"].map { "https://feed.example/\($0)" }
        let batch = try await SourceBatchImport.prepare(addresses.joined(separator: "\n"), using: importer,
                                                       scanned: Set(addresses), download: { url in
            try Self.response(url, Self.rows([("书源\(url.lastPathComponent)", url.lastPathComponent)]))
        }, progress: { _ in })
        let report = try await batch.confirm(Set(batch.preview.items.map(\.selectionAlias)), using: importer)
        XCTAssertEqual(report.importedCount, 4)
        let feeds = try await db.sourceSubscriptions()
        XCTAssertEqual(feeds.map(\.address), addresses)
        XCTAssertEqual(feeds.last?.members, ["书源d": ""])
        let source = try await repository.fetchSource(alias: "书源d")
        let changed = try await repository.commitSourceCheck(source: XCTUnwrap(source), group: "本地", disable: true)
        XCTAssertTrue(changed)
        var progress: [String] = []
        let summary = await SourceBatchImport.updateAll(feeds, using: importer, download: { url in
            switch url.lastPathComponent {
            case "a": throw URLError(.timedOut)
            case "b": return try Self.response(url, Data(), status: 503)
            case "c": return try Self.response(url, Data("[]".utf8))
            default: return try Self.response(url, Self.rows([("新版", "d"), ("其他订阅", "a"), ("新增", "e")]))
            }
        }, progress: { progress.append($0) })
        XCTAssertEqual(progress.count, 4)
        XCTAssertEqual(summary.updated, 1)
        XCTAssertEqual(summary.failed, 3)
        XCTAssertEqual(summary.unchanged, 0)
        let stored = try await repository.fetchAllForBackup()
        XCTAssertEqual(stored.count, 4)
        XCTAssertEqual(Set(stored.map { $0.source.sourceName }), ["书源a", "书源b", "书源c", "新版"])
        let updated = try XCTUnwrap(stored.first { $0.alias == "书源d" })
        XCTAssertEqual(updated.source.sourceName, "新版")
        XCTAssertEqual(updated.source.sourceGroup, "本地")
        XCTAssertEqual(updated.source.enable, 0)
        let after = try await db.sourceSubscriptions()
        XCTAssertEqual(after.map(\.address), addresses)
    }

    @MainActor func testDuplicateRemoteIdentityIsSkippedAndDownloadErrorsDoNotExposeQuery() async throws {
        let (db, repository, importer) = try library()
        let address = "https://feed.example/list?x=private-value"
        try await subscribe(address, data: Self.rows([("甲", "1"), ("乙", "2")]), using: importer)
        let feeds = try await db.sourceSubscriptions()
        let feed = try XCTUnwrap(feeds.first)
        let failed = try await SourceBatchImport.prepareUpdate(feed, using: importer, download: { url in
            throw NSError(domain: "test", code: 1, userInfo: [NSLocalizedDescriptionKey: url.absoluteString])
        }, progress: { _ in })
        XCTAssertTrue(failed.preview.items.isEmpty)
        XCTAssertFalse(failed.warnings.joined().contains("private-value"))
        let summary = await SourceBatchImport.updateAll(feeds, using: importer, download: { url in
            try Self.response(url, Self.rows([("重复一", "1"), ("重复二", "1"), ("乙", "2")]))
        }, progress: { _ in })
        XCTAssertEqual(summary.updated, 0)
        XCTAssertEqual(summary.failed, 1)
        XCTAssertEqual(summary.unchanged, 1)
        let saved = try await repository.fetchAllForBackup()
        XCTAssertEqual(Set(saved.map { $0.source.sourceName }), ["甲", "乙"])
    }

    @MainActor func testNativeEnvelopeKeySurvivesDomainChangeAndDoesNotFollowSameURL() async throws {
        let (db, repository, importer) = try library()
        let address = "https://feed.example/list.xbs"
        let initial = XBSEncoder.encode(Data(#"{"固定键":{"sourceName":"旧名","sourceUrl":"https://old.example","searchBook":{}}}"#.utf8))
        try await subscribe(address, data: initial, using: importer)
        let feeds = try await db.sourceSubscriptions()
        XCTAssertEqual(feeds.first?.members, ["固定键": "固定键"])
        let next = XBSEncoder.encode(Data(#"{"固定键":{"sourceName":"新名","sourceUrl":"https://new.example","searchBook":{}},"别的键":{"sourceName":"无关","sourceUrl":"https://old.example","searchBook":{}}}"#.utf8))
        let result = await SourceBatchImport.updateAll(feeds, using: importer, download: { try Self.response($0, next) }, progress: { _ in })
        XCTAssertEqual(result.updated, 1)
        let saved = try await repository.fetchAllForBackup()
        XCTAssertEqual(saved.map(\.alias), ["固定键"])
        XCTAssertEqual(saved.first?.source.sourceUrl, "https://new.example")
    }

    @MainActor func testStaleUpdateCannotRestoreUnsubscribedDeletedOrReplacedSource() async throws {
        let (db, repository, importer) = try library()
        let address = "https://feed.example/list"
        let original = try Self.rows([("甲", "1")])
        _ = try await importer.execute(rawData: original, fileExtension: "json")
        try await subscribe(address, data: original, using: importer) // unchanged still gains ownership
        let feeds = try await db.sourceSubscriptions()
        let feed = try XCTUnwrap(feeds.first)
        let update = try await SourceBatchImport.prepareUpdate(feed, using: importer, download: { url in
            try Self.response(url, Self.rows([("订阅更新", "1")]))
        }, progress: { _ in })
        try await db.removeSourceSubscription(feed)
        let stale = try await update.confirm(["订阅更新"], using: importer)
        XCTAssertEqual(stale.failedCount, 1)
        let retained = try await repository.fetchSource(alias: "甲")
        XCTAssertEqual(retained?.source.sourceName, "甲")
        try await subscribe(address, data: original, using: importer)
        _ = try await importer.execute(rawData: Self.rows([("本地替换", "1")]), fileExtension: "json")
        let replaced = try await db.sourceSubscriptions()
        XCTAssertTrue(replaced.isEmpty)
        let refused = try await update.confirm(["订阅更新"], using: importer)
        XCTAssertEqual(refused.failedCount, 1)
        try await subscribe(address, data: original, using: importer)
        try await repository.deleteSource("甲")
        let deleted = try await db.sourceSubscriptions()
        XCTAssertTrue(deleted.isEmpty)
        let removed = try await update.confirm(["订阅更新"], using: importer)
        XCTAssertEqual(removed.failedCount, 1)
        let empty = try await repository.fetchAllForBackup()
        XCTAssertTrue(empty.isEmpty)
    }

    @MainActor func testTwoPreparedUpdatesUseCompareAndSwapWithoutOverwritingFirstCommit() async throws {
        let (db, repository, importer) = try library()
        let address = "https://feed.example/cas"
        try await subscribe(address, data: Self.rows([("甲", "1")]), using: importer)
        let feeds = try await db.sourceSubscriptions()
        let feed = try XCTUnwrap(feeds.first)
        let first = try await SourceBatchImport.prepareUpdate(feed, using: importer, download: { url in
            try Self.response(url, Self.rows([("第一次更新", "1")]))
        }, progress: { _ in })
        let second = try await SourceBatchImport.prepareUpdate(feed, using: importer, download: { url in
            try Self.response(url, Self.rows([("过期第二次更新", "1")]))
        }, progress: { _ in })
        let selected = Set(first.preview.items.map(\.selectionAlias))
        let committed = try await first.confirm(selected, using: importer)
        XCTAssertEqual(committed.updatedCount, 1)
        let stale = try await second.confirm(Set(second.preview.items.map(\.selectionAlias)), using: importer)
        XCTAssertEqual(stale.failedCount, 1, "A second snapshot must fail its stale owner/revision check")
        let retained = try await repository.fetchSource(alias: "甲")
        XCTAssertEqual(retained?.source.sourceName, "第一次更新")
        let afterFirst = try await db.sourceSubscriptions()
        XCTAssertEqual(afterFirst.first?.address, address)
    }

    @MainActor func testPreparedUpdateRejectsAfterSubscriptionRebindAndKeepsNewOwnerAddress() async throws {
        let (db, repository, importer) = try library()
        let originalAddress = "https://feed.example/rebind-old"
        let reboundAddress = "https://feed.example/rebind-new"
        try await subscribe(originalAddress, data: Self.rows([("甲", "1")]), using: importer)
        let feeds = try await db.sourceSubscriptions()
        let original = try XCTUnwrap(feeds.first)
        let stale = try await SourceBatchImport.prepareUpdate(original, using: importer, download: { url in
            try Self.response(url, Self.rows([("不应写入", "1")]))
        }, progress: { _ in })
        try await db.rebindSourceSubscription(original, to: reboundAddress, members: original.members)
        let result = try await stale.confirm(Set(stale.preview.items.map(\.selectionAlias)), using: importer)
        XCTAssertEqual(result.failedCount, 1, "A batch prepared before rebind must be rejected")
        let retained = try await repository.fetchSource(alias: "甲")
        XCTAssertEqual(retained?.source.sourceName, "甲")
        let afterRebind = try await db.sourceSubscriptions()
        XCTAssertEqual(afterRebind.first?.address, reboundAddress)
    }

    @MainActor func testFailedOwnershipWriteRollsBackSourceAndKeepsSubscription() async throws {
        let (db, repository, importer) = try library()
        let address = "https://feed.example/list"
        try await subscribe(address, data: Self.rows([("甲", "1")]), using: importer)
        let feeds = try await db.sourceSubscriptions()
        try await db.execute("""
            CREATE TRIGGER refuse_feed BEFORE INSERT ON source_subscriptions
            BEGIN SELECT RAISE(ABORT, 'test failure'); END;
            """)
        let result = await SourceBatchImport.updateAll(feeds, using: importer, download: { url in
            try Self.response(url, Self.rows([("新版", "1")]))
        }, progress: { _ in })
        XCTAssertEqual(result.failed, 1)
        XCTAssertEqual(result.updated, 0)
        let unchanged = try await repository.fetchSource(alias: "甲")
        XCTAssertEqual(unchanged?.source.sourceName, "甲")
        let after = try await db.sourceSubscriptions()
        XCTAssertEqual(after.map(\.address), [address])
    }
}
