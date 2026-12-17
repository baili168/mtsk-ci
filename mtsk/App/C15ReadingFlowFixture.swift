//
//  C15ReadingFlowFixture.swift
//  mtsk
//
//  Deterministic data-backed source used by the C.15 UI acceptance flow.
//

#if DEBUG
import Foundation

enum C15ReadingFlowFixture {
    /// Numeric NSArgumentDomain values arrive as strings; use typed fixture
    /// defaults so UI tests really exercise the requested reader configuration.
    static func applyReaderLayoutOverrides() {
        let process = ProcessInfo.processInfo
        guard process.arguments.contains(argument),
              let raw = process.environment["MTSK_UI_READER_LAYOUT"],
              let data = raw.data(using: .utf8),
              let values = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let allowed: Set<String> = ["tr_turnPageType", "tr_fontSize", "reader.header.fontSize", "reader.header.fontWeight",
            "reader.layout.widgetTitleTop", "reader.layout.widgetBottom", "tr_showCpTitle", "tr_showProgress",
            "tr_showFProgress", "tr_showTime", "tr_showBatView", "tr_showBatLabel", "r_statusBarStatus",
            "r_statusBarVisibility"]
        for (key, value) in values where allowed.contains(key) {
            if let number = value as? NSNumber, number.doubleValue.isFinite {
                UserDefaults.standard.set(number, forKey: key)
            }
        }
    }

    static func seedFeedbackShelf(count: Int, repository: ProgressRepositoryProtocol) async throws {
        for index in 1...count {
            let url = sourceURL + "/feedback-book-\(index)"
            try await repository.save(ReadingProgressEntry(bookID: alias + "::" + url,
                bookTitle: "反馈滚动测试\(index)", author: author, coverURL: "", coverLocalPath: "",
                chapterURL: sourceURL + "/feedback-chapter", chapterTitle: "测试章节", offset: 0,
                createdAt: Date(timeIntervalSince1970: Double(index)),
                updatedAt: Date(timeIntervalSince1970: Double(index)), locator: nil, isInBookshelf: true))
        }
    }

    static let argument = "-ui-test-reading-fixture"
    static let databasePrefix = "mtsk-reading-flow-"
    static let alias = "c15-reading-flow"
    static let sourceName = "C15 阅读闭环书源"
    static let sourceURL = "https://c15-reading-flow.example"
    static var bookTitle: String {
        ProcessInfo.processInfo.arguments.contains("-ui-test-long-detail-title")
            ? "C15 确定性测试书：这一行书名专门用于验证双行标题与详情页操作按钮的布局"
            : "C15 确定性测试书"
    }
    static let author = "C15 测试作者"
    static let firstChapterTitle = "第一章 起点"
    static let secondChapterTitle = "第二章 继续"
    static let thirdChapterTitle = "第三章 终局"
    static let searchFixtureCoverURL = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAEkAAABiCAIAAACTeml+AAAByElEQVR42u3cvU5CMRTA8dNKQuIT+AxORCcgYXF2MxiMBhMnJ2ffwcnFyYGoEIg+gg6CgiIuJj4K6GCuC8EB24sfuRzKv2kIQy+cX3rS3ja31yxlOmJEjIj1fsY2mLBZgr+TMhJJoCVlsWHDhg0btnm09Sp9naGv1hf9DayVyFN7Z3213dLb7PuD99m65wPlWdctDjzxO3OyXX0ffc/uprXdK7e3huE9bLxlr9KunJRv66jky2lXmynWfO3L42oTP5boH0hdEWIL3nZ9+qFBsnaxEGy/jceDbW5sZuxKo8xm/s22vhdpuC+xVv5um/05IHZ/Uv8GpmHuDs0We+Ww1BrLSUZcOnqd2CYz1m+T/+/s5WSitnLxJcn5zVrGEmzYgrSdNFamFf3+8XOw/eaPAZv3yoNid1rrN/9cx1gyt+sAxTYhJ7Fhw4aN/UlyEhs2bNhYB5CT2LBhw4YNGzZs2LCxDiAn2Z8U9ifJSWzYsGHDhg3bT84JFyo5heeEC6Vc7Dlhc5M5dD0el6vm1a9v5P7yzvU8n+9cfme7pRzWabR++c4BK9HjTlMt7LHe9AcfP5Y8lW91vp8r9nAE72bBhg0bNmyB2oItn2d0ZuPFFw6lAAAAAElFTkSuQmCC"
    static var searchPageTwoDetailURL: String {
        detailPageURL(title: "C15 第二页结果", tocURL: chapterListURL)
    }

