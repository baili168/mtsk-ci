import Foundation
import UIKit
import XCTest
@testable import mtsk

@MainActor
final class ReadAloudPauseSyncTests: XCTestCase {
    private let bookID = "pause-source::https://pause.example/book"

    func testDeletingAnotherBookDoesNotCancelActiveListeningCheckpoint() async throws {
        try await withFixture { session, player, _, listening, sync in
            session.startFromSource(context: context, source: Chapters(), startChapterIndex: 0,
                                    voiceProfile: .defaultSystem, singleVoiceOnly: true)
            await eventually { session.phase == .playing }
            player.onSystemSpeechRange?(NSRange(location: 8, length: 1))
            let expected = try XCTUnwrap(session.currentResumeProgress)
            session.scheduleReadAloudProgressSave()
            await session.abandonResume(for: "other::https://pause.example/different")
            XCTAssertEqual(session.phase, .playing)
            // No manual flush: only the pending debounce should publish this checkpoint.
            let deadline = ProcessInfo.processInfo.systemUptime + 5
            while sync.count == 0 && ProcessInfo.processInfo.systemUptime < deadline {
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            XCTAssertGreaterThan(sync.count, 0)
            let saved = try await listening.fetch(bookID: bookID)
            XCTAssertEqual(saved?.textOffset, expected.textOffset)
            await session.abandonResume(for: bookID)
            XCTAssertNil(session.currentResumeProgress)
            XCTAssertFalse(player.isPlaying)
        }
    }

    func testFirstPlayingPauseSynchronizesAndKeepsResumePosition() async throws {
        try await withFixture { session, player, reading, listening, sync in
            let source = Chapters()
            session.startFromSource(context: context, source: source, startChapterIndex: 0,
                                    voiceProfile: .defaultSystem, singleVoiceOnly: true)
            await eventually { session.phase == .playing }
            XCTAssertEqual(player.playCount, 1)
            player.onSystemSpeechRange?(NSRange(location: 8, length: 1))
            let position = try XCTUnwrap(session.currentResumeProgress)
            player.onRemoteCommand?(.pause)
            await session.flushReadAloudProgress()
            let stored = try await reading.fetch(bookID: bookID)
            let resumed = try await listening.fetch(bookID: bookID)
            XCTAssertEqual(session.phase, .paused)
            XCTAssertEqual(stored?.locator?.textOffset, position.textOffset)
            XCTAssertEqual(stored?.chapterURL, position.chapterURL)
            XCTAssertEqual(resumed?.textOffset, position.textOffset)
            XCTAssertEqual(sync.count, 1)
        }
    }

    func testRepeatedRemotePauseCannotOverwriteNewerManualReadingPosition() async throws {
        try await withFixture { session, player, reading, listening, sync in
            session.startFromSource(context: context, source: Chapters(), startChapterIndex: 0,
                                    voiceProfile: .defaultSystem, singleVoiceOnly: true)
            await eventually { session.phase == .playing }
            player.onSystemSpeechRange?(NSRange(location: 8, length: 1))
            player.onRemoteCommand?(.pause)
            await session.flushReadAloudProgress()
            let savedA = try await reading.fetch(bookID: bookID)
            let a = try XCTUnwrap(savedA)
            let b = manualReading(offset: 40, updatedAt: max(Date(), a.updatedAt.addingTimeInterval(0.001)))
            try await reading.save(b)
            // Make a buggy re-stamped A strictly newer than B, so the repository timestamp guard cannot hide it.
            while Date() <= b.updatedAt { await Task.yield() }
            player.onRemoteCommand?(.pause)
            player.onRemoteCommand?(.pause)
            await session.flushReadAloudProgress()
            let after = try await reading.fetch(bookID: bookID)
            let resume = try await listening.fetch(bookID: bookID)
            let kept = try XCTUnwrap(after)
            XCTAssertEqual(kept.locator?.textOffset, 40)
            XCTAssertEqual(kept.chapterURL, b.chapterURL)
            XCTAssertEqual(kept.updatedAt.timeIntervalSince1970, b.updatedAt.timeIntervalSince1970, accuracy: 0.01,
                           "A repeated Pause must not make the old listening cue newer than reading B")
            XCTAssertEqual(sync.count, 1, "Only the first valid pause boundary synchronizes reading")
            XCTAssertEqual(resume?.textOffset, 8, "Listening retains its independent resume position A")
            XCTAssertEqual(session.phase, .paused)
        }
    }

    func testPauseWhileInitialChapterPreparesDoesNotAutoplayOrSynchronizeReading() async throws {
        try await withFixture { session, player, reading, _, sync in
            let source = Chapters(heldIndex: 0)
            let before = try await reading.fetch(bookID: bookID)
            session.startFromSource(context: context, source: source, startChapterIndex: 0,
                                    voiceProfile: .defaultSystem, singleVoiceOnly: true)
            XCTAssertEqual(session.phase, .preparing)
            player.onRemoteCommand?(.pause)
            XCTAssertEqual(session.phase, .paused)
            await source.release()
            await eventually { !session.segments.isEmpty && session.phase == .paused }
            await session.flushReadAloudProgress()
            XCTAssertEqual(player.playCount, 0, "Finishing chapter preparation must preserve the pause intent")
            XCTAssertEqual(sync.count, 0)
            let after = try await reading.fetch(bookID: bookID)
            XCTAssertEqual(after, before)
            session.resume()
            await eventually { session.phase == .playing }
            XCTAssertEqual(player.playCount, 1, "Explicit Play still starts the prepared system utterance")
        }
    }

    func testPauseWhileTransitioningKeepsTheNewChapterPaused() async throws {
        try await withFixture { session, player, _, _, sync in
            let source = Chapters(heldIndex: 1)
            session.startFromSource(context: context, source: source, startChapterIndex: 0,
                                    voiceProfile: .defaultSystem, singleVoiceOnly: true)
            await eventually { session.phase == .playing }
            session.jumpToChapter(index: 1)
            XCTAssertEqual(session.phase, .transitioningChapter)
            player.onRemoteCommand?(.pause)
            await session.flushReadAloudProgress()
            XCTAssertEqual(sync.count, 1, "Transitioning is a valid boundary, matching stop()")
            let previousPlays = player.playCount
            await source.release()
            await eventually { session.currentChapterIndex == 1 && session.phase == .paused }
            await session.flushReadAloudProgress()
            XCTAssertEqual(player.playCount, previousPlays)
            XCTAssertEqual(sync.count, 1)
            player.onRemoteCommand?(.pause)
            await session.flushReadAloudProgress()
            XCTAssertEqual(sync.count, 1)
            session.resume()
            await eventually { session.phase == .playing }
            XCTAssertEqual(player.playCount, previousPlays + 1)
        }
    }

    func testBackgroundFlushTaskEndsExactlyOnceWhenExpirationRacesCompletion() throws {
        let taskID = UIBackgroundTaskIdentifier(rawValue: 4242)
        let endLock = NSLock()
        var ended: [UIBackgroundTaskIdentifier] = []
        var expiration: (() -> Void)?
        let keepAlive = BackgroundPlaybackKeepAlive(isBackground: { true },
            beginTask: { _, handler in
                expiration = handler
                return taskID
            },
            endTask: { id in
                endLock.lock()
                ended.append(id)
                endLock.unlock()
            })

        keepAlive.begin(name: "test.readaloud.flush")
        let onExpire = try XCTUnwrap(expiration)
        onExpire()
        keepAlive.end()
        onExpire()

        endLock.lock()
        let completedIDs = ended
        endLock.unlock()
        XCTAssertEqual(completedIDs, [taskID])
        XCTAssertEqual(keepAlive.endCount, 1)
        XCTAssertFalse(keepAlive.isHolding)
    }

    func testBackgroundFlushExpirationBeforeBeginReturnsStillEndsRealTaskOnce() {
        let taskID = UIBackgroundTaskIdentifier(rawValue: 4243)
        var ended: [UIBackgroundTaskIdentifier] = []
        let keepAlive = BackgroundPlaybackKeepAlive(isBackground: { true },
            beginTask: { _, handler in
                handler() // Expiration may race the handle assignment.
                return taskID
            },
            endTask: { ended.append($0) })

        keepAlive.begin(name: "test.readaloud.flush")
        keepAlive.end()

        XCTAssertEqual(ended, [taskID])
        XCTAssertEqual(keepAlive.endCount, 1)
        XCTAssertFalse(keepAlive.isHolding)
    }

    private var context: ReadAloudBookContext {
        ReadAloudBookContext(bookID: bookID, bookTitle: "Pause test", author: "", coverURL: "")
    }

    private func manualReading(offset: Int, updatedAt: Date) -> ReadingProgressEntry {
        let url = "https://pause.example/chapter/0"
        let locator = ReaderLocator(bookID: bookID, sourceID: "pause-source", chapterID: "pause-chapter-0",
            chapterURL: url, chapterTitle: "Chapter 0", chapterIndex: 0, paragraphIndex: 0,
            textOffset: offset, scrollOffset: 0, pageIndex: 0, totalPages: 1, progressPercent: 0,
            fontSize: 20, lineHeight: 24, screenSize: .zero, readingMode: .paged, updatedAt: updatedAt)
        return ReadingProgressEntry(bookID: bookID, bookTitle: "Pause test", author: "", coverURL: "",
            coverLocalPath: "", chapterURL: url, chapterTitle: "Chapter 0", offset: 0,
            createdAt: Date(timeIntervalSince1970: 1), updatedAt: updatedAt, locator: locator)
    }

    private func eventually(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        while !predicate(), ProcessInfo.processInfo.systemUptime < deadline { await Task.yield() }
        XCTAssertTrue(predicate(), "Session did not reach the expected playback state", file: file, line: line)
    }

    @MainActor private final class SyncCount { var count = 0 }

    private func withFixture(_ body: (ReadAloudSessionStore, Player, SQLiteProgressRepository,
                                     SQLiteReadAloudProgressRepository, SyncCount) async throws -> Void) async throws {
        let suite = "pause-sync-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let databaseDirectory = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        defer {
            for suffix in ["", "-shm", "-wal"] {
                try? FileManager.default.removeItem(at: databaseDirectory.appendingPathComponent(suite + ".sqlite" + suffix))
            }
        }
        let database = Database(filename: suite + ".sqlite")
        let reading = SQLiteProgressRepository(database: database)
        let listening = SQLiteReadAloudProgressRepository(database: database)
        try await reading.save(manualReading(offset: 1, updatedAt: Date(timeIntervalSince1970: 1)))
        let player = Player()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = ReadAloudSessionStore(playbackController: player,
            playbackOwnership: PlaybackOwnership(notificationCenter: NotificationCenter()),
            backgroundKeepAlive: BackgroundPlaybackKeepAlive(isBackground: { false }),
            roleStore: SpeechRoleStore(defaults: defaults), audioCache: TTSAudioCache(customDirectoryURL: root),
            premiumGateProvider: { nil })
        let sync = SyncCount()
        let useCase = SyncReadingProgressFromReadAloudUseCase(progressRepository: reading)
        session.configureResumePersistence(progressRepository: listening, syncReadingProgress: { entry in
            sync.count += 1
            _ = try await useCase.execute(entry)
        })
        do {
            try await body(session, player, reading, listening, sync)
        } catch {
            session.stop()
            await session.debugResetResumePersistence()
            throw error
        }
        session.stop()
        await session.debugResetResumePersistence()
    }

