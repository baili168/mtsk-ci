//
//  VoicePackImportCoordinator.swift
//  mtsk
//
//  Unified entry point for importing voice packs from deep links, URLs, pasted JSON,
//  clipboard, or local files. Always stages items into a preview confirmation state
//  before writing anything into TTSProfileStore.
//

import Combine
import Foundation

@MainActor
final class VoicePackImportCoordinator: ObservableObject {
    static let shared = VoicePackImportCoordinator()

    struct PendingImport: Identifiable, Equatable {
        let id = UUID()
        let sourceLabel: String
        let previewItems: [VoicePackImportPreviewItem]
    }

    @Published var pendingImport: PendingImport?
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var toastMessage: String?
    @Published var paywallFeature: PremiumFeature?
    @Published private(set) var activeModalPresenterCount = 0

    var isPresentedInManager: Bool {
        activeModalPresenterCount > 0
    }

    private let profileStore: TTSProfileStore
    private let urlSession: URLSession
    private let archiveInstaller: VoicePackArchiveInstaller
    private let premiumGateProvider: @MainActor () -> PremiumGate?
    private var pendingStagedArchives: [String: StagedOfflineArchive] = [:]

    init(
        profileStore: TTSProfileStore? = nil,
        urlSession: URLSession = .shared,
        archiveInstaller: VoicePackArchiveInstaller = .shared,
        premiumGateProvider: @escaping @MainActor () -> PremiumGate? = { PremiumGate.current }
    ) {
        self.profileStore = profileStore ?? .shared
        self.urlSession = urlSession
        self.archiveInstaller = archiveInstaller
        self.premiumGateProvider = premiumGateProvider
    }

    private func ensureCustomTTSUnlocked() async -> Bool {
        do {
            try await SpeechAccessPolicy.requireResolvedCustomThirdPartyTTS(gate: premiumGateProvider())
            return true
        } catch is CancellationError {
            return false
        } catch let required as PremiumRequiredError {
            paywallFeature = required.feature
            return false
        } catch {
            errorMessage = presentableError(error)
            return false
        }
    }

    func importFromDeepLink(_ url: URL) async {
        guard await ensureCustomTTSUnlocked() else { return }
        guard VoicePackImportParser.isSupportedVoicePackDeepLink(url) else {
            errorMessage = VoicePackImportError.unsupportedFormat.localizedDescription
            return
        }
        guard let remoteURL = VoicePackImportParser.extractRemoteSourceURL(from: url.absoluteString) else {
            errorMessage = VoicePackImportError.missingImportSourceURL.localizedDescription
            return
        }
        let label = URL(string: remoteURL)?.host ?? "导入链接"
        await importFromInput(remoteURL, label: label)
    }

    func importFromFileURL(_ fileURL: URL) async {
        guard await ensureCustomTTSUnlocked() else { return }
        errorMessage = nil
        isLoading = true
        defer { isLoading = false }

        let didAccess = fileURL.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        do {
            if VoicePackArchiveInstaller.isSupportedArchiveExtension(fileURL) {
                #if canImport(SherpaOnnx)
                let staged = try await archiveInstaller.stageArchive(at: fileURL)
                cleanupPendingStagedArchives()
                pendingStagedArchives[staged.candidate.id] = staged
                stagePreview(fromCandidates: [staged.candidate], label: fileURL.lastPathComponent)
                #else
                errorMessage = String(localized: "此版本不支持本地离线模型包。请导入在线语音包 JSON，或使用 iOS 系统语音。")
                #endif
            } else {
                let data = try Data(contentsOf: fileURL)
                try stagePreview(fromData: data, label: fileURL.lastPathComponent)
            }
        } catch {
            errorMessage = presentableError(error)
        }
    }

    func importFromInput(_ rawInput: String, label: String = "语音包导入") async {
        guard await ensureCustomTTSUnlocked() else { return }
        errorMessage = nil
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = VoicePackImportError.emptyInput.localizedDescription
            return
        }

        isLoading = true
        defer { isLoading = false }

