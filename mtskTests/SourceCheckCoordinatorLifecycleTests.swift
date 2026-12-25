import Foundation
import XCTest
import UIKit
@testable import mtsk

@MainActor
final class SourceCheckCoordinatorLifecycleTests: XCTestCase {
    private func makeFixture(
        runner: GatedSourceCheckRunner = GatedSourceCheckRunner(),
        aliases: [String] = ["甲", "乙", "丙", "丁", "戊"]
    ) async throws -> Fixture {
        let filename = "source-check-coordinator-\(UUID().uuidString).sqlite"
        let directory = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(filename + suffix))
            }
        }
        let database = Database(filename: filename)
        let repository = SQLiteSourceRepository(database: database)
        let importer = ImportSourcesUseCase(
            validator: SourceValidator(environment: .current), normalizer: SourceNormalizer(),
            repository: repository, logger: AppLogger(), xbsDecoder: XBSDecoder()
        )
        for (index, alias) in aliases.enumerated() {
            let base = "https://source-\(index).example"
            let json = "{\"bookSourceName\":\"\(alias)\",\"bookSourceUrl\":\"\(base)\",\"searchUrl\":\"\(base)/search?key={{key}}\"}"
            _ = try await importer.execute(rawJSON: json)
        }
        let service = SourceCheckService(
            sourceRepository: repository, runner: runner,
            timeout: 5, options: SourceCheckOptions(checkSearch: true, checkDiscovery: false,
                checkInfo: false, checkCategory: false, checkContent: false, mode: .quick)
        )
        let coordinator = SourceCheckCoordinator(
            checkService: service, quickCheckService: service, readingCheckService: service,
            sourceRepository: repository, jobRepository: SQLiteSourceCheckJobRepository(database: database),
            logger: AppLogger()
        )
        return Fixture(database: database, repository: repository, coordinator: coordinator, runner: runner)
    }

    func testPauseResumeKeepsQueuedWorkAndCompletesEveryTarget() async throws {
        let fixture = try await makeFixture()
        let sources = try await fixture.repository.fetchAll()
        let jobID = await fixture.coordinator.startJob(targets: sources, mode: .quick)
        let concurrency = SourceCheckCoordinator.maxConcurrency(
            mode: .quick,
            thermalState: ProcessInfo.processInfo.thermalState,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
        try XCTSkipUnless(concurrency > 0, "Source checks are intentionally held while the device is thermally constrained")
        let allInFlightStarted = await fixture.runner.waitUntilStarted(atLeast: concurrency)
        XCTAssertTrue(allInFlightStarted, "All currently reserved source checks must enter the gated runner before pause")
        fixture.coordinator.pause()
        let startedAtPause = await fixture.runner.startedCount
        await fixture.runner.releaseAll()
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertTrue(fixture.coordinator.isPaused)
        let startedWhilePaused = await fixture.runner.startedCount
        XCTAssertEqual(startedWhilePaused, startedAtPause,
                       "Paused worker must leave queued items undispatched")
        let checkpointed = try await fixture.jobItems(jobID: jobID.uuidString)
        XCTAssertLessThan(checkpointed.filter { $0.status.isTerminal }.count, sources.count)

        fixture.coordinator.resume()
        await fixture.runner.allowImmediateCompletions()
        await fixture.coordinator.waitForCompletion(jobID: jobID)
        let finished = try await fixture.jobItems(jobID: jobID.uuidString)
        XCTAssertEqual(finished.count, sources.count)
        XCTAssertTrue(finished.allSatisfy(\.status.isTerminal))
        XCTAssertEqual(fixture.coordinator.activeJob?.status, .done)
    }

    func testBackgroundAutoPauseResumesOnlyItsOwnPause() async throws {
        let fixture = try await makeFixture(aliases: ["甲"])
        let sourceRows = try await fixture.repository.fetchAll()
        let source = try XCTUnwrap(sourceRows.first)
        let jobID = await fixture.coordinator.startJob(targets: [source], mode: .quick)
        let backgroundStarted = await fixture.runner.waitUntilStarted(atLeast: 1)
        XCTAssertTrue(backgroundStarted, "Background-pause check must actually start")
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        await Task.yield()
        XCTAssertTrue(fixture.coordinator.isPaused)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await Task.yield()
        XCTAssertFalse(fixture.coordinator.isPaused)
        await fixture.runner.releaseAll()
        await fixture.coordinator.waitForCompletion(jobID: jobID)

        let second = try await makeFixture(aliases: ["己"])
        let secondSourceRows = try await second.repository.fetchAll()
        let secondSource = try XCTUnwrap(secondSourceRows.first)
        let secondJobID = await second.coordinator.startJob(targets: [secondSource], mode: .quick)
        let manualStarted = await second.runner.waitUntilStarted(atLeast: 1)
        XCTAssertTrue(manualStarted, "Manual-pause check must actually start")
        second.coordinator.pause()
        NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        await Task.yield()
        XCTAssertTrue(second.coordinator.isPaused, "Foreground must not undo a user-owned pause")
        second.coordinator.resume()
        await second.runner.releaseAll()
        await second.coordinator.waitForCompletion(jobID: secondJobID)
    }

    func testCancelPersistsTerminalJobAndClearsRemainingQueue() async throws {
        let fixture = try await makeFixture(aliases: ["甲", "乙", "丙", "丁"])
        let sources = try await fixture.repository.fetchAll()
        let jobID = await fixture.coordinator.startJob(targets: sources, mode: .quick)
        let checkStarted = await fixture.runner.waitUntilStarted(atLeast: 1)
        XCTAssertTrue(checkStarted, "A check must be in flight before cancellation")
        fixture.coordinator.pause()
        fixture.coordinator.cancel()
        await fixture.runner.releaseAll()
        await fixture.coordinator.waitForCompletion(jobID: jobID)

        let storedJob = try await fixture.jobRepository.fetchJob(id: jobID.uuidString)
        let job = try XCTUnwrap(storedJob)
        let items = try await fixture.jobItems(jobID: jobID.uuidString)
        XCTAssertEqual(job.status, .cancelled)
        XCTAssertEqual(fixture.coordinator.display.jobID, jobID.uuidString)
        XCTAssertEqual(fixture.coordinator.display.isResumable, false)
        XCTAssertTrue(items.allSatisfy { $0.status == .cancelled || $0.status.isTerminal })
        XCTAssertEqual(items.count, sources.count)
    }

    func testRelaunchMarksRunningCheckpointInterruptedAndResumeSkipsFinishedItems() async throws {
        let runner = GatedSourceCheckRunner(immediate: true)
        let fixture = try await makeFixture(runner: runner, aliases: ["甲", "乙"])
        let sources = try await fixture.repository.fetchAll().sorted { $0.alias < $1.alias }
        let job = SourceCheckJobRecord(jobID: UUID().uuidString, keyword: "我的", mode: SourceCheckMode.quick.rawValue,
                                       status: .running, totalCount: 2, autoDisable: true)
        try await fixture.jobRepository.saveJob(job)
        try await fixture.jobRepository.saveItem(SourceCheckItemRecord(
            jobID: job.jobID, sourceAlias: sources[0].alias, sourceName: sources[0].source.sourceName,
            sourceRevision: sources[0].updatedAt.timeIntervalSince1970, status: .passed,
            outcomeRaw: SourceCheckOutcome.success.rawValue, finishedAt: Date()
        ))
        try await fixture.jobRepository.saveItem(SourceCheckItemRecord(
            jobID: job.jobID, sourceAlias: sources[1].alias, sourceName: sources[1].source.sourceName,
            sourceRevision: sources[1].updatedAt.timeIntervalSince1970, status: .running,
            startedAt: Date()
        ))

        await fixture.coordinator.refreshResumable()
        XCTAssertEqual(fixture.coordinator.resumableJob?.jobID, job.jobID)
        XCTAssertEqual(fixture.coordinator.resumablePendingCount, 1)
        let interrupted = try await fixture.jobItems(jobID: job.jobID)
        XCTAssertEqual(interrupted.first(where: { $0.sourceAlias == sources[1].alias })?.status, .interrupted)

        let resumed = await fixture.coordinator.resumeJob(id: try XCTUnwrap(UUID(uuidString: job.jobID)))
        XCTAssertTrue(resumed)
        await fixture.coordinator.waitForCompletion(jobID: UUID(uuidString: job.jobID)!)
        let calls = await runner.startedAliases
        XCTAssertEqual(calls, [sources[1].alias], "Finished item must not be re-run")
        let finalItems = try await fixture.jobItems(jobID: job.jobID)
        XCTAssertEqual(finalItems.first(where: { $0.sourceAlias == sources[0].alias })?.status, .passed)
        XCTAssertTrue(finalItems.allSatisfy(\.status.isTerminal))
    }

    func testStaleSourceRevisionDropsLateVerdictAndAutoDisableUsesDeterministicFailure() async throws {
        let fixture = try await makeFixture(aliases: ["甲"])
        let sourceRows = try await fixture.repository.fetchAll()
        let source = try XCTUnwrap(sourceRows.first)
        let jobID = await fixture.coordinator.startJob(targets: [source], mode: .quick)
        let staleCheckStarted = await fixture.runner.waitUntilStarted(atLeast: 1)
        XCTAssertTrue(staleCheckStarted, "Stale-revision check must actually start")
        let changedJSON = "{\"bookSourceName\":\"甲新版\",\"bookSourceUrl\":\"\(source.source.sourceUrl)\",\"searchUrl\":\"\(source.source.sourceUrl)/new?key={{key}}\"}"
        let changedBook = try LegadoSourceAdapter.decodeBookSource(fromRawJSON: changedJSON)
        let changed = StoredSource(alias: source.alias, rawJSON: changedJSON, importedAt: source.importedAt,
            updatedAt: source.updatedAt.addingTimeInterval(5), source: changedBook,
            normalized: SourceNormalizer().normalize(alias: source.alias, source: changedBook))
        _ = try await fixture.repository.upsert(changed)
        await fixture.runner.releaseAll()
        await fixture.coordinator.waitForCompletion(jobID: jobID)
        XCTAssertEqual(fixture.coordinator.results[source.alias]?.outcome, .skipped,
                       "Atomic source revision mismatch must discard the late check result")

        let disable = try await makeFixture(runner: GatedSourceCheckRunner(immediate: true), aliases: ["乙"])
        let disableRows = try await disable.repository.fetchAll()
        let disableSource = try XCTUnwrap(disableRows.first)
        let disableJob = await disable.coordinator.startJob(targets: [disableSource], mode: .quick, autoDisable: true)
        await disable.coordinator.waitForCompletion(jobID: disableJob)
        let storedSource = try await disable.repository.fetchSource(alias: disableSource.alias)
        let stored = try XCTUnwrap(storedSource)
        XCTAssertEqual(stored.source.enable, 0, "Deterministic empty-search failure may auto-disable")
    }
}

