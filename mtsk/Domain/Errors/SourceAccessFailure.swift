import Foundation

/// A failed content rule retains the server's access decision. Successful
/// rules remain free to handle non-2xx responses themselves.
struct SourceAccessFailure: Equatable, Sendable {
    /// siteRefused：站点直接拒绝（HTTP 403 且没有任何账号说明，常见于限 IP / 防爬），
    /// 与账号权限无关，提示用户换源而不是去查账号。
    enum Kind: Equatable, Sendable { case authentication, permission, siteRefused, verification }
    let kind: Kind
    let statusCode: Int
    let message: String
    /// The XBS rule callback's configError, independent of the host's login or permission message.
    var xbsConfigError: String? = nil
    struct XBSHTTPRefusal: Equatable, Sendable {
        enum Scheme: String, Sendable { case basic = "Basic", bearer = "Bearer" }
        let publicScheme: Scheme?
    }
    /// Host-only metadata for a rejected XBS transport response. No challenge parameters are retained.
    var xbsHTTPRefusal: XBSHTTPRefusal? = nil
    /// The rule's terminal display text when a direct HTTP 401 contained a known public refusal.
    var xbsRefusalFormat: XBSRefusalFormatObservation? = nil

    /// Some sources render a verification notice followed by WebView diagnostics
    /// as a successful text chapter. Never propagate the diagnostic payload.
    static func chapterVerification(in text: String) -> SourceAccessFailure? {
        let opening = text.prefix(768)
        guard opening.contains("STV_WEBVIEW_PROBE"),
              opening.contains("站点要求验证码") || opening.contains("Vui lòng xác nhận để tiếp tục") else { return nil }
        return SourceAccessFailure(kind: .verification, statusCode: 0,
            message: "请点「原站验证」，在网页中完成验证，再点「验证完成，重试」。")
    }

    static func contentFailure(response: LoadedResponse) -> SourceAccessFailure? {
        let object = response.text.flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        func envelopeStatus(_ key: String) -> Int? {
            // 只认 401/403，和数字写法一致：字符串的成功码（如 "200"）会让 `??` 停在 code 上，
            // 漏看后面 status 里的 "401"。
            if let text = object?[key] as? String, let code = Int(text), code == 401 || code == 403 { return code }
            if let number = object?[key] as? NSNumber,
               number.doubleValue == 401 || number.doubleValue == 403 { return number.intValue }
            return nil
        }
        let envelopeCode = envelopeStatus("code") ?? envelopeStatus("status")
        let status = [response.statusCode, envelopeCode].compactMap { $0 }.first { $0 == 401 || $0 == 403 }
        guard let status else { return nil }
        let reason = (object?["detail"] as? String) ?? (object?["message"] as? String)
            ?? (object?["msg"] as? String) ?? (object?["error"] as? String) ?? ""
        if status == 403, envelopeCode == nil, reason.isEmpty {
            return SourceAccessFailure(kind: .siteRefused, statusCode: status,
                message: "站点拒绝了访问（HTTP 403），可能限制了当前网络或需要人机验证。")
        }
        let fallback = status == 401 ? "登录凭证已失效，请重新登录后重试当前章节。"
            : "当前账号没有读取此章节的权限，请检查书源账号的权限或额度。"
        let safeReason = reason.replacingOccurrences(of: #"(?i)(token|password|authorization|cookie)\s*[:=]\s*[^\s,;]+"#,
            with: "$1=[已隐藏]", options: .regularExpression)
            .components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return SourceAccessFailure(kind: status == 401 ? .authentication : .permission,
            statusCode: status, message: safeReason.isEmpty ? fallback : String(safeReason.prefix(280)))
    }

    static func from(_ error: Error?) -> SourceAccessFailure? {
        guard let readerError = error as? ReaderError,
              case .sourceAccessDenied(let failure) = readerError else {
            return nil
        }
        return failure
    }
}

extension Error {
    /// Source debuggers and rule replay show the rule callback; account and reader UI use localizedDescription.
    var sourceRuleDiagnosticMessage: String {
        guard let failure = SourceAccessFailure.from(self) else { return localizedDescription }
        if let message = failure.xbsConfigError { return message }
        if let display = failure.xbsRefusalFormat { return display.renderedText }
        if let refusal = failure.xbsHTTPRefusal {
            let status = "HTTP \(failure.statusCode)"
            return refusal.publicScheme.map { "\(status) (\($0.rawValue))" } ?? status
        }
        return localizedDescription
    }
}