        do {
            let candidates = try await VoicePackImportParser.resolveAndParse(
                input: trimmed,
                urlSession: urlSession
            )
            let resolvedLabel = Self.displayLabel(for: trimmed, fallback: label)
            stagePreview(fromCandidates: candidates, label: resolvedLabel)
        } catch {
            errorMessage = presentableError(error)
        }
    }

    func importFromData(_ data: Data, label: String = "语音包文件") {
        guard SpeechAccessPolicy.allowsCustomThirdPartyTTS(gate: premiumGateProvider()) else {
            paywallFeature = .customThirdPartyTTS
            return
        }
        errorMessage = nil
        do {
            try stagePreview(fromData: data, label: label)
        } catch {
            errorMessage = presentableError(error)
        }
    }

    @discardableResult
    func confirmImport(
        selectedIDs: Set<String>,
        activateFirst: Bool = false
    ) -> TTSProfileStore.VoicePackImportApplyResult {
        guard SpeechAccessPolicy.allowsCustomThirdPartyTTS(gate: premiumGateProvider()) else {
            paywallFeature = .customThirdPartyTTS
            return .init(added: 0, updated: 0, activeUpdated: false, firstImportedProfile: nil)
        }
        guard let pending = pendingImport else {
            return .init(added: 0, updated: 0, activeUpdated: false, firstImportedProfile: nil)
        }

        #if canImport(SherpaOnnx)
        var updatedItems = pending.previewItems
        var oldDirectoriesToRemove: [String] = []
        var successfullyCommittedIDs: Set<String> = []

        for idx in updatedItems.indices {
            let item = updatedItems[idx]
            guard selectedIDs.contains(item.id),
                  let staged = pendingStagedArchives[item.id] else {
                continue
            }

            let oldDirectoryName: String? = item.matchedLocalProfileID.flatMap { id in
                profileStore.profiles.first(where: { $0.id == id })?.voicePackConfig?.offlinePack?.directoryName
            }

            do {
                let committedDescriptor = try archiveInstaller.commitStagedArchive(staged)
                var updatedProfile = item.candidate.profile
                updatedProfile.voicePackConfig?.offlinePack = committedDescriptor
                updatedItems[idx].candidate.profile = updatedProfile
                successfullyCommittedIDs.insert(item.id)
                if let oldDir = oldDirectoryName, oldDir != committedDescriptor.directoryName {
                    oldDirectoriesToRemove.append(oldDir)
                }
            } catch {
                errorMessage = presentableError(error)
                cleanupPendingStagedArchives()
                pendingImport = nil
                return .init(added: 0, updated: 0, activeUpdated: false, firstImportedProfile: nil)
            }
        }

        // Clean up any unselected staged offline archives so temp storage is freed immediately.
        for (candidateID, staged) in pendingStagedArchives where !successfullyCommittedIDs.contains(candidateID) {
            archiveInstaller.cleanupStagedArchive(staged)
        }
        pendingStagedArchives.removeAll()

        let result = profileStore.applyVoicePackImport(updatedItems, selectedIDs: selectedIDs)
        for oldDir in oldDirectoriesToRemove {
            archiveInstaller.removeInstalledPack(directoryName: oldDir)
        }
        #else
        let result = profileStore.applyVoicePackImport(pending.previewItems, selectedIDs: selectedIDs)
        #endif
        if activateFirst, let first = result.firstImportedProfile {
            profileStore.selectProfile(first)
        }
        pendingImport = nil

        if result.added + result.updated > 0 {
            toastMessage = String(localized: "已导入 \(result.added) 个新增，更新 \(result.updated) 个语音包")
        }
        return result
    }

    func cancelImport() {
        cleanupPendingStagedArchives()
        pendingImport = nil
    }

    func clearToast() {
        toastMessage = nil
    }

    func clearError() {
        errorMessage = nil
    }

    func beginManagerPresentation() {
        activeModalPresenterCount += 1
    }

    func endManagerPresentation() {
        activeModalPresenterCount = max(0, activeModalPresenterCount - 1)
    }

    private func stagePreview(fromData data: Data, label: String) throws {
        cleanupPendingStagedArchives()
        let candidates = try VoicePackImportParser.parse(data: data)
        stagePreview(fromCandidates: candidates, label: label)
    }

    private func stagePreview(fromCandidates candidates: [VoicePackImportCandidate], label: String) {
        let items = profileStore.previewVoicePackImport(candidates)
        guard !items.isEmpty else {
            cleanupPendingStagedArchives()
            errorMessage = VoicePackImportError.unsupportedFormat.localizedDescription
            return
        }
        pendingImport = PendingImport(sourceLabel: label, previewItems: items)
    }

    private func cleanupPendingStagedArchives() {
        for staged in pendingStagedArchives.values {
            archiveInstaller.cleanupStagedArchive(staged)
        }
        pendingStagedArchives.removeAll()
    }

    private func presentableError(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return String(localized: "语音包导入失败：\(error.localizedDescription)")
    }

    private static func displayLabel(for input: String, fallback: String) -> String {
        if let extracted = VoicePackImportParser.extractRemoteSourceURL(from: input),
           let host = URL(string: extracted)?.host {
            return host
        }
        if let url = URL(string: input), let host = url.host, !host.isEmpty {
            return host
        }
        return fallback
    }
}
