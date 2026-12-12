import Foundation

extension SQLiteSourceRepository {
    /// Backup is lossless or fails explicitly. Execution/list fetches intentionally
    /// tolerate unreadable rows; a complete backup must never reuse their cache.
    func fetchAllForBackup() async throws -> [StoredSource] {
        let rows = try await database.query("SELECT * FROM sources ORDER BY custom_order ASC, weight ASC;")
        let task = Task.detached(priority: .utility) {
            var sources: [StoredSource] = []
            sources.reserveCapacity(rows.count)
            for row in rows {
                try Task.checkCancellation()
                do { sources.append(try Self.decodeStoredSourceRow(row)) }
                catch {
                    throw ReaderError.storageFailure("书源“\(row.string("alias"))”的已存规则无法读取，未生成不完整的备份。\(error.localizedDescription)")
                }
            }
            return sources
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }
}
