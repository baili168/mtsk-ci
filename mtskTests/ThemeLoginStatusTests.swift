import XCTest
@testable import mtsk

final class ThemeLoginStatusTests: XCTestCase {
    @MainActor
    func testRetiredThemesPersistRefinedAndMigrateOnlyRetiredPapers() throws {
        let suite = "retired-theme-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let original = AppTheme.current
        defer {
            AppTheme.current = original
            defaults.removePersistentDomain(forName: suite)
        }
        XCTAssertEqual(AppTheme.builtins.map(\.id), ["builtin.classic", "builtin.refined", "builtin.dengxia"])
        XCTAssertEqual(AppTheme.canonicalID("builtin.clear"), AppTheme.dengxiaID)
        for (id, paper, expected) in [("builtin.blackhole", 20, 12), ("builtin.blackhole", 21, 11),
                                      ("builtin.yelan", 22, 12), ("builtin.yelan", 23, 12),
                                      ("builtin.yelan", 24, 11), ("builtin.yelan", 25, 11)] {
            defaults.removePersistentDomain(forName: suite)
            defaults.set(id, forKey: AppSkinStore.themeDefaultsKey)
            defaults.set(paper, forKey: "reader.theme.index")
            defaults.set(21, forKey: "reader.theme.preferredNightIndex")
            defaults.set(23, forKey: "reader.theme.previousIndex")
            let store = AppSkinStore(defaults: defaults, notifications: NotificationCenter())
            XCTAssertNil(store.fallbackReason)
            XCTAssertEqual(store.theme.id, "builtin.refined")
            XCTAssertEqual(defaults.string(forKey: AppSkinStore.themeDefaultsKey), "builtin.refined")
            XCTAssertEqual(defaults.string(forKey: AppSkin.defaultsKey), "refined")
            XCTAssertEqual(defaults.integer(forKey: "reader.theme.index"), expected)
            XCTAssertEqual(defaults.integer(forKey: "reader.theme.preferredNightIndex"), 11)
            XCTAssertEqual(defaults.integer(forKey: "reader.theme.previousIndex"), 12)
            XCTAssertEqual(ReaderThemeOption.option(forStorageIndex: paper).storageIndex, expected)
            let relaunched = AppSkinStore(defaults: defaults, notifications: NotificationCenter())
            XCTAssertEqual(relaunched.theme.id, "builtin.refined")
        }
        for (paper, expected) in [(24, 6), (-7, -7), (4, 4)] {
            defaults.set("builtin.yelan", forKey: AppSkinStore.themeDefaultsKey)
            defaults.set("classic", forKey: AppSkin.defaultsKey)
            defaults.set(paper, forKey: "reader.theme.index")
            defaults.set(6, forKey: "yelan.previousReaderThemeIndex")
            let store = AppSkinStore(defaults: defaults, notifications: NotificationCenter())
            XCTAssertEqual(store.theme.id, "builtin.refined")
            XCTAssertEqual(defaults.integer(forKey: "reader.theme.index"), expected)
            XCTAssertNil(defaults.object(forKey: "yelan.previousReaderThemeIndex"))
        }
    }

    @MainActor
    func testCustomThemeSurvivesRetirementOfBuiltinSkins() throws {
        let suite = "custom-theme-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let library = ThemeLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true))
        let original = AppTheme.current
        defer {
            AppTheme.current = original
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: library.directory)
        }
        let folder = library.folder(for: "custom.paper")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = Data(#"{"schemaVersion":1,"id":"custom.paper","name":"自定义测试","base":"refined"}"#.utf8)
        try data.write(to: folder.appendingPathComponent(ThemeManifest.fileName))
        defaults.set("custom.paper", forKey: AppSkinStore.themeDefaultsKey)
        defaults.set(-8, forKey: "reader.theme.index")
        let store = AppSkinStore(defaults: defaults, notifications: NotificationCenter(), library: library)
        XCTAssertEqual(store.theme.id, "custom.paper")
        XCTAssertNil(store.fallbackReason)
        XCTAssertEqual(defaults.integer(forKey: "reader.theme.index"), -8)
        XCTAssertTrue(library.contains(id: "custom.paper"))
    }

    @MainActor
    func testLoginDismissalRefreshesChangedSettingsButDoesNotDuplicateDiscoverResume() throws {
        let raw = #"{"bookSourceName":"test","bookSourceUrl":"https://login-navigation.invalid"}"#
        let value = try LegadoSourceAdapter.decodeBookSource(fromRawJSON: raw)
        let stored = StoredSource(alias: "test", rawJSON: raw, importedAt: Date(), updatedAt: Date(), source: value,
                                  normalized: SourceNormalizer().normalize(alias: "test", source: value))
        let auth = SourceAuthenticationCoordinator()
        auth.requestLogin(source: stored, reason: "open")
        let oldBinding = auth.bindingForSheet()
        let first = try XCTUnwrap(auth.pending?.id)
        oldBinding.wrappedValue = nil
        XCTAssertNil(auth.discoveryRefreshRequestID)
        auth.requestLogin(source: stored, reason: "settings")
        let second = try XCTUnwrap(auth.pending?.id)
        XCTAssertNotEqual(first, second)
        oldBinding.wrappedValue = nil
        XCTAssertEqual(auth.pending?.id, second)
        auth.markSourceSettingsChanged(requestID: second)
        auth.cancel(requestID: second)
        XCTAssertEqual(auth.discoveryRefreshRequestID, second)
        auth.requestLoginAndResume(source: stored, reason: "discover",
            intent: AuthResumeIntent(context: nil, action: AuthResumeAction(kind: .reloadDiscoverEntry) { _ in .resumed }))
        let third = try XCTUnwrap(auth.pending?.id)
        auth.markSourceSettingsChanged(requestID: third)
        XCTAssertNotNil(auth.completeAuthentication(requestID: third))
        XCTAssertNil(auth.discoveryRefreshRequestID)
        XCTAssertEqual(auth.discoveryResumeRequestID, third)
        XCTAssertNil(auth.completeAuthentication(requestID: third))
    }

