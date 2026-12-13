import AVFoundation
import XCTest
@testable import mtsk

/// Opt-in real-network regression for the reported Y5 video source.
///
/// Enable with `MTSK_LIVE_VIDEO_SOURCE=1` (CI also accepts the same value
/// prefixed with `SIMCTL_CHILD_`). The optional `MTSK_LIVE_VIDEO_SOURCE_URL`
/// may point at the import URL, an already-downloaded source JSON file, or a
/// `file://` URL. Normal CI must not run this class without that flag.
@MainActor
final class Y5VideoLiveTests: XCTestCase {
    private static let defaultSourceURL = "https://shuyuan-api.yiove.com/import/book-source/b1221c23-7bf4-42f3-aabc-80f5c65c69d6"

    private var isEnabled: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["MTSK_LIVE_VIDEO_SOURCE"] == "1"
            || env["SIMCTL_CHILD_MTSK_LIVE_VIDEO_SOURCE"] == "1"
    }

    func testY5VideoCatalogResolveAndAVPlayerReady() async throws {
        try XCTSkipUnless(isEnabled, "Set MTSK_LIVE_VIDEO_SOURCE=1 to run the real Y5 video regression")
        let container = DependencyContainer(databaseFilename: "y5-live-\(UUID().uuidString).sqlite")
        let sourceData = try await loadSourceData()
        _ = try await container.importSourcesUseCase.execute(rawData: sourceData, fileExtension: "json")
        let stored = try await container.sourceRepository.fetchAllForBackup()
        let source = try XCTUnwrap(stored.first { $0.source.sourceUrl.contains("jysct15") })
        let alias = source.alias

        let detailURL = try await liveDetailURL()
        let bookContext = ["bookUrl": detailURL, "tocUrl": detailURL, "url": detailURL]
        _ = try await container.fetchBookDetailUseCase.execute(
            sourceID: alias, detailURL: detailURL, book: bookContext
        )
        let (chapters, _) = try await container.fetchChapterListUseCase.execute(
            sourceID: alias, chapterListURL: detailURL, forceRefresh: true, bookContext: bookContext
        )
        let episode = try XCTUnwrap(chapters.first { !$0.isVolume && !$0.url.isEmpty })
        XCTAssertFalse(episode.url.isEmpty)

        let (content, _) = try await container.fetchChapterContentUseCase.execute(
            sourceID: alias,
            chapterURL: episode.url,
            nextChapterURL: nil,
            forceRefresh: true,
            chapterTitle: episode.title,
            bookContext: bookContext,
            chapterVariables: episode.ruleVariables,
            validateReadability: false
        )
        let raw = content.rawContent.isEmpty ? content.cleanContent : content.rawContent
        XCTAssertFalse(raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       "The content rule returned no playable address")

        let stream = try await ResolveVideoStreamUseCase(
            fetchChapterContentUseCase: container.fetchChapterContentUseCase,
            sourceRepository: container.sourceRepository
        ).execute(
            chapter: episode, nextChapterURL: nil, bookContext: bookContext, forceRefresh: true
        )
        XCTAssertEqual(stream.url.pathExtension.lowercased(), "m3u8")
        XCTAssertTrue(stream.url.absoluteString.contains("auth_key="))

        // Exercise the production view-model and an attached AVPlayer, not a
        // detached AVPlayerItem whose status never leaves `.unknown`.
        let model = VideoPlayerViewModel(
            bookID: "y5-live::\(alias)",
            bookTitle: source.source.sourceName,
            bookDetailURL: detailURL,
            sourceName: source.source.sourceName,
            chapter: episode,
            chapters: chapters,
            player: AVPlayer(),
            resolveStream: { chapter, next, context, refresh in
                try await ResolveVideoStreamUseCase(
                    fetchChapterContentUseCase: container.fetchChapterContentUseCase,
                    sourceRepository: container.sourceRepository
                ).execute(chapter: chapter, nextChapterURL: next, bookContext: context, forceRefresh: refresh)
            }
        )
        await model.start()
        let deadline = ProcessInfo.processInfo.systemUptime + 45
        while model.phase != .playing, model.errorMessage == nil,
              ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertEqual(model.phase, .playing, model.errorMessage ?? "AVPlayer did not start the live stream")
        let timeDeadline = ProcessInfo.processInfo.systemUptime + 15
        while model.currentTime <= 0, model.errorMessage == nil,
              ProcessInfo.processInfo.systemUptime < timeDeadline {
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTAssertGreaterThan(model.currentTime, 0, "AVPlayer reported playing but never advanced currentTime")
        model.stop()
    }

    private func loadSourceData() async throws -> Data {
        let raw = ProcessInfo.processInfo.environment["MTSK_LIVE_VIDEO_SOURCE_URL"] ?? Self.defaultSourceURL
        if raw.hasPrefix("file://") || FileManager.default.fileExists(atPath: raw) {
            return try Data(contentsOf: URL(fileURLWithPath: raw.replacingOccurrences(of: "file://", with: "")))
        }
        let url = try XCTUnwrap(URL(string: raw))
        let (data, response) = try await URLSession.shared.data(from: url)
        if let http = response as? HTTPURLResponse {
            XCTAssertEqual(http.statusCode, 200)
        }
        return data
    }

    private func liveDetailURL() async throws -> String {
        if let override = ProcessInfo.processInfo.environment["MTSK_LIVE_VIDEO_DETAIL_URL"],
           !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return override
        }
        // A concrete detail page is more deterministic than parsing the
        // JavaScript-heavy mobile home page. The import source itself still
        // comes from the same Y5 site and its rules are exercised above.
        return "https://m.jysct15.com/detail/148644"
    }
}
