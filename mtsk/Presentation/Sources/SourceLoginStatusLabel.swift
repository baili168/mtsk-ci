import SwiftUI

/// Saved account fields are not proof of server authentication. Adapted
/// aggregate sources ask their account API; every other source with saved
/// login data shows logged in until one of its real requests is rejected
/// (SourceLoginRejectionStore). Check again on entry, after the login sheet
/// closes (including logout) and when a rejection is recorded.
struct SourceLoginStatusLabel: View {
    let source: StoredSource
    var loggedOutTitle = "登录 / 注册"
    /// 顶栏用：只显示短文字，不带图标。
    var compact = false
    var iconOnly = false

    @EnvironmentObject private var container: DependencyContainer
    var body: some View {
        SourceLoginBadge(source: source, loggedOutTitle: loggedOutTitle, compact: compact, iconOnly: iconOnly,
                         rejections: container.sourceLoginRejections, memory: container.sourceLoginRejections.displayMemory)
    }
}

private struct SourceLoginBadge: View {
    let source: StoredSource
    let loggedOutTitle: String
    let compact: Bool
    let iconOnly: Bool
    @ObservedObject var rejections: SourceLoginRejectionStore
    @ObservedObject var memory: SourceLoginStatusMemory
    @EnvironmentObject private var container: DependencyContainer
    @EnvironmentObject private var authCoordinator: SourceAuthenticationCoordinator

    private var key: SourceLoginStatusMemory.Key {
        .init(alias: source.alias, sourceURL: source.bookSourceUrl)
    }

    private var checkIdentity: String {
        "\(source.alias)::\(source.updatedAt.timeIntervalSince1970)::\(authCoordinator.pending?.id.uuidString ?? "idle")::\(memory.generation(for: source.alias))"
    }

    var body: some View {
        let shown = memory.status(for: key) ?? .checking
        Group {
            if iconOnly {
                Image(systemName: shown == .verified || shown == .savedUnverifiable
                      ? "person.crop.circle.fill" : "person.crop.circle")
                    .accessibilityValue(shown.compactTitle(loggedOut: "未登录"))
            } else if compact {
                Text(shown.compactTitle(loggedOut: "登录"))
            } else {
                Label(shown.title(loggedOut: loggedOutTitle),
                      systemImage: shown == .verified ? "person.crop.circle.badge.checkmark" : "person.badge.key")
            }
        }
        .task(id: checkIdentity) {
            let identity = checkIdentity
            let sourceKey = key
            guard authCoordinator.pending == nil, !Task.isCancelled else { return }
            let generation = memory.generation(for: sourceKey.alias)
            let service = container.legadoAccessActionService
            // Cookie/Keychain storage can be busy executing a source rule. A
            // toolbar badge must never block its neighbouring settings/search.
            let stored = source
            let probe = await Task.detached(priority: .utility) { () -> LegadoBookSource? in
                let model = LegadoExecutionSourceFactory.makeForAuthentication(from: stored)
                guard !service.storedLoginValues(for: model).isEmpty || service.hasStoredLoginCredential(for: model) else { return nil }
                return model
            }.value
            guard !Task.isCancelled, checkIdentity == identity, authCoordinator.pending == nil else { return }
            guard let legado = probe else {
                memory.set(.loggedOut, for: sourceKey, generation: generation)
                return
            }
            let result = await service.verifyLoginStatus(source: legado)
            guard !Task.isCancelled, checkIdentity == identity, memory.generation(for: sourceKey.alias) == generation else { return }
            let resolved = SourceLoginDisplayStatus(
                result,
                requestRejected: rejections.isRejected(alias: sourceKey.alias), previous: memory.status(for: sourceKey)
            )
            if case .unavailable = result {
                container.logger.logRuntime("source login check unavailable display=\(resolved)", category: "auth", level: .warning)
            }
            memory.set(resolved, for: sourceKey, generation: generation)
        }
    }
}

enum SourceLoginDisplayStatus: Equatable {
    case loggedOut
    case checking
    case pendingVerification
    case verified
    /// 书源没有专用登录校验器（不是已适配的聚合源；loginCheckJs 是响应变换，
    /// 不拿来探测），但已保存登录信息，且真实请求没被拒绝：按已登录展示。
    case savedUnverifiable
    /// 登录失效：专用校验器未通过，或（没有专用校验器时）书源的真实请求被拒绝。
    case unverified

    /// 新页面可以沿用同一书源的显示状态。没有成功记录时，网络异常只表示暂时无法核实。
    init(_ result: LegadoLoginVerificationResult, requestRejected: Bool = false, previous: Self? = nil) {
        switch result {
        case .verified: self = .verified
        case .notApplicable: self = requestRejected ? .unverified : .savedUnverifiable
        case .unverified: self = .unverified
        case .unavailable:
            if requestRejected || previous == .unverified { self = .unverified }
            else if previous == .verified { self = .verified }
            else { self = .pendingVerification }
        }
    }

    func title(loggedOut: String) -> String {
        switch self {
        case .loggedOut: return loggedOut
        case .checking: return "验证登录…"
        case .pendingVerification: return "登录待验证"
        case .verified, .savedUnverifiable: return "已登录"
        case .unverified: return "登录失效"
        }
    }

    func compactTitle(loggedOut: String) -> String {
        switch self {
        case .loggedOut: return loggedOut
        case .checking: return "验证中"
        case .pendingVerification: return "待验证"
        case .verified, .savedUnverifiable: return "已登录"
        case .unverified: return "登录失效"
        }
    }
}

/// 进程内记住每个书源最近一次的登录展示结论。
@MainActor
final class SourceLoginStatusMemory: ObservableObject {
    struct Key: Hashable {
        let alias: String
        let sourceURL: String
    }
    @Published private var values: [Key: SourceLoginDisplayStatus] = [:]
    private var generations: [String: Int] = [:]

    func status(for key: Key) -> SourceLoginDisplayStatus? { values[key] }
    func generation(for alias: String) -> Int { generations[alias] ?? 0 }

    func set(_ status: SourceLoginDisplayStatus, for key: Key, generation: Int) {
        guard generation == self.generation(for: key.alias), values[key] != status else { return }
        values[key] = status
    }

    func clear(alias: String) {
        generations[alias, default: 0] &+= 1
        values = values.filter { $0.key.alias != alias }
    }
}
