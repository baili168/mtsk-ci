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
