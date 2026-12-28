import CloudKit
import Foundation
import XCTest
@testable import mtsk

final class CloudSyncMergePolicyTests: XCTestCase {
    func testShouldAcceptRemoteUsesStrictTimestampOrdering() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(CloudSyncMergePolicy.shouldAcceptRemote(localUpdatedAt: nil, remoteUpdatedAt: now))
        XCTAssertTrue(CloudSyncMergePolicy.shouldAcceptRemote(
            localUpdatedAt: now.addingTimeInterval(-1), remoteUpdatedAt: now))
        XCTAssertFalse(CloudSyncMergePolicy.shouldAcceptRemote(
            localUpdatedAt: now, remoteUpdatedAt: now))
        XCTAssertFalse(CloudSyncMergePolicy.shouldAcceptRemote(
            localUpdatedAt: now.addingTimeInterval(1), remoteUpdatedAt: now))
    }

    func testShouldPushLocalUsesStrictTimestampOrdering() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertTrue(CloudSyncMergePolicy.shouldPushLocal(localUpdatedAt: now, lastPushedUpdatedAt: nil))
        XCTAssertTrue(CloudSyncMergePolicy.shouldPushLocal(
            localUpdatedAt: now, lastPushedUpdatedAt: now.addingTimeInterval(-1)))
        XCTAssertFalse(CloudSyncMergePolicy.shouldPushLocal(
            localUpdatedAt: now, lastPushedUpdatedAt: now))
        XCTAssertFalse(CloudSyncMergePolicy.shouldPushLocal(
            localUpdatedAt: now, lastPushedUpdatedAt: now.addingTimeInterval(1)))
    }
}

final class CloudSyncRecordMapperTests: XCTestCase {
    private let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

    private func record(_ type: String, name: String) -> CKRecord {
        CKRecord(recordType: type, recordID: CKRecord.ID(recordName: name, zoneID: CloudSyncZone.zoneID))
    }

    func testProgressRecordRoundTripPreservesData() throws {
        let locator = ReaderLocator.legacy(
            bookID: "book-1", sourceID: "source-1", chapterID: "chapter-1",
            chapterURL: "https://example.com/chapter/1", chapterTitle: "第一章",
            chapterIndex: 2, offset: 12.5, updatedAt: baseDate
        )
        let entry = ReadingProgressEntry(
            bookID: "book-1", bookTitle: "测试书", author: "作者",
            coverURL: "https://example.com/cover.jpg", coverLocalPath: "/tmp/cover.jpg",
            chapterURL: "https://example.com/chapter/1", chapterTitle: "第一章", offset: 12.5,
            createdAt: baseDate.addingTimeInterval(-60), updatedAt: baseDate,
            locator: locator, isInBookshelf: true
        )

        let decoded = try XCTUnwrap(CloudSyncRecordMapper.progressEntry(from: CloudSyncRecordMapper.record(from: entry)))
        XCTAssertEqual(decoded.bookID, entry.bookID)
        XCTAssertEqual(decoded.bookTitle, entry.bookTitle)
        XCTAssertEqual(decoded.author, entry.author)
        XCTAssertEqual(decoded.coverURL, entry.coverURL)
        XCTAssertEqual(decoded.chapterURL, entry.chapterURL)
        XCTAssertEqual(decoded.chapterTitle, entry.chapterTitle)
        XCTAssertEqual(decoded.offset, entry.offset)
        XCTAssertEqual(decoded.createdAt, entry.createdAt)
        XCTAssertEqual(decoded.updatedAt, entry.updatedAt)
        XCTAssertEqual(decoded.isInBookshelf, entry.isInBookshelf)
        XCTAssertEqual(decoded.locator?.chapterID, "chapter-1")
        XCTAssertEqual(decoded.locator?.chapterIndex, 2)
    }

