//
//  TTSProviderProfile.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import Foundation

struct TTSCredentialDescriptor: Identifiable, Sendable, Equatable {
    let id: String
    let title: String
    let isSecret: Bool
    let required: Bool
    let placeholder: String?

    init(
        id: String,
        title: String,
        isSecret: Bool = true,
        required: Bool = true,
        placeholder: String? = nil
    ) {
        self.id = id
        self.title = title
        self.isSecret = isSecret
        self.required = required
        self.placeholder = placeholder
    }
}

enum TTSProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case system = "system"
    case mimo = "mimo"
    case minimax = "minimax"
    case doubao = "doubao"
    case xunfei = "xunfei"
    case openAICompatible = "openAICompatible"
    case azure = "azure"
    case fishAudio = "fishAudio"
    case httpTTS = "httpTTS"
    case localModel = "localModel"

    var id: String { rawValue }

    /// Keep decoding legacy `.localModel` profiles even in builds without the inference library.
    var isAvailableInBuild: Bool {
        #if canImport(SherpaOnnx)
        return true
        #else
        return self != .localModel
        #endif
    }

    var isCloudProvider: Bool {
        self != .system && self != .localModel
    }

    var displayName: String {
        switch self {
        case .system: return "iOS 系统语音"
        case .mimo: return "小米 MiMo"
        case .minimax: return "MiniMax 语音"
        case .doubao: return "豆包语音 (火山引擎)"
        case .xunfei: return "科大讯飞 / 星火"
        case .openAICompatible: return "OpenAI 兼容协议 (自定义)"
        case .azure: return "微软 Azure 语音"
        case .fishAudio: return "Fish Audio"
        case .httpTTS: return "HTTP 朗读语音包"
        case .localModel: return "本地离线语音包"
        }
    }

    var defaultCredentialSchema: [TTSCredentialDescriptor] {
        switch self {
        case .system:
            return []
        case .mimo:
            return [
                TTSCredentialDescriptor(id: "apiKey", title: "MiMo API Key", placeholder: "mimo-...")
            ]
        case .minimax:
            return [
                TTSCredentialDescriptor(id: "apiKey", title: "MiniMax API Key", placeholder: "eyJhbGci...")
            ]
        case .doubao:
            return [
                TTSCredentialDescriptor(id: "appId", title: "火山引擎 AppID", isSecret: false, placeholder: "如 1234567890"),
                TTSCredentialDescriptor(id: "accessToken", title: "Access Token", placeholder: "Bearer ..."),
                TTSCredentialDescriptor(id: "resourceId", title: "Resource ID", isSecret: false, required: false, placeholder: "如 volc.tts.default")
            ]
        case .xunfei:
            return [
                TTSCredentialDescriptor(id: "appId", title: "讯飞 AppID", isSecret: false, placeholder: "如 a1b2c3d4"),
                TTSCredentialDescriptor(id: "apiKey", title: "API Key", placeholder: "讯飞 API Key"),
                TTSCredentialDescriptor(id: "apiSecret", title: "API Secret", placeholder: "讯飞 API Secret")
            ]
        case .openAICompatible:
            return [
                TTSCredentialDescriptor(id: "apiKey", title: "API Key", placeholder: "sk-...")
            ]
        case .azure:
            return [
                TTSCredentialDescriptor(id: "subscriptionKey", title: "Subscription Key", placeholder: "Azure 密钥"),
                TTSCredentialDescriptor(id: "region", title: "Region (区域)", isSecret: false, placeholder: "如 eastus")
            ]
        case .fishAudio:
            return [
                TTSCredentialDescriptor(id: "apiKey", title: "Fish Audio API Key", placeholder: "API Key")
            ]
        case .httpTTS, .localModel:
            return []
        }
    }
}

struct TTSSynthesisOptions: Codable, Equatable, Sendable {
    var speed: Double
    var pitch: Double?
    var emotion: String?
    var language: String?
    var format: TTSAudioFormat
    var sampleRate: Int?
    var extraHeaders: [String: String]?

    init(
        speed: Double = 1.0,
        pitch: Double? = nil,
        emotion: String? = nil,
        language: String? = "zh-CN",
        format: TTSAudioFormat = .mp3,
        sampleRate: Int? = nil,
        extraHeaders: [String: String]? = nil
    ) {
        self.speed = speed
        self.pitch = pitch
        self.emotion = emotion
        self.language = language
        self.format = format
        self.sampleRate = sampleRate
        self.extraHeaders = extraHeaders
    }
}

