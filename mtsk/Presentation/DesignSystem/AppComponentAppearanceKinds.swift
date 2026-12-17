//
//  AppComponentAppearanceKinds.swift
//  mtsk
//
//  PR-T6：书封、搜索 / 发现结果行、左侧抽屉、发现页四个组件族的外观选择（见 docs/THEME_STRUCTURE_PLAN.md）。
//
//  规则与按钮（AppButtonAppearances.swift）相同：
//  - 布局变体 → 外观，只在各 Kind 的 init 里用穷举 switch 决定一次。以后加新的 AppSkinVariant，
//    编译器会要求在每个组件族这里做出选择，不会悄悄落到某个 if 链的默认分支。
//  - 差异只是几个取值或开关时，写成 Kind 的属性，集中在本文件；页面读属性，不判断是哪个主题。
//  - 差异是整块界面时，按主题分文件（如 DrawerSidebar+Dengxia.swift），组件入口按 Kind 选实现。
//
//  本文件只做搬移：每个属性的取值与改动前页面里的判断逐项相同（AppComponentStyleTests 逐项核对）。
//

import SwiftUI

// MARK: - 书封 bookCover

enum AppBookCoverAppearanceKind: Equatable {
    case classic, ink, dengxia, blackHole, yelan

    init(_ variant: AppSkinVariant) {
        switch variant {
        case .classic: self = .classic
        case .ink: self = .ink
        case .dengxia: self = .dengxia
        case .blackHole: self = .blackHole
        case .yelan: self = .yelan
        }
    }

    static var active: AppBookCoverAppearanceKind { AppBookCoverAppearanceKind(AppSkinLayout.active.bookCover) }

    /// 纸墨书封：圆角加 2pt、两层投影、真封面带书脊并淡入。经典用香色占位与发丝描边。
    var usesInkCover: Bool { self != .classic }

    /// 文字书没有封面时，直接画横排书名的布面书（黑洞）。
    var drawsHorizontalClothForTextBooks: Bool { self == .blackHole }

    /// 纸墨占位（InkPlaceholderCover）改画竖排书名的布面书（灯下）。
    var inkPlaceholderDrawsCloth: Bool { self == .dengxia }

    /// 没有封面时用内置的水墨封面（夜阑）。
    var usesBundledInkCoverFallback: Bool { self == .yelan }

    /// 纸墨书封的主投影：灯下更淡、更散。
    var shadowOpacity: Double { self == .dengxia ? 0.10 : 0.14 }
    var shadowRadius: CGFloat { self == .dengxia ? 6 : 4 }
}

// MARK: - 搜索 / 发现结果行 bookFeedRow

enum AppBookFeedRowAppearanceKind: Equatable {
    case classic, ink, dengxia

    init(_ variant: AppSkinVariant) {
        switch variant {
        case .classic: self = .classic
        // 黑洞、夜阑没有单独设计结果行，沿用纸墨（与改动前 isDengxia → isInk 的判断顺序一致）。
        case .ink, .blackHole, .yelan: self = .ink
        case .dengxia: self = .dengxia
        }
    }

    static var active: AppBookFeedRowAppearanceKind { AppBookFeedRowAppearanceKind(AppSkinLayout.active.bookFeedRow) }

    /// 来源、多源标签用细描边（纸墨、灯下）；经典用灰底胶囊。
    var usesOutlinedBadges: Bool { self != .classic }

    /// 书名用宋体（灯下）。
    var usesSerifTitle: Bool { self == .dengxia }

    /// 简介、最新章节的文字颜色：灯下取纸墨次级 / 三级文字，其余用系统层级色。
    var descriptionColor: Color { self == .dengxia ? InkPaper.inkSecondary : Color(.secondaryLabel) }
    var chapterColor: Color { self == .dengxia ? InkPaper.inkTertiary : Color(.tertiaryLabel) }
}

// MARK: - 左侧抽屉 drawerSidebar