    func testAnnotationRecordRoundTripPreservesData() throws {
        let entry = BookAnnotationEntry(
            id: "annotation-1", bookID: "book-1", sourceID: "source-1",
            chapterID: "chapter-1", chapterURL: "https://example.com/chapter/1",
            chapterTitle: "第一章", chapterIndex: 3, utf16Location: 120, utf16Length: 8,
            quoteText: "被划线的文字", prefixContext: "前文", suffixContext: "后文",
            style: .highlight, color: .amber, noteText: "我的笔记",
            createdAt: baseDate.addingTimeInterval(-120), updatedAt: baseDate
        )

        let decoded = try XCTUnwrap(CloudSyncRecordMapper.annotationEntry(from: CloudSyncRecordMapper.record(from: entry)))
        XCTAssertEqual(decoded.id, entry.id)
        XCTAssertEqual(decoded.bookID, entry.bookID)
        XCTAssertEqual(decoded.chapterIndex, entry.chapterIndex)
        XCTAssertEqual(decoded.utf16Location, entry.utf16Location)
        XCTAssertEqual(decoded.utf16Length, entry.utf16Length)
        XCTAssertEqual(decoded.quoteText, entry.quoteText)
        XCTAssertEqual(decoded.style, .highlight)
        XCTAssertEqual(decoded.color, .amber)
        XCTAssertEqual(decoded.noteText, "我的笔记")
        XCTAssertEqual(decoded.updatedAt, entry.updatedAt)
    }

    func testMergingUsesLocalRecordOnlyWhenItIsStrictlyNewer() throws {
        let server = record(CloudSyncRecordType.readingProgress, name: "progress::book-1")
        server["bookID"] = "book-1"
        server["chapterTitle"] = "旧标题"
        server["updatedAt"] = baseDate

        let local = record(CloudSyncRecordType.readingProgress, name: "progress::book-1")
        local["bookID"] = "book-1"
        local["chapterTitle"] = "新标题"
        local["updatedAt"] = baseDate.addingTimeInterval(10)

        let merged = try XCTUnwrap(CloudSyncRecordMapper.merging(local, into: server))
        XCTAssertEqual(merged["chapterTitle"] as? String, "新标题")
    }

    func testMergingKeepsServerWhenTimestampsTie() throws {
        let server = record(CloudSyncRecordType.readingProgress, name: "progress::book-1")
        server["bookID"] = "book-1"
        server["chapterTitle"] = "服务端"
        server["updatedAt"] = baseDate

        let local = record(CloudSyncRecordType.readingProgress, name: "progress::book-1")
        local["bookID"] = "book-1"
        local["chapterTitle"] = "本机"
        local["updatedAt"] = baseDate

        XCTAssertNil(try CloudSyncRecordMapper.merging(local, into: server))
    }

    func testMergingKeepsServerWhenLocalIsOlder() throws {
        let server = record(CloudSyncRecordType.readingProgress, name: "progress::book-1")
        server["bookID"] = "book-1"
        server["chapterTitle"] = "服务端较新"
        server["updatedAt"] = baseDate.addingTimeInterval(10)

        let local = record(CloudSyncRecordType.readingProgress, name: "progress::book-1")
        local["bookID"] = "book-1"
        local["chapterTitle"] = "本机较旧"
        local["updatedAt"] = baseDate

        XCTAssertNil(try CloudSyncRecordMapper.merging(local, into: server))
    }

    func testMergingClearsRemovedOptionalNote() throws {
        let server = record(CloudSyncRecordType.bookAnnotation, name: "annotation::a-1")
        server["annotationID"] = "a-1"
        server["noteText"] = "旧笔记"
        server["updatedAt"] = baseDate

        let local = record(CloudSyncRecordType.bookAnnotation, name: "annotation::a-1")
        local["annotationID"] = "a-1"
        local["updatedAt"] = baseDate.addingTimeInterval(10)

        let merged = try XCTUnwrap(CloudSyncRecordMapper.merging(local, into: server))
        XCTAssertNil(merged["noteText"])
    }

    func testMergingRejectsMismatchedRecords() {
        let server = record(CloudSyncRecordType.readingProgress, name: "progress::book-1")
        let local = record(CloudSyncRecordType.bookAnnotation, name: "annotation::a-1")
        server["updatedAt"] = baseDate
        local["updatedAt"] = baseDate.addingTimeInterval(10)
        XCTAssertThrowsError(try CloudSyncRecordMapper.merging(local, into: server))
    }

