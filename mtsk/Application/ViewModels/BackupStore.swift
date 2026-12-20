import Foundation

/// Common state surface shared by local and destination-backed backup
/// controllers. File formats and destination writers stay inside each store.
@MainActor
protocol BackupStore: AnyObject {
    var isWorking: Bool { get }
    var message: String? { get set }
}

extension LocalBackupController: BackupStore {}
extension ICloudBackupController: BackupStore {}