    static func seedWidgetTrial(repository: any ProgressRepositoryProtocol) async throws {
        let id = alias + "::" + detailURL
        if try await repository.fetch(bookID: id) != nil { return }
        let now = Date()
        try await repository.save(ReadingProgressEntry(bookID: id, bookTitle: bookTitle,
            author: author, coverURL: "", coverLocalPath: "", chapterURL: secondChapterURL,
            chapterTitle: secondChapterTitle, offset: 0, createdAt: now, updatedAt: now,
            isInBookshelf: false))
    }

    static func cacheSecondChapter(using fetch: FetchChapterContentUseCase) async throws {
        _ = try await fetch.execute(sourceID: alias, chapterURL: secondChapterURL, chapterTitle: secondChapterTitle,
                                    bookContext: ["bookUrl": detailURL], prepareDisplayRichText: false)
    }

    static func seedSavedListeningPosition(repository: any ReadAloudProgressRepositoryProtocol) async throws {
        try await repository.save(ReadAloudProgressEntry(
            bookID: alias + "::" + detailURL,
            sourceID: alias,
            chapterURL: secondChapterURL,
            chapterTitle: secondChapterTitle,
            chapterIndex: 1,
            textOffset: 1,
            anchorText: "如果本次测试重新启动应用"
        ))
    }

    private static let offlineLoginForm = #"[{"name":"测试账号","type":"text"},{"name":"测试密码","type":"password"}]"#

