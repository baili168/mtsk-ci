import Combine
import Foundation
import XCTest
@testable import mtsk

/// Uses the real view model, search use case, filtering and result merger.
/// Source requests have explicit gates; expectations wait for observable events.
/// The two throttle regressions also inject cumulative observer snapshots and
/// retain the actual private Task so cancellation must finish before assertions.
@MainActor
final class SearchCompletionStateTests: XCTestCase {
    func testMultipleSourcesStreamAndFinalResponseKeepsEverySource() async throws {
        let harness = try makeHarness(maxSearchConcurrency: 3)
        let firstResult = harness.expectResults(["keyword-A"])
        let search = harness.startSearch(keyword: "keyword")
        let first = try await harness.waitForRequest(alias: "A", keyword: "keyword")
        await harness.runner.release(first)
        try await harness.wait(for: firstResult)

        XCTAssertTrue(harness.model.isSearching)
        XCTAssertEqual(harness.model.targetSourceCount, 3)
        XCTAssertEqual(harness.model.completedSourceCount, 1)
        XCTAssertEqual(harness.model.rawItems.map(\.sourceID), ["A"])
        XCTAssertEqual(harness.model.reports.map(\.sourceID), ["A"])

        // Opening the gates also admits sources not yet scheduled. This does not
        // depend on the device's thermal-state concurrency limit.
        await harness.runner.releaseAll(keyword: "keyword")
        try await harness.waitForTask(search, description: "all sources finished")

        XCTAssertEqual(Set(harness.model.results.map(\.bookName)), ["keyword-A", "keyword-B", "keyword-C"])
        XCTAssertEqual(Set(harness.model.rawItems.map(\.sourceID)), ["A", "B", "C"])
        XCTAssertEqual(Set(harness.model.reports.map(\.sourceID)), ["A", "B", "C"])
        XCTAssertEqual(harness.model.reports.count, 3)
        XCTAssertEqual(harness.model.successfulSourceCount, 3)
        XCTAssertFalse(harness.model.isSearching)
        XCTAssertNil(harness.model.errorMessage)
        XCTAssertEqual(harness.model.sessionState.results, harness.model.results)
        XCTAssertEqual(Set(harness.model.sessionState.perSourceStates.keys), ["A", "B", "C"])
    }

    func testRepeatedSubmissionWhileRunningDoesNotClearResultsOrRestartSources() async throws {
        let harness = try makeHarness()
        let firstResult = harness.expectResults(["keyword-A"])
        let search = harness.startSearch(keyword: "keyword")
        let first = try await harness.waitForRequest(alias: "A", keyword: "keyword")
        await harness.runner.release(first)
        try await harness.wait(for: firstResult)
        _ = try await harness.waitForRequest(alias: "B", keyword: "keyword")

        let before = harness.model.results
        let runID = harness.model.sessionState.runID
        let callsBefore = await harness.runner.calls
        let duplicate = harness.startSearch(keyword: "keyword", force: false)
        try await harness.waitForTask(duplicate, description: "duplicate active submission returned")
        let callsAfter = await harness.runner.calls

        XCTAssertEqual(harness.model.results, before)
        XCTAssertEqual(harness.model.sessionState.runID, runID)
        XCTAssertEqual(callsAfter, callsBefore)
        XCTAssertTrue(harness.model.isSearching)
        await harness.runner.releaseAll(keyword: "keyword")
        try await harness.waitForTask(search, description: "original search finished")
        XCTAssertEqual(harness.model.results.count, 3)
    }

    func testRepeatedSubmissionAfterCompletionDoesNotClearResultsOrRestartSources() async throws {
        let harness = try makeHarness()
        let search = harness.startSearch(keyword: "keyword")
        await harness.runner.releaseAll(keyword: "keyword")
        try await harness.waitForTask(search, description: "initial search finished")

        let before = harness.model.results
        let reportsBefore = harness.model.reports
        let runID = harness.model.sessionState.runID
        let callsBefore = await harness.runner.calls
        XCTAssertEqual(before.count, 3)
        XCTAssertEqual(callsBefore.count, 3)

        let duplicate = harness.startSearch(keyword: "keyword", force: false)
        try await harness.waitForTask(duplicate, description: "duplicate completed submission returned")
        let callsAfter = await harness.runner.calls

        XCTAssertEqual(harness.model.results, before)
        XCTAssertEqual(harness.model.reports, reportsBefore)
        XCTAssertEqual(harness.model.sessionState.runID, runID)
        // An array of invocations detects a repeated batch that an alias Set hides.
        XCTAssertEqual(callsAfter, callsBefore)
        XCTAssertFalse(harness.model.isSearching)
    }

