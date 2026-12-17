import Foundation
import XCTest
@testable import mtsk

final class FeedBindingTests: XCTestCase {
    private let first = "https://updates.example/one.json"
    private let second = "https://updates.example/two.json"

    private func store(file: String = "binding-\(UUID().uuidString).sqlite") throws -> Database {
        let folder = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(file + suffix))
            }
        }
        return Database(filename: file)
    }

    private func seed(_ db: Database) async throws {
        for alias in ["A", "B", "A#2"] {
            let native = alias == "A#2"
            try await db.execute("""
                INSERT INTO sources(id,alias,book_source_url,source_name,source_url,enable,weight,raw_json,
                                    normalized_json,created_at,updated_at)
                VALUES(?,?,?,?,?,0,1,'{}',?,1,2)
                """, bindings: [.text(alias), .text(alias), .text(native ? "" : "https://books.example/\(alias)"),
                                .text("源\(alias)"), .text("https://books.example/\(native ? "A" : alias)"),
                                .text(native ? #"{"ruleEngine":"xiangse-adapter"}"# : #"{"ruleEngine":"legado"}"#)])
        }
    }

    private func feed(_ db: Database, _ address: String) async throws -> SourceSubscription {
        let values = try await db.sourceSubscriptions()
        return try XCTUnwrap(values.first { $0.address == address })
    }

    private func expectRejection(_ action: () async throws -> Void, file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await action()
            XCTFail("Unexpectedly accepted stale or mismatching source", file: file, line: line)
        } catch ReaderError.invalidSource { }
        catch { XCTFail("Unexpected error: \(error)", file: file, line: line) }
    }

    func testAutomaticNamesShowPublisherOrHostWithoutSignedPathOrFirstMember() {
        let root = "https://raw.githubusercontent.com/baili168/mtsk-open-source/"
        func title(_ address: String, count: Int = 2, firstName: String = "首个成员") -> String {
            let members = count == 1 ? ["A":""] : ["A":"", "B":""]
            return SourceSubscription(address: address, firstName: firstName, members: members).displayTitle
        }
        for path in ["book-sources/subscription.json", "refs/heads/book-sources/subscription.json?token=secret"] {
            XCTAssertEqual(title(root + path), "红笺书源订阅")
            XCTAssertEqual(title(root + path, count: 1), "红笺书源订阅")
        }
        XCTAssertEqual(title(root + "other/subscription.json"), "baili168 / mtsk-open-source")
        XCTAssertEqual(title("https://raw.githubusercontent.com/team-A/library_1/main/hidden.json?auth=X"), "team-A / library_1")
        XCTAssertEqual(title("https://raw.githubusercontent.com/user%2Fkey/project/main/file.json"), "raw.githubusercontent.com")
        XCTAssertEqual(title("https://example.org/secret/list?token=private"), "example.org")
        XCTAssertEqual(title("https://example.org/other?token=private", firstName: "其他成员"), "example.org")
        XCTAssertEqual(title(first, count: 1), "首个成员")
        XCTAssertEqual(title(first, count: 1, firstName: "  "), "updates.example")
    }

    func testRenamePersistsAcrossRestartAndMoveWithoutChangingChecksOrMemberIdentity() async throws {
        let file = "binding-rename-\(UUID().uuidString).sqlite"
        let db = try store(file: file)
        try await seed(db)
        let official = "https://raw.githubusercontent.com/baili168/mtsk-open-source/book-sources/subscription.json?sig=ab%2Bcd"
        try await db.rebindSourceSubscription(nil, to: official, members: ["A":"", "B":""])
        let initial = try await feed(db, official)
        try await db.setSourceSubscriptionEnabled(initial, enabled: false)
        let paused = try await feed(db, official)
        try await db.recordSubscriptionCheck(paused, available: 1, updated: false, error: nil)
        let checked = try await feed(db, official)
        try await db.renameSourceSubscription(checked, name: "  我的收藏  ")
        await expectRejection { try await db.renameSourceSubscription(checked, name: "过期窗口") }
        let reopened = Database(filename: file)
        let renamed = try await feed(reopened, official)
        XCTAssertEqual(renamed.displayTitle, "我的收藏")
        XCTAssertEqual(renamed.automaticTitle, "红笺书源订阅")
        XCTAssertEqual(renamed.id, checked.id)
        XCTAssertEqual(renamed.feedID, checked.feedID)
        XCTAssertEqual(renamed.address, official)
        XCTAssertEqual(renamed.members, checked.members)
        XCTAssertFalse(renamed.isEnabled)
        XCTAssertEqual(renamed.lastCheckedAt, checked.lastCheckedAt)
        XCTAssertEqual(renamed.availableUpdates, 1)
        let member = try XCTUnwrap(renamed.scoped(to: "B"))
        XCTAssertEqual(member.displayTitle, "源B")
        await expectRejection { try await reopened.renameSourceSubscription(member, name: "不改整组") }
        for invalid in ["   ", "换\n行", String(repeating: "名", count: 65)] {
            await expectRejection { try await reopened.renameSourceSubscription(renamed, name: invalid) }
        }
        // Display edits neither invalidate the checked rules nor rename installed sources.
        try await db.recordSubscriptionCheck(checked, available: 0, updated: false, error: nil)
        let ready = try await feed(db, official)
        try await db.rebindSourceSubscription(ready, to: second, members: ready.members)
        let moved = try await feed(reopened, second)
        XCTAssertEqual(moved.displayTitle, "我的收藏")
        try await reopened.renameSourceSubscription(moved, name: nil)
        let reset = try await feed(db, second)
        XCTAssertNil(reset.customName)
        XCTAssertEqual(reset.displayTitle, "updates.example")
        let unchanged = try await db.query("SELECT id FROM sources WHERE enable=0 AND source_name='源'||alias AND updated_at=2")
        XCTAssertEqual(unchanged.count, 3)
    }

    func testBuild36FeedsDefaultToEnabledAndPersistToggleWithoutTouchingSourcesOrCache() async throws {
        let file = "binding-migration-\(UUID().uuidString).sqlite"
        let db = try store(file: file)
        try await seed(db)
        // The same three tables and existing ownership as a Build 36 installation.
        try await db.execute("CREATE TABLE source_feeds(id TEXT PRIMARY KEY NOT NULL, address TEXT NOT NULL UNIQUE, kind TEXT NOT NULL DEFAULT 'direct')")
        try await db.execute("""
            CREATE TABLE source_feed_files(id TEXT PRIMARY KEY NOT NULL, feed_id TEXT NOT NULL REFERENCES source_feeds(id) ON DELETE CASCADE,
                remote_key TEXT NOT NULL, address TEXT NOT NULL, checked_at REAL, updated_at REAL, last_error TEXT, available INTEGER,
                UNIQUE(feed_id, remote_key))
            """)
        try await db.execute("""
            CREATE TABLE source_subscriptions(source_id TEXT PRIMARY KEY NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                file_id TEXT NOT NULL REFERENCES source_feed_files(id) ON DELETE CASCADE, native_key TEXT NOT NULL, revision TEXT NOT NULL,
                checked_at REAL, updated_at REAL, last_error TEXT, available INTEGER)
            """)
        let feedID = UUID(), fileID = UUID()
        try await db.execute("INSERT INTO source_feeds(id,address) VALUES(?,?)", bindings: [.text(feedID.uuidString), .text(first)])
        try await db.execute("INSERT INTO source_feed_files(id,feed_id,remote_key,address,checked_at,available) VALUES(?,?,'direct',?,25,1)",
                             bindings: [.text(fileID.uuidString), .text(feedID.uuidString), .text(first)])
        try await db.execute("INSERT INTO source_subscriptions(source_id,file_id,native_key,revision) VALUES('A',?,'','rev')", bindings: [.text(fileID.uuidString)])
        try await db.execute("INSERT INTO chapter_cache(id,source_id,chapter_url,raw_content,clean_content,fetched_at) VALUES ('c','A','1','body','body',1)")
        try await db.execute("INSERT INTO chapter_list_cache(id,source_id,chapter_list_url,chapters_json,fetched_at) VALUES ('l','A','2','[]',1)")
        let migrated = try await feed(db, first)
        XCTAssertTrue(migrated.isEnabled)
        XCTAssertNil(migrated.customName)
        XCTAssertEqual(migrated.displayTitle, "源A")
        try await db.renameSourceSubscription(migrated, name: "迁移后改名")
        XCTAssertEqual(migrated.id, fileID)
        XCTAssertEqual(migrated.feedID, feedID)
        try await db.setSourceSubscriptionEnabled(migrated, enabled: false)
        let reopened = Database(filename: file)
        let paused = try await feed(reopened, first)
        XCTAssertFalse(paused.isEnabled)
        XCTAssertEqual(paused.displayTitle, "迁移后改名")
        XCTAssertEqual(paused.scoped(to: "A")?.displayTitle, "源A")
        XCTAssertEqual(paused.members, ["A":""])
        XCTAssertEqual(paused.availableUpdates, 1)
        XCTAssertEqual(paused.lastCheckedAt, Date(timeIntervalSince1970: 25))
        let participating = try await reopened.participatesInSubscriptionBatch(migrated)
        XCTAssertFalse(participating)
        try await reopened.rebindSourceSubscription(paused, to: second, members: paused.members)
        let moved = try await feed(db, second)
        XCTAssertFalse(moved.isEnabled)
        try await db.setSourceSubscriptionEnabled(moved, enabled: true)
        let enabled = try await feed(reopened, second)
        XCTAssertTrue(enabled.isEnabled)
        let sources = try await db.query("SELECT id FROM sources WHERE updated_at=2 AND raw_json='{}' AND enable=0")
        let content = try await db.query("SELECT clean_content FROM chapter_cache WHERE id='c'")
        let catalog = try await db.query("SELECT id FROM chapter_list_cache WHERE id='l'")
        XCTAssertEqual(sources.count, 3)
        XCTAssertEqual(content.first?.string("clean_content"), "body")
        XCTAssertEqual(catalog.count, 1)
    }

    @MainActor func testToggleInvalidatesAnOldBatchEvenAfterReenable() async throws {
        let db = try store()
        let repository = SQLiteSourceRepository(database: db)
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
                                            repository: repository, logger: AppLogger(), xbsDecoder: XBSDecoder())
        let original = Data(#"{"bookSourceName":"源A","bookSourceUrl":"https://books.example/a"}"#.utf8)
        _ = try await importer.execute(decodedJSON: original, selectedInputAliases: ["源A"], subscription: .subscribe(first))
        let snapshot = try await feed(db, first)
        try await db.setSourceSubscriptionEnabled(snapshot, enabled: false)
        let paused = try await feed(db, first)
        var calls = 0
        let summary = await SourceBatchImport.updateAll([paused], using: importer, download: { _ in
            calls += 1
            throw URLError(.cannotConnectToHost)
        }, progress: { _ in })
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(summary.failed, 0)
        try await db.setSourceSubscriptionEnabled(paused, enabled: true)
        await expectRejection { try await db.recordSubscriptionCheck(snapshot, available: 1, updated: false, error: nil) }
        await expectRejection { try await db.setSourceSubscriptionEnabled(snapshot, enabled: false) }
        let late = Data(#"{"bookSourceName":"过期","bookSourceUrl":"https://books.example/a"}"#.utf8)
        let rejected = try await importer.execute(decodedJSON: late, selectedInputAliases: ["过期"], subscription: .refresh(snapshot))
        XCTAssertEqual(rejected.failedCount, 1)
        let current = try await feed(db, first)
        XCTAssertTrue(current.isEnabled)
        XCTAssertEqual(current.firstName, "源A")
        XCTAssertNil(current.lastCheckedAt)
    }

    func testStableFileIdentityWholeMoveSplitAndDetachPreserveRulesAndCache() async throws {
        let db = try store()
        try await seed(db)
        try await db.execute("INSERT INTO chapter_cache(id,source_id,chapter_url,raw_content,clean_content,fetched_at) VALUES ('c','A','1','body','body',1)")
        try await db.execute("INSERT INTO chapter_list_cache(id,source_id,chapter_list_url,chapters_json,fetched_at) VALUES ('l','A','2','[]',1)")
        let members = ["A":"", "B":""]
        try await db.rebindSourceSubscription(nil, to: first, members: members)
        let original = try await feed(db, first)
        let reread = try await feed(db, first)
        XCTAssertEqual(reread.id, original.id)
        try await db.rebindSourceSubscription(original, to: second, members: members)
        let moved = try await feed(db, second)
        XCTAssertEqual(moved.id, original.id)
        XCTAssertEqual(moved.feedID, original.feedID)
        XCTAssertNil(moved.scoped(to: "missing"))
        let single = try XCTUnwrap(moved.scoped(to: "A"))
        try await db.rebindSourceSubscription(single, to: first, members: single.members)
        let separate = try await feed(db, first)
        let other = try await feed(db, second)
        XCTAssertEqual(separate.members, ["A":""])
        XCTAssertEqual(other.members, ["B":""])
        XCTAssertNotEqual(separate.id, other.id)
        await expectRejection { try await db.removeSourceSubscription(moved) }
        try await db.rebindSourceSubscription(separate, to: second, members: separate.members)
        let reunited = try await feed(db, second)
        XCTAssertEqual(reunited.id, other.id)
        await expectRejection { try await db.removeSourceBinding(moved, alias: "A") }
        try await db.removeSourceBinding(reunited, alias: "A")
        let remaining = try await feed(db, second)
        XCTAssertEqual(remaining.members, ["B":""])
        try await db.removeSourceSubscription(remaining)
        let empty = try await db.sourceSubscriptions()
        XCTAssertTrue(empty.isEmpty)
        let sources = try await db.query("SELECT id FROM sources WHERE updated_at=2 AND raw_json='{}' AND enable=0")
        let content = try await db.query("SELECT clean_content FROM chapter_cache WHERE id='c'")
        let catalog = try await db.query("SELECT id FROM chapter_list_cache WHERE id='l'")
        XCTAssertEqual(sources.count, 3)
        XCTAssertEqual(content.first?.string("clean_content"), "body")
        XCTAssertEqual(catalog.count, 1)
    }

    func testBindingRejectsStaleSourceWrongEngineWrongMemberAndOtherOwnerAtomically() async throws {
        let db = try store()
        try await seed(db)
        await expectRejection {
            try await db.rebindSourceSubscription(nil, to: first, members: ["A":""], expectedUpdates: ["A":Date(timeIntervalSince1970: 1)])
        }
        await expectRejection { try await db.rebindSourceSubscription(nil, to: first, members: ["A":"A"]) }
        await expectRejection { try await db.rebindSourceSubscription(nil, to: first, members: ["A#2":""]) }
        await expectRejection { try await db.rebindSourceSubscription(nil, to: first, members: ["A#2":"B"]) }
        try await db.rebindSourceSubscription(nil, to: first, members: ["A#2":"A"], expectedUpdates: ["A#2":Date(timeIntervalSince1970: 2)])
        let original = try await feed(db, first)
        await expectRejection { try await db.rebindSourceSubscription(nil, to: second, members: ["B":"", "A#2":"A"]) }
        await expectRejection { try await db.rebindSourceSubscription(original, to: second, members: ["A":""]) }
        await expectRejection { try await db.rebindSourceSubscription(original, to: "not a URL", members: original.members) }
        let all = try await db.sourceSubscriptions()
        XCTAssertEqual(all.count, 1)
        XCTAssertEqual(all.first?.members, ["A#2":"A"])
        XCTAssertEqual(all.first?.address, first)
    }

    func testIndependentMemberCheckKeepsFileStatusAndRejectsLateStatus() async throws {
        let db = try store()
        try await seed(db)
        try await db.rebindSourceSubscription(nil, to: first, members: ["A":"", "B":""])
        let original = try await feed(db, first)
        try await db.recordSubscriptionCheck(original, available: 2, updated: false, error: nil)
        let before = try await feed(db, first)
        let member = try XCTUnwrap(before.scoped(to: "B"))
        XCTAssertEqual(member.firstName, "源B")
        try await db.recordSubscriptionCheck(member, available: nil, updated: false, error: "https://updates.example/list?private=hidden")
        let after = try await feed(db, first)
        XCTAssertEqual(after.availableUpdates, 2)
        XCTAssertEqual(after.lastCheckedAt, before.lastCheckedAt)
        XCTAssertNil(after.lastError)
        XCTAssertNil(after.scoped(to: "A")?.lastCheckedAt)
        let error = try XCTUnwrap(after.scoped(to: "B")?.lastError)
        XCTAssertFalse(error.contains("hidden"))
        await expectRejection { try await db.recordSubscriptionCheck(before, available: 0, updated: true, error: nil) }
        try await db.recordSubscriptionCheck(after, available: 0, updated: true, error: nil)
        let final = try await feed(db, first)
        XCTAssertEqual(final.availableUpdates, 0)
        XCTAssertNotNil(final.lastUpdatedAt)
    }

    @MainActor func testCheckedDownloadCannotOverwriteNewerRulesOrClaimAnotherFeed() async throws {
        let db = try store()
        let repository = SQLiteSourceRepository(database: db)
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
                                            repository: repository, logger: AppLogger(), xbsDecoder: XBSDecoder())
        func payload(_ name: String) -> Data {
            Data("[{\"bookSourceName\":\"\(name)\",\"bookSourceUrl\":\"https://books.example/a\"}]".utf8)
        }
        _ = try await importer.execute(rawData: payload("A"), fileExtension: "json")
        try await db.rebindSourceSubscription(nil, to: first, members: ["A":""])
        let earlier = try await feed(db, first)
        let newer = try await feed(db, first)
        try await db.recordSubscriptionCheck(newer, available: 1, updated: false, error: nil)
        let success = try await importer.execute(decodedJSON: payload("new"), selectedInputAliases: ["new"], subscription: .refresh(newer))
        XCTAssertEqual(success.updatedCount, 1)
        try await db.recordSubscriptionCheck(newer, available: 0, updated: true, error: nil)
        for request in [SourceSubscriptionImport.refresh(earlier), .refresh(newer), .subscribe(second)] {
            let failed = try await importer.execute(decodedJSON: payload("old"), selectedInputAliases: ["old"], subscription: request)
            XCTAssertEqual(failed.failedCount, 1)
        }
        let retained = try await repository.fetchSource(alias: "A")
        XCTAssertEqual(retained?.source.sourceName, "new")
        let all = try await db.sourceSubscriptions()
        XCTAssertEqual(all.map(\.address), [first])
    }

    @MainActor func testSameNativeKeyCannotClaimAnotherSiteByInitialSubscription() async throws {
        let db = try store()
        let repository = SQLiteSourceRepository(database: db)
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
                                            repository: repository, logger: AppLogger(), xbsDecoder: XBSDecoder())
        let installed = Data(#"{"固定键":{"sourceName":"旧名","sourceUrl":"https://old.example","searchBook":{}}}"#.utf8)
        let other = Data(#"{"固定键":{"sourceName":"同名不同站","sourceUrl":"https://other.example","searchBook":{}}}"#.utf8)
        let created = try await importer.execute(rawData: installed, fileExtension: "json")
        XCTAssertEqual(created.importedCount, 1)
        let result = try await importer.execute(decodedJSON: other, selectedInputAliases: ["固定键"], subscription: .subscribe(first))
        XCTAssertEqual(result.failedCount, 1)
        let retained = try await repository.fetchSource(alias: "固定键")
        XCTAssertEqual(retained?.source.sourceUrl, "https://old.example")
        let feeds = try await db.sourceSubscriptions()
        XCTAssertTrue(feeds.isEmpty)
    }

    func testBuild34TableIsIsolatedAndFilesCanShareAFeed() async throws {
        let db = try store()
        try await seed(db)
        try await db.execute("CREATE TABLE source_subscriptions(source_id TEXT PRIMARY KEY REFERENCES sources(id) ON DELETE CASCADE, address TEXT NOT NULL, native_key TEXT NOT NULL)")
        try await db.execute("INSERT INTO source_subscriptions VALUES('A','https://legacy.example','')")
        let migrated = try await db.sourceSubscriptions()
        XCTAssertTrue(migrated.isEmpty)
        let old = try await db.query("SELECT source_id FROM source_subscriptions_b34")
        XCTAssertEqual(old.first?.string("source_id"), "A")
        try await db.rebindSourceSubscription(nil, to: first, members: ["A":""])
        let root = try await feed(db, first)
        let childID = UUID().uuidString
        try await db.execute("UPDATE source_feeds SET kind='catalog' WHERE id=?", bindings: [.text(root.feedID.uuidString)])
        try await db.execute("INSERT INTO source_feed_files(id,feed_id,remote_key,address) VALUES(?,?,'child',?)",
                             bindings: [.text(childID), .text(root.feedID.uuidString), .text(second)])
        try await db.execute("INSERT INTO source_subscriptions(source_id,file_id,native_key,revision) VALUES('B',?,'','fixture')", bindings: [.text(childID)])
        let entries = try await db.sourceSubscriptions()
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(Set(entries.map(\.feedID)), [root.feedID])
        XCTAssertEqual(Set(entries.map(\.id)).count, 2)
        try await db.renameSourceSubscription(root, name: "只改第一项")
        let sibling = try await feed(db, second)
        XCTAssertNil(sibling.customName)
        XCTAssertEqual(sibling.displayTitle, "源B")
        try await db.removeSourceSubscription(root)
        let remaining = try await db.sourceSubscriptions()
        XCTAssertEqual(remaining.map(\.address), [second])
    }
}
