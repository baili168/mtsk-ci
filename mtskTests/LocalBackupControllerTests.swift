import Foundation
import Testing
@testable import mtsk

@MainActor
struct LocalBackupControllerTests {
    @Test func dataOnlyRoundTripAndUniqueSnapshots() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = f.side("A")
        try await source.database.execute("""
            INSERT INTO reading_progress (id, book_id, chapter_url, chapter_title, offset, in_bookshelf, created_at, updated_at)
            VALUES ('book-1', 'book-1', 'chapter', '第一章', 7, 1, 1, 1);
            """)
        let note = BookAnnotationEntry(bookID: "book-1", utf16Location: 0, utf16Length: 1, quoteText: "书")
        try await SQLiteBookAnnotationRepository(database: source.database).save(note)
        let controller = source.controller
        let one = try await controller.create(includeBooks: false)
        let two = try await controller.create(includeBooks: false)
        #expect(one.id != two.id)
        #expect(one.url.pathExtension == "mtskfull")
        #expect(controller.records.count == 2)
        #expect(one.sizeBytes > 0)
        let target = f.side("B")
        let summary = try await target.controller.prepareRestore(url: one.url)
        #expect(summary.shelfCount == 1)
        #expect(summary.noteCount == 1)
        #expect(summary.sourceCount == 0)
        #expect(summary.booksCount == 0)
        #expect(!summary.includesBooks)
        #expect(try await SQLiteProgressRepository(database: target.database).fetch(bookID: "book-1") == nil)
        #expect(target.controller.pendingRestore?.id == summary.id)
        try await target.controller.confirmRestore()
        let progress = try await SQLiteProgressRepository(database: target.database).fetch(bookID: "book-1")
        #expect(progress?.offset == 7)
        let notes = try await SQLiteBookAnnotationRepository(database: target.database).fetch(bookID: "book-1")
        #expect(notes.map(\.id) == [note.id])
        #expect(target.controller.pendingRestore == nil)
        _ = try await target.controller.prepareRestore(url: two.url)
        target.controller.cancelRestore()
        #expect(target.controller.pendingRestore == nil)
        try await controller.delete(one)
        #expect(controller.records.count == 1)
        #expect(!FileManager.default.fileExists(atPath: one.url.path))
    }

    @Test func legacySnapshotDirectoryIsCopiedAndRestoredWithoutChangingTheSource() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = f.side("legacy-source")
        try await source.database.execute("""
            INSERT INTO reading_progress (id, book_id, chapter_url, chapter_title, offset, in_bookshelf, created_at, updated_at)
            VALUES ('legacy-book', 'legacy-book', 'chapter', '旧备份章节', 23, 1, 1, 1);
            """)
        let data = try await source.model.exportBackupData(forICloud: true).data
        let legacy = try ICloudBackupPackage.create(data: data, booksArchive: nil, in: f.root)
        #expect(legacy.pathExtension == "mtskicloud")
        let manifestBefore = try ICloudBackupPackage.validate(legacy)
        let originalFiles = try FileManager.default.contentsOfDirectory(atPath: legacy.path).sorted()
        let originalBytes = try Dictionary(uniqueKeysWithValues: originalFiles.map {
            ($0, try Data(contentsOf: legacy.appendingPathComponent($0)))
        })
        let target = f.side("legacy-target")
        let progress = SQLiteProgressRepository(database: target.database)
        let preview = try await target.controller.prepareRestore(url: legacy)
        #expect(preview.shelfCount == 1)
        #expect(preview.booksCount == 0)
        #expect(!preview.includesBooks)
        #expect(target.controller.pendingRestore?.id == preview.id)
        #expect(try await progress.fetch(bookID: "legacy-book") == nil)
        target.controller.cancelRestore()
        #expect(target.controller.pendingRestore == nil)
        #expect(try await progress.fetch(bookID: "legacy-book") == nil)
        let second = try await target.controller.prepareRestore(url: legacy)
        #expect(second.id != preview.id)
        try await target.controller.confirmRestore()
        #expect(try await progress.fetch(bookID: "legacy-book")?.offset == 23)
        #expect(target.controller.pendingRestore == nil)
        #expect(target.library.books.isEmpty)
        #expect(try ICloudBackupPackage.validate(legacy) == manifestBefore)
        #expect(try FileManager.default.contentsOfDirectory(atPath: legacy.path).sorted() == originalFiles)
        for (name, bytes) in originalBytes {
            #expect(try Data(contentsOf: legacy.appendingPathComponent(name)) == bytes)
        }
    }

    @Test func localTXTWithMetadataRestoresOnlyAfterConfirmation() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = f.side("A")
        let original = f.root.appendingPathComponent("示例.txt")
        let text = (1...5).map { "第\($0)章 标题\n" + String(repeating: "本地备份正文。", count: 40) }.joined(separator: "\n")
        try Data(text.utf8).write(to: original)
        try await source.library.importFile(original)
        let book = try #require(source.library.books.first)
        try await source.library.edit(id: book.id, title: "保存的书名", coverData: nil, removeCustomCover: false)
        try await source.library.move(id: book.id, toGroupID: "saved-group")
        await source.library.saveProgress(id: book.id, chapter: 1, progression: 0.25, refreshShelf: true)
        let archive = try await source.controller.create(includeBooks: true)
        let target = f.side("B")
        let summary = try await target.controller.prepareRestore(url: archive.url)
        #expect(summary.booksCount == 1)
        #expect(summary.includesBooks)
        #expect(target.library.books.isEmpty)
        target.controller.cancelRestore()
        #expect(target.controller.pendingRestore == nil)
        #expect(target.library.books.isEmpty)
        _ = try await target.controller.prepareRestore(url: archive.url)
        try await target.controller.confirmRestore()
        let restored = try #require(target.library.books.first)
        #expect(restored.id == book.id)
        #expect(restored.title == "保存的书名")
        #expect(restored.groupID == "saved-group")
        #expect(restored.chapterIndex == 1)
        #expect(restored.progression == 0.25)
        let bytes = try Data(contentsOf: target.library.rootURL.appendingPathComponent(book.id).appendingPathComponent("original.txt"))
        #expect(bytes == Data(text.utf8))
        // Restoring the same snapshot again must not replace a user's current grouping.
        try await target.library.move(id: restored.id, toGroupID: "local-group")
        _ = try await target.controller.prepareRestore(url: archive.url)
        try await target.controller.confirmRestore()
        #expect(target.library.books.first?.groupID == "local-group")
    }

    @Test func corruptOuterPayloadAndInnerBookHashNeverWriteData() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = f.side("A")
        let target = f.side("B")
        let artifact = try await source.model.exportBackupData(forICloud: true)
        let build = f.root.appendingPathComponent("payloads", isDirectory: true)
        try FileManager.default.createDirectory(at: build, withIntermediateDirectories: true)
        let package = try ICloudBackupPackage.create(data: artifact.data, booksArchive: nil, in: build)
        let broken = build.appendingPathComponent("broken.mtskfull")
        try Data("changed".utf8).write(to: package.appendingPathComponent(ICloudBackupPackage.dataName))
        var writer = try StoredZipWriter(url: broken)
        for name in [ICloudBackupPackage.manifestName, ICloudBackupPackage.dataName] {
            try writer.add(name: name, file: package.appendingPathComponent(name))
        }
        try writer.finish()
        do { _ = try await target.controller.prepareRestore(url: broken); Issue.record("Corrupt outer hash accepted") }
        catch {}
        #expect(target.controller.pendingRestore == nil)
        #expect(!target.controller.isWorking)
        #expect(target.library.books.isEmpty)

        let fakeBook = LocalBook(id: String(repeating: "a", count: 64), title: "坏原件", author: "", format: .txt,
                                 chapters: [], navigation: [], coverPath: nil, importedAt: Date())
        let inner = build.appendingPathComponent("bad-books.zip")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        var zip = try StoredZipWriter(url: inner)
        try zip.add(name: LocalBookArchive.manifestName, data: encoder.encode(LocalBookArchiveManifest(version: 1, exportedAt: Date(), books: [fakeBook])))
        try zip.add(name: "books/\(fakeBook.id)/original.txt", data: Data("not the declared sha256".utf8))
        try zip.finish()
        let second = try ICloudBackupPackage.create(data: artifact.data, booksArchive: inner, in: build)
        let corrupted = build.appendingPathComponent("inner-invalid.mtskfull")
        try LocalBackupArchive.create(package: second, to: corrupted)
        do { _ = try await target.controller.prepareRestore(url: corrupted); Issue.record("Corrupt inner original accepted") }
        catch {}
        #expect(target.controller.pendingRestore == nil)
        #expect(target.library.books.isEmpty)
        #expect(try await SQLiteProgressRepository(database: target.database).fetchAll(limit: 10).isEmpty)
    }

    @Test func missingOriginalFailsAndListIgnoresForeignFiles() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = f.side("A")
        let original = f.root.appendingPathComponent("source.txt")
        try Data("第一章 测试\n正文。".utf8).write(to: original)
        try await source.library.importFile(original)
        let id = try #require(source.library.books.first?.id)
        try FileManager.default.removeItem(at: source.library.rootURL.appendingPathComponent(id).appendingPathComponent("original.txt"))
        do { _ = try await source.controller.create(includeBooks: true); Issue.record("Missing original silently omitted") }
        catch {}
        #expect(!source.controller.isWorking)
        #expect(source.controller.records.isEmpty)
        let valid = try await source.controller.create(includeBooks: false)
        let other = source.controller.directory.appendingPathComponent("user-document.mtskfull")
        try Data("foreign".utf8).write(to: other)
        try await source.controller.refresh()
        #expect(source.controller.records.map(\.id) == [valid.id])
        let forged = LocalBackupRecord(id: other.lastPathComponent, url: other, date: Date(), sizeBytes: 7)
        do { try await source.controller.delete(forged); Issue.record("Foreign file removed") }
        catch {}
        #expect(FileManager.default.fileExists(atPath: other.path))
    }

    @MainActor
    private final class Fixture {
        let root: URL
        private var suites: [String] = []
        private var databases: [String] = []
        init() throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("local-full-test-\(UUID())", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        }
        struct Side {
            let database: Database
            let library: LocalBookLibrary
            let model: MeViewModel
            let controller: LocalBackupController
        }
        func side(_ name: String) -> Side {
            let suite = "local-backup-\(UUID())"
            suites.append(suite)
            let defaults = UserDefaults(suiteName: suite)!
            let filename = suite + ".sqlite"
            databases.append(filename)
            let database = Database(filename: filename)
            let library = LocalBookLibrary(rootURL: root.appendingPathComponent("library-" + name))
            let sources = SQLiteSourceRepository(database: database)
            let cache = SQLiteCacheRepository(database: database)
            let runner = LocalBackupOfflineRunner()
            let gate = PremiumGate(entitlements: EntitlementStore(client: StoreKitPremiumClient(), buildPolicy: .selfSigned), defaults: defaults)
            let bookData = BackupBookDataStore(comicProgress: SQLiteComicReadingProgressRepository(database: database),
                bookmarks: SQLiteBookmarkRepository(database: database), bookExtras: SQLiteBookExtraRepository(database: database),
                annotations: SQLiteBookAnnotationRepository(database: database))
            let model = MeViewModel(sourceRepository: sources, cacheRepository: cache,
                progressRepository: SQLiteProgressRepository(database: database), coverStore: CoverStore(),
                fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: defaults),
                saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
                fetchBookDetailUseCase: FetchBookDetailUseCase(sourceRepository: sources, runner: runner),
                fetchChapterListUseCase: FetchChapterListUseCase(sourceRepository: sources, cacheRepository: cache, runner: runner),
                fetchChapterContentUseCase: FetchChapterContentUseCase(environment: .current, sourceRepository: sources,
                    cacheRepository: cache, runner: runner, contentCleaner: ContentCleaner()),
                userDefaults: defaults, bookDataStore: bookData, premiumGate: gate)
            let controller = LocalBackupController(library: library, makeViewModel: { model },
                directory: root.appendingPathComponent("backups-" + name), defaults: defaults)
            return Side(database: database, library: library, model: model, controller: controller)
        }
        func cleanup() {
            try? FileManager.default.removeItem(at: root)
            for suite in suites { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
            let directory = LocalBackupController.defaultDirectory.deletingLastPathComponent()
            for filename in databases {
                for suffix in ["", "-shm", "-wal"] { try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename + suffix)) }
            }
        }
    }
}

private struct LocalBackupOfflineRunner: SourceActionRunning {
    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?, extraFilters: [String: String], actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
}
