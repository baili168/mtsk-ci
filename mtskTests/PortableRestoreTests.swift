import Foundation
import XCTest
@testable import mtsk

/// Simulate two installations with disjoint SQLite files, libraries and preferences.
/// Only the exported .mtskfull travels between them; no live site or iCloud account.
@MainActor
final class PortableRestoreTests: XCTestCase {
    private struct Installation {
        let library: LocalBookLibrary
        let defaults: UserDefaults
        let sources: SQLiteSourceRepository
        let progress: SQLiteProgressRepository
        let bookmarks: SQLiteBookmarkRepository
        let notes: SQLiteBookAnnotationRepository
        let controller: LocalBackupController
    }

    private func installation(_ label: String) throws -> Installation {
        let name = "portable-\(label)-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let root = LocalBackupController.defaultDirectory.deletingLastPathComponent()
            .appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock {
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let database = Database(filename: name + "/mtsk.sqlite")
        let library = LocalBookLibrary(rootURL: root.appendingPathComponent("Local Books", isDirectory: true))
        let sources = SQLiteSourceRepository(database: database)
        let progress = SQLiteProgressRepository(database: database)
        let cache = SQLiteCacheRepository(database: database)
        let bookmarks = SQLiteBookmarkRepository(database: database)
        let notes = SQLiteBookAnnotationRepository(database: database)
        let bookData = BackupBookDataStore(comicProgress: SQLiteComicReadingProgressRepository(database: database),
            bookmarks: bookmarks, bookExtras: SQLiteBookExtraRepository(database: database), annotations: notes)
        let gate = PremiumGate(entitlements: EntitlementStore(client: StoreKitPremiumClient(), buildPolicy: .selfSigned), defaults: defaults)
        let runner = PortableRestoreOfflineRunner()
        let model = MeViewModel(sourceRepository: sources, cacheRepository: cache, progressRepository: progress,
            coverStore: CoverStore(), fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: defaults),
            saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
            fetchBookDetailUseCase: FetchBookDetailUseCase(sourceRepository: sources, runner: runner),
            fetchChapterListUseCase: FetchChapterListUseCase(sourceRepository: sources, cacheRepository: cache, runner: runner),
            fetchChapterContentUseCase: FetchChapterContentUseCase(environment: .current, sourceRepository: sources,
                cacheRepository: cache, runner: runner, contentCleaner: ContentCleaner()),
            userDefaults: defaults, bookDataStore: bookData, premiumGate: gate)
        let controller = LocalBackupController(library: library, makeViewModel: { model },
            directory: root.appendingPathComponent("LocalBackups", isDirectory: true),
            defaults: defaults, annotationRepository: notes)
        return Installation(library: library, defaults: defaults, sources: sources, progress: progress,
                            bookmarks: bookmarks, notes: notes, controller: controller)
    }

    private func exportCopy(_ source: Installation, includeBooks: Bool) async throws -> URL {
        let snapshot = try await source.controller.create(includeBooks: includeBooks)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("文件 导出 \(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let copy = folder.appendingPathComponent("红笺墨语 完整备份 - 拷贝 (2).mtskfull")
        try FileManager.default.copyItem(at: snapshot.url, to: copy)
        try await source.controller.delete(snapshot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: snapshot.url.path))
        return copy
    }

