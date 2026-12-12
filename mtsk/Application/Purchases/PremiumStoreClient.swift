//
//  PremiumStoreClient.swift
//  mtsk
//
//  StoreKit 2 的薄封装。`EntitlementStore` 只依赖 `PremiumStoreClient` 协议，测试里换成桩。
//
//  只把苹果验证通过（`.verified`）的交易交给上层；未验证的交易一律当作不存在。
//

import Foundation
#if !SELF_SIGNED_FULL_ACCESS
import StoreKit
#endif

/// 一笔交易里决定权益所需的字段。
struct PremiumTransactionSnapshot: Sendable, Equatable {
    let productID: String
    let revocationDate: Date?
    let expirationDate: Date?
    /// 仅从已验证、处于宽限期的续订信息读取。
    let gracePeriodExpirationDate: Date?
    /// Only populated for verified, directly owned Pro lifetime transactions.
    let lifetimeRecord: LifetimePurchaseRecord?

    init(productID: String, revocationDate: Date? = nil, expirationDate: Date? = nil,
         gracePeriodExpirationDate: Date? = nil, lifetimeRecord: LifetimePurchaseRecord? = nil) {
        self.productID = productID
        self.revocationDate = revocationDate
        self.expirationDate = expirationDate
        self.gracePeriodExpirationDate = gracePeriodExpirationDate
        self.lifetimeRecord = lifetimeRecord
    }

    var accessExpirationDate: Date? {
        guard let gracePeriodExpirationDate else { return expirationDate }
        return max(expirationDate ?? gracePeriodExpirationDate, gracePeriodExpirationDate)
    }
}

/// 付费墙展示用的商品信息。
struct PremiumProductInfo: Sendable, Equatable, Identifiable {
    let id: String
    let displayName: String
    let description: String
    let displayPrice: String
    /// 订阅周期的中文描述（如「每月」）；非订阅为 nil。
    let periodDescription: String?

    var product: PremiumProduct? { PremiumProduct(rawValue: id) }
}

struct PremiumTransactionDelivery: Sendable {
    let snapshot: PremiumTransactionSnapshot
    /// Finish only after the consumer has processed the verified transaction.
    var finish: @Sendable () async -> Void = {}
}

enum PremiumPurchaseOutcome: Sendable {
    case purchased(PremiumTransactionDelivery)
    /// 等待家长批准或银行确认，结果稍后经 `transactionUpdates` 送达。
    case pending
    case cancelled
}

enum PremiumStoreError: LocalizedError, Equatable {
    case productUnavailable(String)
    case failedVerification

    var errorDescription: String? {
        switch self {
        case .productUnavailable:
            return "暂时无法获取该商品，请检查网络后重试。"
        case .failedVerification:
            return "这笔购买未能通过 App Store 验证，请稍后用「恢复购买」重试。"
        }
    }
}

protocol PremiumStoreClient: Sendable {
    func loadProducts(ids: [String]) async throws -> [PremiumProductInfo]
    /// 当前有效的已验证交易（非消耗型 + 有效订阅）。
    func currentEntitlements() async -> [PremiumTransactionSnapshot]
    /// Best-effort history lookup. Absence is not evidence of revocation.
    func lifetimeRevocations() async -> [LifetimePurchaseRecord]
    func purchase(productID: String) async throws -> PremiumPurchaseOutcome
    /// 「恢复购买」：让 App Store 重新同步交易。
    func sync() async throws
    /// 已验证的交易变化（别的设备购买、兑换码、退款、续订）。
    func transactionUpdates() -> AsyncStream<PremiumTransactionDelivery>
}

extension PremiumStoreClient {
    func lifetimeRevocations() async -> [LifetimePurchaseRecord] { [] }
}

