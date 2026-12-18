//
//  XBSKernelService.swift
//  mtsk
//
//  新内核对上层的实现：跑 `XBSActionPipeline`，把香色的结果字典换成 App 的领域模型。
//
//  - `params.queryInfo`：详情、目录取「整本书的字典」（`XBSBookInfoStore`），正文取章节字典
//    （章节的额外字段以 JSON 存在 `ChapterItem.ruleVariables` 里，阅读器取正文时原样带回来）；
//  - Cookie 分区用书源的 `sourceUrl`，与现有链路合成的 Legado 源（`bookSourceUrl = sourceUrl`）一致，切换后登录态不丢；
//  - 每个动作一个脚本会话，`nativeTool` 读本书源的 Cookie 分区。
//

import Foundation

enum XBSKernelError: Error, Equatable, LocalizedError {
    case actionMissing(String)
    case chapterConfigurationMissing(site: String, action: String)
    case mediaResolverFailed(pageURL: String, reason: String)

    var errorDescription: String? {
        switch self {
        case .actionMissing(let action): return "书源没有配置\(action)"
        case .chapterConfigurationMissing(let site, let action): return "站点(\(site))没有\(action)配置，请换源"
        case .mediaResolverFailed(let pageURL, let reason):
            return "视频播放页二次解析失败（\(pageURL)）：\(reason)"
        }
    }
}

/// 香色书源的身份是名字（导入时按名字认书源），网址是书源自己声明的：同一网址可以有多个不同名的香色源。
/// Cookie、`filePath` 落盘文件和 `getCache` / `setCache` 因此都按别名分区，否则一个书源把 `sourceUrl`
/// 写成别人的网址，就能读到对方的登录 Cookie、响应文件和缓存值（官方 App 全局共享，这是有意的安全偏离）。
enum XBSSourcePartition {
    /// 网址去掉片段后再接 `#xbs:<别名>`：同源判断只看 scheme/host/port，不受片段影响。
    static func cookieKey(sourceUrl: String, alias: String) -> String {
        let trimmed = sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
        let encoded = alias.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? XBSDigest.md5(alias)
        return base + "#xbs:" + encoded
    }

    static func namespace(alias: String) -> String {
        XBSDigest.md5(alias) + "."
    }

    static func fileRoot(under root: URL, alias: String) -> URL {
        root.appendingPathComponent(XBSDigest.md5(alias), isDirectory: true)
    }
}

extension StoredSource {
    /// 打开视频页、网页时用的 Cookie 分区，与内核执行时一致。
    var cookiePartitionKey: String {
        SourceRuntimeEngine.isNativeXiangse(normalized.ruleEngine)
            ? XBSSourcePartition.cookieKey(sourceUrl: normalized.sourceUrl, alias: alias)
            : bookSourceUrl
    }
}

extension LegadoExecutionSourceFactory {
    /// 登录页、登录状态、购买页这些鉴权流程用的执行源。Legado 源与 `make(from:)` 相同；
    /// 香色源的 `bookSourceUrl` 换成内核读写 Cookie 的分区键，登录写下的 Cookie 和登录信息内核才读得到。
    /// 片段不影响同源判断和相对地址解析。（`make(from:)` 在冻结文件里，所以在这里包一层。）
    static func makeForAuthentication(from source: NormalizedBookSource) -> LegadoBookSource {
        let legado = make(from: source)
        guard source.legadoSource == nil, SourceRuntimeEngine.isNativeXiangse(source.ruleEngine),
              let data = try? JSONEncoder().encode(legado),
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return legado }
        object["bookSourceUrl"] = XBSSourcePartition.cookieKey(sourceUrl: source.sourceUrl, alias: source.alias)
        guard let patched = try? JSONSerialization.data(withJSONObject: object),
              let rekeyed = try? JSONDecoder().decode(LegadoBookSource.self, from: patched) else { return legado }
        return rekeyed
    }

    /// 从入库记录构造鉴权用的 `LegadoBookSource`：在 `makeForAuthentication(from: NormalizedBookSource)` 的
    /// Cookie 分区映射基础上，从原站 `BookSource` / 原始 JSON 回填原生香色源的顶层 `loginUrl`（不动冻结模型）。
    static func makeForAuthentication(from stored: StoredSource) -> LegadoBookSource {
        let base = makeForAuthentication(from: stored.normalized)
        guard stored.normalized.legadoSource == nil,
              SourceRuntimeEngine.isNativeXiangse(stored.normalized.ruleEngine) else {
            return base
        }
        let existingLoginUrl = base.loginUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
        let xbsLoginUrl = stored.source.loginUrl ?? XBSSource(rawJSON: stored.rawJSON)?.loginUrl
        guard existingLoginUrl?.isEmpty ?? true,
              let xbsLoginUrl, !xbsLoginUrl.isEmpty,
              let data = try? JSONEncoder().encode(base),
              var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return base
        }
        object["loginUrl"] = xbsLoginUrl
        guard let patched = try? JSONSerialization.data(withJSONObject: object),
              let authenticated = try? JSONDecoder().decode(LegadoBookSource.self, from: patched) else {
            return base
        }
        return authenticated
    }
}

