import CryptoKit
import Foundation
import Security

/// Only the native action runner binds this context. It is not a rule option,
/// and cannot be decoded from an imported source or a cached request.
struct SourceTrustAnchor: Hashable, Sendable {
    @TaskLocal static var current: SourceTrustAnchor?

    /// DispatchQueue and OperationQueue do not inherit Swift task locals.
    static func capturingCurrent(_ work: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let snapshot = current
        return { $current.withValue(snapshot, operation: work) }
    }

    let generation: UUID
    let host: String
    let port: Int
    let certificate: Data

    static func origin(_ value: String) -> (host: String, port: Int)? {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), !host.isEmpty,
              (1...65535).contains(url.port ?? 443) else { return nil }
        return (host, url.port ?? 443)
    }

    init?(sourceURL: String, certificate: Data, generation: UUID = UUID()) {
        guard let origin = Self.origin(sourceURL), (1...65_536).contains(certificate.count),
              let parsed = SecCertificateCreateWithData(nil, certificate as CFData),
              SecCertificateCopyData(parsed) as Data == certificate else { return nil }
        self.generation = generation
        self.host = origin.host
        self.port = origin.port
        self.certificate = certificate
    }

    var fingerprint: String {
        SHA256.hash(data: certificate).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    func matches(host: String, port: Int) -> Bool {
        self.host == host.lowercased() && self.port == port
    }

    /// Evaluate a separate trust object with a hostname-bound SSL policy. Never
    /// modify the system trust on failure or accept an arbitrary server chain.
    func validates(_ trust: SecTrust) -> Bool {
        guard let anchor = SecCertificateCreateWithData(nil, certificate as CFData),
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], !chain.isEmpty else { return false }
        var candidate: SecTrust?
        guard SecTrustCreateWithCertificates(chain as CFArray, SecPolicyCreateSSL(true, host as CFString), &candidate) == errSecSuccess,
              let candidate,
              SecTrustSetAnchorCertificates(candidate, [anchor] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(candidate, true) == errSecSuccess,
              SecTrustSetNetworkFetchAllowed(candidate, false) == errSecSuccess else { return false }
        // Preserve the verification time of the original challenge, including
        // the fixed dates in offline verification fixtures.
        let date = Date(timeIntervalSinceReferenceDate: SecTrustGetVerifyTime(trust))
        guard SecTrustSetVerifyDate(candidate, date as CFDate) == errSecSuccess else { return false }
        return SecTrustEvaluateWithError(candidate, nil)
    }

    private static func credential(for challenge: URLAuthenticationChallenge, anchor: Self?) -> URLCredential? {
        let space = challenge.protectionSpace
        guard let anchor, challenge.previousFailureCount == 0,
              space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              space.protocol?.lowercased() == "https", space.proxyType == nil,
              anchor.matches(host: space.host, port: space.port),
              let trust = space.serverTrust, anchor.validates(trust) else { return nil }
        return URLCredential(trust: trust)
    }

    static func respond(to challenge: URLAuthenticationChallenge, anchor: Self?,
                        completion: (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let result = credential(for: challenge, anchor: anchor)
        completion(result == nil ? .performDefaultHandling : .useCredential, result)
    }

    /// WebKit calls its navigation delegate on the main actor. Only return the
    /// disposition there; chain evaluation can synchronously contact trustd.
    @MainActor static func respondToWebView(_ challenge: URLAuthenticationChallenge, anchor: Self?,
        completion: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let anchor else {
            completion(.performDefaultHandling, nil)
            return
        }
        Task { @MainActor in
            let result = await Task.detached(priority: .userInitiated) {
                Self.credential(for: challenge, anchor: anchor)
            }.value
            completion(result == nil ? .performDefaultHandling : .useCredential, result)
        }
    }
}

extension SQLiteSourceRepository {
    /// Reject approval from a detail screen opened before a replacement or deletion.
    func setTrustAnchor(_ certificate: Data?, for source: StoredSource) async throws {
        if let certificate, SourceTrustAnchor(sourceURL: source.source.sourceUrl, certificate: certificate) == nil {
            throw ReaderError.invalidSource("请选择有效的 DER 编码证书和 HTTPS 书源。")
        }
        try await database.withTransaction { db in
            let rows = try db.query("SELECT raw_json, source_url, created_at, updated_at FROM sources WHERE id = ?;",
                                    bindings: [.text(source.id)])
            guard let row = rows.first, StoredSource.sameUTF8Bytes(row.string("raw_json"), source.rawJSON),
                  row.string("source_url") == source.source.sourceUrl,
                  Date(timeIntervalSince1970: row.double("created_at")) == source.importedAt,
                  Date(timeIntervalSince1970: row.double("updated_at")) == source.updatedAt else {
                throw ReaderError.invalidSource("书源已变更，请重新打开详情。")
            }
            if let certificate {
                try db.execute("INSERT OR REPLACE INTO source_trust_anchors (source_id, generation, certificate) VALUES (?, ?, ?);",
                               bindings: [.text(source.id), .text(UUID().uuidString), .blob(certificate)])
            } else {
                try db.execute("DELETE FROM source_trust_anchors WHERE source_id = ?;", bindings: [.text(source.id)])
            }
        }
    }

    func trustAnchor(for source: NormalizedBookSource) async throws -> SourceTrustAnchor? {
        // Read normalized_json only for the few sources with a local anchor.
        let rows = try await database.query("""
            SELECT a.certificate, a.generation, s.normalized_json, s.source_url, s.enable
            FROM source_trust_anchors a JOIN sources s ON a.source_id = s.id WHERE a.source_id = ?;
            """, bindings: [.text(source.alias)])
        guard let row = rows.first, case .blob(let der)? = row["certificate"],
              let generation = UUID(uuidString: row.string("generation")),
              row.string("source_url") == source.sourceUrl else { return nil }
        let stored = try JSONDecoder().decode(NormalizedBookSource.self, from: Data(row.string("normalized_json").utf8))
        guard stored.withEnabled(row.integer("enable") != 0) == source else { return nil }
        return SourceTrustAnchor(sourceURL: source.sourceUrl, certificate: der, generation: generation)
    }
}
