import Foundation
import XCTest
@testable import mtsk

final class MemoryPressureCoordinatorTests: XCTestCase {
    func testRegisteringSameReleasableTwiceReleasesOnlyOnce() {
        let coordinator = MemoryPressureCoordinator()
        defer { coordinator.stopListening() }
        let releasable = CountingReleasable()

        coordinator.register(releasable)
        coordinator.register(releasable)
        coordinator.simulateMemoryPressure()

        XCTAssertEqual(releasable.releaseCount, 1)
    }

    func testUnregisteredReleasableIsNotReleased() {
        let coordinator = MemoryPressureCoordinator()
        defer { coordinator.stopListening() }
        let releasable = CountingReleasable()

        coordinator.register(releasable)
        coordinator.unregister(releasable)
        coordinator.simulateMemoryPressure()

        XCTAssertEqual(releasable.releaseCount, 0)
    }

    func testUnregisteredHandlerIsNotCalledOnLaterPressure() {
        let coordinator = MemoryPressureCoordinator()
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
