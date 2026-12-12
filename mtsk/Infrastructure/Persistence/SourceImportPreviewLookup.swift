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
        // Preserve the two fetchSource LIMIT 1 predicates, including legacy IDs and URL aliases.
        // Each key costs a single binding; the importer bounds this to 128 per request.
        let rows = try await database.query("""
            WITH wanted(position, value, by_url) AS (VALUES \(values))
            SELECT w.position AS lookup_position, s.* FROM wanted w JOIN sources s ON s.id =
              CASE WHEN w.by_url THEN
                (SELECT id FROM sources WHERE book_source_url = w.value OR source_url = w.value LIMIT 1)
              ELSE
                (SELECT id FROM sources WHERE alias = w.value OR id = w.value
                    OR book_source_url = w.value OR source_url = w.value LIMIT 1)
              END;
            """, bindings: bindings)
        // Never pin the repository actor during the two JSON decodes per hit.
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
            if decoded[id] == nil { decoded[id] = try? decodeStoredSourceRow(row) }
            hits[key] = decoded[id]
        }
        return SourceImportPreviewLookup(keys: keys, hits: hits)
    }
}