struct XBSKernelService: XBSKernelExecuting {
    let transport: XBSTransport
    var bookInfo: XBSBookInfoStore = .shared
    var cookieManager: CookieManager = .shared
    var engine: XBSJSEngine = .shared
    var fileRoot: URL = XBSNativeTool.defaultFileRoot
    var scriptSharing = XBSScriptSharing()

    /// 章节额外字段在 `ruleVariables` 里的键。
    static let chapterInfoKey = "xbs.queryInfo"
    static let catalogPageChapterKey = "xbs.catalogPageChapter"

    // MARK: - 搜索与发现

    func search(
        source: XBSSource,
        normalized: NormalizedBookSource,
        keyword: String,
        page: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        guard let config = source.action(.searchBook) else { throw XBSKernelError.actionMissing("搜索") }
        let params = XBSParserParams(actionID: .searchBook, keyWord: keyword, pageIndex: page)
        let (output, report) = try await perform(config, source: source, normalized: normalized, params: params, requestURL: nil)
        return (books(from: output.value, source: source, normalized: normalized), report)
    }

    /// 搜索联想词（`relatedWord`）。白皮书 §4：结果是字符串数组，或 `{title}` 字典数组，
    /// 也可能包在 `list` 里；统一成去掉空白、去重后的字符串。
    func relatedWords(
        source: XBSSource,
        normalized: NormalizedBookSource,
        keyword: String
    ) async throws -> [String] {
        guard let config = source.action(.relatedWord) else { throw XBSKernelError.actionMissing("联想词") }
        let params = XBSParserParams(actionID: .relatedWord, keyWord: keyword, pageIndex: 1)
        let (output, _) = try await perform(config, source: source, normalized: normalized, params: params, requestURL: nil, pageLimit: 1)
        return Self.relatedWords(from: output.value)
    }

    static func relatedWords(from value: Any?) -> [String] {
        let items = (value as? [Any]) ?? ((value as? [String: Any])?["list"] as? [Any]) ?? []
        var seen = Set<String>()
        return items.compactMap { item -> String? in
            let raw = (item as? String) ?? ((item as? [String: Any])?["title"]).map(XBSRuleEvaluator.stringValue)
            guard let word = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !word.isEmpty,
                  word.count <= 100, seen.insert(word).inserted else { return nil }
            return word
        }
    }

    func bookWorld(
        source: XBSSource,
        normalized: NormalizedBookSource,
        category: String,
        filterValue: String?,
        filters: [String: String],
        page: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        guard let config = source.categories(of: .bookWorld)[category] else { throw XBSKernelError.actionMissing("分类「\(category)」") }
        var params = XBSParserParams(actionID: .bookWorld, filter: filterValue, pageIndex: page)
        params.extra["filters"] = filters
        let (outcome, baseReport) = try await performOutcome(config, source: source, normalized: normalized, params: params, requestURL: nil)
        return mapBookWorld(outcome: outcome, config: config, source: source, normalized: normalized, baseReport: baseReport)
    }

    // MARK: - 详情

