import Foundation

/// One downloadable file, not necessarily the entire feed. Each read issues a
/// fresh operation token; UI identity stays stable and never includes the URL.
struct SourceSubscription: Identifiable, Sendable {
    let address: String
    let firstName: String
    fileprivate(set) var customName: String?
    fileprivate var representsMember = false
    var members: [String: String] // stored alias -> native input key, empty for URL-based identity

    let id: UUID
    let feedID: UUID
    /// Applies to bulk checks and updates only. It never controls a book source's enable flag.
    let isEnabled: Bool
    var lastCheckedAt: Date? { status.checked }
    var lastUpdatedAt: Date? { status.updated }
    var lastError: String? { status.error }
    var availableUpdates: Int? { status.available }
    fileprivate var status = CheckStatus()
    fileprivate var bindings: [String: BindingSnapshot] = [:]
    fileprivate var isScoped = false
    fileprivate let checkToken = UUID().uuidString
    fileprivate let commitToken = UUID().uuidString

    fileprivate struct CheckStatus: Sendable {
        var checked: Date?
        var updated: Date?
        var error: String?
        var available: Int?
    }

    fileprivate struct BindingSnapshot: Sendable {
        let name: String
        let revision: String
        let status: CheckStatus
    }

    init(address: String, firstName: String, members: [String: String], id: UUID = UUID(), feedID: UUID = UUID(),
         isEnabled: Bool = true) {
        self.address = address
        self.firstName = firstName
        self.members = members
        self.id = id
        self.feedID = feedID
        self.isEnabled = isEnabled
    }

    func scoped(to alias: String) -> SourceSubscription? {
        guard let key = members[alias] else { return nil }
        let snapshot = bindings[alias]
        var copy = SourceSubscription(address: address, firstName: snapshot?.name ?? firstName,
                                      members: [alias: key], id: id, feedID: feedID, isEnabled: isEnabled)
        // A one-member subscription and that member's settings share the same
        // status scope, but the settings must still show the actual source name.
        copy.representsMember = true
        copy.bindings[alias] = snapshot
        copy.isScoped = isScoped || members.count > 1
        copy.status = copy.isScoped ? (snapshot?.status ?? CheckStatus()) : status
        return copy
    }
    var host: String { URLComponents(string: address)?.host ?? "书源订阅" }

    /// True only for a per-member settings view. A genuine one-member group is
    /// still a feed, so the group review path must not treat it as a member row.
    var isMemberScoped: Bool { representsMember }

    var displayTitle: String { customName ?? automaticTitle }

    /// Never use a signed URL, query item or arbitrary filename as a display name.
    /// A GitHub collection keeps its name even if only one member is installed.
    var automaticTitle: String {
        if representsMember { return firstName }
        if let url = URLComponents(string: address), url.host?.lowercased() == "raw.githubusercontent.com" {
            let parts = url.percentEncodedPath.split(separator: "/")
            if parts.count >= 4 {
                let owner = parts[0], repository = parts[1]
                if url.scheme?.lowercased() == "https", url.port == nil,
                   owner.lowercased() == "baili168", repository.lowercased() == "mtsk-open-source",
                   ["book-sources/subscription.json", "refs/heads/book-sources/subscription.json"]
                    .contains(parts.dropFirst(2).joined(separator: "/")) {
                    return "红笺书源订阅"
                }
                let safe = [owner, repository].allSatisfy { part in
                    part.count <= 100 && part != "." && part != ".." && part.allSatisfy {
                        $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0))
                    }
                }
                if safe { return "\(owner) / \(repository)" }
            }
        }
        let trimmed = firstName.trimmingCharacters(in: .whitespacesAndNewlines)
        return members.count == 1 && !trimmed.isEmpty ? trimmed : host
    }

    static func validCustomName(_ input: String) -> String? {
        let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 64, name.utf8.count <= 512,
              name.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil else { return nil }
        return name
    }

    static func address(for text: String) -> String? {
        guard !text.contains(where: \.isWhitespace), var parts = URLComponents(string: text),
              parts.user == nil, parts.password == nil,
              let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty, !host.contains(where: \.isWhitespace), parts.url != nil else { return nil }
        parts.scheme = scheme
        parts.host = host.lowercased()
        parts.fragment = nil
        // Never round-trip via queryItems: order, repeated items, '+' and percent escapes can be signed.
        return parts.string
    }

    func includes(_ item: SourceImportPreview.Item) -> Bool {
        guard item.status != .new, let key = members[item.alias] else { return false }
        return key.isEmpty || key == item.selectionAlias
    }
}

