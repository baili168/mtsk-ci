#if SELF_SIGNED_FULL_ACCESS
import SwiftUI
import UniformTypeIdentifiers

/// The system picker grants access to the chosen folder, including folders in iCloud Drive.
struct FolderBackupSection: View {
    @ObservedObject var controller: ICloudBackupController
    @ObservedObject private var store: FolderBackupStore
    @AppStorage(ICloudBackupController.automaticKey) private var automatic = false
    @AppStorage(ICloudBackupController.includeBooksKey) private var includeBooks = true
    @AppStorage(ICloudBackupController.intervalKey) private var hours = 24
    @State private var picking = false
    @State private var selecting = false
    @State private var pending: PendingAction?

    private enum PendingAction: Identifiable {
        case forget, restore(ICloudBackupRecord), delete(ICloudBackupRecord)
        var id: String {
            switch self {
            case .forget: return "forget"
            case .restore(let record): return "restore-" + record.id
            case .delete(let record): return "delete-" + record.id
            }
        }
    }

    init(controller: ICloudBackupController) {
        self.controller = controller
        _store = ObservedObject(wrappedValue: controller.store)
    }

    var body: some View {
        Section {
            Button { picking = true } label: {
                HStack {
                    Label(store.folderName ?? "选择备份文件夹", systemImage: "folder.badge.plus")
                    if store.folderName != nil {
                        Spacer()
                        Text("更换").font(.subheadline)
                    }
                }
            }
            .accessibilityIdentifier("folder.backup.choose")
            if store.folderName != nil {
                options
                Button("停止使用此文件夹", role: .destructive) { pending = .forget }
            }
            if selecting || store.isSearching || controller.isWorking {
                ProgressView("正在处理备份…")
            }
            if let message = controller.message {
                Text(message).font(.footnote).accessibilityIdentifier("folder.backup.message")
            }
        } header: {
            Text("文件夹备份")
        } footer: {
            Text("在“文件”中选择 iCloud Drive 下的专用文件夹，也可选择“我的 iPhone”。备份包含书源、书架、进度、笔记和阅读设置。请勿选择公开共享目录。更换目录后需重新开启自动备份。")
        }
        .disabled(controller.isWorking || selecting || store.isSearching)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                guard let folder = urls.first else { return }
                Task { await select(folder) }
            case .failure(let error): controller.message = error.localizedDescription
            }
        }
        .alert(item: $pending, content: confirmation)
        .task { if !controller.isWorking { await controller.refresh() } }
        .onChangeCompat(of: automatic) { enabled in
            ICloudBackupScheduler.shared.schedule()
            if enabled { Task { _ = await controller.automaticBackupIfNeeded() } }
        }
        .onChangeCompat(of: hours) { _ in ICloudBackupScheduler.shared.schedule() }

        if store.folderName != nil {
            Section {
                if store.records.isEmpty && !store.isSearching {
                    Text("此文件夹中暂无备份").foregroundStyle(.secondary)
                }
                ForEach(store.records) { record in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(record.modifiedAt.formatted(date: .abbreviated, time: .standard))
                        Text(record.id.hasPrefix("mtsk-books-") ? "含本地书籍原件" : "仅阅读数据")
                            .font(.footnote).foregroundStyle(.secondary)
                        HStack {
                            Button("恢复此备份") { pending = .restore(record) }
                            Spacer()
                            Button("删除", role: .destructive) { pending = .delete(record) }
                        }
                        .buttonStyle(.borderless)
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("备份记录")
            } footer: {
                Text("每次备份会创建独立快照。云端上传进度请在“文件”中查看。在另一台设备选择同一文件夹即可恢复，不会实时同步阅读进度。")
            }
            .disabled(controller.isWorking || selecting || store.isSearching)
        }
    }

    @ViewBuilder private var options: some View {
        Toggle("包含本地 EPUB、PDF、TXT 原件", isOn: $includeBooks)
        Toggle("自动备份到此文件夹", isOn: $automatic)
        if automatic {
            Picker("备份间隔", selection: $hours) {
                Text("6 小时").tag(6)
                Text("每天").tag(24)
                Text("每 3 天").tag(72)
            }
            Text("系统安排后台任务，打开应用时也会检查是否需要备份。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        Button { perform { try await controller.backup() } } label: {
            Label("立即备份", systemImage: "square.and.arrow.down")
        }
        .accessibilityIdentifier("folder.backup.now")
        Button { Task { await controller.refresh() } } label: {
            Label("刷新备份列表", systemImage: "arrow.clockwise")
        }
    }

    private func select(_ url: URL) async {
        guard !controller.isWorking, !selecting else { return }
        selecting = true
        defer { selecting = false }
        do {
            try await store.selectFolder(url)
            automatic = false
            await controller.refresh()
        } catch { controller.message = "无法使用此文件夹。\(error.localizedDescription)" }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do { try await work() } catch { controller.message = error.localizedDescription }
        }
    }

    private func confirmation(_ action: PendingAction) -> Alert {
        let cancel = Alert.Button.cancel(Text("取消"))
        switch action {
        case .forget:
            return Alert(title: Text("停止使用此文件夹？"), message: Text("关闭自动备份并移除本机授权记录。已有备份会保留。"), primaryButton: .destructive(Text("停止使用")) {
                automatic = false
                store.forgetFolder()
                Task { await controller.refresh() }
            }, secondaryButton: cancel)
        case .restore(let record):
            return Alert(title: Text("恢复此备份？"), message: Text("先校验备份，再合并数据。保留现有书籍和较新的阅读进度，阅读设置按备份恢复。"), primaryButton: .default(Text("恢复")) {
                perform { try await controller.restore(record) }
            }, secondaryButton: cancel)
        case .delete(let record):
            return Alert(title: Text("删除此备份？"), message: Text("此操作会删除所选文件夹中的快照，并影响使用同一目录的其他设备。"), primaryButton: .destructive(Text("删除")) {
                perform { try await controller.delete(record) }
            }, secondaryButton: cancel)
        }
    }
}
#endif