    func bookDetail(
        source: XBSSource,
        normalized: NormalizedBookSource,
        inputURL: String,
        book: [String: String]
    ) async throws -> (BookDetailModel, SourceRunReport) {
        var info = queryInfo(alias: normalized.alias, detailURL: inputURL, book: book)
        if let config = source.action(.bookDetail),
           XBSResponseParser.hasFieldRules(config) || config.jsParser != nil
            || (config.usesLegacyJavaScript && config.raw["validConfig"] != nil) {
            let params = XBSParserParams(actionID: .bookDetail, queryInfo: info)
            let (output, report) = try await perform(config, source: source, normalized: normalized, params: params, requestURL: inputURL)
            // 详情结果合并进整本书的字典（formatCallBackResponse 已删掉书名与作者，不会覆盖搜索结果里的）。
            info.merge(output.value as? [String: Any] ?? [:]) { $1 }
            bookInfo.save(info, alias: normalized.alias, detailURL: inputURL)
            return (detailModel(info, book: book, inputURL: inputURL, normalized: normalized), report)
        }
        // 详情没配任何规则：不发请求，用搜索结果（官方此时详情页同样只有搜索带来的信息）。
        bookInfo.save(info, alias: normalized.alias, detailURL: inputURL)
        let report = SourceRunReport(
            sourceID: normalized.alias, sourceName: normalized.sourceName, actionID: XBSActionID.bookDetail.rawValue,
            success: true, runtimeEngine: Self.runtimeEngine, requestURL: inputURL, message: "详情未配置规则，沿用搜索结果",
            elapsedMs: 0
        )
        return (detailModel(info, book: book, inputURL: inputURL, normalized: normalized), report)
    }

    // MARK: - 目录

    func chapterList(
        source: XBSSource,
        normalized: NormalizedBookSource,
        inputURL: String,
        book: [String: String]
    ) async throws -> ([ChapterItem], SourceRunReport) {
        guard let config = source.action(.chapterList), config.raw["validConfig"] != nil else {
            throw XBSKernelError.chapterConfigurationMissing(site: normalized.alias, action: "章节列表")
        }
        let info = queryInfo(alias: normalized.alias, detailURL: inputURL, book: book)
        let detailURL = Self.text(info["detailUrl"])
        let params = XBSParserParams(actionID: .chapterList, queryInfo: info)
        let (output, report) = try await perform(config, source: source, normalized: normalized, params: params, requestURL: inputURL)
        let list = (output.value as? [String: Any])?["list"] as? [Any] ?? []
        let legacyBookKey = source.action(.chapterContent)?.hasLegacyJavaScriptRequest == true
            ? XBSDigest.md5(normalized.alias + "\n" + inputURL) : nil
        var chapters: [ChapterItem] = []
        var idOccurrences: [String: Int] = [:]
        for case let item as [String: Any] in list {
            let title = XBSKernelService.text(item["title"]) ?? ""
            guard !title.isEmpty else { continue }
            let url = XBSKernelService.text(item["url"]) ?? XBSKernelService.text(item["detailUrl"]) ?? ""
            let index = chapters.count
            var variables = Self.chapterVariables(item, preserveAll: legacyBookKey != nil)
            // The rule explicitly chose the book or catalog page as a chapter.
            if !url.isEmpty, url == inputURL || url == detailURL {
                variables[Self.catalogPageChapterKey] = "1"
            }
            // 2.56.1 按目录行选择章节。旧式正文脚本也能仅凭标题或自定义字段构造请求。
            var readerURL = url
            if url.isEmpty, let legacyBookKey {
                let identity = Self.text(item["id"]) ?? Self.text(item["cid"]) ?? Self.text(item["chapterId"])
                    ?? variables[Self.chapterInfoKey] ?? title
                let key = XBSDigest.md5(identity)
                let occurrence = idOccurrences[key, default: 0] + 1
                idOccurrences[key] = occurrence
                // 有些源第二页原样重复上一页。保留原目录的顺序，每行仍可单独打开。
                readerURL = "xbs-chapter://\(legacyBookKey)/\(key)" + (occurrence == 1 ? "" : "-\(occurrence)")
            }
            chapters.append(ChapterItem(
                sourceID: normalized.alias,
                title: title,
                url: readerURL.isEmpty ? "\(inputURL)#volume-\(index)" : readerURL,
                baseUrl: output.finalURL,
                detailUrl: XBSKernelService.text(item["detailUrl"]),
                bookUrl: inputURL,
                index: index,
                isVolume: readerURL.isEmpty,
                ruleVariables: variables
            ))
        }
        return (chapters, report)
    }

