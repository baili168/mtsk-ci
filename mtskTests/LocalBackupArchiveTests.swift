import Foundation
import XCTest
@testable import mtsk

final class LocalBackupArchiveTests: XCTestCase {
    private let payload = Data(#"{"version":1,"sources":[]}"#.utf8)

    func testDataOnlyAndArbitraryBookBytesRoundTripWithChecksums() throws {
        try withRoot { root in
            for includeBooks in [false, true] {
                let parent = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
                let bookURL = parent.appendingPathComponent("books-input.zip")
                // Deliberately not a book ZIP: the outer format preserves bytes and leaves inner validation to restore.
                let books = Data((0..<1_100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
                try books.write(to: bookURL)
                let package = try ICloudBackupPackage.create(data: payload, booksArchive: includeBooks ? bookURL : nil, in: parent)
                let output = parent.appendingPathComponent("backup." + LocalBackupArchive.fileExtension)
                try LocalBackupArchive.create(package: package, to: output)
                let destination = parent.appendingPathComponent("restored", isDirectory: true)
                XCTAssertEqual(try LocalBackupArchive.extract(archive: output, to: destination), destination)
                let manifest = try ICloudBackupPackage.validate(destination)
                XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(ICloudBackupPackage.dataName)), payload)
                XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: destination.path)),
                               includeBooks ? ["snapshot.json", "data.mtskbackup", "localbooks.zip"] : ["snapshot.json", "data.mtskbackup"])
                XCTAssertEqual(manifest.files[ICloudBackupPackage.dataName], try ICloudBackupPackage.digest(package.appendingPathComponent(ICloudBackupPackage.dataName), limit: Int64(ICloudBackupPackage.maximumDataBytes)))
                if includeBooks {
                    XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(ICloudBackupPackage.booksName)), books)
                    XCTAssertEqual(manifest.files[ICloudBackupPackage.booksName], try ICloudBackupPackage.digest(bookURL, limit: LocalBookArchive.maximumArchiveBytes))
                }
            }
        }
    }

    func testCorruptionTruncationAndManifestMismatchLeaveNoPartialDirectory() throws {
        try withRoot { root in
            let package = try ICloudBackupPackage.create(data: payload, booksArchive: nil, in: root)
            let archive = root.appendingPathComponent("good.mtskfull")
            try LocalBackupArchive.create(package: package, to: archive)
            let original = try Data(contentsOf: archive)
            var corrupt = original
            let nameLength = Int(corrupt.le16(26))
            corrupt[30 + nameLength] ^= 1
            for (index, bytes) in [corrupt, Data(original.dropLast()), Data(original.prefix(original.count / 2))].enumerated() {
                let bad = root.appendingPathComponent("bad-\(index).mtskfull")
                try bytes.write(to: bad)
                let directory = root.appendingPathComponent("failed-\(index)", isDirectory: true)
                XCTAssertThrowsError(try LocalBackupArchive.extract(archive: bad, to: directory))
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
            }
            // Rebuild a ZIP with correct ZIP CRCs but stale SHA256 values in snapshot.json.
            let data = package.appendingPathComponent(ICloudBackupPackage.dataName)
            try Data("different payload".utf8).write(to: data)
            let mismatch = root.appendingPathComponent("mismatch.mtskfull")
            try rawArchive(mismatch, package: package, extra: nil)
            let destination = root.appendingPathComponent("mismatch-output", isDirectory: true)
            XCTAssertThrowsError(try LocalBackupArchive.extract(archive: mismatch, to: destination))
            XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        }
    }

    func testUnknownTraversalDuplicateDirectoryAndSymlinkEntriesAreRejected() throws {
        try withRoot { root in
            let package = try ICloudBackupPackage.create(data: payload, booksArchive: nil, in: root)
            for (index, name) in ["unexpected.txt", "../outside", "./data.mtskbackup", "data.mtskbackup", "folder/"].enumerated() {
                let archive = root.appendingPathComponent("extra-\(index).mtskfull")
                try rawArchive(archive, package: package, extra: name)
                let destination = root.appendingPathComponent("out-\(index)")
                XCTAssertThrowsError(try LocalBackupArchive.extract(archive: archive, to: destination))
                XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            }
            let archive = root.appendingPathComponent("symlink.mtskfull")
            try rawArchive(archive, package: package, extra: nil)
            var bytes = try Data(contentsOf: archive)
            let eocd = bytes.count - 22
            let central = Int(bytes.le32(eocd + 16))
            bytes.set32(UInt32(0o120777) << 16, at: central + 38)
            try bytes.write(to: archive)
            let output = root.appendingPathComponent("link-output")
            XCTAssertThrowsError(try LocalBackupArchive.extract(archive: archive, to: output))
            XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("outside").path))
        }
    }

    func testOversizedDataHeaderAndCompressedVariantAreRejectedBeforeExtraction() throws {
        try withRoot { root in
            let package = try ICloudBackupPackage.create(data: payload, booksArchive: nil, in: root)
            let archive = root.appendingPathComponent("input.mtskfull")
            try LocalBackupArchive.create(package: package, to: archive)
            let original = try Data(contentsOf: archive)
            let start = Int(original.le32(original.count - 22 + 16))
            var central = start
            while String(data: original[(central + 46)..<(central + 46 + Int(original.le16(central + 28)))], encoding: .utf8) != ICloudBackupPackage.dataName {
                central += 46 + Int(original.le16(central + 28))
            }
            var oversized = original
            oversized.set32(UInt32(ICloudBackupPackage.maximumDataBytes + 1), at: central + 20)
            oversized.set32(UInt32(ICloudBackupPackage.maximumDataBytes + 1), at: central + 24)
            var compressed = original
            compressed[central + 10] = 8
            for (index, bytes) in [oversized, compressed].enumerated() {
                let bad = root.appendingPathComponent("variant-\(index).mtskfull")
                let destination = root.appendingPathComponent("variant-output-\(index)")
                try bytes.write(to: bad)
                XCTAssertThrowsError(try LocalBackupArchive.extract(archive: bad, to: destination))
                XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
            }
        }
    }

    func testNoOverwriteAndInvalidSourceDoNotRemoveExistingOutput() throws {
        try withRoot { root in
            let package = try ICloudBackupPackage.create(data: payload, booksArchive: nil, in: root)
            let archive = root.appendingPathComponent("snapshot.mtskfull")
            let sentinel = Data("keep existing".utf8)
            try sentinel.write(to: archive)
            XCTAssertThrowsError(try LocalBackupArchive.create(package: package, to: archive))
            XCTAssertEqual(try Data(contentsOf: archive), sentinel)
            let good = root.appendingPathComponent("good.mtskfull")
            try LocalBackupArchive.create(package: package, to: good)
            let directory = root.appendingPathComponent("existing", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
            let preserved = directory.appendingPathComponent("keep.txt")
            try sentinel.write(to: preserved)
            XCTAssertThrowsError(try LocalBackupArchive.extract(archive: good, to: directory))
            XCTAssertEqual(try Data(contentsOf: preserved), sentinel)
            let afterConflict = try FileManager.default.contentsOfDirectory(atPath: root.path)
            XCTAssertFalse(afterConflict.contains { $0.hasSuffix(".partial") },
                           "A destination conflict must clean its staging directory")
            try sentinel.write(to: package.appendingPathComponent("unknown"))
            let invalid = root.appendingPathComponent("invalid.mtskfull")
            XCTAssertThrowsError(try LocalBackupArchive.create(package: package, to: invalid))
            XCTAssertFalse(FileManager.default.fileExists(atPath: invalid.path))
            let children = try FileManager.default.contentsOfDirectory(atPath: root.path)
            XCTAssertFalse(children.contains { $0.hasSuffix(".partial") })
        }
    }

    func testCancelledCreateAndExtractDoNotPublishOrOverwrite() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let package = try ICloudBackupPackage.create(data: payload, booksArchive: nil, in: root)
        let good = root.appendingPathComponent("good.mtskfull")
        try LocalBackupArchive.create(package: package, to: good)
        let cancelledOutput = root.appendingPathComponent("cancelled.mtskfull")
        let directory = root.appendingPathComponent("cancelled-output", isDirectory: true)
        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            XCTAssertThrowsError(try LocalBackupArchive.create(package: package, to: cancelledOutput)) { XCTAssertTrue($0 is CancellationError) }
            XCTAssertThrowsError(try LocalBackupArchive.extract(archive: good, to: directory)) { XCTAssertTrue($0 is CancellationError) }
        }
        try await task.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: cancelledOutput.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertNoThrow(try ICloudBackupPackage.validate(package))
    }

    private func rawArchive(_ output: URL, package: URL, extra: String?) throws {
        var zip = try StoredZipWriter(url: output)
        for name in [ICloudBackupPackage.manifestName, ICloudBackupPackage.dataName] {
            try zip.add(name: name, file: package.appendingPathComponent(name))
        }
        if let extra { try zip.add(name: extra, data: Data([1])) }
        try zip.finish()
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("full-backup-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    private func withRoot(_ operation: (URL) throws -> Void) throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try operation(root)
    }
}

private extension Data {
    func le16(_ offset: Int) -> UInt16 { UInt16(self[offset]) | UInt16(self[offset + 1]) << 8 }
    func le32(_ offset: Int) -> UInt32 { UInt32(le16(offset)) | UInt32(le16(offset + 2)) << 16 }
    mutating func set32(_ value: UInt32, at offset: Int) {
        for i in 0..<4 { self[offset + i] = UInt8(truncatingIfNeeded: value >> (i * 8)) }
    }
}
