import SwiftUI

/// 一个组件族用哪种结构：经典（香色）、纸墨，或内置的灯下。
///
/// 灯下建立在纸墨结构之上：`isInk` 对它也为真，没有单独设计的组件沿用纸墨分支；
/// 单独设计过的组件再判断 `isDengxia`。这些变体仅供内置主题使用，主题清单不接受（见 `ThemeManifest`）。
enum AppSkinVariant: String, Sendable, Equatable {
    case classic, ink, dengxia

    var isInk: Bool { self != .classic }
    var isDengxia: Bool { self == .dengxia }
    /// 主题清单可以写的取值。
    var isPublic: Bool { self == .classic || self == .ink }
}

/// 每个组件族一个字段。分支体原样保留在各自页面里，这里只决定走哪一支。
struct AppSkinLayout: Equatable, Sendable {
    // MARK: 设计系统
    /// 主/次按钮（`AppPrimaryButtonStyle`、`AppSecondaryButtonStyle`）。
    var button: AppSkinVariant
    /// 整行按下高亮（`AppRowHighlightButtonStyle`）。
    var rowHighlight: AppSkinVariant
    /// 顶栏底部分隔线（发丝线 vs 系统 Divider）。
    var topBarDivider: AppSkinVariant
    /// 搜索框（图标着色与底框）。
    var searchBar: AppSkinVariant
    /// 空态 / 错误态 / 卡片底（`AppPageStateView`）。
    var pageState: AppSkinVariant
    /// 书封（占位封面与真封面的书脊）。
    var bookCover: AppSkinVariant
    /// 搜索 / 发现结果行（`AppBookFeedRow`）。
    var bookFeedRow: AppSkinVariant
    /// List / Form 的底色与行底（`inkScrollBackground`、`inkListRowSurface`）。
    var listSurface: AppSkinVariant
    /// 占位分隔视图画成淡发丝线（`inkHairlineIfRefined`）。
    var hairlineSeparator: AppSkinVariant
    /// 抽屉拉出时书架页后退缩小、圆角浮起（`InkDrawerPushEffect`）。
    var drawerPush: AppSkinVariant

    // MARK: 页面
    /// 根视图抽屉（纸色打底、露出处渐变成抽屉墨色；抽屉宽度策略）。
    var rootDrawer: AppSkinVariant
    /// 首页顶部「书架 / 发现」切换与发现页头。
    var homeHeader: AppSkinVariant
    /// 左侧抽屉。
    var drawerSidebar: AppSkinVariant
    /// 书架列表模式。
    var shelfList: AppSkinVariant
    /// 书架封面模式（含更新红点、书名字重）。
    var shelfCover: AppSkinVariant
    /// 书架加载占位。
    var shelfPlaceholder: AppSkinVariant
    /// 本地书籍分区。
    var localShelf: AppSkinVariant
    /// 发现页顶部分类标签。
    var discoverTabs: AppSkinVariant
    /// 发现页分类流（选中态字重与胶囊）。
    var discoverCategory: AppSkinVariant
    /// 搜索范围 / 结果筛选芯片。
    var searchScope: AppSkinVariant
    /// 搜索分页页脚。
    var searchFooter: AppSkinVariant
    /// 书籍详情页（含底部操作栏位置、简介卡圆角）。
    var bookDetail: AppSkinVariant
    /// 目录页（含卷分组、浮动控件）。
    var catalog: AppSkinVariant
    /// 换源页。
    var sourceSwitchPage: AppSkinVariant
    /// 站点管理（筛选面板、表格、批量条、顶栏图标）。
    var siteManager: AppSkinVariant

    // MARK: 阅读器
    /// 阅读器顶栏 / 底栏（含底部外框高度）。
    var readerBars: AppSkinVariant
    /// 阅读器操作教程（面板、卡片、示意图、提示气泡、遮罩深浅）。
    var readerTutorial: AppSkinVariant
    /// 阅读器字体抽屉。
    var readerFontDrawer: AppSkinVariant
    /// 阅读设置面板各分组、排版步进行、亮度条与滑块。
    var readerSettings: AppSkinVariant
    /// 阅读器外框小部件（面板标题、进度条、圆钮、`inkReaderPanel`）。
    var readerChrome: AppSkinVariant

    static let classic = AppSkinLayout(
        button: .classic, rowHighlight: .classic, topBarDivider: .classic, searchBar: .classic,
        pageState: .classic, bookCover: .classic, bookFeedRow: .classic,
        listSurface: .classic, hairlineSeparator: .classic, drawerPush: .classic,
        rootDrawer: .classic, homeHeader: .classic, drawerSidebar: .classic, shelfList: .classic,
        shelfCover: .classic, shelfPlaceholder: .classic, localShelf: .classic, discoverTabs: .classic,
        discoverCategory: .classic, searchScope: .classic, searchFooter: .classic, bookDetail: .classic,
        catalog: .classic, sourceSwitchPage: .classic, siteManager: .classic,
        readerBars: .classic, readerTutorial: .classic, readerFontDrawer: .classic, readerSettings: .classic, readerChrome: .classic
    )

