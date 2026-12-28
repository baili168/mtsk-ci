//
//  CloudSyncRecordMapper.swift
//  mtsk
//
//  CloudKit 多端同步 PR7：阅读进度 / 划线笔记 与 CKRecord 之间的双向映射。
//  CKRecord/CKRecordZone.ID 在本地构造不触发任何网络请求，所以这里的编解码可以
//  完全离线单测——只有真正的 save/fetch（在 CloudKitReadingSyncEngine 里）才会联网。
//
//  Record payload mapping remains pure/offline. Deletion identity and retry
//  state live in SQLiteReadingSyncStore so large hashed CloudKit record names
//  can be reversed safely without encoding a second set of payload fields.
//

import CloudKit
import CryptoKit
import Foundation

enum CloudSyncRecordType {
    static let readingProgress = "ReadingProgress"
    static let bookAnnotation = "BookAnnotation"
}

enum CloudSyncZone {
    static let zoneName = "ReadingSync"
    static var zoneID: CKRecordZone.ID {
        CKRecordZone.ID(zoneName: zoneName, ownerName: CKCurrentUserDefaultName)
    }
}

enum CloudSyncRecordMapper {
    private static func recordID(kind: String, key: String) -> CKRecord.ID {
        let legacy = "\(kind)::\(key)"
        if legacy.utf8.count <= 255, legacy.utf8.allSatisfy({ (32...126).contains($0) }) {
            return CKRecord.ID(recordName: legacy, zoneID: CloudSyncZone.zoneID)
        }
        let digest = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        return CKRecord.ID(recordName: "\(kind)-sha256-\(digest)", zoneID: CloudSyncZone.zoneID)
    }

    /// Keep the server change tag and any fields added by a newer app version.
    static func merging(_ local: CKRecord, into server: CKRecord) throws -> CKRecord? {
        guard local.recordID == server.recordID, local.recordType == server.recordType,
              let localDate = local["updatedAt"] as? Date, let serverDate = server["updatedAt"] as? Date else {
            throw ReaderError.storageFailure(String(localized: "云端阅读记录格式不完整。"))
        }
        guard CloudSyncMergePolicy.shouldPushLocal(localUpdatedAt: localDate, lastPushedUpdatedAt: serverDate) else {
            return nil
        }
        for key in local.allKeys() { server[key] = local[key] }
        let optionalKey = local.recordType == CloudSyncRecordType.readingProgress ? "locatorJSON" : "noteText"
        if local[optionalKey] == nil { server[optionalKey] = nil }
        return server
    }

    // MARK: - Reading Progress

    static func progressRecordID(bookID: String) -> CKRecord.ID {
        recordID(kind: "progress", key: bookID)
    }

    static func record(from entry: ReadingProgressEntry) -> CKRecord {
        let record = CKRecord(recordType: CloudSyncRecordType.readingProgress, recordID: progressRecordID(bookID: entry.bookID))
        record["bookID"] = entry.bookID
        record["bookTitle"] = entry.bookTitle
        record["author"] = entry.author
        record["coverURL"] = entry.coverURL
        record["chapterURL"] = entry.chapterURL
        record["chapterTitle"] = entry.chapterTitle
        record["offset"] = entry.offset
        record["createdAt"] = entry.createdAt
        record["updatedAt"] = entry.updatedAt
        record["isInBookshelf"] = entry.isInBookshelf ? 1 : 0
        if let locator = entry.locator, let data = try? JSONEncoder().encode(locator),
           let json = String(data: data, encoding: .utf8) {
            record["locatorJSON"] = json
        }
        return record
    }

