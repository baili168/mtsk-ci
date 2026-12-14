import Foundation

/// One feed can own several selected rows. The local alias is allocated at commit time.
/// A native XBS identity also requires its original envelope key, even if the local alias
/// acquired a suffix because a Legado source already had the same name.
struct SourceSubscription: Identifiable, Sendable {
    let address: String
    let firstName: String
    var members: [String: String] // stored alias -> native input key, empty for URL-based identity

    // Keep signed URLs out of SwiftUI identity diagnostics.
    let id = UUID()
    var host: String { URLComponents(string: address)?.host ?? "书源订阅" }

    static func address(for text: String) -> String? {
        guard !text.contains(where: \.isWhitespace), var parts = URLComponents(string: text),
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

    var address: String {
        switch self {
        case .subscribe(let address): return address
        case .refresh(let subscription): return subscription.address
        }
    }
}

extension Database {
    /// Local-only ownership. DELETE and ordinary INSERT OR REPLACE revoke the previous
    /// feed's permission. A subscription write reattaches it in the same transaction.
    private func ensureSourceSubscriptions() throws {
        try execute("""
            CREATE TABLE IF NOT EXISTS source_subscriptions (
                source_id TEXT PRIMARY KEY REFERENCES sources(id) ON DELETE CASCADE,
                address TEXT NOT NULL, native_key TEXT NOT NULL
            );
            """)
    }

    func sourceSubscriptions() throws -> [SourceSubscription] {
        try ensureSourceSubscriptions()
        let rows = try query("""
            SELECT s.alias, s.source_name, f.address, f.native_key
            FROM source_subscriptions f JOIN sources s ON s.id = f.source_id
            ORDER BY f.address, s.alias;
            """)
        var feeds: [SourceSubscription] = []
        for row in rows {
            let address = row.string("address")
            if feeds.last?.address != address {
                feeds.append(.init(address: address, firstName: row.string("source_name"), members: [:]))
            }
            feeds[feeds.count - 1].members[row.string("alias")] = row.string("native_key")
        }
        return feeds
    }

    func removeSourceSubscription(_ subscription: SourceSubscription) throws {
        try execute("DELETE FROM source_subscriptions WHERE address = ?;", bindings: [.text(subscription.address)])
    }

    func commitSubscription(_ intent: SourceSubscriptionImport, alias: String, nativeKey: String,
                            existing: StoredSource?, statements: [SQLiteStatement]) throws {
        try withTransaction { db in
            switch intent {
            case .subscribe:
                try db.ensureSourceSubscriptions()
            case .refresh(let subscription):
                // Deletion, unsubscribe, another import or local edit may have raced the download.
                // Check inside the transaction, before cache invalidation and REPLACE.
                guard let existing, subscription.members[alias] == nativeKey,
                      try !db.query("""
                        SELECT 1 FROM source_subscriptions f JOIN sources s ON s.id = f.source_id
                        WHERE s.alias = ? AND f.address = ? AND f.native_key = ? AND s.raw_json = ? AND s.enable = ?;
                        """, bindings: [.text(alias), .text(subscription.address), .text(nativeKey), .text(existing.rawJSON),
                                        .integer(existing.source.enable == 0 ? 0 : 1)]).isEmpty else {
                    throw ReaderError.invalidSource("书源或订阅已变更，请重新预览。")
                }
            }
            for statement in statements { try db.execute(statement.sql, bindings: statement.bindings) }
            try db.execute("""
                INSERT OR REPLACE INTO source_subscriptions(source_id, address, native_key)
                SELECT id, ?, ? FROM sources WHERE alias = ?;
                """, bindings: [.text(intent.address), .text(nativeKey), .text(alias)])
        }
    }
}
