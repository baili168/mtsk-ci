import Foundation
import UIKit
import XCTest
@testable import mtsk

final class MemoryPressureCoordinatorTests: XCTestCase {
    private func makeIsolatedCoordinator() -> MemoryPressureCoordinator {
        let coordinator = MemoryPressureCoordinator()
        // The initializer installs real app cache-clear handlers. Keep these
        // unit tests local to their probe callbacks and avoid clearing shared
        // caches used by other suites when simulating memory pressure.
        for name in [
            "DisplayImageDecoder",
            "ResponseRuntimeCache",
            "ReaderInlineMedia",
            "ReaderChapterPageCache",
            "WebViewPoolIdle"
        ] {
            coordinator.unregisterHandler(name: name)
        }
        return coordinator
    }

    func testRegisteringSameReleasableTwiceReleasesOnlyOnce() {
        let coordinator = makeIsolatedCoordinator()
        defer { coordinator.stopListening() }
        let releasable = CountingReleasable()

        coordinator.register(releasable)
        coordinator.register(releasable)
        coordinator.simulateMemoryPressure()

        XCTAssertEqual(releasable.releaseCount, 1)
    }

    func testUnregisteredReleasableIsNotReleased() {
        let coordinator = makeIsolatedCoordinator()
        defer { coordinator.stopListening() }
        let releasable = CountingReleasable()

        coordinator.register(releasable)
        coordinator.unregister(releasable)
        coordinator.simulateMemoryPressure()

        XCTAssertEqual(releasable.releaseCount, 0)
    }

    func testUnregisteredHandlerIsNotCalledOnLaterPressure() {
        let coordinator = makeIsolatedCoordinator()
        defer { coordinator.stopListening() }
        let counter = LockedCounter()

        coordinator.registerHandler(name: "test-handler") {
            counter.increment()
        }
        coordinator.simulateMemoryPressure()
        XCTAssertEqual(counter.value, 1)

        coordinator.unregisterHandler(name: "test-handler")
        coordinator.simulateMemoryPressure()
        XCTAssertEqual(counter.value, 1)
    }

    func testUIKitMemoryWarningNotificationStartsStopsAndRestartsOneObserver() {
        let coordinator = makeIsolatedCoordinator()
        defer { coordinator.stopListening() }
        let releasable = CountingReleasable()
        coordinator.register(releasable)

        // init starts listening. Repeated explicit starts must not add duplicate
        // observers, and NotificationCenter queue:nil delivers synchronously.
        coordinator.startListening()
        coordinator.startListening()
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(releasable.releaseCount, 1)

        coordinator.stopListening()
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(releasable.releaseCount, 1, "A stopped coordinator must not receive later warnings")

        coordinator.startListening()
        coordinator.startListening()
        NotificationCenter.default.post(name: UIApplication.didReceiveMemoryWarningNotification, object: nil)
        XCTAssertEqual(releasable.releaseCount, 2, "Restart must install one observer, not accumulate duplicates")
    }

    func testMultipleHTMLCachesKeepIndependentMemoryPressureHandlers() throws {
        let html = "<article><p>unique-memory-pressure-\(UUID().uuidString)</p></article>"
        let shared = HTMLDocumentCache.shared
        shared.removeAll()
        shared.resetStats()
        _ = try shared.withDocument(html: html, kind: .htmlDocument) { try $0.text() }

        let temporary = HTMLDocumentCache(registerForMemoryPressure: true)
        _ = try temporary.withDocument(html: "<p>temporary</p>", kind: .htmlDocument) { try $0.text() }
        MemoryPressureCoordinator.shared.simulateMemoryPressure()

        _ = try shared.withDocument(html: html, kind: .htmlDocument) { try $0.text() }
        XCTAssertEqual(shared.hitCount, 0, "A temporary HTML cache must not replace the shared cache's pressure handler")
    }
}

private final class CountingReleasable: MemoryPressureReleasable, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var releaseCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func releaseCachesUnderPressure() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }
}
