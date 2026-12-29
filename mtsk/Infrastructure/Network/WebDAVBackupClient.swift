//
//  WebDAVBackupClient.swift
//  mtsk
//
//  Created by Codex on 2026/5/10.
//

import Foundation
import CryptoKit
import Security

struct WebDAVBackupConfiguration: Equatable {
    let endpoint: String
    let username: String
    let password: String

    var isUsable: Bool {
        URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
    }
}

struct WebDAVBackupUploadResult: Equatable {
    let finalURL: URL
    let statusCode: Int
}

struct WebDAVBackupRemoteFile: Identifiable, Hashable, Codable {
    let name: String
    let url: URL
    let size: Int64?
    let modifiedAt: Date?

    var id: String { url.absoluteString }

    var isLikelyBackup: Bool {
        let lowercasedName = name.lowercased()
        return lowercasedName.hasPrefix("backup")
            || lowercasedName.hasPrefix("mtsk-backup")
            || lowercasedName.hasSuffix(".mtskbackup")
            || lowercasedName.hasSuffix(".json")
    }
}

enum WebDAVBackupError: LocalizedError {
    case invalidEndpoint
    case insecureCredentialTransport
    case untrustedRemoteURL
    case invalidResponse
    case uploadFailed(Int, String)
    case listFailed(Int, String)
    case downloadFailed(Int, String)
    case deleteFailed(Int, String)
    case responseTooLarge(Int64)

    var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "WebDAV 地址无效。"
        case .insecureCredentialTransport:
            return "WebDAV 用户名和密码只能通过 HTTPS 发送。"
        case .untrustedRemoteURL:
            return "WebDAV 返回了配置目录之外的地址，操作已取消。"
        case .invalidResponse:
            return "WebDAV 服务没有返回有效响应。"
        case .uploadFailed(let statusCode, let body):
            if body.isEmpty {
                return "WebDAV 上传失败，状态码 \(statusCode)。"
            }
            return "WebDAV 上传失败，状态码 \(statusCode)：\(body)"
        case .listFailed(let statusCode, let body):
            if body.isEmpty {
                return "WebDAV 列表读取失败，状态码 \(statusCode)。"
            }
            return "WebDAV 列表读取失败，状态码 \(statusCode)：\(body)"
        case .downloadFailed(let statusCode, let body):
            if body.isEmpty {
                return "WebDAV 下载失败，状态码 \(statusCode)。"
            }
            return "WebDAV 下载失败，状态码 \(statusCode)：\(body)"
        case .deleteFailed(let statusCode, let body):
            if body.isEmpty {
                return "WebDAV 删除失败，状态码 \(statusCode)。"
            }
            return "WebDAV 删除失败，状态码 \(statusCode)：\(body)"
        case .responseTooLarge(let limit):
            return "云端备份文件超过上限（\(limit / 1_048_576) MB），已取消下载。"
        }
    }
}

struct WebDAVBackupClient {
    var session: URLSession = .shared

    /// Depth-1 PROPFIND should be modest, while this permits large backup directories.
    /// The body is streamed so even chunked responses cannot grow memory without bound.
    static let maxListingResponseBytes: Int64 = 8 * 1_024 * 1_024
    /// PUT/DELETE error responses are diagnostic only; never retain an arbitrary server body.
    private static let maxErrorExcerptBytes: Int64 = 4 * 1_024

