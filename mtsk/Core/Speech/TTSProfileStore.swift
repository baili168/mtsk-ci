//
//  TTSProfileStore.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import Combine
import Foundation

@MainActor
final class TTSProfileStore: ObservableObject {
    static let shared = TTSProfileStore()

    private enum Key {
        static let profiles = "com.mtsk.tts.profiles.v2"
        static let activeProfileID = "com.mtsk.tts.active_profile_id.v2"
        static let maxCacheSize = "com.mtsk.tts.max_cache_size.v1"
        static let enablePrefetch = "com.mtsk.tts.enable_prefetch.v1"
        static let legacySystemVoice = "tr_speechVoiceIdentifier"
        static let systemVoiceMigrated = "com.mtsk.tts.system_voice_migrated.v1"
    }

    private let defaults: UserDefaults
    private let session: ReadAloudSessionStore?
    private let archiveInstaller: VoicePackArchiveInstaller
    private let premiumGateProvider: @MainActor () -> PremiumGate?

    @Published var profiles: [TTSProviderProfile] {
        didSet {
            saveProfilesToDisk()
        }
    }

    @Published var activeProfileID: UUID {
        didSet {
            defaults.set(activeProfileID.uuidString, forKey: Key.activeProfileID)
            if !suppressSessionSync {
                syncActiveProfileToSession()
            }
        }
    }

    @Published var maxCacheSizeBytes: Int64 {
        didSet {
            defaults.set(maxCacheSizeBytes, forKey: Key.maxCacheSize)
            TTSAudioCache.shared.maxCacheSizeBytes = maxCacheSizeBytes
            TTSAudioCache.shared.enforceQuota(maxSizeBytes: maxCacheSizeBytes)
        }
    }

    @Published var enablePrefetch: Bool {
        didSet {
            defaults.set(enablePrefetch, forKey: Key.enablePrefetch)
        }
    }

    var activeProfile: TTSProviderProfile {
        if let profile = profiles.first(where: { $0.id == activeProfileID }), profile.kind.isAvailableInBuild {
            return profile
        }
        return SpeechAccessPolicy.systemFallbackProfile(in: profiles)
    }

    init(
        defaults: UserDefaults = .standard,
        session: ReadAloudSessionStore? = nil,
        archiveInstaller: VoicePackArchiveInstaller = .shared,
        premiumGateProvider: @escaping @MainActor () -> PremiumGate? = { PremiumGate.current }
    ) {
        self.defaults = defaults
        self.session = session
        self.archiveInstaller = archiveInstaller
        self.premiumGateProvider = premiumGateProvider

        var loaded: [TTSProviderProfile] = []
        if let data = defaults.data(forKey: Key.profiles),
           let decoded = try? JSONDecoder().decode([TTSProviderProfile].self, from: data),
           !decoded.isEmpty {
            loaded = decoded
            for i in 0..<loaded.count {
                if loaded[i].kind == .mimo && (loaded[i].endpoint.contains("api.mimo.mi.com") || loaded[i].endpoint.isEmpty) {
                    loaded[i].endpoint = "https://api.xiaomimimo.com/v1/chat/completions"
                }
            }
        } else {
            // Built-in presets (System default first for out-of-the-box operation)
            loaded = [
                .defaultSystem,
                .defaultMiMo,
                .defaultMiniMax,
                .defaultDoubao,
                .defaultOpenAI
            ]
        }
        // The upstream "official model" uses an account that does not belong to
        // this build. Never restore or offer it.
        loaded.removeAll { $0.isOfficial }
        if !defaults.bool(forKey: Key.systemVoiceMigrated),
           let voice = defaults.string(forKey: Key.legacySystemVoice), !voice.isEmpty,
           let index = loaded.firstIndex(where: { $0.kind == .system }),
           loaded[index].voice.isEmpty || loaded[index].voice == "zh-CN" {
            loaded[index].voice = voice
        }
        // Keep legacy profiles and their installed files intact so a full build can still use them.
        if !loaded.contains(where: { $0.kind == .system }), loaded.contains(where: { !$0.kind.isAvailableInBuild }) {
            loaded.insert(.defaultSystem, at: 0)
        }
        self.profiles = loaded

        if let savedIDString = defaults.string(forKey: Key.activeProfileID),
           let uuid = UUID(uuidString: savedIDString),
           loaded.contains(where: { $0.id == uuid && $0.kind.isAvailableInBuild }) {
            self.activeProfileID = uuid
        } else {
            let systemProfile = loaded.first(where: { $0.kind == .system && $0.isEnabled })
                ?? loaded.first(where: { $0.kind == .system })
            self.activeProfileID = systemProfile?.id ?? loaded.first?.id ?? TTSProviderProfile.defaultSystem.id
        }

        let savedQuota = defaults.object(forKey: Key.maxCacheSize) as? Int64
        let initialQuota = savedQuota ?? (1024 * 1024 * 1024) // 1 GB default
        self.maxCacheSizeBytes = initialQuota
        TTSAudioCache.shared.maxCacheSizeBytes = initialQuota

        if defaults.object(forKey: Key.enablePrefetch) != nil {
            self.enablePrefetch = defaults.bool(forKey: Key.enablePrefetch)
        } else {
            self.enablePrefetch = true
        }

        saveProfilesToDisk()
        defaults.set(true, forKey: Key.systemVoiceMigrated)
        syncActiveProfileToSession()
    }