    func testCompletedSignatureCannotReuseDifferentResultsAfterCancelledQuery() async throws {
        let harness = try makeHarness()
        let completedA = harness.startSearch(keyword: "A")
        for alias in ["A", "B", "C"] {
            let request = try await harness.waitForRequest(alias: alias, keyword: "A")
            await harness.runner.release(request)
        }
        try await harness.waitForTask(completedA, description: "query A finished")
        XCTAssertEqual(Set(harness.model.results.map(\.bookName)), ["A-A", "A-B", "A-C"])

        let partialBResults = harness.expectResults(["B-A"])
        let partialB = harness.startSearch(keyword: "B")
        let firstBRequest = try await harness.waitForRequest(alias: "A", keyword: "B")
        await harness.runner.release(firstBRequest)
        try await harness.wait(for: partialBResults)
        _ = try await harness.waitForRequest(alias: "B", keyword: "B")
        XCTAssertEqual(harness.model.results.map(\.bookName), ["B-A"])

        harness.model.cancelSearch()
        try await harness.waitForTask(partialB, description: "partial query B cancelled")
        try await harness.waitForRunnerIdle()
        XCTAssertEqual(harness.model.results.map(\.bookName), ["B-A"], "Cancellation retains the visible partial results")

        let priorCalls = await harness.runner.calls
        let repeatedA = harness.startSearch(keyword: "A", force: false)
        _ = try await harness.waitForRequest(alias: "A", keyword: "A", attempt: 2)
        XCTAssertTrue(harness.model.results.isEmpty,
                      "A's old completion marker must not reuse B's visible result")
        XCTAssertEqual(harness.model.sessionState.query, "A")
        XCTAssertEqual(harness.model.reports, [])
        await harness.runner.releaseAll(keyword: "A")
        try await harness.waitForTask(repeatedA, description: "query A was searched again")
        let callsAfter = await harness.runner.calls
        XCTAssertGreaterThan(callsAfter.count, priorCalls.count)
        XCTAssertEqual(Set(harness.model.results.map(\.bookName)), ["A-A", "A-B", "A-C"])
    }

    func testNewQueryWhileLoadingNextPageResetsPaginationAndIgnoresOldCancellation() async throws {
        let harness = try makeHarness()
        let oldSearch = harness.startSearch(keyword: "old")
        // Release only page-one requests; releaseAll(old) would also open page two.
        for alias in ["A", "B", "C"] {
            let request = try await harness.waitForRequest(alias: alias, keyword: "old")
            await harness.runner.release(request)
        }
        try await harness.waitForTask(oldSearch, description: "old first page finished")
        let oldSessionID = try harness.sessionID()
        XCTAssertTrue(harness.model.canLoadNextPage)
        XCTAssertEqual(harness.model.results.count, 3)
        XCTAssertEqual(harness.model.sessionState.page, 1)

        // A proves the second page really reached the runner. Hold its next
        // source in the repository so the old task group's cancellation cannot
        // finish before the new query establishes its own state and results.
        let heldSource = XCTestExpectation(description: "old page-two B source load held")
        await harness.repository.holdNextLoad(alias: "B", expectation: heldSource)
        let oldPage = harness.startNextPage()
        let oldPageRequest = try await harness.waitForRequest(alias: "A", keyword: "old", page: 2)
        XCTAssertTrue(harness.model.isLoadingNextPage)
        XCTAssertFalse(harness.model.isSearching)
        XCTAssertFalse(harness.model.canLoadNextPage)
        await harness.runner.release(oldPageRequest)
        try await harness.wait(for: heldSource)

        let newResult = harness.expectResults(["new-A"])
        let newSearch = harness.startSearch(keyword: "new", force: true)
        let newRequest = try await harness.waitForRequest(alias: "A", keyword: "new")
        let newSessionID = try harness.sessionID()
        XCTAssertNotEqual(newSessionID, oldSessionID)
        XCTAssertTrue(harness.model.isSearching)
        XCTAssertFalse(harness.model.isLoadingNextPage,
                       "Starting a new query must reset pagination before the old task can finish")
        XCTAssertTrue(harness.model.results.isEmpty)
        XCTAssertTrue(harness.model.rawItems.isEmpty)
        XCTAssertTrue(harness.model.reports.isEmpty)
        XCTAssertEqual(harness.model.sessionState.query, "new")
        XCTAssertEqual(harness.model.sessionState.page, 1)

        await harness.runner.release(newRequest)
        try await harness.wait(for: newResult)
        XCTAssertEqual(harness.model.results.map(\.bookName), ["new-A"])
        XCTAssertEqual(harness.model.rawItems.map(\.bookName), ["new-A"])
        XCTAssertFalse(harness.model.isLoadingNextPage)
        await harness.runner.releaseAll(keyword: "new")
        try await harness.waitForTask(newSearch, description: "new query finished while old cancellation is held")
        XCTAssertTrue(harness.model.canLoadNextPage)
        let stateBeforeOldCancellation = harness.model.sessionState
        let reportsBeforeOldCancellation = harness.model.reports
        // Only now let the old page observe cancellation and run its catch/defer.
        // The new page has more results, so stale cancellation setting hasMore
        // to false is observable instead of accidentally matching the busy state.
        await harness.repository.releaseHeldLoads()
        try await harness.waitForTask(oldPage, description: "old page cancellation finished after new results")
        XCTAssertEqual(harness.model.sessionState.runID, String(newSessionID))
        XCTAssertEqual(harness.model.sessionState, stateBeforeOldCancellation)
        XCTAssertEqual(harness.model.reports, reportsBeforeOldCancellation)
        XCTAssertNil(harness.model.errorMessage)
        let calls = await harness.runner.calls
        XCTAssertEqual(calls.filter { $0.keyword == "old" && $0.page == 2 }, [oldPageRequest],
                       "The held old source must exit on cancellation before calling the runner")
        XCTAssertEqual(Set(harness.model.results.map(\.bookName)), ["new-A", "new-B", "new-C"])
        XCTAssertEqual(Set(harness.model.rawItems.map(\.bookName)), ["new-A", "new-B", "new-C"])
        XCTAssertEqual(harness.model.reports.count, 3)
        XCTAssertEqual(harness.model.sessionState.results, harness.model.results)
        XCTAssertEqual(harness.model.sessionState.page, 1)
        XCTAssertTrue(harness.model.canLoadNextPage)
        XCTAssertFalse(harness.model.isLoadingNextPage)
        XCTAssertFalse(harness.model.isSearching)
    }

