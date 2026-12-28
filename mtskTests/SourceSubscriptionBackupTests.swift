import Foundation
import XCTest
@testable import mtsk

final class SourceSubscriptionBackupTests: XCTestCase {
    private struct Fixture {
        let database: Database
        let repository: SQLiteSourceRepository
        let importer: ImportSourcesUseCase
        let model: MeViewModel
        let defaults: UserDefaults
    }

    @MainActor
    private func fixture(_ label: String) throws -> Fixture {
        let id = "SourceSubscriptionBackup-\(label)-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: id))
        let filename = id + ".sqlite"
        let root = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        addTeardownBlock {
            UserDefaults(suiteName: id)?.removePersistentDomain(forName: id)
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: root.appendingPathComponent(filename + suffix))
            }
        }
        let database = Database(filename: filename)
        let repository = SQLiteSourceRepository(database: database)
        let importer = ImportSourcesUseCase(
            validator: SourceValidator(environment: .current),
            normalizer: SourceNormalizer(),
            repository: repository,
            logger: AppLogger(),
            xbsDecoder: XBSDecoder()
        )
        let model = makeModel(database: database, repository: repository, defaults: defaults)
        return Fixture(database: database, repository: repository, importer: importer, model: model, defaults: defaults)
    }

    @MainActor
    private func makeModel(database: Database, repository: SQLiteSourceRepository, defaults: UserDefaults) -> MeViewModel {
        let cache = SQLiteCacheRepository(database: database)
        let runner = SubscriptionOfflineRunner()
        let gate = PremiumGate(
            entitlements: EntitlementStore(client: StoreKitPremiumClient(), buildPolicy: .selfSigned),
            defaults: defaults
        )
        return MeViewModel(
            sourceRepository: repository,
            cacheRepository: cache,
            progressRepository: SQLiteProgressRepository(database: database),
            coverStore: CoverStore(),
            fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: defaults),
            saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
            fetchBookDetailUseCase: FetchBookDetailUseCase(sourceRepository: repository, runner: runner),
            fetchChapterListUseCase: FetchChapterListUseCase(
                sourceRepository: repository, cacheRepository: cache, runner: runner
            ),
            fetchChapterContentUseCase: FetchChapterContentUseCase(
                environment: .current, sourceRepository: repository, cacheRepository: cache,
                runner: runner, contentCleaner: ContentCleaner()
            ),
            userDefaults: defaults,
            bookDataStore: BackupBookDataStore(
                comicProgress: SQLiteComicReadingProgressRepository(database: database),
                bookmarks: SQLiteBookmarkRepository(database: database),
                bookExtras: SQLiteBookExtraRepository(database: database),
                annotations: SQLiteBookAnnotationRepository(database: database)
            ),
            premiumGate: gate
        )
    }

    @MainActor
    private func seedSources(_ entries: [(name: String, path: String)], in fixture: Fixture) async throws {
        let objects: [[String: Any]] = entries.map {
            ["bookSourceName": $0.name, "bookSourceUrl": "https://books.example/\($0.path)"]
        }
        let data = try JSONSerialization.data(withJSONObject: objects)
        let result = try await fixture.importer.execute(rawData: data, fileExtension: "json")
        XCTAssertEqual(result.importedCount, entries.count)
    }

    private func source(_ alias: String, url: String, time: TimeInterval = 100) throws -> StoredSource {
        let raw = "{\"bookSourceName\":\"\(alias)\",\"bookSourceUrl\":\"\(url)\"}"
        let value = try LegadoSourceAdapter.decodeBookSource(fromRawJSON: raw)
        return StoredSource(
            alias: alias,
            rawJSON: raw,
            importedAt: Date(timeIntervalSince1970: time),
            updatedAt: Date(timeIntervalSince1970: time),
            source: value,
            normalized: SourceNormalizer().normalize(alias: alias, source: value)
        )
    }

    private func feed(_ database: Database, address: String) async throws -> SourceSubscription {
        let feeds = try await database.sourceSubscriptions()
        return try XCTUnwrap(feeds.first { $0.address == address })
    }

    @MainActor
    private func exportedPackage(_ fixture: Fixture) async throws -> BackupPackage {
        let exported = try await fixture.model.exportBackupData(forICloud: true)
        return try fixture.model.decodeValidatedICloudBackup(from: exported.data)
    }

    @MainActor
    func testFullBackupRoundTripsSubscriptionFilesStatusAndBindings() async throws {
        let origin = try fixture("roundtrip-origin")
        try await seedSources([("甲", "a"), ("乙", "b"), ("丙", "c")], in: origin)
        let address = "https://updates.example/list.json?token=private-value"
        let secondAddress = "https://updates.example/part2.json"
        try await origin.database.rebindSourceSubscription(nil, to: address, members: ["甲": "", "乙": ""])
        var current = try await feed(origin.database, address: address)
        try await origin.database.setSourceSubscriptionEnabled(current, enabled: false)
        current = try await feed(origin.database, address: address)
        try await origin.database.renameSourceSubscription(current, name: "我的订阅")
        current = try await feed(origin.database, address: address)
        try await origin.database.recordSubscriptionCheck(current, available: 2, updated: false, error: nil)
        current = try await feed(origin.database, address: address)

        // 第二个文件证明 source_feeds 与 source_feed_files 的一对多关系不会被压平。
        let childFileID = UUID().uuidString
        try await origin.database.execute(
            "UPDATE source_feeds SET kind = 'catalog' WHERE id = ?;",
            bindings: [.text(current.feedID.uuidString)]
        )
        try await origin.database.execute("""
            INSERT INTO source_feed_files(id, feed_id, remote_key, address, custom_name, checked_at, available)
            VALUES(?, ?, 'part-2', ?, '分卷', 12345, 1);
            """, bindings: [
                .text(childFileID), .text(current.feedID.uuidString), .text(secondAddress)
            ])
        try await origin.database.execute("""
            INSERT INTO source_subscriptions(source_id, file_id, native_key, revision, checked_at, updated_at, available)
            VALUES('丙', ?, '', 'child-revision', 100, 200, 1);
            """, bindings: [.text(childFileID)])

        let package = try await exportedPackage(origin)
        let backupFeed = try XCTUnwrap(package.subscriptions?.first)
        XCTAssertEqual(package.subscriptions?.count ?? 0, 1)
        XCTAssertEqual(backupFeed.address, address)
        XCTAssertEqual(backupFeed.kind, "catalog")
        XCTAssertFalse(backupFeed.enabled)
        XCTAssertEqual(backupFeed.files.count, 2)
        let directFile = try XCTUnwrap(backupFeed.files.first { $0.remoteKey == "direct" })
        XCTAssertEqual(directFile.address, address)
        XCTAssertEqual(directFile.customName, "我的订阅")
        XCTAssertEqual(directFile.available ?? -1, 2)
        XCTAssertNotNil(directFile.checkedAt)
        XCTAssertEqual(Set(directFile.bindings.map(\.alias)), Set(["甲", "乙"]))
        XCTAssertTrue(directFile.bindings.allSatisfy { $0.nativeKey.isEmpty })
        let childFile = try XCTUnwrap(backupFeed.files.first { $0.remoteKey == "part-2" })
        XCTAssertEqual(childFile.address, secondAddress)
        XCTAssertEqual(childFile.customName, "分卷")
        XCTAssertEqual(childFile.checkedAt, Date(timeIntervalSince1970: 12345))
        XCTAssertEqual(childFile.bindings.map(\.alias), ["丙"])
        XCTAssertEqual(childFile.bindings.first?.revision ?? "", "child-revision")

        let target = try fixture("roundtrip-target")
        try await target.model.restoreICloudBackup(package: package)
        let restored = try await target.database.sourceSubscriptions()
        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(Set(restored.map(\.feedID)).count, 1)
        let direct = try XCTUnwrap(restored.first { $0.address == address })
        XCTAssertEqual(direct.members, ["甲": "", "乙": ""])
        XCTAssertEqual(direct.customName, "我的订阅")
        XCTAssertFalse(direct.isEnabled)
        XCTAssertEqual(direct.availableUpdates, 2)
        XCTAssertNotNil(direct.lastCheckedAt)
        let child = try XCTUnwrap(restored.first { $0.address == secondAddress })
        XCTAssertEqual(child.members, ["丙": ""])
        XCTAssertEqual(child.customName, "分卷")
        XCTAssertEqual(child.availableUpdates, 1)
        XCTAssertEqual(child.lastCheckedAt, Date(timeIntervalSince1970: 12345))

        let revisionRows = try await target.database.query("SELECT source_id, revision FROM source_subscriptions;")
        let revisions = Dictionary(uniqueKeysWithValues: revisionRows.map {
            ($0.string("source_id"), $0.string("revision"))
        })
        for binding in directFile.bindings + childFile.bindings {
            XCTAssertEqual(revisions[binding.alias] ?? "", binding.revision)
        }
    }

    @MainActor
    func testOldPackageWithoutSubscriptionSectionRestoresAndKeepsLocalSubscriptions() async throws {
        let local = try fixture("legacy-local")
        try await seedSources([("本机", "local")], in: local)
        let localAddress = "https://local.example/feed.json"
        try await local.database.rebindSourceSubscription(nil, to: localAddress, members: ["本机": ""])

        let legacySource = try source("旧源", url: "https://old.example/book")
        let legacy = BackupPackage(
            version: BackupConstants.version,
            exportedAt: Date(),
            sources: [legacySource],
            readingProgress: [],
            searchHistory: [],
            settings: []
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(legacy)
        var legacyObject = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacyObject.removeValue(forKey: "subscriptions")
        legacyObject.removeValue(forKey: "retainedBookIDs")
        let legacyData = try JSONSerialization.data(withJSONObject: legacyObject)

        let decoded = try local.model.decodeValidatedICloudBackup(from: legacyData)
        XCTAssertNil(decoded.subscriptions)
        XCTAssertNil(decoded.retainedBookIDs)
        try await local.model.restoreICloudBackup(package: decoded)

        let sources = try await local.repository.fetchAllForBackup()
        XCTAssertTrue(sources.contains { $0.alias == "旧源" })
        XCTAssertTrue(sources.contains { $0.alias == "本机" })
        let feeds = try await local.database.sourceSubscriptions()
        XCTAssertEqual(feeds.count, 1)
        let restoredFeed = try XCTUnwrap(feeds.first)
        XCTAssertEqual(restoredFeed.address, localAddress)
        XCTAssertEqual(restoredFeed.members, ["本机": ""])
    }

    @MainActor
    func testConflictingLocalBindingIsSkippedWithWarningAndNoPartialFeed() async throws {
        let origin = try fixture("conflict-origin")
        try await seedSources([("甲", "a")], in: origin)
        let backupAddress = "https://backup.example/feed.json?token=private"
        try await origin.database.rebindSourceSubscription(nil, to: backupAddress, members: ["甲": ""])
        let package = try await exportedPackage(origin)

        let target = try fixture("conflict-target")
        try await seedSources([("甲", "a")], in: target)
        let localAddress = "https://local.example/feed.json"
        try await target.database.rebindSourceSubscription(nil, to: localAddress, members: ["甲": ""])
        let before = try await target.database.sourceSubscriptions()
        let beforeRevision = try await target.database.query(
            "SELECT revision FROM source_subscriptions WHERE source_id = '甲';"
        ).first?.string("revision")

        try await target.model.restoreICloudBackup(package: package)

        let after = try await target.database.sourceSubscriptions()
        XCTAssertEqual(after.count, 1)
        let afterFeed = try XCTUnwrap(after.first)
        let beforeFeed = try XCTUnwrap(before.first)
        XCTAssertEqual(afterFeed.address, localAddress)
        XCTAssertEqual(afterFeed.members, beforeFeed.members)
        let afterRevision = try await target.database.query(
            "SELECT revision FROM source_subscriptions WHERE source_id = '甲';"
        ).first?.string("revision")
        XCTAssertEqual(afterRevision, beforeRevision)
        let feeds = try await target.database.query("SELECT address FROM source_feeds;")
        XCTAssertEqual(feeds.map { $0.string("address") }, [localAddress])
        let files = try await target.database.query("SELECT address FROM source_feed_files;")
        XCTAssertEqual(files.map { $0.string("address") }, [localAddress])
        XCTAssertTrue(target.model.actionMessage?.contains("订阅") == true)
        XCTAssertTrue(target.model.actionMessage?.contains("跳过") == true)
        XCTAssertFalse(target.model.actionMessage?.contains("backup.example") == true)
    }

    @MainActor
    func testBindingFollowsRestoredSourceAlias() async throws {
        let origin = try fixture("alias-origin")
        try await seedSources([("远程", "same")], in: origin)
        let address = "https://updates.example/shared.json"
        try await origin.database.rebindSourceSubscription(nil, to: address, members: ["远程": ""])
        let package = try await exportedPackage(origin)

        let target = try fixture("alias-target")
        try await seedSources([("本机", "same")], in: target)
        try await target.model.restoreICloudBackup(package: package, strategy: .localWins)

        let feeds = try await target.database.sourceSubscriptions()
        XCTAssertEqual(feeds.count, 1)
        let restoredFeed = try XCTUnwrap(feeds.first)
        XCTAssertEqual(restoredFeed.members, ["本机": ""])
        XCTAssertEqual(restoredFeed.address, address)
    }

    @MainActor
    func testSameFeedMergeAddsMissingMemberWithoutDuplicatingFile() async throws {
        let origin = try fixture("merge-origin")
        try await seedSources([("甲", "a"), ("乙", "b")], in: origin)
        let address = "https://updates.example/shared.json"
        try await origin.database.rebindSourceSubscription(nil, to: address, members: ["甲": "", "乙": ""])
        let package = try await exportedPackage(origin)

        let target = try fixture("merge-target")
        try await seedSources([("甲", "a"), ("乙", "b")], in: target)
        try await target.database.rebindSourceSubscription(nil, to: address, members: ["甲": ""])
        try await target.model.restoreICloudBackup(package: package)

        let feeds = try await target.database.sourceSubscriptions()
        XCTAssertEqual(feeds.count, 1, "A merge must not create a second feed/file row")
        XCTAssertEqual(try XCTUnwrap(feeds.first).members, ["甲": "", "乙": ""])
        let fileRows = try await target.database.query("SELECT id FROM source_feed_files;")
        XCTAssertEqual(fileRows.count, 1)
    }
}

private struct SubscriptionOfflineRunner: SourceActionRunning {
    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        throw ReaderError.invalidRequestInfo
    }

    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?, extraFilters: [String: String], actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        throw ReaderError.invalidRequestInfo
    }

    func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) {
        throw ReaderError.invalidRequestInfo
    }

    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) {
        throw ReaderError.invalidRequestInfo
    }

    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) {
        throw ReaderError.invalidRequestInfo
    }
}