    static var sourceJSON: String {
        if ProcessInfo.processInfo.arguments.contains("-ui-test-login-navigation") {
            // Only a declarative form; no login script, remote discovery or user data.
            let fixture = ["bookSourceName": "登录导航测试", "bookSourceUrl": "https://login-navigation.invalid",
                "loginUi": offlineLoginForm]
            guard let data = try? JSONSerialization.data(withJSONObject: [fixture]) else { return "[]" }
            return String(decoding: data, as: UTF8.self)
        }
        if ProcessInfo.processInfo.arguments.contains("-ui-test-feedback-discovery") {
            let localPage = dataURL(mediaType: "text/html", body: "<ul><li><a href='/book'>C15</a></li></ul>")
            var menu: [[String: String]] = [
                ["title": "关键词", "type": "text"],
                ["title": "🔍搜索", "type": "button",
                 "action": "java.searchBook(infoMap['关键词'], source.bookSourceName + '::' + source.getKey())"],
                ["title": "分区占位", "url": ""],
                ["title": "推荐", "url": localPage]
            ]
            let legacyLogin = ProcessInfo.processInfo.arguments.contains("-ui-test-feedback-discovery-legacy-login")
            if legacyLogin {
                menu.insert(["title": "登录番茄", "url": "{{java.startBrowser('https://c15-reading-flow.example/login','测试登录页');}}"], at: 2)
            }
            let rule = ["bookList": "//li", "name": "//a/text()", "bookUrl": "//a/@href"]
            guard let menuData = try? JSONSerialization.data(withJSONObject: menu) else { return "[]" }
            let menuText = String(decoding: menuData, as: UTF8.self)
            let fixture: [String: Any] = ["bookSourceName": "反馈筛选书源", "bookSourceUrl": sourceURL,
                "enabledExplore": true, "exploreUrl": legacyLogin ? "<js>JSON.stringify(\(menuText))</js>" : menuText,
                "searchUrl": localPage, "ruleSearch": rule, "ruleExplore": rule]
            guard let data = try? JSONSerialization.data(withJSONObject: [fixture]) else { return "[]" }
            return String(decoding: data, as: UTF8.self)
        }
        let source: [String: Any] = [
            "sourceName": sourceName,
            "sourceUrl": sourceURL,
            "sourceType": ProcessInfo.processInfo.arguments.contains("-ui-test-video-catalog") ? "video" : "text",
            "enable": 1,
            "weight": "100",
            "searchBook": action(
                actionID: "searchBook",
                requestInfo: searchURL,
                list: "//li",
                bookName: "//a/text()",
                detailUrl: "//a/@href",
                author: "//span/text()",
                cover: ProcessInfo.processInfo.arguments.contains("-ui-test-search-multi-source-finish")
                    ? "//img/@src" : nil
            ),
            "bookDetail": action(
                actionID: "bookDetail",
                requestInfo: dynamicURLScript,
                title: "//h1/text()",
                author: "//span[@class='author']/text()",
                desc: "//div[@id='intro']/text()",
                chapterListUrl: "//a[@id='toc']/@href"
            ),
            "chapterList": action(
                actionID: "chapterList",
                requestInfo: ProcessInfo.processInfo.arguments.contains("-ui-test-parity-fixture")
                    ? parityCatalogScript(chapterListURL) : tocScript,
                list: "//li",
                title: "//a/text()",
                url: "//a/@href"
            ),
            "chapterContent": action(
                actionID: "chapterContent",
                requestInfo: dynamicURLScript,
                title: "//h1/text()",
                content: "//div[@id='content']"
            )
        ]

        var sources = [alias: source]
        if ProcessInfo.processInfo.arguments.contains(C15EarlyShelfFixture.argument) {
            var early = source
            early["sourceName"] = C15EarlyShelfFixture.sourceName
            early["sourceUrl"] = C15EarlyShelfFixture.sourceURL
            early["weight"] = "110"
            let categoryBody = "<ul><li><a href=\"\(C15EarlyShelfFixture.detailURL)\">\(C15EarlyShelfFixture.title)</a><span>C15 测试作者</span></li></ul>"
            let category = action(actionID: "category", requestInfo: dataURLRequestScript(mediaType: "text/html", body: categoryBody),
                                  list: "//li", bookName: "//a/text()", detailUrl: "//a/@href", author: "//span/text()")
            early["bookWorld"] = ["category": category]
            early["bookDetail"] = action(actionID: "bookDetail", requestInfo: dynamicURLScript,
                title: "//h1/text()", author: "//span[@class='author']/text()", desc: "//div[@id='intro']/text()",
                lastChapterTitle: "//p[@class='last']/text()", chapterListUrl: "//a[@id='toc']/@href")
            early["chapterList"] = action(actionID: "chapterList", requestInfo: tocScript,
                list: "//li", title: "//a/text()", url: "//a/@href")
            early["chapterContent"] = action(actionID: "chapterContent", requestInfo: dynamicURLScript,
                title: "//h1/text()", content: "//div[@id='content']")
            sources = ["c15-early-shelf": early]
        }
        if ProcessInfo.processInfo.arguments.contains("-ui-test-reading-source-candidate") {
            var candidate = source
            candidate["sourceName"] = "C15 换源候选书源"
            candidate["sourceUrl"] = sourceURL + "#candidate"
            if ProcessInfo.processInfo.arguments.contains("-ui-test-switch-reordered") {
                candidate["weight"] = "1"
                let intro = dataURL(mediaType: "text/html", body: "<article><div id='content'>序言</div></article>")
                let second = dataURL(mediaType: "text/html", body: """
                    <article><h1>第二章 继续</h1><div id="content"><p>C15 新书源第二章正文。换源后应当从当前章节继续阅读。</p>
                    <p>本书源在第一章前增加了序言。使用原来的行号会打开错误的章节。</p>
                    <p>这一段提供足够长度的确定性正文，用来确认新书源返回的是可读章节而不是目录或详情页。即使新目录在当前章之前插入序言，换源后仍须从第二章继续阅读，并保留原有的阅读位置。</p>
                    <p>页面内容完全离线且固定，不依赖网络、时间戳或第三方站点；测试使用正文片段与章节标题核对映射结果，避免把同一章误跳到第一章或序言。</p></div></article>
                    """)
                let middle = ProcessInfo.processInfo.arguments.contains("-ui-test-switch-missing")
                    ? "" : "<li><a href=\"\(second)\">\(secondChapterTitle)</a></li>"
                var extra = ""
                if ProcessInfo.processInfo.arguments.contains("-ui-test-switch-latest") {
                    let body = String(repeating: "这是只有 B 源才有的最新内容，验证换源后重新打开同一本书，正文和阅读位置都要保留。", count: 5)
                    let last = dataURL(mediaType: "text/html", body: "<article><h1>第四章 新篇</h1><div id='content'><p>C15 独有末章正文。\(body)</p></div></article>")
                    extra = "<li><a href=\"\(last)\">第四章 新篇</a></li>"
                }
                let toc = dataURL(mediaType: "text/html", body: """
                    <ul><li><a href="\(intro)">序言</a></li>
                    <li><a href="\(firstChapterURL)">\(firstChapterTitle)</a></li>\(middle)
                    <li><a href="\(thirdChapterURL)">\(thirdChapterTitle)</a></li>\(extra)</ul>
                    """)
                let detail = detailPageURL(title: bookTitle, tocURL: toc)
                let search = dataURLRequestScript(mediaType: "text/html", body:
                    "<ul><li><a href=\"\(detail)\">\(bookTitle)</a><span>\(author)</span></li></ul>")
                candidate["searchBook"] = action(actionID: "searchBook", requestInfo: search, list: "//li",
                    bookName: "//a/text()", detailUrl: "//a/@href", author: "//span/text()")
            }
            sources[alias + "-candidate"] = candidate
        }
        if ProcessInfo.processInfo.arguments.contains("-ui-test-book-review-fixture") {
            let page = dataURLRequestScript(mediaType: "text/html", body: "<ul><li><h3>C15 整本书评</h3></li></ul>")
            sources[alias]?["shupingList"] = action(actionID: "shupingList", requestInfo: page,
                                                   list: "//li", title: "//h3/text()")
        }
        if ProcessInfo.processInfo.arguments.contains("-ui-test-blackhole-discover-fixture") {
            let category = action(actionID: "category", requestInfo: searchURL,
                                  list: "//li", bookName: "//a/text()", detailUrl: "//a/@href", author: "//span/text()")
            var browseSource = source
            browseSource["bookWorld"] = ["category": category]
            sources[alias] = browseSource

            // 第二个书源使用本地表单声明，验证切换后出现真实登录面板，不需要账号或公网。
            let loginURL = "https://c15-blackhole-login.example"
            var loginSource = browseSource
            loginSource["sourceName"] = "发现登录测试书源"
            loginSource["sourceUrl"] = loginURL
            loginSource["weight"] = "90"
            loginSource["legadoSource"] = [
                "bookSourceUrl": loginURL,
                "bookSourceName": "发现登录测试书源",
                "enabledExplore": true,
                "exploreUrl": "测试分类::\(loginURL)/browse",
                "loginUi": #"[{"name":"测试账号","type":"text"},{"name":"测试密码","type":"password"}]"#
            ] as [String: Any]
            sources[alias + "-login"] = loginSource
        }

        if ProcessInfo.processInfo.arguments.contains("-ui-test-search-running")
            || ProcessInfo.processInfo.arguments.contains("-ui-test-search-multi-source-finish") {
            // Several independent sources return the same book, while one slow
            // source keeps the initial result genuinely partial. The regression
            // UI test waits for this source to finish, starts the same query
            // again, and taps the cover rather than the row's text area.
            for index in 1...3 {
                var extra = source
                extra["sourceName"] = "C15 并发搜索源 \(index)"
                extra["sourceUrl"] = sourceURL + "#multi-\(index)"
                extra["weight"] = String(100 - index)
                sources["c15-multi-search-\(index)"] = extra
            }
            var slow = source
            slow["sourceName"] = "C15 慢速搜索源"
            slow["sourceUrl"] = sourceURL + "#slow"
            slow["weight"] = "95"
            sources["c15-slow-search"] = slow
        }

        guard let data = try? JSONSerialization.data(
            withJSONObject: sources,
            options: [.sortedKeys]
        ) else {
            return "{}"
        }
        return String(decoding: data, as: UTF8.self)
    }

