//
//  ReaderChapterLoadCoordinator.swift
//  mtsk
//
//  Created by Codex on 2026/5/4.
//

import Foundation

enum ReaderChapterContentCacheStatus: Equatable {
    case loading
    case ready
    case error
}

enum ReaderChapterContentLoadMode {
    case foreground
    case prefetch

    var responseLoadMode: ResponseLoadMode {
        switch self {
        case .foreground:
            return .foreground
        case .prefetch:
            return .prefetch
        }
    }

    var taskPriority: TaskPriority {
        switch self {
        case .foreground:
            return .userInitiated
        case .prefetch:
            return .utility
        }
    }

    var diagnosticName: String {
        switch self {
        case .foreground:
            return "foreground"
        case .prefetch:
            return "prefetch"
        }
    }
}

struct ReaderChapterLoadRequest {
    let bookID: String
    let chapter: ChapterItem
    let chapterIndex: Int
    let cacheKey: String
    let nextChapterURL: String?
    let bookContext: [String: String]
    let loadMode: ReaderChapterContentLoadMode
    let forceRefresh: Bool
    let requestID: UUID
}

struct ReaderChapterContentCacheItem {
    let bookID: String
    let chapterID: String
    let chapterIndex: Int
    let title: String
    let requestID: UUID?
    var isPrefetch: Bool
    var content: ChapterContentModel?
    var status: ReaderChapterContentCacheStatus
    var error: Error?
    var loadedAt: Date?
    var lastAccessAt: Date
    var requestTask: Task<ChapterContentModel, Error>?
}

@MainActor
final class ReaderChapterLoadCoordinator {
    private var cache: [String: ReaderChapterContentCacheItem] = [:]
    private let waiters = SharedAsyncRequestStore<ChapterContentModel>()
    /// 领取了某个加载任务、尚未离开 `waitForLoad` 的调用者数（主线程内同步计数，
    /// 避免和共享仓库内部的登记之间出现空窗）。
    private var subscriberCounts: [UUID: Int] = [:]

    deinit {
        for item in cache.values {
            item.requestTask?.cancel()
        }
    }

    func load(
        _ request: ReaderChapterLoadRequest,
        loader: @escaping @Sendable (ReaderChapterLoadRequest) async throws -> ChapterContentModel
    ) async throws -> ChapterContentModel {
        try Task.checkCancellation()
        if var cached = cache[request.cacheKey], !request.forceRefresh {
            cached.lastAccessAt = Date()
            cache[request.cacheKey] = cached
            switch cached.status {
            case .ready:
                if let content = cached.content {
                    return content
                }
            case .loading:
                if request.loadMode == .foreground, cached.isPrefetch {
                    cached.isPrefetch = false
                    cache[request.cacheKey] = cached
                    if let requestTask = cached.requestTask {
                        // Waiter continuations do not donate priority. Retain
                        // Swift's task-value priority escalation on promotion.
                        Task(priority: .userInitiated) { _ = await requestTask.result }
                    }
                }
                if let requestTask = cached.requestTask, let requestID = cached.requestID {
                    if requestTask.isCancelled {
                        cache[request.cacheKey] = nil
                        break
                    }
                    return try await waitForLoad(requestTask, requestID: requestID, cacheKey: request.cacheKey)
                }
            case .error:
                if request.loadMode == .prefetch {
                    cache[request.cacheKey] = nil
                    break
                }
                throw cached.error ?? ReaderError.storageFailure("章节内容加载失败")
            }
        } else if let cached = cache[request.cacheKey] {
            cached.requestTask?.cancel()
            cache[request.cacheKey] = nil
        }

        let responseLoadMode = request.loadMode.responseLoadMode
        // Detached tasks do not inherit the verification/retry cache policy.
        let bypassRead = request.forceRefresh || XBSRequestCacheContext.bypassRead
        let loadTask = Task.detached(priority: request.loadMode.taskPriority) {
            try await XBSRequestCacheContext.$bypassRead.withValue(bypassRead) {
                try await ResponseLoadContext.$mode.withValue(responseLoadMode) {
                    try await loader(request)
                }
            }
        }
        cache[request.cacheKey] = ReaderChapterContentCacheItem(
            bookID: request.bookID,
            chapterID: request.chapter.id,
            chapterIndex: request.chapterIndex,
            title: request.chapter.title,
            requestID: request.requestID,
            isPrefetch: request.loadMode == .prefetch,
            content: nil,
            status: .loading,
            error: nil,
            loadedAt: nil,
            lastAccessAt: Date(),
            requestTask: loadTask
        )

        return try await waitForLoad(loadTask, requestID: request.requestID, cacheKey: request.cacheKey)
    }

    private func waitForLoad(
        _ task: Task<ChapterContentModel, Error>,
        requestID: UUID,
        cacheKey: String
    ) async throws -> ChapterContentModel {
        subscriberCounts[requestID, default: 0] += 1
        defer {
            let remaining = (subscriberCounts[requestID] ?? 1) - 1
            subscriberCounts[requestID] = remaining > 0 ? remaining : nil
        }
        do {
            let output = try await waiters.value(for: requestID.uuidString) {
                try await withTaskCancellationHandler {
                    try await task.value
                } onCancel: {
                    task.cancel()
                }
            }
            try Task.checkCancellation()
            storeContent(output, requestID: requestID, cacheKey: cacheKey)
            return output
        } catch {
            // 最后一个调用者在订阅前就被取消时，没人会再停这个任务，这里补停。
            if error is CancellationError, !task.isCancelled, (subscriberCounts[requestID] ?? 1) <= 1 {
                task.cancel()
            }
            // A cancelled prefetch subscriber must not clear a task promoted to
            // foreground while another caller still awaits the same chapter.
            if !(error is CancellationError) || task.isCancelled {
                storeError(error, requestID: requestID, cacheKey: cacheKey)
            }
            throw error
        }
    }

