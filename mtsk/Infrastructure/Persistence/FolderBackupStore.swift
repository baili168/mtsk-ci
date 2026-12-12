#if SELF_SIGNED_FULL_ACCESS
import Foundation
import Combine

enum FolderBackupError: LocalizedError {
    case chooseFolder, accessLost, changed

    var errorDescription: String? {
        switch self {
        case .chooseFolder: return "请先选择备份文件夹。"
        case .accessLost: return "无法访问备份文件夹，请在“文件”中确认它可用并重新选择。"
        case .changed: return "备份文件夹或快照已更改，请刷新列表后重试。"
        }
    }
}

/// The picker supplies a security-scoped directory. Retain only its bookmark between operations.
@MainActor
final class FolderBackupStore: ObservableObject {
    private struct Grant: Codable, Sendable {
        let id: UUID
        let name: String
        let bookmark: Data
    }

    private static let grantKey = "folder.backup.grant"
    private let defaults: UserDefaults
    private var grant: Grant?
    private var cancelAccess: (() -> Void)?
    private var generation = 0
    @Published private(set) var folderName: String?
    @Published private(set) var records: [ICloudBackupRecord] = []
    @Published private(set) var isSearching = false

    // The controller keys its snapshot history by destination, including across app launches.
    var accountID: String? { grant.map { "folder-\($0.id.uuidString)" } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.grantKey),
           let saved = try? JSONDecoder().decode(Grant.self, from: data) {
            grant = saved
            folderName = saved.name
        }
    }

    func selectFolder(_ url: URL) async throws {
        let (selection, snapshots) = try await access { coordinator in
            let bookmark = try Self.withScope(url) {
                try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            }
            // Check that the saved grant can reopen the same directory before replacing the old one.
            let reopened = try Self.resolve(bookmark)
            return try Self.withScope(reopened) {
                guard reopened.resolvingSymlinksInPath().standardizedFileURL.path == url.resolvingSymlinksInPath().standardizedFileURL.path else {
                    throw FolderBackupError.changed
                }
                let snapshots = try FolderBackupIO.scan(reopened, coordinator: coordinator)
                return (Grant(id: UUID(), name: reopened.lastPathComponent, bookmark: bookmark), snapshots)
            }
        }
        // Only an explicit choice can grant access. Neither restores nor a stale bookmark can replace it.
        defaults.set(try JSONEncoder().encode(selection), forKey: Self.grantKey)
        grant = selection
        records = snapshots
        folderName = selection.name
    }

    func forgetFolder() {
        disconnect()
        defaults.removeObject(forKey: Self.grantKey)
        grant = nil
        folderName = nil
    }

    func disconnect() {
        generation += 1
        cancelAccess?()
        cancelAccess = nil
        records = []
        isSearching = false
    }

    func connect() async throws {
        guard grant != nil else { return }
        records = try await withFolder { folder, coordinator in
            try FolderBackupIO.scan(folder, coordinator: coordinator)
        }
    }

    func publish(_ package: URL) async throws {
        let record = try await withFolder { folder, coordinator in
            try FolderBackupIO.publish(package, in: folder, coordinator: coordinator)
        }
        records.insert(record, at: 0)
    }

    func hasValidSnapshot(_ record: ICloudBackupRecord) async throws -> Bool {
        guard records.contains(record) else { return false }
        return try await withFolder { folder, coordinator in
            try FolderBackupIO.hasValidSnapshot(record, in: folder, coordinator: coordinator)
        }
    }

    func localCopy(of record: ICloudBackupRecord, to parent: URL) async throws -> URL {
        guard records.contains(record) else { throw FolderBackupError.changed }
        return try await withFolder { folder, coordinator in
            try FolderBackupIO.localCopy(of: record, in: folder, to: parent, coordinator: coordinator)
        }
    }

    func delete(_ record: ICloudBackupRecord) async throws {
        guard records.contains(record) else { throw FolderBackupError.changed }
        try await withFolder { folder, coordinator in
            try FolderBackupIO.delete(record, in: folder, coordinator: coordinator)
        }
        records.removeAll { $0.id == record.id }
    }

    private func withFolder<T: Sendable>(_ operation: @escaping @Sendable (URL, CoordinatedBackupAccess) throws -> T) async throws -> T {
        guard let grant else { throw FolderBackupError.chooseFolder }
        return try await access { coordinator in
            let folder = try Self.resolve(grant.bookmark)
            return try Self.withScope(folder) { try operation(folder, coordinator) }
        }
    }

    private nonisolated static func resolve(_ bookmark: Data) throws -> URL {
        var stale = false
        guard let folder = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil,
                                    bookmarkDataIsStale: &stale), !stale else { throw FolderBackupError.accessLost }
        return folder
    }

    private nonisolated static func withScope<T>(_ folder: URL, perform: () throws -> T) throws -> T {
        guard folder.isFileURL, folder.startAccessingSecurityScopedResource() else { throw FolderBackupError.accessLost }
        defer { folder.stopAccessingSecurityScopedResource() }
        try Task.checkCancellation()
        return try perform()
    }

    private func access<T: Sendable>(_ operation: @escaping @Sendable (CoordinatedBackupAccess) throws -> T) async throws -> T {
        guard cancelAccess == nil else { throw ICloudBackupError.busy }
        let expected = generation
        let coordinator = CoordinatedBackupAccess()
        let work = Task.detached(priority: .utility) { try operation(coordinator) }
        let deadline = Task {
            do { try await Task.sleep(nanoseconds: 120_000_000_000) } catch { return }
            coordinator.expireIfWaiting()
        }
        cancelAccess = { work.cancel(); coordinator.cancel() }
        isSearching = true
        defer {
            deadline.cancel()
            if generation == expected { cancelAccess = nil; isSearching = false }
        }
        let value = try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
            coordinator.cancel()
        }
        guard generation == expected else { throw FolderBackupError.changed }
        return value
    }
}

