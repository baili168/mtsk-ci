import Foundation
import Testing
import LibArchiveKit
@testable import mtsk

@Suite("Local library archive and XBS related words")
struct LocalBookArchiveTests {
    @MainActor
    @Test func separateLocalBookExportSheetsNeverShareATemporaryDirectory() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("localbook-export-paths-\(UUID())")
        let firstID = UUID()
        let secondID = UUID()
        let first = LocalLibraryBackupSection.temporaryExportDirectory(rootURL: root, id: firstID)
        let second = LocalLibraryBackupSection.temporaryExportDirectory(rootURL: root, id: secondID)
        #expect(first != second)
        #expect(first.lastPathComponent == "localbooks-export-\(firstID.uuidString)")
        #expect(second.lastPathComponent == "localbooks-export-\(secondID.uuidString)")
    }

    @Test func crc32MatchesTheStandardCheckValue() {
        #expect(StreamingCRC32.checksum(Data("123456789".utf8)) == 0xCBF43926)
    }

    @Test func archiveWriterRejectsSourceMutationBetweenChecksumAndCopyPasses() throws {
        let crc = StreamingCRC32.checksum(Data("first".utf8))
        try StoredZipWriter.verifyStableRead(expectedCRC: crc, expectedSize: 5,
                                             actualCRC: crc, actualSize: 5)
        #expect(throws: LocalBookArchiveError.self) {
            try StoredZipWriter.verifyStableRead(expectedCRC: crc, expectedSize: 5,
                                                 actualCRC: StreamingCRC32.checksum(Data("other".utf8)),
                                                 actualSize: 5)
        }
        #expect(throws: LocalBookArchiveError.self) {
            try StoredZipWriter.verifyStableRead(expectedCRC: crc, expectedSize: 5,
                                                 actualCRC: crc, actualSize: 4)
        }
    }

    @Test func exportWritesAZipThatLibArchiveReadsBack() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("localbooks-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let id = String(repeating: "a", count: 64)
        let bookDirectory = root.appendingPathComponent(id, isDirectory: true)
        try FileManager.default.createDirectory(at: bookDirectory, withIntermediateDirectories: true)
        let original = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try original.write(to: bookDirectory.appendingPathComponent("original.txt"))
        try Data("cover".utf8).write(to: bookDirectory.appendingPathComponent("custom-cover-x.jpg"))
        var book = LocalBook(id: id, title: "改过的书名", author: "", format: .txt, chapters: [], navigation: [],
                             coverPath: nil, importedAt: Date(timeIntervalSince1970: 100))
        book.customCoverPath = "custom-cover-x.jpg"
        book.chapterIndex = 7
        book.txtChapterPattern = "^第.+章$"
        let missing = LocalBook(id: String(repeating: "b", count: 64), title: "原文件丢了", author: "", format: .epub,
                                chapters: [], navigation: [], coverPath: nil, importedAt: Date())

        let zip = try LocalBookArchive.export(books: [book, missing], root: root, to: root)
        let extracted = root.appendingPathComponent("extracted", isDirectory: true)
        try LibArchiveReader.shared.extractPublication(archivePath: zip.path, to: extracted,
                                                      maximumBytes: 100_000_000, maximumEntryBytes: 50_000_000, maximumEntries: 10)

        #expect(try Data(contentsOf: extracted.appendingPathComponent("books/\(id)/original.txt")) == original)
        #expect(FileManager.default.fileExists(atPath: extracted.appendingPathComponent("books/\(id)/cover/custom-cover-x.jpg").path))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(LocalBookArchiveManifest.self,
                                          from: Data(contentsOf: extracted.appendingPathComponent("manifest.json")))
        #expect(manifest.books.map(\.id) == [id], "没有原文件的书不导出")
        #expect(manifest.books.first?.chapterIndex == 7)
        #expect(manifest.books.first?.txtChapterPattern == "^第.+章$")

        let strictOutput = root.appendingPathComponent("strict-export", isDirectory: true)
        try FileManager.default.createDirectory(at: strictOutput, withIntermediateDirectories: true)
        do {
            _ = try LocalBookArchive.export(books: [book, missing], root: root, to: strictOutput,
                                            requireAllOriginals: true)
            Issue.record("A caller exporting an authoritative full library must reject a missing original")
        } catch LocalBookArchiveError.invalid(let message) {
            #expect(message.contains(missing.title))
        }
        let incompleteArchives = try FileManager.default.contentsOfDirectory(at: strictOutput, includingPropertiesForKeys: nil)
        #expect(incompleteArchives.isEmpty)

        let emptyBook = LocalBook(id: String(repeating: "c", count: 64), title: "空原件", author: "", format: .txt,
                                  chapters: [], navigation: [], coverPath: nil, importedAt: Date())
        let emptyDirectory = root.appendingPathComponent(emptyBook.id, isDirectory: true)
        try FileManager.default.createDirectory(at: emptyDirectory, withIntermediateDirectories: true)
        try Data().write(to: emptyDirectory.appendingPathComponent(LocalBookArchive.originalName(emptyBook)))
        do {
            _ = try LocalBookArchive.export(books: [emptyBook], root: root, to: strictOutput,
                                            requireAllOriginals: true)
            Issue.record("A full-library archive must reject an empty indexed original")
        } catch LocalBookArchiveError.invalid(let message) {
            #expect(message.contains(emptyBook.title))
        }
        #expect(try FileManager.default.contentsOfDirectory(at: strictOutput, includingPropertiesForKeys: nil).isEmpty)
    }

    @Test func extractionAcceptsDirectoryAliasesAndRejectsEscapes() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("archive-path-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let actual = base.appendingPathComponent("actual", isDirectory: true)
        let alias = base.appendingPathComponent("alias", isDirectory: true)
        try FileManager.default.createDirectory(at: actual, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: actual)
        let archive = base.appendingPathComponent("fixture.zip")
        var writer = try StoredZipWriter(url: archive)
        try writer.add(name: "manifest.json", data: Data("{}".utf8))
        try writer.finish()
        try LibArchiveReader.shared.extractPublication(archivePath: archive.path, to: alias)
        #expect(try Data(contentsOf: actual.appendingPathComponent("manifest.json")) == Data("{}".utf8))

        for name in ["../escaped.txt", "nested/../../escaped.txt", "../actual-sibling/escaped.txt", "/escaped.txt"] {
            let zip = base.appendingPathComponent("unsafe-\(UUID().uuidString).zip")
            var writer = try StoredZipWriter(url: zip)
            try writer.add(name: name, data: Data("must not escape".utf8))
            try writer.finish()
            #expect(throws: (any Error).self) {
                try LibArchiveReader.shared.extractPublication(archivePath: zip.path, to: alias)
            }
        }
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: actual.appendingPathComponent("linked"), withDestinationURL: outside)
        let linked = base.appendingPathComponent("linked.zip")
        var linkedWriter = try StoredZipWriter(url: linked)
        try linkedWriter.add(name: "linked/escaped.txt", data: Data("must not escape".utf8))
        try linkedWriter.finish()
        #expect(throws: (any Error).self) {
            try LibArchiveReader.shared.extractPublication(archivePath: linked.path, to: alias)
        }
        #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("escaped.txt").path))
        #expect(!FileManager.default.fileExists(atPath: base.appendingPathComponent("escaped.txt").path))
    }

    @Test func relatedWordsAcceptStringsTitlesAndAListWrapper() {
        #expect(XBSKernelService.relatedWords(from: ["斗罗", " 斗破 ", "斗罗", ""]) == ["斗罗", "斗破"])
        #expect(XBSKernelService.relatedWords(from: ["list": [["title": "剑来"], ["title": "雪中"]]]) == ["剑来", "雪中"])
        #expect(XBSKernelService.relatedWords(from: nil).isEmpty)
    }

    @MainActor
    @Test func exportedLibraryRestoresTitleChapterRuleAndPosition() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("localbooks-rt-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let text = (1...6).map { "第\($0)章 标题\n" + String(repeating: "正文第\($0)章。", count: 40) }.joined(separator: "\n")
        let source = base.appendingPathComponent("原名.txt")
        try Data(text.utf8).write(to: source)

        let original = LocalBookLibrary(rootURL: base.appendingPathComponent("A", isDirectory: true))
        await original.load()
        try await original.importFile(source)
        let id = try #require(original.books.first?.id)
        try await original.edit(id: id, title: "改过的书名", coverData: nil, removeCustomCover: false)
        // 自定义目录规则会把章节重建到新的 catalog-<UUID> 目录：恢复后旧路径不存在。
        try await original.rebuildTXTChapters(id: id, pattern: "^第\\d章.*$")
        let originalPath = try #require(original.books.first?.chapters[3].path)
        await original.saveProgress(id: id, chapter: 3, progression: 0.5, resourcePath: originalPath, comicPageOffset: 0.37, refreshShelf: true)

        let zip = try LocalBookArchive.export(books: original.books, root: original.rootURL, to: base)

        let restoredLibrary = LocalBookLibrary(rootURL: base.appendingPathComponent("B", isDirectory: true))
        let result = try await LocalBookArchive.restore(from: zip, into: restoredLibrary)
        #expect(result == LocalBookArchiveRestoreResult(restored: 1, skippedExisting: 0, failed: []))
        let restored = try #require(restoredLibrary.books.first { $0.id == id })
        #expect(restored.title == "改过的书名")
        #expect(restored.chapterIndex == 3)
        #expect(restored.progression == 0.5)
        #expect(restored.comicPageOffset == 0.37)
        #expect(restored.txtChapterPattern == "^第\\d章.*$")
        let restoredPath = try #require(restored.lastResourcePath)
        #expect(restoredPath == restored.chapters[3].path)
        let directory = restoredLibrary.rootURL.appendingPathComponent(id, isDirectory: true)
        let contents = directory.appendingPathComponent("contents", isDirectory: true)
        #expect(try LocalBookNavigationTarget.resolve(restoredPath, book: restored, root: contents) == .chapter(3))
        let reader = LocalBookPublicationReader(book: restored, directoryURL: directory)
        let chapter = try await reader.chapter(at: 3)
        #expect(chapter.path == restoredPath)
        #expect(!chapter.text.isEmpty, "恢复后的阅读位置要指向新书库里可读取的正文章节")

        let again = try await LocalBookArchive.restore(from: zip, into: restoredLibrary)
        #expect(again.skippedExisting == 1, "已在书库里的书保留本地")
    }

    @MainActor
    @Test func interruptedPendingArchiveEntryIsReplacedOnRetry() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("localbooks-pending-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let source = base.appendingPathComponent("retry.txt")
        try Data("第一章\n恢复重试正文".utf8).write(to: source)

        let original = LocalBookLibrary(rootURL: base.appendingPathComponent("A", isDirectory: true))
        try await original.importFile(source)
        let archive = try LocalBookArchive.export(books: original.books, root: original.rootURL, to: base)

        let targetRoot = base.appendingPathComponent("B", isDirectory: true)
        var target = LocalBookLibrary(rootURL: targetRoot)
        try await target.importFile(source, forBackupRestore: true)
        let pendingID = try #require(target.books.first?.id)
        #expect(target.books.first?.pendingArchiveRestore == true)

        // Simulate termination after the old pending directory is staged for
        // replacement but before the library index is committed.
        let pendingDirectory = targetRoot.appendingPathComponent(pendingID, isDirectory: true)
        let discardDirectory = targetRoot.appendingPathComponent(".discard-" + pendingID, isDirectory: true)
        try FileManager.default.moveItem(at: pendingDirectory, to: discardDirectory)
        target = LocalBookLibrary(rootURL: targetRoot)
        await target.load()
        #expect(target.books.first?.pendingArchiveRestore == true)
        #expect(FileManager.default.fileExists(atPath: pendingDirectory.appendingPathComponent("original.txt").path))

        // A bad follow-up archive must not erase the only local copy already
        // present in the pending entry. Validate the replacement before cleanup.
        let malformedArchive = base.appendingPathComponent("manifest-only.zip")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let manifest = try encoder.encode(LocalBookArchiveManifest(
            version: LocalBookArchiveManifest.currentVersion,
            exportedAt: Date(), books: target.books))
        var writer = try StoredZipWriter(url: malformedArchive)
        try writer.add(name: LocalBookArchive.manifestName, data: manifest)
        try writer.finish()
        let malformedResult = try await LocalBookArchive.restore(from: malformedArchive, into: target)
        #expect(malformedResult.failed == [target.books[0].title])
        #expect(target.books.first?.pendingArchiveRestore == true)
        #expect(FileManager.default.fileExists(atPath: target.rootURL.appendingPathComponent(pendingID)
            .appendingPathComponent("original.txt").path))

        let result = try await LocalBookArchive.restore(from: archive, into: target)
        #expect(result.restored == 1)
        let restored = try #require(target.books.first { $0.id == pendingID })
        #expect(restored.pendingArchiveRestore == nil)
        #expect(FileManager.default.fileExists(atPath: target.rootURL.appendingPathComponent(pendingID).appendingPathComponent("original.txt").path))
    }

    @MainActor
    @Test func txtCatalogRebuildKeepsFilesUsedByAnAlreadyOpenReader() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("localbooks-reader-revision-\(UUID())", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("revision.txt")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data((1...3).map { "第\($0)章\n" + String(repeating: "正文\($0)。", count: 30) }.joined(separator: "\n").utf8).write(to: source)

        let library = LocalBookLibrary(rootURL: root.appendingPathComponent("Library", isDirectory: true))
        try await library.importFile(source)
        let id = try #require(library.books.first?.id)
        // Import initially writes flat TXT chapter files. First rebuild creates
        // a catalog generation that a real reader can hold across a later swap.
        try await library.rebuildTXTChapters(id: id, pattern: "^第\\d章$", replacement: "新目录")
        let original = try #require(library.books.first)
        let bookDirectory = library.rootURL.appendingPathComponent(id, isDirectory: true)
        let openReader = LocalBookPublicationReader(book: original, directoryURL: bookDirectory)
        let oldPath = try #require(original.chapters[1].path)

        try await library.rebuildTXTChapters(id: id, pattern: "^第\\d章$", replacement: "最终目录")
        let updated = try #require(library.books.first)
        #expect(updated.chapters[1].path != oldPath)

        // A separately-created worker can run startup cleanup while this reader
        // still holds its old snapshot; the revision lease must protect its files.
        let reloadedLibrary = LocalBookLibrary(rootURL: library.rootURL)
        await reloadedLibrary.load()
        #expect(FileManager.default.fileExists(atPath: bookDirectory.appendingPathComponent("contents")
            .appendingPathComponent(String(oldPath.split(separator: "/").first ?? "")).path))

        // The reader's immutable book snapshot was created before the index swap.
        // Its next chapter request must still be able to read its old revision.
        let oldChapter = try await openReader.chapter(at: 1)
        #expect(oldChapter.path == oldPath)
        #expect(oldChapter.text.contains("正文2。"))
    }

    @MainActor
    @Test func wholeLibraryExportFailsClosedWhenAnIndexedOriginalIsMissing() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("localbooks-missing-\(UUID().uuidString)", isDirectory: true)
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("localbooks-output-\(UUID().uuidString)", isDirectory: true)
        let input = FileManager.default.temporaryDirectory.appendingPathComponent("localbooks-source-\(UUID().uuidString).txt")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: output)
            try? FileManager.default.removeItem(at: input)
        }
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        try Data("第一章\n正文".utf8).write(to: input)
        let library = LocalBookLibrary(rootURL: root)
        try await library.importFile(input)
        let book = try #require(library.books.first)
        try FileManager.default.removeItem(at: root.appendingPathComponent(book.id, isDirectory: true)
            .appendingPathComponent(LocalBookArchive.originalName(book)))
        let gate = PremiumGate(entitlements: EntitlementStore(client: StoreKitPremiumClient(), buildPolicy: .selfSigned))

        do {
            _ = try await library.exportBackup(to: output, premiumGate: gate)
            Issue.record("A whole-library export must not report success after silently omitting an indexed book")
        } catch LocalBookArchiveError.invalid(let message) {
            #expect(message.contains(book.title))
        }
        let outputFiles = try FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
        #expect(outputFiles.isEmpty)
    }
}