@MainActor
private struct Fixture {
    let database: Database
    let repository: SQLiteSourceRepository
    let coordinator: SourceCheckCoordinator
    let runner: GatedSourceCheckRunner
    var jobRepository: SQLiteSourceCheckJobRepository { SQLiteSourceCheckJobRepository(database: database) }

    func jobItems(jobID: String) async throws -> [SourceCheckItemRecord] {
        try await jobRepository.items(jobID: jobID)
    }
}

private actor GatedSourceCheckRunner: SourceActionRunning {
    private var started = 0
    private var aliases: [String] = []
    private var immediate: Bool
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(immediate: Bool = false) { self.immediate = immediate }

    var startedCount: Int { started }
    var startedAliases: [String] { aliases }

    func waitUntilStarted(atLeast target: Int) async -> Bool {
        for _ in 0..<200 {
            if started >= target { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return false
    }

    func allowImmediateCompletions() { immediate = true }

    func releaseAll() {
        immediate = true
        let current = waiters
        waiters.removeAll()
        current.forEach { $0.resume() }
    }

    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        started += 1
        aliases.append(source.id)
        if !immediate {
            await withCheckedContinuation { waiters.append($0) }
        }
        let report = SourceRunReport(sourceID: source.id, sourceName: source.sourceName, actionID: "search",
            success: true, runtimeEngine: "fixture", requestURL: nil, message: nil, elapsedMs: 1)
        return ([], report)
    }

    func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?, extraFilters: [String: String], actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) { throw ReaderError.invalidRequestInfo }
    func runChapterReviews(source: NormalizedBookSource, chapterURL: String, title: String?, nextChapterURL: String?) async throws -> ([LegadoChapterReviewItem], SourceRunReport) { throw ReaderError.invalidRequestInfo }
}
