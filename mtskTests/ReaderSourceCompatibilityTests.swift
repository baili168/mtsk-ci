import XCTest
@testable import mtsk

final class ReaderSourceCompatibilityTests: XCTestCase {
    func testCommentedSearchAndDiscoveryParsersReceiveTheRawResponse() throws {
        let source = try XCTUnwrap(XBSSource(raw: ["sourceName": .string("fixture"), "sourceUrl": .string("https://example.org")]))
        let session = try XBSJSEngine.shared.makeSession()
        defer { session.close() }
        for action in [XBSActionID.searchBook, .bookWorld] {
            let parser = """
            /* 示例列表 🌙
               第二行 */
            // 注释含 functionName 也不能被当作入口
            function functionName(config, params, result) {
                var book = JSON.parse(result).items[0];
                return {list:[{bookName:book.title, detailUrl:book.id}]};
            }
            """
            let config = XBSActionConfig(actionID: action, raw: ["parserID": .string("DOM"),
                "validConfig": .string(""), "JSParser": .string(parser), "requestInfo": .string("@js: return {response: 'ok'};")])
            let params = XBSParserParams(actionID: action, keyWord: "样书", pageIndex: 1)
            _ = try XBSRequestBuilder.prepare(config: config, source: source, params: params, js: session)
            let context = XBSRuleContext(actionID: action.rawValue, config: [:], params: params.dictionary,
                                         removeHtmlRegex: nil, js: session)
            let response = #"{"items":[{"title":"样书","id":"123456789123456789"}]}"#
            let parsed = try XBSResponseParser.parse(response, config: config, context: context)
            let result = try XBSActionFormatter.finish(parsed, config: config, source: source, keyWord: "样书")
            let list = (result as? [String: Any])?["list"] as? [[String: Any]]
            XCTAssertEqual(list?.first?["detailUrl"] as? String, "123456789123456789")
            XCTAssertEqual(list?.first?["bookName"] as? String, "样书")
        }
    }

    func testFunctionBodyAndCommentExamplesStillGetWrapped() throws {
        let js = XBSJavaScriptCoreRunner()
        for body in ["// function functionName() {}\r\nreturn 42;", "/* function functionName() {} */ return 42;",
                     "var str = 'function functionName()'; return 42;", "\u{FEFF}/* doc */function helper(){return 42;} function functionName(){return helper();}"] {
            let answer = try js.call(script: XBSJSFunction.source(for: body), arguments: [])
            XCTAssertEqual(answer as? Int, 42)
        }
    }

    func testSTVVerificationIsNeitherAChapterNorLogout() throws {
        let text = "【站点要求验证码：请在书源登录页打开一次官网后重试】\nSTV_WEBVIEW_PROBE v4.0 21\n" + String(repeating: "diagnostics", count: 60)
        let failure = try XCTUnwrap(SourceAccessFailure.chapterVerification(in: text))
        XCTAssertEqual(failure.kind, .verification)
        XCTAssertFalse(SourceLoginRejection.isRejection(ReaderError.sourceAccessDenied(failure)))
        XCTAssertFalse(failure.message.contains("diagnostics"))
        XCTAssertFalse(ReadingDataHealth.isReadableChapterContent(cleanContent: text, requestedURL: "https://example.org/api/content"))
        XCTAssertNil(SourceAccessFailure.chapterVerification(in: "小说里提到了站点要求验证码。"))
        XCTAssertNil(SourceAccessFailure.chapterVerification(in: "STV_WEBVIEW_PROBE unknown"))
    }

    func testVerificationOnlyOpensTheDeclaredHTTPSOrigin() {
        let origin = "https://books.example/a?token=unused#fragment"
        let chapter = "https://books.example/chapter/123"
        XCTAssertEqual(ReaderSiteVerification.destination(origin: origin, chapter: chapter)?.absoluteString, chapter)
        for external in ["https://other.example/", "https://books.example:444/", "https://guest@books.example/", "javascript:void(0)", "123"] {
            XCTAssertEqual(ReaderSiteVerification.destination(origin: origin, chapter: external)?.absoluteString, "https://books.example/")
        }
        XCTAssertNil(ReaderSiteVerification.destination(origin: "http://books.example", chapter: chapter))
    }