struct TTSProviderProfile: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var name: String
    var kind: TTSProviderKind
    var endpoint: String
    var model: String
    var voice: String
    var synthesisOptions: TTSSynthesisOptions
    var isEnabled: Bool
    var voicePackConfig: TTSVoicePackConfig?

    var isImportedVoicePack: Bool {
        voicePackConfig != nil
    }

    var isBuiltInPreset: Bool {
        !isOfficial && voicePackConfig == nil
    }

    init(
        id: UUID = UUID(),
        name: String,
        kind: TTSProviderKind,
        endpoint: String = "",
        model: String = "",
        voice: String = "",
        synthesisOptions: TTSSynthesisOptions = TTSSynthesisOptions(),
        isEnabled: Bool = true,
        voicePackConfig: TTSVoicePackConfig? = nil
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.endpoint = endpoint
        self.model = model
        self.voice = voice
        self.synthesisOptions = synthesisOptions
        self.isEnabled = isEnabled
        self.voicePackConfig = voicePackConfig
    }

    // MARK: - Keychain Multi-Credential Storage

    func keychainAccount(for credentialId: String) -> String {
        "tts.profile.\(id.uuidString).\(credentialId)"
    }

    func loadCredential(
        _ credentialId: String,
        from secureStore: any SecureCredentialStoring = KeychainCredentialStore.shared
    ) -> String {
        secureStore.string(for: keychainAccount(for: credentialId)) ?? ""
    }

    @discardableResult
    func saveCredential(
        _ value: String,
        for credentialId: String,
        to secureStore: any SecureCredentialStoring = KeychainCredentialStore.shared
    ) -> Bool {
        let account = keychainAccount(for: credentialId)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return secureStore.remove(account: account)
        } else {
            return secureStore.save(
                trimmed,
                for: account,
                accessibility: .afterFirstUnlockThisDeviceOnly
            )
        }
    }

    func deleteCredentials(from secureStore: any SecureCredentialStoring = KeychainCredentialStore.shared) {
        for desc in kind.defaultCredentialSchema {
            secureStore.remove(account: keychainAccount(for: desc.id))
        }
        secureStore.remove(account: keychainAccount(for: "loginInfo"))
        secureStore.remove(account: keychainAccount(for: "loginHeader"))
    }

    /// 缺失的必填凭据（审计 P1）：按 kind 的 credentialSchema 逐项验证，
    /// 豆包（appId/accessToken）、讯飞、Azure 等无 "apiKey" 的 provider 也能正确判断。
    func missingRequiredCredentials(
        from secureStore: any SecureCredentialStoring = KeychainCredentialStore.shared
    ) -> [TTSCredentialDescriptor] {
        guard !isOfficial else { return [] }
        return kind.defaultCredentialSchema.filter { desc in
            guard desc.required else { return false }
            return loadCredential(desc.id, from: secureStore)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .isEmpty
        }
    }

    /// 开始听书前调用：必填凭据齐备才允许启动（替代各处硬编码 "apiKey" 检查）。
    var isCredentialConfigurationComplete: Bool {
        missingRequiredCredentials().isEmpty
    }

    // MARK: - Standard Presets

    static let defaultSystem = TTSProviderProfile(
        id: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
        name: "iOS 系统语音",
        kind: .system,
        voice: "zh-CN",
        synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .wav)
    )

    static let defaultMiMo = TTSProviderProfile(
        id: UUID(uuidString: "10000000-0000-0000-0000-000000000002")!,
        name: "小米 MiMo (BYOK)",
        kind: .mimo,
        endpoint: "https://api.xiaomimimo.com/v1/chat/completions",
        model: "mimo-v2.5-tts",
        voice: "冰糖",
        synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3)
    )

    static let defaultMiniMax = TTSProviderProfile(
        id: UUID(uuidString: "10000000-0000-0000-0000-000000000003")!,
        name: "MiniMax · 青涩青年",
        kind: .minimax,
        endpoint: "https://api.minimax.chat/v1/t2a_v2",
        model: "speech-01-turbo",
        voice: "male-qn-qingse",
        synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3)
    )

    static let defaultDoubao = TTSProviderProfile(
        id: UUID(uuidString: "10000000-0000-0000-0000-000000000004")!,
        name: "豆包 · 深夜播客",
        kind: .doubao,
        endpoint: "https://openspeech.bytedance.com/api/v1/tts",
        model: "volc.tts_v3.default",
        voice: "zh_female_shuangkuai",
        synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3)
    )

    static let defaultOpenAI = TTSProviderProfile(
        id: UUID(uuidString: "10000000-0000-0000-0000-000000000005")!,
        name: "自定义 OpenAI-TTS",
        kind: .openAICompatible,
        endpoint: "https://api.openai.com/v1",
        model: "tts-1",
        voice: "alloy",
        synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: .mp3)
    )
}
