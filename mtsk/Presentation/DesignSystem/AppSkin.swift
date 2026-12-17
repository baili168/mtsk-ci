import Foundation
import SwiftUI

enum AppSkin: String, CaseIterable, Identifiable, Sendable {
    case classic, refined

    var id: String { rawValue }
    var title: String { self == .classic ? String(localized: "经典（香色风格）") : String(localized: "新版") }

    static let defaultsKey = "app.skin"

    /// 当前主题的基础皮肤。写入时切到对应的内置主题（测试和旧调用点用）。
    static var current: AppSkin {
        get { AppTheme.current.base }
        set { AppTheme.current = AppTheme.builtin(newValue) }
    }

    static func persisted(in defaults: UserDefaults) -> AppSkin {
        defaults.string(forKey: defaultsKey).flatMap(AppSkin.init(rawValue:)) ?? .classic
    }
}

@MainActor
final class AppSkinStore: ObservableObject {
    /// 当前主题的 id（内置 `builtin.classic` / `builtin.refined`，或导入主题的 id）。
    static let themeDefaultsKey = "app.theme"

    // 主题和版次一起发布，避免观察者收到新主题搭配旧版次的中间状态。
    private struct Selection {
        let theme: AppTheme
        let revision: Int
    }
    @Published private var selection: Selection
    var theme: AppTheme { selection.theme }
    var revision: Int { selection.revision }

    /// 仅供主题相关的内容刷新。同 ID 的主题文件被替换时也要更新颜色。
    var renderIdentity: String { "\(theme.id)#\(revision)" }
    /// 已安装的导入主题（设置页打开时刷新）。
    @Published private(set) var installed: [ThemeLibrary.Entry] = []
    private var installedThemes: [String: AppTheme] = [:]
    private var libraryRevision: UInt64 = 0
    /// 上次选的导入主题这次读不出来、退回内置皮肤时的原因（设置页提示）。
    @Published private(set) var fallbackReason: String?
    /// 导入确认页放在稳定的根宿主上，安装并切换主题期间也能正常完成关闭回调。
    /// 置 nil 开始关闭，RootView 的 onDismiss 确认关闭完成后再展示下一项。
    @Published var pendingImport: ThemeImportRequest? {
        didSet { if pendingImport == nil, oldValue != nil { isDismissingImport = true } }
    }
    private var isDismissingImport = false
    /// 正在后台读取 / 解压主题包。
    @Published private(set) var isReadingImport = false
    /// 读完了、但前一个确认页还开着的导入，按顺序等着弹出。
    private(set) var queuedImports: [ThemeImportRequest] = []
    /// 读取按顺序串行执行：新的读取等前一个读完，不会被丢掉。
    private var lastRead: Task<Void, Never>?
    private var readsInFlight = 0

    /// 日志出口。store 比日志器先创建（启动时就要决定主题），所以先缓存，接上后再写出去。
    private var logSink: ((String, LogLevel) -> Void)?
    private var bufferedLogs: [(String, LogLevel)] = []
    /// 上次记录的可用 / 损坏主题数，只在变化时记一行。
    private var lastLibraryCounts: (usable: Int, broken: Int)?

    var skin: AppSkin { theme.base }

    private let defaults: UserDefaults
    private let notifications: NotificationCenter
    private let library: ThemeLibrary
    /// 付费判断：启用导入主题前检查。为 nil 时不加锁（测试、入口未开放时）。
    var premiumGate: PremiumGate?