    func cancelPendingLoads() {
        for (key, item) in cache where item.status == .loading {
            item.requestTask?.cancel()
            cache[key] = nil
        }
    }

    func clearAll() {
        for item in cache.values {
            item.requestTask?.cancel()
        }
        cache.removeAll()
    }

    func cancelPrefetchLoads(except preservedCacheKey: String? = nil) {
        cancelPrefetchLoads(keeping: Set([preservedCacheKey].compactMap { $0 }))
    }

    func cancelPrefetchLoads(keeping preservedCacheKeys: Set<String>) {
        for (key, item) in cache where item.isPrefetch && !preservedCacheKeys.contains(key) {
            item.requestTask?.cancel()
            cache[key] = nil
        }
    }

    /// Rapid TOC selection supersedes old foreground downloads. Ready content
    /// remains cached, and the target's existing prefetch may still be reused.
    func cancelSupersededForegroundLoads(keeping cacheKey: String?) {
        for (key, item) in cache where item.status == .loading && !item.isPrefetch && key != cacheKey {
            item.requestTask?.cancel()
            cache[key] = nil
        }
    }

    func readyContent(cacheKey: String) -> ChapterContentModel? {
        guard var item = cache[cacheKey], item.status == .ready else { return nil }
        item.lastAccessAt = Date()
        cache[cacheKey] = item
        return item.content
    }

    func clearContent(cacheKey: String) {
        cache[cacheKey]?.requestTask?.cancel()
        cache[cacheKey] = nil
    }

    func clearFailure(cacheKey: String, matchingChapters: [ChapterItem], cacheKeyForChapter: (ChapterItem) -> String) {
        if matchingChapters.isEmpty {
            clearContent(cacheKey: cacheKey)
            return
        }
        matchingChapters.forEach { clearContent(cacheKey: cacheKeyForChapter($0)) }
    }

    func hasReadableOrLoadingContent(cacheKey: String) -> Bool {
        guard let cached = cache[cacheKey] else { return false }
        switch cached.status {
        case .ready, .loading:
            return true
        case .error:
            return false
        }
    }

    func prune(
        around currentIndex: Int,
        currentCacheKey: String,
        maxCount: Int,
        maxTextLength: Int = .max,
        keepingCacheKeys: Set<String>? = nil
    ) {
        if let keepingCacheKeys {
            for (key, item) in cache where key != currentCacheKey
                && item.status != .loading && !keepingCacheKeys.contains(key) {
                cache[key] = nil
            }
        }
        let keepCount = max(maxCount, 1)
        var textLength = cache.values.reduce(0) { $0 + ($1.content?.cleanContent.utf16.count ?? 0) }
        guard cache.count > keepCount || textLength > maxTextLength else { return }
        let removable = cache
            .filter { key, item in
                key != currentCacheKey && item.status != .loading
            }
            .sorted {
                if $0.value.status != $1.value.status {
                    return $0.value.status == .error
                }
                let lhsDistance = abs($0.value.chapterIndex - currentIndex)
                let rhsDistance = abs($1.value.chapterIndex - currentIndex)
                if lhsDistance == rhsDistance {
                    return $0.value.lastAccessAt < $1.value.lastAccessAt
                }
                return lhsDistance > rhsDistance
            }

        for (key, item) in removable {
            guard cache.count > keepCount || textLength > maxTextLength else { break }
            textLength -= item.content?.cleanContent.utf16.count ?? 0
            cache[key] = nil
        }
    }

    private func storeContent(_ output: ChapterContentModel, requestID: UUID, cacheKey: String) {
        guard let current = cache[cacheKey], current.requestID == requestID else { return }
        cache[cacheKey] = ReaderChapterContentCacheItem(
            bookID: current.bookID,
            chapterID: current.chapterID,
            chapterIndex: current.chapterIndex,
            title: current.title,
            requestID: nil,
            isPrefetch: false,
            content: ChapterContentModel(
                sourceID: output.sourceID,
                title: output.title,
                rawContent: "",
                cleanContent: output.cleanContent,
                nextPageUrl: output.nextPageUrl,
                finalURL: output.finalURL
            ),
            status: .ready,
            error: nil,
            loadedAt: Date(),
            lastAccessAt: Date(),
            requestTask: nil
        )
    }

    private func storeError(_ error: Error, requestID: UUID, cacheKey: String) {
        guard let current = cache[cacheKey], current.requestID == requestID else { return }
        if current.isPrefetch || error is CancellationError {
            cache[cacheKey] = nil
            return
        }
        cache[cacheKey] = ReaderChapterContentCacheItem(
            bookID: current.bookID,
            chapterID: current.chapterID,
            chapterIndex: current.chapterIndex,
            title: current.title,
            requestID: nil,
            isPrefetch: false,
            content: nil,
            status: .error,
            error: error,
            loadedAt: nil,
            lastAccessAt: Date(),
            requestTask: nil
        )
    }
}

enum ReaderRepeatedFailurePolicy {
    static func shouldSuppress(
        activeFailedChapterID: String?,
        activeFailedChapterURL: String?,
        targetChapter: ChapterItem,
        context: ReaderIssueContext,
        retry: Bool
    ) -> Bool {
        guard !retry else { return false }
        switch context {
        case .previousChapter, .nextChapter, .jumpChapter:
            break
        default:
            return false
        }
        if let activeFailedChapterID, activeFailedChapterID == targetChapter.id {
            return true
        }
        if let activeFailedChapterURL, chapterURLMatches(activeFailedChapterURL, targetChapter.url) {
            return true
        }
        return false
    }
}