    func upload(
        data: Data,
        suggestedFilename: String,
        configuration: WebDAVBackupConfiguration
    ) async throws -> WebDAVBackupUploadResult {
        guard let directory = directoryURL(from: configuration.endpoint),
              let policy = WebDAVURLTrustPolicy(endpoint: directory) else {
            throw WebDAVBackupError.invalidEndpoint
        }

        var endpoint = directory
        endpoint.appendPathComponent(safeFilename(suggestedFilename))
        guard policy.allows(endpoint) else {
            throw WebDAVBackupError.invalidEndpoint
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "PUT"
        request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue(String(data.count), forHTTPHeaderField: "Content-Length")

        let authorization = try authorizationHeader(for: configuration, policy: policy)
        applyAuthorization(authorization, policy: policy, to: &request)

        let redirectDelegate = WebDAVRedirectDelegate(policy: policy, authorization: authorization)
        request.httpBody = data
        let (bytes, response) = try await session.bytes(for: request, delegate: redirectDelegate)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw WebDAVBackupError.invalidResponse
        }
        guard let responseURL = httpResponse.url, policy.allows(responseURL) else {
            throw WebDAVBackupError.untrustedRemoteURL
        }
        let body = try await Self.readBounded(bytes, limit: Self.maxErrorExcerptBytes, throwing: false)
        guard (200...299).contains(httpResponse.statusCode) || httpResponse.statusCode == 201 || httpResponse.statusCode == 204 else {
            throw WebDAVBackupError.uploadFailed(httpResponse.statusCode, Self.redactErrorExcerpt(body))
        }
        return WebDAVBackupUploadResult(finalURL: responseURL, statusCode: httpResponse.statusCode)
    }

