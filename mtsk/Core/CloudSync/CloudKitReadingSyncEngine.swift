import CloudKit
import Foundation

@MainActor
final class CloudKitReadingSyncEngine: ObservableObject {
    static let shared = CloudKitReadingSyncEngine()
    static let enabledKey = "cloudSync.readingEnabled"
    private static let accountKey = "cloudSync.reading.account"
    private static let lastSyncKey = "cloudSync.reading.lastSync"

    enum Status: Equatable {
        case idle
        case syncing
        case succeeded(Date)
        case failed(String)
    }

    @Published private(set) var status: Status = .idle
    @Published private(set) var availability: ICloudSyncAvailability = .checking
    @Published private(set) var lastSyncAt: Date?
    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.enabledKey)
            invalidateWork()
            defaults.removeObject(forKey: Self.accountKey)
            status = .idle
            if isEnabled {
                Task { await syncNow() }
            }
        }
    }

    private let defaults: UserDefaults
    private lazy var container: CKContainer? = {
        guard ICloudConfiguration.isConfigured else { return nil }
        return CKContainer(identifier: ICloudConfiguration.containerIdentifier)
    }()
    private var store: SQLiteReadingSyncStore?
    private var gate: PremiumGate?
    private var preparedAccount: String?
    private var debounceTask: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var generation = 0
    private var requestedAgain = false
    private var accountObserver: NSObjectProtocol?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.lastSyncAt = defaults.object(forKey: Self.lastSyncKey) as? Date
        self.isEnabled = defaults.bool(forKey: Self.enabledKey)
        accountObserver = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isEnabled else { return }
                self.invalidateWork()
                await self.syncNow()
            }
        }
    }

    deinit { if let accountObserver { NotificationCenter.default.removeObserver(accountObserver) } }

    private func invalidateWork() {
        generation += 1
        debounceTask?.cancel()
        syncTask?.cancel()
        syncTask = nil
        preparedAccount = nil
    }

    func configure(database: Database, gate: PremiumGate) {
        store = SQLiteReadingSyncStore(database: database)
        self.gate = gate
    }

    func refreshAvailability() async {
        let next = await ICloudSyncCapability.probe()
        availability = next
        if !next.canSync, isEnabled {
            isEnabled = false
            status = .failed(next.message ?? String(localized: "iCloud 同步不可用。"))
        }
    }

    func scheduleSync() {
        guard isEnabled, store != nil else { return }
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
            await self?.syncNow()
        }
    }

    func syncNow() async {
        guard isEnabled, let store else { return }
        await refreshAvailability()
        guard availability.canSync else {
            status = .failed(availability.message ?? String(localized: "iCloud 同步不可用。"))
            return
        }
        guard let container else {
            status = .failed(String(localized: "当前安装方式未包含 iCloud 能力，此安装方式不支持 iCloud 同步。"))
            return
        }
        if let syncTask {
            requestedAgain = true
            await syncTask.value
            return
        }
        let currentGeneration = generation
        let task = Task {
            defer { if generation == currentGeneration { syncTask = nil } }
            status = .syncing
            do {
                if PremiumBuildPolicy.current != .selfSigned {
                    guard let gate else { throw PremiumEntitlementsUnavailableError() }
                    try await gate.requireResolved(.iCloudBackup)
                }
                try Task.checkCancellation()
                let account = try await container.userRecordID().recordName
                try Task.checkCancellation()
                if let bound = defaults.string(forKey: Self.accountKey), bound != account {
                    isEnabled = false
                    status = .failed(String(localized: "iCloud 账户已更换。如需同步到当前账户，请重新开启同步。"))
                    return
                }
                defaults.set(account, forKey: Self.accountKey)
                try await store.prepare(account: account)
                repeat {
                    requestedAgain = false
                    try await prepareZone(for: account, store: store)
                    try await pull(account: account, store: store)
                    try await push(account: account, store: store)
                    try validate(account)
                } while requestedAgain
                let now = Date()
                lastSyncAt = now
                defaults.set(now, forKey: Self.lastSyncKey)
                status = .succeeded(now)
            } catch {
                if let ckError = error as? CKError, [.zoneNotFound, .userDeletedZone].contains(ckError.code) {
                    preparedAccount = nil
                }
                if generation == currentGeneration { status = .failed(Self.failureMessage(for: error)) }
            }
        }
        syncTask = task
        await task.value
    }

    nonisolated static func failureMessage(for error: Error) -> String {
        if let ckError = error as? CKError, ckError.code == .missingEntitlement {
            return String(localized: "当前安装方式未包含 iCloud 能力，此安装方式不支持 iCloud 同步。阅读进度和笔记仍保存在本机。")
        }
        let itemErrors = (error as? CKError)?.partialErrorsByItemID.map { Array($0.values) } ?? []
        let hasMissingProductionType = ([error] + itemErrors).contains { cause in
            let detail = cause as NSError
            return detail.domain == CKErrorDomain
                && detail.localizedDescription.localizedCaseInsensitiveContains("cannot create new type")
                && detail.localizedDescription.localizedCaseInsensitiveContains("production schema")
        }
        if hasMissingProductionType {
            return String(localized: "iCloud 容器还没有部署当前环境的数据结构。阅读进度和笔记仍保留在本机；可在 CloudKit 控制台部署 schema 后重试。")
        }
        return error.localizedDescription
    }

    private func validate(_ account: String) throws {
        try Task.checkCancellation()
        guard isEnabled, defaults.string(forKey: Self.accountKey) == account else { throw CancellationError() }
        if PremiumBuildPolicy.current != .selfSigned {
            guard let gate else { throw PremiumEntitlementsUnavailableError() }
            try gate.require(.iCloudBackup)
        }
    }

    private func prepareZone(for account: String, store: SQLiteReadingSyncStore) async throws {
        try validate(account)
        guard let cloud = container?.privateCloudDatabase else {
            throw ReaderError.storageFailure(String(localized: "当前安装方式未包含 iCloud 能力。"))
        }
        guard preparedAccount != account else { return }
        do {
            _ = try await cloud.recordZone(for: CloudSyncZone.zoneID)
        } catch let error as CKError where [.zoneNotFound, .userDeletedZone].contains(error.code) {
            try validate(account)
            defaults.removeObject(forKey: tokenKey(account))
            try await store.resetVersions(account: account)
            try validate(account)
            _ = try await cloud.save(CKRecordZone(zoneID: CloudSyncZone.zoneID))
        }
        try validate(account)
        preparedAccount = account
    }

    private func tokenKey(_ account: String) -> String { "cloudSync.reading.zoneChangeToken.\(account)" }

    private func pull(account: String, store: SQLiteReadingSyncStore) async throws {
        guard let cloud = container?.privateCloudDatabase else {
            throw ReaderError.storageFailure(String(localized: "当前安装方式未包含 iCloud 能力。"))
        }
        let key = tokenKey(account)
        var token = defaults.data(forKey: key).flatMap {
            try? NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0)
        }
        var applied = false
        defer { if applied { NotificationCenter.default.post(name: .bookshelfDidChange, object: nil) } }
        while true {
            try validate(account)
            do {
                let page = try await cloud.recordZoneChanges(inZoneWith: CloudSyncZone.zoneID, since: token)
                for result in page.modificationResultsByID.values {
                    try validate(account)
                    try await store.acknowledge(try result.get().record, account: account, applyingRemote: true)
                    applied = true
                }
                for deletion in page.deletions {
                    try validate(account)
                    guard [CloudSyncRecordType.readingProgress, CloudSyncRecordType.bookAnnotation].contains(deletion.recordType) else { continue }
                    try await store.acknowledgeRemoteDeletion(deletion.recordID, account: account)
                    applied = true
                }
                try validate(account)
                let data = try NSKeyedArchiver.archivedData(withRootObject: page.changeToken, requiringSecureCoding: true)
                defaults.set(data, forKey: key)
                guard page.moreComing else { return }
                token = page.changeToken
            } catch let error as CKError where error.code == .changeTokenExpired && token != nil {
                defaults.removeObject(forKey: key)
                token = nil
            }
        }
    }

    private func push(account: String, store: SQLiteReadingSyncStore) async throws {
        guard let cloud = container?.privateCloudDatabase else {
            throw ReaderError.storageFailure(String(localized: "当前安装方式未包含 iCloud 能力。"))
        }
        while true {
            try validate(account)
            let deletions = try await store.pendingDeletions(account: account)
            if !deletions.isEmpty {
                try validate(account)
                let result = try await cloud.modifyRecords(saving: [], deleting: deletions,
                                                           savePolicy: .ifServerRecordUnchanged, atomically: false)
                for recordID in deletions {
                    try validate(account)
                    guard let itemResult = result.deleteResults[recordID] else {
                        throw ReaderError.storageFailure(String(localized: "iCloud 未确认阅读记录删除。"))
                    }
                    do { try itemResult.get() }
                    catch let error as CKError where error.code == .unknownItem { /* already absent */ }
                    try await store.acknowledgeLocalDeletion(recordID, account: account)
                }
                continue
            }
            let pending = try await store.pending(account: account)
            guard !pending.isEmpty else { return }
            try validate(account)
            let batch = try await cloud.modifyRecords(saving: pending, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false)
            for record in pending {
                try validate(account)
                guard var result = batch.saveResults[record.recordID] else {
                    throw ReaderError.storageFailure(String(localized: "iCloud 未确认阅读记录写入。"))
                }
                var retries = 3
                var remoteWinner: CKRecord?
                while case .failure(let error) = result {
                    guard let conflict = error as? CKError, conflict.code == .serverRecordChanged,
                          let server = conflict.serverRecord else { throw error }
                    guard let merged = try CloudSyncRecordMapper.merging(record, into: server) else {
                        remoteWinner = server
                        break
                    }
                    guard retries > 0 else { throw error }
                    retries -= 1
                    try validate(account)
                    do { result = .success(try await cloud.save(merged)) }
                    catch { result = .failure(error) }
                }
                try validate(account)
                try await store.acknowledge(remoteWinner ?? record, account: account, applyingRemote: remoteWinner != nil)
                if remoteWinner != nil { NotificationCenter.default.post(name: .bookshelfDidChange, object: nil) }
            }
        }
    }
}
