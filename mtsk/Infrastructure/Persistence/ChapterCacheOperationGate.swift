//
//  ChapterCacheOperationGate.swift
//  mtsk
//
//  PR-13（2026-09-23 结构债清偿）：自 Repositories.swift 按顶层声明切分。
//  行内容逐字节搬移（除注明的 lint 整形），豁免注释已随原文件移除。
//

import Foundation
actor ChapterCacheOperationGate {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private var isHeld = false
    private var waiters: [Waiter] = []
    // Shared by repositories backed by the same Database. Only catalog writes
    // advance this token; body prefetches must not starve summary publication.
    private var catalogClock: UInt64 = 0
    private var clearedAt: UInt64 = 0
    private var catalogWrites: [String: UInt64] = [:]

    func catalogGeneration(for sourceID: String) -> UInt64 { catalogWrites[sourceID] ?? clearedAt }

    func didWriteCatalog(for sourceID: String? = nil) {
        catalogClock &+= 1
        if let sourceID, catalogWrites.count < 4096 || catalogWrites[sourceID] != nil {
            catalogWrites[sourceID] = catalogClock
        } else {
            catalogWrites.removeAll()
            clearedAt = catalogClock
        }
    }

    func acquire() async throws {
        try Task.checkCancellation()
        if !isHeld {
            isHeld = true
            do {
                try Task.checkCancellation()
            } catch {
                release()
                throw error
            }
            return
        }

        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append(Waiter(id: waiterID, continuation: continuation))
                }
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(id: waiterID)
            }
        }

        do {
            try Task.checkCancellation()
        } catch {
            release()
            throw error
        }
    }

    func release() {
        if waiters.isEmpty {
            isHeld = false
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }

    func queuedOperationCount() -> Int {
        waiters.count
    }

    private func cancelWaiter(id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(throwing: CancellationError())
    }
}