/// 抽屉四套外观都是整块界面：经典、纸墨在 DrawerSidebar.swift，灯下、黑洞各在以主题命名的文件里。
enum DrawerSidebarAppearanceKind: Equatable {
    case classic, ink, dengxia, blackHole

    init(_ variant: AppSkinVariant) {
        switch variant {
        case .classic: self = .classic
        case .ink: self = .ink
        case .dengxia: self = .dengxia
        // 夜阑直接用黑洞那套抽屉结构，只换色板。
        case .blackHole, .yelan: self = .blackHole
        }
    }

    static var active: DrawerSidebarAppearanceKind { DrawerSidebarAppearanceKind(AppSkinLayout.active.drawerSidebar) }
}

// MARK: - 发现页 discoverTabs

enum DiscoverAppearanceKind: Equatable {
    case classic, ink, dengxia, blackHole, yelan

    init(_ variant: AppSkinVariant) {
        switch variant {
        case .classic: self = .classic
        case .ink: self = .ink
        case .yelan: self = .yelan
        case .dengxia: self = .dengxia
        case .blackHole: self = .blackHole
        }
    }

    static var active: DiscoverAppearanceKind { DiscoverAppearanceKind(AppSkinLayout.active.discoverTabs) }

    enum TabBarStyle: Equatable {
        /// 经典：文字 + 选中下划线指示条。
        case classicUnderline
        /// 纸墨：横向胶囊，选中项墨色实底。
        case capsule
        /// 灯下：纯文字，选中项墨色、其余淡灰。
        case plainText
        /// 黑洞：强调色文字 + 短下划线，栏底一道发丝线。
        case accentUnderline
    }

    /// 顶部频道栏的样式。
    var tabBarStyle: TabBarStyle {
        switch self {
        case .classic: return .classicUnderline
        case .ink, .yelan: return .capsule
        case .dengxia: return .plainText
        case .blackHole: return .accentUnderline
        }
    }

    /// 选中频道、筛选项的强调色。
    var accent: Color {
        switch self {
        case .blackHole: return InkPaper.accent
        case .yelan: return YelanStyle.accent
        default: return XiangseStyle.accent
        }
    }

    /// 「切换书源」页的强调色。
    var sourcePickerAccent: Color {
        switch self {
        case .blackHole: return InkPaper.accent
        case .yelan: return YelanStyle.accent
        default: return XiangseStyle.readerAccent
        }
    }

    /// 首页换成精选 / 分类 / 榜单（DengxiaDiscoverHome），不显示通用书流（灯下、夜阑）。
    var usesCuratedHome: Bool { self == .dengxia || self == .yelan }

    /// 页面底透明，透出首页铺的宣纸（灯下）。
    var hasTransparentPageBackground: Bool { self == .dengxia }

    /// 书源控件弹窗里的下拉成对排列（灯下）。
    var pairsExploreControls: Bool { self == .dengxia }

    /// 列表上方单独一条书源栏（黑洞）。
    var showsSourceBar: Bool { self == .blackHole }

    /// 频道栏放在书源操作栏上面（黑洞）；其余放在下面。
    var placesTabBarAboveSourceActions: Bool { self == .blackHole }

    /// 分类入口少时直接当频道显示，此时不再画分类流（黑洞）。
    var canShowEntriesAsTabs: Bool { self == .blackHole }

    /// 没有选书源时显示「未选择书源」空态（黑洞）。
    var showsNoSourcePrompt: Bool { self == .blackHole }
}

// MARK: - 书籍详情 bookDetail（PR-T7）

enum BookDetailAppearanceKind: Equatable {
    case classic, ink, dengxia, blackHole, yelan

    init(_ variant: AppSkinVariant) {
        switch variant {
        case .classic: self = .classic
        case .ink: self = .ink
        case .dengxia: self = .dengxia
        case .blackHole: self = .blackHole
        case .yelan: self = .yelan
        }
    }