    func testPauseAndResumeAfterCompletionKeepResultsWithoutRepeatingSources() async throws {
        let harness = try makeHarness()
        let search = harness.startSearch(keyword: "keyword")
        await harness.runner.releaseAll(keyword: "keyword")
        try await harness.waitForTask(search, description: "initial search finished")

        let before = harness.model.results
        let rawBefore = harness.model.rawItems
        let reportsBefore = harness.model.reports
        let callsBefore = await harness.runner.calls
        harness.model.pauseSearch(reason: "test")
        XCTAssertTrue(harness.model.sessionState.isPaused)
        XCTAssertEqual(harness.model.results, before)

        // isSearching is initially false, so waiting for !isSearching alone could
        // pass before the asynchronous continuation has even started.
        let resumed = harness.expectDiagnostic(event: "resume-finish")
        let continuation = try harness.resume()
        try await harness.wait(for: resumed)
        try await harness.waitForTask(continuation, description: "completed-session resume exited")
        let callsAfter = await harness.runner.calls

        XCTAssertFalse(harness.model.sessionState.isPaused)
        XCTAssertFalse(harness.model.isSearching)
        XCTAssertEqual(harness.model.results, before)
        XCTAssertEqual(harness.model.rawItems, rawBefore)
        XCTAssertEqual(harness.model.reports, reportsBefore)
        XCTAssertEqual(callsAfter, callsBefore)
    }

    func testFastPauseOnPageTwoMergesPendingSnapshotWithPageOneBeforeRetry() async throws {
        let harness = try makeHarness()
        let firstPage = harness.startSearch(keyword: "pages")
        for alias in ["A", "B", "C"] {
            let request = try await harness.waitForRequest(alias: alias, keyword: "pages")
            await harness.runner.release(request)
        }
        try await harness.waitForTask(firstPage, description: "first page finished")
        let firstPageNames = Set(["pages-A", "pages-B", "pages-C"])
        XCTAssertEqual(Set(harness.model.results.map(\.bookName)), firstPageNames)
        XCTAssertEqual(harness.model.sessionState.page, 1)
        XCTAssertTrue(harness.model.canLoadNextPage)

        let secondPage = harness.startNextPage()
        let firstPageTwoRequest = try await harness.waitForRequest(alias: "A", keyword: "pages", page: 2)
        await harness.runner.release(firstPageTwoRequest)
        // B starts before the use case awaits A's progress observer. Supply the
        // exact cumulative A snapshot in this actor turn, then pause without an
        // await so the test always exercises a real delayed flush task.
        _ = try await harness.waitForRequest(alias: "B", keyword: "pages", page: 2)
        let sessionID = try harness.sessionID()
        harness.publishProgress(aliases: ["A"], keyword: "pages", page: 2, sessionID: sessionID)
        let pendingThrottle = try harness.captureThrottle()

        harness.model.pauseSearch(reason: "openDetail", flushPending: false)
        try await harness.waitForTask(pendingThrottle, description: "page-two pending flush cancelled")
        try await harness.waitForTask(secondPage, description: "partial page-two request paused")
        try await harness.waitForRunnerIdle()
        XCTAssertEqual(Set(harness.model.results.map(\.bookName)), firstPageNames,
                       "Fast pause leaves the committed first page visible")
        XCTAssertEqual(Set(harness.model.reports.map(\.sourceID)), ["A", "B", "C"])
        XCTAssertEqual(Set(harness.model.rawItems.map(\.bookName)), firstPageNames)

        let allPageNames = firstPageNames.union([
            "pages-page2-A", "pages-page2-B", "pages-page2-C"
        ])
        let fullPage = harness.expectResultNames(allPageNames)
        let pageTwoCompleted = harness.expectSessionState(page: 2, resultCount: 6)
        harness.model.resumeSessionFromPause()
        XCTAssertEqual(Set(harness.model.results.map(\.bookName)), firstPageNames.union(["pages-page2-A"]))
        XCTAssertEqual(Set(harness.model.reports.map(\.sourceID)), ["A", "B", "C"])

        _ = try await harness.waitForRequest(alias: "A", keyword: "pages", page: 2, attempt: 2)
        let retriedPageTask = try harness.resumedNextPageTask()
        await harness.runner.releaseAll(keyword: "pages")
        try await harness.wait(for: fullPage)
        try await harness.wait(for: pageTwoCompleted)
        try await harness.waitForTask(retriedPageTask, description: "page-two retry finished")
        XCTAssertEqual(Set(harness.model.rawItems.map(\.bookName)), firstPageNames.union([
            "pages-page2-A", "pages-page2-B", "pages-page2-C"
        ]))
        XCTAssertEqual(harness.model.reports.count, 3)
        XCTAssertEqual(harness.model.sessionState.results, harness.model.results)
        XCTAssertTrue(harness.model.canLoadNextPage)
    }

