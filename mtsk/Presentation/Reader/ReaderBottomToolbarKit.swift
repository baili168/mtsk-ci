import SwiftUI

/// Shared bottom-toolbar slots. Online and local readers use the same slot
/// order and the same `ReaderBottomToolbar.Item` construction; only the slots
/// that have a real counterpart in that reader are supplied.
enum ReaderBottomToolbarSlot: String {
    case catalog
    case cache
    case theme
    case settings
    case sourceSwitch
    case more

    var title: String {
        switch self {
        case .catalog: return "目录"
        case .cache: return "缓存"
        case .theme: return "主题"
        case .settings: return "设置"
        case .sourceSwitch: return "换源"
        case .more: return "更多"
        }
    }

    var assetName: String {
        switch self {
        case .catalog: return "target_mulu"
        case .cache: return "target_yudu"
        case .theme: return "target_baitian"
        case .settings: return "target_zihao"
        case .sourceSwitch: return "target_shuaxin"
        case .more: return "target_more"
        }
    }

    var selectedAssetName: String {
        switch self {
        case .catalog: return "target_mulu_hl"
        case .cache: return "target_yudu_hl"
        // The legacy asset set has no highlighted day-theme bitmap; the
        // selected text/accent treatment still makes the state clear.
        case .theme: return "target_baitian"
        case .settings: return "target_zihao_hl"
        case .sourceSwitch: return "target_shuaxin_hl"
        case .more: return "target_more_hl"
        }
    }

    var accessibilityID: String? {
        switch self {
        case .catalog: return "reader.catalog.button"
        case .settings: return "reader.settings.button"
        case .sourceSwitch: return "reader.sourceSwitch.button"
        case .cache, .theme, .more: return nil
        }
    }

    func item(isSelected: Bool, action: @escaping () -> Void) -> ReaderBottomToolbar.Item {
        ReaderBottomToolbar.Item(
            id: rawValue,
            title: title,
            assetName: assetName,
            selectedAssetName: selectedAssetName,
            isSelected: isSelected,
            action: action,
            accessibilityID: accessibilityID
        )
    }
}

/// Canonical slot orders. Both readers keep 目录 first and 设置 in the same
/// third position; online-only cache/source-switch slots are replaced by the
/// local reader's theme/more counterparts.
enum ReaderBottomToolbarStandardLayout {
    static let online: [ReaderBottomToolbarSlot] = [.catalog, .cache, .settings, .sourceSwitch]
    static let local: [ReaderBottomToolbarSlot] = [.catalog, .theme, .settings, .more]
}
