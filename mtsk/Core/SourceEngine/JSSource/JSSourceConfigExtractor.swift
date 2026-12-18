//
//  JSSourceConfigExtractor.swift
//  mtsk
//
//  Android `JsSourceConfig.extract` 的 iOS 对应：从单文件 JS 书源（mainJs）里取出
//  `config`（兼容旧名 `source`），校验必备函数，产出可交给现有导入链的书源对象。
//
//  契约与逐条对照：docs/LEGADO_MAINJS_CONTRACT.md 第 2 节。
//  Android 基线：oracle/legado-reference.mainjs.lock.json（legado@592a0a2d）。
//
//  这里刻意不碰任何冻结文件：脚本求值走 `JSRuntime.evaluate` 的公开入口，
//  “尾部探针”把 Rhino 里对 scope 的检查（取 config、判断函数是否存在）搬进脚本自身。
//

import Foundation

struct JSSourceConfigExtractor {
    /// Android `JsSourceUpsert.MAX_SOURCE_BYTES`。
    static let maxSourceBytes = 1024 * 1024
    /// Android `BookSource.MAX_CONTENT_BATCH_SIZE`。
    static let maxContentBatchSize = 50

    private static let requiredFunctions = ["search", "getChapters", "getContent"]
    private static let fileSourceRequiredFunctions = ["search", "getBookInfo"]
    private static let strippedKeys = [
        "mainJs", "ruleSearch", "ruleExplore", "ruleBookInfo", "ruleToc", "ruleContent", "ruleReview"
    ]
    private static let probedFunctionNames = [
        "search", "getChapters", "getContent", "getBookInfo", "explore",
        "login", "loginUi", "loginAction", "getContentBatch",
        "getReviewSummary", "getReviewDetail", "getReviewReplies"
    ]
    struct Extraction {
        /// 可直接交给 `ImportSourcesUseCase` 的 Legado 书源对象（已含 `mainJs`）。
        var sourceObject: [String: Any]
        var declaresReviewFunctions: Bool
        var declaresReviewReplies: Bool
        /// 脚本声明了 `loginUi` / `loginAction` 函数（Android 登录界面 V2）。
        var declaresLoginUiV2: Bool
    }

    /// 探针的一个槽位：脚本里某个顶层名字的状态。
    struct ProbeSlot {
        var declared: Bool
        var kind: String?
        var value: Any?
        var error: String?
        /// 配置对象里 `exploreUrl` / `loginUi` 若是数组，脚本自己 `JSON.stringify` 出的原文。
        /// 直接用它落盘：保留作者的键序和数字写法，跨进程稳定；不必在 Swift 里重新序列化
        /// （重新序列化会把 `0.2` 写成 `0.20000000000000001`，键序也不固定）。
        var arrayText: [String: String] = [:]

        static var absent: ProbeSlot {
            ProbeSlot(declared: false, kind: nil, value: nil, error: nil)
        }
    }

    struct Probe {
        var config: ProbeSlot
        var legacySource: ProbeSlot
        /// 函数名 → `typeof`
        var functions: [String: String]
    }

    private let runtime: JSRuntime
    private let timeout: TimeInterval

    init(runtime: JSRuntime, timeout: TimeInterval = AppEnvironment.current.javaScriptTimeout) {
        self.runtime = runtime
        self.timeout = timeout
    }

    // MARK: - Entry

    func extract(script: String) async throws -> Extraction {
        try Self.validatePayload(script)
        let probeOutput = try await runProbe(script)
        let probe = try Self.parseProbe(probeOutput)
        return try Self.build(script: script, probe: probe)
    }