    func testFastPauseRetainsPendingSnapshotAfterCancelledThrottleActuallyFinishes() async throws {
        let harness = try makeHarness()
        let search = harness.startSearch(keyword: "keyword")
        try await harness.completeFirstTwoSources(keyword: "keyword")
        let sessionID = try harness.sessionID()

        // A and B really completed; C is still gated. The producer may coalesce
        // B under its own 0.35s throttle, so supply that same cumulative payload
        // explicitly to exercise the view model's separate throttle every time.
        harness.publishProgress(aliases: ["A", "B"], keyword: "keyword", sessionID: sessionID)
        XCTAssertEqual(harness.model.results.map(\.bookName), ["keyword-A"])
        let cancelledThrottle = try harness.captureThrottle()
        let repeatedWithWhitespace = harness.startSearch(keyword: "keyword  \n", force: false)
        try await harness.waitForTask(repeatedWithWhitespace, description: "normalized duplicate submission returned")
        XCTAssertEqual(harness.model.keyword, "keyword", "Submitted queries and their contexts use the normalized keyword")

        harness.model.pauseSearch(reason: "openDetail", flushPending: false)
        XCTAssertTrue(harness.model.sessionState.isPaused)
        XCTAssertEqual(harness.model.results.map(\.bookName), ["keyword-A"])

        // Await the actual task, not a yield or a guessed delay. Even if it was
        // cancelled before reaching Task.sleep, its cancellation path now ran.
        try await harness.waitForTask(cancelledThrottle, description: "fast-pause throttle exited")
        try await harness.waitForTask(search, description: "paused search exited")
        try await harness.waitForRunnerIdle()
        XCTAssertTrue(cancelledThrottle.isCancelled)
        XCTAssertTrue(harness.model.sessionState.isPaused)
        XCTAssertFalse(harness.model.isSearching)
        XCTAssertEqual(harness.model.results.map(\.bookName), ["keyword-A"],
                       "A cancelled sleeper must not apply the pending snapshot while paused")
        XCTAssertEqual(harness.model.reports.map(\.sourceID), ["A"])
        XCTAssertEqual(harness.model.rawItems.map(\.sourceID), ["A"])

        let resumed = harness.expectDiagnostic(event: "resume-finish")
        let continuation = try harness.resume()
        XCTAssertEqual(Set(harness.model.results.map(\.bookName)), ["keyword-A", "keyword-B"],
                       "Resume must still find the pending snapshot after cancellation cleanup")
        XCTAssertEqual(Set(harness.model.reports.map(\.sourceID)), ["A", "B"])
        XCTAssertEqual(Set(harness.model.rawItems.map(\.sourceID)), ["A", "B"])
        XCTAssertEqual(harness.model.sessionState.runID, String(sessionID))

        let remaining = try await harness.waitForRequest(alias: "C", keyword: "keyword", attempt: 2)
        await harness.runner.release(remaining)
        try await harness.wait(for: resumed)
        try await harness.waitForTask(continuation, description: "fast-pause resume exited")
        let calls = await harness.runner.calls
        XCTAssertEqual(calls.filter { $0.alias == "A" }.count, 1)
        XCTAssertEqual(calls.filter { $0.alias == "B" }.count, 1,
                       "The source whose report was pending must not be searched again")
        XCTAssertEqual(calls.filter { $0.alias == "C" }.count, 2)
        XCTAssertEqual(Set(harness.model.results.map(\.bookName)), ["keyword-A", "keyword-B", "keyword-C"])
        XCTAssertEqual(harness.model.reports.count, 3)
        XCTAssertEqual(harness.model.sessionState.results, harness.model.results)
        XCTAssertFalse(harness.model.sessionState.isPaused)
        XCTAssertFalse(harness.model.isSearching)

        let callsBeforeDuplicate = await harness.runner.calls
        let duplicateAfterResume = harness.startSearch(keyword: "keyword", force: false)
        try await harness.waitForTask(duplicateAfterResume, description: "resumed completed query reused")
        let callsAfterDuplicate = await harness.runner.calls
        XCTAssertEqual(callsAfterDuplicate, callsBeforeDuplicate,
                       "A completed continuation must mark its own query reusable")
    }