    // MARK: - 正文

    func chapterContent(
        source: XBSSource,
        normalized: NormalizedBookSource,
        inputURL: String,
        chapterTitle: String?,
        maxPageCount: Int,
        book: [String: String],
        chapterVariables: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        guard let config = source.action(.chapterContent), config.raw["validConfig"] != nil else {
            throw XBSKernelError.chapterConfigurationMissing(site: normalized.alias, action: "章节内容")
        }
        let chapterInfo = chapterVariables[Self.chapterInfoKey]
            .flatMap { $0.data(using: .utf8) }
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        var info = chapterInfo ?? [:]
        if !config.usesLegacyJavaScript || chapterInfo == nil {
            info["url"] = inputURL
        }
        if info["title"] == nil, let chapterTitle { info["title"] = chapterTitle }
        let params = XBSParserParams(actionID: .chapterContent, queryInfo: info)
        let (output, report) = try await perform(config, source: source, normalized: normalized, params: params,
                                                 requestURL: inputURL, pageLimit: maxPageCount > 0 ? maxPageCount : nil)
        var dict = output.value as? [String: Any] ?? [:]
        var raw = XBSKernelService.text(dict["content"]) ?? ""
        if source.sourceType == "comic" {
            raw = Self.comicContent(dict["content"] as? String ?? raw,
                                    baseURL: output.finalURL ?? inputURL, sourceURL: source.sourceUrl)
        } else if source.sourceType == "video" {
            // 视频源的 JSParser 不返回 content，而是把媒体地址放在 url/httpHeaders 键里
            // （对应原版 VideoReadPlayerCon.lpNetWorkDelegateQueryFinish: 直接消费结果字典的行为）。
            // 把整个结果字典 JSON 化后交出，ResolveVideoStreamUseCase 再经 XBSMediaContent.video() 解析。
            // 若 url 是 iframe/player 页而不是媒体地址，按书源声明的 mediaResolver / webViewFollow
            // 在同一 Cookie 分区里再加载一次，取最终媒体地址。
            if let pageURL = dict["url"] as? String, !pageURL.isEmpty, !XBSMediaContent.isMediaURL(pageURL) {
                let resolver = output.mediaResolver
                    ?? XBSMediaResolverOptions.resolve(requestInfo: nil, config: config, source: source)
                if let resolver {
                    let headers: [String: String]
                    if let configuredHeaders = config.setting("httpHeaders") {
                        headers = XBSValue.headers(configuredHeaders.foundationValue)
                    } else {
                        headers = source.httpHeaders
                    }
                    dict["url"] = try await followMediaResolver(
                        resolver,
                        pageURL: pageURL,
                        referer: inputURL,
                        headers: headers,
                        cookieOwnerKey: XBSSourcePartition.cookieKey(
                            sourceUrl: normalized.sourceUrl, alias: normalized.alias
                        )
                    )
                }
            }
            if raw.isEmpty, let url = dict["url"] as? String, !url.isEmpty {
                raw = (JSONSerialization.isValidJSONObject(dict)
                    ? (try? JSONSerialization.data(withJSONObject: dict)).flatMap { String(data: $0, encoding: .utf8) }
                    : nil) ?? url
            }
        }
        // 文字源的净化规则与其它链路一致；漫画、有声、视频源的正文是标签或地址，原样交出。
        let clean = source.sourceType == "text" ? LegadoContentPostProcessor.applyGlobalReplaceRules(raw) : raw
        let model = ChapterContentModel(
            sourceID: normalized.alias,
            title: XBSKernelService.text(dict["title"]) ?? chapterTitle,
            rawContent: raw,
            cleanContent: clean,
            nextPageUrl: nil,
            finalURL: output.finalURL ?? inputURL
        )
        return (model, report)
    }