    /// 香色原生内核只把 http 开头的当完整地址，`data:` 会被拼到 host 后面真的去联网（目录为空）。
    /// 脚本自己解出 data: 页面（纯 JS base64 + UTF-8），用 `{response}` 直接交给解析，不发请求。
    /// 脚本里不能出现字面量 `data:`（导入校验会拒绝）。
    private static let fixturePageFunction = #"""
    function fixturePage(b) {
      var k = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/', s = b.replace(/[^A-Za-z0-9+\/]/g, ''), o = '', i = 0;
      while (i < s.length) {
        var n = [0, 1, 2, 3].map(function (j) { return i + j < s.length ? k.indexOf(s.charAt(i + j)) : -1; });
        i += 4;
        o += String.fromCharCode((n[0] << 2) | (n[1] >> 4));
        if (n[2] >= 0) { o += String.fromCharCode(((n[1] & 15) << 4) | (n[2] >> 2)); }
        if (n[3] >= 0) { o += String.fromCharCode(((n[2] & 3) << 6) | n[3]); }
      }
      return {response: decodeURIComponent(escape(o))};
    }
    """#

    /// 香色内核的目录动作拿到的是详情页地址（`upstreamResult` 用 detailUrl）：
    /// 先解出详情页，再跟着 `#toc` 链接解出真正的目录页——目录只能从详情页的 #toc 得到，这正是夹具要守的回归点。
    private static let tocScript = """
    @js:
    \(fixturePageFunction)
    var url = typeof result === 'string' ? result : (params.queryInfo ? params.queryInfo.url : '');
    if (url.indexOf('data') === 0 && url.charAt(4) === ':') {
      var page = fixturePage(url.substring(url.indexOf(',') + 1)).response;
      var toc = page.match(/id="toc" href="data\\x3a[^,]*,([^"]+)"/);
      return toc ? fixturePage(toc[1]) : {response: page};
    }
    return url;
    """

    private static let dynamicURLScript = """
    @js:
    \(fixturePageFunction)
    var url = typeof result === 'string' ? result : (params.queryInfo ? params.queryInfo.url : '');
    if (url.indexOf('data') === 0 && url.charAt(4) === ':') { return fixturePage(url.substring(url.indexOf(',') + 1)); }
    return url;
    """

    private static var searchURL: String {
        if ProcessInfo.processInfo.arguments.contains("-ui-test-search-multi-source-finish") {
            let toc = chapterListURL
            let rows = ["夜无疆", "他书也能打开", "另一本搜索结果"].map { title in
                let detail = detailPageURL(title: title, tocURL: toc)
                return "<li><img src=\"\(searchFixtureCoverURL)\"/><a href=\"\(detail)\">\(title)</a><span>\(author)</span></li>"
            }.joined()
            return dataURLRequestScript(mediaType: "text/html", body: "<ul>\(rows)</ul>")
        }
        if ProcessInfo.processInfo.arguments.contains("-ui-test-search-many-results") {
            return manySearchURL
        }
        return dataURLRequestScript(
            mediaType: "text/html",
            body: """
            <ul>
              <li>
                <a href="\(detailURL)">\(bookTitle)</a>
                <span>\(author)</span>
              </li>
            </ul>
            """
        )
    }

    /// Extra deterministic search hits for the scroll/selection UI test.
    /// Each row gets its own detail URL so the product cannot merge them as
    /// duplicate origins; the catalogue page is shared, so the data URLs stay
    /// linear instead of recursively embedding a fresh catalogue per result.
    static let scrollSearchResultTitles: [String] = ["C15 确定性测试书"] + (2...32).map { "C15 滚动结果 \($0)" }

    private static var manySearchURL: String {
        let toc = chapterListURL
        let rows = scrollSearchResultTitles.map { title in
            let detail = detailPageURL(title: title, tocURL: toc)
            return "<li><a href=\"\(detail)\">\(title)</a><span>\(author)</span></li>"
        }.joined()
        return dataURLRequestScript(mediaType: "text/html", body: "<ul>\(rows)</ul>")
    }

    private static var detailURL: String {
        detailPageURL(title: bookTitle, tocURL: chapterListURL)
    }

    private static func detailPageURL(title: String, tocURL: String) -> String {
        dataURL(
            mediaType: "text/html",
            body: """
            <html>
              <h1>\(title)</h1>
              <span class="author">\(author)</span>
              <div id="intro">这是 C15 的确定性简介。</div>
              <a id="toc" href="\(tocURL)">目录</a>
            </html>
            """
        )
    }

    private static var chapterListURL: String {
        dataURL(
            mediaType: "text/html",
            body: """
            <ul>
              <li><a href="\(firstChapterURL)">\(firstChapterTitle)</a></li>
              <li><a href="\(secondChapterURL)">\(secondChapterTitle)</a></li>
              <li><a href="\(thirdChapterURL)">\(thirdChapterTitle)</a></li>
            </ul>
            """
        )
    }

    private static var firstChapterURL: String {
        let cleanupSample = ProcessInfo.processInfo.environment["MTSK_UI_CONTENT_FILTER_SAMPLE"] ?? ""
        let rapid = ProcessInfo.processInfo.arguments.contains("-ui-test-reader-rapid-taps")
            ? (1...90).map { "<p>翻页样本第\($0)段。风穿过了山间的松林，河流在石桥下静静流淌，路灯依次亮了起来。</p>" }.joined() : ""
        let dialogue = ProcessInfo.processInfo.arguments.contains("-ui-test-dialogue-highlight")
            ? "<p>她推开窗：“山间的风吹来了，月光也落在窗边。”</p><p>他抬起头：“今晚的夜色真好。”</p>"
            : ""
        return dataURL(
            mediaType: "text/html",
            body: """
            <article>
              <h1>\(firstChapterTitle)</h1>
              <div id="content">
                <p>C15 第一章正文。确定性 fixture 已成功进入阅读器。\(cleanupSample)</p>\(dialogue)
                <p>这里提供足够长度的稳定文本，覆盖正文渲染、阅读进度保存以及重新启动后的恢复路径。用户可以从这一章进入真实阅读页面，并在阅读器中继续向后切换章节。</p>
                <p>这段内容只服务于本地产品验收，不依赖公网、不依赖时间戳，也不依赖可变的第三方站点数据。</p>
                <p>阅读器应当把正文显示出来，并记录当前书籍、章节和阅读位置，稍后冷启动时继续展示同一章节。</p>\(rapid)
              </div>
            </article>
            """
        )
    }

    private static var secondChapterURL: String {
        if ProcessInfo.processInfo.arguments.contains("-ui-test-export-missing-chapter") {
            return dataURL(mediaType: "text/html", body: "<article><h1>\(secondChapterTitle)</h1><div id='content'></div></article>")
        }
        return dataURL(
            mediaType: "text/html",
            body: """
            <article>
              <h1>\(secondChapterTitle)</h1>
              <div id="content">
                <p>C15 第二章正文。重启后应恢复到这一章。</p>
                <p>这是一段足够长度的确定性正文，用来验证章节切换、阅读器展示、进度落盘和冷启动恢复。测试完成后仍然可以根据书架记录重新打开本章，并确认标题与正文都保持一致。</p>
                <p>正文包含多个段落，确保阅读器的可读性检查不会把它误判为导航页或详情页。</p>
                <p>如果本次测试重新启动应用，书架仍应保留这本书，并把阅读器定位到第二章继续阅读。</p>
              </div>
            </article>
            """
        )
    }

    private static var thirdChapterURL: String {
        dataURL(
            mediaType: "text/html",
            body: """
            <article>
              <h1>\(thirdChapterTitle)</h1>
              <div id="content">
                <p>C15 第三章正文。用于验证跨章工具栏命令的可见章节一致性。</p>
                <p>从第一章连续翻页到本章后，工具栏“下一章”应当提示已是最后一章，而不是退回第二章；按章朗读应当使用本章正文。</p>
                <p>正文包含多个段落，确保阅读器的可读性检查不会把它误判为导航页或详情页。本段继续补充稳定文本，使章节长度与前后章节保持同一量级。</p>
                <p>这里提供足够长度的稳定文本，覆盖正文渲染、跨章翻页、工具栏命令与阅读进度保存。确定性 fixture 不依赖公网、不依赖时间戳，也不依赖可变的第三方站点数据。</p>
              </div>
            </article>
            """
        )
    }

    private static func action(
        actionID: String,
        requestInfo: String,
        list: String? = nil,
        bookName: String? = nil,
        title: String? = nil,
        detailUrl: String? = nil,
        url: String? = nil,
        author: String? = nil,
        cover: String? = nil,
        desc: String? = nil,
        lastChapterTitle: String? = nil,
        chapterListUrl: String? = nil,
        content: String? = nil
    ) -> [String: Any] {
        var value: [String: Any] = [
            "actionID": actionID,
            "validConfig": true,
            "parserID": "DOM",
            "host": sourceURL,
            "requestInfo": requestInfo,
            "responseFormatType": "html"
        ]
        value["list"] = list
        value["bookName"] = bookName
        value["title"] = title
        value["detailUrl"] = detailUrl
        value["url"] = url
        value["author"] = author
        value["cover"] = cover
        value["desc"] = desc
        value["lastChapterTitle"] = lastChapterTitle
        value["chapterListUrl"] = chapterListUrl
        value["content"] = content
        if actionID == "searchBook", ProcessInfo.processInfo.arguments.contains("-ui-test-reader-blocked-body") {
            // Keep the native fixture's identity and all original actions. The
            // authentication adapter accepts this local, declarative form.
            // An explicitly empty menu has no usable form and, unlike a missing
            // declaration, does not opt into the manual website fallback.
            let emptyMenu = ProcessInfo.processInfo.arguments.contains("-ui-test-reader-no-login")
            value["moreKeys"] = ["loginUi": emptyMenu ? "[]" : offlineLoginForm]
        }
        return value.compactMapValues { $0 }
    }

    private static func dataURL(mediaType: String, body: String) -> String {
        let encoded = Data(body.utf8).base64EncodedString()
        return "data:\(mediaType);base64,\(encoded)"
    }

    private static func dataURLRequestScript(mediaType: String, body: String) -> String {
        let encoded = Data(body.utf8).base64EncodedString()
        return """
        @js:
        \(fixturePageFunction)
        return fixturePage('\(encoded)');
        """
    }

    /// parity 夹具：目录直接给出（不经详情页），内容与目录地址里的页面相同。
    private static func parityCatalogScript(_ catalogDataURL: String) -> String {
        let payload = catalogDataURL.split(separator: ",", maxSplits: 1).last.map(String.init) ?? ""
        let body = String(decoding: Data(base64Encoded: payload) ?? Data(), as: UTF8.self)
        return dataURLRequestScript(mediaType: "text/html", body: body)
    }
}
#endif