    static var active: BookDetailAppearanceKind { BookDetailAppearanceKind(AppSkinLayout.active.bookDetail) }

    /// 纸墨结构的详情页（封面、主按钮、卡片）；经典是香色的分节列表。
    var usesInkLayout: Bool { self != .classic }

    /// 平纸、发丝线、宋体，不铺卡片、不画色雾和彩色投影（灯下）。
    var usesFlatPaper: Bool { self == .dengxia }

    /// 整本封面立在页面正中，代替「左封面右书名」的头部和操作行（灯下）。
    var usesCenteredCoverHero: Bool { self == .dengxia }

    /// 封面按宽度铺满上半屏、向下溶解进页面，书名和操作行压在溶解带上（夜阑）。
    var usesSpreadCoverHero: Bool { self == .yelan }

    /// 顶部铺一层模糊封面色雾（纸墨、经典）。夜阑的色雾画在铺开的封面后面，由 `yelanHero` 自己带。
    var showsCoverBackdrop: Bool { self == .classic || self == .ink }

    /// 整页铺宣纸（灯下）。
    var usesPaperBackdrop: Bool { self == .dengxia }

    /// 顶栏返回、更多是半透明圆片，返回不带文字（灯下、夜阑）；纸墨是「‹ 返回」。
    var usesCircularTopBarButtons: Bool { self == .dengxia || self == .yelan }

    // MARK: 头部（左封面、右侧标签 / 书名 / 作者）

    var heroAlignment: VerticalAlignment { self == .blackHole ? .center : .bottom }

    /// 夜阑的封面是铺开的，不用这里的预设（`yelanHero` 自己按屏宽算）。
    var heroCoverPreset: AppBookCoverPreset {
        switch self {
        case .blackHole: return .custom(width: 98, height: 138, cornerRadius: 4)
        case .dengxia: return .custom(width: 112, height: 158, cornerRadius: 3)
        case .classic, .ink, .yelan: return .custom(width: 124, height: 172, cornerRadius: 10)
        }
    }

    var heroCoverShadowOpacity: Double {
        switch self {
        case .blackHole, .yelan: return 0
        case .dengxia: return 0.12
        case .classic, .ink: return 0.22
        }
    }
    var heroCoverShadowRadius: CGFloat { self == .dengxia ? 10 : 16 }
    var heroCoverShadowY: CGFloat { self == .dengxia ? 6 : 10 }

    /// 标签是一行强调色文字（灯下、黑洞）；纸墨是三枚彩色胶囊。
    var usesPlainHeroTags: Bool { self == .dengxia || self == .blackHole }

    /// 书名用宋体（灯下、黑洞）。
    var usesSerifTitle: Bool { self == .dengxia || self == .blackHole }

    // MARK: 操作行（开始阅读 + 书架 + 目录）

    /// 主操作色：灯下、黑洞用主题强调色，纸墨用墨绿；夜阑是白底墨字（夜间）/ 墨底纸字（日间）。
    var primaryActionColor: Color {
        switch self {
        case .yelan: return YelanStyle.buttonFill
        case .dengxia, .blackHole: return InkPaper.accent
        case .classic, .ink: return Color(red: 0.19, green: 0.37, blue: 0.31)
        }
    }

    var primaryActionTextColor: Color {
        switch self {
        case .yelan: return YelanStyle.buttonText
        case .blackHole: return BlackHoleStyle.buttonText
        case .classic, .ink, .dengxia: return .white
        }
    }

    /// 主按钮带同色柔光（纸墨）。
    var primaryActionGlows: Bool { self != .dengxia && self != .blackHole && self != .yelan }

    var actionButtonHeight: CGFloat {
        switch self {
        case .yelan: return 52
        case .dengxia: return 50
        case .blackHole: return 48
        case .classic, .ink: return 54
        }
    }
    var actionButtonRadius: CGFloat {
        switch self {
        case .yelan: return 26
        case .dengxia, .blackHole: return 12
        case .classic, .ink: return 18
        }
    }

