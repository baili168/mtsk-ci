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

    @Test func customTXTCatalogueRestoresNotesIntoTheNewRevision() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = f.side("txt-notes-source")
        let original = f.root.appendingPathComponent("custom.txt")
        let text = (1...3).map { "卷\($0) 自定义标题\n这是第\($0)卷的独立前文。需要恢复的划线\($0)。这是第\($0)卷的独立后文。\n" }.joined()
        try Data(text.utf8).write(to: original)
        try await source.library.importFile(original)
        let id = try #require(source.library.books.first?.id)
        try await source.library.rebuildTXTChapters(id: id, pattern: "^卷[0-9]+.*$")
        let saved = try #require(source.library.books.first)
        #expect(saved.chapters.count == 3)
        let reader = LocalBookPublicationReader(book: saved, directoryURL: source.library.rootURL.appendingPathComponent(id))
        let chapterText = try await reader.chapter(at: 1).text
        let note = Self.note(book: saved, index: 1, text: chapterText, quote: "需要恢复的划线2")
        try await SQLiteBookAnnotationRepository(database: source.database).save(note)
        let backup = try await source.controller.create(includeBooks: true)
        let target = f.side("txt-notes-target")
        _ = try await target.controller.prepareRestore(url: backup.url)
        try await target.controller.confirmRestore()
        let restored = try #require(target.library.books.first)
        #expect(restored.chapters[1].path != saved.chapters[1].path)
        let entries = try await SQLiteBookAnnotationRepository(database: target.database).fetch(bookID: note.bookID)
        let entry = try #require(entries.first)
        #expect(entry.id == note.id)
        #expect(entry.createdAt == note.createdAt && entry.updatedAt == note.updatedAt)
        #expect(entry.chapterURL == restored.chapters[1].path)
        #expect(entry.chapterID == note.bookID + "::" + restored.chapters[1].path)
        let targetReader = LocalBookPublicationReader(book: restored, directoryURL: target.library.rootURL.appendingPathComponent(id))
        let targetText = try await targetReader.chapter(at: 1).text
        let items = BookAnnotationAnchorResolver.resolvedChapterItems(from: entries, chapterID: entry.chapterID,
            chapterURL: restored.chapters[1].path, chapterIndex: 1, sourceID: "local", chapterText: targetText)
        #expect(items.count == 1)
        let item = try #require(items.first)
        #expect((targetText as NSString).substring(with: item.range) == note.quoteText)
        // Simulate a prior Build 29 restore: same ID/date/content, but the persisted anchor still uses the old UUID.
        let targetNotes = SQLiteBookAnnotationRepository(database: target.database)
        try await targetNotes.save(note)
        _ = try await target.controller.prepareRestore(url: backup.url)
        try await target.controller.confirmRestore()
        let repairedEntries = try await targetNotes.fetch(bookID: note.bookID)
        let repaired = try #require(repairedEntries.first)
        #expect(repaired.chapterURL == restored.chapters[1].path)
        #expect(repaired.updatedAt == note.updatedAt)
        // A user edit after the backup is newer and must not be replaced, even if its anchor is old.
        for date in [note.updatedAt, Date(timeIntervalSince1970: 300)] {
            var edited = note
            edited.noteText = "本机后来修改"
            edited.updatedAt = date
            try await targetNotes.save(edited)
            _ = try await target.controller.prepareRestore(url: backup.url)
            try await target.controller.confirmRestore()
            let kept = try await targetNotes.fetch(bookID: note.bookID)
            #expect(kept == [edited])
        }
    }

    @Test func existingTXTMetadataIsKeptAndDifferentCataloguesRequireUniqueExactContext() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let source = f.side("existing-source")
        let original = f.root.appendingPathComponent("different.txt")
        let text = (1...3).map { "卷\($0) 自定义标题\n这是卷\($0)第一段特有前文。这里有足够长的唯一上下文用于精确判断段落位置。这是一句要恢复的划线\($0)。这是足够长的特有后文\($0)，保证前后锚点都处于同一个正文段落。\n\n分节\($0) 第二段\n另一处完全不同的正文\($0)。\n" }.joined()
        try Data(text.utf8).write(to: original)
        try await source.library.importFile(original)
        let id = try #require(source.library.books.first?.id)
        try await source.library.rebuildTXTChapters(id: id, pattern: "^卷[0-9]+.*$")
        let saved = try #require(source.library.books.first)
        let sourceReader = LocalBookPublicationReader(book: saved, directoryURL: source.library.rootURL.appendingPathComponent(id))
        let sourceText = try await sourceReader.chapter(at: 1).text
        #expect(sourceText.contains("这是卷2第一段特有前文"))
        try #require((sourceText as NSString).range(of: "这是一句要恢复的划线2").location != NSNotFound)
        let note = Self.note(book: saved, index: 1, text: sourceText, quote: "这是一句要恢复的划线2")
        try #require(!note.quoteText.isEmpty && !note.prefixContext.isEmpty && !note.suffixContext.isEmpty)
        try await SQLiteBookAnnotationRepository(database: source.database).save(note)
        let missing = BookAnnotationEntry(bookID: note.bookID, sourceID: "local", chapterID: note.chapterID,
            chapterURL: note.chapterURL, chapterIndex: 1, utf16Location: 0, utf16Length: 4,
            quoteText: "不存在的引用", prefixContext: "不匹配前文", suffixContext: "不匹配后文",
            createdAt: Date(timeIntervalSince1970: 300), updatedAt: Date(timeIntervalSince1970: 400))
        try await SQLiteBookAnnotationRepository(database: source.database).save(missing)
        let wrongContext = BookAnnotationEntry(bookID: note.bookID, sourceID: "local", chapterID: note.chapterID,
            chapterURL: note.chapterURL, chapterIndex: 1, utf16Location: note.utf16Location,
            utf16Length: note.utf16Length, quoteText: note.quoteText,
            prefixContext: "不匹配的前文", suffixContext: note.suffixContext,
            createdAt: Date(timeIntervalSince1970: 300), updatedAt: Date(timeIntervalSince1970: 400))
        try await SQLiteBookAnnotationRepository(database: source.database).save(wrongContext)
        let backup = try await source.controller.create(includeBooks: true)
        let target = f.side("existing-target")
        try await target.library.importFile(original)
        try await target.library.rebuildTXTChapters(id: id, pattern: "^(卷|分节)[0-9]+.*$")
        try await target.library.edit(id: id, title: "本机书名保留", coverData: nil, removeCustomCover: false)
        try await target.library.move(id: id, toGroupID: "local-group")
        let before = try #require(target.library.books.first)
        _ = try await target.controller.prepareRestore(url: backup.url)
        try await target.controller.confirmRestore()
        let after = try #require(target.library.books.first)
        #expect(after.title == before.title && after.groupID == before.groupID)
        #expect(after.chapters == before.chapters && after.txtChapterPattern == before.txtChapterPattern)
        let entries = try await SQLiteBookAnnotationRepository(database: target.database).fetch(bookID: note.bookID)
        let restored = try #require(entries.first { $0.id == note.id })
        try #require(after.chapters.indices.contains(restored.chapterIndex))
        let chapter = after.chapters[restored.chapterIndex]
        #expect(restored.chapterURL == chapter.path)
        #expect(restored.chapterID == note.bookID + "::" + chapter.path)
        #expect(restored.chapterURL != note.chapterURL)
        #expect(restored.chapterTitle == chapter.title)
        let reader = LocalBookPublicationReader(book: after, directoryURL: target.library.rootURL.appendingPathComponent(id))
        let restoredText = try await reader.chapter(at: restored.chapterIndex).text
        #expect(BookAnnotationAnchorResolver.belongs(restored, toChapterID: note.bookID + "::" + chapter.path,
            chapterURL: chapter.path, chapterIndex: restored.chapterIndex, sourceID: "local"))
        let range = try #require(BookAnnotationAnchorResolver.resolveRange(for: restored, in: restoredText))
        #expect((restoredText as NSString).substring(with: range) == note.quoteText)
        let highlights = BookAnnotationAnchorResolver.resolvedChapterItems(from: entries, chapterID: restored.chapterID,
            chapterURL: chapter.path, chapterIndex: restored.chapterIndex, sourceID: "local", chapterText: restoredText)
        #expect(highlights.map(\.id) == [note.id])
        #expect(entries.first { $0.id == missing.id } == missing)
        #expect(entries.first { $0.id == wrongContext.id } == wrongContext)
        #expect(target.controller.message?.contains("未猜测划线位置") == true)
    }

    @Test func ambiguousTXTQuoteIsNotAttachedToAnArbitraryChapter() async throws {
        let f = try Fixture()
        defer { f.cleanup() }
        let side = f.side("ambiguous")
        let original = f.root.appendingPathComponent("ambiguous.txt")
        try Data("卷1 章\n相同引用。\n卷2 章\n相同引用。\n".utf8).write(to: original)
        try await side.library.importFile(original)
        let id = try #require(side.library.books.first?.id)
        try await side.library.rebuildTXTChapters(id: id, pattern: "^卷[0-9]+.*$")
        let book = try #require(side.library.books.first)
        let note = BookAnnotationEntry(bookID: LocalBookReadAloudSource.bookID(for: book), sourceID: "local",
            chapterID: "old-id", chapterURL: "catalog-old/chapter", chapterIndex: 0,
            utf16Location: 0, utf16Length: 4, quoteText: "相同引用")
        let result = try await LocalBookAnnotationRestore.remap(entries: [note], archivedBooks: [],
            restoredBooks: [book], root: side.library.rootURL)
        #expect(result.entries == [note])
        #expect(result.unresolvedCount == 1)
    }

    private static func note(book: LocalBook, index: Int, text: String, quote: String) -> BookAnnotationEntry {
        let range = (text as NSString).range(of: quote)
        let context = BookAnnotationAnchorResolver.captureContext(in: text, range: range)
        let bookID = LocalBookReadAloudSource.bookID(for: book)
        return BookAnnotationEntry(bookID: bookID, sourceID: "local", chapterID: bookID + "::" + book.chapters[index].path,
            chapterURL: book.chapters[index].path, chapterTitle: book.chapters[index].title, chapterIndex: index,
            utf16Location: range.location, utf16Length: range.length, quoteText: context.quote,
            prefixContext: context.prefix, suffixContext: context.suffix, noteText: "保留的笔记",
            createdAt: Date(timeIntervalSince1970: 100), updatedAt: Date(timeIntervalSince1970: 200))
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
                directory: root.appendingPathComponent("backups-" + name), defaults: defaults,
                annotationRepository: SQLiteBookAnnotationRepository(database: database))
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
