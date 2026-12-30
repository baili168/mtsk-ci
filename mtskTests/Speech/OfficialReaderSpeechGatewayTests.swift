import Foundation
import Testing
@testable import mtsk

@Suite("Official reader speech")
struct OfficialReaderSpeechGatewayTests {
    static func manifest(enabled: Bool = true, base: String = OfficialReaderSpeechConfig.defaultBaseURL) throws -> OfficialReaderSpeechConfig {
        let rolesModel = "mimo-v2.6-flash"
        let ttsModel = "mimo-v2.5-tts"
        let catalog = OfficialReaderSpeechCatalog(version: 1, displayName: "官方模型", officialServiceEnabled: enabled,
            models: .init(speakerRecognition: [rolesModel], speechSynthesis: ttsModel), defaultVoice: "茉莉",
            voices: [
                .init(id: "茉莉", language: "zh", gender: "female", castingHint: nil),
                .init(id: "苏打", language: "zh", gender: "male", castingHint: nil),
                .init(id: "白桦", language: "zh", gender: "male", castingHint: nil),
            ])
        return try OfficialReaderSpeechConfig(rolesEndpoint: base, ttsEndpoint: base, catalog: catalog,
                                              rolesModel: rolesModel, ttsModel: ttsModel)
    }

    @Test(arguments: ["http://example.org/v1", "https://user@other.example/v1", "https://example.org/v1?extra=1"])
    func rejectsInvalidBaseURL(base: String) {
        #expect(throws: OfficialReaderSpeechError.invalidConfiguration) { try Self.manifest(base: base) }
    }

    @Test func refusesDifferentCredentialRecipientAndClosedCatalog() async throws {
        let config = try Self.manifest(base: "https://other.example/v1")
        let gateway = OfficialReaderSpeechGateway(loadConfig: { config }, loadAccess: {
            OfficialReaderSpeechAccess(baseURL: OfficialReaderSpeechConfig.defaultBaseURL, apiKey: "fixture")
        }, send: { _ in throw URLError(.badURL) })
        await #expect(throws: OfficialReaderSpeechError.invalidConfiguration) { try await gateway.perform(.roles, config: config, data: Data()) }
        let closed = try Self.manifest(enabled: false)
        await #expect(throws: OfficialReaderSpeechError.unavailable) { try await gateway.perform(.tts, config: closed, data: Data()) }
        #expect(try closed.voiceID(for: "suda") == "苏打")
    }

    @Test func acceptsConfiguredHTTPSBaseAndFullEndpoint() throws {
        let endpoint = "https://provider.example:8443/v1/chat/completions"
        for base in ["https://provider.example:8443", "https://provider.example:8443/v1/", endpoint] {
            #expect(try Self.manifest(base: base).rolesEndpoint.absoluteString == endpoint)
        }
    }

