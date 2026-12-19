#if DEBUG
import Foundation

/// Deterministic discovered book with a distinct detail URL and full 169-row
/// TOC. Every endpoint is an in-memory data URL; no web site is contacted.
enum C15EarlyShelfFixture {
    static let argument = "-ui-test-discover-early-shelf"
    static let title = "发现加架目录回归书"
    static let author = "C15 测试作者"
    static let latest = "第169章 最新章节"
    /// The base reading source already has validated detail/toc/content actions;
    /// only its Discover category result is replaced for this scenario.
    static var sourceJSON: String {
        guard let data = C15ReadingFlowFixture.sourceJSON.data(using: .utf8),
              var sources = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]],
              var source = sources[C15ReadingFlowFixture.alias] else {
            return C15ReadingFlowFixture.sourceJSON
        }
        var bookWorld = source["bookWorld"] as? [String: Any] ?? [:]
        bookWorld["category"] = categoryAction
        source["bookWorld"] = bookWorld
        // The early-shelf chapter pages use `<article><div id="content">`; the
        // base reading fixture parses a different DOM shape.
        if var chapterContent = source["chapterContent"] as? [String: Any] {
            chapterContent["content"] = "//div[@id='content']"
            chapterContent["title"] = "//article/h1/text()"
            source["chapterContent"] = chapterContent
        }
        sources[C15ReadingFlowFixture.alias] = source
        guard let encoded = try? JSONSerialization.data(withJSONObject: sources, options: [.sortedKeys]) else {
            return C15ReadingFlowFixture.sourceJSON
        }
        return String(decoding: encoded, as: UTF8.self)
    }

    static var categoryAction: [String: Any] {
        let categoryBody = "<ul><li><a href=\"\(detailURL)\">\(title)</a><span>\(author)</span></li></ul>"
        return [
            "actionID": "category", "validConfig": "true", "parserID": "DOM", "host": "https://10.255.255.1",
            "requestInfo": dataURLRequestScript(categoryBody), "responseFormatType": "html",
            "list": "//li", "bookName": "//a/text()", "detailUrl": "//a/@href", "author": "//span/text()"
        ]
    }

    static var detailURL: String {
        dataURL(mediaType: "text/html", body: """
            <html><h1>\(title)</h1><span class="author">\(author)</span>
            <div id="intro">离线测试详情。</div><p class="last">\(latest)</p>
            <a id="toc" href="\(tocURL)">目录</a></html>
            """)
    }

    static var tocURL: String {
        let rows = (1...169).map { index -> String in
            let name = index == 169 ? latest : "第\(index)章 目录样本"
            let body = """
                <article><h1>\(name)</h1><div id='content'>
                <p>C15 第\(index)章离线正文。这一段提供足够长度的确定性文本，用来确认从发现页加入书架后，目录行能够正确对应到正文，而不是被阅读器误判为导航页或空章节。</p>
                <p>用于验证目录行可恢复，并覆盖跨章翻页、阅读进度保存以及重新打开书籍后的章节定位。内容完全来自本地 data URL，不依赖公网、时间戳或第三方站点数据。</p>
                <p>目录共 169 章，最后一章用于验证书架最新章节与目录末尾的一致性。</p>
                </div></article>
                """
            return "<li><a href=\"\(dataURL(mediaType: "text/html", body: body))\">\(name)</a></li>"
        }.joined()
        return dataURL(mediaType: "text/html", body: "<ul>\(rows)</ul>")
    }

    private static func dataURL(mediaType: String, body: String) -> String {
        "data:\(mediaType);base64,\(Data(body.utf8).base64EncodedString())"
    }

    private static func dataURLRequestScript(_ body: String) -> String {
        """
        @js:
        function fixturePage(s){var k='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/',o='',i=0;while(i<s.length){var a=k.indexOf(s.charAt(i++)),b=k.indexOf(s.charAt(i++)),c=k.indexOf(s.charAt(i++)),d=k.indexOf(s.charAt(i++));o+=String.fromCharCode((a<<2)|(b>>4));if(c>=0)o+=String.fromCharCode(((b&15)<<4)|(c>>2));if(d>=0)o+=String.fromCharCode(((c&3)<<6)|d);}return {response:decodeURIComponent(escape(o))};}
        return fixturePage('\(Data(body.utf8).base64EncodedString())');
        """
    }

    private static let dynamicURLScript = #"""
        @js:
        function decodePage(s){var k='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/',o='',i=0;
          while(i<s.length){var a=k.indexOf(s.charAt(i++)),b=k.indexOf(s.charAt(i++)),c=k.indexOf(s.charAt(i++)),d=k.indexOf(s.charAt(i++));
            o+=String.fromCharCode((a<<2)|(b>>4));if(c>=0)o+=String.fromCharCode(((b&15)<<4)|(c>>2));if(d>=0)o+=String.fromCharCode(((c&3)<<6)|d);}
          return {response:decodeURIComponent(escape(o))};}
        var u=typeof result==='string'?result:(params.queryInfo?params.queryInfo.url:'');
        if(u.indexOf('data:')===0)return decodePage(u.substring(u.indexOf(',')+1));
        return u;
        """#

    private static var tocScript: String {
        // The detail page contains the independently keyed catalog. Decode its
        // `toc` href, then decode the catalog page itself for local parsing.
        #"""
        @js:
        function decodePage(s){var k='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/',o='',i=0;
          while(i<s.length){var a=k.indexOf(s.charAt(i++)),b=k.indexOf(s.charAt(i++)),c=k.indexOf(s.charAt(i++)),d=k.indexOf(s.charAt(i++));
            o+=String.fromCharCode((a<<2)|(b>>4));if(c>=0)o+=String.fromCharCode(((b&15)<<4)|(c>>2));if(d>=0)o+=String.fromCharCode(((c&3)<<6)|d);}
          return decodeURIComponent(escape(o));}
        var u=typeof result==='string'?result:(params.queryInfo?params.queryInfo.url:'');
        if(u.indexOf('data:')!==0)return u;
        var page=decodePage(u.substring(u.indexOf(',')+1)),m=page.match(/id="toc" href="data:[^"]*,([^"]+)"/);
        return m?{response:decodePage(m[1])}:{response:page};
        """#
    }
}
#else
/// RootView keeps its test-fixture selector compilable in non-debug archives;
/// all source data and generated pages stay out of production builds.
enum C15EarlyShelfFixture {
    static let argument = "-ui-test-discover-early-shelf"
    static let sourceJSON = "{}"
    static let categoryAction: [String: Any] = [:]
}
#endif
