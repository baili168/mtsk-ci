import Foundation
import LibArchiveKit

/// The portable full-backup format uses a deliberately small stored ZIP subset.
/// Payloads stay as files: neither export nor import loads the book archive into memory.
enum LocalBackupArchive {
    static let fileExtension = "mtskfull"

    nonisolated static func create(package: URL, to destination: URL) throws {
        try Task.checkCancellation()
        let manager = FileManager.default
        let manifest = try ICloudBackupPackage.validate(package)
        let names = Set(manifest.files.keys).union([ICloudBackupPackage.manifestName])
        guard Set(try manager.contentsOfDirectory(atPath: package.path)) == names else {
            throw ICloudBackupError.invalid
        }
        var total: Int64 = 0
        for name in names {
            let bytes = Int64(try ICloudBackupPackage.regularFileSize(package.appendingPathComponent(name)))
            guard bytes <= limit(for: name) else { throw ICloudBackupError.invalid }
            total += bytes
        }
        guard total <= LocalBookArchive.maximumArchiveBytes else { throw ICloudBackupError.invalid }
        try requireAbsent(destination)
        let parent = destination.deletingLastPathComponent()
        let staging = parent.appendingPathComponent(".mtskfull-\(UUID().uuidString).partial")
        defer { try? manager.removeItem(at: staging) }
        var writer = try StoredZipWriter(url: staging)
        for name in names.sorted() {
            try Task.checkCancellation()
            try writer.add(name: name, file: package.appendingPathComponent(name))
        }
        try writer.finish()
        try Task.checkCancellation()
        // Also catches files changing while the two-pass writer reads them.
        try validateZIP(staging)
        guard try ICloudBackupPackage.validate(package) == manifest,
              Set(try manager.contentsOfDirectory(atPath: package.path)) == names else {
            throw ICloudBackupError.invalid
        }
        try Task.checkCancellation()
        try requireAbsent(destination)
        try manager.moveItem(at: staging, to: destination)
    }

    /// The caller supplies a new directory. Never reuse or remove a pre-existing destination.
    nonisolated static func extract(archive: URL, to directory: URL) throws -> URL {
        try Task.checkCancellation()
        try requireAbsent(directory)
        try validateZIP(archive)
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        var complete = false
        defer { if !complete { try? manager.removeItem(at: directory) } }
        try LibArchiveReader.shared.extractPublication(
            archivePath: archive.path, to: directory,
            maximumBytes: LocalBookArchive.maximumArchiveBytes,
            maximumEntryBytes: LocalBookArchive.maximumArchiveBytes, maximumEntries: 3
        )
        try Task.checkCancellation()
        let manifest = try ICloudBackupPackage.validate(directory)
        let expected = Set(manifest.files.keys).union([ICloudBackupPackage.manifestName])
        guard Set(try manager.contentsOfDirectory(atPath: directory.path)) == expected else {
            throw ICloudBackupError.invalid
        }
        try Task.checkCancellation()
        complete = true
        return directory
    }

