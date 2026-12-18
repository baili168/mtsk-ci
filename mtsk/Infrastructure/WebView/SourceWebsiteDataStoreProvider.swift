//
//  SourceWebsiteDataStoreProvider.swift
//  mtsk
//
//  Cookie 按书源分区（PR3）：WebKit 网站数据存储按书源拆开。原生 Cookie 分区见
//  CookieManager / ScopedCookieJar。
//

import CryptoKit
import Foundation
import WebKit

/// 每个书源一个 `WKWebsiteDataStore`：书源 A 写进 WebKit 的 Cookie、localStorage 等网站数据，
/// 书源 B 的页面读不到，也收不进 B 的 Cookie 分区。书源不再使用 `.default()`。
///
/// - iOS 17+：`WKWebsiteDataStore(forIdentifier:)`，按书源持久化，标识由
///   `storeIdentifier(forPartitionKey:)` 从书源 key 确定性地算出。
/// - iOS 15/16：进程内每个书源缓存一个 `.nonPersistent()`。跨启动的登录态靠 CookieManager
///   分区（Keychain）在加载前注入；localStorage / IndexedDB 不跨启动保留。
/// - 没有书源（`.unscoped`）：每次一个新的 `.nonPersistent()`，不缓存。
///
/// 两条路径的会话 Cookie 都靠原生分区注入跨启动：WebKit 的持久 store 一般也不保留它们。
@MainActor
final class SourceWebsiteDataStoreProvider {
    enum Backend: Equatable, Sendable {
        /// iOS 17+ 按书源持久化，更低版本退回进程内 nonPersistent。
        case automatic
        /// 一律进程内 nonPersistent：测试，以及 DEBUG 下在新系统上验证 iOS 15/16 路径。
        case nonPersistentOnly
    }

    static let shared = SourceWebsiteDataStoreProvider()

    /// DEBUG 启动参数 `-MTSKForceNonPersistentWebStores YES` 让 `.shared` 走 iOS 15/16 路径。
    nonisolated static let forceNonPersistentDefaultsKey = "MTSKForceNonPersistentWebStores"

    nonisolated static let legacyDefaultStoreClearedKey = "mtsk.webkit.legacyDefaultStore.cleared.v1"

    /// 书源 key → store 标识的 UUIDv5 命名空间。**永远不能改**：改了每个书源的 WebKit
    /// 数据都会变成孤儿，等于所有书源都退出网页登录。
    nonisolated static let storeNamespace = UUID(uuidString: "BCE4B92F-5D76-4400-8AE6-345BECEAEF57")!

    let backend: Backend
    /// 后台 WebView 的空闲池，按书源分开；清除某个书源的数据时一并淘汰它的空闲 WebView。
    let pool: WebViewPool
    /// 香色普通页和嗅探页各自复用实例。清除书源或发生内存压力时与通用池一起回收。
    let xbsPagePool = WebViewPool(maxIdle: XBSWebViewLoader.poolSize, reusePolicy: .oldestAfterBlankNavigation)
    let xbsSniffPool = WebViewPool(maxIdle: XBSWebViewLoader.poolSize, reusePolicy: .oldestAfterBlankNavigation)
    let xbsPageSlots = XBSWebViewSlots(limit: XBSWebViewLoader.poolSize)
    let xbsSniffSlots = XBSWebViewSlots(limit: XBSWebViewLoader.poolSize)
    /// 只记标识前缀和数量，不记书源 key、Cookie 名或值。
    var logger: AppLogger?
    private var stores: [String: WKWebsiteDataStore] = [:]
    private let legacyDefaultStore: () -> WKWebsiteDataStore
    private let defaults: UserDefaults
    private var isClearingLegacyDefaultStore = false
    private var legacyCleanupTask: Task<Bool, Never>?

    init(
        backend: Backend? = nil,
        pool: WebViewPool? = nil,
        legacyDefaultStore: @escaping () -> WKWebsiteDataStore = { .default() },
        defaults: UserDefaults = .standard
    ) {
        self.backend = backend ?? Self.defaultBackend()
        self.pool = pool ?? WebViewPool(maxIdle: 2)
        self.legacyDefaultStore = legacyDefaultStore
        self.defaults = defaults
    }

    /// 书源的 store 是否跨启动保留。
    var persistsAcrossLaunches: Bool {
        guard backend == .automatic else { return false }
        if #available(iOS 17.0, *) { return true }
        return false
    }

    /// `owner` 的 WebView 应该用的 store。同一书源每次返回同一个实例；`.unscoped` 每次新建。
    /// 注意 WebKit 只在有 WebView 跑在 store 上之后才可靠地读写 Cookie：先建 WebView 再同步。
    func dataStore(for owner: CookieOwner) -> WKWebsiteDataStore {
        guard let key = Self.sourcePartitionKey(of: owner) else { return .nonPersistent() }
        if let cached = stores[key] { return cached }
        let store = makeStore(forPartitionKey: key)
        stores[key] = store
        logger?.logRuntime(
            "webkit store opened id=\(Self.logID(forPartitionKey: key)) persistent=\(store.isPersistent)",
            category: "webview",
            level: .info
        )
        return store
    }