    func testRecordIDsStayStableAndBoundedForLongUnicodeKeys() {
        let key = String(repeating: "书", count: 200)
        let recordID = CloudSyncRecordMapper.progressRecordID(bookID: key)
        XCTAssertTrue(recordID.recordName.hasPrefix("progress-sha256-"))
        XCTAssertLessThanOrEqual(recordID.recordName.utf8.count, 255)
        XCTAssertEqual(recordID.recordName, CloudSyncRecordMapper.progressRecordID(bookID: key).recordName)
        XCTAssertEqual(CloudSyncRecordMapper.progressRecordID(bookID: "book-1").recordName, "progress::book-1")
    }

    func testMalformedProgressRecordIsRejected() {
        let malformed = record(CloudSyncRecordType.readingProgress, name: "progress::broken")
        malformed["bookID"] = "broken"
        XCTAssertNil(CloudSyncRecordMapper.progressEntry(from: malformed))
    }
}

@MainActor
final class CloudReadingDeletionOutboxTests: XCTestCase {
    @MainActor private final class CompletionResults { var values: [Bool] = [] }

    func testBackgroundExpirationCompletesTaskOnceEvenWhenWorkReturnsLater() {
        let results = CompletionResults()
        let completion = BackgroundTaskCompletionLatch { results.values.append($0) }
        completion.finish(false) // system expiration
        completion.finish(true)  // cooperative work returns after expiration
        completion.finish(false) // duplicate terminal callback
        XCTAssertEqual(results.values, [false])
        let successful = CompletionResults()
        let finished = BackgroundTaskCompletionLatch { successful.values.append($0) }
        finished.finish(true) // normal completion wins first
        finished.finish(false) // a stale expiration callback cannot reverse it
        XCTAssertEqual(successful.values, [true])
    }