    func testCancelledOldThrottleCannotDiscardOrFlushNewSessionPendingSnapshot() async throws {
        let harness = try makeHarness()
        let oldSearch = harness.startSearch(keyword: "old")
        try await harness.completeFirstTwoSources(keyword: "old")
        let oldSessionID = try harness.sessionID()
        harness.publishProgress(aliases: ["A", "B"], keyword: "old", sessionID: oldSessionID)
        let oldThrottle = try harness.captureThrottle()
        XCTAssertFalse(oldThrottle.isCancelled)

        let staged = XCTestExpectation(description: "new session has its own pending snapshot")
        var newSessionID: Int?
        var newThrottle: Task<Void, Never>?
        // beginSearchSession cancels the old throttle. The start diagnostic is
        // then published synchronously on MainActor before runSearch's first
        // await. Install both new snapshots in that same actor turn: the old
        // sleeper cannot run its cancellation continuation until they exist.
        // This intentionally injects observer payloads to control the race;
        // the ordinary streaming/final-response tests above use real payloads.
        let subscription = harness.model.$lastSessionDiagnostic
            .dropFirst()
            .filter { $0?.contains(" event=start ") == true }
            .prefix(1)
            .sink { diagnostic in
                do {
                    // Published emits before the stored diagnostic/sessionState
                    // updates. Parse this event's payload, not an older runID.
                    let line = try XCTUnwrap(diagnostic)
                    let prefix = "search session="
                    let sessionID = try XCTUnwrap(
                        line.hasPrefix(prefix)
                            ? Int(line.dropFirst(prefix.count).prefix { $0 != " " })
                            : nil,
                        "Expected a start diagnostic beginning with search session=<Int>: \(line)"
                    )
                    XCTAssertNotEqual(sessionID, oldSessionID)
                    newSessionID = sessionID
                    harness.publishProgress(aliases: ["A"], keyword: "new", sessionID: sessionID)
                    harness.publishProgress(aliases: ["A", "B"], keyword: "new", sessionID: sessionID)
                    newThrottle = try harness.captureThrottle()
                } catch {
                    XCTFail("Could not stage the new session: \(error)")
                }
                staged.fulfill()
            }
        defer { subscription.cancel() }

        let newSearch = harness.startSearch(keyword: "new")
        try await harness.wait(for: staged)
        let currentSessionID = try XCTUnwrap(newSessionID)
        let currentThrottle = try XCTUnwrap(newThrottle)
        XCTAssertNotEqual(currentSessionID, oldSessionID)
        try await harness.waitForTask(oldThrottle, description: "old cancelled throttle exited")
        try await harness.waitForTask(oldSearch, description: "old search exited")
        // This request identity cannot be satisfied by an old session's A call.
        _ = try await harness.waitForRequest(alias: "A", keyword: "new")

        XCTAssertTrue(oldThrottle.isCancelled)
        XCTAssertFalse(currentThrottle.isCancelled,
                       "The old task must not cancel the new session's throttle")
        XCTAssertEqual(harness.model.sessionState.runID, String(currentSessionID))
        XCTAssertEqual(harness.model.results.map(\.bookName), ["new-A"],
                       "The old task must not publish either stale or new pending results")
        XCTAssertEqual(harness.model.reports.map(\.sourceID), ["A"])
        XCTAssertEqual(harness.model.rawItems.map(\.bookName), ["new-A"])

        // Flush through the public pause API only after the old task has exited.
        // A stale flush that cleared the shared pending slots loses new-B here.
        harness.model.pauseSearch(reason: "inspect pending snapshot")
        XCTAssertEqual(Set(harness.model.results.map(\.bookName)), ["new-A", "new-B"])
        XCTAssertEqual(Set(harness.model.rawItems.map(\.bookName)), ["new-A", "new-B"])
        XCTAssertEqual(Set(harness.model.reports.map(\.sourceID)), ["A", "B"])
        XCTAssertEqual(harness.model.sessionState.results, harness.model.results)
        XCTAssertTrue(currentThrottle.isCancelled)
        try await harness.waitForTask(currentThrottle, description: "new paused throttle exited")
        try await harness.waitForTask(newSearch, description: "new paused search exited")
    }

    private func makeHarness(maxSearchConcurrency: Int = 1) throws -> Harness {
        let harness = try Harness(maxSearchConcurrency: maxSearchConcurrency)
        addTeardownBlock { await harness.finish() }
        return harness
    }

    private enum BarrierError: Error {
        case timedOut(String)
    }

    private struct Request: Hashable, Sendable {
        let alias: String
        let keyword: String
        let page: Int
        let attempt: Int
    }

    @MainActor
    private final class Harness {
        let model: SearchViewModel
        let runner: ControlledRunner
        let repository: ControlledRepository
        private let defaults: UserDefaults
        private let defaultsSuite: String
        private var tasks: [Task<Void, Never>] = []
        private var subscriptions: Set<AnyCancellable> = []

        init(maxSearchConcurrency: Int) throws {
            defaultsSuite = "search-completion-state-\(UUID().uuidString)"
            defaults = try XCTUnwrap(UserDefaults(suiteName: defaultsSuite))
            repository = ControlledRepository(sources: try ["A", "B", "C"].map(Self.storedSource))
            runner = ControlledRunner()
            // The default single slot fixes A -> B -> C for the pause tests,
            // independently of thermal limits; the streaming test requests three.
            let environment = AppEnvironment(buildFlavor: .capability, maxSearchConcurrency: maxSearchConcurrency,
                maxChapterPageCount: 1, requestTimeout: 60, javaScriptTimeout: 3)
            let useCase = SearchBooksUseCase(environment: environment, sourceRepository: repository,
                runner: runner, deduplicator: SearchResultDeduplicator(), userDefaults: defaults)
            model = SearchViewModel(
                searchBooksUseCase: useCase,
                fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: defaults),
                saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
                userDefaults: defaults,
                progressUpdateInterval: 3_600,
                logger: AppLogger()
            )
            model.scope = .all
            model.resultFilterMode = .noFilter
        }

