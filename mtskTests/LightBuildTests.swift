import Foundation
import XCTest
@testable import mtsk

final class LightBuildTests: XCTestCase {
    @MainActor func testLegacyOfflineVoiceFallsBackWithoutDeletingTheProfile() throws {
        let suite = "light-build-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = TTSProviderProfile(name: "旧本地", kind: .localModel, voice: "speaker-7")
        defaults.set(try JSONEncoder().encode([old]), forKey: "com.mtsk.tts.profiles.v2")
        defaults.set(old.id.uuidString, forKey: "com.mtsk.tts.active_profile_id.v2")
        let store = TTSProfileStore(defaults: defaults)
        XCTAssertFalse(TTSProviderKind.localModel.isAvailableInBuild)
        XCTAssertTrue(TTSProviderKind.httpTTS.isAvailableInBuild)
        XCTAssertEqual(store.activeProfile.kind, .system)
        XCTAssertNotEqual(store.activeProfile.voice, old.voice)
        XCTAssertTrue(store.profiles.contains { $0.id == old.id && $0.voice == old.voice })
        XCTAssertFalse(store.importedVoicePacks.contains { $0.kind == .localModel })
    }

    @MainActor func testCancelledPreviewCannotOverwriteANewRequest() async throws {
        let filename = "cancel-import-\(UUID().uuidString).sqlite"
        let container = DependencyContainer(databaseFilename: filename)
        let model = SourceLibraryViewModel(importSourcesUseCase: container.importSourcesUseCase,
            sourceRepository: container.sourceRepository, logger: container.logger,
            fetchSourceBookWorldUseCase: container.fetchSourceBookWorldUseCase,
            replaySourceWorkflowUseCase: container.replaySourceWorkflowUseCase,
            discoverEntryResolver: container.discoverEntryResolver,
            sourceCheckService: container.sourceCheckService, checkCoordinator: container.sourceCheckCoordinator)
        var release: CheckedContinuation<Void, Never>?
        var attempts = 0
        let slow = Task { @MainActor in
            await model.importFromURL("https://slow.invalid/1\nhttps://slow.invalid/2") { url in
                attempts += 1
                await withCheckedContinuation { release = $0 }
                throw URLError(.cancelled)
            }
        }
        while release == nil && attempts == 0 { await Task.yield() }
        XCTAssertTrue(model.isImporting)
        slow.cancel()
        model.cancelPreparation()
        XCTAssertFalse(model.isImporting)
        XCTAssertNil(model.importProgress)
        await model.importFromURL("https://new.invalid/list.json") { url in
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            return (Data(#"{"bookSourceName":"新书源","bookSourceUrl":"https://new.invalid"}"#.utf8), response)
        }
        release?.resume()
        await slow.value
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(model.importPreview?.items.first?.sourceName, "新书源")
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.importWarnings.isEmpty)
        XCTAssertFalse(model.isImporting)
        model.cancelImportPreview()
        let saved = try await container.sourceRepository.fetchAll()
        XCTAssertTrue(saved.isEmpty)
    }
}
