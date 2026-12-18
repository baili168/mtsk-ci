//
//  VoicePackImportParser.swift
//  mtsk
//
//  Parses and sniffs online voice pack definitions:
//  - Legado httpTTS JSON (single object or array)
//  - mtsk-voicepack v1 JSON envelope
//  - http(s) subscription URLs (including #requestWithoutUA)
//  - legado:// / yuedu:// / mtsk:// import links
//

import CryptoKit
import Foundation

enum VoicePackImportFormat: String, Codable, Sendable {
    case legadoHTTPTTS
    case mtskVoicePack
    case offlineArchive

    var displayName: String {
        switch self {
        case .legadoHTTPTTS: return String(localized: "阅读 HTTP TTS")
        case .mtskVoicePack: return String(localized: "红笺语音包")
        case .offlineArchive: return String(localized: "离线模型包")
        }
    }
}

struct VoicePackImportCandidate: Identifiable, Equatable, Sendable {
    let id: String
    var profile: TTSProviderProfile
    let sourceFormat: VoicePackImportFormat
    let rawJSONPreview: String

    var displayName: String { profile.name }
    var lastUpdateTime: Int64 { profile.voicePackConfig?.lastUpdateTime ?? 0 }
    var externalID: String? { profile.voicePackConfig?.externalID }
}

enum VoicePackImportStatus: String, Equatable, Sendable {
    case new
    case update
    case existing

    var badgeTitle: String {
        switch self {
        case .new: return String(localized: "新增")
        case .update: return String(localized: "更新")
        case .existing: return String(localized: "已有")
        }
    }
}

struct VoicePackImportPreviewItem: Identifiable, Equatable, Sendable {
    var id: String { candidate.id }
    var candidate: VoicePackImportCandidate
    let status: VoicePackImportStatus
    let matchedLocalProfileID: UUID?

    var isSelectedByDefault: Bool {
        status == .new || status == .update
    }
}

enum VoicePackImportError: LocalizedError, Equatable {
    case emptyInput
    case invalidJSON
    case unsupportedFormat
    case missingImportSourceURL
    case downloadFailed(String)
    case payloadTooLarge

    var errorDescription: String? {
        switch self {
        case .emptyInput:
            return String(localized: "导入内容为空。")
        case .invalidJSON:
            return String(localized: "语音包 JSON 格式无效。")
        case .unsupportedFormat:
            return String(localized: "未识别为有效的朗读语音包格式。")
        case .missingImportSourceURL:
            return String(localized: "导入链接缺少规则地址参数（src）。")
        case .downloadFailed(let detail):
            return String(localized: "语音包下载失败：\(detail)")
        case .payloadTooLarge:
            return String(localized: "语音包配置文件体积超过限制（最大 10 MB）。")
        }
    }
}

enum VoicePackImportParser {
    static let maxJSONPayloadBytes = 10 * 1024 * 1024

    // MARK: - Sniffing

    static func looksLikeVoicePackJSON(at url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSize = attrs[.size] as? NSNumber,
              fileSize.intValue > 0,
              fileSize.intValue <= maxJSONPayloadBytes,
              let data = try? Data(contentsOf: url) else {
            return false
        }
        return looksLikeVoicePackJSON(data)
    }

    static func looksLikeVoicePackJSON(_ data: Data) -> Bool {
        guard data.count <= maxJSONPayloadBytes,
              let json = try? JSONSerialization.jsonObject(with: normalizedJSONData(data)) else {
            return false
        }

        if let dict = json as? [String: Any] {
            if let format = dict["format"] as? String,
               format.caseInsensitiveCompare(MTSKVoicePackEnvelope.formatIdentifier) == .orderedSame,
               dict["profiles"] is [[String: Any]] {
                return true
            }
            return looksLikeLegadoHTTPTTSDictionary(dict)
        }

        if let array = json as? [[String: Any]], let first = array.first {
            return looksLikeLegadoHTTPTTSDictionary(first)
        }

        return false
    }

    private static func looksLikeLegadoHTTPTTSDictionary(_ dict: [String: Any]) -> Bool {
        // Align with Android Legado `BaseAssociationViewModel.importJson` disambiguation:
        // exclude bookSource / replaceRule / theme / txtTocRule / appTheme.
        let excludedKeys = [
            "bookSourceUrl", "sourceUrl", "pattern", "themeName",
            "showRule", "rule", "ruleSearch", "ruleToc", "ruleContent",
            "colors", "schemaVersion"
        ]
        for key in excludedKeys where dict[key] != nil {
            return false
        }
        guard let name = nonEmptyString(dict["name"]),
              let url = nonEmptyString(dict["url"]) else {
            return false
        }
        _ = name
        _ = url
        return true
    }

    // MARK: - Link Extraction

