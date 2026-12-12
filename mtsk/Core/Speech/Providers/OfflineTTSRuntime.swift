//
//  OfflineTTSRuntime.swift
//  mtsk
//
//  Manages on-device Sherpa-ONNX offline TTS runtime with strict single-model
//  resident memory discipline, serial background synthesis, and automatic eviction
//  on memory pressure or pack deletion.
//

#if canImport(SherpaOnnx)
import Foundation
#if canImport(UIKit)
import UIKit
#endif
import SherpaOnnx
#if canImport(SherpaOnnxC)
import SherpaOnnxC
#endif

struct OfflineModelInfo: Equatable, Sendable {
    let sampleRate: Int
    let numSpeakers: Int
    let lang: String
}

protocol OfflineTTSEngineServing: Sendable {
    func prepare(
        descriptor: OfflineVoicePackDescriptor,
        installer: VoicePackArchiveInstaller
    ) async throws -> OfflineModelInfo

    func synthesize(
        text: String,
        descriptor: OfflineVoicePackDescriptor,
        sid: Int,
        speed: Double,
        installer: VoicePackArchiveInstaller
    ) async throws -> (samples: [Float], sampleRate: Int)

    func unloadAll() async
}

actor OfflineTTSRuntime: OfflineTTSEngineServing {
    static let shared = OfflineTTSRuntime()

    private struct LoadedEngine {
        let packKey: String
        let directoryName: String
        let info: OfflineModelInfo
        let wrapper: SherpaOnnxOfflineTtsWrapper
    }

    private var activeEngine: LoadedEngine?
    private var notificationTokens: [NSObjectProtocol] = []

    var activeDirectoryName: String? {
        activeEngine?.directoryName
    }

    init(observeSystemNotifications: Bool = true) {
        if observeSystemNotifications {
            let center = NotificationCenter.default
            #if canImport(UIKit)
            let memoryToken = center.addObserver(
                forName: UIApplication.didReceiveMemoryWarningNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                Task { await self?.unloadAll() }
            }
            notificationTokens.append(memoryToken)
            #endif

            let deleteToken = center.addObserver(
                forName: TTSProfileStore.didDeleteOfflineVoicePackNotification,
                object: nil,
                queue: nil
            ) { [weak self] notification in
                let directory = notification.userInfo?["directoryName"] as? String
                Task { await self?.unloadIfMatches(directoryName: directory) }
            }
            notificationTokens.append(deleteToken)
        }
    }

    deinit {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    func prepare(
        descriptor: OfflineVoicePackDescriptor,
        installer: VoicePackArchiveInstaller = .shared
    ) async throws -> OfflineModelInfo {
        let engine = try ensureLoaded(descriptor: descriptor, installer: installer)
        return engine.info
    }

    func synthesize(
        text: String,
        descriptor: OfflineVoicePackDescriptor,
        sid: Int,
        speed: Double,
        installer: VoicePackArchiveInstaller = .shared
    ) async throws -> (samples: [Float], sampleRate: Int) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TTSServiceError.synthesisFailed("待朗读文本为空")
        }

        try Task.checkCancellation()
        let engine = try ensureLoaded(descriptor: descriptor, installer: installer)
        try Task.checkCancellation()

        let clampedSpeed = Float(min(max(speed, 0.5), 2.5))
        let safeSID = max(0, sid)
        let generated: (samples: [Float], sampleRate: Int) = autoreleasepool {
            let audio = engine.wrapper.generate(text: trimmed, sid: safeSID, speed: clampedSpeed)
            return (audio.samples, Int(audio.sampleRate))
        }
        try Task.checkCancellation()

        guard !generated.samples.isEmpty, generated.sampleRate > 0 else {
            throw TTSServiceError.synthesisFailed("离线模型未生成有效音频采样")
        }
        return generated
    }

    func unloadAll() {
        activeEngine = nil
    }

    func unloadIfMatches(directoryName: String?) {
        guard let activeEngine else { return }
        if directoryName == nil || activeEngine.directoryName == directoryName {
            self.activeEngine = nil
        }
    }

    // MARK: - Loading

    private func ensureLoaded(
        descriptor: OfflineVoicePackDescriptor,
        installer: VoicePackArchiveInstaller
    ) throws -> LoadedEngine {
        let key = "\(descriptor.directoryName)|\(descriptor.contentDigest)"
        if let activeEngine, activeEngine.packKey == key {
            return activeEngine
        }

        // Release previous runtime first so peak RAM stays bounded to 1 model.
        activeEngine = nil

        let files: ResolvedOfflineModelFiles
        do {
            files = try installer.resolveFiles(for: descriptor)
        } catch {
            throw TTSServiceError.synthesisFailed(error.localizedDescription)
        }

        let threads = Self.optimalThreadCount()
        let loadedWrapper: SherpaOnnxOfflineTtsWrapper? = autoreleasepool {
            var ttsConfig = Self.makeConfig(
                descriptor: descriptor,
                files: files,
                numThreads: threads
            )
            return withUnsafePointer(to: &ttsConfig) { ptr in
                SherpaOnnxOfflineTtsWrapper(config: ptr)
            }
        }

        guard let wrapper = loadedWrapper, wrapper.tts != nil else {
            throw TTSServiceError.synthesisFailed("离线语音模型初始化失败，请确认模型文件与格式是否完整")
        }

        let resolvedRate = wrapper.sampleRate > 0 ? Int(wrapper.sampleRate) : (descriptor.sampleRate ?? 22050)
        let speakers = max(Int(wrapper.numSpeakers), descriptor.speakerCount, 1)
        let info = OfflineModelInfo(
            sampleRate: resolvedRate,
            numSpeakers: speakers,
            lang: wrapper.lang
        )
        let loaded = LoadedEngine(
            packKey: key,
            directoryName: descriptor.directoryName,
            info: info,
            wrapper: wrapper
        )
        activeEngine = loaded
        return loaded
    }

    private static func makeConfig(
        descriptor: OfflineVoicePackDescriptor,
        files: ResolvedOfflineModelFiles,
        numThreads: Int
    ) -> SherpaOnnxOfflineTtsConfig {
        let lexiconJoined = files.lexiconPaths.joined(separator: ",")
        let dictDir = files.dictDirURL?.path ?? ""
        let dataDir = files.dataDirURL?.path ?? ""
        let ruleFsts = files.ruleFstPaths.joined(separator: ",")

        var modelConfig: SherpaOnnxOfflineTtsModelConfig
        switch descriptor.engine {
        case .vitsPiper, .sherpaAuto:
            let vits = sherpaOnnxOfflineTtsVitsModelConfig(
                model: files.modelURL.path,
                lexicon: lexiconJoined,
                tokens: files.tokensURL.path,
                dataDir: dataDir,
                dictDir: dictDir
            )
            modelConfig = sherpaOnnxOfflineTtsModelConfig(
                vits: vits,
                numThreads: numThreads,
                debug: 0,
                provider: "cpu"
            )
        case .matcha:
            let matcha = sherpaOnnxOfflineTtsMatchaModelConfig(
                acousticModel: files.modelURL.path,
                vocoder: files.vocoderURL?.path ?? "",
                lexicon: lexiconJoined,
                tokens: files.tokensURL.path,
                dataDir: dataDir,
                dictDir: dictDir
            )
            modelConfig = sherpaOnnxOfflineTtsModelConfig(
                matcha: matcha,
                numThreads: numThreads,
                debug: 0,
                provider: "cpu"
            )
        case .kokoro:
            let kokoro = sherpaOnnxOfflineTtsKokoroModelConfig(
                model: files.modelURL.path,
                voices: files.voicesURL?.path ?? "",
                tokens: files.tokensURL.path,
                dataDir: dataDir,
                dictDir: dictDir,
                lexicon: lexiconJoined
            )
            modelConfig = sherpaOnnxOfflineTtsModelConfig(
                kokoro: kokoro,
                numThreads: numThreads,
                debug: 0,
                provider: "cpu"
            )
        }

        return sherpaOnnxOfflineTtsConfig(
            model: modelConfig,
            ruleFsts: ruleFsts,
            ruleFars: "",
            maxNumSentences: 1,
            silenceScale: 0.2
        )
    }

    private static func optimalThreadCount() -> Int {
        min(2, max(1, ProcessInfo.processInfo.activeProcessorCount / 2))
    }
}
#endif
