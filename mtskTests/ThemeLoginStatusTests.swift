import XCTest
@testable import mtsk

final class ThemeLoginStatusTests: XCTestCase {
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
