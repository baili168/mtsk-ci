import Foundation
import XCTest
@testable import mtsk

/// Offline fixtures for the optional one-level XBS video resolver. The WebView stub stands in
/// for WKWebView: it returns what `webViewJs` would have produced on the outer page, then what
/// the player page would produce (or the sniff failure).
@MainActor
final class XBSMediaResolverTests: XCTestCase {
    private let sourceURL = "https://www.bmmdmm.com"
    private let chapterPageURL = "https://www.bmmdmm.com/play/467461-0-0.html"
    private let iframeURL = "https://player.example/embed/467461"
    private let mediaURL = "https://cdn.example/index.m3u8"

    private let outerHTML = """
    <!doctype html>
    <html><body><iframe id="hm_playfram" src="https://player.example/embed/467461"></iframe></body></html>
    """
    private let playerHTML = """
    <!doctype html>
    <html><body><video controls src="https://cdn.example/index.m3u8"></video></body></html>
    """

    // MARK: - Kernel behaviour

    func testOuterPlayerPageFollowReturnsMediaURL() async throws {
        let alias = "media-resolver-\(UUID().uuidString)"
        let iframe = try Self.source(in: outerHTML, tag: "iframe")
        let playerMedia = try Self.source(in: playerHTML, tag: "video")
        XCTAssertEqual(iframe, iframeURL)
        XCTAssertEqual(playerMedia, mediaURL)

        let source = try makeSource(chapterContent: [
            "parserID": "DOM",
            "validConfig": "1",
            "webView": "",
            "webViewJs": "document.querySelector('iframe').src",
            "webViewJsDelay": 0,
            "JSParser": "return {url: result, httpHeaders: {'User-Agent': 'fixture-ua'}};",
            "mediaResolver": [
                "webViewJs": "document.querySelector('video').src",
                "webViewJsDelay": "2",
                "webViewSniff": true,
                "maxDepth": 9
            ]
        ])
        let webView = ScriptedWebViewLoader()
        webView.outcomes = [
            .response(XBSWebViewResponse(data: Data(iframe.utf8), finalURL: chapterPageURL)),
            .response(XBSWebViewResponse(data: Data(playerMedia.utf8), finalURL: iframe))
        ]
        let kernel = makeKernel(webView: webView)
        defer { removeCache(kernel.cacheDirectory) }

        let (content, _) = try await kernel.service.chapterContent(
            source: source,
            normalized: makeNormalized(alias: alias),
            inputURL: chapterPageURL,
            chapterTitle: "第1集",
            maxPageCount: 1,
            book: [:],
            chapterVariables: [:]
        )

        let outerObject = try JSONSerialization.jsonObject(with: Data(content.rawContent.utf8))
        let payload = try XCTUnwrap(outerObject as? [String: Any])
        XCTAssertEqual(payload["url"] as? String, mediaURL)
        XCTAssertEqual((payload["httpHeaders"] as? [String: Any])?["User-Agent"] as? String, "fixture-ua")
        let video = try XCTUnwrap(XBSMediaContent.video(
            from: content.rawContent, host: chapterPageURL, syntax: .nativeXBS
        ))
        XCTAssertEqual(video.url, mediaURL)
        XCTAssertEqual(webView.requests.count, 2)
        XCTAssertEqual(webView.requests[0].url, chapterPageURL)
        XCTAssertEqual(webView.requests[1].url, iframe)

        let follow = webView.requests[1]
        XCTAssertEqual(
            follow.cookieOwnerKey,
            XBSSourcePartition.cookieKey(sourceUrl: sourceURL, alias: alias)
        )
        XCTAssertFalse(follow.forbidCookie)
        XCTAssertEqual(follow.options.script, "document.querySelector('video').src")
        XCTAssertNil(follow.options.sourceRegex)
        XCTAssertEqual(follow.options.scriptDelay, 2)
        XCTAssertTrue(follow.options.sniff)
        XCTAssertEqual(follow.options.contentRules ?? "", XBSWebViewOptions.defaultContentRules)
        XCTAssertEqual(follow.headers["Referer"], chapterPageURL)
        XCTAssertEqual(follow.headers["User-Agent"], "fixture-source-ua")
    }

