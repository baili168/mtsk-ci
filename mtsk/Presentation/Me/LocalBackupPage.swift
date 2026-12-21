import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// A complete file is saved privately first. Exporting never hands the only copy to Files.
struct LocalBackupPage: View {
    @EnvironmentObject private var container: DependencyContainer
    @ObservedObject var controller: LocalBackupController
    var incomingFile: URL? = nil
    var finishExternal: (() -> Void)? = nil
    @State private var received = false
    @State private var externalResult: String?
    @AppStorage("local.backup.includeBooks") private var includeBooks = true
    @State private var choosingBackup = false
    @State private var choosingLocalLibrary = false
    @State private var exportRecord: LocalBackupRecord?
    @State private var preparation: Task<Void, Never>?
    @State private var restoreFailure: String?
    @State private var deleting: LocalBackupRecord?
    private var exporting: Bool { exportRecord != nil }

    var body: some View {
        VStack(spacing: 0) {
            if let externalResult {
                VStack(spacing: 20) {
                    Text(externalResult).multilineTextAlignment(.center)
                    Button("关闭") { finishExternal?() }.buttonStyle(.borderedProminent)
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if preparation != nil {
                VStack(spacing: 20) {
                    ProgressView("正在读取并校验完整备份…")
                        .accessibilityIdentifier("local.backup.checking")
                    Text("大文件或云端文件可能需要一些时间。确认前不会写入数据。")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("取消校验") { preparation?.cancel() }
                        .accessibilityIdentifier("local.backup.cancelCheck")
                }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let value = controller.pendingRestore, incomingFile == nil || received {
                restorePreview(value)
            } else if incomingFile != nil {
                ProgressView("正在打开备份…")
            } else {
                backupList
            }
        }
        .appReadableListWidth()
        .inkScrollBackground()
        .navigationTitle(controller.pendingRestore == nil ? "备份与恢复" : "确认恢复")
        .navigationBarTitleDisplayMode(.inline)
        .hidesNavigationBarCompat(false)
        .navigationBarBackButtonHidden(controller.pendingRestore != nil || preparation != nil)
        .sheet(isPresented: $choosingBackup) {
            // Ask Files to deliver a local copy. Reopening a transient provider URL
            // after the picker closes can lose access to an older app's export.
            LocalDocumentImportPicker(allowedContentTypes: [.data], allowsMultipleSelection: false,
                asCopy: true, onPick: { result in
                    choosingBackup = false
                    pickedBackup(result)
                }, onCancel: { choosingBackup = false })
        }
        .sheet(isPresented: $choosingLocalLibrary) {
            LocalDocumentImportPicker(allowedContentTypes: [.zip], allowsMultipleSelection: false,
                asCopy: true, onPick: { result in
                    choosingLocalLibrary = false
                    guard case let .success(urls) = result, let url = urls.first else { return }
                    Task {
                        await LocalLibraryBackupSection.restore(
                            from: url, into: container.localBookLibrary,
                            report: { controller.message = $0 }
                        )
                    }
                }, onCancel: { choosingLocalLibrary = false })
        }
        .sheet(item: $exportRecord) { record in
            LocalBackupExportPicker(url: record.url) { finishExport(saved: $0) }
        }
        .alert(item: $deleting) { record in
            Alert(title: Text("删除本地备份？"), message: Text("仅删除应用内这份备份，不影响当前书籍和已导出的副本。"), primaryButton: .destructive(Text("删除")) {
                perform { try await controller.delete(record) }
            }, secondaryButton: .cancel(Text("取消")))
        }
        .task {
            if let incomingFile {
                guard !received else { return }
                guard !controller.isWorking, controller.pendingRestore == nil else {
                    externalResult = "请先结束当前备份操作，再打开此文件。"
                    return
                }
                received = true
                prepare(incomingFile)
                return
            }
            guard !controller.isWorking, controller.pendingRestore == nil, preparation == nil else { return }
            do { try await controller.refresh() } catch { controller.message = error.localizedDescription }
        }
    }

    private var backupList: some View {
        List {
            if let restoreFailure {
                Section {
                    Label("未能打开备份", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Text(restoreFailure).font(.footnote).accessibilityIdentifier("local.backup.failure")
                    Button("重新选择文件") { chooseBackup() }
                }
            }
            Section {
                Toggle("包含本地 EPUB、PDF、TXT 原件", isOn: $includeBooks)
                    .accessibilityIdentifier("local.backup.includeBooks")
                Button {
                    perform { _ = try await controller.create(includeBooks: includeBooks) }
                } label: {
                    Label("创建本地备份", systemImage: "externaldrive.badge.plus")
                }
                .accessibilityIdentifier("local.backup.create")
                Button { chooseBackup() } label: {
                    Label("从完整备份文件恢复", systemImage: "doc.badge.arrow.up")
                }
                .accessibilityIdentifier("local.backup.import")
            } header: {
                Text("备份与恢复")
            } footer: {
                Text("可以直接选择旧版导出的 .mtskfull 或全量 .mtskbackup，无需先创建本地备份。请先在“文件”中下载云端文件。校验通过后，确认才写入。")
            }
            .disabled(controller.isWorking || exporting)

            Section {
        if let status = controller.statusText, restoreFailure == nil {
            Group {
                if controller.isWorking {
                    ProgressView(status)
                } else {
                    Text(status).font(.footnote)
                }
            }
            .accessibilityIdentifier("local.backup.message")
        }
                if controller.records.isEmpty && !controller.isWorking {
                    Text("暂无本机创建的备份，不影响从文件恢复。")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("local.backup.empty")
                }
                ForEach(controller.records) { record in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(record.date.formatted(date: .abbreviated, time: .standard))
                            .font(.headline)
                        Text(ByteCountFormatter.string(fromByteCount: record.sizeBytes, countStyle: .file))
                            .font(.footnote).foregroundStyle(.secondary)
                        HStack {
                            Button("导出到文件") { exportRecord = record }
                                .accessibilityIdentifier("local.backup.export")
                            Spacer()
                            Button("恢复") { prepare(record.url) }
                                .accessibilityIdentifier("local.backup.restore")
                            Spacer()
                            Button("删除", role: .destructive) { deleting = record }
                                .accessibilityIdentifier("local.backup.delete")
                        }
                        .buttonStyle(.borderless)
                        .disabled(controller.isWorking || exporting)
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("本地备份")
            } footer: {
                Text("完整备份含书源及订阅地址、在线书架、进度、书签、笔记和阅读设置，可选包含本地书籍；订阅地址可能含私人链接，请勿公开分享。不含正文缓存、语音模型和密码。未入书架的足迹需单独导出。卸载会删除本机副本，请先导出到文件。")
            }

            LocalLibraryBackupSection(
                library: container.localBookLibrary,
                chooseArchive: { choosingLocalLibrary = true },
                report: { controller.message = $0 }
            )

            Section {
                NavigationLink("分类备份与 WebDAV") {
                    CloudBackupPage(viewModel: backupViewModel(), isAdvancedOnly: true)
                }
                NavigationLink("iCloud 同步") {
                    ICloudSyncSettingsPage()
                }
                .accessibilityIdentifier("local.backup.icloudSync")
            } header: {
                Text("高级")
            } footer: {
                Text("JSON、.mtskbackup 分类备份和本地书库 ZIP 请在这里恢复；iCloud 同步用于在登录同一账号的设备间同步阅读进度与笔记。")
            }
            .disabled(controller.isWorking || exporting)
        }
    }

    private func restorePreview(_ value: LocalBackupRestoreSummary) -> some View {
        List {
            Section("备份内容") {
                LabeledContent("创建时间", value: value.createdAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("书源", value: "\(value.sourceCount)")
                    .accessibilityIdentifier("local.backup.sourceCount")
                LabeledContent("在线书架", value: "\(value.shelfCount)")
                LabeledContent("本地书籍原件", value: value.includesBooks ? "\(value.booksCount)" : "不包含")
                LabeledContent("笔记与划线", value: "\(value.noteCount)")
                LabeledContent("书签", value: "\(value.bookmarkCount)")
                LabeledContent("设置项", value: "\(value.settingsCount)")
            }
            Section {
                Text("保留较新的本机阅读进度，合并书源和笔记；同一本本地书保留已有文件。阅读设置按备份恢复。未包含原件的本地书笔记，需要本机已有对应书籍。恢复开始后请等待完成。")
                if let message = controller.message { Text(message).font(.footnote) }
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 16) {
                if controller.isWorking {
                    ProgressView("正在恢复…").frame(maxWidth: .infinity)
                } else {
                    Button("取消") {
                        controller.cancelRestore()
                        controller.message = "已关闭恢复预览。"
                        finishExternal?()
                    }.buttonStyle(.bordered)
                        .accessibilityIdentifier("local.backup.cancelRestore")
                    Button("确认恢复") {
                        perform {
                            try await controller.confirmRestore()
                            if incomingFile != nil { externalResult = controller.message ?? "恢复完成。" }
                        }
                    }.buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("local.backup.confirm")
                }
            }.frame(maxWidth: .infinity).padding().background(.regularMaterial)
        }
    }

    private func finishExport(saved: Bool) {
        controller.message = saved ? "备份已导出，本地副本仍保留。" : "已取消导出，本地备份未删除。"
        exportRecord = nil
    }

    private func chooseBackup() {
        guard !controller.isWorking, preparation == nil else { return }
        restoreFailure = nil
        controller.message = nil
        choosingBackup = true
    }

    // The result, not a sheet's onDismiss, starts validation. No second modal
    // competes with Files' dismissal animation on iOS 16.
    private func pickedBackup(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { restoreFailure = "没有收到文件，请重新选择完整备份。"; return }
            prepare(url)
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled {
                restoreFailure = "无法读取所选文件：\(error.localizedDescription)"
            }
        }
    }

    private func prepare(_ url: URL) {
        guard preparation == nil else { return }
        restoreFailure = nil
        controller.message = nil
        container.logger.log("full restore: selected file", category: "backup")
        preparation = Task { @MainActor in
            defer { preparation = nil }
            do {
                _ = try await controller.prepareRestore(url: url)
                try Task.checkCancellation()
                container.logger.log("full restore: preview ready", category: "backup")
            } catch is CancellationError {
                controller.cancelRestore()
                controller.message = "已取消校验，未修改本机数据。"
                finishExternal?()
            } catch {
                restoreFailure = controller.message ?? error.localizedDescription
                if incomingFile != nil { externalResult = restoreFailure }
                container.logger.log("full restore: validation failed code=\((error as NSError).code)", category: "backup")
            }
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        restoreFailure = nil
        Task { @MainActor in
            controller.message = nil
            do { try await operation() } catch { if controller.message == nil { controller.message = error.localizedDescription } }
        }
    }

    private func backupViewModel() -> MeViewModel {
        MeViewModel(sourceRepository: container.sourceRepository, cacheRepository: container.cacheRepository,
            progressRepository: container.progressRepository, coverStore: container.coverStore,
            fetchSearchHistoryUseCase: container.fetchSearchHistoryUseCase, saveSearchHistoryUseCase: container.saveSearchHistoryUseCase,
            fetchBookDetailUseCase: container.fetchBookDetailUseCase, fetchChapterListUseCase: container.fetchChapterListUseCase,
            fetchChapterContentUseCase: container.fetchChapterContentUseCase, appLogger: container.logger,
            bookDataStore: container.backupBookDataStore, premiumGate: container.premiumGate)
    }
}

private struct LocalBackupExportPicker: UIViewControllerRepresentable {
    let url: URL
    let completion: (Bool) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion) }
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let completion: (Bool) -> Void
        init(_ completion: @escaping (Bool) -> Void) { self.completion = completion }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { completion(true) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { completion(false) }
    }
}
