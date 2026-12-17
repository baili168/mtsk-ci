#if DEBUG
import Foundation

/// Deterministic discovered book with a distinct detail URL and full 169-row
/// TOC. Every endpoint is an in-memory data URL; no web site is contacted.
enum C15EarlyShelfFixture {
    static let argument = "-ui-test-discover-early-shelf"
    static let sourceName = "C15 发现目录测试书源"
    static let sourceURL = "https://c15-early-shelf.invalid"
    static let title = "发现加架目录回归书"
    static let author = "C15 测试作者"
    static let latest = "第169章 最新章节"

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
            let body = "<article><h1>\(name)</h1><div id='content'><p>C15 第\(index)章离线正文。</p><p>用于验证目录行可恢复。</p></div></article>"
            return "<li><a href=\"\(dataURL(mediaType: "text/html", body: body))\">\(name)</a></li>"
        }.joined()
        return dataURL(mediaType: "text/html", body: "<ul>\(rows)</ul>")
    }

    static var sourceJSON: String {
        let categoryURL = dataURL(mediaType: "text/html", body: "<ul><li><a href=\"\(detailURL)\">\(title)</a><span>\(author)</span></li></ul>")
        let source: [String: Any] = [
            "sourceName": sourceName,
            "sourceUrl": sourceURL,
            "sourceType": "text",
            "enable": 1,
            "enabledExplore": true,
            "exploreUrl": "分类::\(categoryURL)",
            "weight": "110",
            "bookWorld": [
                "category": [
                    "actionID": "category", "validConfig": true, "parserID": "DOM", "host": sourceURL,
                    "requestInfo": dataURLRequestScript(), "responseFormatType": "html",
                    "list": "//li", "bookName": "//a/text()", "detailUrl": "//a/@href", "author": "//span/text()"
                ]
            ],
            "bookDetail": [
                "actionID": "bookDetail", "validConfig": true, "parserID": "DOM", "host": sourceURL,
                "requestInfo": dynamicURLScript, "responseFormatType": "html", "title": "//h1/text()",
                "author": "//span[@class='author']/text()", "desc": "//div[@id='intro']/text()",
                "lastChapterTitle": "//p[@class='last']/text()", "chapterListUrl": "//a[@id='toc']/@href"
            ],
            "chapterList": [
                "actionID": "chapterList", "validConfig": true, "parserID": "DOM", "host": sourceURL,
                "requestInfo": tocScript, "responseFormatType": "html", "list": "//li", "title": "//a/text()", "url": "//a/@href"
            ],
            "chapterContent": [
                "actionID": "chapterContent", "validConfig": true, "parserID": "DOM", "host": sourceURL,
                "requestInfo": dynamicURLScript, "responseFormatType": "html", "title": "//h1/text()", "content": "//div[@id='content']"
            ]
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: ["c15-early-shelf": source], options: [.sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func dataURL(mediaType: String, body: String) -> String {
        "data:\(mediaType);base64,\(Data(body.utf8).base64EncodedString())"
    }

    private static func dataURLRequestScript() -> String {
        let body = "<ul><li><a href=\"\(detailURL)\">\(title)</a><span>\(author)</span></li></ul>"
        let base64 = Data(body.utf8).base64EncodedString()
        return """
            @js:
            var k='ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/',s='\(base64)',o='',i=0;
            while(i<s.length){var a=k.indexOf(s.charAt(i++)),b=k.indexOf(s.charAt(i++)),c=k.indexOf(s.charAt(i++)),d=k.indexOf(s.charAt(i++));
            o+=String.fromCharCode((a<<2)|(b>>4));if(c>=0)o+=String.fromCharCode(((b&15)<<4)|(c>>2));if(d>=0)o+=String.fromCharCode(((c&3)<<6)|d);}
            return {response:decodeURIComponent(escape(o))};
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
}
#endif
