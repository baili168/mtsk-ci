//
//  LocalModelTTSProvider.swift
//  mtsk
//
//  On-device offline TTSProvider backed by installed voice pack model archives
//  and Sherpa-ONNX via `OfflineTTSRuntime`.
//

#if canImport(SherpaOnnx)
import Foundation

final class LocalModelTTSProvider: TTSProvider, @unchecked Sendable {
    let id: String
    let displayName: String
    let kind: TTSProviderKind = .localModel

    private let profile: TTSProviderProfile
    private let installer: VoicePackArchiveInstaller
    private let runtime: any OfflineTTSEngineServing

    var capabilities: TTSProviderCapabilities {
        let multiVoice = (profile.voicePackConfig?.availableVoices.count ?? 0) > 1
            || (profile.voicePackConfig?.offlinePack?.speakerCount ?? 1) > 1
        return TTSProviderCapabilities(
            supportsStreaming: false,
            supportsVoiceList: multiVoice,
            supportsEmotion: false,
            supportsPitch: false
        )
    }

    init(
        profile: TTSProviderProfile,
        installer: VoicePackArchiveInstaller = .shared,
        runtime: any OfflineTTSEngineServing = OfflineTTSRuntime.shared
    ) {
        self.id = "localModel:\(profile.id.uuidString)"
        self.displayName = profile.name
        self.profile = profile
        self.installer = installer
        self.runtime = runtime
    }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> TTSSynthesisOutput {
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw TTSServiceError.synthesisFailed("待朗读文本为空")
        }
        guard let descriptor = profile.voicePackConfig?.offlinePack else {
            throw TTSServiceError.synthesisFailed("该语音包缺少离线模型配置")
        }

        let sid = resolveSpeakerID(
            requestedVoice: request.voice,
            profileVoice: profile.voice,
            availableVoices: profile.voicePackConfig?.availableVoices ?? [],
            defaultSID: descriptor.defaultSpeakerID
        )

        let generated = try await runtime.synthesize(
            text: text,
            descriptor: descriptor,
            sid: sid,
            speed: request.speed,
            installer: installer
        )

        let wavData = PCMToWAVEncoder.encodeFloat32PCM(
            generated.samples,
            sampleRate: generated.sampleRate,
            channels: 1
        )
        let duration = generated.sampleRate > 0
            ? TimeInterval(generated.samples.count) / TimeInterval(generated.sampleRate)
            : nil
        let artifact = TTSAudioArtifact(audioData: wavData, format: .wav, duration: duration)
        return .audio(artifact)
    }

    func testConnection() async throws {
        guard let descriptor = profile.voicePackConfig?.offlinePack else {
            throw TTSServiceError.synthesisFailed("该语音包缺少离线模型配置")
        }
        _ = try await runtime.prepare(descriptor: descriptor, installer: installer)
    }

    func voices() async throws -> [TTSVoice] {
        let configured = profile.voicePackConfig?.availableVoices ?? []
        if !configured.isEmpty {
            return configured.map { option in
                TTSVoice(
                    id: option.id,
                    name: option.name,
                    language: option.language ?? "zh-CN",
                    gender: option.gender
                )
            }
        }
        let count = max(profile.voicePackConfig?.offlinePack?.speakerCount ?? 1, 1)
        return (0..<min(count, 200)).map { sid in
            TTSVoice(id: String(sid), name: "说话人 \(sid)", language: "zh-CN")
        }
    }

    // MARK: - Speaker Resolution

    func resolveSpeakerID(
        requestedVoice: String?,
        profileVoice: String,
        availableVoices: [TTSVoiceOption],
        defaultSID: Int
    ) -> Int {
        let candidates = [requestedVoice, profileVoice]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        for candidate in candidates {
            if let exact = availableVoices.first(where: {
                $0.id == candidate || $0.name == candidate
            }), let sid = exact.speakerID {
                return sid
            }
            if let numeric = Int(candidate), numeric >= 0 {
                return numeric
            }
            if candidate.hasPrefix("speaker-"),
               let numeric = Int(candidate.dropFirst("speaker-".count)),
               numeric >= 0 {
                return numeric
            }
        }
        return max(0, defaultSID)
    }
}
#endif