    static let refined = AppSkinLayout(
        button: .ink, rowHighlight: .ink, topBarDivider: .ink, searchBar: .ink,
        pageState: .ink, bookCover: .ink, bookFeedRow: .ink,
        listSurface: .ink, hairlineSeparator: .ink, drawerPush: .ink,
        rootDrawer: .ink, homeHeader: .ink, drawerSidebar: .ink, shelfList: .ink,
        shelfCover: .ink, shelfPlaceholder: .ink, localShelf: .ink, discoverTabs: .ink,
        discoverCategory: .ink, searchScope: .ink, searchFooter: .ink, bookDetail: .ink,
        catalog: .ink, sourceSwitchPage: .ink, siteManager: .ink,
        readerBars: .ink, readerTutorial: .ink, readerFontDrawer: .ink, readerSettings: .ink, readerChrome: .ink
    )

    static var active: AppSkinLayout { AppTheme.current.layout }

    /// 主题清单 `layout` 段的键 = 字段名。
    static let keyPaths: [String: WritableKeyPath<AppSkinLayout, AppSkinVariant>] = [
        "button": \.button,
        "rowHighlight": \.rowHighlight,
        "topBarDivider": \.topBarDivider,
        "searchBar": \.searchBar,
        "pageState": \.pageState,
        "bookCover": \.bookCover,
        "bookFeedRow": \.bookFeedRow,
        "listSurface": \.listSurface,
        "hairlineSeparator": \.hairlineSeparator,
        "drawerPush": \.drawerPush,
        "rootDrawer": \.rootDrawer,
        "homeHeader": \.homeHeader,
        "drawerSidebar": \.drawerSidebar,
        "shelfList": \.shelfList,
        "shelfCover": \.shelfCover,
        "shelfPlaceholder": \.shelfPlaceholder,
        "localShelf": \.localShelf,
        "discoverTabs": \.discoverTabs,
        "discoverCategory": \.discoverCategory,
        "searchScope": \.searchScope,
        "searchFooter": \.searchFooter,
        "bookDetail": \.bookDetail,
        "catalog": \.catalog,
        "sourceSwitchPage": \.sourceSwitchPage,
        "siteManager": \.siteManager,
        "readerBars": \.readerBars,
        "readerTutorial": \.readerTutorial,
        "readerFontDrawer": \.readerFontDrawer,
        "readerSettings": \.readerSettings,
        "readerChrome": \.readerChrome,
    ]
}

/// 与结构无关的行为差异（动画开关、配色方案跟随等）。
struct AppSkinBehavior: Equatable, Sendable {
    /// 空态 / 错误态出现时轻微上浮淡入。
    var pageStateRiseIn: Bool
    /// 网络 / 磁盘取回的封面从占位淡入。
    var coverFadeIn: Bool
    /// 书架行 / 封面首次出现时逐个浮入。
    var staggeredShelfAppear: Bool
    /// 阅读器把安全区变化做防抖（纸墨的浮动外框需要）。
    var readerStabilizesSafeArea: Bool
    /// 阅读器目录从底部升起（否则从左侧滑入）。
    var readerCatalogSlidesUp: Bool
    /// 状态栏只在外框收起时才隐藏（否则「隐藏状态栏」设置总是生效）。
    var readerStatusBarFollowsBars: Bool
    /// 本地书阅读器的配色方案跟随阅读主题的日夜。
    var readerFollowsThemeColorScheme: Bool
    /// 漫画阅读器强制深色。
    var comicForcesDarkScheme: Bool
    /// 用纸墨色覆盖系统导航栏 / tab bar（切回 false 时还原保存的原始外观）。
    var overridesSystemBars: Bool

    static let classic = AppSkinBehavior(
        pageStateRiseIn: false, coverFadeIn: false, staggeredShelfAppear: false,
        readerStabilizesSafeArea: false, readerCatalogSlidesUp: false, readerStatusBarFollowsBars: false,
        readerFollowsThemeColorScheme: false, comicForcesDarkScheme: true, overridesSystemBars: false)
    static let refined = AppSkinBehavior(
        pageStateRiseIn: true, coverFadeIn: true, staggeredShelfAppear: true,
        readerStabilizesSafeArea: true, readerCatalogSlidesUp: true, readerStatusBarFollowsBars: true,
        readerFollowsThemeColorScheme: true, comicForcesDarkScheme: false, overridesSystemBars: true)

    static var active: AppSkinBehavior { AppTheme.current.behavior }

    /// 主题清单 `behavior` 段的键 = 字段名。
    static let keyPaths: [String: WritableKeyPath<AppSkinBehavior, Bool>] = [
        "pageStateRiseIn": \.pageStateRiseIn,
        "coverFadeIn": \.coverFadeIn,
        "staggeredShelfAppear": \.staggeredShelfAppear,
        "readerStabilizesSafeArea": \.readerStabilizesSafeArea,
        "readerCatalogSlidesUp": \.readerCatalogSlidesUp,
        "readerStatusBarFollowsBars": \.readerStatusBarFollowsBars,
        "readerFollowsThemeColorScheme": \.readerFollowsThemeColorScheme,
        "comicForcesDarkScheme": \.comicForcesDarkScheme,
        "overridesSystemBars": \.overridesSystemBars,
    ]
}