    private func fixture() throws -> (Database, SQLiteProgressRepository, SQLiteBookAnnotationRepository, SQLiteReadingSyncStore) {
        let name = "cloud-delete-\(UUID().uuidString).sqlite"
        let database = Database(filename: name)
        addTeardownBlock {
            guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: root.appendingPathComponent("mtsk", isDirectory: true).appendingPathComponent(name + suffix))
            }
        }
        return (database, SQLiteProgressRepository(database: database),
                SQLiteBookAnnotationRepository(database: database), SQLiteReadingSyncStore(database: database))
    }

    private func entry(_ id: String, updatedAt: Date) -> ReadingProgressEntry {
        ReadingProgressEntry(bookID: id, bookTitle: "云同步", author: "", coverURL: "", coverLocalPath: "",
            chapterURL: "chapter", chapterTitle: "第一章", offset: 3, createdAt: .distantPast,
            updatedAt: updatedAt, isInBookshelf: true)
    }

    private func annotation(_ id: String, bookID: String, updatedAt: Date) -> BookAnnotationEntry {
        BookAnnotationEntry(id: id, bookID: bookID, sourceID: "source", chapterID: "chapter",
            chapterURL: "chapter", chapterTitle: "第一章", chapterIndex: 0, utf16Location: 0,
            utf16Length: 1, quoteText: "句", prefixContext: "", suffixContext: "", style: .highlight,
            color: .amber, noteText: nil, createdAt: .distantPast, updatedAt: updatedAt)
    }

    func testLocalDeletionOfProgressAndNotesQueuesExactCloudRecordsUntilAcknowledged() async throws {
        let (database, progress, annotations, store) = try fixture()
        try await store.prepare()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let row = entry(String(repeating: "书", count: 200), updatedAt: now)
        try await progress.save(row)
        let note = annotation(String(repeating: "笔", count: 200), bookID: row.bookID, updatedAt: now)
        try await annotations.save(note)
        let progressRecord = CloudSyncRecordMapper.record(from: row)
        let noteRecord = CloudSyncRecordMapper.record(from: note)
        XCTAssertTrue(progressRecord.recordID.recordName.hasPrefix("progress-sha256-"))
        XCTAssertTrue(noteRecord.recordID.recordName.hasPrefix("annotation-sha256-"))
        let account = "account-A"
        try await store.acknowledge(progressRecord, account: account, applyingRemote: false)
        try await store.acknowledge(noteRecord, account: account, applyingRemote: false)

        try await progress.remove(bookID: row.bookID)
        try await annotations.remove(id: note.id)
        let pending = try await store.pendingDeletions(account: account)
        XCTAssertEqual(Set(pending), Set([progressRecord.recordID, noteRecord.recordID]))
        let otherAccount = try await store.pendingDeletions(account: "account-B")
        XCTAssertTrue(otherAccount.isEmpty)
        for recordID in pending { try await store.acknowledgeLocalDeletion(recordID, account: account) }
        for recordID in pending { try await store.acknowledgeLocalDeletion(recordID, account: account) }
        let remaining = try await store.pendingDeletions(account: account)
        XCTAssertTrue(remaining.isEmpty)
    }

    func testDeleteWhileInitialUploadIsInFlightQueuesDeletionAfterLateUploadAck() async throws {
        let (_, progress, _, store) = try fixture()
        try await store.prepare()
        let account = "account-A"
        let row = entry("book::race", updatedAt: Date(timeIntervalSince1970: 30))
        try await progress.save(row)
        let snapshot = CloudSyncRecordMapper.record(from: row)
        // The network request has already captured snapshot, but the user deletes locally first.
        try await progress.remove(bookID: row.bookID)
        try await store.acknowledge(snapshot, account: account, applyingRemote: false)
        let outbox = try await store.pendingDeletions(account: account)
        XCTAssertEqual(outbox, [snapshot.recordID])
    }

    func testLocalDeleteWinsOverModificationFetchedBeforeItsZoneTokenAdvance() async throws {
        let (_, progress, _, store) = try fixture()
        try await store.prepare()
        let account = "account-A"
        let row = entry("book::zone-race", updatedAt: Date(timeIntervalSince1970: 40))
        try await progress.save(row)
        let snapshot = CloudSyncRecordMapper.record(from: row)
        try await store.acknowledge(snapshot, account: account, applyingRemote: false)
        try await progress.remove(bookID: row.bookID)
        // CloudKit returns this modification from the same page as the delete
        // race; the durable local deletion is still the newer user intent.
        try await store.acknowledge(snapshot, account: account, applyingRemote: true)
        let local = try await progress.fetch(bookID: row.bookID)
        let deletions = try await store.pendingDeletions(account: account)
        XCTAssertNil(local)
        XCTAssertEqual(deletions, [snapshot.recordID])
    }

    func testRemoteDeletionRemovesOnlyAcknowledgedVersionAndRequeuesNewerLocalEdit() async throws {
        let (_, progress, _, store) = try fixture()
        try await store.prepare()
        let account = "account-A"
        let id = "book::remote"
        let old = entry(id, updatedAt: Date(timeIntervalSince1970: 10))
        try await progress.save(old)
        let record = CloudSyncRecordMapper.record(from: old)
        try await store.acknowledge(record, account: account, applyingRemote: false)
        try await store.acknowledgeRemoteDeletion(record.recordID, account: account)
        let removed = try await progress.fetch(bookID: id)
        XCTAssertNil(removed)
        let emptyPending = try await store.pending(account: account)
        XCTAssertTrue(emptyPending.isEmpty)

        let newer = entry(id, updatedAt: Date(timeIntervalSince1970: 11))
        try await progress.save(newer)
        try await store.acknowledge(record, account: account, applyingRemote: false)
        let latest = entry(id, updatedAt: Date(timeIntervalSince1970: 12))
        try await progress.save(latest)
        try await store.acknowledgeRemoteDeletion(record.recordID, account: account)
        let kept = try await progress.fetch(bookID: id)
        XCTAssertEqual(kept?.updatedAt, Date(timeIntervalSince1970: 12))
        let pending = try await store.pending(account: account)
        XCTAssertEqual(pending.map(\.recordID), [record.recordID])
    }

    func testRemoteDeletionIsSuppressedOnlyForItsCloudAccount() async throws {
        let (_, progress, _, store) = try fixture()
        try await store.prepare(account: "account-A")
        try await store.prepare(account: "account-B")
        let row = entry("shared-local-row", updatedAt: Date(timeIntervalSince1970: 15))
        let record = CloudSyncRecordMapper.record(from: row)
        try await progress.save(row)
        try await store.acknowledge(record, account: "account-A", applyingRemote: false)
        try await store.acknowledge(record, account: "account-B", applyingRemote: false)

        try await store.acknowledgeRemoteDeletion(record.recordID, account: "account-A")

        let restored = try await progress.fetch(bookID: row.bookID)
        let accountADeletions = try await store.pendingDeletions(account: "account-A")
        let accountBDeletions = try await store.pendingDeletions(account: "account-B")
        XCTAssertNil(restored)
        XCTAssertTrue(accountADeletions.isEmpty,
                      "The deletion just received from A must not echo back to A")
        XCTAssertEqual(accountBDeletions, [record.recordID],
                       "The local delete must still propagate into the other configured account")
    }

    func testAccountScopedMappingPreparationMigratesLegacySyncState() async throws {
        let (database, progress, _, store) = try fixture()
        let row = entry("already-synced-before-upgrade", updatedAt: Date(timeIntervalSince1970: 18))
        try await progress.save(row)
        try await database.execute("""
            CREATE TABLE cloud_reading_versions (
                account TEXT NOT NULL, kind TEXT NOT NULL, item_id TEXT NOT NULL, updated_at REAL NOT NULL,
                PRIMARY KEY(account, kind, item_id)
            );
            """)
        try await database.execute("""
            CREATE TABLE cloud_reading_sync_state (
                id INTEGER PRIMARY KEY CHECK(id = 1), suppress_deletions INTEGER NOT NULL DEFAULT 0,
                record_mapping_version INTEGER NOT NULL DEFAULT 1
            );
            """)
        try await database.execute("INSERT INTO cloud_reading_sync_state(id, suppress_deletions, record_mapping_version) VALUES (1, 0, 1);")
        try await database.execute("INSERT INTO cloud_reading_versions VALUES (?, ?, ?, ?);",
            bindings: [.text("account-A"), .text(CloudSyncRecordType.readingProgress), .text(row.bookID),
                       .double(row.updatedAt.timeIntervalSince1970)])

        try await store.prepare(account: "account-B")
        try await store.prepare(account: "account-A")
        try await progress.remove(bookID: row.bookID)

        let outbox = try await store.pendingDeletions(account: "account-A")
        XCTAssertEqual(outbox,
                       [CloudSyncRecordMapper.progressRecordID(bookID: row.bookID)])
        let columns = try await database.query("PRAGMA table_info(cloud_reading_sync_state);")
        XCTAssertTrue(columns.contains { $0.string("name") == "account" })
        XCTAssertFalse(columns.contains { $0.string("name") == "id" })
    }

    func testRemoteApplyingAndZoneResetDoNotEchoOldDeletionOutbox() async throws {
        let (_, progress, _, store) = try fixture()
        try await store.prepare()
        let account = "account-A"
        let row = entry("hashed::书", updatedAt: Date(timeIntervalSince1970: 20))
        try await progress.save(row)
        let record = CloudSyncRecordMapper.record(from: row)
        try await store.acknowledge(record, account: account, applyingRemote: false)
        try await store.acknowledgeRemoteDeletion(record.recordID, account: account)
        try await store.acknowledge(record, account: account, applyingRemote: true)
        let restored = try await progress.fetch(bookID: row.bookID)
        XCTAssertNotNil(restored)
        let deletions = try await store.pendingDeletions(account: account)
        XCTAssertTrue(deletions.isEmpty)
        try await store.resetVersions(account: account)
        let pending = try await store.pending(account: account)
        XCTAssertFalse(pending.isEmpty)
    }

    func testPrepareBackfillsRecordIdentityForExistingCloudVersionRows() async throws {
        let (database, progress, _, store) = try fixture()
        let key = String(repeating: "旧", count: 180)
        let item = entry(key, updatedAt: Date(timeIntervalSince1970: 50))
        try await progress.save(item)
        try await database.execute("""
            CREATE TABLE cloud_reading_versions (
                account TEXT NOT NULL, kind TEXT NOT NULL, item_id TEXT NOT NULL, updated_at REAL NOT NULL,
                PRIMARY KEY(account, kind, item_id)
            );
            """)
        try await database.execute("INSERT INTO cloud_reading_versions VALUES (?, ?, ?, ?);",
                                   bindings: [.text("old-account"), .text(CloudSyncRecordType.readingProgress),
                                              .text(key), .double(item.updatedAt.timeIntervalSince1970)])
        try await store.prepare()
        try await progress.remove(bookID: key)
        let pending = try await store.pendingDeletions(account: "old-account")
        XCTAssertEqual(pending, [CloudSyncRecordMapper.progressRecordID(bookID: key)])
    }

    func testFirstAtomicPreparationQueuesAlreadyMissingPreviouslySyncedRows() async throws {
        let (database, _, _, store) = try fixture()
        let key = String(repeating: "旧", count: 180)
        let recordID = CloudSyncRecordMapper.annotationRecordID(id: key)
        try await database.execute("""
            CREATE TABLE cloud_reading_versions (
                account TEXT NOT NULL, kind TEXT NOT NULL, item_id TEXT NOT NULL, updated_at REAL NOT NULL,
                PRIMARY KEY(account, kind, item_id)
            );
            """)
        try await database.execute("INSERT INTO cloud_reading_versions VALUES (?, ?, ?, ?);",
                                   bindings: [.text("old-account"), .text(CloudSyncRecordType.bookAnnotation),
                                              .text(key), .double(70)])
        try await store.prepare()
        let outbox = try await store.pendingDeletions(account: "old-account")
        XCTAssertEqual(outbox, [recordID], "Backfill must detect rows deleted before the trigger was installed")
    }

    func testFirstSyncMapsExistingLongLocalRowsBeforeDeleteOnlyRemoteChanges() async throws {
        let (_, progress, _, store) = try fixture()
        let account = "fresh-account"
        let key = String(repeating: "初", count: 180)
        try await progress.save(entry(key, updatedAt: Date(timeIntervalSince1970: 80)))
        // This client has never uploaded or acknowledged this record.
        try await store.prepare(account: account)
        try await progress.remove(bookID: key)
        let outbox = try await store.pendingDeletions(account: account)
        XCTAssertEqual(outbox, [CloudSyncRecordMapper.progressRecordID(bookID: key)])
    }
}

