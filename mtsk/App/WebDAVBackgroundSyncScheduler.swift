//
//  WebDAVBackgroundSyncScheduler.swift
//  mtsk
//
//  Created by Codex on 2026/5/10.
//

import Foundation
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

enum WebDAVAutoSyncPolicy {
    static let intervalKey = "webdav.autoSyncIntervalHours"
    static let defaultIntervalHours = 24
    static let minimumIntervalHours = 1
    static let maximumIntervalHours = 168

    static func intervalHours(from defaults: UserDefaults) -> Int {
        normalizedIntervalHours(defaults.object(forKey: intervalKey) as? Int)
    }

    static func normalizedIntervalHours(_ value: Int?) -> Int {
        guard let value, value > 0 else { return defaultIntervalHours }
        return min(maximumIntervalHours, max(minimumIntervalHours, value))
    }
}

@MainActor
final class WebDAVBackgroundSyncScheduler {
    static let shared = WebDAVBackgroundSyncScheduler()
    static let taskIdentifier = "com.mtsk.webdav.backup.refresh"

    private var isRegistered = false

    private init() {}

    func register(container: DependencyContainer) {
        #if canImport(BackgroundTasks)
        guard !isRegistered else { return }
        isRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.taskIdentifier,
            using: nil
        ) { task in
            Task { @MainActor in
                self.handle(task: task, container: container)
            }
        }
        scheduleFromCurrentSettings()
        #endif
    }

    func scheduleFromCurrentSettings() {
        #if canImport(BackgroundTasks)
        let defaults = UserDefaults.standard
        let enabled = defaults.bool(forKey: "webdav.autoSync")
        let intervalHours = WebDAVAutoSyncPolicy.intervalHours(from: defaults)
        if enabled {
            schedule(intervalHours: intervalHours)
        } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
        }
        #endif
    }

    func schedule(intervalHours: Int) {
        #if canImport(BackgroundTasks)
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: TimeInterval(max(intervalHours, 1) * 3600))
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // BGTaskScheduler can reject requests in Simulator, Low Power Mode,
            // or when the identifier is unavailable. Keep this non-fatal.
            NSLog("WebDAV background sync schedule failed: \(error.localizedDescription)")
        }
        #endif
    }

    #if canImport(BackgroundTasks)
    private func handle(task: BGTask, container: DependencyContainer) {
        scheduleFromCurrentSettings()
        guard let refreshTask = task as? BGAppRefreshTask else {
            task.setTaskCompleted(success: false)
            return
        }

        let defaults = UserDefaults.standard
        let endpoint = defaults.string(forKey: "webdav.endpoint") ?? ""
        let username = defaults.string(forKey: "webdav.username") ?? ""
        let password = WebDAVCredentialStore.password(forEndpoint: endpoint, username: username)
        let enabled = defaults.bool(forKey: "webdav.autoSync")
        let intervalHours = WebDAVAutoSyncPolicy.intervalHours(from: defaults)
        let configuration = WebDAVBackupConfiguration(
            endpoint: endpoint,
            username: username,
            password: password
        )

        let completion = BackgroundTaskCompletionLatch { refreshTask.setTaskCompleted(success: $0) }
        let syncTask = Task { @MainActor in
            let viewModel = MeViewModel(
                sourceRepository: container.sourceRepository,
                cacheRepository: container.cacheRepository,
                progressRepository: container.progressRepository,
                coverStore: container.coverStore,
                fetchSearchHistoryUseCase: container.fetchSearchHistoryUseCase,
                saveSearchHistoryUseCase: container.saveSearchHistoryUseCase,
                fetchBookDetailUseCase: container.fetchBookDetailUseCase,
                fetchChapterListUseCase: container.fetchChapterListUseCase,
                fetchChapterContentUseCase: container.fetchChapterContentUseCase,
                appLogger: container.logger,
                bookDataStore: container.backupBookDataStore,
                premiumGate: container.premiumGate,
                // Match foreground WebDAV snapshot classification: local TXT
                // anchors get their dedicated section and never masquerade as
                // retained online annotations when restored on another device.
                localBookLibrary: container.localBookLibrary
            )
            let succeeded = await viewModel.performWebDAVAutoSyncIfNeeded(
                configuration: configuration,
                enabled: enabled,
                intervalHours: intervalHours
            )
            completion.finish(succeeded && !Task.isCancelled)
        }

        refreshTask.expirationHandler = {
            syncTask.cancel()
            Task { @MainActor in completion.finish(false) }
        }
    }
    #endif
}