    func selectProfile(_ profile: TTSProviderProfile) {
        guard profile.kind.isAvailableInBuild else {
            activeProfileID = SpeechAccessPolicy.systemFallbackProfile(in: profiles).id
            return
        }
        if profile.accessTier == .customThirdParty,
           !SpeechAccessPolicy.allowsCustomThirdPartyTTS(gate: premiumGateProvider()) {
            return
        }
        activeProfileID = profile.id
    }

    func selectProfileValidated(_ profile: TTSProviderProfile) throws {
        guard profile.kind.isAvailableInBuild else { throw TTSServiceError.unconfigured("此版本不支持本地离线模型，请选择系统语音或在线服务。") }
        if profile.accessTier == .customThirdParty {
            try SpeechAccessPolicy.requireCustomThirdPartyTTS(gate: premiumGateProvider())
        }
        activeProfileID = profile.id
    }

    /// 失去 Pro 权益后若当前使用的是第三方语音或语音包，自动回退到 iOS 系统语音（不删除已保存的配置与凭据）。
    @discardableResult
    func revertLockedProfileAfterDowngrade() -> Bool {
        guard activeProfile.accessTier == .customThirdParty,
              !SpeechAccessPolicy.allowsCustomThirdPartyTTS(gate: premiumGateProvider()) else {
            return false
        }
        let fallback = SpeechAccessPolicy.systemFallbackProfile(in: profiles)
        activeProfileID = fallback.id
        return true
    }

    func selectKind(_ kind: TTSProviderKind) {
        guard kind.isAvailableInBuild else { selectProfile(.defaultSystem); return }
        if kind != .system,
           !SpeechAccessPolicy.allowsCustomThirdPartyTTS(gate: premiumGateProvider()) {
            return
        }
        if let existing = profiles.first(where: { $0.kind == kind && $0.isBuiltInPreset }) {
            selectProfile(existing)
        } else {
            let newProfile: TTSProviderProfile
            switch kind {
            case .mimo:
                newProfile = .defaultMiMo
            case .system:
                newProfile = .defaultSystem
            case .minimax:
                newProfile = .defaultMiniMax
            case .doubao:
                newProfile = .defaultDoubao
            case .openAICompatible, _:
                newProfile = .defaultOpenAI
            }
            saveProfile(newProfile)
            selectProfile(newProfile)
        }
    }

    var importedVoicePacks: [TTSProviderProfile] {
        profiles.filter { $0.isImportedVoicePack && $0.kind.isAvailableInBuild }
    }

    struct VoicePackImportApplyResult: Equatable, Sendable {
        let added: Int
        let updated: Int
        let activeUpdated: Bool
        let firstImportedProfile: TTSProviderProfile?
    }

    func previewVoicePackImport(_ candidates: [VoicePackImportCandidate]) -> [VoicePackImportPreviewItem] {
        VoicePackImportParser.makePreview(candidates: candidates, existingProfiles: profiles)
    }