    private actor Chapters: ReadAloudChapterSource {
        private let heldIndex: Int?
        private var released = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        init(heldIndex: Int? = nil) { self.heldIndex = heldIndex }
        func release() {
            released = true
            let pending = waiters
            waiters.removeAll()
            for waiter in pending { waiter.resume() }
        }
        func chapter(at index: Int) async throws -> ReadAloudChapter? {
            guard (0...1).contains(index) else { return nil }
            if heldIndex == index && !released { await withCheckedContinuation { waiters.append($0) } }
            try Task.checkCancellation()
            return ReadAloudChapter(index: index, title: "Chapter \(index)",
                text: "第一句用于测试暂停。第二句用于验证阅读位置不会被旧的听书进度覆盖。第三句继续保留足够的正文长度。",
                sourceID: "pause-source", chapterID: "pause-chapter-\(index)", chapterURL: "https://pause.example/chapter/\(index)")
        }
        func nextReadableChapter(after index: Int) async throws -> ReadAloudChapter? { nil }
        func previousReadableChapter(before index: Int) async throws -> ReadAloudChapter? { nil }
    }

    @MainActor private final class Player: AudioPlaybackControlling {
        var isPlaying = false
        var isSystemSpeech = false
        var systemSpeechBaseOffset = 0
        var supportsTimeSeek: Bool { false }
        var hasSeekableAudio: Bool { false }
        var currentTime: TimeInterval { 0 }
        var duration: TimeInterval { 10 }
        var onPlaybackStateChanged: ((Bool) -> Void)?
        var onPlaybackFinished: (() -> Void)?
        var onPlaybackError: ((Error) -> Void)?
        var onPlaybackPausedExternally: (() -> Void)?
        var onPlaybackShouldResumeExternally: (() -> Void)?
        var onSystemSpeechRange: ((NSRange) -> Void)?
        var onRemoteCommand: ((AudioPlaybackRemoteCommand) -> Void)?
        var onQueuedSegmentAdvanced: ((String, TimeInterval) -> Void)?
        private(set) var playCount = 0
        func play(source: TTSSynthesisOutput, rate: Float, systemBaseOffset: Int) throws {
            playCount += 1
            if case .system = source { isSystemSpeech = true }
            systemSpeechBaseOffset = systemBaseOffset
            isPlaying = true
            onPlaybackStateChanged?(true)
        }
        func resume() { isPlaying = true; onPlaybackStateChanged?(true) }
        func pause() { isPlaying = false; onPlaybackStateChanged?(false) }
        func stop() { resetPlayback() }
        func resetPlayback() { isPlaying = false; isSystemSpeech = false; onPlaybackStateChanged?(false) }
        func seek(to position: TimeInterval) {}
        func setRate(_ rate: Float) {}
        func clearNowPlaying() {}
        func updateNowPlaying(title: String, author: String, chapterTitle: String, coverImage: UIImage?,
                              elapsedOverride: TimeInterval?, durationOverride: TimeInterval?) {}
    }
}
