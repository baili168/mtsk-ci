//
//  ResolveVideoStreamUseCase.swift
//  mtsk
//
//  视频源每一集的正文就是播放地址：跑正文动作，按香色 `VideoReadPlayerCon` 的语义取出地址与请求头
//  （`XBSMediaContent.video`，Legado 的 `url,{"headers":…}` 写法同样认），再带上书源请求头与本书源分区的 Cookie。
//

import Foundation

/// 一集视频的播放请求，交给 `AVURLAsset`。
struct VideoStream: Equatable {
    let url: URL
    let headers: [String: String]
    let cookies: [HTTPCookie]
    /// Referer 是我们补的（书源和正文都没写）。个别 CDN 拒绝外站 Referer，播放失败时去掉再试一次。
    var addedReferer = false

    func withoutAddedReferer() -> VideoStream {
        guard addedReferer else { return self }
        return VideoStream(url: url, headers: headers.filter { $0.key.caseInsensitiveCompare("Referer") != .orderedSame },
                           cookies: cookies, addedReferer: false)
    }
}

struct ResolveVideoStreamUseCase {
    let fetchChapterContentUseCase: FetchChapterContentUseCase
    let sourceRepository: SourceRepositoryProtocol
    var cookieManager: CookieManager = .shared

    func execute(
        chapter: ChapterItem,
        nextChapterURL: String?,
        bookContext: [String: String],
        forceRefresh: Bool
    ) async throws -> VideoStream {
        #if DEBUG && targetEnvironment(simulator)
        if chapter.sourceID == C15ReadingFlowFixture.alias,
           ProcessInfo.processInfo.arguments.contains("-ui-test-video-catalog"),
           let local = Bundle.main.url(forResource: "VideoPlaybackFixture", withExtension: "mp4") {
            return VideoStream(url: local, headers: [:], cookies: [])
        }
        #endif
        let (content, _) = try await fetchChapterContentUseCase.execute(
            sourceID: chapter.sourceID,
            chapterURL: chapter.url,
            nextChapterURL: nextChapterURL,
            forceRefresh: forceRefresh,
            chapterTitle: chapter.title,
            bookContext: bookContext,
            chapterVariables: chapter.ruleVariables,
            validateReadability: false
        )
        let source = try? await sourceRepository.resolveBookSource(alias: chapter.sourceID)
        let base = content.finalURL ?? source?.normalized.sourceUrl ?? chapter.url
        let raw = content.rawContent.isEmpty ? content.cleanContent : content.rawContent
        // The Referer must be the page that owns the media, never the episode
        // API endpoint. Some CDNs reject an API-path Referer even though the
        // same request works from the book detail page.
        let referer = bookContext["bookUrl"] ?? bookContext["tocUrl"] ?? content.finalURL ?? chapter.url
        return try Self.stream(
            content: raw,
            baseURL: base,
            sourceHeaders: source?.normalized.httpHeaders ?? [:],
            referer: referer,
            syntax: source?.format == .xiangse ? .nativeXBS : .extended,
            cookies: { url in
                guard let source else { return [] }
                return cookieManager.httpCookies(for: url, owner: CookieOwner(sourceKey: source.cookiePartitionKey))
            }
        )
    }

    /// 书源请求头打底，正文里的 `httpHeaders` 覆盖（官方是默认头 + 正文头）；没写 UA 时补 App 的默认 UA，
    /// 否则 AVPlayer 会用 AppleCoreMedia，部分站点据此拒绝。
    /// 没写 Referer 时补上取到这个地址的页面（浏览器也是这么带的）：B 站这类 CDN 不带 Referer 一律 403。
    static func stream(
        content: String,
        baseURL: String,
        sourceHeaders: [String: String],
        referer: String? = nil,
        syntax: XBSMediaContent.Syntax = .extended,
        cookies: (URL) -> [HTTPCookie]
    ) throws -> VideoStream {
        guard let item = XBSMediaContent.video(from: content, host: baseURL, syntax: syntax),
              let url = XBSMediaContent.playableURL(item.url) else {
            throw ReaderError.parserFailure("未获取到有效的视频地址")
        }
        // 先书源头、后正文头，同名（不分大小写）后者覆盖；不能先合成一个字典再遍历，那样顺序是随机的。
        var headers: [String: String] = [:]
        for (key, value) in Array(sourceHeaders) + Array(item.headers) {
            if let existing = headers.keys.first(where: { $0.caseInsensitiveCompare(key) == .orderedSame }) {
                headers.removeValue(forKey: existing)
            }
            headers[key] = value
        }
        if !headers.keys.contains(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) {
            headers["User-Agent"] = HTTPUserAgent.defaultUserAgent(forHost: url.host)
        }
        var addedReferer = false
        if !headers.keys.contains(where: { $0.caseInsensitiveCompare("Referer") == .orderedSame }),
           let referer = referer?.trimmingCharacters(in: .whitespacesAndNewlines),
           let refererURL = URL(string: referer), ["http", "https"].contains(refererURL.scheme?.lowercased() ?? "") {
            headers["Referer"] = referer
            addedReferer = true
        }
        return VideoStream(url: url, headers: headers, cookies: cookies(url), addedReferer: addedReferer)
    }
}
