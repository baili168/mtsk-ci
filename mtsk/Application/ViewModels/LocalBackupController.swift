import Foundation
import Combine
import LibArchiveKit

extension Notification.Name {
    static let portableBackupDidRestore = Notification.Name("portableBackupDidRestore")
}

struct LocalBackupRecord: Identifiable, Equatable, Sendable {
    let id: String
    let url: URL
    let date: Date
    let sizeBytes: Int64
}

struct LocalBackupRestoreSummary: Identifiable, Equatable, Sendable {
    let id: UUID
    let createdAt: Date
    let sourceCount: Int
    let shelfCount: Int
    let noteCount: Int
    let booksCount: Int
    let bookmarkCount: Int
    let settingsCount: Int
    let includesBooks: Bool
}

/// Owns local snapshots only. Access to user-picked files lasts only while making a private validated copy.
@MainActor
final class LocalBackupController: ObservableObject {
    nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("mtsk/LocalBackups", isDirectory: true)
    }
    @Published private(set) var records: [LocalBackupRecord] = []
    @Published private(set) var isWorking = false
    @Published private(set) var pendingRestore: LocalBackupRestoreSummary?
    @Published var message: String?

    private let library: LocalBookLibrary
    private let makeViewModel: () -> MeViewModel
    private lazy var snapshotBuilder = BackupSnapshotBuilder(makeViewModel: makeViewModel)
    let directory: URL
    private let defaults: UserDefaults
    private let annotationRepository: SQLiteBookAnnotationRepository?
    private var prepared: Prepared?

    private struct Prepared {
        let root: URL
        let package: URL
        let data: BackupPackage
        let books: [LocalBook]
        let summary: LocalBackupRestoreSummary
    }

    init(library: LocalBookLibrary, makeViewModel: @escaping () -> MeViewModel,
         directory: URL = LocalBackupController.defaultDirectory, defaults: UserDefaults = .standard,
         annotationRepository: SQLiteBookAnnotationRepository? = nil) {
        self.library = library
        self.makeViewModel = makeViewModel
        self.directory = directory
        self.defaults = defaults
        self.annotationRepository = annotationRepository
    }

    @discardableResult
    func create(includeBooks: Bool) async throws -> LocalBackupRecord {
        try begin()
        defer { isWorking = false }
        do {
            let books = try await library.snapshotForBackup()
            let included = includeBooks ? books : []
            guard !included.contains(where: { $0.pendingArchiveRestore == true }) else {
                throw LocalBookArchiveError.invalid("本地书库仍有未完成的恢复，请先完成恢复后再备份。")
            }
            let artifact = try await snapshotBuilder.build(localBooks: books, forICloud: true)
            let root = library.rootURL
            let directory = directory
            let record = try await run {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let token = UUID().uuidString
                let staging = directory.appendingPathComponent(".creating-" + token, isDirectory: true)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
                defer { try? FileManager.default.removeItem(at: staging) }
                try Self.requireOriginals(included, root: root)
                let bookArchive = included.isEmpty ? nil : try LocalBookArchive.export(books: included, root: root, to: staging)
                try Self.requireOriginals(included, root: root)
                if let bookArchive {
                    let checked = try Self.validateBooks(bookArchive, in: staging.appendingPathComponent("checked-books"))
                    guard Set(checked.map(\.id)) == Set(included.map(\.id)) else { throw ICloudBackupError.invalid }
                }
                let package = try ICloudBackupPackage.create(data: artifact.data, booksArchive: bookArchive, in: staging)
                let filename = "mtsk-\(Int(Date().timeIntervalSince1970))-\(token).mtskfull"
                let temporary = staging.appendingPathComponent(filename)
                try LocalBackupArchive.create(package: package, to: temporary)
                try Task.checkCancellation()
                let destination = directory.appendingPathComponent(filename)
                try FileManager.default.moveItem(at: temporary, to: destination)
                return try Self.record(destination)
            }
            defaults.set(record.date, forKey: "local.backup.lastCreated")
            records = try await run { try Self.loadSnapshots(directory) }
            message = "本地备份已创建。可导出到“文件”保存。"
            return record
        } catch {
            message = "创建备份失败：\(error.localizedDescription)"
            throw error
        }
    }

    func refresh() async throws {
        try begin()
        defer { isWorking = false }
        let directory = directory
        do { records = try await run { try Self.loadSnapshots(directory) } }
        catch { message = error.localizedDescription; throw error }
    }

    func delete(_ record: LocalBackupRecord) async throws {
        try begin()
        defer { isWorking = false }
        let directory = directory
        guard records.contains(record) else { throw ICloudBackupError.invalid }
        do {
            try await run {
                let expected = directory.appendingPathComponent(record.id).standardizedFileURL
                guard record.url.standardizedFileURL == expected, Self.ownedName(record.id) else { throw ICloudBackupError.invalid }
                let current = try Self.record(expected)
                guard current.sizeBytes == record.sizeBytes, current.date == record.date else { throw ICloudBackupError.invalid }
                try FileManager.default.removeItem(at: expected)
            }
            records.removeAll { $0.id == record.id }
            message = "已删除所选本地备份。"
        } catch { message = error.localizedDescription; throw error }
    }

    @discardableResult
    func prepareRestore(url: URL) async throws -> LocalBackupRestoreSummary {
        try begin()
        defer { isWorking = false }
        clearPrepared()
        let ext = url.pathExtension.lowercased()
        guard url.isFileURL, ext == LocalBackupArchive.fileExtension || ext == "mtskbackup" else {
            let reason = "请选择 .mtskfull 完整备份或 .mtskbackup 全量数据。分类备份请在“分类备份与 WebDAV”中恢复。"
            message = reason
            throw LocalBookArchiveError.invalid(reason)
        }
        message = nil
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let coordinator = CoordinatedBackupAccess()
        let deadline = Task {
            do { try await Task.sleep(nanoseconds: 120_000_000_000) } catch { return }
            coordinator.expireIfWaiting()
        }
        defer { deadline.cancel() }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("mtsk-prepare-\(UUID())", isDirectory: true)
        do {
            let value = try await run(coordinator: coordinator) {
                try Task.checkCancellation()
                try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
                do {
                    let package = try coordinator.coordinate(url) { archive in
                        if ext == "mtskbackup" {
                            // Older data-only exports have no archive. Bound and validate
                            // their data exactly as a full restore, never as a book source.
                            let bytes = try ICloudBackupPackage.readBounded(archive, maximumBytes: ICloudBackupPackage.maximumDataBytes)
                            return try ICloudBackupPackage.create(data: bytes, booksArchive: nil, in: temporary)
                        }
                        return try LocalBackupArchive.extract(archive: archive, to: temporary.appendingPathComponent("package", isDirectory: true))
                    }
                    let manifest = try ICloudBackupPackage.validate(package)
                    let bytes = try ICloudBackupPackage.readBounded(package.appendingPathComponent(ICloudBackupPackage.dataName), maximumBytes: ICloudBackupPackage.maximumDataBytes)
                    let data = try MeViewModel.decodeValidatedICloudBackupOffMainActor(from: bytes)
                    guard data.category == nil else { throw LocalBookArchiveError.invalid("请选择完整备份，分类数据请从高级备份恢复。") }
                    let includesBooks = manifest.files[ICloudBackupPackage.booksName] != nil
                    let books = includesBooks ? try Self.validateBooks(package.appendingPathComponent(ICloudBackupPackage.booksName), in: temporary.appendingPathComponent("books-check")) : []
                    let summary = LocalBackupRestoreSummary(id: UUID(), createdAt: ext == "mtskbackup" ? data.exportedAt : manifest.createdAt,
                        sourceCount: data.sources.count, shelfCount: data.readingProgress.filter(\.isInBookshelf).count,
                        noteCount: Set(((data.bookData?.annotations ?? []) + (data.localBookAnnotations ?? [])).map(\.id)).count,
                        booksCount: books.count, bookmarkCount: data.bookData?.bookmarks.count ?? 0,
                        settingsCount: data.settings.count, includesBooks: includesBooks)
                    try Task.checkCancellation()
                    return (package, data, summary, books)
                } catch { try? FileManager.default.removeItem(at: temporary); throw error }
            }
            try Task.checkCancellation()
            prepared = Prepared(root: temporary, package: value.0, data: value.1, books: value.3, summary: value.2)
            pendingRestore = value.2
            message = "备份校验完成，请确认恢复内容。"
            return value.2
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            if Task.isCancelled || error is CancellationError {
                message = "已取消校验，未修改本机数据。"
                throw CancellationError()
            }
            message = "备份校验失败，未修改本机数据：\(error.localizedDescription)"
            throw error
        }
    }

    func confirmRestore() async throws {
        try begin()
        defer { isWorking = false }
        guard let prepared else { throw LocalBookArchiveError.invalid("请先选择并校验备份。") }
        do {
            let package = prepared.package
            // A retained private copy is rechecked immediately before the first library/database mutation.
            try await run { _ = try ICloudBackupPackage.validate(package) }
            var booksResult: LocalBookArchiveRestoreResult?
            if prepared.summary.includesBooks {
                booksResult = try await LocalBookArchive.restore(from: package.appendingPathComponent(ICloudBackupPackage.booksName), into: library)
            }
            let localBooks = try await library.snapshotForBackup()
            let annotations = try await LocalBookAnnotationRestore.remap(
                entries: prepared.data.localBookAnnotations ?? [], archivedBooks: prepared.books,
                restoredBooks: localBooks, root: library.rootURL)
            let data = prepared.data
            let remapped = BackupPackage(version: data.version, exportedAt: data.exportedAt, category: data.category,
                sources: data.sources, readingProgress: data.readingProgress, searchHistory: data.searchHistory,
                settings: data.settings, bookData: data.bookData,
                localBookAnnotations: annotations.entries.isEmpty ? nil : annotations.entries,
                subscriptions: data.subscriptions)
            let model = makeViewModel()
            try await model.restoreICloudBackup(package: remapped, localBooks: localBooks)
            if let annotationRepository {
                for (original, corrected) in zip(data.localBookAnnotations ?? [], annotations.entries) where original != corrected {
                    _ = try await annotationRepository.repairRestoredTXTAnchor(original: original, corrected: corrected)
                }
            }
            var result = model.actionMessage ?? "阅读数据已恢复。"
            if let booksResult {
                result += " 本地书籍恢复 \(booksResult.restored) 本，保留已有 \(booksResult.skippedExisting) 本。"
                if !booksResult.failed.isEmpty {
                    result += " \(booksResult.failed.count) 本未完成，可重试：\(booksResult.failed.prefix(3).joined(separator: "、"))。"
                }
            }
            if annotations.unresolvedCount > 0 {
                result += " \(annotations.unresolvedCount) 条 TXT 笔记无法唯一核对正文，已保留原记录，未猜测划线位置。"
            }
            message = result
            clearPrepared()
            NotificationCenter.default.post(name: .portableBackupDidRestore, object: self)
        } catch {
            message = "恢复未完成，已恢复的数据会保留，可重试：\(error.localizedDescription)"
            throw error
        }
    }

    func cancelRestore() {
        guard !isWorking else { return }
        clearPrepared()
    }

    private func begin() throws {
        guard !isWorking, !library.isImporting else { throw ICloudBackupError.busy }
        isWorking = true
    }

    private func clearPrepared() {
        let old = prepared?.root
        prepared = nil
        pendingRestore = nil
        if let old { Task.detached { try? FileManager.default.removeItem(at: old) } }
    }

    private func run<T: Sendable>(coordinator: CoordinatedBackupAccess? = nil,
                                  _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .userInitiated) { try work() }
        return try await withTaskCancellationHandler { try await task.value } onCancel: {
            task.cancel()
            coordinator?.cancel()
        }
    }

    private nonisolated static func ownedName(_ name: String) -> Bool {
        guard name.hasPrefix("mtsk-"), name.hasSuffix(".mtskfull") else { return false }
        let stem = name.dropFirst(5).dropLast(9)
        guard let split = stem.firstIndex(of: "-") else { return false }
        return Int(stem[..<split]) != nil && UUID(uuidString: String(stem[stem.index(after: split)...])) != nil
    }

    private nonisolated static func record(_ url: URL) throws -> LocalBackupRecord {
        guard ownedName(url.lastPathComponent) else { throw ICloudBackupError.invalid }
        let values = try FileManager.default.attributesOfItem(atPath: url.path)
        guard values[.type] as? FileAttributeType == .typeRegular,
              let bytes = values[.size] as? NSNumber, bytes.int64Value > 0,
              let date = values[.modificationDate] as? Date else { throw ICloudBackupError.invalid }
        return LocalBackupRecord(id: url.lastPathComponent, url: url, date: date, sizeBytes: bytes.int64Value)
    }

    private nonisolated static func loadSnapshots(_ directory: URL) throws -> [LocalBackupRecord] {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        return files.compactMap { url in
            guard let record = try? record(url),
                  let entries = try? LibArchiveReader.shared.readEntries(archivePath: url.path,
                    limits: LibArchiveLimits(maximumBytes: 64 * 1024, maximumEntryBytes: 64 * 1024, maximumEntries: 3),
                    includeEntry: { $0 == ICloudBackupPackage.manifestName }), entries.count == 1 else { return nil }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let manifest = try? decoder.decode(ICloudBackupPackage.Manifest.self, from: entries[0].data),
                  manifest.version == 1, manifest.files[ICloudBackupPackage.dataName] != nil,
                  Set(manifest.files.keys).isSubset(of: [ICloudBackupPackage.dataName, ICloudBackupPackage.booksName]) else { return nil }
            return record
        }.sorted { $0.date > $1.date }
    }

    private nonisolated static func requireOriginals(_ books: [LocalBook], root: URL) throws {
        for book in books {
            guard book.id.count == 64, book.id.allSatisfy({ "0123456789abcdef".contains($0) }) else { throw ICloudBackupError.invalid }
            let folder = root.appendingPathComponent(book.id, isDirectory: true)
            _ = try ICloudBackupPackage.regularFileSize(folder.appendingPathComponent(LocalBookArchive.originalName(book)))
            if let cover = book.customCoverPath {
                let path = try LocalBookFiles.resource(cover, in: folder)
                _ = try ICloudBackupPackage.regularFileSize(path)
            }
        }
    }

    /// Validate inner filenames and hashes before LocalBookArchive.restore is allowed to import even one book.
    private nonisolated static func validateBooks(_ archive: URL, in staging: URL) throws -> [LocalBook] {
        defer { try? FileManager.default.removeItem(at: staging) }
        try LibArchiveReader.shared.extractPublication(archivePath: archive.path, to: staging,
            maximumBytes: LocalBookArchive.maximumArchiveBytes,
            maximumEntryBytes: max(Int64(LocalBook.maximumImportBytes), Int64(LocalBookArchive.maximumManifestBytes)),
            maximumEntries: LocalBookArchive.maximumBooks * 3 + 1)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let data = try ICloudBackupPackage.readBounded(staging.appendingPathComponent(LocalBookArchive.manifestName), maximumBytes: LocalBookArchive.maximumManifestBytes)
        let manifest = try decoder.decode(LocalBookArchiveManifest.self, from: data)
        guard manifest.version == LocalBookArchiveManifest.currentVersion,
              manifest.exportedAt.timeIntervalSince1970.isFinite,
              manifest.books.count <= LocalBookArchive.maximumBooks,
              Set(manifest.books.map(\.id)).count == manifest.books.count else { throw ICloudBackupError.invalid }
        var files: Set<String> = [LocalBookArchive.manifestName]
        for book in manifest.books {
            try Task.checkCancellation()
            guard book.id.count == 64, book.id.allSatisfy({ "0123456789abcdef".contains($0) }), book.pendingArchiveRestore != true,
                  book.chapterIndex >= 0, book.progression.isFinite, (0...1).contains(book.progression) else { throw ICloudBackupError.invalid }
            // LocalBook resource paths are relative to the book directory;
            // using its contents/ subfolder as the base falsely rejects paths
            // that contain a contents/ prefix or a normalized parent segment.
            let bookRoot = staging.appendingPathComponent("books/\(book.id)", isDirectory: true)
            for chapter in book.chapters + book.navigation { _ = try LocalBookFiles.resource(chapter.path, in: bookRoot) }
            if let path = book.lastResourcePath { _ = try LocalBookFiles.resource(path, in: bookRoot) }
            if let path = book.coverPath { _ = try LocalBookFiles.resource(path, in: staging.appendingPathComponent("books/\(book.id)")) }
            let original = "books/\(book.id)/\(LocalBookArchive.originalName(book))"
            let digest = try ICloudBackupPackage.digest(staging.appendingPathComponent(original), limit: Int64(LocalBook.maximumImportBytes))
            guard digest.bytes > 0, digest.sha256 == book.id else { throw ICloudBackupError.invalid }
            files.insert(original)
            if let cover = book.customCoverPath {
                _ = try LocalBookFiles.resource(cover, in: staging.appendingPathComponent("books/\(book.id)"))
                let filename = (cover as NSString).lastPathComponent
                guard !filename.isEmpty, filename != ".", filename != ".." else { throw ICloudBackupError.invalid }
                let path = "books/\(book.id)/cover/\(filename)"
                guard try ICloudBackupPackage.regularFileSize(staging.appendingPathComponent(path)) <= 20 * 1024 * 1024 else { throw ICloudBackupError.invalid }
                files.insert(path)
            }
        }
        let manager = FileManager.default
        let listed = try LibArchiveReader.shared.listEntryNames(archivePath: archive.path, maximumEntries: LocalBookArchive.maximumBooks * 3 + 1)
        for name in listed {
            if name.hasSuffix("/") { continue }
            guard files.contains(name), manager.fileExists(atPath: staging.appendingPathComponent(name).path) else { throw ICloudBackupError.invalid }
        }
        return manifest.books
    }
}