    init(defaults: UserDefaults = .standard, notifications: NotificationCenter = .default,
         library: ThemeLibrary = .standard) {
        self.defaults = defaults
        self.notifications = notifications
        self.library = library
        Self.migrateRetiredThemes(in: defaults)
        let fallback = AppTheme.builtin(AppSkin.persisted(in: defaults))
        var reason: String?
        var resolved = fallback
        var startupLog = ("startup theme=\(fallback.id) base=\(fallback.base.rawValue) source=app.skin", LogLevel.info)
        if let id = defaults.string(forKey: Self.themeDefaultsKey) {
            if let builtin = AppTheme.builtin(id: id) {
                // 旧版本只写 app.skin；两个键不一致时以 app.skin 为准（可能被降级后的旧版本改过）。
                resolved = builtin.base == fallback.base ? builtin : fallback
                if resolved.id != id, resolved.id == AppTheme.canonicalID(id) {
                    // 已移除的内置主题改记成接替它的主题。
                    defaults.set(resolved.id, forKey: Self.themeDefaultsKey)
                }
                startupLog = ("startup theme=\(resolved.id) base=\(resolved.base.rawValue) source=builtin"
                              + (resolved.id == id ? "" : " requested=\(id) (app.skin wins)"), .info)
            } else {
                do {
                    resolved = try library.load(id: id).theme
                    startupLog = ("startup theme=\(id) name=\(resolved.title) base=\(resolved.base.rawValue) source=installed", .info)
                } catch {
                    let issues = (error as? ThemeManifest.LoadError)?.issues ?? []
                    let detail = "requested=\(id) using=\(fallback.id) issues=\(issues.count) first=\(issues.first?.description ?? error.localizedDescription)"
                    if library.contains(id: id) {
                        startupLog = ("startup fallback reason=unreadable " + detail, .warning)
                    } else {
                        startupLog = ("startup fallback reason=missing " + detail, .warning)
                    }
                    if library.contains(id: id) {
                        // 文件还在但读不出来（例如被手动改坏）：保留选择，修好后下次启动还能用。
                        reason = String(localized: "上次使用的主题现在无法读取，已暂时改用\(fallback.title)。可在「管理与导入主题」里查看原因。")
                    } else {
                        // 主题已经被删掉：改回内置皮肤，只提示这一次。
                        defaults.set(fallback.id, forKey: Self.themeDefaultsKey)
                        reason = String(localized: "上次使用的主题已被删除，已改用\(fallback.title)。")
                    }
                }
            }
        }
        selection = Selection(theme: resolved, revision: 0)
        fallbackReason = reason
        AppTheme.current = resolved
        if resolved.layout.homeHeader.isDengxia { DengxiaSerif.shared.prepare() }
        log(startupLog.0, startupLog.1)
    }

    /// 接上 App 日志器，把启动阶段缓存的几行写出去。
    func attachLogger(_ logger: AppLogger) {
        logSink = { [weak logger] message, level in logger?.log(message, category: .theme, level: level) }
        let buffered = bufferedLogs
        bufferedLogs.removeAll()
        for (message, level) in buffered { logSink?(message, level) }
    }

    private func log(_ message: String, _ level: LogLevel = .info) {
        if let logSink {
            logSink(message, level)
        } else {
            bufferedLogs.append((message, level))
        }
    }

    func apply(_ skin: AppSkin) {
        apply(theme: .builtin(skin))
    }

    /// 切到内置或已安装的主题；导入主题解析失败时抛出校验问题，当前主题不变。
    /// 启用导入的主题需要 Pro，未解锁时抛 `PremiumRequiredError`，当前主题不变。
    func apply(themeID: String, systemScheme: ColorScheme? = nil) throws {
        if let builtin = AppTheme.builtin(id: themeID) {
            if let feature = builtin.requiredFeature {
                do {
                    try premiumGate?.require(feature)
                } catch {
                    log("apply blocked id=\(builtin.id) reason=premiumRequired", .info)
                    throw error
                }
            }
            apply(theme: builtin, systemScheme: systemScheme)
        } else {
            do {
                try premiumGate?.require(.themeImport)
            } catch {
                log("apply blocked id=\(themeID) reason=premiumRequired", .info)
                throw error
            }
            do {
                apply(theme: try library.load(id: themeID).theme)
            } catch {
                let issues = (error as? ThemeManifest.LoadError)?.issues ?? []
                log("apply failed id=\(themeID) issues=\(issues.count) first=\(issues.first?.description ?? error.localizedDescription)", .error)
                throw error
            }
        }
    }

    /// 界面操作先等待首次权益结果，避免冷启动时把已购买用户误拦下。
    func applyResolved(themeID: String, systemScheme: ColorScheme? = nil) async throws {
        if let builtin = AppTheme.builtin(id: themeID) {
            if let feature = builtin.requiredFeature {
                try await premiumGate?.requireResolved(feature)
            }
        } else {
            try await premiumGate?.requireResolved(.themeImport)
        }
        try Task.checkCancellation()
        try apply(themeID: themeID, systemScheme: systemScheme)
    }

    func reloadInstalled() {
        libraryRevision &+= 1
        publishLibrary(library.snapshot())
    }

