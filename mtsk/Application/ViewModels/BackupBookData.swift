//
//  BackupBookData.swift
//  mtsk
//
//  备份里跟着书走的资料：漫画/听书位置、书签、划线与笔记、书架扩展资料（自定义简介/分组/标签…）。
//  以前的备份只有通用阅读进度，新装恢复后漫画从第一页开始、书签和分组全丢。
//  旧备份没有这一节，按空处理；旧版 App 读新备份会忽略这个键。
//

import Foundation

struct BackupBookData: Codable, Equatable, Sendable {
    var comicProgress: [ComicReaderLocator] = []
    var readAloudProgress: [ReadAloudProgressEntry] = []
    var bookmarks: [BookmarkEntry] = []
    var bookExtras: [BookExtraEntry] = []
    var annotations: [BookAnnotationEntry] = []

    var isEmpty: Bool {
        comicProgress.isEmpty && readAloudProgress.isEmpty && bookmarks.isEmpty && bookExtras.isEmpty && annotations.isEmpty
    }

    private enum CodingKeys: String, CodingKey {
        case comicProgress, readAloudProgress, bookmarks, bookExtras, annotations
    }

    init(
        comicProgress: [ComicReaderLocator] = [],
        readAloudProgress: [ReadAloudProgressEntry] = [],
        bookmarks: [BookmarkEntry] = [],
        bookExtras: [BookExtraEntry] = [],
        annotations: [BookAnnotationEntry] = []
    ) {
        self.comicProgress = comicProgress
        self.readAloudProgress = readAloudProgress
        self.bookmarks = bookmarks
        self.bookExtras = bookExtras
        self.annotations = annotations
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        comicProgress = try container.decodeIfPresent([ComicReaderLocator].self, forKey: .comicProgress) ?? []
        readAloudProgress = try container.decodeIfPresent([ReadAloudProgressEntry].self, forKey: .readAloudProgress) ?? []
        bookmarks = try container.decodeIfPresent([BookmarkEntry].self, forKey: .bookmarks) ?? []
        bookExtras = try container.decodeIfPresent([BookExtraEntry].self, forKey: .bookExtras) ?? []
        annotations = try container.decodeIfPresent([BookAnnotationEntry].self, forKey: .annotations) ?? []
    }

    static let maxRecordCount = 100_000
    static let maxTextBytes = 8 * 1_024
    static let maxLongTextBytes = 256 * 1_024

