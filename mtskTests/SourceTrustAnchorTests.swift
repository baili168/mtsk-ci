import Foundation
import Security
import XCTest
@testable import mtsk

final class SourceTrustAnchorTests: XCTestCase {
    func testCallbackQueueOwnsItsSerialDispatchQueueUntilOperationsFinish() throws {
        let queue: OperationQueue = autoreleasepool { LegadoHTTPCallbackQueue() }
        let callbacks = try XCTUnwrap(queue.underlyingQueue)
        XCTAssertEqual(callbacks.label, "mtsk.legado.http.transport.callbacks")
        XCTAssertEqual(queue.maxConcurrentOperationCount, 1)
        let finished = expectation(description: "Delegate callback executes outside the main queue")
        queue.addOperation {
            XCTAssertFalse(Thread.isMainThread)
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
    }

    // Local test CA and books.example leaf; public DER only. Verify offline at a fixed date.
    private let root = Data(base64Encoded: "MIIBNzCB3aADAgECAghd/ujbvTB40DAKBggqhkjOPQQDAjAXMRUwEwYDVQQDEwxGaXh0dXJlIFJvb3QwHhcNMjMwMTAxMDAwMDAwWhcNNDAwMTAxMDAwMDAwWjAXMRUwEwYDVQQDEwxGaXh0dXJlIFJvb3QwWTATBgcqhkjOPQIBBggqhkjOPQMBBwNCAARLGOG1lFhWOPKAyDKVy4CMKOyveBfAU813hg82VePL4OFJg5vHnJA9E/S88iclv0F7RpVpG0IR7cgEAq+4iWdFoxMwETAPBgNVHRMBAf8EBTADAQH/MAoGCCqGSM49BAMCA0kAMEYCIQDpAI1Hw2T3rBkG6UCxaYwbet0dRPKhO5QKg9UIvgebNgIhANixYNG7JEKnuEApTlrRuhL9C8Mao75b7l2IEroa+pYA")!
    private let leaf = Data(base64Encoded: "MIIBYTCCAQagAwIBAgIEAQIDBDAKBggqhkjOPQQDAjAXMRUwEwYDVQQDEwxGaXh0dXJlIFJvb3QwHhcNMjUwMTAxMDAwMDAwWhcNMjUwNjAxMDAwMDAwWjAYMRYwFAYDVQQDEw1ib29rcy5leGFtcGxlMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAErMnRaUuix94HJe1/2mYVeq9wREs9ifK+eriUTU+lp12qDKzGpI2cqX3J+LAy07OvI+4WCO8Vx/+8FufVDpQwuKM/MD0wGAYDVR0RBBEwD4INYm9va3MuZXhhbXBsZTAMBgNVHRMBAf8EAjAAMBMGA1UdJQQMMAoGCCsGAQUFBwMBMAoGCCqGSM49BAMCA0kAMEYCIQDJz/yF937ekb/5x6TIdGtNrx3PS0dn3UfrcWbIrZYuAAIhAKGFWI9OukVcQaiJstRw8MSlUMgppfWJqfyGnWuIBDYf")!

    func testPrivateCAStillRequiresCorrectHostPortAndValidDate() async throws {
        let (ca, site) = (root, leaf)
        try await Task.detached { try Self.checkCertificate(root: ca, leaf: site) }.value
    }

    private static func checkCertificate(root: Data, leaf: Data) throws {
        XCTAssertFalse(Thread.isMainThread)
        let grant = try XCTUnwrap(SourceTrustAnchor(sourceURL: "https://books.example:8443/library", certificate: root))
        XCTAssertTrue(grant.matches(host: "BOOKS.EXAMPLE", port: 8443))
        XCTAssertFalse(grant.matches(host: "books.example", port: 443))
        XCTAssertFalse(grant.matches(host: "cdn.books.example", port: 8443))
        XCTAssertNil(SourceTrustAnchor(sourceURL: "http://books.example", certificate: root))
        XCTAssertNil(SourceTrustAnchor(sourceURL: "https://books.example", certificate: Data([1, 2])))
        let cert = try XCTUnwrap(SecCertificateCreateWithData(nil, leaf as CFData))
        var candidate: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates(cert, SecPolicyCreateSSL(true, "books.example" as CFString), &candidate), errSecSuccess)
        let trust = try XCTUnwrap(candidate)
        XCTAssertEqual(SecTrustSetNetworkFetchAllowed(trust, false), errSecSuccess)
        XCTAssertEqual(SecTrustSetVerifyDate(trust, Date(timeIntervalSince1970: 1_740_000_000) as CFDate), errSecSuccess)
        XCTAssertFalse(SecTrustEvaluateWithError(trust, nil))
        XCTAssertTrue(grant.validates(trust))
        let other = try XCTUnwrap(SourceTrustAnchor(sourceURL: "https://other.example", certificate: root))
        XCTAssertFalse(other.validates(trust))
        XCTAssertFalse(SecTrustEvaluateWithError(trust, nil), "The original system trust must remain unchanged")
        XCTAssertEqual(SecTrustSetVerifyDate(trust, Date(timeIntervalSince1970: 1_760_000_000) as CFDate), errSecSuccess)
        XCTAssertFalse(grant.validates(trust))
    }