        func startSearch(keyword: String, force: Bool = true) -> Task<Void, Never> {
            model.keyword = keyword
            let task = Task {
                guard !Task.isCancelled else { return }
                await model.search(force: force)
            }
            tasks.append(task)
            return task
        }

        func startNextPage() -> Task<Void, Never> {
            let task = Task {
                guard !Task.isCancelled else { return }
                await model.loadNextPage()
            }
            tasks.append(task)
            return task
        }

        func resumedNextPageTask() throws -> Task<Void, Never> {
            let task = try XCTUnwrap(try storedTask(named: "activeNextPageTask"),
                                     "Resuming a paused page must schedule a page task")
            tasks.append(task)
            return task
        }

        func resume() throws -> Task<Void, Never> {
            model.resumeSessionFromPause()
            // resume-finish is published before runSearchContinuation's defer.
            // Await the actual operation so final assertions include that cleanup.
            let task = try XCTUnwrap(try storedTask(named: "activeSearchTask"),
                                    "Resume must schedule a continuation")
            tasks.append(task)
            return task
        }

        func sessionID() throws -> Int {
            // This public snapshot reads the active id even inside @Published's
            // willSet notification, before sessionState has been rebuilt.
            try XCTUnwrap(model.makeRetrySnapshot(sourceID: "A")).sessionID
        }

        func expectResults(_ names: [String]) -> XCTestExpectation {
            let event = XCTestExpectation(description: "results: \(names)")
            model.$results
                .filter { $0.map(\.bookName) == names }
                .prefix(1)
                .sink { _ in event.fulfill() }
                .store(in: &subscriptions)
            return event
        }

        func expectResultNames(_ names: Set<String>) -> XCTestExpectation {
            let event = XCTestExpectation(description: "result names: \(names.sorted())")
            model.$results
                .filter { Set($0.map(\.bookName)) == names }
                .prefix(1)
                .sink { _ in event.fulfill() }
                .store(in: &subscriptions)
            return event
        }

        func expectSessionState(page: Int, resultCount: Int) -> XCTestExpectation {
            let event = XCTestExpectation(description: "session state page=\(page), results=\(resultCount)")
            model.$sessionState
                .filter { $0.page == page && $0.results.count == resultCount && !$0.isPaused }
                .prefix(1)
                .sink { _ in event.fulfill() }
                .store(in: &subscriptions)
            return event
        }

        func expectDiagnostic(event: String) -> XCTestExpectation {
            let expected = XCTestExpectation(description: "search diagnostic: \(event)")
            model.$lastSessionDiagnostic
                .dropFirst()
                .filter { $0?.contains(" event=\(event) ") == true }
                .prefix(1)
                .sink { _ in expected.fulfill() }
                .store(in: &subscriptions)
            return expected
        }

        func wait(for event: XCTestExpectation, file: StaticString = #filePath, line: UInt = #line) async throws {
            let result = await XCTWaiter.fulfillment(of: [event], timeout: 5)
            guard result == .completed else {
                XCTFail("Barrier did not complete: \(event.expectationDescription) (\(result))", file: file, line: line)
                throw BarrierError.timedOut(event.expectationDescription)
            }
        }

        func waitForTask(_ task: Task<Void, Never>, description: String,
                         file: StaticString = #filePath, line: UInt = #line) async throws {
            let completed = XCTestExpectation(description: description)
            let waiter = Task {
                await task.value
                completed.fulfill()
            }
            tasks.append(waiter)
            try await wait(for: completed, file: file, line: line)
        }

        func waitForRequest(alias: String, keyword: String, page: Int = 1, attempt: Int = 1,
                            file: StaticString = #filePath, line: UInt = #line) async throws -> Request {
            let request = Request(alias: alias, keyword: keyword, page: page, attempt: attempt)
            let started = XCTestExpectation(description: "request started: \(request)")
            await runner.notifyWhenStarted(request, expectation: started)
            try await wait(for: started, file: file, line: line)
            return request
        }

        func waitForRunnerIdle() async throws {
            let idle = XCTestExpectation(description: "all runner requests exited")
            await runner.notifyWhenIdle(idle)
            try await wait(for: idle)
        }

        func completeFirstTwoSources(keyword: String) async throws {
            let firstResult = expectResults(["\(keyword)-A"])
            let first = try await waitForRequest(alias: "A", keyword: keyword)
            await runner.release(first)
            try await wait(for: firstResult)
            let second = try await waitForRequest(alias: "B", keyword: keyword)
            await runner.release(second)
            // With concurrency == 1, C can start only after B returned to the
            // use case. A/B are real completed requests, not invented reports.
            _ = try await waitForRequest(alias: "C", keyword: keyword)
        }