    static func progressEntry(from record: CKRecord) -> ReadingProgressEntry? {
        guard record.recordType == CloudSyncRecordType.readingProgress,
              let bookID = record["bookID"] as? String,
              let bookTitle = record["bookTitle"] as? String,
              let author = record["author"] as? String,
              let coverURL = record["coverURL"] as? String,
              let chapterURL = record["chapterURL"] as? String,
              let chapterTitle = record["chapterTitle"] as? String,
              let offset = record["offset"] as? Double,
              offset.isFinite, offset >= Double(Int.min), offset < Double(Int.max),
              let createdAt = record["createdAt"] as? Date,
              let updatedAt = record["updatedAt"] as? Date
        else { return nil }
        let isInBookshelf = (record["isInBookshelf"] as? Int ?? 0) != 0
        var locator: ReaderLocator?
        if let json = record["locatorJSON"] as? String, let data = json.data(using: .utf8) {
            locator = try? JSONDecoder().decode(ReaderLocator.self, from: data)
        }
        return ReadingProgressEntry(
            bookID: bookID, bookTitle: bookTitle, author: author, coverURL: coverURL, coverLocalPath: "",
            chapterURL: chapterURL, chapterTitle: chapterTitle, offset: offset,
            createdAt: createdAt, updatedAt: updatedAt, locator: locator, isInBookshelf: isInBookshelf
        )
    }

    // MARK: - Book Annotations

    static func annotationRecordID(id: String) -> CKRecord.ID {
        recordID(kind: "annotation", key: id)
    }

    static func record(from entry: BookAnnotationEntry) -> CKRecord {
        let record = CKRecord(recordType: CloudSyncRecordType.bookAnnotation, recordID: annotationRecordID(id: entry.id))
        record["annotationID"] = entry.id
        record["bookID"] = entry.bookID
        record["sourceID"] = entry.sourceID
        record["chapterID"] = entry.chapterID
        record["chapterURL"] = entry.chapterURL
        record["chapterTitle"] = entry.chapterTitle
        record["chapterIndex"] = entry.chapterIndex
        record["utf16Location"] = entry.utf16Location
        record["utf16Length"] = entry.utf16Length
        record["quoteText"] = entry.quoteText
        record["prefixContext"] = entry.prefixContext
        record["suffixContext"] = entry.suffixContext
        record["style"] = entry.style.rawValue
        record["color"] = entry.color.rawValue
        if let note = entry.noteText { record["noteText"] = note }
        record["createdAt"] = entry.createdAt
        record["updatedAt"] = entry.updatedAt
        return record
    }

    static func annotationEntry(from record: CKRecord) -> BookAnnotationEntry? {
        guard record.recordType == CloudSyncRecordType.bookAnnotation,
              let id = record["annotationID"] as? String,
              let bookID = record["bookID"] as? String,
              let sourceID = record["sourceID"] as? String,
              let chapterID = record["chapterID"] as? String,
              let chapterURL = record["chapterURL"] as? String,
              let chapterTitle = record["chapterTitle"] as? String,
              let chapterIndex = record["chapterIndex"] as? Int,
              let utf16Location = record["utf16Location"] as? Int,
              let utf16Length = record["utf16Length"] as? Int,
              let quoteText = record["quoteText"] as? String,
              let prefixContext = record["prefixContext"] as? String,
              let suffixContext = record["suffixContext"] as? String,
              let styleRaw = record["style"] as? String,
              let style = BookHighlightStyle(rawValue: styleRaw),
              let colorRaw = record["color"] as? String,
              let color = BookHighlightColor(rawValue: colorRaw),
              let createdAt = record["createdAt"] as? Date,
              let updatedAt = record["updatedAt"] as? Date
        else { return nil }
        let noteText = record["noteText"] as? String
        return BookAnnotationEntry(
            id: id, bookID: bookID, sourceID: sourceID, chapterID: chapterID, chapterURL: chapterURL,
            chapterTitle: chapterTitle, chapterIndex: chapterIndex,
            utf16Location: utf16Location, utf16Length: utf16Length,
            quoteText: quoteText, prefixContext: prefixContext, suffixContext: suffixContext,
            style: style, color: color, noteText: noteText, createdAt: createdAt, updatedAt: updatedAt
        )
    }
}