    /// 漫画 / 视频的目录方钮。注意黑洞下是 54 / 18，和同一行其他方钮的 48 / 12 不一致；
    /// 迁移前就是这样，这里原样保留，要统一另行修改。
    var mediaCatalogButtonSize: CGFloat { self == .yelan ? 52 : (self == .dengxia ? 50 : 54) }
    var mediaCatalogButtonRadius: CGFloat { self == .yelan ? 26 : (self == .dengxia ? 12 : 18) }
}

// MARK: - 目录 catalog（PR-T7）

/// 目录页头部三套整块界面（经典 header、纸墨 inkHeader、灯下 dengxiaHeader）按本枚举 switch 选择。
enum CatalogAppearanceKind: Equatable {
    case classic, ink, dengxia

    init(_ variant: AppSkinVariant) {
        switch variant {
        case .classic: self = .classic
        // 黑洞、夜阑没有单独设计目录，沿用纸墨（与改动前 isDengxia → isInk 的判断顺序一致）。
        case .ink, .blackHole, .yelan: self = .ink
        case .dengxia: self = .dengxia
        }
    }

    static var active: CatalogAppearanceKind { CatalogAppearanceKind(AppSkinLayout.active.catalog) }

    /// 纸墨结构：大标题头部、底部浮动控件、自适应行高的章节行、纸色表格底。
    var usesInkLayout: Bool { self != .classic }

    /// 宋体平纸行、目录卡片不铺底（灯下）。
    var usesFlatPaper: Bool { self == .dengxia }

    /// 底部浮动控件的描边与投影。
    var floatingControlOutline: Color { self == .dengxia ? InkPaper.outline : .clear }
    var floatingControlShadowOpacity: Double { self == .dengxia ? 0.05 : 0.12 }
}

// MARK: - 书架书封模式 shelfCover（PR-T8）

enum ShelfCoverAppearanceKind: Equatable {
    case classic, ink, dengxia, blackHole, yelan

    init(_ variant: AppSkinVariant) {
        switch variant {
        case .classic: self = .classic
        case .ink: self = .ink
        case .dengxia: self = .dengxia
        case .blackHole: self = .blackHole
        case .yelan: self = .yelan
        }
    }

    static var active: ShelfCoverAppearanceKind { ShelfCoverAppearanceKind(AppSkinLayout.active.shelfCover) }

    enum HeaderStyle: Equatable {
        /// 普通书架顶部（自定义分组横幅等）。
        case standard
        /// 宋体刊头（灯下）。
        case masthead
        /// 吸积盘场景 + 继续阅读（黑洞）。
        case orbitScene
    }

    var headerStyle: HeaderStyle {
        switch self {
        case .classic, .ink, .yelan: return .standard
        case .dengxia: return .masthead
        case .blackHole: return .orbitScene
        }
    }

    /// 默认书架顶部铺吸积盘场景，点选书本会聚焦（黑洞）。还要叠加「默认书架、不在编辑」两个条件，见页面。
    var showsOrbitScene: Bool { self == .blackHole }

    /// 书封模式是完整彩色封面的固定列网格（灯下、黑洞、夜阑）；否则是经典 / 纸墨的自适应网格。
    var usesFullColorCoverGrid: Bool { self == .dengxia || self == .blackHole || self == .yelan }

    /// 灯下保留布面封面。夜阑和黑洞使用各自的通用书封样式。
    var usesDengxiaCover: Bool { self == .dengxia }

    /// 黑洞聚焦时给通用书封加一道光圈。
    var usesFocusRingCovers: Bool { self == .blackHole }

    /// 彩色封面网格的左右边距、行距。
    var fullColorGridPadding: CGFloat { (self == .blackHole || self == .yelan) ? 20 : 24 }
    var fullColorGridRowSpacing: CGFloat { (self == .blackHole || self == .yelan) ? 18 : 22 }

