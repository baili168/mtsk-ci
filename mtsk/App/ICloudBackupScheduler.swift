import Foundation
import BackgroundTasks

@MainActor
final class BackgroundTaskCompletionLatch {
    private var completed = false
    private let action: @MainActor @Sendable (Bool) -> Void

    init(action: @escaping @MainActor @Sendable (Bool) -> Void) {
        self.action = action
    }

    func finish(_ succeeded: Bool) {
        guard !completed else { return }
        completed = true
        action(succeeded)
    }
}

enum BackgroundBackupTaskPolicy {
    static func shouldRetryICloud(automaticEnabled: Bool, busy: Bool) -> Bool {
        automaticEnabled && busy
    }

    static func shouldRetryWebDAV(automaticEnabled: Bool, configurationIsUsable: Bool, busy: Bool) -> Bool {
        automaticEnabled && (!configurationIsUsable || busy)
    }
}

@MainActor
final class ICloudBackupScheduler {
    static let shared = ICloudBackupScheduler()
    static let taskIdentifier = "com.mantou.mtsk.icloud.backup"
    private var registered = false
    private init() {}

    func register(controller: ICloudBackupController) {
        guard !registered else { return }
        registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.taskIdentifier, using: nil) { task in
            Task { @MainActor in
                self.schedule()
                let completion = BackgroundTaskCompletionLatch { task.setTaskCompleted(success: $0) }
                let work = Task { @MainActor in
                    let success = await controller.automaticBackupIfNeeded()
                    completion.finish(success && !Task.isCancelled)
                }
                task.expirationHandler = {
                    work.cancel()
                    Task { @MainActor in completion.finish(false) }
                }
            }
        }
        schedule()
    }

    func schedule() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: ICloudBackupController.automaticKey) else { return }
        let hours = min(168, max(1, defaults.integer(forKey: ICloudBackupController.intervalKey)))
        let request = BGProcessingTaskRequest(identifier: Self.taskIdentifier)
        request.requiresNetworkConnectivity = true
        request.earliestBeginDate = Date(timeIntervalSinceNow: TimeInterval(hours * 3600))
        do { try BGTaskScheduler.shared.submit(request) }
        catch { NSLog("iCloud backup background scheduling unavailable: %@", error.localizedDescription) }
    }
}
