import Foundation

/// Process-local serialization for backup work issued by independent controllers
/// and MeViewModels. BackgroundTasks constructs fresh view models, so per-instance
/// `isSyncingBackup` alone cannot prevent duplicate uploads or overlapping restores.
@MainActor
final class BackupOperationCoordinator {
    private static let processWide = BackupOperationCoordinator()

    static func shared(for _: SQLiteSourceRepository) -> BackupOperationCoordinator { processWide }

    private var owner: UUID?

    func acquire() -> UUID? {
        guard owner == nil else { return nil }
        let token = UUID()
        owner = token
        return token
    }

    func release(_ token: UUID) {
        guard owner == token else { return }
        owner = nil
    }

    var canAcquire: Bool { owner == nil }
}