    /// Android `JsSourceUpsert.validatePayload`。
    static func validatePayload(_ script: String) throws {
        if script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw invalid("JS源内容为空")
        }
        try validatePayloadSize(script.utf8.count)
    }

    /// 上限按**原始载荷**算：导入时先 trim 再提取，只校验 trim 后的文本会放过
    /// 被大量空白撑大的载荷。
    static func validatePayloadSize(_ byteCount: Int) throws {
        if byteCount > maxSourceBytes {
            throw invalid("JS源超过 1 MiB 上限")
        }
    }

    /// 把文本当作 JS 源候选：与 Android `ImportBookSourceViewModel` 一致，
    /// 以 `{` / `[` 开头的归 JSON 路径；另外排除单行的绝对 URL（不是脚本）。
    static func scriptCandidate(from data: Data) -> String? {
        guard var text = String(data: data, encoding: .utf8) else { return nil }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") { return nil }
        if !trimmed.contains("\n"),
           let scheme = URL(string: trimmed)?.scheme?.lowercased(),
           scheme == "http" || scheme == "https" {
            return nil
        }
        return trimmed
    }

    // MARK: - Probe

    private func runProbe(_ script: String) async throws -> String {
        let output: Any
        do {
            output = try await evaluateInProbeScope(script)
        } catch is CancellationError {
            throw CancellationError()
        } catch ReaderError.jsTimeout(let detail) {
            throw ReaderError.jsTimeout(detail)
        } catch ReaderError.javaScriptExecutionFailed(let message) {
            throw Self.invalid("JS源脚本执行失败: \(message)")
        } catch {
            throw Self.invalid("JS源脚本执行失败: \(error.localizedDescription)")
        }
        guard let text = output as? String else {
            throw Self.invalid("JS源脚本执行失败: 探针没有返回结果")
        }
        return text
    }

    /// `.baseSource` 求值环境（规则引擎前置脚本）声明或注入的运行期绑定，提取阶段一律遮成 `undefined`。
    /// 来源：`legadoBootstrap` 里的 `var key/page/index/baseUrl/book/chapter/filters/title/content/src/
    /// nextChapterUrl/requestInfo/responseUrl/redirectUrl/queryInfo`，加上 `java`、`cookie`、
    /// `cache`、`source`、`config`、`result`、`infoMap`，以及 Android 另外绑定的 `sourceApi`。
    /// 不含 `org`、`Packages`、`CryptoJS` 这类 Java 类 / 库垫片：Android 提取 scope 里本来就有它们。
    static let shadowedRuntimeNames = [
        "config", "source", "sourceApi", "java", "cookie", "cache", "result", "infoMap",
        "key", "page", "index", "baseUrl", "book", "chapter", "filters", "title", "content", "src",
        "nextChapterUrl", "requestInfo", "responseUrl", "responseURL",
        "redirectUrl", "redirectURL", "queryInfo"
    ]

    /// 用与执行阶段相同的求值路径（`LegadoRuleAnalyzer.evaluateLegadoJS`，`.baseSource`）跑一遍脚本。
    ///
    /// - 环境一致：规则引擎的前置脚本带着 `org.jsoup.Jsoup`、`Packages`、CryptoJS 等 Java 类垫片，
    ///   官方模板第一行 `var Jsoup = org.jsoup.Jsoup;` 才能在导入阶段通过；裸 `JSRuntime` 没有这些。
    /// - 每次新建上下文：走带 hooks 的 `evaluateSync`，不进可复用上下文池，也不用持久 jsLib 领域。
    ///   导入时执行的是来路不明的脚本，Android 每次提取都是新 scope。
    /// - 遮住运行期绑定：`shadowedRuntimeNames` 里的名字作为形参置为 `undefined`。
    ///   Android 提取时的 scope 里没有它们（只有标准全局与 CryptoJS）；在这里给的话，顶层写了
    ///   `java.ajax(...)` 就会在导入阶段发出网络请求，`source` 会被误认成旧版配置对象，
    ///   `bookSourceUrl: baseUrl` 会悄悄导入成占位地址。
    ///   脚本自己 `var config = …` / `var source = …` 赋值的就是这些形参，探针照常读到。
    /// - 整份脚本走直接 eval，原因见 `JSSourceEngine.makeScript`（冻结引擎按行改写独立表达式行）。
    /// - 超时与取消交给 `JSSourceExecution`。
    private func evaluateInProbeScope(_ script: String) async throws -> Any {
        let runtime = self.runtime
        let program = JSRuntime.legadoConstAdaptedScript(script) + "\n" + Self.probeFooter
        let wrapper = """
        (function (\(Self.shadowedRuntimeNames.joined(separator: ", "))) {
        \(try Self.sideEffectBridgeLockdown())
        return eval(\(try JSSourceEngine.jsonLiteral(program)));
        }).call(this)
        """
        let placeholder = LegadoBookSource(
            bookSourceUrl: "mtsk-js-source://extract",
            bookSourceName: "extract"
        )
        let params = LegadoRuntimeParams(
            key: nil, page: 1, baseURL: placeholder.bookSourceUrl,
            book: [:], chapter: [:], filters: [:], source: placeholder
        )
        return try await JSSourceExecution.run(timeout: timeout) {
            try LegadoRuleAnalyzer(
                htmlXPathParser: HTMLXPathParser(),
                jsonPathParser: JSONPathParser(),
                javaScriptRuntime: runtime,
                urlNormalizer: URLNormalizer()
            ).evaluateLegadoJS(script: wrapper, result: nil, params: params, executionContext: .baseSource)
        }
    }

    /// 有副作用的原生桥：网络、WebView/浏览器、文件与解压、Cookie、登录信息与书源变量、缓存、剪贴板、提示。
    /// 形参遮蔽只挡住 `java` 这类名字，`_nativeAjax(...)` 或 `this.java.ajax(...)` 照样能在用户点「导入」前
    /// 发请求、开网页。探针每次新建上下文，所以直接在全局上抹掉，不用恢复；`java.*` 里调到它们会抛错，
    /// 等同 Android 提取 scope 里没有 `java`。加解密、编码、解析类的纯函数保留。
    static let sideEffectBridgePattern =
        "^_native(Ajax|HTTP|WebView|Download|Cache|Cookie|CopyText|GetVerificationCode|OpenUrl|ShowBrowser|"
        + "StartBrowser|Source|RefreshTocUrl|ReadTxtFile|JavaGetFile|JavaReadFile|JSLibFile|Un|Get7z|GetRar|"
        + "GetZip|GetTxtInFolder|ReplaceFont|QueryTTF|Toast|SetCache|GetCache|Lock|SingleFlight)"

    /// 一行语句（整份 wrapper 交给规则引擎求值，不让多行块被按行改写），在 `.call(this)` 的全局 this 上执行。
    private static func sideEffectBridgeLockdown() throws -> String {
        "(function (g) { var blocked = new RegExp(\(try JSSourceEngine.jsonLiteral(sideEffectBridgePattern))); "
            + "Object.getOwnPropertyNames(g).forEach(function (n) { if (blocked.test(n)) { "
            + "try { Object.defineProperty(g, n, { value: undefined, writable: false, configurable: false }); } "
            + "catch (e) { try { g[n] = undefined; } catch (ignored) {} } } }); })(this);"
    }

    /// 接在用户脚本后面的探针：一条表达式语句，值就是 eval 的结果。
    private static var probeFooter: String {
        let functionTypes = probedFunctionNames
            .map { "\"\($0)\": typeof \($0)" }
            .joined(separator: ", ")
        return """
        ;(function () {
          function pack(value) {
            if (value === undefined) return { declared: false };
            var kind = value === null ? "null" : typeof value;
            var out = { declared: true, kind: kind };
            if (kind === "object" || kind === "string") {
              try { out.value = JSON.parse(JSON.stringify(value)); }
              catch (e) { out.error = String(e && e.message ? e.message : e); }
            }
            if (kind === "object") {
              var texts = {};
              var arrayNames = ["exploreUrl", "loginUi"];
              for (var i = 0; i < arrayNames.length; i++) {
                try {
                  var item = value[arrayNames[i]];
                  if (Array.isArray(item)) texts[arrayNames[i]] = JSON.stringify(item);
                } catch (e) {}
              }
              out.arrayText = texts;
            }
            return out;
          }
          return JSON.stringify({
            config: pack(typeof config === "undefined" ? undefined : config),
            source: pack(typeof source === "undefined" ? undefined : source),
            functions: { \(functionTypes) }
          });
        })();
        """
    }

    static func parseProbe(_ text: String) throws -> Probe {
        guard let data = text.data(using: .utf8),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw invalid("JS源脚本执行失败: 探针结果不是 JSON")
        }
        func slot(_ key: String) -> ProbeSlot {
            guard let raw = root[key] as? [String: Any],
                  (raw["declared"] as? Bool) == true else {
                return .absent
            }
            return ProbeSlot(
                declared: true,
                kind: raw["kind"] as? String,
                value: raw["value"],
                error: raw["error"] as? String,
                arrayText: (raw["arrayText"] as? [String: String]) ?? [:]
            )
        }
        let functions = (root["functions"] as? [String: String]) ?? [:]
        return Probe(config: slot("config"), legacySource: slot("source"), functions: functions)
    }

    // MARK: - Build (Android JsSourceConfig.extractInternal after the script ran)

    static func build(script: String, probe: Probe) throws -> Extraction {
        let (configName, configObject, arrayText) = try findConfig(probe)

        let maxBatchSize = try readMaxBatchSize(configObject, configName: configName)

        var object = configObject
        strippedKeys.forEach { object.removeValue(forKey: $0) }
        try normalizeExploreUrl(&object, scriptText: arrayText["exploreUrl"])
        try normalizeLoginUi(&object, scriptText: arrayText["loginUi"])

        // Android 先把配置对象解成书源（字段类型不符先报错），再检查标识是否为空。
        // Gson 把缺失的字符串字段当空串、把数字/布尔转成字符串，这里对两个标识键做同样的处理，
        // 否则“缺少 bookSourceUrl”会被误报成类型错误。
        for key in ["bookSourceUrl", "bookSourceName"] {
            switch object[key] {
            case nil, is NSNull:
                object[key] = ""
            case let number as NSNumber:
                object[key] = jsonStringValue(number) ?? ""
            default:
                break
            }
        }
        guard let decoded = try? LegadoSourceAdapter.decodeLegadoSource(from: object) else {
            throw invalid("\(configName) 配置对象字段类型不符")
        }
        guard !decoded.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw invalid("JS源 \(configName).bookSourceUrl 不能为空")
        }
        guard !decoded.bookSourceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw invalid("JS源 \(configName).bookSourceName 不能为空")
        }

        func isFunction(_ name: String) -> Bool { probe.functions[name] == "function" }

        let requiredNames = decoded.sourceKind == .file ? fileSourceRequiredFunctions : requiredFunctions
        for functionName in requiredNames where !isFunction(functionName) {
            throw invalid("JS源缺少必备函数 \(functionName)")
        }
        if let explore = decoded.exploreUrl,
           !explore.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !isFunction("explore") {
            throw invalid("JS源声明了 exploreUrl,缺少配对的 explore 函数")
        }

        let hasLoginUiData = decoded.loginUi?
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        var declaresLoginUiV2 = false
        if isFunction("loginUi") {
            if hasLoginUiData {
                throw invalid("loginUi 函数与 config.loginUi 数据只能二选一")
            }
            if !isFunction("loginAction") {
                throw invalid("JS源声明了 loginUi 函数,缺少配对的 loginAction 函数")
            }
            declaresLoginUiV2 = true
            object["loginUi"] = LoginUiV2.marker
        } else if hasLoginUiData, !isFunction("login") {
            throw invalid("JS源声明了 loginUi,缺少配对的 login 函数")
        }

        let review = try checkReviewFunctions(probe)

        object["mainJs"] = script

        if let maxBatchSize {
            guard isFunction("getContentBatch") else {
                throw invalid("JS源声明了 maxBatchSize,缺少配对的 getContentBatch 函数")
            }
            // ruleContent 已被剥离，批量数量单独回填，供批量下载调度使用（后续 PR）。
            object["ruleContent"] = ["maxBatchSize": maxBatchSize]
        } else if isFunction("getContentBatch") {
            throw invalid("JS源声明了 getContentBatch,缺少配对的 config.maxBatchSize")
        }

        return Extraction(
            sourceObject: object,
            declaresReviewFunctions: review.summaryAndDetail,
            declaresReviewReplies: review.replies,
            declaresLoginUiV2: declaresLoginUiV2
        )
    }

    // MARK: Config lookup

    private static func findConfig(_ probe: Probe) throws -> (String, [String: Any], [String: String]) {
        let config = probe.config
        let legacy = probe.legacySource
        if config.declared, !legacy.declared || isCompleteConfig(config) {
            return ("config", try configObject(config, name: "config"), config.arrayText)
        }
        if legacy.declared {
            return ("source", try configObject(legacy, name: "source"), legacy.arrayText)
        }
        throw invalid("JS源缺少顶层 config 配置对象（兼容旧版 source）")
    }

    private static func configObject(_ slot: ProbeSlot, name: String) throws -> [String: Any] {
        if slot.error != nil || slot.value == nil {
            throw invalid("\(name) 配置对象无法解析")
        }
        if let object = slot.value as? [String: Any] {
            return object
        }
        // Android 把字符串原样当 JSON 文本再解析，所以内容是 JSON 对象的字符串也能用。
        if let text = slot.value as? String,
           let data = text.data(using: .utf8),
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            return object
        }
        throw invalid("\(name) 配置对象不是合法对象")
    }

    private static func isCompleteConfig(_ slot: ProbeSlot) -> Bool {
        guard let object = try? configObject(slot, name: "config"),
              let url = jsonStringValue(object["bookSourceUrl"]),
              let name = jsonStringValue(object["bookSourceName"]) else {
            return false
        }
        return !url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Gson `JsonPrimitive.asString`：字符串、数字、布尔都有字符串形式；null / 数组 / 对象没有。
    private static func jsonStringValue(_ value: Any?) -> String? {
        switch value {
        case let text as String:
            return text
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        default:
            return nil
        }
    }

    // MARK: maxBatchSize

    private static func readMaxBatchSize(_ object: [String: Any], configName: String) throws -> Int? {
        guard let element = object["maxBatchSize"] else { return nil }
        guard let number = element as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            throw invalid("\(configName).maxBatchSize 必须是整数")
        }
        // Android 用 BigDecimal.intValueExact()：能精确落在 Int32 才算整数（2.0 可，2.5 / 1e100 / 2^31 不可）。
        let value = number.doubleValue
        guard value.isFinite,
              value == value.rounded(.towardZero),
              abs(value) <= Double(Int32.max) else {
            throw invalid("\(configName).maxBatchSize 必须是整数")
        }
        let size = Int(value)
        if size <= 1 {
            throw invalid("\(configName).maxBatchSize 必须大于1,不启用批量时删除该字段")
        }
        return min(size, maxContentBatchSize)
    }

    // MARK: exploreUrl / loginUi normalisation

    /// `scriptText` 是脚本自己序列化的数组原文；没有时（配置本身是 JSON 字符串）回退到 Swift 序列化。
    private static func normalizeExploreUrl(_ object: inout [String: Any], scriptText: String?) throws {
        guard let array = object["exploreUrl"] as? [Any] else { return }
        if array.isEmpty {
            object.removeValue(forKey: "exploreUrl")
            return
        }
        for (index, item) in array.enumerated() {
            let title = jsonStringValue((item as? [String: Any])?["title"])
            if title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                throw invalid("exploreUrl 第 \(index + 1) 项缺少 title")
            }
        }
        object["exploreUrl"] = try scriptText ?? compactJSON(array)
    }

    private static func normalizeLoginUi(_ object: inout [String: Any], scriptText: String?) throws {
        guard let element = object["loginUi"] else { return }
        if let text = element as? String {
            if text.filter({ !$0.isWhitespace }) == "[]" {
                object.removeValue(forKey: "loginUi")
            }
            return
        }
        guard let array = element as? [Any] else { return }
        if array.isEmpty {
            object.removeValue(forKey: "loginUi")
            return
        }
        for (index, item) in array.enumerated() {
            let name = jsonStringValue((item as? [String: Any])?["name"])
            if name?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                throw invalid("loginUi 第 \(index + 1) 项缺少 name")
            }
        }
        object["loginUi"] = try scriptText ?? compactJSON(array)
    }

    private static func compactJSON(_ array: [Any]) throws -> String {
        // 回退路径。BookSourceImportComparator 对 exploreUrl / loginUi 做字符串全等比较，
        // 键序不固定的话同一脚本在另一个进程里会被判成“已更新”，所以必须排序。
        guard JSONSerialization.isValidJSONObject(array),
              let data = try? JSONSerialization.data(
                withJSONObject: array,
                options: [.withoutEscapingSlashes, .sortedKeys]
              ),
              let text = String(data: data, encoding: .utf8) else {
            throw invalid("配置对象不是合法 JSON 结构")
        }
        return text
    }

    // MARK: Review functions

    private static func checkReviewFunctions(_ probe: Probe) throws -> (summaryAndDetail: Bool, replies: Bool) {
        func state(_ name: String) -> (declared: Bool, isFunction: Bool) {
            let kind = probe.functions[name] ?? "undefined"
            return (kind != "undefined", kind == "function")
        }
        let summary = state("getReviewSummary")
        let detail = state("getReviewDetail")
        let replies = state("getReviewReplies")
        if summary.declared, !summary.isFunction { throw invalid("JS源 getReviewSummary 必须是函数") }
        if detail.declared, !detail.isFunction { throw invalid("JS源 getReviewDetail 必须是函数") }
        if replies.declared, !replies.isFunction { throw invalid("JS源 getReviewReplies 必须是函数") }
        if summary.declared, !detail.declared {
            throw invalid("JS源声明了 getReviewSummary,缺少配对的 getReviewDetail 函数")
        }
        if detail.declared, !summary.declared {
            throw invalid("JS源声明了 getReviewDetail,缺少配对的 getReviewSummary 函数")
        }
        if replies.declared, !(summary.declared && detail.declared) {
            throw invalid("JS源声明了 getReviewReplies,缺少配对的 getReviewSummary/getReviewDetail 函数")
        }
        return (summary.declared && detail.declared, replies.declared)
    }

    private static func invalid(_ message: String) -> ReaderError {
        .invalidSource(message)
    }
}