    /// 列表打开时在后台扫描，安装/删除期间得到的旧快照必须重读。
    func reloadInstalledInBackground() async {
        while !Task.isCancelled {
            let revision = libraryRevision
            let library = library
            let snapshot = await Task.detached(priority: .userInitiated) { library.snapshot() }.value
            guard !Task.isCancelled else { return }
            guard revision == libraryRevision else { continue }
            publishLibrary(snapshot)
            return
        }
    }

    private func publishLibrary(_ snapshot: ThemeLibrary.Snapshot) {
        installedThemes = snapshot.themes
        installed = snapshot.entries
        let counts = (usable: installed.filter(\.isUsable).count, broken: installed.filter { !$0.isUsable }.count)
        if lastLibraryCounts.map({ $0.usable != counts.usable || $0.broken != counts.broken }) ?? true {
            lastLibraryCounts = counts
            let broken = installed.filter { !$0.isUsable }.map { "\($0.id): \($0.issues.first?.description ?? "?")" }
            log("library usable=\(counts.usable) broken=\(counts.broken)"
                + (broken.isEmpty ? "" : " [" + broken.joined(separator: "; ") + "]"),
                counts.broken > 0 ? .warning : .info)
        }
    }

    func isInstalled(id: String) -> Bool { library.contains(id: id) }

    /// 预览只读已加载的快照，SwiftUI 更新时不重复读取磁盘。
    func installedTheme(id: String) -> AppTheme? { installedThemes[id] }

    /// 读取用户选的主题文件（最大 20 MB 的 zip，放到后台读），读完弹出确认页。
    func beginImport(from url: URL) {
        Task { await readImport(from: url) }
    }

    /// 同上，可等待：返回时这次读取已经完成，结果已弹出或进了队列。调用方要保证返回之前
    /// `url` 的安全访问权限一直有效（`read` 内部也会再申请一次）。
    /// 同时来的多个导入（例如设置里正在读，又从文件 App 打开了一个）按顺序读取、按顺序弹出，不会丢。
    func readImport(from url: URL) async {
        let previous = lastRead
        readsInFlight += 1
        isReadingImport = true
        log("import read start file=\(url.lastPathComponent) inFlight=\(readsInFlight)")
        let task = Task { @MainActor [weak self] in
            await previous?.value
            let started = Date()
            let request = await Task.detached(priority: .userInitiated) { ThemeImportRequest.read(url) }.value
            guard let self else { return }
            self.readsInFlight -= 1
            self.isReadingImport = self.readsInFlight > 0
            self.logReadResult(request, milliseconds: Int(Date().timeIntervalSince(started) * 1000))
            self.present(request)
        }
        lastRead = task
        await task.value
    }

    private func logReadResult(_ request: ThemeImportRequest, milliseconds: Int) {
        switch request.result {
        case let .success(candidate):
            let summary = candidate.summary
            log("import read ok file=\(request.fileName) id=\(summary.id) name=\(summary.name) base=\(summary.base.rawValue)"
                + " version=\(summary.version ?? "-") ignored=\(candidate.ignoredFiles.count)"
                + " replacing=\(library.contains(id: summary.id)) ms=\(milliseconds)")
        case let .failure(error):
            let reason: String
            switch error {
            case .unreadable: reason = "unreadable"
            case .tooLarge: reason = "tooLarge"
            case .notAPackage: reason = "notATheme"
            case .tooManyEntries: reason = "tooManyEntries"
            case let .unsafePath(path): reason = "unsafePath(\(path))"
            case .missingManifest: reason = "missingManifest"
            case let .multipleManifests(paths): reason = "multipleManifests(\(paths.count))"
            case .invalid: reason = "invalid"
            }
            log("import read failed file=\(request.fileName) reason=\(reason) issues=\(error.issues.count)"
                + (error.issues.isEmpty ? "" : " first=\(error.issues[0].description)") + " ms=\(milliseconds)", .warning)
        }
    }

    private func present(_ request: ThemeImportRequest) {
        queuedImports.append(request)
        presentNextQueuedImport()
        if pendingImport?.id != request.id {
            log("import queued file=\(request.fileName) waiting=\(queuedImports.count)")
        }
    }

    /// 确认页关掉但没有安装（取消、完成、下滑关闭）。
    func noteImportDismissedWithoutInstall(_ request: ThemeImportRequest) {
        switch request.result {
        case let .success(candidate): log("import cancelled file=\(request.fileName) id=\(candidate.summary.id)")
        case .failure: log("import closed file=\(request.fileName) (not installable)")
        }
    }

