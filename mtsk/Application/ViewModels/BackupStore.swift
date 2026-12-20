import Foundation

/// Common state surface shared by local and destination-backed backup
/// controllers. File formats and destination writers stay inside each store.
@MainActor
protocol BackupStore: AnyObject, ObservableObject {
    var isWorking: Bool { get }
    var message: String? { get set }
}

extension BackupStore {
    /// Shared status line for every backup surface.
    var statusText: String? {
        if isWorking { return String(localized: "正在处理备份，请稍候…") }
        return message
    }
}

extension LocalBackupController: BackupStore {}
extension ICloudBackupController: BackupStore {}