    func listBackups(configuration: WebDAVBackupConfiguration) async throws -> [WebDAVBackupRemoteFile] {
        guard let endpoint = directoryURL(from: configuration.endpoint),
              let policy = WebDAVURLTrustPolicy(endpoint: endpoint) else {
            throw WebDAVBackupError.invalidEndpoint
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <d:propfind xmlns:d="DAV:">
          <d:prop>
            <d:displayname/>
            <d:getcontentlength/>
            <d:getlastmodified/>
            <d:resourcetype/>
          </d:prop>
        </d:propfind>
        """.utf8)
        let authorization = try authorizationHeader(for: configuration, policy: policy)
        applyAuthorization(authorization, policy: policy, to: &request)

        let redirectDelegate = WebDAVRedirectDelegate(policy: policy, authorization: authorization)
        let (bytes, response) = try await session.bytes(for: request, delegate: redirectDelegate)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw WebDAVBackupError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) || httpResponse.statusCode == 207 else {
            let body = try await Self.readBounded(bytes, limit: Self.maxErrorExcerptBytes, throwing: false)
            throw WebDAVBackupError.listFailed(httpResponse.statusCode, Self.redactErrorExcerpt(body))
        }

        guard let responseURL = httpResponse.url, policy.allows(responseURL) else {
            throw WebDAVBackupError.untrustedRemoteURL
        }

        if httpResponse.expectedContentLength > Self.maxListingResponseBytes {
            throw WebDAVBackupError.responseTooLarge(Self.maxListingResponseBytes)
        }
        let data = try await Self.readBounded(bytes, limit: Self.maxListingResponseBytes, throwing: true)
        let parsedFiles: [WebDAVBackupRemoteFile] = WebDAVPropfindParser.parse(data: data, policy: policy)
        let backupFiles: [WebDAVBackupRemoteFile] = parsedFiles.filter { file in
            file.isLikelyBackup
        }
        let files = backupFiles.sorted(by: Self.sortRemoteFiles)
        return files
    }

    private static func sortRemoteFiles(
        _ lhs: WebDAVBackupRemoteFile,
        _ rhs: WebDAVBackupRemoteFile
    ) -> Bool {
        switch (lhs.modifiedAt, rhs.modifiedAt) {
        case let (left?, right?) where left != right:
            return left > right
        default:
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func download(
        file: WebDAVBackupRemoteFile,
        configuration: WebDAVBackupConfiguration,
        maxBytes: Int64 = Int64(BackupConstants.maxDataBytes)
    ) async throws -> Data {
        guard let endpoint = directoryURL(from: configuration.endpoint),
              let policy = WebDAVURLTrustPolicy(endpoint: endpoint) else {
            throw WebDAVBackupError.invalidEndpoint
        }
        guard policy.allows(file.url) else {
            throw WebDAVBackupError.untrustedRemoteURL
        }
        if let size = file.size, size > maxBytes {
            throw WebDAVBackupError.responseTooLarge(maxBytes)
        }

        var request = URLRequest(url: file.url)
        request.httpMethod = "GET"
        let authorization = try authorizationHeader(for: configuration, policy: policy)
        applyAuthorization(authorization, policy: policy, to: &request)

        let redirectDelegate = WebDAVRedirectDelegate(policy: policy, authorization: authorization)
        let (bytes, response) = try await session.bytes(for: request, delegate: redirectDelegate)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw WebDAVBackupError.invalidResponse
        }
        guard let responseURL = httpResponse.url, policy.allows(responseURL) else {
            throw WebDAVBackupError.untrustedRemoteURL
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            let body = try await Self.readBounded(bytes, limit: 4096, throwing: false)
            throw WebDAVBackupError.downloadFailed(httpResponse.statusCode, Self.redactErrorExcerpt(body))
        }
        if httpResponse.expectedContentLength > maxBytes {
            throw WebDAVBackupError.responseTooLarge(maxBytes)
        }
        return try await Self.readBounded(bytes, limit: maxBytes, throwing: true)
    }

    /// Streams the body so an oversized or endless response is cut off instead of buffered whole.
    private static func readBounded(
        _ bytes: URLSession.AsyncBytes,
        limit: Int64,
        throwing: Bool
    ) async throws -> Data {
        var data = Data()
        for try await byte in bytes {
            if Int64(data.count) >= limit {
                if throwing { throw WebDAVBackupError.responseTooLarge(limit) }
                break
            }
            data.append(byte)
        }
        return data
    }

    /// HTTP error excerpts are stored in retry/history UserDefaults and shown
    /// verbatim. Redact credentials, signed URLs, and email addresses before
    /// they leave the networking layer.
    static func redactErrorExcerpt(_ data: Data) -> String {
        guard var text = String(data: data, encoding: .utf8) else { return "" }
        let patterns = [
            #"(?is)<(authorization|cookie|set-cookie|password|passwd|[^<]*token[^<]*|secret|api[_-]?key)\b[^>]*>.*?</\1\s*>"#,
            #"(?i)(authorization|cookie|set-cookie|password|passwd|(?<![a-z0-9_-])[a-z0-9_-]*token|secret|api[_-]?key)[\"']*\s*[:=]\s*[^\r\n]+"#,
            #"(?i)https?://[^\s\"'<>]+"#,
            #"(?i)(?<![a-z0-9.!#$%&'*+/=?^_`{|}~-])[a-z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-z0-9-]+(?:\.[a-z0-9-]+)+"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            text = regex.stringByReplacingMatches(in: text,
                range: NSRange(text.startIndex..<text.endIndex, in: text), withTemplate: "<redacted>")
        }
        return text
    }

    func delete(file: WebDAVBackupRemoteFile, configuration: WebDAVBackupConfiguration) async throws {
        guard let endpoint = directoryURL(from: configuration.endpoint),
              let policy = WebDAVURLTrustPolicy(endpoint: endpoint) else {
            throw WebDAVBackupError.invalidEndpoint
        }
        guard policy.allows(file.url) else {
            throw WebDAVBackupError.untrustedRemoteURL
        }

        var request = URLRequest(url: file.url)
        request.httpMethod = "DELETE"
        let authorization = try authorizationHeader(for: configuration, policy: policy)
        applyAuthorization(authorization, policy: policy, to: &request)

        let redirectDelegate = WebDAVRedirectDelegate(policy: policy, authorization: authorization)
        let (bytes, response) = try await session.bytes(for: request, delegate: redirectDelegate)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw WebDAVBackupError.invalidResponse
        }
        guard let responseURL = httpResponse.url, policy.allows(responseURL) else {
            throw WebDAVBackupError.untrustedRemoteURL
        }
        let body = try await Self.readBounded(bytes, limit: Self.maxErrorExcerptBytes, throwing: false)
        guard (200...299).contains(httpResponse.statusCode) || httpResponse.statusCode == 404 else {
            throw WebDAVBackupError.deleteFailed(httpResponse.statusCode, Self.redactErrorExcerpt(body))
        }
    }

    private func safeFilename(_ filename: String) -> String {
        let trimmed = filename.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = trimmed.isEmpty ? "mtsk-backup.json" : trimmed
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        return fallback.components(separatedBy: invalid).joined(separator: "-")
    }

    private func directoryURL(from endpoint: String) -> URL? {
        guard var url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        if !url.path.hasSuffix("/") {
            url.appendPathComponent("")
        }
        return url
    }

    private func authorizationHeader(
        for configuration: WebDAVBackupConfiguration,
        policy: WebDAVURLTrustPolicy
    ) throws -> String? {
        let user = configuration.username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !user.isEmpty else { return nil }
        guard policy.allowsCredentialTransport else {
            throw WebDAVBackupError.insecureCredentialTransport
        }
        let token = "\(user):\(configuration.password)"
        guard let encoded = token.data(using: .utf8)?.base64EncodedString() else { return nil }
        return "Basic \(encoded)"
    }

    private func applyAuthorization(
        _ authorization: String?,
        policy: WebDAVURLTrustPolicy,
        to request: inout URLRequest
    ) {
        request.setValue(nil, forHTTPHeaderField: "Authorization")
        guard let authorization,
              let url = request.url,
              policy.allows(url) else {
            return
        }
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
    }
}

struct WebDAVURLTrustPolicy: Sendable {
    let endpoint: URL

    private let scheme: String
    private let host: String
    private let port: Int
    private let rootSegments: [String]

    var allowsCredentialTransport: Bool { scheme == "https" }

    init?(endpoint: URL) {
        guard let components = URLComponents(url: endpoint, resolvingAgainstBaseURL: true),
              let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = components.host?.lowercased(),
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              let port = Self.effectivePort(scheme: scheme, explicitPort: components.port),
              let rootSegments = Self.normalizedPathSegments(components.percentEncodedPath) else {
            return nil
        }

        self.endpoint = endpoint
        self.scheme = scheme
        self.host = host
        self.port = port
        self.rootSegments = rootSegments
    }

    func allows(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              components.scheme?.lowercased() == scheme,
              components.host?.lowercased() == host,
              Self.effectivePort(
                  scheme: components.scheme?.lowercased() ?? "",
                  explicitPort: components.port
              ) == port,
              components.user == nil,
              components.password == nil,
              components.fragment == nil,
              let candidateSegments = Self.normalizedPathSegments(components.percentEncodedPath),
              candidateSegments.count >= rootSegments.count else {
            return false
        }
        return Array(candidateSegments.prefix(rootSegments.count)) == rootSegments
    }

    func resolve(href: String) -> URL? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let candidate: URL?
        if let absolute = URL(string: trimmed), absolute.scheme != nil {
            candidate = absolute
        } else if trimmed.hasPrefix("//") {
            candidate = URL(string: "\(scheme):\(trimmed)")
        } else {
            candidate = URL(string: trimmed, relativeTo: endpoint)?.absoluteURL
        }

        guard let candidate, allows(candidate) else { return nil }
        return candidate
    }

    func redirectRequest(_ request: URLRequest, authorization: String?) -> URLRequest? {
        guard let url = request.url, allows(url) else { return nil }
        var trustedRequest = request
        trustedRequest.setValue(nil, forHTTPHeaderField: "Authorization")
        if let authorization {
            trustedRequest.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        return trustedRequest
    }

    private static func effectivePort(scheme: String, explicitPort: Int?) -> Int? {
        if let explicitPort {
            return explicitPort
        }
        switch scheme {
        case "http": return 80
        case "https": return 443
        default: return nil
        }
    }

    private static func normalizedPathSegments(_ percentEncodedPath: String) -> [String]? {
        var decodedPath = percentEncodedPath
        var reachedStablePath = false
        // Proxies and WebDAV servers do not all agree on how many times they
        // decode a path. Resolve nested escapes fully (within a small bound)
        // before checking root confinement; if the bound is exhausted, fail
        // closed instead of treating a still-encoded dot segment as ordinary.
        for _ in 0...8 {
            guard let decoded = decodedPath.removingPercentEncoding else { return nil }
            if decoded == decodedPath {
                reachedStablePath = true
                break
            }
            decodedPath = decoded
        }
        guard reachedStablePath else { return nil }

        let serverCompatiblePath = decodedPath.replacingOccurrences(of: "\\", with: "/")
        var segments: [String] = []
        for rawSegment in serverCompatiblePath.split(separator: "/", omittingEmptySubsequences: true) {
            let segment = String(rawSegment)
            switch segment {
            case ".":
                continue
            case "..":
                guard !segments.isEmpty else { return nil }
                segments.removeLast()
            default:
                segments.append(segment)
            }
        }
        return segments
    }
}

private final class WebDAVRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let policy: WebDAVURLTrustPolicy
    private let authorization: String?

    init(policy: WebDAVURLTrustPolicy, authorization: String?) {
        self.policy = policy
        self.authorization = authorization
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(policy.redirectRequest(request, authorization: authorization))
    }
}

private final class WebDAVPropfindParser: NSObject, XMLParserDelegate {
    private struct ResponseDraft {
        var href = ""
        var displayName = ""
        var size: Int64?
        var modifiedAt: Date?
        var isCollection = false
    }

    private var policy: WebDAVURLTrustPolicy
    private var drafts: [ResponseDraft] = []
    private var currentDraft: ResponseDraft?
    private var elementStack: [String] = []
    private var textBuffer = ""

    init(policy: WebDAVURLTrustPolicy) {
        self.policy = policy
    }

    static func parse(data: Data, policy: WebDAVURLTrustPolicy) -> [WebDAVBackupRemoteFile] {
        let delegate = WebDAVPropfindParser(policy: policy)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()

        var files: [WebDAVBackupRemoteFile] = []
        for draft in delegate.drafts {
            guard !draft.isCollection else { continue }

            var name = draft.displayName
            if name.isEmpty, let decodedHref = draft.href.removingPercentEncoding {
                if let lastSegment = decodedHref.split(separator: "/").last {
                    name = String(lastSegment)
                }
            }
            if name.isEmpty, let lastSegment = draft.href.split(separator: "/").last {
                name = String(lastSegment)
            }
            guard !name.isEmpty else { continue }
            guard let fileURL = delegate.policy.resolve(href: draft.href) else { continue }

            let file = WebDAVBackupRemoteFile(
                name: name,
                url: fileURL,
                size: draft.size,
                modifiedAt: draft.modifiedAt
            )
            files.append(file)
        }
        return files
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let normalized = normalize(elementName)
        elementStack.append(normalized)
        textBuffer = ""
        if normalized == "response" {
            currentDraft = ResponseDraft()
        } else if normalized == "collection" {
            currentDraft?.isCollection = true
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let normalized = normalize(elementName)
        let value = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if var draft = currentDraft {
            switch normalized {
            case "href":
                draft.href = value
            case "displayname":
                draft.displayName = value
            case "getcontentlength":
                draft.size = Int64(value)
            case "getlastmodified":
                draft.modifiedAt = Self.httpDateFormatter.date(from: value)
            default:
                break
            }
            currentDraft = draft
        }
        if normalized == "response", let draft = currentDraft {
            drafts.append(draft)
            currentDraft = nil
        }
        if !elementStack.isEmpty {
            elementStack.removeLast()
        }
        textBuffer = ""
    }

    private func normalize(_ elementName: String) -> String {
        elementName
            .split(separator: ":")
            .last
            .map { String($0).lowercased() }
            ?? elementName.lowercased()
    }

    private static let httpDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return formatter
    }()
}

enum WebDAVCredentialStore {
    private static let service = "mtsk.webdav.password"

    /// Credentials are scoped by endpoint + username. The endpoint alone is not
    /// unique: the same server can host several accounts, and switching users
    /// must not silently reuse the previous password.
    static func password(forEndpoint endpoint: String, username: String) -> String {
        let key = credentialKey(endpoint: endpoint, username: username)
        if let value = read(account: key) { return value }
        // Preserve credentials saved by the previous separator-based format.
        if let legacyKey = legacyCredentialKey(endpoint: endpoint, username: username),
           let legacy = read(account: legacyKey) { return legacy }
        // Legacy entries were stored under the endpoint only; read them once so
        // existing unauthenticated installs keep working. There is no username
        // metadata in that old item, so never hand it to a named account: doing
        // so after switching usernames could reuse the previous account's password.
        guard mayReadUnscopedLegacyPassword(username: username) else { return "" }
        return read(account: normalizedAccount(endpoint)) ?? ""
    }

    static func mayReadUnscopedLegacyPassword(username: String) -> Bool {
        normalizedAccount(username).isEmpty
    }

    /// Successful auto-sync intervals are destination/account-specific. Do not
    /// persist the raw endpoint or username as a UserDefaults key.
    static func autoSyncTimestampKey(endpoint: String, username: String) -> String {
        let identity = Data(credentialKey(endpoint: endpoint, username: username).utf8)
        let digest = SHA256.hash(data: identity).map { String(format: "%02x", $0) }.joined()
        return "webdav.lastAutoSyncAt." + digest
    }

    static func save(password: String, forEndpoint endpoint: String, username: String) {
        let key = credentialKey(endpoint: endpoint, username: username)
        write(password: password, account: key)
        if let legacyKey = legacyCredentialKey(endpoint: endpoint, username: username),
           legacyKey != normalizedAccount(endpoint) {
            SecItemDelete(baseQuery(account: legacyKey) as CFDictionary)
        }
        // The old endpoint-only entry can no longer be trusted once a scoped
        // value exists: remove it so another account never reads it.
        SecItemDelete(baseQuery(account: normalizedAccount(endpoint)) as CFDictionary)
    }

    static func password(for account: String) -> String {
        read(account: normalizedAccount(account)) ?? ""
    }

    static func save(password: String, for account: String) {
        write(password: password, account: normalizedAccount(account))
    }

    private static func credentialKey(endpoint: String, username: String) -> String {
        let server = normalizedAccount(endpoint)
        let user = normalizedAccount(username)
        // Length-prefix UTF-8 components instead of joining with a sentinel:
        // both endpoint and username are user input and may contain that byte.
        // `server␟user␟privileged` must not alias `server␟user` / `privileged`.
        return "\(server.utf8.count):\(server)\(user.utf8.count):\(user)"
    }

    private static func legacyCredentialKey(endpoint: String, username: String) -> String? {
        let server = normalizedAccount(endpoint)
        let user = normalizedAccount(username)
        guard !server.contains("\u{1f}"), !user.contains("\u{1f}") else { return nil }
        return user.isEmpty ? server : "\(server)\u{1f}\(user)"
    }

    private static func read(account: String) -> String? {
        let key = normalizedAccount(account)
        guard !key.isEmpty else { return nil }
        var query = baseQuery(account: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let password = String(data: data, encoding: .utf8) else {
            return nil
        }
        return password
    }

    private static func write(password: String, account: String) {
        let key = normalizedAccount(account)
        guard !key.isEmpty else { return }
        let passwordData = Data(password.utf8)
        SecItemDelete(baseQuery(account: key) as CFDictionary)
        guard !password.isEmpty else { return }

        var item = baseQuery(account: key)
        item[kSecValueData as String] = passwordData
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    private static func normalizedAccount(_ account: String) -> String {
        account.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