    @discardableResult
    func applyVoicePackImport(
        _ items: [VoicePackImportPreviewItem],
        selectedIDs: Set<String>
    ) -> VoicePackImportApplyResult {
        guard SpeechAccessPolicy.allowsCustomThirdPartyTTS(gate: premiumGateProvider()) else {
            return VoicePackImportApplyResult(added: 0, updated: 0, activeUpdated: false, firstImportedProfile: nil)
        }
        let chosen = items.filter { selectedIDs.contains($0.id) && $0.candidate.profile.kind.isAvailableInBuild }
        guard !chosen.isEmpty else {
            return VoicePackImportApplyResult(added: 0, updated: 0, activeUpdated: false, firstImportedProfile: nil)
        }

        suppressSessionSync = true
        var added = 0
        var updated = 0
        var activeUpdated = false
        var firstImported: TTSProviderProfile?

        for item in chosen {
            var incoming = item.candidate.profile
            if let existingID = item.matchedLocalProfileID,
               let idx = profiles.firstIndex(where: { $0.id == existingID }) {
                let existing = profiles[idx]
                incoming.id = existing.id
                // Preserve user-picked voice when incoming package has empty default voice.
                if incoming.voice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                   !existing.voice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    incoming.voice = existing.voice
                }
                profiles[idx] = incoming
                updated += 1
                if existing.id == activeProfileID {
                    activeUpdated = true
                }
                if firstImported == nil { firstImported = incoming }
            } else {
                profiles.append(incoming)
                added += 1
                if firstImported == nil { firstImported = incoming }
            }
        }

        suppressSessionSync = false
        if activeUpdated {
            syncActiveProfileToSession(forceReconfigure: true)
        }

