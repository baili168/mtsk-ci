import Foundation

struct LocalTXTChapterRuleImport: Identifiable {
    struct Rule: Identifiable {
        let id = UUID()
        let name: String
        let pattern: String
        let replacement: String
    }

    let id = UUID()
    let rules: [Rule]
    let skippedCount: Int

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= ReaderFilterURLImporter.maxPayloadBytes else {
            throw LocalBookImportError.invalid("规则文件过大。")
        }
        let json = try JSONSerialization.jsonObject(with: data)
        let items = (json as? [Any]) ?? [json]
        let rules = items.compactMap { item -> Rule? in
            guard let entry = item as? [String: Any],
                  let pattern = entry["rule"] as? String, !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  pattern.utf16.count <= 1024, entry["enable"] as? Bool != false,
                  (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])) != nil else { return nil }
            let replacement = entry["replacement"] as? String ?? ""
            guard replacement.utf16.count <= 1024 else { return nil }
            return Rule(name: (entry["name"] as? String)?.nonEmptySingleLine ?? pattern,
                        pattern: pattern, replacement: replacement)
        }
        guard !rules.isEmpty else { throw LocalBookImportError.invalid("文件中没有可用的 Legado TXT 目录规则。") }
        return Self(rules: rules, skippedCount: items.count - rules.count)
    }

    /// Distinguish a Legado TXT chapter-rule document from a book-source JSON.
    /// Rule files contain one or more objects with a non-empty `rule` string.
    static func looksLikeRuleFile(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url), data.count <= ReaderFilterURLImporter.maxPayloadBytes,
              let json = try? JSONSerialization.jsonObject(with: data) else { return false }
        let items = (json as? [Any]) ?? [json]
        return items.contains { item in
            guard let entry = item as? [String: Any],
                  let rule = entry["rule"] as? String else { return false }
            return !rule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

struct LocalTXTChapterDefaultRule: Codable, Equatable {
    var name: String
    var pattern: String
    var replacement: String
}

enum LocalTXTChapterDefaults {
    private static let key = "local.txt.defaultChapterRule"
    static let importedRulesKey = "local.txt.importedChapterRules"
    static let receivedSharedFileNotification = Notification.Name("LocalTXTChapterRuleImport.receivedSharedFile")

    static var current: LocalTXTChapterDefaultRule? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(LocalTXTChapterDefaultRule.self, from: data)
    }

    static func save(_ rule: LocalTXTChapterDefaultRule) {
        guard let data = try? JSONEncoder().encode(rule) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    static func saveImportedRules(_ data: Data) {
        UserDefaults.standard.set(data, forKey: importedRulesKey)
    }

    static var importedRulesData: Data? {
        UserDefaults.standard.data(forKey: importedRulesKey)
    }
}
