import Foundation
import CryptoKit
import PDFKit
import LibArchiveKit

/// All file coordination, hashing, extraction and catalogue writes run off the
/// main actor. The actor serializes imports and progress/deletion transactions.
actor LocalBookLibraryWorker {
    static let defaultTXTChapterPattern = LocalTXTChapterCatalog.defaultPattern
    private let manager = FileManager.default
    private var recovered = false
    private let rootURL: URL
    private let progressWriter: @Sendable (Data, URL) throws -> Void

    init(rootURL: URL = LocalBookFiles.root, progressWriter: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.rootURL = rootURL
        self.progressWriter = progressWriter
    }
    private func directory(_ id: String) -> URL { rootURL.appendingPathComponent(id, isDirectory: true) }
    private var index: URL { rootURL.appendingPathComponent("library.json") }
    /// 阅读进度单独存：library.json 带着每本书的完整目录（两份），翻页时整份重写
    /// 太重。全量保存会把进度并回 library.json 并删掉这个文件。
    private var progressIndex: URL { rootURL.appendingPathComponent("progress.json") }
    /// 本 worker 是书库唯一写入方，内存里留一份，翻页时不再每次解码整份 library.json。
    private var cachedBooks: [LocalBook]?
    private var pendingProgress: [String: StoredProgress] = [:]

    struct StoredProgress: Codable, Equatable, Sendable {
        var chapterIndex: Int
        var progression: Double
        var lastReadAt: Date
        var lastResourcePath: String?
        var textOffset: Int?
        var comicPageOffset: Double? = nil
    }

    func lastReadBook() throws -> LocalBook? {
        try load().lazy.filter { $0.lastReadAt != nil && $0.pendingArchiveRestore != true }
            .max { ($0.lastReadAt ?? .distantPast) < ($1.lastReadAt ?? .distantPast) }
    }

    func load() throws -> [LocalBook] {
        if let cachedBooks { return cachedBooks }
        try manager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        var books = manager.fileExists(atPath: index.path) ? try JSONDecoder().decode([LocalBook].self, from: Data(contentsOf: index)) : []
        // 进度文件坏了只丢最近几次翻页，书库本身照常打开。
        pendingProgress = (try? JSONDecoder().decode([String: StoredProgress].self, from: Data(contentsOf: progressIndex))) ?? [:]
        books = Self.applying(pendingProgress, to: books)
        if !recovered {
            let ids = Set(books.map(\.id))
            for child in try manager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: nil) {
                let name = child.lastPathComponent
                if name.hasPrefix(".import-") { try manager.removeItem(at: child) }
                else if name.hasPrefix(".delete-") {
                    let id = String(name.dropFirst(".delete-".count))
                    let original = directory(id)
                    if ids.contains(id), !manager.fileExists(atPath: original.path) { try manager.moveItem(at: child, to: original) }
                    else { try manager.removeItem(at: child) }
                } else if name.hasPrefix(".discard-") {
                    let id = String(name.dropFirst(".discard-".count))
                    let original = directory(id)
                    if ids.contains(id), !manager.fileExists(atPath: original.path) { try manager.moveItem(at: child, to: original) }
                    else { try manager.removeItem(at: child) }
                } else if name.count == 64, name.allSatisfy({ "0123456789abcdef".contains($0) }), !ids.contains(name) {
                    try manager.removeItem(at: child)
                }
            }
            // Old TXT catalog revisions may still be held by readers in this
            // process. A freshly-created worker at app startup can safely prune
            // revisions that the persisted index no longer references; doing it
            // inline during rebuild could delete a chapter still being paged.
            for book in books where book.format == .txt {
                let liveRevisions = Set(book.chapters.compactMap { chapter -> String? in
                    let revision = chapter.path.split(separator: "/", omittingEmptySubsequences: true).first.map(String.init)
                    return revision?.hasPrefix("catalog-") == true ? revision : nil
                })
                let contents = directory(book.id).appendingPathComponent("contents", isDirectory: true)
                for child in (try? manager.contentsOfDirectory(at: contents, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
                    let name = child.lastPathComponent
                    guard name.hasPrefix("catalog-"), !liveRevisions.contains(name) else { continue }
                    LocalBookCatalogRevisionLeaseRegistry.shared.removeIfUnleased(bookID: book.id, revision: name) {
                        try? manager.removeItem(at: child)
                    }
                }
            }
            recovered = true
        }
        cachedBooks = books
        return books
    }

    /// 只在进度比 library.json 里记的更新时才覆盖（两次写入之间被杀时以较新的为准）。
    static func applying(_ progress: [String: StoredProgress], to books: [LocalBook]) -> [LocalBook] {
        guard !progress.isEmpty else { return books }
        return books.map { book in
            guard let stored = progress[book.id], stored.lastReadAt > (book.lastReadAt ?? .distantPast) else { return book }
            var book = book
            book.chapterIndex = stored.chapterIndex
            book.progression = stored.progression
            book.lastReadAt = stored.lastReadAt
            book.lastResourcePath = stored.lastResourcePath
            book.textOffset = stored.textOffset
            book.comicPageOffset = stored.comicPageOffset
            return book
        }
    }

    private func save(_ books: [LocalBook]) throws {
        try JSONEncoder().encode(books).write(to: index, options: .atomic)
        cachedBooks = books
        // books 来自 load()，已含全部进度；进度文件留着也只会被判为不比书库新。
        pendingProgress.removeAll()
        try? manager.removeItem(at: progressIndex)
    }

    func importFile(_ url: URL, forBackupRestore: Bool = false, consumeTemporaryFile: Bool = false) throws -> [LocalBook] {
        try Task.checkCancellation()
        var books = try load()
        guard let format = LocalBook.Format(rawValue: url.pathExtension.lowercased()) else {
            throw LocalBookImportError.invalid("请选择 PDF、EPUB 或 TXT 文件。")
        }
        let staging = rootURL.appendingPathComponent(".import-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        let original = staging.appendingPathComponent("original." + format.rawValue)
        if consumeTemporaryFile {
            // Wi-Fi transfers and backup restores already own a private staging file.
            try Self.validateOriginal(at: url)
            try manager.moveItem(at: url, to: original)
        } else {
            var coordinationError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readable in
                do {
                    try Self.validateOriginal(at: readable)
                    try manager.copyItem(at: readable, to: original)
                } catch { copyError = error }
            }
            if let coordinationError { throw coordinationError }
            if let copyError { throw copyError }
        }
        try Self.validateOriginal(at: original)
        let id = try Self.fileIdentifier(at: original)
        if books.contains(where: { $0.id == id }) { return books }
        let title = url.deletingPathExtension().lastPathComponent
        var book: LocalBook
        switch format {
        case .pdf:
            guard let pdf = PDFDocument(url: original), !pdf.isLocked, pdf.pageCount > 0 else {
                throw LocalBookImportError.invalid("PDF 损坏或需要密码解锁，请先解锁后导入。")
            }
            let metadata = pdf.documentAttributes ?? [:]
            book = LocalBook(id: id, title: (metadata[PDFDocumentAttribute.titleAttribute] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? title,
                             author: metadata[PDFDocumentAttribute.authorAttribute] as? String ?? "", format: .pdf, chapters: [], navigation: [], coverPath: nil, importedAt: Date(),
                             pdfPageCount: pdf.pageCount)
        case .epub:
            let resources = staging.appendingPathComponent("contents", isDirectory: true)
            try manager.createDirectory(at: resources, withIntermediateDirectories: true)
            try LibArchiveReader.shared.extractPublication(archivePath: original.path, to: resources,
                                                          maximumBytes: 2 * Int64(LocalBook.maximumImportBytes))
            let publication = try EPUBPublicationParser.parse(at: resources, fallbackTitle: title)
            book = LocalBook(id: id, title: publication.title, author: publication.author, format: .epub,
                             chapters: publication.chapters, navigation: publication.navigation, coverPath: publication.cover.map { "contents/" + $0 }, importedAt: Date())
        case .txt:
            let defaultRule = forBackupRestore ? nil : LocalTXTChapterDefaults.current
            let catalog = try LocalTXTChapterCatalog.build(
                from: original,
                writingTo: staging,
                pattern: defaultRule?.pattern ?? Self.defaultTXTChapterPattern,
                replacement: defaultRule?.replacement ?? ""
            )
            book = LocalBook(id: id, title: title, author: "", format: .txt, chapters: catalog.chapters, navigation: [], coverPath: nil, importedAt: Date())
            book.txtChapterPattern = defaultRule?.pattern
            book.txtChapterTitleReplacement = defaultRule?.replacement
        }
        try Task.checkCancellation()
        let destination = directory(id)
        // Recover a directory left behind by an interrupted catalogue write.
        if manager.fileExists(atPath: destination.path) { try manager.removeItem(at: destination) }
        try manager.moveItem(at: staging, to: destination)
        book.pendingArchiveRestore = forBackupRestore ? true : nil
        if !forBackupRestore {
            book.groupID = BookshelfCustomGroups.activeCustomGroupID()
        }
        books.insert(book, at: 0)
        do { try save(books) }
        catch { try? manager.removeItem(at: destination); throw error }
        return books
    }

    private static func validateOriginal(at url: URL) throws {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= LocalBook.maximumImportBytes else {
            throw LocalBookImportError.invalid("请选择非空且不超过 1 GB 的书籍文件。")
        }
    }

    private static func fileIdentifier(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while try autoreleasepool(invoking: {
            try Task.checkCancellation()
            guard let chunk = try handle.read(upToCount: 1_024 * 1_024), !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            return true
        }) {
            // Release temporary NSData objects before reading the next block.
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func completeArchiveRestore(id: String) throws -> [LocalBook] {
        var books = try load()
        guard let index = books.firstIndex(where: { $0.id == id }) else { throw LocalBookImportError.invalid("书籍不存在。") }
        books[index].pendingArchiveRestore = nil
        try save(books)
        return books
    }

    /// Discard an interrupted archive import without touching SQLite sidecars;
    /// the next archive attempt must be allowed to replace its incomplete file.
    func discardIncompleteArchiveRestore(id: String) throws -> [LocalBook] {
        var books = try load()
        guard let index = books.firstIndex(where: { $0.id == id }),
              books[index].pendingArchiveRestore == true else { return books }
        let directory = directory(id)
        let trash = rootURL.appendingPathComponent(".discard-" + id)
        let exists = manager.fileExists(atPath: directory.path)
        if exists { try manager.moveItem(at: directory, to: trash) }
        books.remove(at: index)
        do { try save(books) }
        catch {
            if exists { try? manager.moveItem(at: trash, to: directory) }
            throw error
        }
        if exists { try? manager.removeItem(at: trash) }
        return books
    }

    func restoreArchiveProgress(id: String, chapter: Int, progression: Double, resourcePath: String?, textOffset: Int?, comicPageOffset: Double?, savedAt: Date?) throws -> [LocalBook] {
        let books = try load()
        if let localDate = books.first(where: { $0.id == id })?.lastReadAt, localDate > (savedAt ?? .distantPast) {
            return books
        }
        return try updateProgress(id: id, chapter: chapter, progression: progression, resourcePath: resourcePath, textOffset: textOffset, comicPageOffset: comicPageOffset)
    }

    func updateProgress(id: String, chapter: Int, progression: Double, resourcePath: String?, textOffset: Int?, comicPageOffset: Double? = nil) throws -> [LocalBook] {
        var books = try load()
        if let i = books.firstIndex(where: { $0.id == id }) {
            let stored = StoredProgress(
                chapterIndex: max(0, chapter),
                progression: progression.isFinite ? min(max(progression, 0), 1) : 0,
                lastReadAt: max(Date(), (books[i].lastReadAt ?? .distantPast).addingTimeInterval(0.001)),
                lastResourcePath: resourcePath,
                textOffset: textOffset.map { max(0, $0) },
                comicPageOffset: comicPageOffset.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
            )
            var pending = pendingProgress
            pending[id] = stored
            try progressWriter(JSONEncoder().encode(pending), progressIndex)
            pendingProgress = pending
            books = Self.applying([id: stored], to: books)
            cachedBooks = books
        }
        return books
    }

    func edit(id: String, title: String, coverData: Data?, removeCustomCover: Bool) throws -> [LocalBook] {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw LocalBookImportError.invalid("书名不能为空。") }
        var books = try load()
        guard let i = books.firstIndex(where: { $0.id == id }) else { throw LocalBookImportError.invalid("书籍已不存在。") }
        let oldCover = books[i].customCoverPath
        var createdURL: URL?
        books[i].title = title
        if let coverData {
            let data = try BookCoverImage.prepare(coverData)
            let name = "custom-cover-" + UUID().uuidString + ".jpg"
            let url = directory(id).appendingPathComponent(name)
            try data.write(to: url, options: .atomic)
            books[i].customCoverPath = name
            createdURL = url
        } else if removeCustomCover {
            books[i].customCoverPath = nil
        }
        do { try save(books) }
        catch { if let createdURL { try? manager.removeItem(at: createdURL) }; throw error }
        if oldCover != books[i].customCoverPath, let oldCover,
           oldCover.hasPrefix("custom-cover-"), oldCover == (oldCover as NSString).lastPathComponent {
            try? manager.removeItem(at: directory(id).appendingPathComponent(oldCover))
        }
        return books
    }

    func move(id: String, toGroupID groupID: String?) throws -> [LocalBook] {
        try move(ids: [id], toGroupID: groupID)
    }

    func move(ids: Set<String>, toGroupID groupID: String?) throws -> [LocalBook] {
        var books = try load()
        let indices = books.indices.filter { ids.contains(books[$0].id) }
        guard indices.count == ids.count else {
            throw LocalBookImportError.invalid("书籍已不存在。")
        }
        let normalized = BookshelfCustomGroups.resolvedGroupID(groupID, validGroupIDs: nil)
        let changed = indices.filter { books[$0].groupID != normalized }
        guard !changed.isEmpty else { return books }
        for index in changed { books[index].groupID = normalized }
        try save(books)
        return books
    }

    func clearGroupID(_ groupID: String) throws -> [LocalBook] {
        var books = try load()
        var changed = false
        for index in books.indices where books[index].groupID == groupID {
            books[index].groupID = nil
            changed = true
        }
        guard changed else { return books }
        try save(books)
        return books
    }

    func remove(id: String) throws -> [LocalBook] {
        var books = try load()
        guard books.contains(where: { $0.id == id }) else { return books }
        let directory = directory(id)
        let trash = rootURL.appendingPathComponent(".delete-" + id)
        let exists = manager.fileExists(atPath: directory.path)
        if exists { try manager.moveItem(at: directory, to: trash) }
        books.removeAll { $0.id == id }
        do { try save(books) }
        catch { if exists { try? manager.moveItem(at: trash, to: directory) }; throw error }
        if exists { try? manager.removeItem(at: trash) }
        return books
    }

    static func decodeText(_ data: Data) throws -> String {
        try LocalTextEncodingDecoder.decodeText(data)
    }

    /// 改用 Big5 至少要命中这么多个常用字/中文标点。
    static var minimumBig5Evidence: Int { LocalTextEncodingDecoder.minimumBig5Evidence }

    /// 前 20000 个非空白字符里，常用汉字（简繁两套）与全角标点的个数与占比。
    static func commonChineseStats(_ text: String) -> (hits: Int, ratio: Double) {
        LocalTextEncodingDecoder.commonChineseStats(text)
    }

    func previewTXTChapters(id: String, pattern: String, replacement: String = "") throws -> [LocalBook.Chapter] {
        let books = try load()
        guard let book = books.first(where: { $0.id == id }), book.format == .txt else {
            throw LocalBookImportError.invalid("只有 TXT 书籍支持重新识别章节标题。")
        }
        let original = directory(id).appendingPathComponent("original.txt")
        return try LocalTXTChapterCatalog.build(from: original, pattern: pattern, replacement: replacement,
                                                requireMatches: true).chapters
    }

    func rebuildTXTChapters(id: String, pattern: String, replacement: String = "") async throws -> [LocalBook] {
        guard let book = try load().first(where: { $0.id == id }), book.format == .txt else {
            throw LocalBookImportError.invalid("只有 TXT 书籍支持重新识别章节标题。")
        }
        let root = directory(id)
        let revision = "catalog-" + UUID().uuidString
        let generated = root.appendingPathComponent("contents/" + revision, isDirectory: true)
        do {
            let oldReader = LocalBookPublicationReader(book: book, directoryURL: root, retainCatalogLeases: false)
            let oldIndex = min(max(0, book.chapterIndex), max(0, book.chapters.count - 1))
            let oldText = try await oldReader.chapter(at: oldIndex).text as NSString
            let oldOffset = min(max(book.textOffset ?? Int(Double(oldText.length) * book.progression), 0), oldText.length)
            let quote = oldText.substring(with: oldText.rangeOfComposedCharacterSequences(for: NSRange(location: oldOffset, length: min(48, oldText.length - oldOffset))))
            let prefix = ReadAloudAnchor.makePrefix(offset: oldOffset, in: oldText as String)
            let previousOffset = book.chapters[oldIndex].sourceUTF16Offset.map { $0 + oldOffset }
            let anchor = LocalTXTChapterCatalog.ReadingAnchor(line: quote.components(separatedBy: "\n").first ?? "",
                                                             prefix: prefix, expectedOffset: previousOffset ?? 0)
            let catalog = try LocalTXTChapterCatalog.build(from: root.appendingPathComponent("original.txt"), writingTo: root,
                                                          subdirectory: revision, pattern: pattern, replacement: replacement,
                                                          requireMatches: true, readingAnchor: anchor)
            let chapters = catalog.chapters
            let fraction = (Double(oldIndex) + book.progression) / Double(book.chapters.count)
            let absolute = catalog.restoredAnchorOffset ?? previousOffset ?? Int(Double(catalog.sourceUTF16Length) * fraction)
            var target = chapters.lastIndex(where: { ($0.sourceUTF16Offset ?? 0) <= absolute }) ?? 0
            var updated = book
            updated.chapters = chapters; updated.navigation = []; updated.txtChapterPattern = pattern
            let reader = LocalBookPublicationReader(book: updated, directoryURL: root, retainCatalogLeases: false)
            var targetText = try await reader.chapter(at: target).text as NSString
            var offset = min(max(absolute - (chapters[target].sourceUTF16Offset ?? 0), 0), targetText.length)
            if !quote.isEmpty {
                let nearby = max(0, target - 2)...min(chapters.count - 1, target + 2)
                for candidate in [target] + nearby.filter({ $0 != target }) {
                    let candidateText = try await reader.chapter(at: candidate).text as NSString
                    let match = candidateText.range(of: quote)
                    if match.location != NSNotFound {
                        target = candidate; targetText = candidateText
                        let hint = max(absolute - (chapters[candidate].sourceUTF16Offset ?? 0), 0)
                        offset = ReadAloudAnchor.locate(offset: hint, anchor: quote, prefix: prefix, in: candidateText as String).offset
                        break
                    }
                }
            }
            try Task.checkCancellation()
            var latest = try load()
            guard let index = latest.firstIndex(where: { $0.id == id }), latest[index].chapters == book.chapters else {
                throw LocalBookImportError.invalid("本书已删除或目录已变化，请重新打开后重试。")
            }
            // Retain metadata edits and use new resource paths only after all
            // generation/parsing succeeded. Old readers can finish safely.
            updated = latest[index]
            updated.chapters = chapters; updated.navigation = []; updated.txtChapterPattern = pattern
            updated.txtChapterTitleReplacement = replacement.isEmpty ? nil : replacement
            updated.chapterIndex = target; updated.textOffset = offset
            updated.progression = Double(offset) / Double(max(targetText.length, 1))
            updated.lastResourcePath = chapters[target].path
            latest[index] = updated
            try save(latest)
            // Keep the prior generation for any reader that captured the old
            // LocalBook snapshot before this index swap. A new worker prunes
            // unreferenced revisions during its one-time startup recovery.
            return latest
        } catch {
            try? manager.removeItem(at: generated)
            throw error
        }
    }

    /// Rebuild every TXT book with the global default rule. Each rebuild keeps
    /// its own safest-effort reading anchor; a failure stops the batch so a
    /// bad rule cannot churn through the whole library.
    func rebuildAllTXTChapters(pattern: String, replacement: String) async throws -> Int {
        let ids = try load().filter { $0.format == .txt }.map(\.id)
        var count = 0
        for id in ids {
            try Task.checkCancellation()
            _ = try await rebuildTXTChapters(id: id, pattern: pattern, replacement: replacement)
            count += 1
        }
        return count
    }
}

@MainActor
final class LocalBookLibrary: ObservableObject {
    var onReadingChange: (() -> Void)?
    @Published private(set) var books: [LocalBook] = [] {
        didSet { onReadingChange?() }
    }
    @Published private(set) var isImporting = false
    @Published var errorMessage: String?
    /// 第一次读本地书架完成前为 false，书架据此显示占位而不是空状态。
    @Published private(set) var hasLoadedOnce = false
    private let worker: LocalBookLibraryWorker
    private var activeImports = 0
    /// 书库目录：默认 Application Support/LocalBooks；测试注入临时目录。
    let rootURL: URL

    init(rootURL: URL = LocalBookFiles.root, progressWriter: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }) {
        self.rootURL = rootURL
        worker = LocalBookLibraryWorker(rootURL: rootURL, progressWriter: progressWriter)
    }

    func load() async {
        defer { hasLoadedOnce = true }
        do { books = try await worker.load() }
        catch { errorMessage = "本地书架读取失败：\(error.localizedDescription)" }
    }
    func importFile(_ url: URL, forBackupRestore: Bool = false, consumeTemporaryFile: Bool = false) async throws {
        activeImports += 1
        isImporting = true
        defer {
            activeImports -= 1
            if activeImports == 0 { isImporting = false }
        }
        books = try await worker.importFile(url, forBackupRestore: forBackupRestore, consumeTemporaryFile: consumeTemporaryFile)
    }
    func lastReadBook() async throws -> LocalBook? { try await worker.lastReadBook() }
    func snapshotForBackup() async throws -> [LocalBook] { try await worker.load() }
    func discardIncompleteArchiveRestore(id: String) async throws {
        books = try await worker.discardIncompleteArchiveRestore(id: id)
    }
    func exportBackup(to directory: URL, premiumGate: PremiumGate? = nil) async throws -> URL {
        try await PremiumBackupAccess.requireExport(using: premiumGate)
        let books = try await snapshotForBackup()
        // The low-level archive writer omits missing originals so it can be
        // used for intentionally filtered sets. The whole-library UI export
        // must fail closed instead of reporting a successful but incomplete ZIP.
        for book in books {
            let original = rootURL.appendingPathComponent(book.id, isDirectory: true)
                .appendingPathComponent(LocalBookArchive.originalName(book))
            do {
                guard try ICloudBackupPackage.regularFileSize(original) > 0 else {
                    throw LocalBookArchiveError.invalid("本地书籍原件为空：\(book.title)")
                }
            } catch {
                throw LocalBookArchiveError.invalid("本地书籍原件不可用，未创建不完整备份：\(book.title)")
            }
        }
        let root = rootURL
        let exported = try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            return try LocalBookArchive.export(books: books, root: root, to: directory, requireAllOriginals: true)
        }.value
        do {
            try await PremiumBackupAccess.requireExport(using: premiumGate)
            return exported
        } catch {
            try? FileManager.default.removeItem(at: exported)
            throw error
        }
    }
    func completeArchiveRestore(id: String) async throws { books = try await worker.completeArchiveRestore(id: id) }
    func saveRestoredProgress(id: String, chapter: Int, progression: Double, resourcePath: String?, textOffset: Int?, comicPageOffset: Double?, savedAt: Date? = nil) async throws {
        books = try await worker.restoreArchiveProgress(id: id, chapter: chapter, progression: progression, resourcePath: resourcePath, textOffset: textOffset, comicPageOffset: comicPageOffset, savedAt: savedAt)
    }
    func saveProgress(id: String, chapter: Int, progression: Double, resourcePath: String? = nil, textOffset: Int? = nil, comicPageOffset: Double? = nil, refreshShelf: Bool = false) async {
        do {
            let updated = try await worker.updateProgress(id: id, chapter: chapter, progression: progression, resourcePath: resourcePath, textOffset: textOffset, comicPageOffset: comicPageOffset)
            if refreshShelf { books = updated } else { onReadingChange?() }
        }
        catch { errorMessage = "阅读进度保存失败：\(error.localizedDescription)" }
    }
    func edit(id: String, title: String, coverData: Data?, removeCustomCover: Bool) async throws {
        books = try await worker.edit(id: id, title: title, coverData: coverData, removeCustomCover: removeCustomCover)
    }
    func move(id: String, toGroupID groupID: String?) async throws {
        books = try await worker.move(id: id, toGroupID: groupID)
    }
    func move(ids: Set<String>, toGroupID groupID: String?) async throws {
        books = try await worker.move(ids: ids, toGroupID: groupID)
    }
    func clearGroupID(_ groupID: String) async throws {
        books = try await worker.clearGroupID(groupID)
    }
    func previewTXTChapters(id: String, pattern: String, replacement: String = "") async throws -> [LocalBook.Chapter] {
        try await worker.previewTXTChapters(id: id, pattern: pattern, replacement: replacement)
    }
    func rebuildTXTChapters(id: String, pattern: String, replacement: String = "") async throws {
        books = try await worker.rebuildTXTChapters(id: id, pattern: pattern, replacement: replacement)
    }

    func rebuildAllTXTChapters(pattern: String, replacement: String = "") async throws -> Int {
        do {
            let count = try await worker.rebuildAllTXTChapters(pattern: pattern, replacement: replacement)
            books = try await worker.load()
            return count
        } catch {
            // Earlier books in the batch may have been committed before a
            // later one failed; reload so the shelf does not show stale paths.
            books = (try? await worker.load()) ?? books
            throw error
        }
    }
    @discardableResult func remove(_ book: LocalBook) async -> Bool {
        do { books = try await worker.remove(id: book.id); return true }
        catch { errorMessage = "本地书籍删除失败：\(error.localizedDescription)"; return false }
    }
}