        return VoicePackImportApplyResult(
            added: added,
            updated: updated,
            activeUpdated: activeUpdated,
            firstImportedProfile: firstImported
        )
    }

    func updateVoicePackProfile(_ profile: TTSProviderProfile) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        if profile.id == activeProfileID {
            syncActiveProfileToSession(forceReconfigure: true)
        }
    }

    func updateActiveVoice(_ voice: String) {
        var profile = activeProfile
        profile.voice = voice
        saveProfile(profile)
    }

    var systemVoiceIdentifier: String {
        let voice = profiles.first(where: { $0.kind == .system })?.voice ?? ""
        return voice == "zh-CN" ? "" : voice
    }

    /// The reader settings and player edit the same profile. Editing a system
    /// voice must not switch an active cloud provider behind the user's back.
    func updateSystemVoice(_ identifier: String) {
        var profile = profiles.first(where: { $0.kind == .system }) ?? .defaultSystem
        profile.voice = identifier.isEmpty ? "zh-CN" : identifier
        saveProfile(profile)
    }

    func saveProfile(_ profile: TTSProviderProfile) {
        if profile.kind == .system {
            defaults.set(profile.voice == "zh-CN" ? "" : profile.voice, forKey: Key.legacySystemVoice)
        }
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        if profile.id == activeProfileID, !suppressSessionSync {
            syncActiveProfileToSession()
        }
    }

    func deleteProfile(_ profile: TTSProviderProfile) {
        // 官方听书模型随包提供，不能删除，否则下次启动又会被装回去。
        guard !profile.isOfficial else { return }
        profile.deleteCredentials()
        if let offlinePack = profile.voicePackConfig?.offlinePack {
            NotificationCenter.default.post(
                name: Self.didDeleteOfflineVoicePackNotification,
                object: self,
                userInfo: ["directoryName": offlinePack.directoryName]
            )
            archiveInstaller.removeInstalledPack(directoryName: offlinePack.directoryName)
        }
        profiles.removeAll(where: { $0.id == profile.id })
        if activeProfileID == profile.id {
            activeProfileID = profiles.first?.id ?? TTSProviderProfile.defaultSystem.id
        }
    }

    nonisolated static let didDeleteOfflineVoicePackNotification = Notification.Name("com.mantou.mtsk.didDeleteOfflineVoicePack")

    func syncActiveProfileToSession(forceReconfigure: Bool = false) {
        (session ?? .shared).switchProfile(activeProfile, forceReconfigure: forceReconfigure)
    }

    // MARK: - Atomic Settings Commit (Hardening-4)

    /// 批量更新期间抑制 didSet 的逐次 session 同步，提交结束只同步一次。
    private var suppressSessionSync = false

    /// 设置页草稿（按 Provider 隔离凭据，见 TTSConfigSettingsView）。
    struct SettingsDraft: Sendable {
        var kind: TTSProviderKind
        var endpoint: String
        var model: String
        var voice: String
        /// key: credential id（见 kind.defaultCredentialSchema），value: 明文（仅内存，保存时写 Keychain）
        var credentials: [String: String]
    }

    /// 设置提交失败（硬化-5）：凭据持久化失败必须可见，不得静默切换配置。
    enum SettingsCommitError: Error, LocalizedError {
        case credentialWriteFailed(kind: TTSProviderKind, credentialID: String)

        var errorDescription: String? {
            switch self {
            case .credentialWriteFailed(let kind, let credentialID):
                return "“\(credentialID)”保存失败（\(kind.displayName)），配置未切换，请重试"
            }
        }
    }

    /// 原子提交设置草稿：先写全部凭据（任一失败即抛错、不动任何配置），
    /// 再更新 profile 并切换 active，全程只同步 Session 一次且带 force。
    /// force 语义：设置页保存即“配置版本变化”，同 id 同 voice 也废弃旧请求重播。
    func commitSettingsDraft(
        _ draft: SettingsDraft,
        secureStore: any SecureCredentialStoring = KeychainCredentialStore.shared
    ) throws {
        guard draft.kind.isAvailableInBuild else { throw TTSServiceError.unconfigured("此版本不支持本地离线模型，请选择系统语音或在线服务。") }
        if draft.kind != .system {
            try SpeechAccessPolicy.requireCustomThirdPartyTTS(gate: premiumGateProvider())
        }
        // 1. 解析目标 profile（只读，不落盘不建项）
        let targetID: UUID
        let isNewKind: Bool
        if let existing = profiles.first(where: { $0.kind == draft.kind && $0.isBuiltInPreset }) {
            targetID = existing.id
            isNewKind = false
        } else {
            targetID = UUID()
            isNewKind = true
        }

        // 2. 先写凭据：只写本 kind schema 声明的 id；空值表示删除本 kind 自己的 Key，
        // 绝不触碰其它 kind 的 Keychain 项（审计 P0：防串用/误删）。
        // 任一失败直接抛：profile/actice 都还没动，旧配置完整保留。
        let schemaIDs = Set(draft.kind.defaultCredentialSchema.map(\.id))
        for (credID, value) in draft.credentials where schemaIDs.contains(credID) {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            let account = "tts.profile.\(targetID.uuidString).\(credID)"
            let ok: Bool
            if trimmed.isEmpty {
                ok = secureStore.remove(account: account)
            } else {
                ok = secureStore.save(
                    trimmed,
                    for: account,
                    accessibility: .afterFirstUnlockThisDeviceOnly
                )
            }
            guard ok else {
                throw SettingsCommitError.credentialWriteFailed(kind: draft.kind, credentialID: credID)
            }
        }

        // 3. 凭据全部落盘成功后，再改 profile 并切换（抑制中间同步，最后 force 同步一次）
        suppressSessionSync = true
        defer {
            suppressSessionSync = false
            syncActiveProfileToSession(forceReconfigure: true)
        }
        if isNewKind {
            let preset: TTSProviderProfile
            switch draft.kind {
            case .mimo: preset = .defaultMiMo
            case .system: preset = .defaultSystem
            case .minimax: preset = .defaultMiniMax
            case .doubao: preset = .defaultDoubao
            case .openAICompatible, _: preset = .defaultOpenAI
            }
            var fresh = preset
            fresh.id = targetID
            fresh.endpoint = draft.endpoint
            fresh.model = draft.model
            fresh.voice = draft.voice
            profiles.append(fresh)
        } else if let idx = profiles.firstIndex(where: { $0.id == targetID }) {
            profiles[idx].endpoint = draft.endpoint
            profiles[idx].model = draft.model
            profiles[idx].voice = draft.voice
        }
        if draft.kind == .system {
            defaults.set(draft.voice == "zh-CN" ? "" : draft.voice, forKey: Key.legacySystemVoice)
        }
        activeProfileID = targetID
    }

    private func saveProfilesToDisk() {
        if let data = try? JSONEncoder().encode(profiles) {
            defaults.set(data, forKey: Key.profiles)
        }
    }
}