final class WebDAVAutoSyncPolicyTests: XCTestCase {
    func testAutoSyncIntervalKeyIsStableScopedAndContainsNoAccountIdentity() {
        let first = WebDAVCredentialStore.autoSyncTimestampKey(endpoint: "https://dav.example/cloud", username: "first")
        let same = WebDAVCredentialStore.autoSyncTimestampKey(endpoint: "https://dav.example/cloud", username: "first")
        let otherUser = WebDAVCredentialStore.autoSyncTimestampKey(endpoint: "https://dav.example/cloud", username: "second")
        let otherEndpoint = WebDAVCredentialStore.autoSyncTimestampKey(endpoint: "https://other.example/cloud", username: "first")
        XCTAssertEqual(first, same)
        XCTAssertFalse(first.contains("first"))
        XCTAssertNotEqual(first, otherUser)
        XCTAssertNotEqual(first, otherEndpoint)
    }

    func testCredentialScopeCannotCollideAcrossEndpointAndUsernameBoundaries() {
        let splitLeft = WebDAVCredentialStore.autoSyncTimestampKey(endpoint: "https://dav.example", username: "user\u{1f}privileged")
        let splitRight = WebDAVCredentialStore.autoSyncTimestampKey(endpoint: "https://dav.example\u{1f}user", username: "privileged")
        XCTAssertNotEqual(splitLeft, splitRight,
                          "Delimiter text inside endpoints/usernames must not alias another account retry timestamp")
    }