    @Test(arguments: ["https://api.xiaomimimo.com/v1", "https://other.example/v1"])
    func websiteCatalogOnlyPermitsDirectMiMo(base: String) async throws {
        let config = try Self.manifest(base: base)
        struct Response: Encodable { let code = 0; let data: OfficialReaderSpeechConfig }
        let response = try JSONEncoder().encode(Response(data: config))
        let configurationURL = "https://speech.example/config"
        let client = OfficialReaderSpeechWebsite(configurationURL: configurationURL) { request in
            let url = try #require(request.url)
            #expect(url.absoluteString == configurationURL)
            #expect(request.value(forHTTPHeaderField: "api-key") == nil)
            #expect(request.httpBody == nil)
            return (response, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        if base == OfficialReaderSpeechConfig.defaultBaseURL {
            #expect(try await client.fetchCatalog() == config)
        } else {
            await #expect(throws: OfficialReaderSpeechError.invalidConfiguration) { try await client.fetchCatalog() }
        }
    }

    @Test(arguments: [nil, "", "http://speech.example/config", "https://name@speech.example/config"])
    func unconfiguredWebsiteDoesNotSendRequests(configurationURL: String?) async {
        let client = OfficialReaderSpeechWebsite(configurationURL: configurationURL) { _ in
            Issue.record("An invalid configuration must never start a request")
            throw URLError(.badURL)
        }
        await #expect(throws: OfficialReaderSpeechError.configurationUnavailable) { try await client.fetchCatalog() }
        await #expect(throws: OfficialReaderSpeechError.accessUnavailable) { try await client.fetchAccess() }
    }

    @Test(arguments: ["reader-speech.official-access.v1", "reader-speech.official-access.v2"])
    func cloudKitAccessCacheDoesNotAuthorizeWebsiteGateway(legacyAccount: String) async throws {
        let config = try Self.manifest()
        let credentialStore = GatewayMemoryCredentialStore()
        let oldAccess = OfficialReaderSpeechAccess(baseURL: OfficialReaderSpeechConfig.defaultBaseURL, apiKey: "legacy-fixture")
        let oldData = try JSONEncoder().encode(oldAccess)
        _ = credentialStore.save(oldData, for: legacyAccount, accessibility: .afterFirstUnlockThisDeviceOnly)
        let gateway = OfficialReaderSpeechGateway(loadConfig: { config }, loadAccess: {
            throw OfficialReaderSpeechError.accessUnavailable
        }, send: { _ in throw URLError(.badURL) }, credentialStore: credentialStore)
        await #expect(throws: OfficialReaderSpeechError.accessUnavailable) {
            try await gateway.perform(.tts, config: config, data: Data())
        }
    }

    @Test func bothModelsUseWebsiteAccessDirectlyAndOnlyCatalogVoicesAreAccepted() async throws {
        let config = try Self.manifest()
        let access = OfficialReaderSpeechAccess(baseURL: OfficialReaderSpeechConfig.defaultBaseURL, apiKey: "fixture")
        let gateway = OfficialReaderSpeechGateway(loadConfig: { config }, loadAccess: { access }, send: { request in
            let url = try #require(request.url)
            #expect(url.absoluteString == "https://api.xiaomimimo.com/v1/chat/completions")
            #expect(request.value(forHTTPHeaderField: "api-key") == "fixture")
            let json = try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            #expect(json["apiKey"] == nil)
            let message: [String: Any]
            if json["model"] as? String == OfficialReaderSpeechConfig.roleModel {
                let messages = try #require(json["messages"] as? [[String: String]])
                #expect(messages.last?["content"]?.contains("白桦") == true)
                message = ["content": #"{"assignments":[{"id":0,"candidates":[{"speaker":"范進","voice":"白桦","gender":"male","age":"adult","confidence":0.9},{"speaker":"周進","voice":"invented","gender":"male","age":"adult","confidence":0.5}]}]}"#]
            } else {
                #expect(json["model"] as? String == OfficialReaderSpeechConfig.synthesisModel)
                #expect((json["audio"] as? [String: Any])?["voice"] as? String == "茉莉")
                message = ["audio": ["data": Data([0x49,0x44,0x33,0]).base64EncodedString()]]
            }
            let data = try JSONSerialization.data(withJSONObject: ["choices": [["message": message]]])
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        var settings = SpeechRoleAISettings()
        settings.useOfficialGateway = true
        settings.consentFingerprint = settings.fingerprint
        let line = SpeechDialogue(id: 7, range: NSRange(location: 0, length: 1), text: "问")
        let result = try await SpeechRoleAIAnalyzer.suggest(text: "问", dialogues: [line], settings: settings, apiKey: "personal", gateway: gateway)
        #expect(result[7]?.first?.voice == "白桦")
        #expect(result[7]?.last?.voice == nil)
        let provider = OfficialCloudTTSProvider(profile: OfficialTTSConfig.profile, gateway: gateway)
        _ = try await provider.synthesize(TTSSynthesisRequest(text: "问"))
    }

    @Test func castingSurvivesMergeNewChaptersAndManualOverrides() throws {
        let config = try Self.manifest()
        let base = OfficialTTSConfig.profile
        var book = SpeechRoleConfiguration()
        var fan = SpeechRole(name: "范進", profileID: TTSProviderProfile.defaultSystem.id, voice: "offline",
                             automaticKey: "范進", traits: SpeechRoleTraits(gender: .male))
        let zhou = SpeechRole(name: "周進", automaticKey: "周進", traits: SpeechRoleTraits(gender: .male))
        let alias = SpeechRole(name: "范舉人")
        let manual = SpeechRole(name: "手动", profileID: TTSProviderProfile.defaultSystem.id, voice: "offline", manuallyConfigured: true)
        book.roles = [fan, zhou, alias, manual]
        book.assign(roleID: alias.id, sourceID: "", chapterID: "3", text: "甲乙", range: NSRange(location: 0, length: 1))
        book.assign(roleID: nil, sourceID: "", chapterID: "3", text: "甲乙", range: NSRange(location: 1, length: 1))
        let assigned = book.assignOfficialVoices(config, fallback: base)
        #expect(assigned)
        try book.mergeRole(alias.id, into: fan.id)
        fan = try #require(book.roles.first { $0.id == fan.id })
        #expect(fan.officialVoice != book.roles.first { $0.id == zhou.id }?.officialVoice)
        let accepted = book.confirmOfficialVoice("白桦", for: fan.id)
        #expect(accepted)
        let changed = book.confirmOfficialVoice("苏打", for: fan.id)
        #expect(!changed)
        let manualChange = book.confirmOfficialVoice("茉莉", for: manual.id)
        #expect(!manualChange)
        let saved = try JSONDecoder().decode(SpeechRoleConfiguration.self, from: JSONEncoder().encode(book))
        book = saved
        book.roles.append(SpeechRole(name: "新角色", automaticKey: "新角色"))
        book.assignOfficialVoices(config, fallback: base)
        #expect(book.profile(for: fan.id, profiles: [base], fallback: base)?.voice == "白桦")
        #expect(book.profile(for: manual.id, profiles: [base], fallback: base)?.kind == .system)
        #expect(book.annotations.map(\.roleID) == [fan.id, book.narrator.id])
    }

    @Test(arguments: ["苏打", "invented"])
    func flashChoosesOnlyCatalogVoicesForUnassignedCharacters(voice: String) async throws {
        let config = try Self.manifest()
        let fan = SpeechRole(name: "范進", automaticKey: "范進", aliases: ["范舉人"])
        let zhou = SpeechRole(name: "周進", automaticKey: "周進", officialVoice: "白桦", officialVoiceConfirmed: true)
        let gateway = OfficialReaderSpeechGateway(loadConfig: { config }, loadAccess: {
            OfficialReaderSpeechAccess(baseURL: OfficialReaderSpeechConfig.defaultBaseURL, apiKey: "fixture")
        }, send: { request in
            let payload = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            #expect(payload["model"] as? String == OfficialReaderSpeechConfig.roleModel)
            let messages = try #require(payload["messages"] as? [[String: String]])
            let user = try #require(messages.last?["content"])
            let content = try #require(try JSONSerialization.jsonObject(with: Data(user.utf8)) as? [String: Any])
            let roles = try #require(content["roles"] as? [[String: Any]])
            #expect(roles.compactMap { $0["name"] as? String } == ["范進"])
            #expect(roles.first?["aliases"] as? [String] == ["范舉人"])
            #expect(content["assigned"] as? [[String: String]] == [["name": "周進", "voice": "白桦"]])
            let reply = try JSONSerialization.data(withJSONObject: ["casting": [["id": 0, "voice": voice] as [String: Any]]])
            let response = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": String(decoding: reply, as: UTF8.self)]]]])
            return (response, HTTPURLResponse(url: config.rolesEndpoint, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        var settings = SpeechRoleAISettings()
        settings.useOfficialGateway = true
        settings.consentFingerprint = settings.fingerprint
        if voice == "苏打" {
            let cast = try await SpeechRoleAIAnalyzer.recommendVoices(text: "范舉人拜见周進。", roles: [fan, zhou], settings: settings, gateway: gateway)
            #expect(cast == [fan.id: voice])
        } else {
            await #expect(throws: SpeechRoleAIError.self) {
                try await SpeechRoleAIAnalyzer.recommendVoices(text: "范舉人拜见周進。", roles: [fan, zhou], settings: settings, gateway: gateway)
            }
        }
    }

    @Test func incompleteFlashBatchRetriesWithFreshIDsAndReturnsTheOriginalDialogueIDs() async throws {
        let config = try Self.manifest()
        let gateway = OfficialReaderSpeechGateway(loadConfig: { config }, loadAccess: {
            OfficialReaderSpeechAccess(baseURL: OfficialReaderSpeechConfig.defaultBaseURL, apiKey: "fixture")
        }, send: { request in
            let payload = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
            #expect((payload["response_format"] as? [String: String])?["type"] == "json_object")
            let messages = try #require(payload["messages"] as? [[String: String]])
            let user = try #require(messages.last?["content"])
            let content = try #require(try JSONSerialization.jsonObject(with: Data(user.utf8)) as? [String: Any])
            let batch = try #require(content["dialogues"] as? [[String: Any]])
            #expect(batch.compactMap { $0["id"] as? Int } == Array(batch.indices))
            let rows: [[String: Any]] = batch.count == 3 ? [] : batch.enumerated().map { index, line in
                ["id": index, "speaker": line["text"] as? String ?? "", "confidence": 1.0]
            }
            let inner = try JSONSerialization.data(withJSONObject: ["assignments": rows])
            let reply = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": String(decoding: inner, as: UTF8.self)]]]])
            return (reply, HTTPURLResponse(url: config.rolesEndpoint, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        var settings = SpeechRoleAISettings()
        settings.useOfficialGateway = true
        settings.consentFingerprint = settings.fingerprint
        let lines = zip([7, 18, 42], ["范進", "周進", "胡屠戶"]).map { id, name in
            SpeechDialogue(id: id, range: NSRange(location: id, length: 2), text: name)
        }
        let answers = try await SpeechRoleAIAnalyzer.suggest(text: "章正文", dialogues: lines, settings: settings, apiKey: "", gateway: gateway)
        for line in lines { #expect(answers[line.id]?.first?.speaker == line.text) }
        #expect(answers.count == lines.count)
    }

    @Test func persistsConfigAndAccessAcrossInstancesWithoutFetchingOnRestart() async throws {
        let suite = "official-gateway-persist-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentialStore = GatewayMemoryCredentialStore()
        let config = try Self.manifest()
        let counts = GatewayCallCounters()

        let firstGateway = OfficialReaderSpeechGateway(
            loadConfig: {
                await counts.incrementConfig()
                return config
            },
            loadAccess: {
                await counts.incrementAccess()
                return OfficialReaderSpeechAccess(baseURL: OfficialReaderSpeechConfig.defaultBaseURL, apiKey: "cached-key")
            },
            send: { request in
                #expect(request.value(forHTTPHeaderField: "api-key") == "cached-key")
                return (Data("ok-1".utf8), HTTPURLResponse(url: config.ttsEndpoint, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            },
            credentialStore: credentialStore,
            configDefaults: defaults
        )
        let firstConfig = try await firstGateway.configuration()
        let firstReply = try await firstGateway.perform(.tts, config: firstConfig, data: Data("a".utf8))
        #expect(firstReply == Data("ok-1".utf8))
        #expect(await counts.configLoads == 1)
        #expect(await counts.accessLoads == 1)

        // 模拟冷重启与切换账号后的新 Gateway：应直接复用本地持久化的 config 与 access，不再请求网站。
        let secondGateway = OfficialReaderSpeechGateway(
            loadConfig: {
                await counts.incrementConfig()
                throw OfficialReaderSpeechError.configurationUnavailable
            },
            loadAccess: {
                await counts.incrementAccess()
                throw OfficialReaderSpeechError.accessUnavailable
            },
            send: { request in
                #expect(request.value(forHTTPHeaderField: "api-key") == "cached-key")
                return (Data("ok-2".utf8), HTTPURLResponse(url: config.ttsEndpoint, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            },
            credentialStore: credentialStore,
            configDefaults: defaults
        )
        let secondConfig = try await secondGateway.configuration()
        let secondReply = try await secondGateway.perform(.tts, config: secondConfig, data: Data("b".utf8))
        #expect(secondReply == Data("ok-2".utf8))
        #expect(await counts.configLoads == 1)
        #expect(await counts.accessLoads == 1)
    }

    @Test(arguments: [401, 403])
    func refreshesOnAuthFailureOnceAndRetriesWithNewAccess(statusCode: Int) async throws {
        let suite = "official-gateway-refresh-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentialStore = GatewayMemoryCredentialStore()
        let config = try Self.manifest()
        let counts = GatewayCallCounters()

        let gateway = OfficialReaderSpeechGateway(
            loadConfig: {
                await counts.incrementConfig()
                return config
            },
            loadAccess: {
                let n = await counts.incrementAccess()
                return OfficialReaderSpeechAccess(
                    baseURL: OfficialReaderSpeechConfig.defaultBaseURL,
                    apiKey: n == 1 ? "stale-key" : "fresh-key"
                )
            },
            send: { request in
                await counts.incrementSend()
                let key = request.value(forHTTPHeaderField: "api-key")
                if key == "stale-key" {
                    return (Data(), HTTPURLResponse(url: config.ttsEndpoint, statusCode: statusCode, httpVersion: nil, headerFields: nil)!)
                }
                #expect(key == "fresh-key")
                return (Data("recovered".utf8), HTTPURLResponse(url: config.ttsEndpoint, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            },
            credentialStore: credentialStore,
            configDefaults: defaults
        )

        let body = try await gateway.perform(.tts, config: config, data: Data("hello".utf8))
        #expect(body == Data("recovered".utf8))
        #expect(await counts.accessLoads == 2)
        #expect(await counts.sendCalls == 2)

        // 刷新后的新 key 已落盘，新实例直接用 fresh-key。
        let restarted = OfficialReaderSpeechGateway(
            loadConfig: {
                await counts.incrementConfig()
                throw OfficialReaderSpeechError.configurationUnavailable
            },
            loadAccess: {
                await counts.incrementAccess()
                throw OfficialReaderSpeechError.accessUnavailable
            },
            send: { request in
                #expect(request.value(forHTTPHeaderField: "api-key") == "fresh-key")
                return (Data("after-restart".utf8), HTTPURLResponse(url: config.ttsEndpoint, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            },
            credentialStore: credentialStore,
            configDefaults: defaults
        )
        let afterRestart = try await restarted.perform(.tts, config: try await restarted.configuration(), data: Data("hi".utf8))
        #expect(afterRestart == Data("after-restart".utf8))
        #expect(await counts.accessLoads == 2)
    }

    @Test func concurrentAuthFailuresCoalesceIntoSingleWebsiteRefresh() async throws {
        let suite = "official-gateway-singleflight-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentialStore = GatewayMemoryCredentialStore()
        let config = try Self.manifest()
        // 预置旧 key 进 Keychain 与 UserDefaults，使 4 个并发请求同时读到 stale-key。
        let staleData = try JSONEncoder().encode(
            OfficialReaderSpeechAccess(baseURL: OfficialReaderSpeechConfig.defaultBaseURL, apiKey: "stale-key")
        )
        _ = credentialStore.save(staleData, for: SensitiveCredentialAccount.officialSpeechWebsiteAccess.rawValue, accessibility: .afterFirstUnlockThisDeviceOnly)
        defaults.set(try JSONEncoder().encode(config), forKey: OfficialReaderSpeechGateway.persistedConfigKey)

        let counts = GatewayCallCounters()
        let gateway = OfficialReaderSpeechGateway(
            loadConfig: {
                await counts.incrementConfig()
                return config
            },
            loadAccess: {
                await counts.incrementAccess()
                try await Task.sleep(nanoseconds: 40_000_000)
                return OfficialReaderSpeechAccess(baseURL: OfficialReaderSpeechConfig.defaultBaseURL, apiKey: "reissued-key")
            },
            send: { request in
                let key = request.value(forHTTPHeaderField: "api-key")
                if key == "stale-key" {
                    return (Data(), HTTPURLResponse(url: config.ttsEndpoint, statusCode: 401, httpVersion: nil, headerFields: nil)!)
                }
                #expect(key == "reissued-key")
                return (Data("ok".utf8), HTTPURLResponse(url: config.ttsEndpoint, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            },
            credentialStore: credentialStore,
            configDefaults: defaults
        )

        try await withThrowingTaskGroup(of: Data.self) { group in
            for i in 0..<4 {
                group.addTask {
                    try await gateway.perform(.tts, config: config, data: Data("req-\(i)".utf8))
                }
            }
            for try await reply in group {
                #expect(reply == Data("ok".utf8))
            }
        }
        #expect(await counts.accessLoads == 1)
    }

    @Test func sameKeyReturnedAfterUnauthorizedThrowsWithoutRetryingSend() async throws {
        let suite = "official-gateway-samekey-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let credentialStore = GatewayMemoryCredentialStore()
        let config = try Self.manifest()
        let counts = GatewayCallCounters()

        let gateway = OfficialReaderSpeechGateway(
            loadConfig: {
                await counts.incrementConfig()
                return config
            },
            loadAccess: {
                await counts.incrementAccess()
                return OfficialReaderSpeechAccess(baseURL: OfficialReaderSpeechConfig.defaultBaseURL, apiKey: "dead-key")
            },
            send: { _ in
                await counts.incrementSend()
                return (Data(), HTTPURLResponse(url: config.ttsEndpoint, statusCode: 401, httpVersion: nil, headerFields: nil)!)
            },
            credentialStore: credentialStore,
            configDefaults: defaults
        )

        await #expect(throws: OfficialReaderSpeechError.response(401)) {
            _ = try await gateway.perform(.tts, config: config, data: Data("x".utf8))
        }
        #expect(await counts.accessLoads == 2)
        #expect(await counts.sendCalls == 1)
    }
}

private final class GatewayMemoryCredentialStore: SecureCredentialStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    func data(for account: String) -> Data? {
        lock.withLock { storage[account] }
    }

    func save(_ data: Data, for account: String, accessibility: SecureCredentialAccessibility) -> Bool {
        lock.withLock { storage[account] = data }
        return true
    }

    func remove(account: String) -> Bool {
        lock.withLock { storage.removeValue(forKey: account) }
        return true
    }
}

private actor GatewayCallCounters {
    var configLoads = 0
    var accessLoads = 0
    var sendCalls = 0

    func incrementConfig() -> Int {
        configLoads += 1
        return configLoads
    }

    func incrementAccess() -> Int {
        accessLoads += 1
        return accessLoads
    }

    func incrementSend() -> Int {
        sendCalls += 1
        return sendCalls
    }
}
