import Foundation

@MainActor
final class ICloudBackupController: ObservableObject {
    #if SELF_SIGNED_FULL_ACCESS
    typealias BackupDestinationStore = FolderBackupStore
    static let automaticKey = "folder.backup.automatic"
    static let includeBooksKey = "folder.backup.includeLocalBooks"
    static let intervalKey = "folder.backup.intervalHours"
    #else
    typealias BackupDestinationStore = ICloudBackupStore
    static let automaticKey = "icloud.backup.automatic"
    static let includeBooksKey = "icloud.backup.includeLocalBooks"
    static let intervalKey = "icloud.backup.intervalHours"
    #endif
    let store: BackupDestinationStore
    @Published private(set) var isWorking = false
    @Published var message: String?
    @Published private(set) var lastPreparedAt: Date?
    private let library: LocalBookLibrary
    private let gate: PremiumGate
    private let makeViewModel: () -> MeViewModel
    private lazy var snapshotBuilder = BackupSnapshotBuilder(makeViewModel: makeViewModel)
    private let backupOperationCoordinator: BackupOperationCoordinator
    private let defaults: UserDefaults

    init(store: BackupDestinationStore? = nil, library: LocalBookLibrary, gate: PremiumGate,
         defaults: UserDefaults = .standard, makeViewModel: @escaping () -> MeViewModel) {
        #if SELF_SIGNED_FULL_ACCESS
        self.store = store ?? FolderBackupStore(defaults: defaults)
        #else
        self.store = store ?? ICloudBackupStore()
        #endif
        self.library = library
        self.gate = gate
        self.defaults = defaults
        self.makeViewModel = makeViewModel
        self.backupOperationCoordinator = makeViewModel().backupOperationCoordinator
        defaults.register(defaults: [Self.includeBooksKey: true, Self.intervalKey: 24])
        gate.onChange { [weak self] in
            guard let self, !self.gate.allows(.iCloudBackup) else { return }
            self.store.disconnect()
            self.lastPreparedAt = nil
            self.message = "iCloud 备份与恢复需要 Pro。"
        }
    }

    private func currentDestinationID() -> String? {
        #if SELF_SIGNED_FULL_ACCESS
        return store.accountID
        #else
        return ICloudBackupStore.currentAccountID()
        #endif
    }

    private func requireDestination(_ expected: String?) throws {
        guard let expected, store.accountID == expected, currentDestinationID() == expected else {
            #if SELF_SIGNED_FULL_ACCESS
            throw FolderBackupError.changed
            #else
            throw ICloudBackupError.accountChanged
            #endif
        }
    }

    #if SELF_SIGNED_FULL_ACCESS
    func chooseFolder(_ url: URL) async {
        guard !isWorking, !store.isSearching else { message = ICloudBackupError.busy.localizedDescription; return }
        isWorking = true
        defer { isWorking = false }
        do {
            try await store.selectFolder(url)
            defaults.set(false, forKey: Self.automaticKey)
            lastPreparedAt = nil
            message = "已选择备份文件夹。点“立即备份”可创建快照。"
        } catch {
            message = "无法使用此文件夹。\(error.localizedDescription)"
        }
    }
    #endif

    func refresh() async {
        #if SELF_SIGNED_FULL_ACCESS
        guard !isWorking, !store.isSearching else { return }
        guard store.accountID != nil else {
            message = nil
            lastPreparedAt = nil
            return
        }
        #endif
        message = nil
        do {
            try await gate.requireResolved(.iCloudBackup)
            try await store.connect()
            if let account = store.accountID {
                lastPreparedAt = defaults.object(forKey: "icloud.backup.last.\(account)") as? Date
            }
        } catch {
            store.disconnect()
            lastPreparedAt = nil
            message = error.localizedDescription
        }
    }