    /// 用现有 WebView 基础设施加载一次 player 页；只允许一层，失败必须报明确错误。
    private func followMediaResolver(
        _ options: XBSMediaResolverOptions,
        pageURL: String,
        referer: String,
        headers: [String: String],
        cookieOwnerKey: String
    ) async throws -> String {
        try Task.checkCancellation()
        guard let webView = transport.webView else {
            throw XBSKernelError.mediaResolverFailed(pageURL: pageURL, reason: "没有可用的 WebView")
        }
        let targetURL = XBSMediaResolver.resolvedURL(pageURL, base: referer)
        var requestHeaders = headers
        if !requestHeaders.keys.contains(where: { $0.caseInsensitiveCompare("Referer") == .orderedSame }),
           let refererURL = URL(string: referer),
           ["http", "https"].contains(refererURL.scheme?.lowercased() ?? "") {
            requestHeaders["Referer"] = referer
        }
        let request = XBSWebViewRequest(
            url: targetURL,
            postFields: nil,
            postCharset: "UTF-8",
            headers: requestHeaders,
            options: options.webViewOptions,
            forbidCookie: false,
            cookieOwnerKey: cookieOwnerKey
        )
        do {
            let response = try await webView.load(request)
            return try XBSMediaResolver.mediaURL(from: response, options: options, pageURL: targetURL)
        } catch let error as CancellationError {
            throw error
        } catch {
            var reason = error.localizedDescription
            if let urlError = error as? URLError, urlError.code == .timedOut {
                reason = "WebView 加载超时"
            }
            throw XBSKernelError.mediaResolverFailed(pageURL: targetURL, reason: reason)
        }
    }

    /// Distinguishes native, already formatted pages from old cached chapter output.
    static let comicManifestMarker = "<!--xbs-comic-pages-v2-->"

    static func comicContent(_ raw: String, baseURL: String, sourceURL: String) -> String {
        let base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? sourceURL : baseURL
        let html = XBSMediaContent.comicHTML(from: raw, host: base, syntax: .nativeXBS) ?? ""
        return comicManifestMarker + html
    }

    // MARK: - 执行

    static let runtimeEngine = "xbs"

    func perform(
        _ config: XBSActionConfig,
        source: XBSSource,
        normalized: NormalizedBookSource,
        params: XBSParserParams,
        requestURL: String?,
        pageLimit: Int? = nil
    ) async throws -> (XBSActionOutput, SourceRunReport) {
        let (outcome, report) = try await performOutcome(
            config,
            source: source,
            normalized: normalized,
            params: params,
            requestURL: requestURL,
            pageLimit: pageLimit
        )
        guard let output = outcome.output else {
            throw XBSActionError.invalidResponse(outcome.invalidResponseReason ?? "没有返回数据")
        }
        return (output, report)
    }