    func testDirectMediaURLDoesNotFollow() async throws {
        let alias = "media-resolver-direct-\(UUID().uuidString)"
        let source = try makeSource(chapterContent: [
            "validConfig": "1",
            "webView": "",
            "webViewJs": "document.querySelector('video').src",
            "JSParser": "return {url: result};",
            "mediaResolver": [
                "sourceRegex": "\\.m3u8(\\?|$)"
            ]
        ])
        let webView = ScriptedWebViewLoader()
        webView.outcomes = [
            .response(XBSWebViewResponse(data: Data(mediaURL.utf8), finalURL: chapterPageURL))
        ]
        let kernel = makeKernel(webView: webView)
        defer { removeCache(kernel.cacheDirectory) }

        let (content, _) = try await kernel.service.chapterContent(
            source: source,
            normalized: makeNormalized(alias: alias),
            inputURL: chapterPageURL,
            chapterTitle: "第1集",
            maxPageCount: 1,
            book: [:],
            chapterVariables: [:]
        )

        let directObject = try JSONSerialization.jsonObject(with: Data(content.rawContent.utf8))
        let payload = try XCTUnwrap(directObject as? [String: Any])
        XCTAssertEqual(payload["url"] as? String, mediaURL)
        XCTAssertEqual(webView.requests.count, 1, "A direct m3u8 URL must not trigger a follow")
    }

    func testResolverFailureThrowsExplicitErrorWithoutReturningHTML() async throws {
        let alias = "media-resolver-failure-\(UUID().uuidString)"
        let source = try makeSource(chapterContent: [
            "validConfig": "1",
            "webView": "",
            "webViewJs": "document.querySelector('iframe').src",
            "JSParser": "return {url: result};",
            "mediaResolver": [
                "sourceRegex": "\\.m3u8(\\?|$)"
            ]
        ])
        let webView = ScriptedWebViewLoader()
        webView.outcomes = [
            .response(XBSWebViewResponse(data: Data(iframeURL.utf8), finalURL: chapterPageURL)),
            .failure(XBSWebViewError.sniffMissed)
        ]
        let kernel = makeKernel(webView: webView)
        defer { removeCache(kernel.cacheDirectory) }

        do {
            _ = try await kernel.service.chapterContent(
                source: source,
                normalized: makeNormalized(alias: alias),
                inputURL: chapterPageURL,
                chapterTitle: "第1集",
                maxPageCount: 1,
                book: [:],
                chapterVariables: [:]
            )
            XCTFail("A failed follow-up must throw instead of returning the player HTML")
        } catch let error as XBSKernelError {
            guard case .mediaResolverFailed(let pageURL, let reason) = error else {
                return XCTFail("Unexpected kernel error: \(error)")
            }
            XCTAssertEqual(pageURL, iframeURL)
            XCTAssertTrue(reason.contains("嗅探"), reason)
        }
        XCTAssertEqual(webView.requests.count, 2)
    }

    // MARK: - Option parsing and URL selection

    func testResolverOptionsFromMoreKeysClampDepthAndStripRegexDelimiters() throws {
        let source = try makeSource(chapterContent: [
            "validConfig": "1",
            "moreKeys": [
                "mediaResolver": [
                    "webViewJs": "document.querySelector('video').src",
                    "sourceRegex": "/\\.m3u8(\\?|$)/",
                    "webViewJsDelay": "5",
                    "webViewSniff": true,
                    "maxDepth": 9
                ]
            ]
        ])
        let config = try XCTUnwrap(source.action(.chapterContent))
        let options = try XCTUnwrap(XBSMediaResolverOptions.resolve(requestInfo: nil, config: config, source: source))
        XCTAssertEqual(options.script, "document.querySelector('video').src")
        XCTAssertEqual(options.sourceRegex, "\\.m3u8(\\?|$)")
        XCTAssertEqual(options.scriptDelay, 5)
        XCTAssertTrue(options.sniff)
        XCTAssertEqual(options.maxDepth, 1)
        XCTAssertEqual(options.webViewOptions.contentRules ?? "", XBSWebViewOptions.defaultContentRules)
    }

