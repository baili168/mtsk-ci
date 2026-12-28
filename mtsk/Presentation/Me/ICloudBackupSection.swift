import SwiftUI

#if !SELF_SIGNED_FULL_ACCESS
struct ICloudBackupSection: View {
    @EnvironmentObject private var container: DependencyContainer
    @ObservedObject var controller: ICloudBackupController
    @ObservedObject private var store: ICloudBackupStore
    @AppStorage(ICloudBackupController.automaticKey) private var automatic = false
    @AppStorage(ICloudBackupController.includeBooksKey) private var includeBooks = true
    @AppStorage(ICloudBackupController.intervalKey) private var intervalHours = 24
    @State private var restoreCandidate: ICloudBackupRecord?
    @State private var deleteCandidate: ICloudBackupRecord?
    @State private var paywall: PremiumFeature?

    init(controller: ICloudBackupController) {
        self.controller = controller
        _store = ObservedObject(wrappedValue: controller.store)
    }

    var body: some View {
        Section {
            Toggle("包含本地 EPUB、PDF、TXT 原件", isOn: $includeBooks)
                .accessibilityIdentifier("icloud.backup.includeBooks")
            Toggle("自动备份到 iCloud", isOn: Binding(
                get: { automatic },
                set: { enabled in
                    if !enabled { automatic = false; return }
                    Task {
                        do { try await container.premiumGate.requireResolved(.iCloudBackup); automatic = true }
                        catch { handle(error) }
                    }
                }
            ))
            .accessibilityIdentifier("icloud.backup.automatic")
            if automatic {
                Picker("备份间隔", selection: $intervalHours) {
                    Text("6 小时").tag(6)
                    Text("每天").tag(24)
                    Text("每 3 天").tag(72)
                }
            }
            Button {
                Task { do { try await controller.backup() } catch { handle(error) } }
            } label: { Label("立即备份到 iCloud", systemImage: "icloud.and.arrow.up") }
            .accessibilityIdentifier("icloud.backup.now")
            Button {
                Task { await controller.refresh() }
            } label: { Label("刷新 iCloud 备份列表", systemImage: "arrow.clockwise.icloud") }
            .accessibilityIdentifier("icloud.backup.refresh")
            if controller.isWorking { ProgressView("正在处理 iCloud 备份…") }
            if store.isSearching { ProgressView("正在读取 iCloud 备份列表…") }
            if let date = controller.lastPreparedAt {
                Text("最近生成：\(date.formatted(date: .abbreviated, time: .shortened))")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let message = controller.message {
                Text(message).font(.footnote).accessibilityIdentifier("icloud.backup.message")
            }
            if store.records.isEmpty, !store.isSearching {
                Text("暂无可显示的 iCloud 备份。可刷新列表，或先创建一份备份。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(store.records) { record in
                VStack(alignment: .leading, spacing: 8) {
                    Text(record.modifiedAt.formatted(date: .abbreviated, time: .shortened))
                    Text(record.uploadError ?? (record.isUploaded ? "已上传到 iCloud" : "等待 iCloud 完成上传"))
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack {
                        Button("恢复此备份") { restoreCandidate = record }
                        Spacer()
                        Button("删除", role: .destructive) { deleteCandidate = record }
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.vertical, 4)
            }
        } header: {
            Text("iCloud 备份")
        } footer: {
            Text("包含书源及订阅地址、书架、阅读与听书位置、书签、划线、笔记和阅读设置，可选择包含本地书籍原件；订阅地址可能含私人链接，请勿公开分享。本地书笔记随数据备份，恢复时需有对应的本地书籍。不包含可重新下载的缓存、钥匙串密码或购买权益。上传由 iCloud Drive 完成，自动备份由系统安排，并在回到 App 时补触发；不会定时唤醒被强制退出的 App。每次保留独立快照，不自动覆盖或删除旧备份，请留意 iCloud 空间。")
        }
        .disabled(controller.isWorking)
        .task { await controller.refresh() }
        .onChangeCompat(of: store.accountID) { _ in Task { await controller.refresh() } }
        .onChangeCompat(of: automatic) { enabled in
            ICloudBackupScheduler.shared.schedule()
            if enabled { Task { _ = await controller.automaticBackupIfNeeded() } }
        }
        .onChangeCompat(of: intervalHours) { _ in ICloudBackupScheduler.shared.schedule() }
        .premiumPaywallSheet(feature: $paywall)
        .alert("恢复 iCloud 备份？", isPresented: Binding(get: { restoreCandidate != nil }, set: { if !$0 { restoreCandidate = nil } })) {
            Button("取消", role: .cancel) { restoreCandidate = nil }
            Button("恢复") {
                guard let record = restoreCandidate else { return }
                restoreCandidate = nil
                Task { do { try await controller.restore(record) } catch { handle(error) } }
            }
        } message: {
            Text("将下载并校验备份，合并普通数据并保留较新的本地阅读进度。已存在的本地书籍保留，不覆盖；划线和笔记合并并保留较新版本，本地书笔记仅恢复到已有或本次恢复成功的书籍；阅读设置按备份恢复。")
        }
        .alert("删除这份 iCloud 备份？", isPresented: Binding(get: { deleteCandidate != nil }, set: { if !$0 { deleteCandidate = nil } })) {
            Button("取消", role: .cancel) { deleteCandidate = nil }
            Button("删除", role: .destructive) {
                guard let record = deleteCandidate else { return }
                deleteCandidate = nil
                Task { do { try await controller.delete(record) } catch { handle(error) } }
            }
        } message: { Text("此操作会从同一 Apple 账户的所有设备移除这份备份。本机书籍不会被删除。") }
    }

    private func handle(_ error: Error) {
        if let premium = error as? PremiumRequiredError { paywall = premium.feature }
        else { controller.message = error.localizedDescription }
    }
}
#endif