    private nonisolated static func requireAbsent(_ url: URL) throws {
        // attributesOfItem sees dangling symlinks too; fileExists alone does not.
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return
        }
        throw CocoaError(.fileWriteFileExists)
    }

    private nonisolated static func limit(for name: String) -> Int64 {
        switch name {
        case ICloudBackupPackage.manifestName: return 64 * 1024
        case ICloudBackupPackage.dataName: return Int64(ICloudBackupPackage.maximumDataBytes)
        case ICloudBackupPackage.booksName: return LocalBookArchive.maximumArchiveBytes
        default: return -1
        }
    }

    /// Admit exactly the stored ZIP emitted by StoredZipWriter: no directories, links,
    /// path aliases, descriptors, encryption, ZIP64, prefixes, suffixes or hidden entries.
    /// Verify actual bytes and CRC with a bounded buffer before the generic extractor runs.
    private nonisolated static func validateZIP(_ url: URL) throws {
        let length = Int64(try ICloudBackupPackage.regularFileSize(url))
        guard length >= 22, length <= LocalBookArchive.maximumArchiveBytes else { throw ICloudBackupError.invalid }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        func read(_ offset: Int64, _ count: Int) throws -> Data {
            guard offset >= 0, count >= 0, offset <= length - Int64(count) else { throw ICloudBackupError.invalid }
            try handle.seek(toOffset: UInt64(offset))
            let data = try handle.read(upToCount: count) ?? Data()
            guard data.count == count else { throw ICloudBackupError.invalid }
            return data
        }
        let end = try read(length - 22, 22)
        guard end.u32(0) == 0x06054b50, end.u16(4) == 0, end.u16(6) == 0,
              end.u16(8) == end.u16(10), (2...3).contains(end.u16(10)), end.u16(20) == 0 else {
            throw ICloudBackupError.invalid
        }
        let centralStart = Int64(end.u32(16))
        let centralSize = Int64(end.u32(12))
        guard centralStart + centralSize == length - 22 else { throw ICloudBackupError.invalid }
        var centralOffset = centralStart
        var localOffset: Int64 = 0
        var total: Int64 = 0
        var names = Set<String>()
        for _ in 0..<Int(end.u16(10)) {
            try Task.checkCancellation()
            let header = try read(centralOffset, 46)
            let nameLength = Int(header.u16(28))
            guard header.u32(0) == 0x02014b50, nameLength > 0, nameLength <= 64,
                  header.u16(30) == 0, header.u16(32) == 0, header.u16(34) == 0,
                  header.u16(10) == 0, header.u16(8) & ~UInt16(0x0800) == 0 else {
                throw ICloudBackupError.invalid
            }
            let nameData = try read(centralOffset + 46, nameLength)
            guard let name = String(data: nameData, encoding: .utf8), limit(for: name) >= 0,
                  names.insert(name).inserted else { throw ICloudBackupError.invalid }
            let mode = (header.u32(38) >> 16) & 0o170000
            guard (mode == 0 || mode == 0o100000), header.u32(38) & 0x10 == 0 else { throw ICloudBackupError.invalid }
            let size = Int64(header.u32(24))
            total += size
            guard size <= limit(for: name), header.u32(20) == header.u32(24),
                  total <= LocalBookArchive.maximumArchiveBytes,
                  Int64(header.u32(42)) == localOffset else { throw ICloudBackupError.invalid }
            let local = try read(localOffset, 30)
            guard local.u32(0) == 0x04034b50, local.u16(6) == header.u16(8), local.u16(8) == 0,
                  local.u32(14) == header.u32(16), local.u32(18) == header.u32(20),
                  local.u32(22) == header.u32(24), local.u16(26) == UInt16(nameLength),
                  local.u16(28) == 0,
                  try read(localOffset + 30, nameLength) == nameData else { throw ICloudBackupError.invalid }
            let body = localOffset + 30 + Int64(nameLength)
            guard body + size <= centralStart else { throw ICloudBackupError.invalid }
            var consumed: Int64 = 0
            var crc = StreamingCRC32()
            while consumed < size {
                try Task.checkCancellation()
                let data = try read(body + consumed, Int(min(256 * 1024, size - consumed)))
                crc.update(data)
                consumed += Int64(data.count)
            }
            guard crc.value == header.u32(16) else { throw ICloudBackupError.invalid }
            localOffset = body + size
            centralOffset += 46 + Int64(nameLength)
        }
        guard localOffset == centralStart, centralOffset == length - 22,
              names.contains(ICloudBackupPackage.manifestName), names.contains(ICloudBackupPackage.dataName) else {
            throw ICloudBackupError.invalid
        }
    }
}

private extension Data {
    func u16(_ offset: Int) -> UInt16 {
        UInt16(self[offset]) | UInt16(self[offset + 1]) << 8
    }
    func u32(_ offset: Int) -> UInt32 {
        UInt32(u16(offset)) | UInt32(u16(offset + 2)) << 16
    }
}
