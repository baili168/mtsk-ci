import Foundation

/// Changes only structured identity fields. URLs, quote text and opaque extraJSON stay untouched.
/// The aliases come from the repository's atomic restore operation, never from a speculative lookup.
struct BackupRestoreIdentityMap {
    let aliases: [String: String]
    private let prefixes: [(old: String, target: String)]

    init(aliases: [String: String]) {
        self.aliases = aliases
        self.prefixes = aliases.filter { $0.key != $0.value }.map { (old: $0.key, target: $0.value) }
            .sorted { $0.old.count > $1.old.count }
    }

    func reference(_ value: String) -> String {
        guard !LocalBookReadAloudSource.isLocalBookID(value) else { return value }
        for (old, target) in prefixes where value.hasPrefix(old + "::") {
            return target + value.dropFirst(old.count)
        }
        return value
    }

    private func remap<T: Codable>(_ value: T) throws -> T {
        func visit(_ node: Any) -> Any {
            if let array = node as? [Any] { return array.map(visit) }
            guard let object = node as? [String: Any] else { return node }
            return object.mapValues { visit($0) }.reduce(into: [String: Any]()) { result, pair in
                if let text = pair.value as? String {
                    switch pair.key {
                    case "sourceID": result[pair.key] = aliases[text] ?? text
                    case "bookID", "chapterID": result[pair.key] = reference(text)
                    default: result[pair.key] = text
                    }
                } else { result[pair.key] = pair.value }
            }
        }
        let encoded = try JSONEncoder().encode(value)
        let mapped = visit(try JSONSerialization.jsonObject(with: encoded))
        return try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: mapped))
    }

    func package(_ package: BackupPackage) throws -> BackupPackage {
        let sources = package.sources.map { source -> StoredSource in
            let alias = aliases[source.alias] ?? source.alias
            return StoredSource(alias: alias, rawJSON: source.rawJSON, importedAt: source.importedAt,
                updatedAt: source.updatedAt, source: source.source,
                normalized: SourceNormalizer().normalize(alias: alias, source: source.source))
        }
        let progress = newest(try remap(package.readingProgress), key: \.bookID, date: \.updatedAt)
        let data = try package.bookData.map { data in
            BackupBookData(
                comicProgress: newest(try remap(data.comicProgress), key: \.bookID, date: \.updatedAt),
                readAloudProgress: newest(try remap(data.readAloudProgress), key: \.bookID, date: \.updatedAt),
                bookmarks: newest(try remap(data.bookmarks), key: \.id, date: \.updatedAt),
                bookExtras: newest(try remap(data.bookExtras), key: \.bookID, date: \.lastCheckTime),
                annotations: newest(try remap(data.annotations), key: \.id, date: \.updatedAt))
        }
        return BackupPackage(version: package.version, exportedAt: package.exportedAt, category: package.category,
            sources: sources, readingProgress: progress, searchHistory: package.searchHistory,
            settings: package.settings, bookData: data, localBookAnnotations: package.localBookAnnotations,
            subscriptions: package.subscriptions,
            retainedBookIDs: package.retainedBookIDs.map { Array(Set($0.map(reference))).sorted() })
    }

    /// Decisions refer to the IDs shown before restore. Carry them over to the stored IDs too.
    func decisions(_ input: [String: WebDAVRestoreRecordDecision]) throws -> [String: WebDAVRestoreRecordDecision] {
        var result: [String: WebDAVRestoreRecordDecision] = [:]
        for (key, value) in input.sorted(by: { $0.key < $1.key }) {
            let mapped: String
            if key.hasPrefix("source::") {
                let old = String(key.dropFirst("source::".count))
                mapped = "source::" + (aliases[old] ?? old)
            } else if let prefix = ["bookshelf::", "readingHistory::"].first(where: { key.hasPrefix($0) }) {
                mapped = prefix + reference(String(key.dropFirst(prefix.count)))
            } else { mapped = key }
            // Two backup aliases may resolve to one actual book. Explicit protection wins:
            // never turn a user's Skip/Keep Local into a write because another alias says Use Remote.
            func rank(_ choice: WebDAVRestoreRecordDecision) -> Int {
                switch choice { case .skip: return 3; case .keepLocal: return 2; case .useRemote: return 1; case .useGlobal: return 0 }
            }
            if let existing = result[mapped], rank(existing) >= rank(value) { continue }
            result[mapped] = value
        }
        return result
    }

    static func matchingSource(_ incoming: StoredSource, in local: [StoredSource]) -> StoredSource? {
        let native = SourceRuntimeEngine.isNativeXiangse(incoming.normalized.ruleEngine)
        let incomingURL = incoming.source.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        return local.first { candidate in
            let candidateNative = SourceRuntimeEngine.isNativeXiangse(candidate.normalized.ruleEngine)
            if native { return candidateNative && candidate.alias == incoming.alias }
            if incomingURL.isEmpty { return !candidateNative && candidate.alias == incoming.alias }
            return !candidateNative && candidate.source.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines) == incomingURL
        }
    }

    private func newest<T>(_ input: [T], key: KeyPath<T, String>, date: KeyPath<T, Date>) -> [T] {
        var indices: [String: Int] = [:]
        var output: [T] = []
        for value in input {
            let id = value[keyPath: key]
            if let index = indices[id] {
                if value[keyPath: date] > output[index][keyPath: date] { output[index] = value }
            } else { indices[id] = output.count; output.append(value) }
        }
        return output
    }
}
