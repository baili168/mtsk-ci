import Foundation

/// Capture an external document before waiting for the receiving scene. The
/// original URL can be a short-lived file-provider grant, not a permanent path.
final class SharedSourceDocument {
    let original: URL
    private let copy: Task<Snapshot, Error>

    private final class Snapshot: Sendable {
        let url: URL
        let kind: ExternalFileImportKind
        init(url: URL, kind: ExternalFileImportKind) { self.url = url; self.kind = kind }
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    static func accepts(_ url: URL) -> Bool {
        url.isFileURL && ["json", "xbs", "js"].contains(url.pathExtension.lowercased())
    }

    init(_ url: URL, didAccess: Bool) {
        original = url
        copy = Task.detached(priority: .userInitiated) {
            defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
            guard Self.accepts(url) else { throw CocoaError(.fileReadUnsupportedScheme) }
            let access = CoordinatedBackupAccess()
            let deadline = Task {
                do { try await Task.sleep(nanoseconds: 30_000_000_000) } catch { return }
                access.expireIfWaiting()
            }
            defer { deadline.cancel() }
            let target = FileManager.default.temporaryDirectory.appendingPathComponent("shared-source-\(UUID())")
                .appendingPathExtension(url.pathExtension.lowercased())
            do {
                try await withTaskCancellationHandler {
                    try access.coordinate(url) { readable in
                        // Files may vend a read-only file with provider-owned
                        // metadata. Copy its bytes only, keeping the original
                        // extension even when the coordinated URL is opaque.
                        try Self.stageRegularFile(readable, at: target)
                    }
                } onCancel: { access.cancel() }
                try Task.checkCancellation()
                guard let kind = ExternalFileImportKind(fileURL: target) else { throw CocoaError(.fileReadCorruptFile) }
                return Snapshot(url: target, kind: kind)
            } catch {
                try? FileManager.default.removeItem(at: target)
                throw error
            }
        }
    }

    private static func stageRegularFile(_ source: URL, at target: URL) throws {
        let size = try ICloudBackupPackage.regularFileSize(source)
        guard size > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try Data().write(to: target, options: .withoutOverwriting)
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        var remaining = size
        while remaining > 0 {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: min(remaining, 256 * 1024)),
                  !chunk.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            try output.write(contentsOf: chunk)
            remaining -= chunk.count
        }
        guard try input.read(upToCount: 1)?.isEmpty != false,
              try ICloudBackupPackage.regularFileSize(target) == size else { throw CocoaError(.fileReadCorruptFile) }
    }

    @MainActor func sourceURL(routeOther: @MainActor (URL, ExternalFileImportKind) async -> Void) async throws -> URL? {
        let snapshot = try await copy.value
        try Task.checkCancellation()
        if snapshot.kind == .source { return snapshot.url }
        await routeOther(snapshot.url, snapshot.kind)
        return nil
    }

    deinit { copy.cancel() }
}
