import Foundation

enum ReaderPanel: String, Identifiable {
    case tools
    case settings
    case typography
    case fonts
    case theme
    case catalog
    case sourceSwitch
    case tutorial
    case paging
    case speech
    case cache
    case reviews

    var id: String { rawValue }

    var title: String {
        switch self {
        case .settings: return "阅读设置"
        case .typography: return "排版方案"
        case .fonts: return "字体选择"
        case .paging: return "翻页方式"
        case .theme: return "主题与背景"
        case .tools: return "更多"
        case .speech: return "听书"
        case .cache: return "缓存"
        case .reviews: return "段评"
        case .sourceSwitch: return "换源"
        case .catalog: return "目录"
        case .tutorial: return "阅读说明"
        }
    }

    var isSettingsDetail: Bool {
        [.typography, .fonts, .paging, .theme, .tools].contains(self)
    }
}

/// Navigation inside one secondary panel, independent of its show/hide lifecycle.
struct ReaderPanelNavigation: Equatable {
    enum Direction: Equatable { case replace, forward, backward }
    private(set) var path: [ReaderPanel] = []
    var parent: ReaderPanel? { path.dropLast().last }

    mutating func open(_ panel: ReaderPanel, asDetail: Bool) -> Direction {
        guard asDetail else {
            path = [panel]
            return .replace
        }
        if let index = path.firstIndex(of: panel) {
            let direction: Direction = index < path.count - 1 ? .backward : .replace
            path = Array(path.prefix(index + 1))
            return direction
        }
        if asDetail, !path.isEmpty {
            path.append(panel)
            return .forward
        }
        path = [panel]
        return .replace
    }

    mutating func clear() { path = [] }
}

struct ReaderTutorialStep {
    let title: String
    let message: String
}