    /// 由实际的 sheet 关闭回调推进队列，不依赖动画时长，也不让新读取插队。
    func importPresentationDidDismiss() {
        guard pendingImport == nil else { return }
        isDismissingImport = false
        presentNextQueuedImport()
    }

    private func presentNextQueuedImport() {
        guard pendingImport == nil, !isDismissingImport, !queuedImports.isEmpty else { return }
        pendingImport = queuedImports.removeFirst()
    }

    /// 安装导入的主题。`activate` 为真、或替换的正是当前主题时，立即切过去（界面重建）。
    func install(_ candidate: ThemePackage.Candidate, activate: Bool) throws {
        if activate || candidate.summary.id == theme.id {
            try premiumGate?.require(.themeImport)
        }
        let id = candidate.summary.id
        let replacing = library.contains(id: id)
        do {
            try library.install(candidate)
        } catch {
            log("install failed id=\(id) error=\(error.localizedDescription)", .error)
            throw error
        }
        log("install ok id=\(id) name=\(candidate.summary.name) replaced=\(replacing) activate=\(activate)")
        libraryRevision &+= 1
        var entries = installed.filter { $0.id != id }
        entries.append(.init(id: id, summary: candidate.summary, issues: []))
        entries.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        var themes = installedThemes
        themes[id] = candidate.theme
        publishLibrary(.init(entries: entries, themes: themes))
        if activate || candidate.summary.id == theme.id {
            apply(theme: candidate.theme)
        }
    }

    func installResolved(_ candidate: ThemePackage.Candidate, activate: Bool) async throws {
        if activate || candidate.summary.id == theme.id {
            // 在替换磁盘文件之前确认权益，避免被拦截后只安装了一半。
            try await premiumGate?.requireResolved(.themeImport)
        }
        try Task.checkCancellation()
        try install(candidate, activate: activate)
    }

    /// 失去 Pro 时：正在用导入主题就换回它的基础皮肤。主题文件保留，恢复购买后可以再选。
    func revertInstalledThemeAfterDowngrade() {
        guard AppTheme.builtin(id: theme.id) == nil else { return }
        log("downgrade revert id=\(theme.id) to=\(theme.base.rawValue)", .warning)
        apply(theme.base)
    }

    /// 失去权益时：正在用付费的内置主题（灯下）就换回它的基础皮肤（纸墨）。
    func revertPremiumBuiltinThemeAfterDowngrade(locked: Set<PremiumFeature>) {
        guard let feature = theme.requiredFeature, locked.contains(feature) else { return }
        log("downgrade revert id=\(theme.id) to=\(theme.base.rawValue)", .warning)
        apply(theme.base)
    }

    /// 删除已安装的主题；删的是当前主题时退回它的基础皮肤。
    func remove(id: String) throws {
        let wasActive = theme.id == id
        do {
            try library.remove(id: id)
        } catch {
            log("remove failed id=\(id) error=\(error.localizedDescription)", .error)
            throw error
        }
        log("remove ok id=\(id) wasActive=\(wasActive)")
        if theme.id == id {
            apply(theme.base)
        } else if defaults.string(forKey: Self.themeDefaultsKey) == id {
            // 启动时读失败退回了内置皮肤、但选择还留着：删掉后就不再提示。
            defaults.set(theme.id, forKey: Self.themeDefaultsKey)
            fallbackReason = nil
        }
        libraryRevision &+= 1
        var themes = installedThemes
        themes.removeValue(forKey: id)
        publishLibrary(.init(entries: installed.filter { $0.id != id }, themes: themes))
    }

    /// 换进 / 换出灯下时顺带切换阅读主题：灯下的「正文」就是灯下纸。
    /// 换出时，如果还停在灯下纸 / 灯下（夜），就还原换进之前的阅读主题；用户导入的阅读主题（负索引）不动。
    private func syncDengxiaReaderTheme(from old: AppTheme, to new: AppTheme) {
        let key = "reader.theme.index"
        let savedKey = "dengxia.previousReaderThemeIndex"
        let wasDengxia = old.layout.readerChrome.isDengxia
        let isDengxia = new.layout.readerChrome.isDengxia
        guard wasDengxia != isDengxia else { return }
        let paper = ReaderThemeOption.presets.first { $0.id == ReaderThemeOption.dengxiaPaperID }?.storageIndex
        let night = ReaderThemeOption.presets.first { $0.id == ReaderThemeOption.dengxiaNightID }?.storageIndex
        guard let paper, let night else { return }
        let current = defaults.integer(forKey: key)
        if isDengxia {
            guard current >= 0, current != paper, current != night else { return }
            defaults.set(current, forKey: savedKey)
            defaults.set(paper, forKey: key)
        } else {
            if current == paper || current == night, defaults.object(forKey: savedKey) != nil {
                defaults.set(defaults.integer(forKey: savedKey), forKey: key)
            }
            defaults.removeObject(forKey: savedKey)
        }
    }