        func publishProgress(aliases: [String], keyword: String, page: Int = 1, sessionID: Int) {
            let items = aliases.map { ControlledRunner.item(alias: $0, keyword: keyword, page: page) }
            model.searchProgressUpdated(items, rawItems: items,
                reports: aliases.map(ControlledRunner.report), sessionID: sessionID)
        }

        func captureThrottle() throws -> Task<Void, Never> {
            let task = try XCTUnwrap(try storedTask(named: "progressFlushTask"),
                                    "The fixture must actually schedule a delayed progress flush")
            tasks.append(task)
            return task
        }

        // Read-only white-box access, confined to cancellation barriers/cleanup.
        // A renamed field or changed Task type must fail explicitly, not quietly
        // turn this into a test that merely checks an early session-id guard.
        private func storedTask(named name: String) throws -> Task<Void, Never>? {
            let field = try XCTUnwrap(Mirror(reflecting: model).children.first { $0.label == name },
                                     "Missing SearchViewModel.\(name); update the task barrier")
            let typed: Task<Void, Never>?? = field.value as? Optional<Task<Void, Never>>
            let optional: Task<Void, Never>? = try XCTUnwrap(typed,
                "SearchViewModel.\(name) must remain Task<Void, Never>?")
            return optional
        }

        func finish() async {
            subscriptions.removeAll()
            // Retain active work before cancelSearch drops its handles.
            if let task = try? storedTask(named: "activeSearchTask") { tasks.append(task) }
            if let task = try? storedTask(named: "activeNextPageTask") { tasks.append(task) }
            if let task = try? storedTask(named: "progressFlushTask") { tasks.append(task) }
            model.cancelSearch()
            for task in tasks { task.cancel() }
            await repository.releaseHeldLoads()
            await runner.shutdown()
            for task in tasks { await task.value }
            do { try await waitForRunnerIdle() }
            catch { XCTFail("Runner teardown failed: \(error)") }
            tasks.removeAll()
            defaults.removePersistentDomain(forName: defaultsSuite)
        }

