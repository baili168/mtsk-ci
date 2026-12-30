import XCTest
@testable import mtsk

final class HTTPTTSProviderCancellationTests: XCTestCase {
    func testCancellationBeforeQueuedWorkBeginsSkipsSideEffect() async throws {
        let queue = DispatchQueue(label: "http-tts-cancel-before-start")
        queue.suspend()
        let enqueued = expectation(description: "work enqueued")
        let sideEffect = expectation(description: "queued work was skipped")
        sideEffect.isInverted = true
        let task = Task {
            try await HTTPTTSProvider.QueuedWorkCompletion<Int>.run(on: queue, onEnqueued: { enqueued.fulfill() }) {
                    sideEffect.fulfill()
                    return 1
                }
        }
        await fulfillment(of: [enqueued], timeout: 1)
        task.cancel()
        queue.resume()
        do {
            _ = try await task.value
            XCTFail("Cancellation must resume the caller")
        } catch is CancellationError {
        }
        await fulfillment(of: [sideEffect], timeout: 1)
    }

    func testCancellationAfterWorkBeginsReturnsCallerButDiscardsLateResult() async {
        let queue = DispatchQueue(label: "http-tts-cancel-after-start")
        let started = expectation(description: "work began")
        let finishWork = DispatchSemaphore(value: 0)
        let finished = expectation(description: "work finished after cancellation")
        let task = Task {
            try await HTTPTTSProvider.QueuedWorkCompletion<Int>.run(on: queue) {
                started.fulfill()
                finishWork.wait()
                finished.fulfill()
                return 42
            }
        }
        await fulfillment(of: [started], timeout: 1)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Cancellation must win the continuation")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        finishWork.signal()
        await fulfillment(of: [finished], timeout: 1)
    }
}