    private static func migrateRetiredThemes(in defaults: UserDefaults) {
        let id = defaults.string(forKey: themeDefaultsKey)
        let savedKey = "yelan.previousReaderThemeIndex"
        let currentKey = "reader.theme.index"
        // A custom background (negative index) or a different paper chosen
        // explicitly must never be overwritten when the app skin is retired.
        if id == AppTheme.yelanID, (22...25).contains(defaults.integer(forKey: currentKey)),
           let previous = defaults.object(forKey: savedKey) as? Int {
            defaults.set(previous, forKey: currentKey)
        }
        for key in [currentKey, "reader.theme.previousIndex", "reader.theme.preferredNightIndex", "dengxia.previousReaderThemeIndex"] {
            guard let index = defaults.object(forKey: key) as? Int else { continue }
            let migrated = ReaderThemeOption.canonicalStorageIndex(index)
            if index != migrated { defaults.set(migrated, forKey: key) }
        }
        for key in [savedKey, "blackHole.appearance", "yelan.appearance"] where defaults.object(forKey: key) != nil {
            defaults.removeObject(forKey: key)
        }
        guard id == AppTheme.blackHoleID || id == AppTheme.yelanID else { return }
        defaults.set(AppSkin.refined.rawValue, forKey: AppSkin.defaultsKey)
        defaults.set(AppTheme.refined.id, forKey: themeDefaultsKey)
    }

    private func apply(theme: AppTheme, systemScheme: ColorScheme? = nil) {
        syncDengxiaReaderTheme(from: self.theme, to: theme)
        log("apply id=\(theme.id) name=\(theme.title) base=\(theme.base.rawValue) previous=\(self.theme.id) revision=\(revision + 1)")
        defaults.set(theme.id, forKey: Self.themeDefaultsKey)
        // 也写基础皮肤：降级到只认 app.skin 的旧版本时还能保持相近的外观。
        defaults.set(theme.base.rawValue, forKey: AppSkin.defaultsKey)
        AppTheme.current = theme
        if theme.layout.homeHeader.isDengxia { DengxiaSerif.shared.prepare() }
        // 先让全局取色与 UIKit 外观代理就绪，再让 SwiftUI 用同一个版本刷新页面。
        #if canImport(UIKit)
        InkPaperAppearance.apply()
        #endif
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if fallbackReason != nil { fallbackReason = nil }
            selection = Selection(theme: theme, revision: revision &+ 1)
        }
        notifications.post(name: .appSkinDidChange, object: self)
    }
}

extension Notification.Name {
    static let appSkinDidChange = Notification.Name("appSkinDidChange")
}

private struct AppSkinEnvironmentKey: EnvironmentKey {
    static let defaultValue = AppSkin.classic
}

private struct AppThemeEnvironmentKey: EnvironmentKey {
    static let defaultValue: AppTheme? = nil
}

extension EnvironmentValues {
    /// 同一基础皮肤也会有不同主题。按实例传递，保证替换同 ID 的导入主题也会刷新。
    var appTheme: AppTheme? {
        get { self[AppThemeEnvironmentKey.self] }
        set { self[AppThemeEnvironmentKey.self] = newValue }
    }

    var appSkin: AppSkin {
        get { self[AppSkinEnvironmentKey.self] }
        set { self[AppSkinEnvironmentKey.self] = newValue }
    }
}

#if DEBUG
/// Only exposed to the explicit UI-test probe; no user data is logged.
struct AppSkinStateSnapshot: Encodable {
    let rootObjectIDs: [String]
    let searchKeyword: String
    let searchResultTitles: [String]
    let shelfTitles: [String]
    let listeningSessionID: String

    var encoded: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(self) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}
#endif