    private func performOutcome(
        _ config: XBSActionConfig,
        source: XBSSource,
        normalized: NormalizedBookSource,
        params: XBSParserParams,
        requestURL: String?,
        pageLimit: Int? = nil
    ) async throws -> (XBSActionOutcome, SourceRunReport) {
        let started = Date()
        let owner = XBSSourcePartition.cookieKey(sourceUrl: normalized.sourceUrl, alias: normalized.alias)
        let group = scriptSharing.group(for: source, alias: normalized.alias)
        let copy = scriptSharing.anonymousCopy(for: source, alias: normalized.alias)
        let preferences = copy?.readingPreferences(in: scriptSharing.preferenceStore)
            ?? scriptSharing.readingPreferences(for: source, alias: normalized.alias)
        let privateRoot = XBSSourcePartition.fileRoot(under: fileRoot, alias: normalized.alias)
        let privateNamespace = XBSSourcePartition.namespace(alias: normalized.alias)
        let sourceRoot = group.map { fileRoot.appendingPathComponent("trusted-sites").appendingPathComponent($0) } ?? privateRoot
        let anonymousSession = copy.flatMap { copy in
            preferences.map { XBSAnonymousScriptSession(copy: copy, preferences: $0, values: scriptSharing.anonymousScriptValues,
                                                        fileRoot: sourceRoot, config: config) }
        }
        let tool = XBSNativeTool(
            cookies: XBSSourceCookieReader(owner: CookieOwner(sourceKey: owner), sourceURL: source.sourceUrl,
                                           manager: cookieManager, readingPreferences: preferences),
            cacheNamespace: group.map { "trusted-site." + $0 + "." } ?? privateNamespace,
            fileRoot: sourceRoot,
            privateSource: group == nil ? nil : (privateNamespace, privateRoot), anonymousSession: anonymousSession
        )
        let session = try engine.makeSession(nativeTool: tool)
        defer { session.close() }
        var sourceTransport = transport
        sourceTransport.readingPreferences = preferences
        sourceTransport.copyCacheGrant = scriptSharing.copyCache(for: source, alias: normalized.alias)
        sourceTransport.anonymousCopy = copy
        let pipeline = XBSActionPipeline(transport: sourceTransport, cookieOwnerKey: owner, fileRoot: sourceRoot,
                                         anonymousSession: anonymousSession)
        let outcome = try await pipeline.runOutcome(config: config, source: source, params: params, js: session, pageLimit: pageLimit)
        var messageParts = ["pages=\(outcome.diagnostics.pages)"]
        if config.actionID == .chapterList, outcome.diagnostics.stoppedAtPageLimit {
            messageParts.append("partial=page-cap")
        }
        if let fieldError = outcome.diagnostics.firstFieldError {
            messageParts.append("fieldError=\(fieldError.ruleKey):\(fieldError.message)")
        }
        let finalURL = outcome.output?.finalURL ?? outcome.diagnostics.finalURL
        var report = SourceRunReport(
            sourceID: normalized.alias,
            sourceName: normalized.sourceName,
            actionID: config.actionID.rawValue,
            success: true,
            runtimeEngine: Self.runtimeEngine,
            // 搜索、发现没有输入地址，用实际请求到的地址，诊断信息才有东西可看。
            requestURL: requestURL ?? finalURL,
            finalResponseURL: finalURL,
            message: messageParts.joined(separator: " "),
            elapsedMs: Int(Date().timeIntervalSince(started) * 1000)
        )
        report.responseStatusCode = outcome.diagnostics.statusCode
        return (outcome, report)
    }

    // MARK: - 映射

    private struct MappedBookList {
        let items: [SearchBookItem]
        let rawListCount: Int
        let parsedNameCount: Int
        let parsedDetailURLCount: Int
        let fallbackDetailURLCount: Int
        let droppedNodeCount: Int
    }

    /// 搜索、发现的列表项。详情地址缺省时依次用 `bookId`、`url`、`id`（FullBook 至少要有 bookId 或 detailUrl，§4.4.2）。
    func books(from value: Any, source: XBSSource, normalized: NormalizedBookSource) -> [SearchBookItem] {
        mapBooks(from: value, source: source, normalized: normalized).items
    }

    private func mapBooks(from value: Any?, source: XBSSource, normalized: NormalizedBookSource) -> MappedBookList {
        let list = (value as? [String: Any])?["list"] as? [Any] ?? []
        var parsedNameCount = 0
        var parsedDetailURLCount = 0
        var fallbackDetailURLCount = 0
        var droppedNodeCount = 0
        let items = list.compactMap { element -> SearchBookItem? in
            guard let item = element as? [String: Any],
                  let name = Self.text(item["bookName"]) else {
                droppedNodeCount += 1
                return nil
            }
            parsedNameCount += 1
            let detail: String
            if let explicit = Self.text(item["detailUrl"]) {
                parsedDetailURLCount += 1
                detail = explicit
            } else if let fallback = Self.text(item["bookId"]) ?? Self.text(item["url"]) ?? Self.text(item["id"]) {
                fallbackDetailURLCount += 1
                detail = fallback
            } else {
                droppedNodeCount += 1
                return nil
            }
            bookInfo.remember(item, alias: normalized.alias, detailURL: detail)
            return SearchBookItem(
                sourceID: normalized.alias,
                sourceName: normalized.sourceName,
                sourceType: source.sourceType,
                weight: normalized.weight,
                bookName: name,
                author: Self.text(item["author"]),
                detailUrl: detail,
                url: Self.text(item["url"]),
                cover: Self.text(item["cover"]),
                desc: Self.text(item["desc"]),
                category: Self.text(item["cat"]),
                status: Self.status(item["status"]),
                lastChapterTitle: Self.text(item["lastChapterTitle"]),
                wordCount: Self.text(item["wordCount"])
            )
        }
        return MappedBookList(
            items: items,
            rawListCount: list.count,
            parsedNameCount: parsedNameCount,
            parsedDetailURLCount: parsedDetailURLCount,
            fallbackDetailURLCount: fallbackDetailURLCount,
            droppedNodeCount: droppedNodeCount
        )
    }

