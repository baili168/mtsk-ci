import AVFoundation
import XCTest
@testable import mtsk

/// Deterministic checks for the video stream contract. These run without
/// network and cover the exact Y5/Y5-like rule output shapes.
final class VideoPlaybackTests: XCTestCase {
    private let mediaURL = "https://ppvod011.blbtgg.com/splitOut/20261208/1446850/V20261208010345179511446850/index.m3u8?auth_key=1797145037-218d7ff6c45a45c185116714d711c4de-0-86ceb03c4009f02cb6b41b8b69c1ab42"

    func testPlainHLSURLKeepsQueryAndSourceHeaders() throws {
        let headers = try XCTUnwrap(LegadoSourceAdapter.parseHeaders(
            #"{"User-Agent":"Mozilla/5.0 (Linux; Android 14)","Referer":"https://m.jysct15.com/"}"#
        ))
        let stream = try ResolveVideoStreamUseCase.stream(
            content: mediaURL,
            baseURL: "https://m.jysct15.com/vod/play/148644/1/1336799",
            sourceHeaders: headers,
            referer: "https://m.jysct15.com/detail/148644",
            syntax: .extended,
            cookies: { _ in [] }
        )
        XCTAssertEqual(stream.url.absoluteString, mediaURL)
        XCTAssertEqual(stream.url.query, "auth_key=1797145037-218d7ff6c45a45c185116714d711c4de-0-86ceb03c4009f02cb6b41b8b69c1ab42")
        XCTAssertEqual(stream.headers["User-Agent"], "Mozilla/5.0 (Linux; Android 14)")
        XCTAssertEqual(stream.headers["Referer"], "https://m.jysct15.com/")
        XCTAssertFalse(stream.addedReferer)
    }

    func testLegadoCommaHeadersOverrideSourceAndAreRemovable() throws {
        let content = mediaURL + #",{"headers":{"User-Agent":"CDN-UA","Referer":"https://cdn.example/page"}}"#
        let stream = try ResolveVideoStreamUseCase.stream(
            content: content,
            baseURL: "https://m.jysct15.com/detail/1",
            sourceHeaders: ["User-Agent": "source-ua", "Referer": "https://m.jysct15.com/"],
            referer: "https://m.jysct15.com/detail/1",
            syntax: .extended,
            cookies: { _ in [] }
        )
        XCTAssertEqual(stream.headers["User-Agent"], "CDN-UA")
        XCTAssertEqual(stream.headers["Referer"], "https://cdn.example/page")
        XCTAssertFalse(stream.addedReferer)
    }

    func testJSONPayloadAndSynthesisedReferer() throws {
        let content = #"{"url":"\#(mediaURL)","headers":{"Accept":"application/vnd.apple.mpegurl"}}"#
        let stream = try ResolveVideoStreamUseCase.stream(
            content: content,
            baseURL: "https://m.jysct15.com/detail/1",
            sourceHeaders: [:],
            referer: "https://m.jysct15.com/detail/1",
            syntax: .extended,
            cookies: { _ in [] }
        )
        XCTAssertEqual(stream.url.absoluteString, mediaURL)
        XCTAssertEqual(stream.headers["Accept"], "application/vnd.apple.mpegurl")
        XCTAssertEqual(stream.headers["Referer"], "https://m.jysct15.com/detail/1")
        XCTAssertTrue(stream.addedReferer)
        XCTAssertNil(stream.withoutAddedReferer().headers["Referer"])
        XCTAssertFalse(stream.headers["User-Agent"]?.isEmpty ?? true)
    }

    func testInvalidPayloadDoesNotProduceAStream() {
        XCTAssertThrowsError(try ResolveVideoStreamUseCase.stream(
            content: #"{"code":122012,"msg":"应用签名不可为空"}"#,
            baseURL: "https://m.jysct15.com/",
            sourceHeaders: [:],
            referer: nil,
            syntax: .extended,
            cookies: { _ in [] }
        ))
        XCTAssertThrowsError(try ResolveVideoStreamUseCase.stream(
            content: "not a video address",
            baseURL: "https://m.jysct15.com/",
            sourceHeaders: [:],
            referer: nil,
            syntax: .extended,
            cookies: { _ in [] }
        ))
    }

    @MainActor
    func testCatalogRefreshDoesNotStrandTheSameEpisode() async throws {
        let suite = "video-playback-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let chapter = ChapterItem(sourceID: "y5", title: "第1集", url: "https://m.jysct15.com/api/episode?id=1&nid=2", index: 0)
        let refreshed = ChapterItem(sourceID: "y5", title: "第1集", url: chapter.url, index: 0)
        var loaded = false
        let model = VideoPlayerViewModel(
            bookID: "y5::book", bookTitle: "Y5", chapter: chapter,
            chapters: [chapter], chapterListLoader: { loaded = true; return [refreshed, ChapterItem(sourceID: "y5", title: "第2集", url: "https://m.jysct15.com/api/episode?id=1&nid=3", index: 1)] },
            defaults: defaults, player: AVPlayer(),
            resolveStream: { _, _, _, _ in throw ReaderError.parserFailure("fixture") }
        )
        await model.start()
        let deadline = ProcessInfo.processInfo.systemUptime + 5
        while model.errorMessage == nil, ProcessInfo.processInfo.systemUptime < deadline {
            await Task.yield()
        }
        XCTAssertTrue(loaded)
        XCTAssertEqual(model.currentChapter.url, chapter.url)
        XCTAssertEqual(model.chapters.count, 2)
        XCTAssertNotNil(model.errorMessage, "The resolver failure must leave a visible error, not a stuck spinner")
    }
}