    @MainActor func testWebViewUsesSystemHandlingForNonTrustChallenges() async throws {
        let grant = try XCTUnwrap(SourceTrustAnchor(sourceURL: "https://books.example", certificate: root))
        let space = URLProtectionSpace(host: grant.host, port: grant.port, protocol: "https", realm: nil,
                                       authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
        let challenge = URLAuthenticationChallenge(protectionSpace: space, proposedCredential: nil,
            previousFailureCount: 0, failureResponse: nil, error: nil, sender: TestChallengeSender())
        for anchor in [nil, grant] {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                SourceTrustAnchor.respondToWebView(challenge, anchor: anchor) { disposition, credential in
                    XCTAssertTrue(Thread.isMainThread)
                    XCTAssertEqual(disposition, .performDefaultHandling)
                    XCTAssertNil(credential)
                    done.resume()
                }
            }
        }
    }

    func testJSSourceWorkerInheritsOnlyItsCallingTaskAnchor() async throws {
        let grant = try XCTUnwrap(SourceTrustAnchor(sourceURL: "https://books.example", certificate: root))
        let active = try await SourceTrustAnchor.$current.withValue(grant) {
            try await JSSourceExecution.run(timeout: 5) { SourceTrustAnchor.current?.generation }
        }
        let unscoped = try await JSSourceExecution.run(timeout: 5) { SourceTrustAnchor.current?.generation }
        XCTAssertEqual(active, grant.generation)
        XCTAssertNil(unscoped)
        XCTAssertNil(LegadoHTTPPolicy().trustAnchor)
    }

    @MainActor func testLocalGrantIsScopedRevocableAndNotRestoredAfterReplacementOrDelete() async throws {
        let file = "source-anchor-\(UUID().uuidString).sqlite"
        let directory = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(file + suffix))
            }
        }
        let db = Database(filename: file)
        let repo = SQLiteSourceRepository(database: db)
        let importer = ImportSourcesUseCase(validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
                                            repository: repo, logger: AppLogger(), xbsDecoder: XBSDecoder())
        func load(_ alias: String, _ path: String) async throws -> StoredSource {
            let raw = try JSONSerialization.data(withJSONObject: ["bookSourceName": alias,
                "bookSourceUrl": "https://books.example/\(alias)", "searchUrl": "https://books.example/\(path)"])
            _ = try await importer.execute(rawData: raw, fileExtension: "json")
            let stored = try await repo.fetchSourceByID(alias)
            return try XCTUnwrap(stored)
        }
        let first = try await load("first", "v1")
        let second = try await load("second", "v1")
        let initial = try await repo.trustAnchor(for: first.normalized)
        XCTAssertNil(initial)
        try await repo.setTrustAnchor(root, for: first)
        let reopened = SQLiteSourceRepository(database: Database(filename: file))
        let saved = try await reopened.trustAnchor(for: first.normalized)
        let sibling = try await repo.trustAnchor(for: second.normalized)
        XCTAssertEqual(saved?.certificate, root)
        XCTAssertNil(sibling)
        try await repo.setTrustAnchor(nil, for: first)
        let revoked = try await reopened.trustAnchor(for: first.normalized)
        XCTAssertNil(revoked)
        try await repo.setTrustAnchor(root, for: first)
        let updated = try await load("first", "v2")
        let afterReplace = try await repo.trustAnchor(for: updated.normalized)
        XCTAssertNil(afterReplace)
        do {
            try await repo.setTrustAnchor(root, for: first)
            XCTFail("A stale detail screen must not grant trust to the replacement")
        } catch ReaderError.invalidSource { }
        try await repo.setTrustAnchor(root, for: updated)
        try await repo.deleteSources([updated.id])
        let reimported = try await load("first", "v2")
        let afterDelete = try await repo.trustAnchor(for: reimported.normalized)
        XCTAssertNil(afterDelete)
    }
}

private final class TestChallengeSender: NSObject, URLAuthenticationChallengeSender {
    func use(_ credential: URLCredential, for challenge: URLAuthenticationChallenge) { XCTFail() }
    func continueWithoutCredential(for challenge: URLAuthenticationChallenge) { XCTFail() }
    func cancel(_ challenge: URLAuthenticationChallenge) { XCTFail() }
    func performDefaultHandling(for challenge: URLAuthenticationChallenge) { XCTFail() }
    func rejectProtectionSpaceAndContinue(with challenge: URLAuthenticationChallenge) { XCTFail() }
}
