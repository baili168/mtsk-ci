//
//  HTTPTTSProvider.swift
//  mtsk
//
//  Executes Legado-compatible HttpTTS rules: URL/method/body/header templates, JS bindings
//  (speakText, speakSpeed), loginUrl & loginCheckJs token refresh, concurrentRate throttling,
//  and strict audio payload verification.
//

import Foundation

final class HTTPTTSProvider: TTSProvider, @unchecked Sendable {
    let id: String
    let displayName: String
    let kind: TTSProviderKind = .httpTTS

    var capabilities: TTSProviderCapabilities {
        TTSProviderCapabilities(
            supportsStreaming: false,
            supportsVoiceList: !(profile.voicePackConfig?.availableVoices.isEmpty ?? true),
            supportsVoiceClone: false,
            supportsSSML: false,
            supportsEmotion: false,
            supportsPitch: false,
            supportsTimestamps: false,
            maxInputLength: 1000
        )
    }

    private let profile: TTSProviderProfile
    private let secureStore: any SecureCredentialStoring
    private let urlSession: URLSession
    private let cookieManager: CookieManager
    private let rateLimiter: HTTPSourceConcurrentRateLimiter
    private let environment: AppEnvironment
    private let urlNormalizer = URLNormalizer()
    private let htmlXPathParser = HTMLXPathParser()
    private let jsonPathParser = JSONPathParser()
    private let jsRuntimeLock = NSLock()
    private var cachedJSRuntime: JSRuntime?
    private let syncWorkQueue = DispatchQueue(
        label: "com.mantou.mtsk.http-tts.sync-js",
        qos: .userInitiated,
        attributes: .concurrent
    )

    /// Cancellation can remove work that is still queued, but cannot preempt
    /// synchronous JavaScript once it has entered JavaScriptCore. The caller
    /// still resumes promptly on cancellation; late results are discarded.
    final class QueuedWorkCompletion<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Error>?
        private var cancelled = false
        private var finished = false

        func install(_ continuation: CheckedContinuation<Value, Error>) {
            lock.lock()
            if cancelled {
                finished = true
                lock.unlock()
                continuation.resume(throwing: CancellationError())
                return
            }
            self.continuation = continuation
            lock.unlock()
        }