    /// 无障碍大字号下彩色封面网格降到两列（黑洞、夜阑）。
    var reducesColumnsAtAccessibilitySizes: Bool { self == .blackHole || self == .yelan }

    /// 彩色封面网格的进度文字直接用阅读进度原文（黑洞、夜阑）；灯下换算成「读到 N%」。
    var showsPlainProgressText: Bool { self == .blackHole || self == .yelan }

    /// 「有更新」角标的文字色。
    var updateBadgeTextColor: Color { self == .blackHole ? BlackHoleStyle.buttonText : .white }

    /// 经典 / 纸墨自适应网格的行距、列距（灯下的值只在彩色网格关闭时才会用到，原样保留）。
    var standardGridRowSpacing: CGFloat { self == .dengxia ? 26 : 16 }
    var standardGridColumnSpacing: CGFloat { self == .dengxia ? 20 : 16 }

    /// 「有更新」用纸墨的朱砂柔光点；经典用香色红点。
    var usesInkUpdateDot: Bool { self != .classic }

    /// 书名用宋体（灯下）；其余按纸墨 / 经典取字重。
    var usesSerifTitle: Bool { self == .dengxia }
    var titleWeight: Font.Weight { self == .classic ? .medium : .semibold }
}

// MARK: - 书架列表模式 shelfList（PR-T8）

enum ShelfListAppearanceKind: Equatable {
    case classic, ink, dengxia

    init(_ variant: AppSkinVariant) {
        switch variant {
        case .classic: self = .classic
        // 黑洞、夜阑没有单独设计列表模式，沿用纸墨（与改动前 isDengxia → isInk 的判断顺序一致）。
        case .ink, .blackHole, .yelan: self = .ink
        case .dengxia: self = .dengxia
        }
    }

    static var active: ShelfListAppearanceKind { ShelfListAppearanceKind(AppSkinLayout.active.shelfList) }

    /// 纸墨行（封面 + 书名 + 进度 + 最新章节 + 标签）；经典是香色行。
    var usesInkLayout: Bool { self != .classic }

    /// 列表底透明，透出首页的宣纸（灯下）。
    var hasTransparentBackground: Bool { self == .dengxia }

    /// 「停更」「N 章未读」只留文字，不铺胶囊底（灯下）。
    var usesPlainTags: Bool { self == .dengxia }

    /// 书名用宋体（灯下）。
    var usesSerifTitle: Bool { self == .dengxia }
}

// MARK: - 首页顶部 homeHeader（PR-T9）

enum HomeHeaderAppearanceKind: Equatable {
    case classic, ink, dengxia, blackHole

    init(_ variant: AppSkinVariant) {
        switch variant {
        case .classic: self = .classic
        // 夜阑的首页顶栏先沿用纸墨控件。
        case .ink, .yelan: self = .ink
        case .dengxia: self = .dengxia
        case .blackHole: self = .blackHole
        }
    }

    static var active: HomeHeaderAppearanceKind { HomeHeaderAppearanceKind(AppSkinLayout.active.homeHeader) }

    /// 顶栏三套整块界面：灯下、黑洞各一套；其余按 usesInkControls 走纸墨 / 经典。
    enum HeaderStyle: Equatable { case standard, dengxia, blackHole }

    var headerStyle: HeaderStyle {
        switch self {
        case .classic, .ink: return .standard
        case .dengxia: return .dengxia
        case .blackHole: return .blackHole
        }
    }

    /// 「书架 / 发现」切换和发现页头用纸墨控件；经典用系统分段控件。
    var usesInkControls: Bool { self != .classic }

    /// 山水底铺满整屏，书架和发现页本身透明（灯下）。
    var usesPaperBackdrop: Bool { self == .dengxia }
    var hasTransparentPageBackground: Bool { self == .dengxia }

    /// 顶栏下画一条分隔线（灯下、黑洞不画）。
    var showsHeaderDivider: Bool { self != .dengxia && self != .blackHole }