    func testUnscopedLegacyCredentialIsNeverInheritedByNamedWebDAVAccount() {
        XCTAssertTrue(WebDAVCredentialStore.mayReadUnscopedLegacyPassword(username: ""))
        XCTAssertTrue(WebDAVCredentialStore.mayReadUnscopedLegacyPassword(username: " \n "))
        XCTAssertFalse(WebDAVCredentialStore.mayReadUnscopedLegacyPassword(username: "alice"))
    }

    func testSkippedBackupAndTransientContentionHaveDifferentRetrySemantics() {
        XCTAssertFalse(BackgroundBackupTaskPolicy.shouldRetryICloud(automaticEnabled: false, busy: true))
        XCTAssertTrue(BackgroundBackupTaskPolicy.shouldRetryICloud(automaticEnabled: true, busy: true))
        XCTAssertFalse(BackgroundBackupTaskPolicy.shouldRetryICloud(automaticEnabled: true, busy: false))
        XCTAssertFalse(BackgroundBackupTaskPolicy.shouldRetryWebDAV(automaticEnabled: false,
                                                                     configurationIsUsable: false, busy: true))
        XCTAssertTrue(BackgroundBackupTaskPolicy.shouldRetryWebDAV(automaticEnabled: true,
                                                                    configurationIsUsable: false, busy: false))
        XCTAssertTrue(BackgroundBackupTaskPolicy.shouldRetryWebDAV(automaticEnabled: true,
                                                                    configurationIsUsable: true, busy: true))
        XCTAssertFalse(BackgroundBackupTaskPolicy.shouldRetryWebDAV(automaticEnabled: true,
                                                                     configurationIsUsable: true, busy: false))
    }

