import Foundation

/// One immutable window of preview lookups. The commit path must re-resolve each
/// identity because earlier selections can change the aliases available to later ones.
struct SourceImportPreviewLookup: Sendable {
    enum Key: Hashable, Sendable {
        case alias(String), url(String)
    }

    let keys: Set<Key>
    let hits: [Key: StoredSource]
}

/// Optional fast path. Repositories without it retain their normal lookup behavior.
protocol SourceImportPreviewReading: SourceRepositoryProtocol {
    func lookupForImportPreview(_ keys: Set<SourceImportPreviewLookup.Key>) async throws -> SourceImportPreviewLookup
}

enum SourceImportCommitResult: Sendable {
    case inserted, updated, unchanged, skipped
}

/// Import identity allocation must be serialized with its write, not only with the final upsert.
/// Explicit source edits intentionally continue using the separate upsert contract.
protocol SourceImportCommitting: SourceRepositoryProtocol {
    func commitImportedSource(preferredAlias: String, source: BookSource, rawJSON: String,
                              isNativeXBS: Bool, selectedAliases: Set<String>?,
                              subscription: SourceSubscriptionImport?) async throws -> SourceImportCommitResult
}

enum SourceRestorePolicy: Sendable {
    case keepNewer, localWins, remoteWins, skip
}

struct SourceRestoreResult: Sendable {
    let alias: String
    let didWrite: Bool
    let matchedExisting: Bool
}

extension SQLiteSourceRepository: SourceImportPreviewReading {
    func lookupForImportPreview(_ keys: Set<SourceImportPreviewLookup.Key>) async throws -> SourceImportPreviewLookup {
        typealias Key = SourceImportPreviewLookup.Key
        guard !keys.isEmpty else { return SourceImportPreviewLookup(keys: [], hits: [:]) }
        try Task.checkCancellation()
        let ordered = Array(keys)
        var bindings: [SQLiteValue] = []
        let values = ordered.enumerated().map { index, key -> String in
            switch key {
            case .alias(let value):
                bindings.append(.text(value))
                return "(\(index), ?, 0)"
            case .url(let value):
                bindings.append(.text(value))
                return "(\(index), ?, 1)"
            }
        }.joined(separator: ",")
        // Alias allocation checks only real aliases/IDs. A different source URL equal to
        // an alias does not reserve that alias; URL identities are handled by the URL key.
        let rows = try await database.query("""
            WITH wanted(position, value, by_url) AS (VALUES \(values))
            SELECT w.position AS lookup_position, s.* FROM wanted w JOIN sources s ON s.id =
              CASE WHEN w.by_url THEN
                (SELECT id FROM sources WHERE book_source_url = w.value LIMIT 1)
              ELSE
                (SELECT id FROM sources WHERE alias = w.value OR id = w.value LIMIT 1)
              END;
            """, bindings: bindings)
        return try await Self.decodeImportPreviewRows(rows, ordered: ordered, keys: keys)
    }

    private static func decodeImportPreviewRows(
        _ rows: [[String: SQLiteValue]], ordered: [SourceImportPreviewLookup.Key],
        keys: Set<SourceImportPreviewLookup.Key>
    ) async throws -> SourceImportPreviewLookup {
        var decoded: [String: StoredSource] = [:]
        var hits: [SourceImportPreviewLookup.Key: StoredSource] = [:]
        for row in rows {
            try Task.checkCancellation()
            let key = ordered[Int(row.integer("lookup_position"))]
            let id = row.string("id")
            if decoded[id] == nil { decoded[id] = try decodeStoredSourceRow(row) }
            hits[key] = decoded[id]
        }
        return SourceImportPreviewLookup(keys: keys, hits: hits)
    }
}