    @MainActor
    func testThemeChangesRetainVerifiedDisplayAcrossTemporaryFailures() async throws {
        let suite = "theme-status-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let original = AppTheme.current
        defer {
            AppTheme.current = original
            defaults.removePersistentDomain(forName: suite)
        }
        let themes = AppSkinStore(defaults: defaults, notifications: NotificationCenter())
        let memory = SourceLoginRejectionStore().displayMemory
        let key = SourceLoginStatusMemory.Key(alias: "fixture", sourceURL: "https://source.invalid")
        let generation = memory.generation(for: key.alias)
        memory.set(.verified, for: key, generation: generation)
        for id in [AppTheme.dengxiaID, AppTheme.builtin(.refined).id, AppTheme.builtin(.classic).id] {
            let previous = themes.renderIdentity
            try themes.apply(themeID: id)
            XCTAssertNotEqual(previous, themes.renderIdentity)
            let result = LegadoLoginVerificationResult.probeFailure(URLError(.timedOut))
            XCTAssertEqual(result, .unavailable)
            let display = SourceLoginDisplayStatus(result, previous: memory.status(for: key))
            XCTAssertEqual(display, .verified)
            XCTAssertEqual(display.compactTitle(loggedOut: "登录"), "已登录")
            memory.set(display, for: key, generation: generation)
        }
        XCTAssertNil(memory.status(for: .init(alias: key.alias, sourceURL: "https://other.invalid")))
    }

    func testTemporaryFailureAndExplicitRejectionAreDifferent() {
        for code in [403, 429, 500, 503] {
            XCTAssertEqual(LegadoLoginVerificationResult.responseFailure(status: code, body: ""), .unavailable)
        }
        XCTAssertEqual(SourceLoginDisplayStatus(.unavailable), .pendingVerification)
        XCTAssertEqual(SourceLoginDisplayStatus(.unavailable, requestRejected: true, previous: .verified), .unverified)
        XCTAssertEqual(SourceLoginDisplayStatus(.notApplicable, requestRejected: true), .unverified)
        XCTAssertEqual(SourceLoginDisplayStatus(.unavailable, previous: .unverified), .unverified)
        for (code, body) in [(401, ""), (200, #"{"code":"401"}"#), (200, #"{"status":401}"#)] {
            let result = LegadoLoginVerificationResult.responseFailure(status: code, body: body)
            XCTAssertEqual(result, .unverified(reason: "登录失效"))
        }
        let rejection = LegadoLoginVerificationResult.probeFailure(ReaderError.networkFailure("HTTP 401"))
        XCTAssertEqual(SourceLoginDisplayStatus(rejection, previous: .verified), .unverified)
    }

    func testBusinessErrorsDoNotMarkSourceLoggedOut() {
        for code in [401, 403, 429, 500] {
            let body = "{\"code\":\(code),\"message\":\"unavailable\"}"
            let diagnostics = BookWorldParseDiagnostics(authenticationRejected: BookWorldParseDiagnostics.requiresLogin(body),
                parseFailureKind: .apiRejected, nodes: 0, parsedNameCount: 0, parsedDetailURLCount: 0,
                fallbackDetailURLCount: 0, droppedNodeCount: 0, items: 0, ruleSource: "fixture")
            let report = SourceRunReport(sourceID: "a", sourceName: "a", actionID: "bookWorld", success: true,
                runtimeEngine: "fixture", requestURL: nil, message: nil, elapsedMs: 0, bookWorldParseDiagnostics: diagnostics)
            XCTAssertEqual(SourceLoginRejection.isRejection(report), code == 401)
        }
    }

    @MainActor
    func testRejectionAndSignOutInvalidateOutstandingChecks() async {
        let store = SourceLoginRejectionStore()
        let memory = store.displayMemory
        let key = SourceLoginStatusMemory.Key(alias: "one", sourceURL: "same-site")
        let other = SourceLoginStatusMemory.Key(alias: "two", sourceURL: "same-site")
        let old = memory.generation(for: key.alias)
        memory.set(.verified, for: other, generation: memory.generation(for: other.alias))
        store.markRejected(alias: key.alias)
        memory.set(.verified, for: key, generation: old)
        XCTAssertNil(memory.status(for: key))
        let rejected = memory.generation(for: key.alias)
        store.clear(alias: key.alias)
        memory.set(.unverified, for: key, generation: rejected)
        XCTAssertNil(memory.status(for: key))
        let signedIn = memory.generation(for: key.alias)
        memory.set(.verified, for: key, generation: signedIn)
        store.clear(alias: key.alias)
        memory.set(.verified, for: key, generation: signedIn)
        XCTAssertNil(memory.status(for: key))
        XCTAssertEqual(memory.status(for: other), .verified)
    }
}