enum SourceSubscriptionImport: Sendable {
    case subscribe(String)
    case refresh(SourceSubscription)
    case addMissing(SourceSubscription)

    var address: String {
        switch self {
        case .subscribe(let address): return address
        case .refresh(let subscription), .addMissing(let subscription): return subscription.address
        }
    }
}

/// Lightweight, non-authoritative index of subscriptions that have referenced a
/// source. The single binding in `source_subscriptions` remains the active
/// update source; this index powers the “available sources” badge and picker.
enum SourceSubscriptionCandidateStore {
    private static let key = "source.subscription.candidates.v1"

    static func load() -> [String: [String]] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func record(alias: String, address: String) {
        var values = load()
        var addresses = values[alias] ?? []
        if !addresses.contains(address) {
            addresses.append(address)
            values[alias] = addresses
            if let data = try? JSONEncoder().encode(values) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    static func remove(address: String) {
        var values = load()
        for alias in values.keys {
            values[alias]?.removeAll { $0 == address }
            if values[alias]?.isEmpty == true { values.removeValue(forKey: alias) }
        }
        if let data = try? JSONEncoder().encode(values) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    static func addresses(for alias: String) -> [String] {
        load()[alias] ?? []
    }

    static func counts() -> [String: Int] {
        load().mapValues(\.count)
    }
}

extension Database {
    /// Invoked inside the same immediate transaction as the first read/write.
    /// Build 34's flat links have no persistent file ID. Keep them separate;
    /// do not infer ownership for Build 35 from a historical download URL.
    func ensureSourceSubscriptions() throws {
        let columns = try query("PRAGMA table_info(source_feeds)")
        if !columns.isEmpty {
            // Build 35/36: retain file IDs, bindings and the last successful check.
            if !columns.contains(where: { $0.string("name") == "enabled" }) {
                try execute("ALTER TABLE source_feeds ADD COLUMN enabled INTEGER NOT NULL DEFAULT 1")
            }
            if try !query("PRAGMA table_info(source_feed_files)").contains(where: { $0.string("name") == "custom_name" }) {
                try execute("ALTER TABLE source_feed_files ADD COLUMN custom_name TEXT")
            }
            return
        }
        if try query("PRAGMA table_info(source_subscriptions)").contains(where: { $0.string("name") == "address" }) {
            try execute("ALTER TABLE source_subscriptions RENAME TO source_subscriptions_b34")
        }
        try execute("""
            CREATE TABLE source_feeds (
                id TEXT PRIMARY KEY NOT NULL, address TEXT NOT NULL UNIQUE,
                kind TEXT NOT NULL DEFAULT 'direct', enabled INTEGER NOT NULL DEFAULT 1
            )
            """)
        try execute("""
            CREATE TABLE source_feed_files (
                id TEXT PRIMARY KEY NOT NULL, feed_id TEXT NOT NULL REFERENCES source_feeds(id) ON DELETE CASCADE,
                remote_key TEXT NOT NULL, address TEXT NOT NULL, custom_name TEXT,
                checked_at REAL, updated_at REAL, last_error TEXT, available INTEGER,
                UNIQUE(feed_id, remote_key)
            )
            """)
        try execute("""
            CREATE TABLE source_subscriptions (
                source_id TEXT PRIMARY KEY NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
                file_id TEXT NOT NULL REFERENCES source_feed_files(id) ON DELETE CASCADE,
                native_key TEXT NOT NULL, revision TEXT NOT NULL,
                checked_at REAL, updated_at REAL, last_error TEXT, available INTEGER
            )
            """)
        try execute("CREATE INDEX idx_source_subscriptions_file ON source_subscriptions(file_id)")
    }

    func sourceSubscriptions() throws -> [SourceSubscription] {
        let rows = try withTransaction { db in
            try db.ensureSourceSubscriptions()
            // Ordinary source replacement/deletion cascades its binding. Do not
            // resurrect its old state if the same address is added again later.
            try db.pruneDirectSubscriptions()
            return try db.query("""
                SELECT s.alias, s.source_name, f.id, f.feed_id, f.address, f.custom_name, p.enabled, b.native_key, b.revision,
                       f.checked_at, f.updated_at, f.last_error, f.available,
                       b.checked_at AS b_checked_at, b.updated_at AS b_updated_at,
                       b.last_error AS b_last_error, b.available AS b_available
                FROM source_feed_files f JOIN source_subscriptions b ON b.file_id = f.id
                JOIN source_feeds p ON p.id = f.feed_id
                JOIN sources s ON s.id = b.source_id ORDER BY f.address, f.id, s.alias
                """)
        }
        var feeds: [SourceSubscription] = []
        for row in rows {
            guard let id = UUID(uuidString: row.string("id")), let feedID = UUID(uuidString: row.string("feed_id")) else {
                throw ReaderError.storageFailure("书源订阅标识无效。")
            }
            func status(_ prefix: String) -> SourceSubscription.CheckStatus {
                .init(checked: row.optionalDouble(prefix + "checked_at").map { Date(timeIntervalSince1970: $0) },
                      updated: row.optionalDouble(prefix + "updated_at").map { Date(timeIntervalSince1970: $0) },
                      error: row.optionalString(prefix + "last_error"),
                      available: row.optionalDouble(prefix + "available").map { Int($0) })
            }
            let name = row.string("source_name"), alias = row.string("alias")
            if feeds.last?.id != id {
                var item = SourceSubscription(address: row.string("address"), firstName: name, members: [:], id: id,
                                              feedID: feedID, isEnabled: row.integer("enabled") != 0)
                item.customName = row.optionalString("custom_name")
                item.status = status("")
                feeds.append(item)
            }
            let index = feeds.count - 1
            feeds[index].members[alias] = row.string("native_key")
            feeds[index].bindings[alias] = .init(name: name, revision: row.string("revision"), status: status("b_"))
        }
        return feeds
    }

    /// Display metadata belongs to one list row. Do not rotate the check/commit
    /// tokens: a rename cannot change which rules a checked update will apply.
    func renameSourceSubscription(_ feed: SourceSubscription, name: String?) throws {
        let custom = name.flatMap(SourceSubscription.validCustomName)
        guard !feed.representsMember, name == nil || custom != nil else {
            throw ReaderError.invalidSource("请在订阅详情中输入 1 至 64 个字符的名称。")
        }
        try withTransaction { db in
            try db.requireMembers(feed)
            let id = SQLiteValue.text(feed.id.uuidString)
            guard try !db.query("SELECT 1 FROM source_feed_files WHERE id = ? AND custom_name IS ?",
                                bindings: [id, feed.customName.map(SQLiteValue.text) ?? .null]).isEmpty else {
                throw Self.staleSubscription
            }
            try db.execute("UPDATE source_feed_files SET custom_name = ? WHERE id = ?",
                           bindings: [custom.map(SQLiteValue.text) ?? .null, id])
        }
    }

    func setSourceSubscriptionEnabled(_ feed: SourceSubscription, enabled: Bool) throws {
        try withTransaction { db in
            try db.requireMembers(feed)
            guard feed.isEnabled != enabled else { return }
            let id = SQLiteValue.text(feed.feedID.uuidString)
            try db.execute("UPDATE source_feeds SET enabled = ? WHERE id = ?",
                           bindings: [.integer(enabled ? 1 : 0), id])
            // Invalidate in-flight checks and commits across all files of this feed,
            // including a disable → re-enable while the original download is pending.
            try db.execute("""
                UPDATE source_subscriptions SET revision = ?
                WHERE file_id IN (SELECT id FROM source_feed_files WHERE feed_id = ?)
                """, bindings: [.text(UUID().uuidString), id])
        }
    }

    /// A second window can pause a feed while a previous file in the batch downloads.
    func participatesInSubscriptionBatch(_ feed: SourceSubscription) throws -> Bool {
        guard feed.isEnabled else { return false }
        return try !query("""
            SELECT 1 FROM source_feeds p JOIN source_feed_files f ON f.feed_id = p.id
            WHERE p.id = ? AND p.enabled = 1 AND f.id = ? AND f.address = ?
            """, bindings: [.text(feed.feedID.uuidString), .text(feed.id.uuidString), .text(feed.address)]).isEmpty
    }

    func removeSourceSubscription(_ subscription: SourceSubscription) throws {
        try withTransaction { db in
            try db.requireMembers(subscription)
            if subscription.isScoped, let alias = subscription.members.keys.first {
                try db.execute("DELETE FROM source_subscriptions WHERE file_id = ? AND source_id = ?",
                               bindings: [.text(subscription.id.uuidString), .text(alias)])
            } else {
                try db.execute("DELETE FROM source_subscriptions WHERE file_id = ?", bindings: [.text(subscription.id.uuidString)])
            }
            try db.invalidateFileCheck(subscription.id.uuidString)
            try db.pruneDirectSubscriptions()
        }
    }

    func removeSourceBinding(_ feed: SourceSubscription, alias: String) throws {
        guard let member = feed.scoped(to: alias) else { throw Self.staleSubscription }
        try removeSourceSubscription(member)
    }

    /// A rebind is metadata-only. Never call upsert or invalidate chapter caches.
    func rebindSourceSubscription(_ original: SourceSubscription?, to address: String,
                                  members: [String: String], expectedUpdates: [String: Date]? = nil) throws {
        guard let target = SourceSubscription.address(for: address), !members.isEmpty else {
            throw ReaderError.invalidSource("请选择书源并输入有效的更新地址。")
        }
        try withTransaction { db in
            try db.ensureSourceSubscriptions()
            if let original {
                guard original.members == members else { throw Self.staleSubscription }
                try db.requireMembers(original)
            }
            for (alias, key) in members {
                guard let row = try db.query("""
                    SELECT s.updated_at, json_extract(s.normalized_json, '$.ruleEngine') AS engine, b.file_id
                    FROM sources s LEFT JOIN source_subscriptions b ON b.source_id = s.id
                    WHERE s.id = ? AND s.alias = ?
                    """, bindings: [.text(alias), .text(alias)]).first,
                    row.optionalString("file_id") == original?.id.uuidString,
                    SourceRuntimeEngine.isNativeXiangse(row.optionalString("engine")) == !key.isEmpty,
                    key.isEmpty || Self.matchesNativeAlias(alias, key: key),
                    expectedUpdates == nil || expectedUpdates?[alias] == Date(timeIntervalSince1970: row.double("updated_at"))
                else { throw Self.staleSubscription }
            }

            let fileID: String
            if let original, !original.isScoped, original.address != target,
               try db.query("SELECT 1 FROM source_feeds WHERE address = ?", bindings: [.text(target)]).isEmpty,
               try db.isDirectFile(original) {
                // Rename the whole direct feed in place so deep navigation keeps its ID.
                fileID = original.id.uuidString
                try db.execute("UPDATE source_feeds SET address = ? WHERE id = ?", bindings: [.text(target), .text(original.feedID.uuidString)])
                try db.execute("UPDATE source_feed_files SET address = ?, updated_at = NULL WHERE id = ?",
                               bindings: [.text(target), .text(fileID)])
            } else {
                fileID = try db.directFile(for: target)
            }
            for (alias, key) in members {
                try db.setBinding(alias: alias, fileID: fileID, key: key, revision: UUID().uuidString)
            }
            if let original { try db.invalidateFileCheck(original.id.uuidString) }
            try db.invalidateFileCheck(fileID)
            try db.pruneDirectSubscriptions()
        }
    }

    private static func matchesNativeAlias(_ alias: String, key: String) -> Bool {
        if alias == key { return true }
        guard alias.hasPrefix(key + "#"), let suffix = Int(alias.dropFirst(key.count + 1)) else { return false }
        return suffix >= 2 && alias == "\(key)#\(suffix)"
    }

    private func isDirectFile(_ feed: SourceSubscription) throws -> Bool {
        try !query("""
            SELECT 1 FROM source_feeds f WHERE f.kind = 'direct' AND f.id = ?
            AND (SELECT COUNT(*) FROM source_feed_files WHERE feed_id = f.id) = 1
            """, bindings: [.text(feed.feedID.uuidString)]).isEmpty
    }

    private func directFile(for address: String) throws -> String {
        if let file = try query("""
            SELECT f.id FROM source_feeds p JOIN source_feed_files f ON f.feed_id = p.id
            WHERE p.address = ? AND p.kind = 'direct' AND f.remote_key = 'direct'
            """, bindings: [.text(address)]).first { return file.string("id") }
        let feedID = UUID().uuidString, fileID = UUID().uuidString
        try execute("INSERT INTO source_feeds(id, address) VALUES(?, ?)", bindings: [.text(feedID), .text(address)])
        try execute("INSERT INTO source_feed_files(id, feed_id, remote_key, address) VALUES(?, ?, 'direct', ?)",
                    bindings: [.text(fileID), .text(feedID), .text(address)])
        return fileID
    }

    private func setBinding(alias: String, fileID: String, key: String, revision: String) throws {
        try execute("""
            INSERT OR REPLACE INTO source_subscriptions(source_id, file_id, native_key, revision)
            VALUES(?, ?, ?, ?)
            """, bindings: [.text(alias), .text(fileID), .text(key), .text(revision)])
    }

    private func pruneDirectSubscriptions() throws {
        try execute("""
            DELETE FROM source_feeds WHERE kind = 'direct' AND NOT EXISTS (
                SELECT 1 FROM source_feed_files f JOIN source_subscriptions b ON f.id = b.file_id
                WHERE f.feed_id = source_feeds.id)
            """)
    }

    private func invalidateFileCheck(_ fileID: String) throws {
        try execute("UPDATE source_feed_files SET checked_at = NULL, available = NULL, last_error = NULL WHERE id = ?",
                    bindings: [.text(fileID)])
    }

    private static var staleSubscription: ReaderError { .invalidSource("书源或订阅已变更，请重新预览。") }

    private func requireMembers(_ feed: SourceSubscription, recordingCheck: Bool = false) throws {
        let rows = try query("""
            SELECT b.source_id, b.native_key, b.revision FROM source_subscriptions b
            JOIN source_feed_files f ON f.id = b.file_id WHERE f.id = ? AND f.feed_id = ? AND f.address = ?
            """, bindings: [.text(feed.id.uuidString), .text(feed.feedID.uuidString), .text(feed.address)])
        guard !feed.members.isEmpty, feed.isScoped ? feed.members.count == 1 : rows.count == feed.members.count else {
            throw Self.staleSubscription
        }
        var matched = 0
        for row in rows {
            let alias = row.string("source_id")
            guard let key = feed.members[alias] else { continue }
            let revision = row.string("revision")
            guard row.string("native_key") == key,
                  revision == feed.bindings[alias]?.revision || revision == feed.checkToken ||
                    (recordingCheck && revision == feed.commitToken) else { throw Self.staleSubscription }
            matched += 1
        }
        guard matched == feed.members.count else { throw Self.staleSubscription }
    }

    func recordSubscriptionCheck(_ feed: SourceSubscription, available: Int?, updated: Bool, error: String?) throws {
        try withTransaction { db in
            try db.requireMembers(feed, recordingCheck: true)
            let now = Date().timeIntervalSince1970
            let message = error?.trimmingCharacters(in: .whitespacesAndNewlines)
            let safe = message.flatMap { value -> String? in
                guard !value.isEmpty else { return nil }
                return value.contains("://") || value.contains("?") ? "检查失败，请检查网络或更新地址。" : String(value.prefix(160))
            }
            let fields = "checked_at = ?, updated_at = COALESCE(?, updated_at), last_error = ?, available = ?"
            let values: [SQLiteValue] = [.double(now), updated ? .double(now) : .null, safe.map(SQLiteValue.text) ?? .null,
                available.map { .integer(Int64(min(max($0, 0), feed.members.count))) } ?? .null]
            if !feed.isScoped {
                try db.execute("UPDATE source_feed_files SET \(fields) WHERE id = ?", bindings: values + [.text(feed.id.uuidString)])
            }
            // A check can precede confirmation. Only that same snapshot can use the
            // check token as a commit precondition. Never reopen a consumed commit.
            let revision = "revision = CASE WHEN revision = ? THEN revision ELSE ? END"
            let tokens: [SQLiteValue] = [.text(feed.commitToken), .text(feed.checkToken), .text(feed.id.uuidString)]
            if feed.members.count == 1, let alias = feed.members.keys.first {
                try db.execute("UPDATE source_subscriptions SET \(fields), \(revision) WHERE file_id = ? AND source_id = ?",
                               bindings: values + tokens + [.text(alias)])
            } else {
                try db.execute("UPDATE source_subscriptions SET \(revision) WHERE file_id = ?", bindings: tokens)
            }
        }
    }

    func commitSubscription(_ intent: SourceSubscriptionImport, alias: String, nativeKey: String,
                            existing: StoredSource?, statements: [SQLiteStatement]) throws {
        try withTransaction { db in
            try db.ensureSourceSubscriptions()
            let fileID: String, revision: String
            switch intent {
            case .subscribe(let rawAddress):
                guard let address = SourceSubscription.address(for: rawAddress) else { throw ReaderError.invalidSource("更新地址无效。") }
                fileID = try db.directFile(for: address)
                revision = UUID().uuidString
                if let prior = try db.query("SELECT file_id, native_key FROM source_subscriptions WHERE source_id = ?",
                                            bindings: [.text(alias)]).first,
                   prior.string("file_id") != fileID || prior.string("native_key") != nativeKey {
                    throw ReaderError.invalidSource("该书源已有其他更新来源，请使用更换更新地址。")
                }
            case .addMissing(let feed):
                // This path must never recreate a deleted subscription, replace a
                // source added after preview, or adopt another feed's bindings.
                fileID = feed.id.uuidString
                revision = UUID().uuidString
                guard !feed.isScoped,
                      existing != nil || !statements.isEmpty,
                      try !db.query("""
                        SELECT 1 FROM source_feed_files f JOIN source_subscriptions b ON b.file_id = f.id
                        WHERE f.id = ? AND f.feed_id = ? AND f.address = ? LIMIT 1
                        """, bindings: [.text(fileID), .text(feed.feedID.uuidString), .text(feed.address)]).isEmpty else {
                    throw Self.staleSubscription
                }
                try db.invalidateFileCheck(fileID)
            case .refresh(let subscription):
                // Deletion, unsubscribe, another import or local edit may have raced the download.
                // Check inside the transaction, before cache invalidation and REPLACE.
                fileID = subscription.id.uuidString
                revision = subscription.commitToken
                guard let existing, existing.id == alias, subscription.members[alias] == nativeKey,
                       let snapshot = subscription.bindings[alias],
                       try !db.query("""
                        SELECT 1 FROM source_subscriptions b JOIN sources s ON s.id = b.source_id
                        JOIN source_feed_files f ON f.id = b.file_id
                        WHERE s.id = ? AND f.id = ? AND f.address = ? AND b.native_key = ? AND b.revision IN (?, ?)
                        AND s.raw_json = ? AND s.enable = ?;
                        """, bindings: [.text(alias), .text(fileID), .text(subscription.address), .text(nativeKey),
                                         .text(snapshot.revision), .text(subscription.checkToken), .text(existing.rawJSON),
                                        .integer(existing.source.enable == 0 ? 0 : 1)]).isEmpty else {
                    throw ReaderError.invalidSource("书源或订阅已变更，请重新预览。")
                }
            }
            for statement in statements { try db.execute(statement.sql, bindings: statement.bindings) }
            // An unbound native source with an identical display key may belong
            // to a different site. Only a verified refresh may change its domain.
            if case .subscribe = intent, let existing, !nativeKey.isEmpty {
                let priorURL = existing.source.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                let installed = try db.query("SELECT source_url FROM sources WHERE id = ?", bindings: [.text(alias)]).first
                guard installed?.string("source_url").trimmingCharacters(in: .whitespacesAndNewlines) == priorURL else {
                    throw ReaderError.invalidSource("同名书源的站点地址不一致，请检查更新来源。")
                }
            }
            try db.setBinding(alias: alias, fileID: fileID, key: nativeKey, revision: revision)
            if case .subscribe = intent { try db.invalidateFileCheck(fileID) }
            if !statements.isEmpty {
                let now = SQLiteValue.double(Date().timeIntervalSince1970)
                try db.execute("UPDATE source_subscriptions SET updated_at = ? WHERE source_id = ?", bindings: [now, .text(alias)])
                if case .refresh(let selection) = intent, selection.isScoped { return }
                try db.execute("UPDATE source_feed_files SET updated_at = ? WHERE id = ?", bindings: [now, .text(fileID)])
            }
        }
    }
}
