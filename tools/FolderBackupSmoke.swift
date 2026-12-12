// Standalone macOS runner test. Use the app's real package, coordinated file access and folder I/O.
import Foundation

// No reader UI, library database or real books are needed for these storage tests.
struct LocalBook: Codable { let id: String }
enum LocalBookArchive { static let maximumArchiveBytes: Int64 = 4_000_000_000 }

@main
struct FolderBackupSmoke {
    static func expectRejection(_ operation: () throws -> Void) {
        do { try operation() } catch { return }
        fatalError("Expected the invalid operation to be refused")
    }

    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mtsk-folder-test-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("Backups", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let unrelated = folder.appendingPathComponent("notes.txt")
        try Data("unrelated".utf8).write(to: unrelated)
        let payload = Data("{\"version\":1}".utf8)
        let books = root.appendingPathComponent("books.zip")
        let bookData = Data(repeating: 65, count: 400_000)
        try bookData.write(to: books)
        for withBooks in [false, true] {
            let snapshot = try ICloudBackupPackage.create(data: payload, booksArchive: withBooks ? books : nil, in: root)
            try FolderBackupIO.publish(snapshot, in: folder)
            let records = try FolderBackupIO.scan(folder)
            precondition(records.count == 1 && records[0].id == snapshot.lastPathComponent)
            let record = records[0]
            let valid = try FolderBackupIO.hasValidSnapshot(record, in: folder, coordinator: CoordinatedBackupAccess())
            precondition(valid)
            let target = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: target, withIntermediateDirectories: false)
            let copy = try FolderBackupIO.localCopy(of: record, in: folder, to: target, coordinator: CoordinatedBackupAccess())
            let manifest = try ICloudBackupPackage.validate(copy)
            let restored = try Data(contentsOf: copy.appendingPathComponent(ICloudBackupPackage.dataName))
            precondition(restored == payload && (manifest.files[ICloudBackupPackage.booksName] != nil) == withBooks)
            if withBooks {
                let restoredBooks = try Data(contentsOf: copy.appendingPathComponent(ICloudBackupPackage.booksName))
                precondition(restoredBooks == bookData)
            }
            let extra = record.url.appendingPathComponent("unrelated.txt")
            try Data([1]).write(to: extra)
            expectRejection { try FolderBackupIO.delete(record, in: folder) }
            precondition(fm.fileExists(atPath: extra.path))
            try fm.removeItem(at: extra)
            let source = record.url.appendingPathComponent(ICloudBackupPackage.dataName)
            try Data(repeating: 0, count: payload.count).write(to: source)
            let damaged = try FolderBackupIO.hasValidSnapshot(record, in: folder, coordinator: CoordinatedBackupAccess())
            precondition(!damaged)
            let badTarget = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: badTarget, withIntermediateDirectories: false)
            expectRejection {
                _ = try FolderBackupIO.localCopy(of: record, in: folder, to: badTarget, coordinator: CoordinatedBackupAccess())
            }
            try payload.write(to: source)
            try FolderBackupIO.delete(record, in: folder)
            let remaining = try FolderBackupIO.scan(folder)
            precondition(remaining.isEmpty && fm.fileExists(atPath: unrelated.path))
        }
        print("Folder backup I/O passed for data-only and book snapshots, corruption and deletion checks")
    }
}