        private static func storedSource(alias: String) throws -> StoredSource {
            let url = "https://\(alias.lowercased()).example"
            let raw = #"{"bookSourceName":"\#(alias)","bookSourceUrl":"\#(url)","searchUrl":"\#(url)/search","ruleSearch":{"bookList":"a","name":"text","bookUrl":"href"}}"#
            let source = try LegadoSourceAdapter.decodeBookSource(fromRawJSON: raw)
            return StoredSource(alias: alias, rawJSON: raw,
                importedAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 1),
                source: source, normalized: SourceNormalizer().normalize(alias: alias, source: source))
        }
    }

    private actor ControlledRepository: SourceRepositoryProtocol {
        let sources: [StoredSource]
        private var nextHeldAlias: String?
        private var heldLoadStarted: XCTestExpectation?
        private var heldLoadGates: [RequestGate] = []

        init(sources: [StoredSource]) { self.sources = sources }

        func holdNextLoad(alias: String, expectation: XCTestExpectation) {
            nextHeldAlias = alias
            heldLoadStarted = expectation
        }

        func releaseHeldLoads() {
            nextHeldAlias = nil
            heldLoadStarted = nil
            let gates = heldLoadGates
            heldLoadGates.removeAll()
            for gate in gates { gate.finish(.success(())) }
        }

        func loadSearchSource(_ candidate: SearchSourceCandidate) async throws -> StoredSource? {
            if let heldAlias = nextHeldAlias, candidate.alias == heldAlias {
                // Hold one invocation only. A new session may load the same
                // alias while this old invocation is waiting to observe cancel.
                nextHeldAlias = nil
                let started = heldLoadStarted
                heldLoadStarted = nil
                let gate = RequestGate()
                heldLoadGates.append(gate)
                started?.fulfill()
                // Deliberately defer cancellation until the test opens the gate.
                // This keeps the old task group's catch/defer behind the barrier.
                try await gate.wait()
            }
            try Task.checkCancellation()
            return sources.first { $0.alias == candidate.alias }
        }

        func upsert(_ source: StoredSource) async throws -> Bool { throw ReaderError.invalidRequestInfo }
        func fetchAll() async throws -> [StoredSource] { sources }
        func fetchEnabled() async throws -> [StoredSource] { sources }
        func fetchEnabledForExecution() async throws -> [StoredSource] { sources }
        func fetchSource(alias: String) async throws -> StoredSource? { sources.first { $0.alias == alias } }
        func resolveExecutionSource(alias: String) async throws -> StoredSource? { sources.first { $0.alias == alias } }
        func disableSource(_ alias: String) async throws { throw ReaderError.invalidRequestInfo }
        func deleteSource(_ alias: String) async throws { throw ReaderError.invalidRequestInfo }
    }

    /// A request can be released or cancelled before its continuation is stored.
    /// Resolve once, under the lock; resume outside it to avoid reentrant work.
    private final class RequestGate: @unchecked Sendable {
        private let lock = NSLock()
        private var outcome: Result<Void, Error>?
        private var continuation: CheckedContinuation<Void, Error>?

        func wait() async throws {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                install(continuation)
            }
        }

        private func install(_ continuation: CheckedContinuation<Void, Error>) {
            lock.lock()
            if let outcome {
                lock.unlock()
                continuation.resume(with: outcome)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }

        func finish(_ outcome: Result<Void, Error>) {
            lock.lock()
            guard self.outcome == nil else { lock.unlock(); return }
            self.outcome = outcome
            let continuation = self.continuation
            self.continuation = nil
            lock.unlock()
            continuation?.resume(with: outcome)
        }
    }

    private actor ControlledRunner: SourceActionRunning {
        private(set) var calls: [Request] = []
        private var active: Set<Request> = []
        private var gates: [Request: RequestGate] = [:]
        private var released: Set<Request> = []
        private var releasedKeywords: Set<String> = []
        private var startWaiters: [Request: [XCTestExpectation]] = [:]
        private var idleWaiters: [XCTestExpectation] = []
        private var isShutdown = false

        func notifyWhenStarted(_ request: Request, expectation: XCTestExpectation) {
            if calls.contains(request) { expectation.fulfill() }
            else { startWaiters[request, default: []].append(expectation) }
        }

        func notifyWhenIdle(_ expectation: XCTestExpectation) {
            if active.isEmpty { expectation.fulfill() }
            else { idleWaiters.append(expectation) }
        }

        func release(_ request: Request) {
            released.insert(request)
            gates.removeValue(forKey: request)?.finish(.success(()))
        }

        func releaseAll(keyword: String) {
            releasedKeywords.insert(keyword)
            for request in Array(gates.keys) where request.keyword == keyword { release(request) }
        }

        func shutdown() {
            isShutdown = true
            let pending = gates
            gates.removeAll()
            for gate in pending.values { gate.finish(.failure(CancellationError())) }
        }

        func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) {
            try Task.checkCancellation()
            guard !isShutdown else { throw CancellationError() }
            let attempt = calls.filter { $0.alias == source.alias && $0.keyword == keyword && $0.page == page }.count + 1
            let request = Request(alias: source.alias, keyword: keyword, page: page, attempt: attempt)
            calls.append(request)
            active.insert(request)
            for waiter in startWaiters.removeValue(forKey: request) ?? [] { waiter.fulfill() }
            defer {
                gates.removeValue(forKey: request)
                active.remove(request)
                if active.isEmpty {
                    let waiters = idleWaiters
                    idleWaiters.removeAll()
                    for waiter in waiters { waiter.fulfill() }
                }
            }

            let gate = RequestGate()
            gates[request] = gate
            if released.contains(request) || releasedKeywords.contains(keyword) { gate.finish(.success(())) }
            try await withTaskCancellationHandler {
                try await gate.wait()
                try Task.checkCancellation()
            } onCancel: {
                // Synchronous cancellation has no untracked cleanup Task. The
                // gate stores an outcome if cancellation preceded registration.
                gate.finish(.failure(CancellationError()))
            }
            return ([Self.item(alias: source.alias, keyword: keyword, page: page)], Self.report(alias: source.alias))
        }

        nonisolated static func item(alias: String, keyword: String, page: Int = 1) -> SearchBookItem {
            let pageSuffix = page == 1 ? "" : "-page\(page)"
            let url = "https://\(alias.lowercased()).example/\(keyword)\(pageSuffix)/book"
            return SearchBookItem(sourceID: alias, sourceName: alias, sourceType: "text", weight: 0,
                bookName: "\(keyword)\(pageSuffix)-\(alias)", author: "Author", detailUrl: url, url: url,
                cover: nil, desc: nil, category: nil, status: nil, lastChapterTitle: nil, wordCount: nil)
        }

        nonisolated static func report(alias: String) -> SourceRunReport {
            SourceRunReport(sourceID: alias, sourceName: alias, actionID: "searchBook", success: true,
                runtimeEngine: "fixture", requestURL: nil, message: nil, elapsedMs: 1)
        }

        func runBookWorld(source: NormalizedBookSource, category: String, filterKey: String?, filterValue: String?, extraFilters: [String: String], actionOverride: NormalizedSourceAction?, pageIndex: Int) async throws -> ([SearchBookItem], SourceRunReport) {
            throw ReaderError.invalidRequestInfo
        }
        func runBookDetail(source: NormalizedBookSource, inputURL: String, book: [String: String]) async throws -> (BookDetailModel, SourceRunReport) {
            throw ReaderError.invalidRequestInfo
        }
        func runChapterList(source: NormalizedBookSource, inputURL: String, book: [String: String], runPreUpdateJs: Bool) async throws -> ([ChapterItem], SourceRunReport) {
            throw ReaderError.invalidRequestInfo
        }
        func runChapterContent(source: NormalizedBookSource, inputURL: String, maxPageCount: Int, nextChapterURL: String?, chapterTitle: String?, book: [String: String]) async throws -> (ChapterContentModel, SourceRunReport) {
            throw ReaderError.invalidRequestInfo
        }
        func runChapterReviews(source: NormalizedBookSource, chapterURL: String, title: String?, nextChapterURL: String?) async throws -> ([LegadoChapterReviewItem], SourceRunReport) {
            throw ReaderError.invalidRequestInfo
        }
    }
}
