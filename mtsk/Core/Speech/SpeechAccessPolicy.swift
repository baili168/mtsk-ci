//
//  SpeechAccessPolicy.swift
//  mtsk
//
//  听书语音权限与官方模型试听配额的统一裁决层（单一事实来源）。
//  - iOS 系统语音：所有用户免费不限时长。
//  - 自定义第三方语音（BYOK 云端模型 / 导入语音包）：需要 Pro（`.customThirdPartyTTS`）。
//  - 官方模型：Pro（或 AI 听书订阅）不限时长；非 Pro 每日试听限 30 分钟。
//  - 多人朗读：需要 Pro（`.multiRoleListening`），非 Pro 仅单人朗读。
//

import Foundation

enum SpeechProfileTier: Equatable, Sendable {
    /// iOS 系统内置语音（免费基础能力）
    case system
    /// 官方云端模型（非 Pro 每日限试听 30 分钟，Pro 不限时长）
    case official
    /// 自定义第三方模型（BYOK 云端接口）与导入语音包（HttpTTS / 离线模型包），需 Pro
    case customThirdParty
}

extension TTSProviderProfile {
    var accessTier: SpeechProfileTier {
        if isOfficial { return .official }
        if kind == .system { return .system }
        return .customThirdParty
    }
}

enum SpeechProfileAccessDecision: Equatable {
    case allowed
    case requiresPremium(PremiumFeature)
    case officialQuotaExhausted(resetsAt: Date)

    var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }
}

struct OfficialListeningQuotaExhaustedError: LocalizedError, Equatable {
    let dailyLimitSeconds: TimeInterval
    let resetsAt: Date

    var errorDescription: String? {
        let minutes = max(1, Int(round(dailyLimitSeconds / 60.0)))
        return String(localized: "今日官方模型 \(minutes) 分钟试听额度已用完，明日 0 点自动恢复。升级红笺墨语 Pro 可不限时长使用，或改用 iOS 系统语音继续。")
    }
}

@MainActor
enum SpeechAccessPolicy {
    static func allowsMultiRole() -> Bool {
        allowsMultiRole(gate: PremiumGate.current)
    }

    static func allowsMultiRole(gate: PremiumGate?) -> Bool {
        gate?.allows(.multiRoleListening) ?? true
    }

    static func allowsCustomThirdPartyTTS() -> Bool {
        allowsCustomThirdPartyTTS(gate: PremiumGate.current)
    }

    static func allowsCustomThirdPartyTTS(gate: PremiumGate?) -> Bool {
        gate?.allows(.customThirdPartyTTS) ?? true
    }

    static func hasUnlimitedOfficialListening() -> Bool {
        hasUnlimitedOfficialListening(gate: PremiumGate.current)
    }

    static func hasUnlimitedOfficialListening(gate: PremiumGate?) -> Bool {
        guard let gate else { return true }
        return gate.allows(.officialUnlimitedListening)
            || gate.allows(.customThirdPartyTTS)
            || gate.allows(.officialAIListening)
    }

    static func decision(
        for profile: TTSProviderProfile,
        quota: OfficialListeningQuotaStore? = nil,
        at date: Date? = nil
    ) -> SpeechProfileAccessDecision {
        decision(for: profile, gate: PremiumGate.current, quota: quota ?? .shared, at: date)
    }

    static func decision(
        for profile: TTSProviderProfile,
        gate: PremiumGate?,
        quota: OfficialListeningQuotaStore,
        at date: Date? = nil
    ) -> SpeechProfileAccessDecision {
        switch profile.accessTier {
        case .system:
            return .allowed
        case .customThirdParty:
            guard allowsCustomThirdPartyTTS(gate: gate) else {
                return .requiresPremium(.customThirdPartyTTS)
            }
            return .allowed
        case .official:
            if hasUnlimitedOfficialListening(gate: gate) {
                return .allowed
            }
            if quota.isExhausted(at: date) {
                return .officialQuotaExhausted(resetsAt: quota.nextResetDate(from: date))
            }
            return .allowed
        }
    }

    static func requireAccess(
        for profile: TTSProviderProfile,
        quota: OfficialListeningQuotaStore? = nil,
        at date: Date? = nil
    ) throws {
        try requireAccess(for: profile, gate: PremiumGate.current, quota: quota ?? .shared, at: date)
    }

    static func requireAccess(
        for profile: TTSProviderProfile,
        gate: PremiumGate?,
        quota: OfficialListeningQuotaStore,
        at date: Date? = nil
    ) throws {
        switch decision(for: profile, gate: gate, quota: quota, at: date) {
        case .allowed:
            return
        case .requiresPremium(let feature):
            throw PremiumRequiredError(feature: feature)
        case .officialQuotaExhausted(let resetsAt):
            throw OfficialListeningQuotaExhaustedError(
                dailyLimitSeconds: quota.dailyLimitSeconds,
                resetsAt: resetsAt
            )
        }
    }

    static func requireCustomThirdPartyTTS() throws {
        try requireCustomThirdPartyTTS(gate: PremiumGate.current)
    }

    static func requireCustomThirdPartyTTS(gate: PremiumGate?) throws {
        guard allowsCustomThirdPartyTTS(gate: gate) else {
            throw PremiumRequiredError(feature: .customThirdPartyTTS)
        }
    }

    static func requireResolvedCustomThirdPartyTTS() async throws {
        try await requireResolvedCustomThirdPartyTTS(gate: PremiumGate.current)
    }

    static func requireResolvedCustomThirdPartyTTS(gate: PremiumGate?) async throws {
        try await gate?.requireResolved(.customThirdPartyTTS)
    }

    static func requireOfficialSynthesisAllowed(
        quota: OfficialListeningQuotaStore? = nil,
        at date: Date? = nil
    ) throws {
        try requireOfficialSynthesisAllowed(gate: PremiumGate.current, quota: quota ?? .shared, at: date)
    }

    static func requireOfficialSynthesisAllowed(
        gate: PremiumGate?,
        quota: OfficialListeningQuotaStore,
        at date: Date? = nil
    ) throws {
        guard !hasUnlimitedOfficialListening(gate: gate) else { return }
        if quota.isExhausted(at: date) {
            throw OfficialListeningQuotaExhaustedError(
                dailyLimitSeconds: quota.dailyLimitSeconds,
                resetsAt: quota.nextResetDate(from: date)
            )
        }
    }

    nonisolated static func systemFallbackProfile(in profiles: [TTSProviderProfile]) -> TTSProviderProfile {
        profiles.first(where: { $0.kind == .system && $0.isEnabled })
            ?? profiles.first(where: { $0.kind == .system })
            ?? .defaultSystem
    }
}