    /// 备份文件不可信：数量、字符串长度、数值都要在落库前查一遍；
    /// 只留下属于本包里那些书的记录，不让一份书架备份顺带改写别的书。
    func validated(bookIDs: Set<String>) throws -> BackupBookData {
        guard comicProgress.count <= Self.maxRecordCount,
              readAloudProgress.count <= Self.maxRecordCount,
              bookmarks.count <= Self.maxRecordCount,
              bookExtras.count <= Self.maxRecordCount,
              annotations.count <= Self.maxRecordCount else {
            throw ReaderError.storageFailure("备份包含过多书籍资料。")
        }
        func short(_ text: String) -> Bool { text.utf8.count <= Self.maxTextBytes }
        func long(_ text: String?) -> Bool { (text?.utf8.count ?? 0) <= Self.maxLongTextBytes }
        func validDate(_ date: Date) -> Bool { date.timeIntervalSinceReferenceDate.isFinite }

        for locator in comicProgress {
            guard short(locator.bookID), short(locator.sourceID), short(locator.chapterID), long(locator.chapterURL),
                  short(locator.chapterTitle), short(locator.mode),
                  locator.chapterIndex >= 0, locator.pageIndex >= 0, locator.pageCount >= 0,
                  locator.progressInPage.isFinite, validDate(locator.updatedAt) else {
                throw ReaderError.storageFailure("备份包含无效的漫画进度。")
            }
        }
        for progress in readAloudProgress {
            let cueTextIsValid = long(progress.cueID) && long(progress.anchorText) && long(progress.anchorPrefix)
            guard short(progress.bookID), short(progress.sourceID), short(progress.chapterID), long(progress.chapterURL),
                  short(progress.chapterTitle), progress.chapterIndex >= 0, progress.textOffset >= 0,
                  progress.chapterLength.map({ $0 > 0 }) ?? true,
                  cueTextIsValid, validDate(progress.updatedAt) else {
                throw ReaderError.storageFailure("备份包含无效的听书进度。")
            }
        }
        for bookmark in bookmarks {
            guard long(bookmark.id), short(bookmark.bookID), short(bookmark.bookTitle),
                  long(bookmark.chapterURL), short(bookmark.chapterTitle),
                  bookmark.chapterIndex >= 0, bookmark.pageIndex >= 0,
                  (bookmark.textOffset ?? 0) >= 0,
                  (bookmark.progress ?? 0).isFinite,
                  long(bookmark.quoteText), short(bookmark.prefixContext), short(bookmark.suffixContext),
                  long(bookmark.noteText), validDate(bookmark.createdAt), validDate(bookmark.updatedAt) else {
                throw ReaderError.storageFailure("备份包含无效的书签。")
            }
        }
        for extra in bookExtras {
            guard short(extra.bookID), long(extra.customCover), long(extra.customIntro), long(extra.groupID),
                  long(extra.customTag), long(extra.extraJSON), extra.totalChapterNum >= 0, validDate(extra.lastCheckTime) else {
                throw ReaderError.storageFailure("备份包含无效的书籍资料。")
            }
        }
        for annotation in annotations {
            guard short(annotation.id), short(annotation.bookID), short(annotation.sourceID),
                  short(annotation.chapterID), long(annotation.chapterURL), short(annotation.chapterTitle),
                  annotation.chapterIndex >= 0, annotation.utf16Location >= 0, annotation.utf16Length >= 0,
                  long(annotation.quoteText), short(annotation.prefixContext), short(annotation.suffixContext),
                  long(annotation.noteText), validDate(annotation.createdAt), validDate(annotation.updatedAt) else {
                throw ReaderError.storageFailure("备份包含无效的划线或笔记。")
            }
        }
        return BackupBookData(
            comicProgress: comicProgress.filter { bookIDs.contains($0.bookID) },
            readAloudProgress: readAloudProgress.filter { bookIDs.contains($0.bookID) },
            bookmarks: bookmarks.filter { bookIDs.contains($0.bookID) },
            bookExtras: bookExtras.filter { bookIDs.contains($0.bookID) },
            annotations: annotations.filter { bookIDs.contains($0.bookID) }
        )
    }
}

/// 读写备份书籍资料的仓库组合；`MeViewModel` 没注入时（测试里）备份照旧只含进度。
struct BackupBookDataStore: Sendable {
    let comicProgress: any ComicReadingProgressRepositoryProtocol
    var readAloudProgress: (any ReadAloudProgressRepositoryProtocol)? = nil
    let bookmarks: any BookmarkRepositoryProtocol
    let bookExtras: any BookExtraRepositoryProtocol
    var annotations: (any BookAnnotationRepositoryProtocol)? = nil

    func export(bookIDs: [String]) async throws -> BackupBookData {
        let wanted = Set(bookIDs)
        var data = BackupBookData()
        for bookID in bookIDs {
            if let locator = try await comicProgress.fetch(bookID: bookID) { data.comicProgress.append(locator) }
            if let listening = try await readAloudProgress?.fetch(bookID: bookID) {
                data.readAloudProgress.append(listening)
            }
            data.bookmarks += try await bookmarks.fetch(bookID: bookID)
            if let annotations {
                data.annotations += try await annotations.fetch(bookID: bookID)
            }
        }
        // 自定义封面若是本机文件路径，换台设备就失效，只保留网络地址。
        data.bookExtras = try await bookExtras.fetchAll().filter { wanted.contains($0.bookID) }.map { extra in
            var copy = extra
            if let cover = copy.customCover?.lowercased(), !(cover.hasPrefix("http://") || cover.hasPrefix("https://")) {
                copy.customCover = nil
            }
            return copy
        }
        return data
    }