    /// 切换书架 / 发现时带过渡动画（黑洞不带，避免和吸积盘动画叠在一起）。
    var animatesModeSwitch: Bool { self != .blackHole }

    /// 顶栏按钮底色：灯下不铺底，只留图标和字。
    var headerButtonFill: Color { self == .dengxia ? .clear : InkPaper.fill }

    /// 书架页左上角打开抽屉的图标。
    var drawerButtonSymbol: String { self == .dengxia ? "line.3.horizontal" : "folder" }

    /// 发现页顶栏书源名用宋体（灯下）。
    var usesSerifDiscoverTitle: Bool { self == .dengxia }
}

// MARK: - 阅读器外框 readerChrome（PR-T10）

enum ReaderChromeAppearanceKind: Equatable {
    case classic, ink, dengxia, yelan

    init(_ variant: AppSkinVariant) {
        switch variant {
        case .classic: self = .classic
        // 黑洞没有单独设计阅读器外框，沿用纸墨（与改动前 isDengxia / isInk 的判断一致）。
        case .ink, .blackHole: self = .ink
        case .dengxia: self = .dengxia
        case .yelan: self = .yelan
        }
    }

    static var active: ReaderChromeAppearanceKind { ReaderChromeAppearanceKind(AppSkinLayout.active.readerChrome) }

    /// 纸墨结构的面板底（纸色实底、上圆角、向上投影）；经典是香色深色面板。
    var usesInkLayout: Bool { self != .classic }

    // MARK: 玻璃底（inkGlass）

    /// 玻璃底不铺系统毛玻璃，是一张几乎不透明的纸（灯下）。
    var usesOpaquePaperGlass: Bool { self == .dengxia }
    var glassRimWidth: CGFloat { self == .dengxia ? 0.5 : 0.7 }
    var glassShadowOpacity: Double { self == .dengxia ? 0.07 : 0.14 }
    var glassShadowRadius: CGFloat { self == .dengxia ? 16 : 20 }
    var glassShadowY: CGFloat { self == .dengxia ? 6 : 8 }

    // MARK: 按压与面板

    /// 按下时缩放（灯下只变淡，不缩放）。
    var scalesWhenPressed: Bool { self != .dengxia }
    var pressedOpacity: Double { self == .dengxia ? 0.5 : 0.7 }

    /// 底部面板的上圆角与投影。
    var panelCornerRadius: CGFloat { self == .dengxia ? 16 : 20 }
    var panelShadowOpacity: Double { self == .dengxia ? 0.05 : 0.08 }

    /// 底栏图标字号、字重（灯下更细）。
    var barIconSize: CGFloat { self == .dengxia ? 20 : 21 }
    var barIconWeight: Font.Weight { self == .dengxia ? .light : .regular }

    /// 正文右侧悬浮圆钮是纸色圆片、墨色字、发丝描边（灯下）；否则深灰实心圆、白字。
    var usesPaperFloatingButtons: Bool { self == .dengxia }

    // MARK: 正文背景

    /// 灯下的背景面板分为「纸张 / 纯色 / 我的图片」。
    var offersPaperBackgrounds: Bool { self == .dengxia }
    /// 背景面板高度。
    var themePanelHeight: CGFloat { offersPaperBackgrounds ? 420 : 170 }

    /// 日间 / 夜间默认正文背景的阅读主题 id。
    var defaultDayThemeID: String {
        switch self {
        case .dengxia: return ReaderThemeOption.dengxiaPaperID
        case .classic, .ink, .yelan: return "theme_baitian"
        }
    }
    var defaultNightThemeID: String {
        switch self {
        case .dengxia: return ReaderThemeOption.dengxiaNightID
        case .classic, .ink, .yelan: return "theme_yejian"
        }
    }

    /// 正文用系统字体时，章首标题换成宋体（灯下，已下载才用）。
    var usesSerifChapterTitle: Bool { self == .dengxia }
}