    func testRequestInfoFollowWinsOverActionResolver() throws {
        let source = try makeSource(chapterContent: [
            "validConfig": "1",
            "mediaResolver": ["webViewJs": "from-action"]
        ])
        let config = try XCTUnwrap(source.action(.chapterContent))
        let options = try XCTUnwrap(XBSMediaResolverOptions.resolve(
            requestInfo: ["webViewFollow": ["webViewJs": "from-request-info"]],
            config: config,
            source: source
        ))
        XCTAssertEqual(options.script, "from-request-info")
    }

    func testSourceLevelWebViewFollowIsAccepted() throws {
        let source = try makeSource(
            chapterContent: ["validConfig": "1"],
            extra: ["webViewFollow": ["webViewJs": "from-source"]]
        )
        let config = try XCTUnwrap(source.action(.chapterContent))
        let options = try XCTUnwrap(XBSMediaResolverOptions.resolve(requestInfo: nil, config: config, source: source))
        XCTAssertEqual(options.script, "from-source")
    }

    func testPreparedRequestCarriesRequestInfoResolver() throws {
        let source = try makeSource(chapterContent: ["validConfig": "1"])
        let config = try XCTUnwrap(source.action(.chapterContent))
        let prepared = try XBSRequest.prepare(
            .dictionary([
                "url": "https://cdn.example/player.html",
                "mediaResolver": ["webViewJs": "from-prepare"]
            ]),
            config: config,
            source: source
        )
        guard case .fetch(let request) = prepared else {
            return XCTFail("Expected a fetch request")
        }
        XCTAssertEqual(request.mediaResolver?.script, "from-prepare")
    }

