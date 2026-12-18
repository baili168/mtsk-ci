import Foundation

/// 搜索页与「设置 → 搜索」共用的过滤偏好。
///
/// 两个入口读写同一组 UserDefaults key；搜索页每次出现时用 `refreshFilterPreferences()`
/// 把设置页里的改动同步到当前长生命周期的 SearchViewModel。
struct SearchFilterPreferences: Equatable {
    static let sourceTypeKey = "search_filterSourceT"
    static let resultFilterKey = "search_filterResultT"

    var sourceType: SearchSourceTypeFilter
    var resultFilter: SearchResultFilterMode

    init(sourceType: SearchSourceTypeFilter = .all,
         resultFilter: SearchResultFilterMode = .noFilter) {
        self.sourceType = sourceType
        self.resultFilter = resultFilter
    }

    static func load(from defaults: UserDefaults = .standard) -> Self {
        SearchFilterPreferences(
            sourceType: SearchSourceTypeFilter.fromPersistedValue(
                defaults.string(forKey: sourceTypeKey)
            ),
            resultFilter: SearchResultFilterMode.fromPersistedValue(
                defaults.string(forKey: resultFilterKey)
            )
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(sourceType.rawValue, forKey: Self.sourceTypeKey)
        defaults.set(resultFilter.rawValue, forKey: Self.resultFilterKey)
    }
}