    func backup(automatic: Bool = false) async throws {
        guard !isWorking, !library.isImporting else { throw ICloudBackupError.busy }
        #if SELF_SIGNED_FULL_ACCESS
        if automatic, !defaults.bool(forKey: Self.automaticKey) { return }
        guard let selected = store.accountID else { throw FolderBackupError.chooseFolder }
        #endif
        guard let operationClaim = backupOperationCoordinator.acquire() else { throw ICloudBackupError.busy }
        isWorking = true
        defer {
            isWorking = false
            backupOperationCoordinator.release(operationClaim)
        }
        try await gate.requireResolved(.iCloudBackup)
        try await store.connect()
        #if SELF_SIGNED_FULL_ACCESS
        try requireDestination(selected)
        let account = selected
        #else
        guard let account = store.accountID else { throw ICloudBackupError.unavailable }
        #endif
        let includeBooks = defaults.bool(forKey: Self.includeBooksKey)
        let localBooks = try await library.snapshotForBackup()
        let books = includeBooks ? localBooks : []
        guard !books.contains(where: { $0.pendingArchiveRestore == true }) else {
            throw LocalBookArchiveError.invalid("本地书库仍有未完成的恢复，请先重试恢复后再备份。")
        }
        // Archive inclusion controls original files only. Data sidecars and
        // explicitly documented local-book notes remain in the data payload.
        let artifact = try await snapshotBuilder.build(localBooks: localBooks, forICloud: true,
                                                       operationClaim: operationClaim)
        if automatic, artifact.isEmptyForAutomaticICloudBackup, books.isEmpty {
            message = "本机没有书源、书架和待备份的本地书籍，已跳过自动备份。"
            return
        }
        let fingerprintWork = Task.detached(priority: .utility) {
            try ICloudBackupPackage.fingerprint(data: artifact.data, books: books)
        }
        let fingerprint = try await withTaskCancellationHandler {
            try await fingerprintWork.value
        } onCancel: {
            fingerprintWork.cancel()
        }
        try Task.checkCancellation()
        if automatic, defaults.string(forKey: "icloud.backup.fingerprint.\(account)") == fingerprint,
           let latest = defaults.string(forKey: "icloud.backup.latest.\(account)"),
           let previous = store.records.first(where: { $0.id == latest }) {
            #if SELF_SIGNED_FULL_ACCESS
            if try await store.hasValidSnapshot(previous) { return }
            #else
            if previous.isUploaded && previous.uploadError == nil { return }
            #endif
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("icloud-backup-\(UUID().uuidString)", isDirectory: true)
        defer { Task.detached { try? FileManager.default.removeItem(at: directory) } }
        let root = library.rootURL
        let work = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // Existing manual ZIP exports skip missing originals. A cloud snapshot must not silently do so.
            for book in books {
                let original = root.appendingPathComponent(book.id).appendingPathComponent(LocalBookArchive.originalName(book))
                _ = try ICloudBackupPackage.regularFileSize(original)
                if let cover = book.customCoverPath {
                    _ = try ICloudBackupPackage.regularFileSize(root.appendingPathComponent(book.id).appendingPathComponent((cover as NSString).lastPathComponent))
                }
            }
            let archive = books.isEmpty ? nil : try LocalBookArchive.export(
                books: books, root: root, to: directory, requireAllOriginals: true)
            for book in books {
                let original = root.appendingPathComponent(book.id).appendingPathComponent(LocalBookArchive.originalName(book))
                _ = try ICloudBackupPackage.regularFileSize(original)
                if let cover = book.customCoverPath {
                    _ = try ICloudBackupPackage.regularFileSize(root.appendingPathComponent(book.id).appendingPathComponent((cover as NSString).lastPathComponent))
                }
            }
            try Task.checkCancellation()
            return try ICloudBackupPackage.create(data: artifact.data, booksArchive: archive, in: directory)
        }
        let package = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
        try await gate.requireResolved(.iCloudBackup)
        try requireDestination(account)
        #if SELF_SIGNED_FULL_ACCESS
        if automatic, !defaults.bool(forKey: Self.automaticKey) { throw CancellationError() }
        #endif
        try await store.publish(package)
        try Task.checkCancellation()
        try requireDestination(account)
        let now = Date()
        defaults.set(now, forKey: "icloud.backup.last.\(account)")
        defaults.set(fingerprint, forKey: "icloud.backup.fingerprint.\(account)")
        defaults.set(package.lastPathComponent, forKey: "icloud.backup.latest.\(account)")
        lastPreparedAt = now
        #if SELF_SIGNED_FULL_ACCESS
        message = "快照已保存到所选文件夹。云端同步状态请在“文件”中查看。"
        #else
        message = "备份已生成并交给 iCloud，云端上传完成状态请查看下方列表。"
        #endif
    }