    private func mapBookWorld(
        outcome: XBSActionOutcome,
        config: XBSActionConfig,
        source: XBSSource,
        normalized: NormalizedBookSource,
        baseReport: SourceRunReport
    ) -> ([SearchBookItem], SourceRunReport) {
        let mapped = mapBooks(from: outcome.output?.value, source: source, normalized: normalized)
        let nodesCount = max(outcome.diagnostics.rawListNodes, mapped.rawListCount)
        let droppedCount = mapped.items.isEmpty
            ? max(mapped.droppedNodeCount, nodesCount)
            : mapped.droppedNodeCount
        let apiMessage = mapped.items.isEmpty ? Self.apiRejectionMessage(from: outcome.diagnostics.lastResponseText) : nil
        let failureKind = Self.bookWorldParseFailureKind(
            itemsCount: mapped.items.count,
            nodesCount: nodesCount,
            listRule: config.rule("list"),
            responseText: outcome.diagnostics.lastResponseText,
            apiMessage: apiMessage
        )
        let diagnostics = BookWorldParseDiagnostics(
            authenticationRejected: baseReport.responseStatusCode == 401 || (mapped.items.isEmpty && BookWorldParseDiagnostics.requiresLogin(outcome.diagnostics.lastResponseText)),
            parseFailureKind: failureKind,
            nodes: nodesCount,
            parsedNameCount: mapped.parsedNameCount,
            parsedDetailURLCount: mapped.parsedDetailURLCount,
            fallbackDetailURLCount: mapped.fallbackDetailURLCount,
            droppedNodeCount: droppedCount,
            items: mapped.items.count,
            ruleSource: "xbs.bookWorld"
        )

        var messageParts = ["pages=\(outcome.diagnostics.pages)"]
        if mapped.items.isEmpty || droppedCount > 0 || outcome.diagnostics.firstFieldError != nil {
            messageParts.append("nodes=\(nodesCount)")
            messageParts.append("name=\(mapped.parsedNameCount)")
            messageParts.append("detailURL=\(mapped.parsedDetailURLCount + mapped.fallbackDetailURLCount)")
            messageParts.append("dropped=\(droppedCount)")
            messageParts.append("failureKind=\(failureKind?.rawValue ?? "none")")
            if let fieldError = outcome.diagnostics.firstFieldError {
                messageParts.append("fieldError=\(fieldError.ruleKey):\(fieldError.message)")
            }
            if let apiMessage {
                messageParts.append("apiMessage=\(apiMessage)")
            } else if mapped.items.isEmpty, let reason = outcome.invalidResponseReason {
                messageParts.append("reason=\(reason)")
            }
        }

        let report = SourceRunReport(
            sourceID: baseReport.sourceID,
            sourceName: baseReport.sourceName,
            actionID: baseReport.actionID,
            success: baseReport.success,
            runtimeEngine: baseReport.runtimeEngine,
            requestURL: baseReport.requestURL,
            executedRequestURL: baseReport.executedRequestURL,
            finalResponseURL: baseReport.finalResponseURL,
            attemptedRequestURLs: baseReport.attemptedRequestURLs,
            resolvedSourceAlias: baseReport.resolvedSourceAlias,
            message: messageParts.joined(separator: " "),
            elapsedMs: baseReport.elapsedMs,
            bookWorldParseDiagnostics: diagnostics
        )
        return (mapped.items, report)
    }

    private static func bookWorldParseFailureKind(
        itemsCount: Int,
        nodesCount: Int,
        listRule: String?,
        responseText: String?,
        apiMessage: String?
    ) -> BookWorldParseFailureKind? {
        guard itemsCount == 0 else { return nil }
        if apiMessage != nil { return .apiRejected }
        if nodesCount == 0 {
            if containsJSONRule(listRule) || looksLikeJSON(responseText) {
                return .jsonRuleMismatch
            }
            if containsLikelyXPathPredicate(listRule) {
                return .invalidXPathPredicate
            }
            return .emptyNodes
        }
        return .unsupportedRule
    }

