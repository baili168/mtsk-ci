import XCTest
@testable import mtsk

final class HTTPTTSProviderCancellationTests: XCTestCase {
    func testCancellationBeforeQueuedWorkBeginsSkipsSideEffect() async {
        let completion = HTTPTTSProvider.QueuedWorkCompletion<Int>()

        do {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
                completion.install(continuation)
                completion.cancel()
                XCTAssertFalse(completion.begin())
                // The GCD block only invokes work when begin() is true.
                // A block dequeued after cancellation therefore skips its side effect.
                XCTAssertFalse(completion.begin())
            }
            XCTFail("Cancellation must resume the caller")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testCancellationAfterWorkBeginsDoesNotDoubleResumeCaller() async {
        let completion = HTTPTTSProvider.QueuedWorkCompletion<Int>()
        do {
            _ = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int, Error>) in
                completion.install(continuation)
                XCTAssertTrue(completion.begin())
                completion.cancel()
                // Synchronous JavaScript already in progress cannot be stopped;
                // its late result is discarded after the caller was cancelled.
                completion.finish(.success(42))
            }
            XCTFail("Cancellation must win the continuation")
        } catch is CancellationError {
            // Expected; finish(success) after cancellation must be inert.
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
