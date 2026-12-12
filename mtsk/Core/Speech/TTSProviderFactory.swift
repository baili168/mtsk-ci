//
//  TTSProviderFactory.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import Foundation

enum TTSProviderFactory {
    static func makeProvider(
        for profile: TTSProviderProfile,
        secureStore: any SecureCredentialStoring = KeychainCredentialStore.shared,
        urlSession: URLSession = .shared,
        consent: CloudTTSConsentStore = .shared
    ) -> any TTSProvider {
        let provider = makeUncheckedProvider(for: profile, secureStore: secureStore, urlSession: urlSession)
        guard profile.kind.isCloudProvider else { return provider }
        return ConsentCheckingTTSProvider(base: provider, profile: profile, consent: consent)
    }

    private static func makeUncheckedProvider(
        for profile: TTSProviderProfile,
        secureStore: any SecureCredentialStoring,
        urlSession: URLSession
    ) -> any TTSProvider {
        if profile.isOfficial { return OfficialCloudTTSProvider(profile: profile) }
        switch profile.kind {
        case .system:
            return SystemTTSProvider(id: profile.id.uuidString, displayName: profile.name)
        case .mimo:
            return MiMoTTSProvider(profile: profile, secureStore: secureStore, urlSession: urlSession)
        case .minimax:
            return MiniMaxTTSProvider(profile: profile, secureStore: secureStore, urlSession: urlSession)
        case .doubao:
            return DoubaoTTSProvider(profile: profile, secureStore: secureStore, urlSession: urlSession)
        case .xunfei:
            return XunfeiTTSProvider(profile: profile, secureStore: secureStore, urlSession: urlSession)
        case .openAICompatible, .azure:
            return OpenAICompatibleTTSProvider(profile: profile, secureStore: secureStore, urlSession: urlSession)
        case .fishAudio:
            return FishTTSProvider(profile: profile, secureStore: secureStore, urlSession: urlSession)
        case .httpTTS:
            return HTTPTTSProvider(profile: profile, secureStore: secureStore, urlSession: urlSession)
        case .localModel:
            #if canImport(SherpaOnnx)
            return LocalModelTTSProvider(profile: profile)
            #else
            return SystemTTSProvider()
            #endif
        }
    }
}