    func testScriptJSONResultSelectsURLAndHTMLIsRejected() throws {
        let options = XBSMediaResolverOptions(script: "document.querySelector('video').src", sourceRegex: nil)
        let data = Data(#"{"url":"https://cdn.example/index.m3u8"}"#.utf8)
        XCTAssertEqual(
            try XBSMediaResolver.mediaURL(from: data, options: options, pageURL: iframeURL),
            mediaURL
        )
        let sniffOptions = XBSMediaResolverOptions(sourceRegex: "\\.m3u8(\\?|$)")
        let sniffed = XBSWebViewResponse(
            data: Data(mediaURL.utf8), finalURL: iframeURL, isSniffMatch: true
        )
        XCTAssertEqual(
            try XBSMediaResolver.mediaURL(from: sniffed, options: sniffOptions, pageURL: iframeURL),
            mediaURL
        )
        let scriptFallback = XBSWebViewResponse(
            data: Data(#"{"url":"https://cdn.example/index.m3u8"}"#.utf8),
            finalURL: iframeURL,
            isSniffMatch: false
        )
        XCTAssertEqual(
            try XBSMediaResolver.mediaURL(from: scriptFallback, options: sniffOptions, pageURL: iframeURL),
            mediaURL
        )
        XCTAssertTrue(XBSMediaContent.isMediaURL("https://cdn.example/index.m3u8?auth_key=1"))
        XCTAssertFalse(XBSMediaContent.isMediaURL(iframeURL))
        XCTAssertThrowsError(
            try XBSMediaResolver.mediaURL(from: Data(), options: options, pageURL: iframeURL)
        ) { error in
            guard let resolverError = error as? XBSMediaResolverError else {
                return XCTFail("Expected an empty-result error, got \(error)")
            }
            XCTAssertEqual(resolverError, XBSMediaResolverError.emptyResult)
        }
        XCTAssertThrowsError(
            try XBSMediaResolver.mediaURL(from: Data(playerHTML.utf8), options: options, pageURL: iframeURL)
        ) { error in
            guard let resolverError = error as? XBSMediaResolverError,
                  case .nonMediaURL = resolverError else {
                return XCTFail("Expected a non-media error, got \(error)")
            }
        }
    }

    // MARK: - Helpers

    private struct KernelFixture {
        let service: XBSKernelService
        let cacheDirectory: URL
    }

    private func makeKernel(webView: XBSWebViewLoading) -> KernelFixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("xbs-media-resolver-\(UUID().uuidString)", isDirectory: true)
        let cache = XBSResponseCache(directory: directory)
        let transport = XBSTransport(loader: FailingHTTPLoader(), cache: cache, webView: webView)
        return KernelFixture(service: XBSKernelService(transport: transport), cacheDirectory: directory)
    }

    private func removeCache(_ directory: URL) {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeSource(chapterContent: [String: Any], extra: [String: Any] = [:]) throws -> XBSSource {
        var object: [String: Any] = [
            "sourceName": "XBS media resolver fixture",
            "sourceUrl": sourceURL,
            "sourceType": "video",
            "httpHeaders": ["User-Agent": "fixture-source-ua"],
            "chapterContent": chapterContent
        ]
        object.merge(extra) { _, new in new }
        let data = try JSONSerialization.data(withJSONObject: object)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        return try XCTUnwrap(XBSSource(rawJSON: json))
    }

    private func makeNormalized(alias: String) -> NormalizedBookSource {
        let empty = NormalizedSourceAction(
            actionID: "chapterContent",
            parserID: "DOM",
            host: sourceURL,
            httpHeaders: [:],
            validConfig: "1",
            responseFormatType: "",
            responseDecryptType: nil,
            jsParser: nil,
            requestInfo: "",
            list: nil,
            bookName: nil,
            title: nil,
            detailUrl: nil,
            url: nil,
            author: nil,
            cover: nil,
            desc: nil,
            cat: nil,
            status: nil,
            lastChapterTitle: nil,
            updateTime: nil,
            chapterListUrl: nil,
            content: nil,
            nextPageUrl: nil,
            moreKeys: [:]
        )
        return NormalizedBookSource(
            alias: alias,
            sourceName: "XBS media resolver fixture",
            sourceUrl: sourceURL,
            sourceType: "video",
            isEnabled: true,
            weight: 1,
            miniAppVersion: nil,
            lastModifyTime: nil,
            httpHeaders: [:],
            searchBook: empty,
            bookDetail: empty,
            chapterList: empty,
            chapterContent: empty,
            bookWorld: [:]
        )
    }

    private static func source(in html: String, tag: String) throws -> String {
        let pattern = "<\(tag)\\b[^>]*\\bsrc=\"([^\"]+)\""
        let regex = try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        let ns = html as NSString
        guard let match = regex.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)) else {
            throw NSError(domain: "XBSMediaResolverTests", code: 1)
        }
        return ns.substring(with: match.range(at: 1))
    }
}

private final class ScriptedWebViewLoader: XBSWebViewLoading, @unchecked Sendable {
    enum Outcome {
        case response(XBSWebViewResponse)
        case failure(Error)
    }

    var outcomes: [Outcome] = []
    private(set) var requests: [XBSWebViewRequest] = []

    @MainActor
    func load(_ request: XBSWebViewRequest) async throws -> XBSWebViewResponse {
        requests.append(request)
        guard !outcomes.isEmpty else { throw XBSWebViewError.noResult }
        switch outcomes.removeFirst() {
        case .response(let response): return response
        case .failure(let error): throw error
        }
    }
}

private struct FailingHTTPLoader: XBSHTTPLoading {
    func load(_ request: RequestDescriptor) async throws -> LoadedResponse {
        throw URLError(.unsupportedURL)
    }
}