    static func extractRemoteSourceURL(from rawText: String) -> String? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           ["legado", "yuedu", "mtsk"].contains(scheme) {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let items = components?.queryItems ?? []
            for key in ["src", "url"] {
                if let value = items.first(where: { $0.name.lowercased() == key })?.value?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !value.isEmpty {
                    return value
                }
            }
            return nil
        }

        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           ["http", "https"].contains(scheme),
           url.host?.isEmpty == false {
            return trimmed
        }

        return nil
    }

    static func isSupportedVoicePackDeepLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              ["legado", "yuedu", "mtsk"].contains(scheme) else {
            return false
        }
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased()
        if host == "import" && path.contains("httptts") {
            return true
        }
        if host == "import" {
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let typeParam = components?.queryItems?.first(where: { $0.name.lowercased() == "type" })?.value?.lowercased()
            return typeParam == "httptts" || typeParam == "voicepack"
        }
        return path == "/httptts" || host == "httptts"
    }

    // MARK: - Parsing

    static func parse(text: String) throws -> [VoicePackImportCandidate] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw VoicePackImportError.emptyInput
        }
        guard let data = trimmed.data(using: .utf8) else {
            throw VoicePackImportError.invalidJSON
        }
        return try parse(data: data)
    }

    static func parse(data: Data) throws -> [VoicePackImportCandidate] {
        guard !data.isEmpty else {
            throw VoicePackImportError.emptyInput
        }
        guard data.count <= maxJSONPayloadBytes else {
            throw VoicePackImportError.payloadTooLarge
        }

        let normalized = normalizedJSONData(data)
        guard let json = try? JSONSerialization.jsonObject(with: normalized) else {
            throw VoicePackImportError.invalidJSON
        }

        if let dict = json as? [String: Any] {
            if let format = dict["format"] as? String,
               format.caseInsensitiveCompare(MTSKVoicePackEnvelope.formatIdentifier) == .orderedSame {
                return try parseMTSKEnvelope(from: normalized)
            }
            if looksLikeLegadoHTTPTTSDictionary(dict) {
                let candidate = try parseLegadoDictionary(dict, index: 0)
                return [candidate]
            }
            throw VoicePackImportError.unsupportedFormat
        }

        if let array = json as? [[String: Any]] {
            guard !array.isEmpty else {
                throw VoicePackImportError.unsupportedFormat
            }
            var candidates: [VoicePackImportCandidate] = []
            for (index, item) in array.enumerated() {
                guard looksLikeLegadoHTTPTTSDictionary(item) else {
                    throw VoicePackImportError.unsupportedFormat
                }
                candidates.append(try parseLegadoDictionary(item, index: index))
            }
            return candidates
        }

        throw VoicePackImportError.unsupportedFormat
    }

    static func resolveAndParse(
        input: String,
        urlSession: URLSession = .shared
    ) async throws -> [VoicePackImportCandidate] {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw VoicePackImportError.emptyInput
        }

        if let parsedURL = URL(string: trimmed),
           let scheme = parsedURL.scheme?.lowercased(),
           ["legado", "yuedu", "mtsk"].contains(scheme) {
            guard let remoteURL = extractRemoteSourceURL(from: trimmed) else {
                throw VoicePackImportError.missingImportSourceURL
            }
            return try await resolveAndParse(input: remoteURL, urlSession: urlSession)
        }

        if let parsedURL = URL(string: trimmed),
           let scheme = parsedURL.scheme?.lowercased(),
           ["http", "https"].contains(scheme),
           parsedURL.host?.isEmpty == false {
            let data = try await fetchRemoteData(from: trimmed, urlSession: urlSession)
            return try parse(data: data)
        }

        if let parsedURL = URL(string: trimmed), parsedURL.isFileURL {
            throw VoicePackImportError.unsupportedFormat
        }

        return try parse(text: trimmed)
    }

    static func fetchRemoteData(from rawURL: String, urlSession: URLSession = .shared) async throws -> Data {
        let requestWithoutUA = rawURL.hasSuffix("#requestWithoutUA")
        let cleanURLString = requestWithoutUA
            ? String(rawURL.dropLast("#requestWithoutUA".count))
            : rawURL

        guard let url = URL(string: cleanURLString),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host?.isEmpty == false else {
            throw VoicePackImportError.downloadFailed("无效的 URL 地址")
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        if requestWithoutUA {
            request.setValue("null", forHTTPHeaderField: "User-Agent")
        }

        let (data, response) = try await urlSession.data(for: request)
        if let httpResponse = response as? HTTPURLResponse,
           !(200...299).contains(httpResponse.statusCode) {
            throw VoicePackImportError.downloadFailed("HTTP \(httpResponse.statusCode)")
        }
        guard data.count <= maxJSONPayloadBytes else {
            throw VoicePackImportError.payloadTooLarge
        }
        return data
    }

    // MARK: - Preview / Diff

    static func makePreview(
        candidates: [VoicePackImportCandidate],
        existingProfiles: [TTSProviderProfile]
    ) -> [VoicePackImportPreviewItem] {
        let importedExisting = existingProfiles.filter(\.isImportedVoicePack)

        return candidates.map { candidate in
            let matched = matchLocalProfile(for: candidate.profile, in: importedExisting)
            let status: VoicePackImportStatus
            if let matched {
                let existingUpdateTime = matched.voicePackConfig?.lastUpdateTime ?? 0
                let incomingUpdateTime = candidate.lastUpdateTime
                if incomingUpdateTime > existingUpdateTime {
                    status = .update
                } else if incomingUpdateTime == existingUpdateTime,
                          matched.voicePackConfig?.contentFingerprint != candidate.profile.voicePackConfig?.contentFingerprint {
                    status = .update
                } else {
                    status = .existing
                }
            } else {
                status = .new
            }
            return VoicePackImportPreviewItem(
                candidate: candidate,
                status: status,
                matchedLocalProfileID: matched?.id
            )
        }
    }

    private static func matchLocalProfile(
        for incoming: TTSProviderProfile,
        in existing: [TTSProviderProfile]
    ) -> TTSProviderProfile? {
        if let extID = incoming.voicePackConfig?.externalID, !extID.isEmpty,
           let origin = incoming.voicePackConfig?.origin {
            if let hit = existing.first(where: {
                $0.voicePackConfig?.origin == origin && $0.voicePackConfig?.externalID == extID
            }) {
                return hit
            }
        }
        if let hit = existing.first(where: { $0.id == incoming.id }) {
            return hit
        }
        return nil
    }

    // MARK: - Private Decoders

    private static func parseMTSKEnvelope(from data: Data) throws -> [VoicePackImportCandidate] {
        let decoder = JSONDecoder()
        guard let envelope = try? decoder.decode(MTSKVoicePackEnvelope.self, from: data),
              !envelope.profiles.isEmpty else {
            throw VoicePackImportError.unsupportedFormat
        }

        return try envelope.profiles.enumerated().map { index, entry in
            let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                throw VoicePackImportError.unsupportedFormat
            }
            if entry.kind == .localModel {
                throw VoicePackImportError.unsupportedFormat
            }

            let origin: TTSVoicePackConfig.OriginKind = entry.httpRule != nil ? .legadoHTTPTTS : .customProfile
            let resolvedEndpoint: String
            if let rule = entry.httpRule, !rule.url.isEmpty {
                let extracted = rule.extractConsentEndpoint()
                resolvedEndpoint = extracted.isEmpty ? entry.endpoint : extracted
            } else {
                resolvedEndpoint = entry.endpoint
            }

            let extID = entry.externalID?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmptyOrNil
                ?? stableHashID(from: "\(entry.kind.rawValue)|\(name)|\(resolvedEndpoint)|\(entry.model)|\(entry.voice)")

            let config = TTSVoicePackConfig(
                origin: origin,
                externalID: extID,
                packageName: envelope.packageName,
                lastUpdateTime: entry.lastUpdateTime ?? envelope.exportedAt ?? 0,
                httpRule: entry.httpRule,
                availableVoices: entry.availableVoices ?? [],
                offlinePack: nil
            )

            let profile = TTSProviderProfile(
                name: name,
                kind: entry.kind,
                endpoint: resolvedEndpoint,
                model: entry.model,
                voice: entry.voice,
                synthesisOptions: entry.synthesisOptions ?? TTSSynthesisOptions(),
                isEnabled: true,
                voicePackConfig: config
            )

            let rawPreview = prettyJSONString(for: entry) ?? "{}"
            return VoicePackImportCandidate(
                id: "mtsk-\(extID)-\(index)",
                profile: profile,
                sourceFormat: .mtskVoicePack,
                rawJSONPreview: rawPreview
            )
        }
    }

    private static func parseLegadoDictionary(_ dict: [String: Any], index: Int) throws -> VoicePackImportCandidate {
        guard let name = nonEmptyString(dict["name"]),
              let rawURL = nonEmptyString(dict["url"]) else {
            throw VoicePackImportError.unsupportedFormat
        }

        let parsedID = parseInt64(dict["id"]) ?? deterministicInt64(from: "\(name)|\(rawURL)")
        let contentType = nonEmptyString(dict["contentType"])
        let concurrentRate = parseStringifiedScalar(dict["concurrentRate"]) ?? "0"
        let header = parseStringifiedJSON(dict["header"])
        let jsLib = nonEmptyString(dict["jsLib"])
        let enabledCookieJar = parseBool(dict["enabledCookieJar"]) ?? false
        let loginUrl = nonEmptyString(dict["loginUrl"])
        let loginUi = parseStringifiedJSON(dict["loginUi"])
        let loginCheckJs = nonEmptyString(dict["loginCheckJs"])
        let lastUpdateTime = parseInt64(dict["lastUpdateTime"]) ?? 0

        let rule = LegadoHTTPTTSRule(
            id: parsedID,
            name: name,
            url: rawURL,
            contentType: contentType,
            concurrentRate: concurrentRate,
            header: header,
            jsLib: jsLib,
            enabledCookieJar: enabledCookieJar,
            loginUrl: loginUrl,
            loginUi: loginUi,
            loginCheckJs: loginCheckJs,
            lastUpdateTime: lastUpdateTime
        )

        let audioFormat = inferredAudioFormat(from: contentType)
        let config = TTSVoicePackConfig(
            origin: .legadoHTTPTTS,
            externalID: String(parsedID),
            packageName: nil,
            lastUpdateTime: lastUpdateTime,
            httpRule: rule,
            availableVoices: [],
            offlinePack: nil
        )

        let profile = TTSProviderProfile(
            name: name,
            kind: .httpTTS,
            endpoint: rule.extractConsentEndpoint(),
            model: "http-tts",
            voice: "",
            synthesisOptions: TTSSynthesisOptions(speed: 1.0, format: audioFormat),
            isEnabled: true,
            voicePackConfig: config
        )

        let rawPreview = prettyJSONString(for: dict) ?? "{}"
        return VoicePackImportCandidate(
            id: "legado-\(parsedID)-\(index)",
            profile: profile,
            sourceFormat: .legadoHTTPTTS,
            rawJSONPreview: rawPreview
        )
    }

    // MARK: - Helpers

    private static func normalizedJSONData(_ data: Data) -> Data {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return data.dropFirst(3)
        }
        return data
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let str = value as? String else { return nil }
        let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func parseInt64(_ value: Any?) -> Int64? {
        if let intVal = value as? Int64 { return intVal }
        if let intVal = value as? Int { return Int64(intVal) }
        if let doubleVal = value as? Double { return Int64(doubleVal) }
        if let strVal = value as? String {
            return Int64(strVal.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private static func parseBool(_ value: Any?) -> Bool? {
        if let boolVal = value as? Bool { return boolVal }
        if let intVal = value as? Int { return intVal != 0 }
        if let strVal = value as? String {
            switch strVal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "1", "yes": return true
            case "false", "0", "no": return false
            default: return nil
            }
        }
        return nil
    }

    private static func parseStringifiedScalar(_ value: Any?) -> String? {
        if let str = nonEmptyString(value) { return str }
        if let intVal = value as? Int { return String(intVal) }
        if let int64Val = value as? Int64 { return String(int64Val) }
        if let doubleVal = value as? Double { return String(doubleVal) }
        return nil
    }

    private static func parseStringifiedJSON(_ value: Any?) -> String? {
        if let str = nonEmptyString(value) { return str }
        if let array = value as? [Any],
           let data = try? JSONSerialization.data(withJSONObject: array, options: [.sortedKeys]),
           let encoded = String(data: data, encoding: .utf8) {
            return encoded
        }
        if let dict = value as? [String: Any],
           let data = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys]),
           let encoded = String(data: data, encoding: .utf8) {
            return encoded
        }
        return nil
    }

    private static func inferredAudioFormat(from contentType: String?) -> TTSAudioFormat {
        guard let ct = contentType?.lowercased() else { return .mp3 }
        if ct.contains("wav") { return .wav }
        if ct.contains("aac") || ct.contains("mp4") || ct.contains("m4a") { return .aac }
        if ct.contains("flac") { return .flac }
        if ct.contains("opus") { return .opus }
        if ct.contains("pcm") { return .pcm }
        return .mp3
    }

    private static func deterministicInt64(from seed: String) -> Int64 {
        let digest = SHA256.hash(data: Data(seed.utf8))
        var value: UInt64 = 0
        for byte in digest.prefix(8) {
            value = (value << 8) | UInt64(byte)
        }
        let positive = Int64(bitPattern: value & 0x7FFF_FFFF_FFFF_FFFF)
        return positive == 0 ? 1 : positive
    }

    private static func stableHashID(from seed: String) -> String {
        let digest = SHA256.hash(data: Data(seed.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func prettyJSONString(for dictionary: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(dictionary),
              let data = try? JSONSerialization.data(withJSONObject: dictionary, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private static func prettyJSONString<T: Encodable>(for encodable: T) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(encodable) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

private extension String {
    var nonEmptyOrNil: String? {
        isEmpty ? nil : self
    }
}
