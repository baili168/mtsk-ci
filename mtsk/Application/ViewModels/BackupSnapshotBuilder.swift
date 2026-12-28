import Foundation

/// Shared full-backup snapshot entry point for local, folder and iCloud
/// controllers. The builder deliberately owns only the snapshot creation; the
/// destination stores remain responsible for writing/reading their files.
@MainActor
struct BackupSnapshotBuilder {
    let makeViewModel: () -> MeViewModel

    func build(localBooks: [LocalBook], forICloud: Bool = true,
               operationAlreadyClaimed: Bool = false) async throws -> BackupExportArtifact {
        try await makeViewModel().exportBackupData(localBooks: localBooks, forICloud: forICloud,
                                                   operationAlreadyClaimed: operationAlreadyClaimed)
    }
}