    private func dataOnlyBackupURL(version: Int, name: String, sources: [StoredSource] = []) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("portable-\(name)-\(UUID().uuidString).mtskbackup")
        let package = BackupPackage(version: version, exportedAt: Date(timeIntervalSince1970: 1_700_000_000),
            sources: sources, readingProgress: [], searchHistory: [], settings: [])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(package)) as? [String: Any])
        // Version 1 predates these optional fields; exercise their actual absence on the wire.
        object.removeValue(forKey: "bookData")
        object.removeValue(forKey: "localBookAnnotations")
        object.removeValue(forKey: "subscriptions")
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func seed(_ source: Installation, alias: String = "旧版书源") async throws {
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
            repository: source.sources, logger: AppLogger(), xbsDecoder: XBSDecoder())
        let data = try JSONSerialization.data(withJSONObject: ["bookSourceName": alias,
            "bookSourceUrl": "https://offline.example", "bookSourceGroup": "保留的分组"])
        let report = try await importer.execute(rawData: data, fileExtension: "json")
        XCTAssertEqual(report.importedCount, 1)
        try await source.sources.setSourceEnabled(alias, enabled: false)
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let bookID = alias + "::https://offline.example/detail"
        let locator = ReaderLocator(bookID: bookID, sourceID: alias, chapterID: bookID + "::chapter",
            chapterURL: "https://offline.example/chapter", chapterTitle: "第二章", chapterIndex: 1,
            paragraphIndex: 2, textOffset: 30, scrollOffset: 4, pageIndex: 5, totalPages: 10,
            progressPercent: 0.5, fontSize: 20, lineHeight: 26, screenSize: .zero, readingMode: .paged, updatedAt: date)
        let progress = ReadingProgressEntry(bookID: bookID, bookTitle: "跨库测试", author: "", coverURL: "",
            coverLocalPath: source.library.rootURL.appendingPathComponent("old-cover.jpg").path,
            chapterURL: locator.chapterURL, chapterTitle: locator.chapterTitle, offset: 5,
            createdAt: date, updatedAt: date, locator: locator)
        try await source.progress.save(progress)
        try await source.bookmarks.save(BookmarkEntry(bookID: bookID, bookTitle: progress.bookTitle,
            chapterURL: progress.chapterURL, chapterTitle: progress.chapterTitle, pageIndex: 5,
            createdAt: date, updatedAt: date))
        try await source.notes.save(BookAnnotationEntry(id: "portable-note", bookID: bookID, sourceID: alias,
            chapterID: locator.chapterID, chapterURL: locator.chapterURL, chapterIndex: 1,
            utf16Location: 0, utf16Length: 2, quoteText: "笔记", createdAt: date, updatedAt: date))
        source.defaults.set(true, forKey: "tr_showCpTitle")
        source.defaults.set(23.5, forKey: "tr_fontSize")
    }

    private func assertRestored(_ target: Installation, alias: String = "旧版书源") async throws {
        let sources = try await target.sources.fetchAllForBackup()
        XCTAssertEqual(sources.map(\.alias), [alias])
        XCTAssertEqual(sources.first?.source.enable, 0)
        let bookID = alias + "::https://offline.example/detail"
        let progress = try await target.progress.fetch(bookID: bookID)
        XCTAssertEqual(progress?.locator?.textOffset, 30)
        XCTAssertEqual(progress?.locator?.sourceID, alias)
        XCTAssertEqual(progress?.coverLocalPath, "", "Absolute cover paths from the old sandbox cannot be restored")
        let bookmarks = try await target.bookmarks.fetch(bookID: bookID)
        let notes = try await target.notes.fetch(bookID: bookID)
        XCTAssertEqual(bookmarks.map(\.pageIndex), [5])
        XCTAssertEqual(notes.map(\.id), ["portable-note"])
        XCTAssertEqual(notes.first?.sourceID, alias)
        XCTAssertTrue(target.defaults.bool(forKey: "tr_showCpTitle"))
        XCTAssertEqual(target.defaults.double(forKey: "tr_fontSize"), 23.5)
        XCTAssertNil(target.controller.pendingRestore)
        XCTAssertFalse(target.controller.isWorking)
    }

    func testCopiedFullArchiveRestoresIntoAnotherSandboxAfterPreviewCancellation() async throws {
        let old = try installation("com.mantou.mtsk")
        let target = try installation("com.baili.yy")
        try await seed(old)
        let original = old.controller.directory.deletingLastPathComponent().appendingPathComponent("本地 书籍.txt")
        let text = (1...4).map { "第\($0)章 标题\n" + String(repeating: "本地备份正文。", count: 40) }.joined(separator: "\n")
        try Data(text.utf8).write(to: original)
        try await old.library.importFile(original)
        let id = try XCTUnwrap(old.library.books.first?.id)
        await old.library.saveProgress(id: id, chapter: 1, progression: 0.25, refreshShelf: true)
        let copy = try await exportCopy(old, includeBooks: true)
        // Make sure neither the original import nor the old book library can be used as a fallback.
        try FileManager.default.removeItem(at: original)
        try FileManager.default.removeItem(at: old.library.rootURL)
        let before = try await target.controller.prepareRestore(url: copy)
        XCTAssertEqual(before.sourceCount, 1)
        XCTAssertEqual(before.shelfCount, 1)
        XCTAssertEqual(before.bookmarkCount, 1)
        XCTAssertEqual(before.noteCount, 1)
        XCTAssertEqual(before.booksCount, 1)
        XCTAssertTrue(before.includesBooks)
        target.controller.cancelRestore()
        XCTAssertNil(target.controller.pendingRestore)
        XCTAssertTrue(target.library.books.isEmpty)
        let untouched = try await target.sources.fetchAllForBackup()
        XCTAssertTrue(untouched.isEmpty)
        XCTAssertNil(target.defaults.object(forKey: "tr_fontSize"))
        let second = try await target.controller.prepareRestore(url: copy)
        XCTAssertNotEqual(before.id, second.id)
        // The provider's copy can disappear as soon as its coordinated read finishes.
        try FileManager.default.removeItem(at: copy)
        try await target.controller.confirmRestore()
        try await assertRestored(target)
        let restored = try XCTUnwrap(target.library.books.first)
        XCTAssertEqual(restored.id, id)
        XCTAssertEqual(restored.chapterIndex, 1)
        XCTAssertEqual(restored.progression, 0.25)
        let path = target.library.rootURL.appendingPathComponent(id).appendingPathComponent("original.txt")
        XCTAssertEqual(try Data(contentsOf: path), Data(text.utf8))
    }

    func testDataOnlyAndFullArchivesCanRestoreIntoAnEmptyListWithoutLocalBooks() async throws {
        let old = try installation("old-export")
        try await seed(old)
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
            repository: old.sources, logger: AppLogger(), xbsDecoder: XBSDecoder())
        // Synthetic mixed sources only. Large fields exercise the multi-buffer read path.
        for index in 1...12 {
            let name = "Fixture-\(index)"
            let site = "https://site\(index).invalid"
            let padding = String(repeating: "n", count: 265000)
            let raw: [String: Any]
            if index <= 6 {
                raw = ["sourceName": name, "sourceUrl": site, "searchBook": [:], "fixturePadding": padding]
            } else {
                raw = ["bookSourceName": name, "bookSourceUrl": index <= 8 ? "fixture-\(index)" : site, "fixturePadding": padding]
            }
            let report = try await importer.execute(rawData: JSONSerialization.data(withJSONObject: raw), fileExtension: "json")
            XCTAssertEqual(report.importedCount, 1)
        }
        let full = try await exportCopy(old, includeBooks: false)
        let folder = full.deletingLastPathComponent().appendingPathComponent("validated", isDirectory: true)
        let extracted = try LocalBackupArchive.extract(archive: full, to: folder)
        let dataOnly = extracted.appendingPathComponent(ICloudBackupPackage.dataName)
        for url in [full, dataOnly] {
            let target = try installation("clean")
            try await target.controller.refresh()
            XCTAssertTrue(target.controller.records.isEmpty)
            let summary = try await target.controller.prepareRestore(url: url)
            XCTAssertEqual(summary.sourceCount, 13)
            XCTAssertEqual(summary.shelfCount, 1)
            XCTAssertFalse(summary.includesBooks)
            let before = try await target.sources.fetchAllForBackup()
            XCTAssertTrue(before.isEmpty)
            try await target.controller.confirmRestore()
            let restored = try await target.sources.fetchAllForBackup()
            let progress = try await target.progress.fetchAll(limit: 4)
            XCTAssertEqual(restored.count, 13)
            XCTAssertEqual(progress.first?.locator?.textOffset, 30)
            XCTAssertTrue(target.controller.records.isEmpty)
        }
    }

    func testVersionOneBackupWithoutLaterOptionalFieldsRestoresWithSafeDefaults() async throws {
        let sourceInstallation = try installation("legacy-v1-source")
        try await seed(sourceInstallation)
        let sourceRows = try await sourceInstallation.sources.fetchAllForBackup()
        let legacySource = try XCTUnwrap(sourceRows.first)
        let target = try installation("legacy-v1")
        let url = try dataOnlyBackupURL(version: 1, name: "legacy-v1", sources: [legacySource])
        let bytes = try Data(contentsOf: url)
        let decoded = try MeViewModel.decodeValidatedICloudBackupOffMainActor(from: bytes)
        XCTAssertEqual(decoded.version, 1)
        XCTAssertNil(decoded.bookData)
        XCTAssertNil(decoded.localBookAnnotations)
        XCTAssertNil(decoded.subscriptions)

        let summary = try await target.controller.prepareRestore(url: url)
        XCTAssertEqual(summary.sourceCount, 1)
        XCTAssertEqual(summary.shelfCount, 0)
        XCTAssertEqual(summary.settingsCount, 0)
        try await target.controller.confirmRestore()

        let restoredSources = try await target.sources.fetchAllForBackup()
        let restoredProgress = try await target.progress.fetchAll(limit: 10)
        XCTAssertEqual(restoredSources.map(\.alias), ["旧版书源"])
        XCTAssertEqual(restoredSources.first?.source.sourceName, "旧版书源")
        XCTAssertTrue(restoredProgress.isEmpty)
        XCTAssertNil(target.controller.pendingRestore)
    }

    func testFutureVersionBackupIsRejectedBeforeAnyRestoreMutation() async throws {
        let target = try installation("future-version")
        try await seed(target, alias: "existing-source")
        let sourceBefore = try await target.sources.fetchAllForBackup()
        let progressBefore = try await target.progress.fetchAll(limit: 10)
        let historyBefore = FetchSearchHistoryUseCase(defaults: target.defaults).execute()
        let fontBefore = target.defaults.double(forKey: "tr_fontSize")
        let url = try dataOnlyBackupURL(version: BackupConstants.version + 1, name: "future-version")

        var rejected = false
        do {
            _ = try await target.controller.prepareRestore(url: url)
            XCTFail("A future backup version must be rejected during validation")
        } catch {
            rejected = true
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("version")
                || error.localizedDescription.contains("版本"), error.localizedDescription)
        }

        XCTAssertTrue(rejected)
        XCTAssertNil(target.controller.pendingRestore)
        XCTAssertFalse(target.controller.isWorking)
        XCTAssertTrue(target.library.books.isEmpty)
        let sourceAfter = try await target.sources.fetchAllForBackup()
        let progressAfter = try await target.progress.fetchAll(limit: 10)
        XCTAssertEqual(sourceAfter.map(\.alias), sourceBefore.map(\.alias))
        XCTAssertEqual(sourceAfter.first?.rawJSON, sourceBefore.first?.rawJSON)
        XCTAssertEqual(progressAfter.map(\.bookID), progressBefore.map(\.bookID))
        XCTAssertEqual(FetchSearchHistoryUseCase(defaults: target.defaults).execute(), historyBefore)
        XCTAssertEqual(target.defaults.double(forKey: "tr_fontSize"), fontBefore)
    }

    func testPublicFeedOnRestoredLibraryKeepsEnabledRowsAndRespectsNewDefaults() async throws {
        guard let path = Bundle(for: PortableRestoreTests.self).url(forResource: "Build38PublicFeed", withExtension: "json") else {
            throw XCTSkip("Pinned public fixture supplied by the diagnostics runner only")
        }
        let bytes = try Data(contentsOf: path)
        let publicRows = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: [String: Any]])
        let previous = try installation("previous")
        let current = try installation("fresh")
        func importer(_ install: Installation) -> ImportSourcesUseCase {
            ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
                repository: install.sources, logger: AppLogger(), xbsDecoder: XBSDecoder())
        }
        // Recreate the overlap using only published source identities and fake sites.
        // One existing Legado name is reused at a different URL by the subscription.
        var seed = publicRows.filter { ["小原文学网（原生）", "八一视频", "奇优影院"].contains($0.key) }
        seed["奇优影院"]?["enable"] = 1
        for index in 0..<10 {
            let name = index == 0 ? "速读谷" : "本地样例\(index)"
            seed[name] = ["bookSourceName": name, "bookSourceUrl": "https://fixture.invalid/\(index)", "enabled": true]
        }
        let added = try await importer(previous).execute(rawData: JSONSerialization.data(withJSONObject: seed), fileExtension: "json")
        XCTAssertEqual(added.importedCount, 13)
        let archive = try await exportCopy(previous, includeBooks: false)
        _ = try await current.controller.prepareRestore(url: archive)
        try await current.controller.confirmRestore()
        let before = try await current.sources.fetchSummaries()
        XCTAssertEqual(before.filter(\.isEnabled).count, 13)
        let address = "https://raw.githubusercontent.com/baili168/mtsk-open-source/book-sources/subscription.json"
        let loader: SourceBatchImport.Download = { url in
            (bytes, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
        let useCase = importer(current)
        let batch = try await SourceBatchImport.prepare(address, using: useCase, subscribeAll: true, download: loader, progress: { _ in })
        XCTAssertEqual(batch.preview.items.count, 6)
        XCTAssertEqual(batch.preview.newCount, 3)
        XCTAssertEqual(batch.preview.disabledCount, 3)
        XCTAssertTrue(batch.preview.items.allSatisfy { $0.effectiveEnabled == ($0.status != .new) })
        let result = try await batch.confirm(Set(batch.preview.items.map(\.selectionAlias)), using: useCase)
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.importedCount, 3)
        let rows = try await current.sources.fetchSummaries()
        XCTAssertEqual(rows.count, 16)
        XCTAssertEqual(Set(rows.filter(\.isEnabled).map(\.alias)), Set(before.map(\.alias)))
        XCTAssertEqual(Set(rows.filter { !$0.isEnabled }.map(\.name)), ["速读谷520", "速读谷", "漫客栈"])
        let feeds = try await current.sources.database.sourceSubscriptions()
        let feed = try XCTUnwrap(feeds.first)
        XCTAssertEqual(feed.members.count, 6)
        XCTAssertEqual(feed.displayTitle, "红笺书源订阅")
        let check = try await SourceBatchImport.prepareUpdate(feed, using: useCase, download: loader, progress: { _ in })
        XCTAssertEqual(check.preview.items.count, 6)
        XCTAssertEqual(check.preview.disabledCount, 3)
        XCTAssertEqual(check.preview.updateCount, 0)
    }

    func testTruncatedCopyClearsStaleConfirmationAndAllowsRetryAtSameURL() async throws {
        let old = try installation("old")
        let target = try installation("new")
        try await seed(old)
        let copy = try await exportCopy(old, includeBooks: false)
        let bytes = try Data(contentsOf: copy)
        let initial = try await target.controller.prepareRestore(url: copy)
        XCTAssertFalse(initial.includesBooks)
        try Data(bytes.dropLast(12)).write(to: copy, options: .atomic)
        do {
            _ = try await target.controller.prepareRestore(url: copy)
            XCTFail("Truncated archive accepted")
        } catch { }
        XCTAssertNil(target.controller.pendingRestore)
        XCTAssertFalse(target.controller.isWorking)
        do {
            try await target.controller.confirmRestore()
            XCTFail("A failed preview must not leave its predecessor actionable")
        } catch { }
        let progress = try await target.progress.fetchAll(limit: 10)
        let sources = try await target.sources.fetchAllForBackup()
        XCTAssertTrue(progress.isEmpty && sources.isEmpty)
        XCTAssertNil(target.defaults.object(forKey: "tr_showCpTitle"))
        try bytes.write(to: copy, options: .atomic)
        let preview = try await target.controller.prepareRestore(url: copy)
        XCTAssertNotEqual(initial.id, preview.id)
        try await target.controller.confirmRestore()
        try await assertRestored(target)
        XCTAssertEqual(try Data(contentsOf: copy), bytes)
    }

    func testCancelledReadCanRetryAndMapsTheExistingLocalSourceAlias() async throws {
        let old = try installation("source")
        let target = try installation("destination")
        try await seed(old)
        let copy = try await exportCopy(old, includeBooks: false)
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
            repository: target.sources, logger: AppLogger(), xbsDecoder: XBSDecoder())
        let raw = Data(#"{"bookSourceName":"本机书源","bookSourceUrl":"https://offline.example"}"#.utf8)
        _ = try await importer.execute(rawData: raw, fileExtension: "json")
        try await target.sources.setSourceEnabled("本机书源", enabled: false)
        let cancelled = Task { @MainActor in try await target.controller.prepareRestore(url: copy) }
        cancelled.cancel()
        do {
            _ = try await cancelled.value
            XCTFail("A cancelled validation must not publish a preview")
        } catch is CancellationError { }
        XCTAssertNil(target.controller.pendingRestore)
        XCTAssertFalse(target.controller.isWorking)
        let unchanged = try await target.progress.fetchAll(limit: 10)
        XCTAssertTrue(unchanged.isEmpty)
        _ = try await target.controller.prepareRestore(url: copy)
        try await target.controller.confirmRestore()
        try await assertRestored(target, alias: "本机书源")
        let entries = try await target.progress.fetchAll(limit: 10)
        XCTAssertEqual(entries.count, 1)
    }
}

private struct PortableRestoreOfflineRunner: SourceActionRunning {
    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?, extraFilters: [String: String], actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
}