    func automaticBackupIfNeeded(now: Date = Date()) async -> Bool {
        guard defaults.bool(forKey: Self.automaticKey) else { return true }
        // Let BGTaskScheduler retry a due operation skipped because a manual
        // export/restore is still holding the controller's work slot.
        guard !BackgroundBackupTaskPolicy.shouldRetryICloud(automaticEnabled: true,
                                                            busy: isWorking || !backupOperationCoordinator.canAcquire) else { return false }
        #if SELF_SIGNED_FULL_ACCESS
        guard !store.isSearching, store.accountID != nil else { return true }
        #endif
        guard let account = currentDestinationID() else { return false }
        let last = ["checked", "last"].compactMap { defaults.object(forKey: "icloud.backup.\($0).\(account)") as? Date }.max()
        guard Self.isDue(last: last, now: now, intervalHours: defaults.integer(forKey: Self.intervalKey)) else { return true }
        do {
            try await backup(automatic: true)
            try requireDestination(account)
            defaults.set(now, forKey: "icloud.backup.checked.\(account)")
            return true
        }
        catch { message = "自动备份未完成：\(error.localizedDescription)"; return false }
    }

    nonisolated static func isDue(last: Date?, now: Date, intervalHours: Int) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= TimeInterval(min(168, max(1, intervalHours)) * 3600)
    }

    func restore(_ record: ICloudBackupRecord) async throws {
        guard !isWorking, !library.isImporting, let operationClaim = backupOperationCoordinator.acquire() else {
            throw ICloudBackupError.busy
        }
        isWorking = true
        defer {
            isWorking = false
            backupOperationCoordinator.release(operationClaim)
        }
        try await gate.requireResolved(.iCloudBackup)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("icloud-restore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { Task.detached { try? FileManager.default.removeItem(at: temporary) } }
        message = "正在下载并校验备份…"
        let package = try await store.localCopy(of: record, to: temporary)
        let account = store.accountID
        let viewModel = makeViewModel()
        // Read, decode, and validate off the main actor once; release raw JSON Data before DB mutations.
        let decodeWork = Task.detached(priority: .userInitiated) {
            let data = try ICloudBackupPackage.readBounded(
                package.appendingPathComponent(ICloudBackupPackage.dataName),
                maximumBytes: ICloudBackupPackage.maximumDataBytes
            )
            return try MeViewModel.decodeValidatedICloudBackupOffMainActor(from: data)
        }
        let validatedPackage = try await withTaskCancellationHandler {
            try await decodeWork.value
        } onCancel: {
            decodeWork.cancel()
        }
        try Task.checkCancellation()
        try await gate.requireResolved(.iCloudBackup)
        try requireDestination(account)
        var bookResult: LocalBookArchiveRestoreResult?
        let booksArchive = package.appendingPathComponent(ICloudBackupPackage.booksName)
        if FileManager.default.fileExists(atPath: booksArchive.path) {
            bookResult = try await LocalBookArchive.restore(from: booksArchive, into: library)
        }
        do {
            let localBooks = try await library.snapshotForBackup()
            try await viewModel.restoreICloudBackup(package: validatedPackage, localBooks: localBooks,
                                                    operationClaim: operationClaim)
        }
        catch {
            message = "普通数据恢复失败；已恢复的本地书籍会保留，可重试：\(error.localizedDescription)"
            throw error
        }
        var result = viewModel.actionMessage ?? "普通数据已恢复。"
        if let books = bookResult {
            result += " 本地书库恢复 \(books.restored) 本，保留已有 \(books.skippedExisting) 本。"
            if !books.failed.isEmpty {
                result += " \(books.failed.count) 本未完成：\(books.failed.prefix(3).joined(separator: "、"))；可重试本备份补齐。"
            }
        }
        message = result
    }

    func delete(_ record: ICloudBackupRecord) async throws {
        guard !isWorking, let operationClaim = backupOperationCoordinator.acquire() else { throw ICloudBackupError.busy }
        isWorking = true
        defer {
            isWorking = false
            backupOperationCoordinator.release(operationClaim)
        }
        try await gate.requireResolved(.iCloudBackup)
        try await store.delete(record)
        message = "已删除所选备份。"
    }

}