/// Operations run off the main actor while the caller holds the picker grant.
enum FolderBackupIO {
    private static func requireDirectory(_ url: URL) throws {
        guard url.isFileURL, try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw ICloudBackupError.invalid }
    }

    private static func isSnapshotName(_ name: String) -> Bool {
        let suffix = "." + ICloudBackupPackage.fileExtension
        for prefix in ["mtsk-data-", "mtsk-books-"] where name.hasPrefix(prefix) && name.hasSuffix(suffix) {
            let id = String(name.dropFirst(prefix.count).dropLast(suffix.count))
            return UUID(uuidString: id)?.uuidString == id
        }
        return false
    }

    private static func isDirectChild(_ url: URL, of folder: URL) -> Bool {
        // A file coordinator may return /private/var/... for a picker URL under /var/....
        // Resolve the parent only so the snapshot itself must still pass the live directory check.
        url.isFileURL && url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
            == folder.resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func snapshot(at package: URL, in folder: URL) throws -> ICloudBackupRecord {
        let name = package.lastPathComponent
        guard isSnapshotName(name), isDirectChild(package, of: folder) else { throw ICloudBackupError.invalid }
        try requireDirectory(package)
        let manifest = try ICloudBackupPackage.readManifest(package)
        let expected = Set(ICloudBackupPackage.uploadPayloadNames(packageName: name))
        guard Set(manifest.files.keys).union([ICloudBackupPackage.manifestName]) == expected else { throw ICloudBackupError.invalid }
        // The destination may be a third-party file provider. A local write says nothing about cloud upload.
        return ICloudBackupRecord(url: package, modifiedAt: manifest.createdAt, isUploaded: false, uploadError: nil)
    }

    private static func requireRecord(_ record: ICloudBackupRecord, in folder: URL) throws -> URL {
        try requireDirectory(folder)
        guard isSnapshotName(record.id) else { throw ICloudBackupError.invalid }
        let url = folder.appendingPathComponent(record.id, isDirectory: true)
        guard isDirectChild(record.url, of: folder) else { throw FolderBackupError.changed }
        try requireDirectory(url)
        return url
    }

    private static func checkIdentity(_ record: ICloudBackupRecord, at url: URL, in folder: URL) throws {
        let current = try snapshot(at: url, in: folder)
        guard current.id == record.id, current.modifiedAt == record.modifiedAt else { throw FolderBackupError.changed }
    }

    static func scan(_ folder: URL, coordinator: CoordinatedBackupAccess = CoordinatedBackupAccess()) throws -> [ICloudBackupRecord] {
        try requireDirectory(folder)
        return try coordinator.coordinate(folder) { root in
            try requireDirectory(root)
            let children = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            var records: [ICloudBackupRecord] = []
            for child in children where isSnapshotName(child.lastPathComponent) {
                try Task.checkCancellation()
                // Avoid reading every book archive to list snapshots. Revalidate all payload digests on use.
                if let record = try? snapshot(at: child, in: root) { records.append(record) }
            }
            try Task.checkCancellation()
            return records.sorted { $0.modifiedAt > $1.modifiedAt }
        }
    }

    @discardableResult
    static func publish(_ package: URL, in folder: URL, coordinator: CoordinatedBackupAccess = CoordinatedBackupAccess()) throws -> ICloudBackupRecord {
        let source = try snapshot(at: package, in: package.deletingLastPathComponent())
        try requireDirectory(folder)
        return try coordinator.coordinate(folder, writing: []) { root in
            try requireDirectory(root)
            let manager = FileManager.default
            let destination = root.appendingPathComponent(source.id, isDirectory: true)
            let staging = root.appendingPathComponent(".mtsk-\(UUID().uuidString).partial", isDirectory: true)
            try manager.createDirectory(at: staging, withIntermediateDirectories: false)
            var moved = false
            defer { if !moved { try? manager.removeItem(at: staging) } }
            for name in ICloudBackupPackage.uploadPayloadNames(packageName: source.id) {
                try Task.checkCancellation()
                let file = package.appendingPathComponent(name)
                _ = try ICloudBackupPackage.regularFileSize(file)
                try manager.copyItem(at: file, to: staging.appendingPathComponent(name))
            }
            _ = try ICloudBackupPackage.validate(staging)
            try Task.checkCancellation()
            try manager.moveItem(at: staging, to: destination)
            moved = true
            return ICloudBackupRecord(url: destination, modifiedAt: source.modifiedAt, isUploaded: false, uploadError: nil)
        }
    }

    static func hasValidSnapshot(_ record: ICloudBackupRecord, in folder: URL, coordinator: CoordinatedBackupAccess) throws -> Bool {
        let source = try requireRecord(record, in: folder)
        return try coordinator.coordinate(source) { url in
            try checkIdentity(record, at: url, in: folder)
            do {
                _ = try ICloudBackupPackage.validate(url)
                return true
            } catch ICloudBackupError.invalid {
                return false
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return false
            }
        }
    }

    static func localCopy(of record: ICloudBackupRecord, in folder: URL, to parent: URL,
                          coordinator: CoordinatedBackupAccess = CoordinatedBackupAccess()) throws -> URL {
        let source = try requireRecord(record, in: folder)
        let destination = parent.appendingPathComponent(record.id, isDirectory: true)
        try coordinator.copy(from: source, to: destination) { url in
            try checkIdentity(record, at: url, in: folder)
        }
        _ = try ICloudBackupPackage.validate(destination)
        return destination
    }

    static func delete(_ record: ICloudBackupRecord, in folder: URL, coordinator: CoordinatedBackupAccess = CoordinatedBackupAccess()) throws {
        let source = try requireRecord(record, in: folder)
        try coordinator.coordinate(source, writing: .forDeleting) { url in
            try checkIdentity(record, at: url, in: folder)
            let manager = FileManager.default
            let children = try manager.contentsOfDirectory(atPath: url.path)
            guard Set(children) == Set(ICloudBackupPackage.uploadPayloadNames(packageName: record.id)) else { throw ICloudBackupError.invalid }
            _ = try ICloudBackupPackage.validate(url)
            try Task.checkCancellation()
            try manager.removeItem(at: url)
        }
    }
}
#endif
