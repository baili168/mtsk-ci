import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// A complete file is saved privately first. Exporting never hands the only copy to Files.
struct LocalBackupPage: View {
    @EnvironmentObject private var container: DependencyContainer
    @ObservedObject var controller: LocalBackupController
    @AppStorage("local.backup.includeBooks") private var includeBooks = true
    @State private var modal: Modal?
    @State private var queuedRestore: URL?
    @State private var deleting: LocalBackupRecord?
    @State private var exporting = false

    private enum Modal: Identifiable {
        case open, legacy, export(LocalBackupRecord), summary(LocalBackupRestoreSummary)
        var id: String {
            switch self {
            case .open: return "open"
            case .legacy: return "legacy"
            case .export(let record): return "export-" + record.id
            case .summary(let value): return value.id.uuidString
            }
        }
    }

    var body: some View {
        List {
            Section {
                Toggle("包含本地 EPUB、PDF、TXT 原件", isOn: $includeBooks)
                    .accessibilityIdentifier("local.backup.includeBooks")
                Button {
                    perform { _ = try await controller.create(includeBooks: includeBooks) }
                } label: {
                    Label("创建本地备份", systemImage: "externaldrive.badge.plus")
                }
                .accessibilityIdentifier("local.backup.create")
                Button { modal = .open } label: {
                    Label("从完整备份文件恢复", systemImage: "doc.badge.arrow.up")
                }
                .accessibilityIdentifier("local.backup.import")
            } header: {
                Text("备份与恢复")
            } footer: {
                Text("一份 .mtskfull 文件保存书源、在线书架、阅读位置、书签、笔记和阅读设置，可选包含本地书籍。未加入书架的阅读足迹请在高级备份中单独导出。不含正文缓存、语音模型、钥匙串密码和服务凭据。")
            }
            .disabled(controller.isWorking || exporting)

            Section {
                if controller.isWorking { ProgressView("正在处理备份，请稍候…") }
                if let message = controller.message {
                    Text(message).font(.footnote).accessibilityIdentifier("local.backup.message")
                }
                if controller.records.isEmpty && !controller.isWorking {
                    Text("暂无本地备份。创建完成后会出现在这里。")
                        .foregroundStyle(.secondary)
                }
                ForEach(controller.records) { record in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(record.date.formatted(date: .abbreviated, time: .standard))
                            .font(.headline)
                        Text(ByteCountFormatter.string(fromByteCount: record.sizeBytes, countStyle: .file))
                            .font(.footnote).foregroundStyle(.secondary)
                        HStack {
                            Button("导出到文件") { exporting = true; modal = .export(record) }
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
                Text("这些文件保存在应用内，卸载应用会一起删除。重要备份请用“导出到文件”保存到“我的 iPhone”、电脑或其他位置。取消导出不会删除本地副本。")
            }

            Section {
                Button("恢复旧版文件夹快照") { modal = .legacy }
                    .accessibilityIdentifier("local.backup.legacy")
                NavigationLink("分类备份与 WebDAV") {
                    CloudBackupPage(viewModel: backupViewModel(), localLibrary: container.localBookLibrary)
                }
            } header: {
                Text("高级")
            } footer: {
                Text("旧版 .mtskicloud 目录可单独选中并恢复；旧 JSON/.mtskbackup 和本地书库 ZIP 请在分类备份页面恢复。")
            }
            .disabled(controller.isWorking || exporting)
        }
        .appReadableListWidth()
        .inkScrollBackground()
        .navigationTitle("备份与恢复")
        .navigationBarTitleDisplayMode(.inline)
        .hidesNavigationBarCompat(false)
        .sheet(item: $modal, onDismiss: finishModal) { destination in
            switch destination {
            case .open, .legacy:
                LocalDocumentImportPicker(
                    allowedContentTypes: {
                        if case .legacy = destination { return [.folder] }
                        return [UTType(filenameExtension: LocalBackupArchive.fileExtension) ?? .data, .data]
                    }(), allowsMultipleSelection: false, asCopy: false,
                    onPick: { result in
                        switch result {
                        case .success(let urls): queuedRestore = urls.first
                        case .failure(let error): controller.message = error.localizedDescription
                        }
                        modal = nil
                    }, onCancel: { modal = nil }
                )
            case .export(let record):
                VStack(spacing: 0) {
                    HStack {
                        Text("保存备份副本").font(.headline)
                        Spacer()
                        Button("取消导出") { finishExport(saved: false) }
                            .accessibilityIdentifier("local.backup.cancelExport")
                    }
                    .padding()
                    Divider()
                    LocalBackupExportPicker(url: record.url) { finishExport(saved: $0) }
                }
            case .summary(let value):
                restorePreview(value)
            }
        }
        .alert(item: $deleting) { record in
            Alert(title: Text("删除本地备份？"), message: Text("仅删除应用内这份备份，不影响当前书籍和已导出的副本。"), primaryButton: .destructive(Text("删除")) {
                perform { try await controller.delete(record) }
            }, secondaryButton: .cancel(Text("取消")))
        }
        .task { if !controller.isWorking { perform { try await controller.refresh() } } }
    }

    private func restorePreview(_ value: LocalBackupRestoreSummary) -> some View {
        CompatibleNavigationRoot {
            List {
                Section("备份内容") {
                    LabeledContent("创建时间", value: value.createdAt.formatted(date: .abbreviated, time: .shortened))
                    LabeledContent("书源", value: "\(value.sourceCount)")
                    LabeledContent("在线书架", value: "\(value.shelfCount)")
                    LabeledContent("本地书籍原件", value: value.includesBooks ? "\(value.booksCount)" : "不包含")
                    LabeledContent("笔记与划线", value: "\(value.noteCount)")
                    LabeledContent("书签", value: "\(value.bookmarkCount)")
                    LabeledContent("设置项", value: "\(value.settingsCount)")
                }
                Section {
                    Text("保留较新的本机阅读进度，合并书源和笔记；同一本本地书保留已有文件。阅读设置按备份恢复。未包含原件的本地书笔记，需要本机已有对应书籍。恢复开始后请等待完成。")
                    if let message = controller.message { Text(message).font(.footnote) }
                    if controller.isWorking { ProgressView("正在恢复…") }
                    Button("确认恢复") {
                        perform {
                            try await controller.confirmRestore()
                            modal = nil
                        }
                    }
                    .accessibilityIdentifier("local.backup.confirm")
                    .disabled(controller.isWorking)
                }
            }
            .navigationTitle("确认恢复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { modal = nil }.disabled(controller.isWorking)
                        .accessibilityIdentifier("local.backup.cancelRestore")
                }
            }
        }
        .interactiveDismissDisabled(controller.isWorking)
    }

    private func finishExport(saved: Bool) {
        controller.message = saved ? "备份已导出，本地副本仍保留。" : "已取消导出，本地备份未删除。"
        modal = nil
    }

    private func finishModal() {
        exporting = false
        guard let url = queuedRestore else { controller.cancelRestore(); return }
        queuedRestore = nil
        prepare(url)
    }

    private func prepare(_ url: URL) {
        perform { modal = .summary(try await controller.prepareRestore(url: url)) }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        Task { @MainActor in
            do { try await operation() } catch { controller.message = error.localizedDescription }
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
    // UIDocumentPicker's system Cancel label varies by locale and can disappear during launch.
    // The coordinator still receives the dismissal callback in either case.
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
