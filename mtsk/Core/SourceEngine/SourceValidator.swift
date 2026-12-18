//
//  SourceValidator.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

struct SourceValidator {
    private let environment: AppEnvironment

    init(environment: AppEnvironment) {
        self.environment = environment
    }

    func validate(alias: String, source: BookSource) -> SourceValidationReport {
        var errors: [String] = []
        var warnings: [String] = []

        let normalizedSourceType = source.sourceType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["text", "comic", "audio", "video", "file"].contains(normalizedSourceType) == false {
            warnings.append("sourceType=\(source.sourceType) 未识别，已按 text 兼容导入")
        }
        if source.enable != 0 && source.enable != 1 {
            errors.append("enable 必须是 0 或 1")
        }
        let parsedWeight = Int(source.weight)
        if parsedWeight == nil {
            errors.append("weight 必须是整数字符串")
        }
        let isNativeXiangseSource = source.legadoSource == nil
        let isLegadoSource = !isNativeXiangseSource
        if isNativeXiangseSource, let parsedWeight, !(1...9999).contains(parsedWeight) {
            errors.append("weight 必须在 1...9999，0 会被新版香色兼容端视为不可用")
        }
        if !isAllowedURL(source.sourceUrl) {
            if isLegadoSource {
                warnings.append("Legado bookSourceUrl 是书源身份键，不是网络请求地址：\(source.sourceUrl)")
            } else if isPlainHTTP(source.sourceUrl) {
                warnings.append(Self.plainHTTPWarning("sourceUrl", source.sourceUrl))
            } else {
                errors.append("sourceUrl 协议不被当前构建支持：\(source.sourceUrl)")
            }
        }
        if source.bookWorld?.keys.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "categories" }) == true {
            errors.append("bookWorld.categories 不符合导入兼容约束")
        }

        let legadoSourceKey = source.legadoSource?.bookSourceUrl
        validate(action: source.searchBook, expectedID: "searchBook", isNativeXiangseSource: isNativeXiangseSource, legadoSourceKey: legadoSourceKey, errors: &errors, warnings: &warnings)
        validate(action: source.bookDetail, expectedID: "bookDetail", isNativeXiangseSource: isNativeXiangseSource, legadoSourceKey: legadoSourceKey, errors: &errors, warnings: &warnings)
        validate(action: source.chapterList, expectedID: "chapterList", isNativeXiangseSource: isNativeXiangseSource, legadoSourceKey: legadoSourceKey, errors: &errors, warnings: &warnings)
        validate(action: source.chapterContent, expectedID: "chapterContent", isNativeXiangseSource: isNativeXiangseSource, legadoSourceKey: legadoSourceKey, errors: &errors, warnings: &warnings)

        return SourceValidationReport(
            sourceAlias: alias,
            passed: errors.isEmpty,
            errors: errors,
            warnings: warnings
        )
    }

    private func validate(
        action: SourceAction,
        expectedID: String,
        isNativeXiangseSource: Bool,
        legadoSourceKey: String?,
        errors: inout [String],
        warnings: inout [String]
    ) {
        if action.actionID != expectedID {
            errors.append("\(expectedID).actionID 必须是 \(expectedID)")
        }
        let requiresRequestInfo = expectedID == "searchBook"
        let requestInfo = action.requestInfo.trimmingCharacters(in: .whitespacesAndNewlines)
        if requiresRequestInfo && requestInfo.isEmpty {
            warnings.append("\(expectedID).requestInfo 为空，当前源可能仅支持发现/目录模式")
        } else if !requiresRequestInfo && requestInfo.isEmpty {
            warnings.append("\(expectedID).requestInfo 为空，运行时将回退到上一步 URL")
        }
        if isNativeXiangseSource {
            validateNativeXiangseRequestInfo(requestInfo, expectedID: expectedID, errors: &errors)
        }
        let formatType = action.responseFormatType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if formatType.isEmpty {
            warnings.append("\(expectedID).responseFormatType 为空，将按普通字符串处理")
        } else {
            let allowed = Set(["json", "html", "xml", "data", "2", "base64str", "text", "filepath"])
            if !allowed.contains(formatType) {
                warnings.append("\(expectedID).responseFormatType=\(action.responseFormatType) 非常见值，请确认 2.56.1 兼容性")
            }
        }
        if let host = action.host, !host.isEmpty, !isAllowedURL(host) {
            let isLegadoIdentityHost = !isNativeXiangseSource
                && host.trimmingCharacters(in: .whitespacesAndNewlines) == legadoSourceKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            if isLegadoIdentityHost {
                warnings.append("\(expectedID).host 是 Legado 书源身份键，实际请求地址将在运行时解析")
            } else if isPlainHTTP(host) {
                warnings.append(Self.plainHTTPWarning("\(expectedID).host", host))
            } else {
                errors.append("\(expectedID).host 协议不被当前构建支持：\(host)")
            }
        }
        validateFieldMappings(action.fieldMappings, expectedID: expectedID, warnings: &warnings)
        validateActionCompleteness(action, expectedID: expectedID, warnings: &warnings)
    }

    private func validateNativeXiangseRequestInfo(_ requestInfo: String, expectedID: String, errors: inout [String]) {
        guard !requestInfo.isEmpty else { return }
        let lowered = requestInfo.lowercased()
        if lowered.contains("java.getparams()") {
            errors.append("\(expectedID).requestInfo 包含 java.getParams()，香色运行时应使用 config/params/result")
        }
        if containsLegacyRequestOption("method", in: lowered) {
            errors.append("\(expectedID).requestInfo 包含 method:，香色传输配置请使用 POST")
        }
        if containsLegacyRequestOption("data", in: lowered) {
            errors.append("\(expectedID).requestInfo 包含 data:，香色传输配置请使用 httpParams")
        }
        if containsLegacyRequestOption("headers", in: lowered) {
            errors.append("\(expectedID).requestInfo 包含 headers:，香色传输配置请使用 httpHeaders")
        }
    }

    private func containsLegacyRequestOption(_ key: String, in text: String) -> Bool {
        text.contains("\(key):") || text.contains("\"\(key)\":") || text.contains("'\(key)':")
    }

    private func validateFieldMappings(_ mappings: [String: String], expectedID: String, warnings: inout [String]) {
        for (field, rawValue) in mappings {
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("./") || value.hasPrefix(".//") {
                warnings.append("\(expectedID).\(field) 建议使用 // 而不是相对 XPath，以提高香色运行时兼容性")
            }
        }
    }

    private func validateActionCompleteness(_ action: SourceAction, expectedID: String, warnings: inout [String]) {
        switch expectedID {
        case "searchBook":
            warnIfEmpty(action.list, "searchBook.list", &warnings)
            if isBlank(action.bookName) && isBlank(action.title) {
                warnings.append("searchBook 缺少 bookName/title 字段，搜索结果可能无法显示书名")
            }
            if isBlank(action.detailUrl) && isBlank(action.url) {
                warnings.append("searchBook 缺少 detailUrl/url 字段，搜索结果可能无法进入详情")
            }
        case "bookDetail":
            if [action.bookName, action.title, action.author, action.desc, action.cat, action.status, action.chapterListUrl].allSatisfy(isBlank) {
                warnings.append("bookDetail 缺少常用详情字段，请确认是否完全依赖 JSParser")
            }
        case "chapterList":
            warnIfEmpty(action.list, "chapterList.list", &warnings)
            warnIfEmpty(action.title, "chapterList.title", &warnings)
            warnIfEmpty(action.url, "chapterList.url", &warnings)
        case "chapterContent":
            warnIfEmpty(action.content, "chapterContent.content", &warnings)
        default:
            break
        }
    }

    private func warnIfEmpty(_ value: String?, _ field: String, _ warnings: inout [String]) {
        if isBlank(value) {
            warnings.append("\(field) 为空，请确认规则是否完整")
        }
    }

    private func isBlank(_ value: String?) -> Bool {
        value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
    }

    /// 正式版也收明文 http 的香色源（2026-10-28）：请求本来就放行（Legado 源一直如此），
    /// 只是 `SourceCookiePolicy` 不在 http 上带登录 Cookie。原来在导入时整源拒收，
    /// 用户真机导入一个包被跳过 319 个，比收下的还多；Android 阅读和香色都照常收。
    private func isPlainHTTP(_ string: String) -> Bool {
        URL(string: string.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.lowercased() == "http"
    }

    static func plainHTTPWarning(_ field: String, _ url: String) -> String {
        "\(field) 使用明文 http，可以搜索和阅读，但不会携带登录 Cookie：\(url)"
    }

    private func isAllowedURL(_ string: String) -> Bool {
        let candidate = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let scheme = URL(string: candidate)?.scheme?.lowercased() else {
            return false
        }
        if scheme == "https" {
            return true
        }
        if scheme == "http" {
            return environment.allowsInsecureHTTP
        }
        return false
    }
}