    private static func apiRejectionMessage(from responseText: String?) -> String? {
        guard let data = responseText?.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }
        let statusCode: Int?
        if let number = object["code"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            statusCode = number.intValue
        } else if let text = object["code"] as? String {
            statusCode = Int(text.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            statusCode = nil
        }
        guard let statusCode, statusCode != 0, statusCode != 200 else { return nil }
        let hasEmptyData = object["data"] == nil
            || object["data"] is NSNull
            || (object["data"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
        guard hasEmptyData,
              let rawMessage = (object["msg"] ?? object["message"] ?? object["error"]) as? String else {
            return nil
        }
        let sanitized = rawMessage
            .components(separatedBy: .newlines)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return sanitized.isEmpty ? nil : String(sanitized.prefix(160))
    }

    private static func containsJSONRule(_ rule: String?) -> Bool {
        let normalized = rule?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !normalized.isEmpty else { return false }
        return normalized.hasPrefix("$") || normalized.contains("$.") || normalized.contains("$[")
    }

    private static func looksLikeJSON(_ text: String?) -> Bool {
        guard let first = text?.trimmingCharacters(in: .whitespacesAndNewlines).first else { return false }
        return first == "{" || first == "["
    }

    private static func containsLikelyXPathPredicate(_ rule: String?) -> Bool {
        let normalized = rule?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !normalized.isEmpty else { return false }
        return normalized.contains("//") && normalized.contains("[") && normalized.contains("]")
    }

    private func detailModel(
        _ info: [String: Any],
        book: [String: String],
        inputURL: String,
        normalized: NormalizedBookSource
    ) -> BookDetailModel {
        let name = Self.text(info["bookName"]) ?? book["bookName"] ?? book["name"]
        return BookDetailModel(
            sourceID: normalized.alias,
            sourceName: normalized.sourceName,
            title: name ?? "未命名书籍",
            bookName: name,
            author: Self.text(info["author"]) ?? book["author"],
            cover: Self.text(info["cover"]) ?? book["coverUrl"] ?? book["cover"],
            desc: Self.text(info["desc"]) ?? book["intro"],
            category: Self.text(info["cat"]) ?? book["kind"],
            status: Self.status(info["status"]),
            lastChapterTitle: Self.text(info["lastChapterTitle"]) ?? book["latestChapterTitle"],
            updateTime: Self.text(info["updateTime"]),
            // 香色的目录请求读 `queryInfo.detailUrl`，目录地址就是详情地址。
            chapterListUrl: inputURL,
            url: inputURL
        )
    }

    /// 存过的整本书字典；没有（比如从书架打开、缓存被清）就用书籍上下文拼一份，详情地址总是当前这个。
    func queryInfo(alias: String, detailURL: String, book: [String: String]) -> [String: Any] {
        var info = bookInfo.info(alias: alias, detailURL: detailURL) ?? [:]
        func fill(_ key: String, _ value: String?) {
            if info[key] == nil, let value, !value.isEmpty { info[key] = value }
        }
        fill("bookName", book["bookName"] ?? book["name"])
        fill("author", book["author"])
        fill("cover", book["coverUrl"] ?? book["cover"])
        fill("desc", book["intro"])
        if Self.text(info["detailUrl"]) == nil { info["detailUrl"] = detailURL }
        return info
    }

    /// 保存给正文的 queryInfo。旧式 JS 还能区分原始章节是否有 url 键。
    static func chapterVariables(_ item: [String: Any], preserveAll: Bool = false) -> [String: String] {
        guard preserveAll || item.keys.contains(where: { !["title", "url"].contains($0) }),
              let data = XBSBookInfoStore.encode(item),
              let json = String(data: data, encoding: .utf8) else { return [:] }
        return [chapterInfoKey: json]
    }

    /// 非空文本；数字转成文本。
    static func text(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        let text = XBSRuleEvaluator.stringValue(value).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// 接口常把连载状态写成 0 / 1（`domModelKeyInfo.status`，§11.3 第 15 条）。
    static func status(_ value: Any?) -> String? {
        switch text(value) {
        case "0": return "连载"
        case "1": return "完本"
        case let other: return other
        }
    }
}
