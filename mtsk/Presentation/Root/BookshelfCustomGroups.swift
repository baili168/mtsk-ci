import Foundation

enum BookshelfShelfSelection: RawRepresentable, Hashable {
    case primary
    case custom(String)

    init?(rawValue: String) {
        switch rawValue {
        case "primary", "fattened", "finished":
            // 兼容旧版持久化的自动书架标识，统一迁移回默认书架。
            self = .primary
        default:
            guard rawValue.hasPrefix("custom:"), rawValue.count > 7 else { return nil }
            self = .custom(String(rawValue.dropFirst(7)))
        }
    }

    var rawValue: String {
        switch self {
        case .primary: return "primary"
        case .custom(let id): return "custom:" + id
        }
    }
}

struct BookshelfCustomGroup: Codable, Identifiable, Equatable, Hashable {
    let id: String
    var name: String
}

/// Names can change without changing the membership stored in book_extra.group_id / local books.
struct BookshelfCustomGroups {
    static let storageKey = "bookshelf.customGroups"
    static let activeShelfStorageKey = "bookshelf.active.shelf"
    private(set) var groups: [BookshelfCustomGroup]

    /// 读取当前所在书架的自定义分组 ID；在默认书架或分组已失效时返回 nil。
    static func activeCustomGroupID(defaults: UserDefaults = .standard) -> String? {
        guard let raw = defaults.string(forKey: activeShelfStorageKey),
              let selection = BookshelfShelfSelection(rawValue: raw),
              case .custom(let groupID) = selection else {
            return nil
        }
        let validIDs = Set(decode(defaults.string(forKey: storageKey) ?? "").map(\.id))
        return resolvedGroupID(groupID, validGroupIDs: validIDs)
    }

    init(json: String) throws {
        groups = json.isEmpty ? [] : try JSONDecoder().decode([BookshelfCustomGroup].self, from: Data(json.utf8))
        guard Set(groups.map(\.id)).count == groups.count,
              groups.allSatisfy({ !$0.id.isEmpty }) else {
            throw GroupError.invalidData
        }
    }

    static func decode(_ json: String) -> [BookshelfCustomGroup] {
        (try? BookshelfCustomGroups(json: json).groups) ?? []
    }

    /// Groups are identities, not ordinary preferences. Keep local order and names for shared IDs;
    /// append backup-only IDs even when their display names happen to match another group.
    static func mergingBackup(_ backup: String, into local: String) throws -> String {
        var merged = try BookshelfCustomGroups(json: local)
        let incoming = try BookshelfCustomGroups(json: backup)
        var ids = Set(merged.groups.map(\.id))
        for group in incoming.groups where ids.insert(group.id).inserted { merged.groups.append(group) }
        return try merged.encoded()
    }

    /// 解析单本书当前有效的自定义分组 ID；nil 或指向已删分组时归入「默认书架」。
    static func resolvedGroupID(_ rawGroupID: String?, validGroupIDs: Set<String>?) -> String? {
        guard let trimmed = rawGroupID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        guard let validGroupIDs else { return trimmed }
        return validGroupIDs.contains(trimmed) ? trimmed : nil
    }

    /// 计算在线与本地书籍在默认书架及各自定义分组中的实时分布。
    static func shelfCounts(
        onlineBooks: [BookshelfItemViewData],
        localBooks: [LocalBook],
        groups: [BookshelfCustomGroup]
    ) -> (defaultCount: Int, customCounts: [String: Int]) {
        let validIDs = Set(groups.map(\.id))
        var defaultCount = 0
        var customCounts: [String: Int] = [:]

        for item in onlineBooks {
            if let groupID = resolvedGroupID(item.groupID, validGroupIDs: validIDs) {
                customCounts[groupID, default: 0] += 1
            } else {
                defaultCount += 1
            }
        }
        for book in localBooks {
            if let groupID = resolvedGroupID(book.groupID, validGroupIDs: validIDs) {
                customCounts[groupID, default: 0] += 1
            } else {
                defaultCount += 1
            }
        }
        return (defaultCount, customCounts)
    }

    @discardableResult
    mutating func add(name: String) throws -> BookshelfCustomGroup {
        let group = BookshelfCustomGroup(id: UUID().uuidString, name: try validatedName(name))
        groups.append(group)
        return group
    }

    mutating func rename(id: String, name: String) throws {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { throw GroupError.invalidData }
        groups[index].name = try validatedName(name, excluding: id)
    }

    mutating func remove(id: String) {
        groups.removeAll { $0.id == id }
    }

    func encoded() throws -> String {
        String(decoding: try JSONEncoder().encode(groups), as: UTF8.self)
    }

    private func validatedName(_ name: String, excluding id: String? = nil) throws -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 40 else { throw GroupError.invalidName }
        let reserved = ["默认书架", String(localized: "默认书架")]
        guard !reserved.contains(where: {
            $0.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }), !groups.contains(where: {
            $0.id != id && $0.name.compare(name, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }) else { throw GroupError.duplicateName }
        return name
    }

    enum GroupError: LocalizedError {
        case invalidName, duplicateName, invalidData
        var errorDescription: String? {
            switch self {
            case .invalidName: return String(localized: "请输入 1 至 40 个字的分组名称。")
            case .duplicateName: return String(localized: "已有同名分组，请换一个名称。")
            case .invalidData: return String(localized: "分组数据无法读取，请先恢复有效备份。")
            }
        }
    }
}
