import Foundation

/// Serializes backup work for one durable application database. BackgroundTasks
/// constructs fresh view models, so per-instance `isSyncingBackup` alone cannot
/// prevent duplicate uploads or overlapping restores.
@MainActor
final class BackupOperationCoordinator {
    private static var coordinators: [ObjectIdentifier: BackupOperationCoordinator] = [:]
    private weak var database: Database?

    private init(database: Database) {
        self.database = database
    }

    static func shared(for sourceRepository: SQLiteSourceRepository) -> BackupOperationCoordinator {
        let key = ObjectIdentifier(sourceRepository.database)
        if let existing = coordinators[key], existing.database === sourceRepository.database { return existing }
        coordinators = coordinators.filter { $0.value.database != nil }
        let created = BackupOperationCoordinator(database: sourceRepository.database)
        coordinators[key] = created
        return created
    }

    private var owner: UUID?

    func acquire() -> UUID? {
        guard owner == nil else { return nil }
        let token = UUID()
        owner = token
        return token
    }

    func owns(_ token: UUID) -> Bool { owner == token }
    func canAcquireExcluding(_ token: UUID) -> Bool { owner == nil || owner == token }

    func release(_ token: UUID) {
        guard owner == token else { return }
        owner = nil
    }

    var canAcquire: Bool { owner == nil }
}