    func testFailureCooldownExpiresAndCountsRestart() {
        var tracker = ReaderChapterFailureTracker()
        let now = Date()
        for _ in 0..<3 { tracker.recordFailure(key: "a", category: "networkFailure", now: now) }
        XCTAssertTrue(tracker.shouldSuppressAutomaticLoad(key: "a", now: now))
        let later = now.addingTimeInterval(ReaderChapterFailureTracker.cooldownDuration + 1)
        XCTAssertFalse(tracker.shouldSuppressAutomaticLoad(key: "a", now: later))
        tracker.recordFailure(key: "a", category: "networkFailure", now: later)
        XCTAssertFalse(tracker.shouldSuppressAutomaticLoad(key: "a", now: later))
    }

    @MainActor func testFailedPrefetchDoesNotPoisonTurnAndRetryBypassesXBSCache() async throws {
        let loads = ReaderChapterLoadCoordinator()
        let chapter = ChapterItem(sourceID: "fixture", title: "第二章", url: "2", index: 1)
        func request(_ mode: ReaderChapterContentLoadMode, refresh: Bool = false) -> ReaderChapterLoadRequest {
            .init(bookID: "book", chapter: chapter, chapterIndex: 1, cacheKey: "second", nextChapterURL: nil,
                  bookContext: [:], loadMode: mode, forceRefresh: refresh, requestID: UUID())
        }
        do {
            _ = try await loads.load(request(.prefetch)) { _ in throw ReaderError.parserFailure("临时失败") }
            XCTFail("Expected prefetch failure")
        } catch ReaderError.parserFailure { }
        for refresh in [false, true] {
            let result = try await loads.load(request(.foreground, refresh: refresh)) { _ in
                XCTAssertEqual(XBSRequestCacheContext.bypassRead, refresh)
                return ChapterContentModel(sourceID: "fixture", title: nil, rawContent: "", cleanContent: refresh ? "刷新" : "正文", nextPageUrl: nil, finalURL: nil)
            }
            XCTAssertEqual(result.cleanContent, refresh ? "刷新" : "正文")
        }
    }
}

final class XBSJavaScriptDiagnosticsTests: XCTestCase {
    func testSyntaxErrorKeepsJavascriptMessage() throws {
        let session = try XBSJSEngine().makeSession()
        defer { session.close() }
        do {
            _ = try session.call(script: "function JSParser(){ ( }", arguments: [[:], [:]])
            XCTFail("Expected a SyntaxError")
        } catch let error as XBSJavaScriptError {
            XCTAssertTrue(error.localizedDescription.contains("SyntaxError"), error.localizedDescription)
            XCTAssertFalse(error.localizedDescription.contains("XBSJavaScriptError"))
        }
    }

    func testReferenceErrorKeepsJavascriptName() throws {
        let session = try XBSJSEngine().makeSession()
        defer { session.close() }
        do {
            _ = try session.call(script: "function functionName(){ return missingIdentifierForDiagnostics; }",
                                 arguments: [[:], [:]])
            XCTFail("Expected a ReferenceError")
        } catch let error as XBSJavaScriptError {
            XCTAssertTrue(error.localizedDescription.contains("ReferenceError"), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("missingIdentifierForDiagnostics"),
                          error.localizedDescription)
        }
    }

    func testLegacyFunctionReportsItsOwnException() throws {
        let session = try XBSJSEngine().makeSession()
        defer { session.close() }
        do {
            _ = try session.call(
                script: "function legacyBoom(){ throw new Error('legacy boom'); }",
                arguments: [],
                legacyFunction: "legacyBoom"
            )
            XCTFail("Expected the legacy function to throw")
        } catch let error as XBSJavaScriptError {
            XCTAssertTrue(error.localizedDescription.contains("legacy boom"), error.localizedDescription)
        }
    }
}
