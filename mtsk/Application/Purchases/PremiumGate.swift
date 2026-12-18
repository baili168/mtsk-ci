//
//  PremiumGate.swift
//  mtsk
//
//  付费功能的统一判断与降级处理。
//
//  - 只有 Pro 入口对用户可见（`PremiumAvailability.isEntryVisible`）时才真正加锁；入口隐藏时一切照旧，
//    免得用户被锁住却找不到购买的地方。
//  - 只锁「动作」：导入、启用。终身版退款撤权后把正在用的导入主题 / 导入字体
//    换回默认，文件本身保留，重新购买或恢复后可以再选。
//

import Foundation
import Combine

/// 动作需要付费时抛出；界面据此弹出付费页，`errorDescription` 也能直接当提示文字。
struct PremiumRequiredError: LocalizedError, Equatable {
    let feature: PremiumFeature

    var errorDescription: String? {
        String(localized: "「\(feature.title)」需要\(feature.requiredEntitlement.title)，可在「设置 > 红笺墨语 Pro」中解锁。")
    }
}

struct PremiumEntitlementsUnavailableError: LocalizedError {
    var errorDescription: String? { String(localized: "暂时无法确认购买权益，请稍后重试。") }
}

@MainActor
final class PremiumGate {
    /// 给拿不到依赖容器的地方用（阅读外观面板、外部文件导入）。启动时由 `mtskApp` 设置。
    static var current: PremiumGate?

    let entitlements: EntitlementStore
    private let defaults: UserDefaults
    private var cancellable: AnyCancellable?
    /// 失去权益时要做的回退（换回默认主题、默认字体）。
    private var downgradeHandlers: [(Set<PremiumFeature>) -> Void] = []
    /// 权益（或「是否已有结果」）变化时通知，用于刷新依赖 `allows` 的列表（如字体选择器）。
    private var changeHandlers: [() -> Void] = []

    init(entitlements: EntitlementStore, defaults: UserDefaults = .standard) {
        self.entitlements = entitlements
        self.defaults = defaults
    }

    var isEnforced: Bool { PremiumAvailability.isEntryVisible() }

    func allows(_ feature: PremiumFeature) -> Bool {
        !isEnforced || entitlements.isUnlocked(feature)
    }

    func accessChanges(for feature: PremiumFeature) -> AnyPublisher<Bool, Never> {
        entitlements.$entitlements
            .map { [weak self] granted in
                self?.isEnforced != true || granted.contains(feature.requiredEntitlement)
            }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .eraseToAnyPublisher()
    }

    static func observedAccess(for feature: PremiumFeature) -> AnyPublisher<Bool, Never> {
        current?.accessChanges(for: feature) ?? Just(true).eraseToAnyPublisher()
    }

    func require(_ feature: PremiumFeature) throws {
        guard allows(feature) else { throw PremiumRequiredError(feature: feature) }
    }

    /// 「已确认」的判断：StoreKit 还没给出第一次结果时最多等 `timeout` 秒再判断，
    /// 避免老用户冷启动时（例如从别的 App 打开文件）因为权益还没读出来而被误拒。
    func requireResolved(_ feature: PremiumFeature, timeout: TimeInterval = 5) async throws {
        if isEnforced, !entitlements.hasResolvedAccess(to: feature) {
            let deadline = Date().addingTimeInterval(timeout)
            while isEnforced, !entitlements.hasResolvedAccess(to: feature), Date() < deadline {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        try Task.checkCancellation()
        // 超时只代表尚未确认，不能把已购买用户当成未购买并弹付费页。
        if isEnforced, !entitlements.hasResolvedAccess(to: feature) {
            throw PremiumEntitlementsUnavailableError()
        }
        try require(feature)
    }

    func onChange(_ handler: @escaping () -> Void) {
        changeHandlers.append(handler)
    }

    /// 注册降级回退；参数是当前不可用的付费功能。
    func onDowngrade(_ handler: @escaping (Set<PremiumFeature>) -> Void) {
        downgradeHandlers.append(handler)
    }

    /// 首次 StoreKit 查询和本机终身记录都已读取后才允许回退。
    func start() {
        guard cancellable == nil else { return }
        cancellable = entitlements.$entitlements
            .combineLatest(entitlements.$hasResolvedEntitlements)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, resolved in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for handler in self.changeHandlers { handler() }
                    if resolved { self.applyDowngradeIfNeeded() }
                }
            }
    }

    func applyDowngradeIfNeeded() {
        guard isEnforced, entitlements.hasResolvedEntitlements else { return }
        let locked = Set(PremiumFeature.allCases.filter { !entitlements.isUnlocked($0) })
        guard !locked.isEmpty else { return }
        for handler in downgradeHandlers { handler(locked) }
    }
}