    func testUnspecifiedOrInvalidIntervalUsesTheShownTwentyFourHourDefault() {
        let suite = "webdav-policy-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(WebDAVAutoSyncPolicy.intervalHours(from: defaults), 24)
        defaults.set(0, forKey: WebDAVAutoSyncPolicy.intervalKey)
        XCTAssertEqual(WebDAVAutoSyncPolicy.intervalHours(from: defaults), 24)
        defaults.set(Int.max, forKey: WebDAVAutoSyncPolicy.intervalKey)
        XCTAssertEqual(WebDAVAutoSyncPolicy.intervalHours(from: defaults), 168)
        XCTAssertEqual(WebDAVAutoSyncPolicy.normalizedIntervalHours(nil), 24)
        XCTAssertEqual(WebDAVAutoSyncPolicy.normalizedIntervalHours(0), 24)
        XCTAssertEqual(WebDAVAutoSyncPolicy.normalizedIntervalHours(-4), 24)
    }

    func testRestoredOutOfRangeIntervalsAreBoundedWithoutIntegerOverflow() {
        XCTAssertEqual(WebDAVAutoSyncPolicy.normalizedIntervalHours(1), 1)
        XCTAssertEqual(WebDAVAutoSyncPolicy.normalizedIntervalHours(24), 24)
        XCTAssertEqual(WebDAVAutoSyncPolicy.normalizedIntervalHours(168), 168)
        XCTAssertEqual(WebDAVAutoSyncPolicy.normalizedIntervalHours(Int.max), 168)
    }
}

@MainActor
final class BackupOperationCoordinatorTests: XCTestCase {
    func testIndependentViewModelsAndControllersCannotRunConcurrentBackups() throws {
        let names = ["backup-operation-\(UUID().uuidString).sqlite", "backup-operation-other-\(UUID().uuidString).sqlite"]
        addTeardownBlock {
            guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
            for name in names {
                for suffix in ["", "-wal", "-shm"] {
                    try? FileManager.default.removeItem(at: root.appendingPathComponent("mtsk", isDirectory: true).appendingPathComponent(name + suffix))
                }
            }
        }
        let database = Database(filename: names[0])
        let sources = SQLiteSourceRepository(database: database)
        let scheduledViewModelSources = SQLiteSourceRepository(database: database)
        let isolatedSources = SQLiteSourceRepository(database: Database(filename: names[1]))
        let firstViewModel = BackupOperationCoordinator.shared(for: sources)
        let scheduledViewModel = BackupOperationCoordinator.shared(for: scheduledViewModelSources)
        let isolatedViewModel = BackupOperationCoordinator.shared(for: isolatedSources)
        XCTAssertTrue(isolatedViewModel.canAcquire, "Separate backup databases use independent leases")
        let first = try XCTUnwrap(firstViewModel.acquire())
        XCTAssertTrue(firstViewModel.owns(first))
        XCTAssertNil(scheduledViewModel.acquire(), "A scheduler-created ViewModel shares the foreground backup lease")
        firstViewModel.release(first)
        XCTAssertFalse(firstViewModel.owns(first))
        let second = try XCTUnwrap(scheduledViewModel.acquire())
        XCTAssertTrue(scheduledViewModel.owns(second))
        firstViewModel.release(first) // stale defer cannot unlock the second operation
        XCTAssertFalse(firstViewModel.canAcquire)
        XCTAssertFalse(scheduledViewModel.owns(first))
        scheduledViewModel.release(second)
        XCTAssertTrue(firstViewModel.canAcquire)
    }
}