    /// A full backup also retains bookmarks, notes and detached book metadata
    /// whose reading-history footprint was intentionally cleared by the user.
    func exportAllRetainedData(excludingBookIDs: Set<String> = [],
                               limit: Int = BackupBookData.maxRecordCount + 1) async throws -> BackupBookData {
        let extras = try await bookExtras.fetchAll(limit: limit)
        let bookmarks = try await self.bookmarks.fetchAll(limit: limit)
        let annotations: [BookAnnotationEntry]
        if let annotationRepository = self.annotations {
            let allAnnotations = try await annotationRepository.fetchAll(limit: limit)
            annotations = allAnnotations.filter { !excludingBookIDs.contains($0.bookID) }
        } else {
            annotations = []
        }
        let comics = try await comicProgress.fetchAll(limit: limit)
        let listening: [ReadAloudProgressEntry]
        if let readAloudProgress {
            let allListening = try await readAloudProgress.fetchAll(limit: limit)
            listening = allListening
        } else {
            listening = []
        }
        let count = extras.count + bookmarks.count + annotations.count + comics.count + listening.count
        guard count <= BackupBookData.maxRecordCount else {
            throw ReaderError.storageFailure("备份包含过多已保留的书籍资料。");
        }
        let sanitizedExtras = extras.map { entry in
            var copy = entry
            if let cover = copy.customCover?.lowercased(), !(cover.hasPrefix("http://") || cover.hasPrefix("https://")) {
                copy.customCover = nil
            }
            return copy
        }
        return BackupBookData(comicProgress: comics, readAloudProgress: listening, bookmarks: bookmarks,
                              bookExtras: sanitizedExtras, annotations: annotations)
    }

    /// - Parameters:
    ///   - accepted: 这次真正恢复了进度的书。用户对某本书选了跳过 / 保留本地时，它的漫画位置、书签、
    ///     扩展资料也一律不动，和通用进度的取舍一致。
    ///   - overwrite: 以备份为准的书：漫画位置先删后写（绕开「只收更新的」守卫），扩展资料直接覆盖。
    ///     其余书只合并：漫画位置交给仓库守卫只收更新的，书签只补本地没有或比本地新的，扩展资料只补本地没有的。
    func restore(_ data: BackupBookData, accepted: Set<String>, overwrite: (String) -> Bool) async throws {
        for locator in data.comicProgress where accepted.contains(locator.bookID) {
            if overwrite(locator.bookID) { try await comicProgress.remove(bookID: locator.bookID) }
            try await comicProgress.saveAtomic(locator: locator, generalProgress: nil)
        }
        if let readAloudProgress {
            for entry in data.readAloudProgress where accepted.contains(entry.bookID) {
                try await readAloudProgress.restoreFromBackup(entry, overwriteNewer: overwrite(entry.bookID))
            }
        }
        var localBookmarks: [String: [String: BookmarkEntry]] = [:]
        for bookmark in data.bookmarks where accepted.contains(bookmark.bookID) {
            if !overwrite(bookmark.bookID) {
                if localBookmarks[bookmark.bookID] == nil {
                    let existing = try await bookmarks.fetch(bookID: bookmark.bookID)
                    localBookmarks[bookmark.bookID] = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                }
                if let local = localBookmarks[bookmark.bookID]?[bookmark.id], local.updatedAt >= bookmark.updatedAt { continue }
            }
            try await bookmarks.save(bookmark)
        }
        if let annotations {
            var localAnnotations: [String: [String: BookAnnotationEntry]] = [:]
            for annotation in data.annotations where accepted.contains(annotation.bookID) {
                if !overwrite(annotation.bookID) {
                    if localAnnotations[annotation.bookID] == nil {
                        let existing = try await annotations.fetch(bookID: annotation.bookID)
                        localAnnotations[annotation.bookID] = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                    }
                    if let local = localAnnotations[annotation.bookID]?[annotation.id], local.updatedAt >= annotation.updatedAt { continue }
                }
                try await annotations.save(annotation)
            }
        }
        for extra in data.bookExtras where accepted.contains(extra.bookID) {
            if overwrite(extra.bookID) {
                try await bookExtras.save(extra)
            } else if try await bookExtras.fetch(bookID: extra.bookID) == nil {
                try await bookExtras.save(extra)
            }
        }
    }
}