    /// 空白或 nil 的 key 视为没有书源。
    func dataStore(forSourceKey sourceKey: String?) -> WKWebsiteDataStore {
        dataStore(for: CookieOwner(sourceKey: sourceKey))
    }

    /// 启动时调用一次，重复调用返回同一个任务。仍使用 `.default()` 的页面
    /// 加载前要先 `waitForLegacyDefaultStoreCleanup()`，免得清理把它刚写的数据删掉。
    @discardableResult
    func startLegacyDefaultStoreCleanup() -> Task<Bool, Never> {
        if let legacyCleanupTask { return legacyCleanupTask }
        let task = Task { await self.clearLegacyDefaultStoreIfNeeded() }
        legacyCleanupTask = task
        return task
    }

    /// 等一次性清理结束；没启动过清理时立即返回。
    func waitForLegacyDefaultStoreCleanup() async {
        _ = await legacyCleanupTask?.value
    }

    /// 旧共享 store 没有属主信息，只清理、不迁移。完成回调前不写标记，崩溃后可重试。
    /// 与原生 Cookie 归属迁移没有先后依赖；书源 store 不受影响。
    func clearLegacyDefaultStoreIfNeeded() async -> Bool {
        guard !defaults.bool(forKey: Self.legacyDefaultStoreClearedKey),
              !isClearingLegacyDefaultStore else { return false }
        isClearingLegacyDefaultStore = true
        defer { isClearingLegacyDefaultStore = false }
        let store = legacyDefaultStore()
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            store.removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                modifiedSince: .distantPast
            ) { continuation.resume() }
        }
        defaults.set(true, forKey: Self.legacyDefaultStoreClearedKey)
        logger?.logRuntime(
            "webkit legacy default store cleared cookies=\(cookies.count)",
            category: "webview",
            level: .info
        )
        return true
    }

    /// 退出登录：清掉这个书源 store 里的全部网站数据（Cookie、localStorage、IndexedDB、
    /// 缓存……）并淘汰它的空闲 WebView，其他书源和 `.default()` 不受影响。返回清除前的 Cookie 数。
    ///
    /// 持久化 store 即使本次启动还没打开过也会打开再清（磁盘上有上次的数据）；进程内的
    /// nonPersistent store 没创建过就没有数据。用 `removeData` 而不是删除整个 store：
    /// 登录页可能正开着，store 在用时 `WKWebsiteDataStore.remove(forIdentifier:)` 会失败。
    func clearWebsiteData(for owner: CookieOwner) async -> Int {
        guard let key = Self.sourcePartitionKey(of: owner) else { return 0 }
        pool.evict(key: key)
        xbsPagePool.evict(key: key)
        xbsSniffPool.evict(key: key)
        let store: WKWebsiteDataStore
        if let cached = stores[key] {
            store = cached
        } else if persistsAcrossLaunches {
            store = dataStore(for: owner)
        } else {
            return 0
        }
        let cookies: [HTTPCookie] = await withCheckedContinuation { continuation in
            store.httpCookieStore.getAllCookies { continuation.resume(returning: $0) }
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            store.removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                modifiedSince: .distantPast
            ) { continuation.resume() }
        }
        logger?.logRuntime(
            "webkit store cleared id=\(Self.logID(forPartitionKey: key)) cookies=\(cookies.count)",
            category: "webview",
            level: .info
        )
        return cookies.count
    }

    /// 书源分区 key → store 标识：UUIDv5（RFC 9562 §5.5），SHA-1(namespace ‖ UTF-8(NFC(key)))。
    ///
    /// 原样使用 `CookieOwner.partitionKey`，与原生分区一一对应：不做 URL 规范化
    /// （`https://x` 与 `https://x/` 是两个分区）。先转 NFC：String 按标准等价比较，
    /// 原生分区把两种写法当成同一个，字节却不同。算法和 `storeNamespace` 都不能改。
    nonisolated static func storeIdentifier(forPartitionKey key: String) -> UUID {
        var name = withUnsafeBytes(of: storeNamespace.uuid) { Data($0) }
        name.append(contentsOf: key.precomposedStringWithCanonicalMapping.utf8)
        var bytes = Array(Insecure.SHA1.hash(data: name).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    // MARK: - Private

    private func makeStore(forPartitionKey key: String) -> WKWebsiteDataStore {
        if backend == .automatic, #available(iOS 17.0, *) {
            return WKWebsiteDataStore(forIdentifier: Self.storeIdentifier(forPartitionKey: key))
        }
        return .nonPersistent()
    }

    /// 书源的分区 key；没有书源（含空白 key）为 nil。
    private nonisolated static func sourcePartitionKey(of owner: CookieOwner) -> String? {
        guard case .source = owner else { return nil }
        let key = owner.partitionKey
        return key.isEmpty ? nil : key
    }

    private nonisolated static func logID(forPartitionKey key: String) -> String {
        String(storeIdentifier(forPartitionKey: key).uuidString.prefix(8))
    }

    /// 内存压力下释放空闲池中的 WebView 实例
    @MainActor
    func clearIdleWebViews() {
        pool.clearIdle()
        xbsPagePool.clearIdle()
        xbsSniffPool.clearIdle()
    }

    private static func defaultBackend() -> Backend {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: forceNonPersistentDefaultsKey) {
            return .nonPersistentOnly
        }
        #endif
        return .automatic
    }
}