#if SELF_SIGNED_FULL_ACCESS
/// The existing self-signed policy resolves access locally. This client never delivers a transaction.
struct StoreKitPremiumClient: PremiumStoreClient {
    func loadProducts(ids: [String]) async throws -> [PremiumProductInfo] { [] }
    func currentEntitlements() async -> [PremiumTransactionSnapshot] { [] }
    func transactionUpdates() -> AsyncStream<PremiumTransactionDelivery> {
        AsyncStream { $0.finish() }
    }
    func purchase(productID: String) async throws -> PremiumPurchaseOutcome {
        throw PremiumStoreError.productUnavailable(productID)
    }
    func sync() async throws { throw PremiumStoreError.productUnavailable("") }
}
#else
/// 真实的 StoreKit 2 实现。
actor StoreKitPremiumClient: PremiumStoreClient {
    private var productsByID: [String: Product] = [:]

    func loadProducts(ids: [String]) async throws -> [PremiumProductInfo] {
        let products = try await Product.products(for: ids)
        for product in products {
            productsByID[product.id] = product
        }
        return products.map(Self.info(for:))
    }

    nonisolated func currentEntitlements() async -> [PremiumTransactionSnapshot] {
        var snapshots: [PremiumTransactionSnapshot] = []
        for await result in Transaction.currentEntitlements {
            guard let delivery = await Self.verifiedDelivery(from: result) else { continue }
            snapshots.append(delivery.snapshot)
        }
        return snapshots
    }

    func purchase(productID: String) async throws -> PremiumPurchaseOutcome {
        let product: Product
        if let cached = productsByID[productID] {
            product = cached
        } else if let fetched = try await Product.products(for: [productID]).first {
            productsByID[productID] = fetched
            product = fetched
        } else {
            throw PremiumStoreError.productUnavailable(productID)
        }

        switch try await product.purchase() {
        case let .success(verification):
            guard let delivery = await Self.verifiedDelivery(from: verification) else {
                throw PremiumStoreError.failedVerification
            }
            return .purchased(delivery)
        case .pending:
            return .pending
        case .userCancelled:
            return .cancelled
        @unknown default:
            return .cancelled
        }
    }

    nonisolated func sync() async throws {
        try await AppStore.sync()
    }

    nonisolated func lifetimeRevocations() async -> [LifetimePurchaseRecord] {
        let productID = PremiumProduct.proLifetime.rawValue
        let history: Transaction.Transactions
        if #available(iOS 18.4, *) {
            history = Transaction.all(for: productID)
        } else {
            history = Transaction.all
        }
        var revocations: [LifetimePurchaseRecord] = []
        for await result in history {
            guard case let .verified(transaction) = result,
                  transaction.productID == productID, transaction.revocationDate != nil,
                  let record = await Self.verifiedDelivery(from: result)?.snapshot.lifetimeRecord else { continue }
            revocations.append(record)
        }
        return revocations
    }

    nonisolated func transactionUpdates() -> AsyncStream<PremiumTransactionDelivery> {
        AsyncStream { continuation in
            // Approval and refund updates affect visible access. Avoid background QoS,
            // which can defer StoreKit listener initialization under system load.
            let task = Task.detached(priority: .utility) {
                for await result in Transaction.updates {
                    if let delivery = await Self.verifiedDelivery(from: result) {
                        continuation.yield(delivery)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func verifiedDelivery(from result: VerificationResult<Transaction>) async -> PremiumTransactionDelivery? {
        guard case let .verified(transaction) = result else { return nil }
        var gracePeriodExpirationDate: Date?
        if transaction.productType == .autoRenewable,
           let status = await transaction.subscriptionStatus,
           status.state == .inGracePeriod,
           case let .verified(statusTransaction) = status.transaction,
           statusTransaction.id == transaction.id,
           case let .verified(renewalInfo) = status.renewalInfo {
            gracePeriodExpirationDate = renewalInfo.gracePeriodExpirationDate
        }
        let lifetimeRecord: LifetimePurchaseRecord?
        if transaction.productID == PremiumProduct.proLifetime.rawValue,
           transaction.productType == .nonConsumable, transaction.ownershipType == .purchased {
            let environment: String
            if #available(iOS 16.0, *) {
                environment = transaction.environment.rawValue
            } else {
                environment = transaction.environmentStringRepresentation
            }
            let appTransactionID = transaction.appTransactionID
            lifetimeRecord = LifetimePurchaseRecord(
                productID: transaction.productID, transactionID: transaction.id,
                originalTransactionID: transaction.originalID,
                appTransactionID: appTransactionID.isEmpty ? nil : appTransactionID,
                purchaseDate: transaction.purchaseDate, signedDate: transaction.signedDate,
                revocationDate: transaction.revocationDate, environment: environment.lowercased(),
                signedTransactionJWS: result.jwsRepresentation
            )
        } else {
            lifetimeRecord = nil
        }
        let snapshot = PremiumTransactionSnapshot(
            productID: transaction.productID,
            revocationDate: transaction.revocationDate,
            expirationDate: transaction.expirationDate,
            gracePeriodExpirationDate: gracePeriodExpirationDate,
            lifetimeRecord: lifetimeRecord
        )
        return PremiumTransactionDelivery(snapshot: snapshot) { await transaction.finish() }
    }

    private static func info(for product: Product) -> PremiumProductInfo {
        PremiumProductInfo(
            id: product.id,
            displayName: product.displayName,
            description: product.description,
            displayPrice: product.displayPrice,
            periodDescription: product.subscription.map { periodDescription($0.subscriptionPeriod) }
        )
    }

    static func periodDescription(_ period: Product.SubscriptionPeriod) -> String {
        periodDescription(value: period.value, unit: period.unit)
    }

    static func periodDescription(value: Int, unit: Product.SubscriptionPeriod.Unit) -> String {
        let unitName: String
        switch unit {
        case .day: unitName = "天"
        case .week: unitName = "周"
        case .month: unitName = "月"
        case .year: unitName = "年"
        @unknown default: unitName = "期"
        }
        if value == 1 {
            return unit == .day ? "每天" : "每\(unitName)"
        }
        let counter = unit == .month ? "个月" : unitName
        return "每 \(value) \(counter)"
    }
}
#endif
