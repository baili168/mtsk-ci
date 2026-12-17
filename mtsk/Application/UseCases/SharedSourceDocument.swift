import Foundation

/// Capture an external document before waiting for the receiving scene. The
/// original URL can be a short-lived file-provider grant, not a permanent path.
final class SharedSourceDocument {
    let original: URL
    private let copy: Task<Snapshot, Error>
    private let routeOther: @MainActor (URL, ExternalFileImportKind) async -> Void

    private final class Snapshot: Sendable {
        let url: URL
        let kind: ExternalFileImportKind
        init(url: URL, kind: ExternalFileImportKind) { self.url = url; self.kind = kind }
        deinit { try? FileManager.default.removeItem(at: url) }
    }

    static func accepts(_ url: URL) -> Bool {
        url.isFileURL && ["json", "xbs", "js"].contains(url.pathExtension.lowercased())
    }

    init(_ url: URL, didAccess: Bool,
         routeOther: @escaping @MainActor (URL, ExternalFileImportKind) async -> Void) {
        original = url
        self.routeOther = routeOther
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
                        // Keep the original extension: providers can vend a URL with
                        // an opaque name. Never copy a folder, alias or symbolic link.
                        _ = try ICloudBackupPackage.regularFileSize(readable)
                        try FileManager.default.copyItem(at: readable, to: target)
                        _ = try ICloudBackupPackage.regularFileSize(target)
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

    @MainActor func sourceURL() async throws -> URL? {
        let snapshot = try await copy.value
        try Task.checkCancellation()
        if snapshot.kind == .source { return snapshot.url }
        await routeOther(snapshot.url, snapshot.kind)
        return nil
    }

    deinit { copy.cancel() }
}