        func begin() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            guard !cancelled, !finished else { return false }
            return true
        }

        func cancel() {
            lock.lock()
            cancelled = true
            guard !finished else { lock.unlock(); return }
            finished = true
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(throwing: CancellationError())
        }

        func finish(_ result: Result<Value, Error>) {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(with: result)
        }

        static func run(on queue: DispatchQueue, onEnqueued: () -> Void = {},
                        work: @escaping () throws -> Value) async throws -> Value {
            try Task.checkCancellation()
            let completion = Self()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    completion.install(continuation)
                    queue.async {
                        guard completion.begin() else { return }
                        do {
                            completion.finish(.success(try work()))
                        } catch {
                            completion.finish(.failure(error))
                        }
                    }
                    onEnqueued()
                }
            } onCancel: {
                completion.cancel()
            }
        }
    }

    private final class RetryCapture: @unchecked Sendable {
        var response: HTTPURLResponse?
        var data: Data?
    }

    init(
        profile: TTSProviderProfile,
        secureStore: any SecureCredentialStoring = KeychainCredentialStore.shared,
        urlSession: URLSession? = nil,
        cookieManager: CookieManager = .shared,
        rateLimiter: HTTPSourceConcurrentRateLimiter = HTTPSourceConcurrentRateLimiterStore.shared,
        environment: AppEnvironment = .current
    ) {
        self.profile = profile
        self.id = profile.id.uuidString
        self.displayName = profile.name
        self.secureStore = secureStore
        self.cookieManager = cookieManager
        self.rateLimiter = rateLimiter
        self.environment = environment

        if let urlSession {
            self.urlSession = urlSession
        } else {
            let configuration = URLSessionConfiguration.default
            configuration.timeoutIntervalForRequest = 30
            configuration.timeoutIntervalForResource = 60
            self.urlSession = URLSession(configuration: configuration)
        }
    }

    func voices() async throws -> [TTSVoice] {
        let available = profile.voicePackConfig?.availableVoices ?? []
        if !available.isEmpty {
            return available.map {
                TTSVoice(
                    id: $0.id,
                    name: $0.name,
                    language: $0.language,
                    gender: $0.gender,
                    description: nil
                )
            }
        }
        let defaultID = profile.voice.isEmpty ? "default" : profile.voice
        return [TTSVoice(id: defaultID, name: profile.name, language: "zh-CN")]
    }

    func testConnection() async throws {
        let testVoice = profile.voice.isEmpty ? nil : profile.voice
        _ = try await synthesize(
            TTSSynthesisRequest(
                text: "你好，语音测试。",
                voice: testVoice,
                speed: profile.synthesisOptions.speed,
                format: profile.synthesisOptions.format,
                sampleRate: profile.synthesisOptions.sampleRate,
                profileID: profile.id
            )
        )
    }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> TTSSynthesisOutput {
        guard let rule = profile.voicePackConfig?.httpRule else {
            throw TTSServiceError.unconfigured("该语音包缺少 HTTP TTS 规则配置")
        }
        guard !rule.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw TTSServiceError.invalidURL("")
        }

        let source = makeLegadoSource(from: rule)
        seedCookieManagerCredentialsIfNeeded(sourceKey: source.bookSourceUrl)

        let params = makeRuntimeParams(
            source: source,
            rule: rule,
            speakText: request.text,
            speed: request.speed,
            voice: request.voice ?? profile.voice
        )

        let (descriptor, urlRequest) = try await runOffCooperativePool {
            let descriptor = try self.buildRequestDescriptor(rule: rule, source: source, params: params)
            let urlRequest = try self.makeURLRequest(from: descriptor, overrideHeaders: [:])
            return (descriptor, urlRequest)
        }
        try Task.checkCancellation()

        let initialResult: (response: HTTPURLResponse, data: Data)
        do {
            let rateLease = try await rateLimiter.acquire(
                key: descriptor.sourceConcurrencyKey,
                rate: descriptor.concurrentRate
            )
            defer {
                if let rateLease {
                    rateLimiter.release(rateLease)
                }
            }
            initialResult = try await performAsyncHTTP(urlRequest)
        }
        persistCookiesIfNeeded(
            from: initialResult.response,
            descriptor: descriptor,
            rule: rule
        )

        var finalResponse = initialResult.response
        var finalData = initialResult.data

        if let checkScript = rule.loginCheckJs?.trimmingCharacters(in: .whitespacesAndNewlines),
           !checkScript.isEmpty {
            let retryCapture = RetryCapture()
            try await runOffCooperativePool {
                try self.evaluateLoginCheckScript(
                    checkScript,
                    initialResponse: initialResult.response,
                    initialData: initialResult.data,
                    descriptor: descriptor,
                    rule: rule,
                    source: source,
                    params: params,
                    retryCapture: retryCapture
                )
                self.syncCookieManagerCredentialsBackToProfileStore(sourceKey: source.bookSourceUrl)
            }
            try Task.checkCancellation()

            if let retryResponse = retryCapture.response, let retryData = retryCapture.data {
                finalResponse = retryResponse
                finalData = retryData
            }
        }

        let statusCode = finalResponse.statusCode
        if statusCode == 401 || statusCode == 403 {
            let bodySnippet = String(data: finalData.prefix(256), encoding: .utf8) ?? ""
            throw TTSServiceError.unauthorized(bodySnippet.isEmpty ? "HTTP \(statusCode)" : bodySnippet)
        }
        if statusCode == 429 {
            let bodySnippet = String(data: finalData.prefix(256), encoding: .utf8) ?? ""
            throw TTSServiceError.rateLimited(bodySnippet.isEmpty ? "HTTP 429" : bodySnippet)
        }
        guard (200..<300).contains(statusCode) else {
            let bodySnippet = String(data: finalData.prefix(256), encoding: .utf8) ?? "HTTP \(statusCode)"
            throw TTSServiceError.serverError(statusCode: statusCode, message: bodySnippet)
        }

        let responseContentType = headerValue("Content-Type", in: finalResponse)
        let artifact = try AudioFormatInspector.validateAndNormalize(
            data: finalData,
            responseContentType: responseContentType,
            expectedContentTypeRegex: rule.contentType,
            declaredFormat: request.format,
            sampleRate: request.sampleRate ?? profile.synthesisOptions.sampleRate
        )
        return .audio(artifact)
    }

    /// Saves `loginUi` form credentials into Keychain (`profile` slot + `cookieManager`) and
    /// optionally executes the rule's `loginUrl` JS `login()` function.
    func executeLogin(formValues: [String: String]) throws {
        guard let rule = profile.voicePackConfig?.httpRule else {
            throw TTSServiceError.unconfigured("该语音包缺少 HTTP TTS 规则配置")
        }
        let source = makeLegadoSource(from: rule)
        let infoData = try JSONSerialization.data(withJSONObject: formValues, options: [.sortedKeys])
        let infoJSON = String(data: infoData, encoding: .utf8) ?? "{}"

        guard profile.saveCredential(infoJSON, for: "loginInfo", to: secureStore) else {
            throw TTSServiceError.synthesisFailed("保存登录表单信息到钥匙串失败")
        }
        _ = cookieManager.putLoginInfo(for: source.bookSourceUrl, info: infoJSON)

        if let loginUrl = rule.loginUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !loginUrl.isEmpty,
           Self.looksLikeJavaScriptLogin(loginUrl) {
            let params = LegadoRuntimeParams(
                key: nil,
                page: 1,
                baseURL: source.bookSourceUrl,
                book: ["name": rule.name],
                chapter: [:],
                filters: [:],
                source: source,
                extras: ["loginData": formValues]
            )
            let analyzer = makeAnalyzer()
            try analyzer.evaluateSourceLogin(from: params)
            syncCookieManagerCredentialsBackToProfileStore(sourceKey: source.bookSourceUrl)
        }
    }

    func executeLoginAsync(formValues: [String: String]) async throws {
        try await runOffCooperativePool {
            try self.executeLogin(formValues: formValues)
        }
    }

    static func looksLikeJavaScriptLogin(_ loginUrl: String) -> Bool {
        let trimmed = loginUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()
        if lowered.hasPrefix("@js:") || lowered.hasPrefix("<js>") || lowered.contains("function login") {
            return true
        }
        return !(lowered.hasPrefix("http://") || lowered.hasPrefix("https://"))
    }

    /// Runs synchronous Legado JS evaluation and `performSyncHTTP` waits on a dedicated GCD queue
    /// so blocking semaphores never occupy Swift Concurrency's cooperative thread pool.
    private func runOffCooperativePool<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await QueuedWorkCompletion<T>.run(on: syncWorkQueue, work: work)
    }

    // MARK: - Legado Runtime Setup

    private func getJSRuntime() -> JSRuntime {
        jsRuntimeLock.lock()
        defer { jsRuntimeLock.unlock() }
        if let cachedJSRuntime {
            return cachedJSRuntime
        }
        let session = urlSession
        let runtime = JSRuntime(
            environment: environment,
            cryptoBridge: CryptoBridge(),
            cookieManager: cookieManager,
            httpBridgeHandler: { request, followRedirects, _ in
                try Self.performSyncHTTP(
                    request: request,
                    followRedirects: followRedirects,
                    urlSession: session
                )
            }
        )
        cachedJSRuntime = runtime
        return runtime
    }

    private func makeAnalyzer() -> LegadoRuleAnalyzer {
        LegadoRuleAnalyzer(
            htmlXPathParser: htmlXPathParser,
            jsonPathParser: jsonPathParser,
            javaScriptRuntime: getJSRuntime(),
            urlNormalizer: urlNormalizer
        )
    }

    private func makeLegadoSource(from rule: LegadoHTTPTTSRule) -> LegadoBookSource {
        LegadoBookSource(
            bookSourceUrl: "httpTts:\(profile.id.uuidString)",
            bookSourceName: rule.name,
            bookSourceGroup: "httpTTS",
            enabledCookieJar: .bool(rule.enabledCookieJar),
            concurrentRate: rule.concurrentRate,
            jsLib: rule.jsLib,
            header: rule.header,
            loginUrl: rule.loginUrl,
            loginUi: rule.loginUi,
            loginCheckJs: rule.loginCheckJs
        )
    }

    private func makeRuntimeParams(
        source: LegadoBookSource,
        rule: LegadoHTTPTTSRule,
        speakText: String,
        speed: Double,
        voice: String
    ) -> LegadoRuntimeParams {
        // Android HttpReadAloudService: defaultSpeechRate = 5, speechRate = speechRatePlay + 5 (normal = 10, ~5..50).
        let clampedSpeed = max(0.5, min(5.0, speed))
        let legadoSpeed = max(5, min(50, Int((clampedSpeed * 10.0).rounded())))
        return LegadoRuntimeParams(
            key: nil,
            page: 1,
            baseURL: source.bookSourceUrl,
            book: ["name": rule.name],
            chapter: [:],
            filters: [:],
            source: source,
            extras: [
                "speakText": speakText,
                "speakSpeed": legadoSpeed,
                "voice": voice
            ]
        )
    }

    private func buildRequestDescriptor(
        rule: LegadoHTTPTTSRule,
        source: LegadoBookSource,
        params: LegadoRuntimeParams
    ) throws -> RequestDescriptor {
        let analyzer = makeAnalyzer()
        let analyzeURLRuntime = LegadoAnalyzeURLRuntime(
            urlNormalizer: urlNormalizer,
            scriptEvaluator: LegadoScriptEvaluator(executionContext: .analyzeURL) { script, result, evalParams in
                try analyzer.evaluateLegadoJS(
                    script: script,
                    result: result,
                    params: evalParams,
                    executionContext: .analyzeURL
                )
            },
            headerScriptEvaluator: LegadoScriptEvaluator(executionContext: .analyzeURL) { script, result, evalParams in
                try analyzer.evaluateLegadoJS(
                    script: script,
                    result: result,
                    params: evalParams,
                    executionContext: .analyzeURL,
                    useSharedJSLibRealm: false
                )
            },
            cookieManager: cookieManager
        )
        do {
            return try analyzeURLRuntime.build(
                ruleURL: rule.url,
                source: source,
                baseURL: source.bookSourceUrl,
                params: params,
                resultURL: nil
            )
        } catch ReaderError.invalidRequestInfo {
            throw TTSServiceError.invalidURL(rule.url)
        } catch let error as TTSServiceError {
            throw error
        } catch {
            throw TTSServiceError.synthesisFailed("解析 HTTP TTS 请求规则失败: \(error.localizedDescription)")
        }
    }

    private func makeURLRequest(
        from descriptor: RequestDescriptor,
        overrideHeaders: [String: String]
    ) throws -> URLRequest {
        let url: URL
        do {
            url = try ResponseLoader.resolvedURL(for: descriptor)
        } catch {
            throw TTSServiceError.invalidURL(descriptor.url)
        }

        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw TTSServiceError.invalidURL(url.absoluteString)
        }

        var request = URLRequest(url: url)
        request.httpMethod = descriptor.method.rawValue
        request.timeoutInterval = descriptor.timeout ?? 30
        if descriptor.forbidCache {
            request.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        }

        var headers = descriptor.headers.filter {
            $0.key.caseInsensitiveCompare(CookieManager.cookieJarHeader) != .orderedSame
        }
        if !overrideHeaders.isEmpty {
            // Merge updated login/custom headers on retry (case-insensitively replacing prior keys).
            for (newKey, newValue) in overrideHeaders {
                let existingKeys = headers.keys.filter { $0.caseInsensitiveCompare(newKey) == .orderedSame }
                for key in existingKeys where key != newKey {
                    headers.removeValue(forKey: key)
                }
                headers[newKey] = newValue
            }
        }
        let declaredOriginKey = profile.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? url.absoluteString
            : profile.endpoint
        let allowsCredentials = !descriptor.forbidCookie && (
            SourceCookiePolicy.allowsAccess(
                to: url,
                sourceKey: declaredOriginKey,
                allowsInsecureHTTP: environment.buildFlavor == .capability,
                cookieManager: cookieManager
            )
            || SourceCookiePolicy.allowsAccess(
                to: url,
                sourceKey: descriptor.sourceConcurrencyKey,
                allowsInsecureHTTP: environment.buildFlavor == .capability,
                cookieManager: cookieManager
            )
        )
        headers = SourceCredentialPolicy.sanitizedHeaders(
            headers,
            sourceKey: declaredOriginKey,
            targetURL: url,
            forbidCookie: descriptor.forbidCookie,
            allowsInsecureHTTP: environment.buildFlavor == .capability,
            cookieManager: cookieManager
        )
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        if allowsCredentials {
            cookieManager.jar(for: descriptor.cookieOwner).applyCookies(to: &request, for: url)
        }

        if let bodyData = descriptor.bodyData {
            request.httpBody = bodyData
        } else if descriptor.method == .post, !descriptor.bodyParams.isEmpty {
            let encoded = descriptor.bodyParams
                .sorted { $0.key < $1.key }
                .map { key, value in
                    "\(percentEncodeFormField(key))=\(percentEncodeFormField(value))"
                }
                .joined(separator: "&")
            request.httpBody = encoded.data(using: .utf8)
            if request.value(forHTTPHeaderField: "Content-Type") == nil {
                request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
            }
        }

        return request
    }

    private func percentEncodeFormField(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    // MARK: - loginCheckJs Compatibility

    private func evaluateLoginCheckScript(
        _ checkScript: String,
        initialResponse: HTTPURLResponse,
        initialData: Data,
        descriptor: RequestDescriptor,
        rule: LegadoHTTPTTSRule,
        source: LegadoBookSource,
        params: LegadoRuntimeParams,
        retryCapture: RetryCapture
    ) throws {
        let initialPayload = makeJSResponsePayload(httpResponse: initialResponse, data: initialData)
        let session = urlSession
        let activeRateLimiter = self.rateLimiter
        let analyzer = makeAnalyzer()

        let wrappedScript = """
        @js:
        var __ttsOverrideHeaders = {};
        function __ttsWrapOkHttpResponse(r) {
          if (!r || typeof r !== "object") return r;
          var bodyStr = (r.bodyText !== undefined && r.bodyText !== null)
            ? String(r.bodyText)
            : (typeof r.body === "function" ? String(r.body()) : String(r.body || ""));
          var headersObj = r.__headers || r.headersMap || {};
          function lookupHeader(name) {
            var target = String(name || "").toLowerCase();
            for (var prop in headersObj) {
              if (Object.prototype.hasOwnProperty.call(headersObj, prop) && String(prop).toLowerCase() === target) {
                return String(headersObj[prop]);
              }
            }
            return undefined;
          }
          var bodyFn = function() {
            var s = new String(bodyStr);
            s.string = function() { return bodyStr; };
            s.bytes = function() { return bodyStr; };
            return s;
          };
          bodyFn.toString = function() { return bodyStr; };
          bodyFn.valueOf = function() { return bodyStr; };
          r.body = bodyFn;
          r.header = function(name) { return lookupHeader(name) || ""; };
          r.headers = function(name) {
            if (arguments.length > 0) return lookupHeader(name) || "";
            return {
              get: function(k) { return lookupHeader(k); },
              toString: function() { return JSON.stringify(headersObj); }
            };
          };
          return r;
        }
        result = __ttsWrapOkHttpResponse(result);
        source.getHeaderMap = function(withLoginHeader) {
          var merged = {};
          try {
            var baseHeaderStr = String(source.header || "").trim();
            if (baseHeaderStr) {
              var parsedBase = JSON.parse(baseHeaderStr);
              if (parsedBase && typeof parsedBase === "object") {
                for (var k1 in parsedBase) {
                  if (Object.prototype.hasOwnProperty.call(parsedBase, k1)) merged[k1] = String(parsedBase[k1]);
                }
              }
            }
          } catch (_) {}
          if (withLoginHeader) {
            try {
              var loginHeaderStr = String(source.getLoginHeader() || "").trim();
              if (loginHeaderStr) {
                var parsedLogin = JSON.parse(loginHeaderStr);
                if (parsedLogin && typeof parsedLogin === "object") {
                  for (var k2 in parsedLogin) {
                    if (Object.prototype.hasOwnProperty.call(parsedLogin, k2)) merged[k2] = String(parsedLogin[k2]);
                  }
                }
              }
            } catch (_) {}
          }
          return __wrapJavaMap(merged, null);
        };
        if (typeof java === "object" && java !== null) {
          java.getHeaderMap = function() {
            return {
              put: function(k, v) { __ttsOverrideHeaders[String(k)] = String(v); },
              putAll: function(map) {
                if (!map || typeof map !== "object") return;
                for (var k in map) {
                  if (!Object.prototype.hasOwnProperty.call(map, k)) continue;
                  var val = map[k];
                  if (typeof val === "function") continue;
                  __ttsOverrideHeaders[k] = String(val);
                }
              },
              get: function(k) { return __ttsOverrideHeaders[String(k)]; }
            };
          };
          java.getResponse = function() {
            var rawRetry = _nativeJavaGetResponse(__ttsOverrideHeaders);
            if (rawRetry && rawRetry.__error) {
              throw new Error(String(rawRetry.__error));
            }
            return __ttsWrapOkHttpResponse(__wrapLegadoResponse(rawRetry));
          };
        }
        \(Self.stripLeadingJSAnnotation(checkScript))
        """

        do {
            _ = try analyzer.evaluateLegadoJS(
                script: wrappedScript,
                result: initialPayload,
                params: params,
                executionContext: .analyzeRule,
                javaGetResponse: { [self] overrideHeaders in
                    let latestLoginHeaders = self.cookieManager.getLoginHeaderMap(for: source.bookSourceUrl)
                    var combinedHeaders = latestLoginHeaders
                    for (k, v) in overrideHeaders {
                        combinedHeaders[k] = v
                    }
                    let retryRequest = try self.makeURLRequest(from: descriptor, overrideHeaders: combinedHeaders)
                    let retryLease = try activeRateLimiter.acquireSync(
                        key: descriptor.sourceConcurrencyKey,
                        rate: descriptor.concurrentRate
                    )
                    defer {
                        if let retryLease {
                            activeRateLimiter.release(retryLease)
                        }
                    }
                    let (httpResp, data) = try Self.performSyncHTTP(
                        request: retryRequest,
                        followRedirects: descriptor.followRedirects ?? true,
                        urlSession: session
                    )
                    self.persistCookiesIfNeeded(from: httpResp, descriptor: descriptor, rule: rule)
                    retryCapture.response = httpResp
                    retryCapture.data = data
                    return self.makeJSResponsePayload(httpResponse: httpResp, data: data)
                }
            )
        } catch let error as TTSServiceError {
            throw error
        } catch {
            throw TTSServiceError.synthesisFailed("TTS 校验脚本执行失败: \(error.localizedDescription)")
        }
    }

    private static func stripLeadingJSAnnotation(_ script: String) -> String {
        let trimmed = script.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("@js:") {
            return String(trimmed.dropFirst(4))
        }
        if trimmed.hasPrefix("<js>"), trimmed.hasSuffix("</js>"), trimmed.count >= 9 {
            return String(trimmed.dropFirst(4).dropLast(5))
        }
        return trimmed
    }

    private func makeJSResponsePayload(httpResponse: HTTPURLResponse, data: Data) -> [String: Any] {
        var headers: [String: String] = [:]
        for (rawKey, rawValue) in httpResponse.allHeaderFields {
            headers[String(describing: rawKey)] = String(describing: rawValue)
        }
        let bodyText = String(data: data, encoding: .utf8) ?? ""
        return [
            "__legadoResponse": true,
            "statusCode": httpResponse.statusCode,
            "code": httpResponse.statusCode,
            "urlText": httpResponse.url?.absoluteString ?? "",
            "__headers": headers,
            "bodyText": bodyText
        ]
    }

    // MARK: - Keychain / CookieManager Sync

    private func seedCookieManagerCredentialsIfNeeded(sourceKey: String) {
        let storedInfo = profile.loadCredential("loginInfo", from: secureStore)
        if !storedInfo.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = cookieManager.putLoginInfo(for: sourceKey, info: storedInfo)
        }
        let storedHeader = profile.loadCredential("loginHeader", from: secureStore)
        if !storedHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           cookieManager.getLoginHeader(for: sourceKey).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = cookieManager.putLoginHeader(for: sourceKey, header: storedHeader)
        }
    }

    private func syncCookieManagerCredentialsBackToProfileStore(sourceKey: String) {
        let info = cookieManager.getLoginInfo(for: sourceKey)
        if !info.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = profile.saveCredential(info, for: "loginInfo", to: secureStore)
        }
        let header = cookieManager.getLoginHeader(for: sourceKey)
        if !header.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            _ = profile.saveCredential(header, for: "loginHeader", to: secureStore)
        }
    }

    private func persistCookiesIfNeeded(
        from response: HTTPURLResponse,
        descriptor: RequestDescriptor,
        rule: LegadoHTTPTTSRule
    ) {
        guard rule.enabledCookieJar,
              !descriptor.forbidCookie,
              let responseURL = response.url else {
            return
        }
        var headerFields: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            headerFields[String(describing: key)] = String(describing: value)
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: responseURL)
        if !cookies.isEmpty {
            cookieManager.jar(for: descriptor.cookieOwner).storeCookies(cookies, for: responseURL)
        }
    }

    // MARK: - HTTP Transport

    private func performAsyncHTTP(_ request: URLRequest) async throws -> (response: HTTPURLResponse, data: Data) {
        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw TTSServiceError.networkFailure("未收到有效的 HTTP 响应")
            }
            return (httpResponse, data)
        } catch let error as TTSServiceError {
            throw error
        } catch {
            throw TTSServiceError.networkFailure(error.localizedDescription)
        }
    }

    private static func performSyncHTTP(
        request: URLRequest,
        followRedirects: Bool,
        urlSession: URLSession
    ) throws -> (HTTPURLResponse, Data) {
        let semaphore = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            var response: URLResponse?
            var data: Data?
            var error: Error?
        }
        let box = Box()

        let effectiveSession: URLSession
        var delegateRetainer: NoRedirectDelegate?
        if followRedirects {
            effectiveSession = urlSession
        } else {
            let delegate = NoRedirectDelegate()
            delegateRetainer = delegate
            let config = urlSession.configuration.copy() as? URLSessionConfiguration ?? .ephemeral
            effectiveSession = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        }

        let task = effectiveSession.dataTask(with: request) { data, response, error in
            box.data = data
            box.response = response
            box.error = error
            semaphore.signal()
        }
        task.resume()
        // 性能审查 A1：semaphore.wait() 原先无超时。若 URLSession 完成回调因异常情况
        // 缺失（系统栈异常、代理挂起等），调用线程会被永久阻塞，听书卡死在当前段落。
        // 正常路径下 URLSession 自身的 timeoutIntervalForRequest(30s)/ForResource(60s)
        // 会先触发错误回调，所以这里的显式超时只是兜底：取请求自身 timeoutInterval
        // （下限 5s，上限 120s），超时后主动取消任务并回收结果。
        let waitTimeout = min(max(request.timeoutInterval, 5), 120)
        let waitResult = semaphore.wait(timeout: .now() + waitTimeout)
        if waitResult == .timedOut {
            task.cancel()
            // 取消会触发 dataTask 完成回调（携带 error），再收一个短暂窗口，
            // 保证 session 状态清理的时序正确。
            _ = semaphore.wait(timeout: .now() + 2)
        }
        if !followRedirects {
            effectiveSession.finishTasksAndInvalidate()
        }
        _ = delegateRetainer

        if waitResult == .timedOut, box.error == nil, box.response == nil {
            throw TTSServiceError.networkFailure("TTS 请求超时（\(Int(waitTimeout))s 无响应，已取消）")
        }
        if let error = box.error {
            throw TTSServiceError.networkFailure(error.localizedDescription)
        }
        guard let httpResponse = box.response as? HTTPURLResponse else {
            throw TTSServiceError.networkFailure("未收到有效的 HTTP 响应")
        }
        return (httpResponse, box.data ?? Data())
    }

    private func headerValue(_ name: String, in response: HTTPURLResponse) -> String? {
        for (rawKey, rawValue) in response.allHeaderFields {
            if String(describing: rawKey).caseInsensitiveCompare(name) == .orderedSame {
                return String(describing: rawValue)
            }
        }
        return nil
    }
}

private final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
