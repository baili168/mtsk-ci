import Foundation
import XCTest
@testable import mtsk

final class WebDAVBackupClientResponseLimitTests: XCTestCase {
    func testErrorExcerptRedactsCredentialsURLsAndEmailBeforeHistoryPersistence() {
        let excerpt = WebDAVBackupClient.redactErrorExcerpt(Data(
            "Authorization: Bearer Basic c2VjcmV0\npassword=very-secret; contact ops@example.com\n<password>xml-password</password>\nhttps://dav.example/error?token=signed-value".utf8))
        XCTAssertFalse(excerpt.contains("c2VjcmV0"))
        XCTAssertFalse(excerpt.contains("very-secret"))
        XCTAssertFalse(excerpt.contains("xml-password"))
        XCTAssertFalse(excerpt.contains("ops@example.com"))
        XCTAssertFalse(excerpt.contains("signed-value"))
        XCTAssertTrue(excerpt.contains("<redacted>"))
    }

    func testTrustPolicyRejectsDeeplyEncodedTraversalAfterFullPathDecoding() throws {
        let endpoint = try XCTUnwrap(URL(string: "https://dav.example/account/root/"))
        let policy = try XCTUnwrap(WebDAVURLTrustPolicy(endpoint: endpoint))

        var attackerURL = URLComponents()
        attackerURL.scheme = "https"
        attackerURL.host = "dav.example"
        attackerURL.percentEncodedPath = "/account/root/%252525252e%252525252e/private/backup.json"
        let attackerHref = try XCTUnwrap(attackerURL.url).absoluteString
        XCTAssertNil(policy.resolve(href: attackerHref), "Nested dot segments must not escape the trusted DAV root")
        XCTAssertNotNil(policy.resolve(href: "nested/backup.json"), "Ordinary in-root relative hrefs remain allowed")
    }

    func testChunkedPropfindResponseWithoutContentLengthIsRejectedAtListingCap() async throws {
        let client = WebDAVBackupClient(session: Self.stubSession())
        do {
            _ = try await client.listBackups(configuration: .init(
                endpoint: "https://webdav.example/oversized-list/", username: "", password: ""))
            XCTFail("An oversized chunked PROPFIND response must be rejected")
        } catch WebDAVBackupError.responseTooLarge(let limit) {
            XCTAssertEqual(limit, WebDAVBackupClient.maxListingResponseBytes)
        }
    }

    func testUploadErrorExcerptIsCapped() async throws {
        let client = WebDAVBackupClient(session: Self.stubSession())
        do {
            _ = try await client.upload(data: Data("backup".utf8), suggestedFilename: "backup.json",
                configuration: .init(endpoint: "https://webdav.example/put-error/", username: "", password: ""))
            XCTFail("The fixture returns an upload error")
        } catch WebDAVBackupError.uploadFailed(let status, let excerpt) {
            XCTAssertEqual(status, 507)
            XCTAssertLessThanOrEqual(excerpt.utf8.count, 4 * 1_024)
        }
    }

    func testSuccessfulUploadDoesNotBufferLargeResponse() async throws {
        let client = WebDAVBackupClient(session: Self.stubSession())
        let result = try await client.upload(data: Data("backup".utf8), suggestedFilename: "backup.json",
            configuration: .init(endpoint: "https://webdav.example/put-large-success/", username: "", password: ""))
        XCTAssertEqual(result.statusCode, 200)
    }

    func testDeleteErrorExcerptIsCapped() async throws {
        let client = WebDAVBackupClient(session: Self.stubSession())
        let file = WebDAVBackupRemoteFile(name: "backup.json",
            url: URL(string: "https://webdav.example/delete-error/backup.json")!, size: nil, modifiedAt: nil)
        do {
            try await client.delete(file: file,
                configuration: .init(endpoint: "https://webdav.example/delete-error/", username: "", password: ""))
            XCTFail("The fixture returns a delete error")
        } catch WebDAVBackupError.deleteFailed(let status, let excerpt) {
            XCTAssertEqual(status, 500)
            XCTAssertLessThanOrEqual(excerpt.utf8.count, 4 * 1_024)
        }
    }

    func testSuccessfulDeleteDoesNotBufferLargeResponse() async throws {
        let client = WebDAVBackupClient(session: Self.stubSession())
        let file = WebDAVBackupRemoteFile(name: "backup.json",
            url: URL(string: "https://webdav.example/delete-large-success/backup.json")!, size: nil, modifiedAt: nil)
        try await client.delete(file: file,
            configuration: .init(endpoint: "https://webdav.example/delete-large-success/", username: "", password: ""))
    }

    private static func stubSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebDAVResponseLimitURLProtocol.self]
        return URLSession(configuration: configuration)
    }
}

/// Emits responses in small chunks and deliberately omits Content-Length so the
/// client must enforce its limit while consuming the stream, not from a header.
private final class WebDAVResponseLimitURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let status: Int
        let bodySize: Int
        let requestBody = Self.readBody(request)
        switch (request.httpMethod ?? "GET", url.path) {
        case ("PROPFIND", let path) where path.contains("oversized-list"):
            status = 207
            bodySize = Int(WebDAVBackupClient.maxListingResponseBytes) + 1
        case ("PUT", let path) where path.contains("put-error"):
            status = requestBody == Data("backup".utf8) ? 507 : 400
            bodySize = 128 * 1_024
        case ("PUT", let path) where path.contains("put-large-success"):
            status = requestBody == Data("backup".utf8) ? 200 : 400
            bodySize = 128 * 1_024
        case ("DELETE", let path) where path.contains("delete-error"):
            status = 500
            bodySize = 128 * 1_024
        case ("DELETE", let path) where path.contains("delete-large-success"):
            status = 200
            bodySize = 128 * 1_024
        default:
            status = 204
            bodySize = 0
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let chunkSize = 16 * 1_024
        var remaining = bodySize
        while remaining > 0 {
            let count = min(chunkSize, remaining)
            client?.urlProtocol(self, didLoad: Data(repeating: 0x78, count: count))
            remaining -= count
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBody(_ request: URLRequest) -> Data? {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var body = Data()
        var buffer = [UInt8](repeating: 0, count: 8 * 1_024)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            body.append(contentsOf: buffer.prefix(count))
        }
        return body
    }
}
