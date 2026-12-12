//
//  LocalLibraryBackupSection.swift
//  mtsk
//
//  云备份页里的「本地书库」：导出 / 导入本地 EPUB、PDF、TXT 原文件及阅读位置（`LocalBookArchive`）。
//  原文件可能很大，所以不走 `.fileExporter` 的内存文档，而是先写成临时文件，再用系统文件选择器拷出去。
//

import SwiftUI
import UniformTypeIdentifiers
import UIKit

struct LocalLibraryBackupSection: View {
    @EnvironmentObject private var container: DependencyContainer
    @ObservedObject var library: LocalBookLibrary
    let report: (String) -> Void
    @State private var isWorking = false
    @State private var exportedArchive: ExportedFile?
    @State private var isImporterPresented = false
    @State private var paywallFeature: PremiumFeature?

    private struct ExportedFile: Identifiable {
        let url: URL
        var id: String { url.path }
    }

    var body: some View {
        Section {
            Button {
                Task { await export() }
            } label: {
                Label("导出本地书库", systemImage: "books.vertical")
            }
            .disabled(isWorking || library.books.isEmpty)

            Button {
                isImporterPresented = true
            } label: {
                Label("从本地书库备份恢复", systemImage: "tray.and.arrow.down")
            }
            .disabled(isWorking)

            if isWorking {
                ProgressView("正在处理本地书…")
            }
        } header: {
            Text("本地书库")
        } footer: {
            Text("本地导入的 EPUB、PDF、TXT 原文件连同书名、封面、目录规则和阅读位置可单独导出 ZIP；整套备份也可按开关纳入这些内容，普通数据文件与 WebDAV 自动同步不含原件。已在书架上的同一本书恢复时保留本地。")
        }
        .sheet(item: $exportedArchive, onDismiss: removeExportedArchive) { file in
            ExportFilePicker(url: file.url) { saved in
                if saved { report("本地书库已导出。") }
                exportedArchive = nil
            }
        }
        .fileImporter(
            isPresented: $isImporterPresented,
            allowedContentTypes: [UTType(filenameExtension: "zip") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { await restore(from: url) }
            case .failure(let error):
                report("打开本地书库备份失败：\(error.localizedDescription)")
            }
        }
        .task { if !library.hasLoadedOnce { await library.load() } }
        .premiumPaywallSheet(feature: $paywallFeature)
    }

    private func export() async {
        isWorking = true
        defer { isWorking = false }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("localbooks-export", isDirectory: true)
        do {
            try await PremiumBackupAccess.requireExport(using: container.premiumGate)
            try? FileManager.default.removeItem(at: directory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = try await library.exportBackup(to: directory, premiumGate: container.premiumGate)
            exportedArchive = ExportedFile(url: url)
        } catch let error as PremiumRequiredError {
            paywallFeature = error.feature
        } catch {
            report("本地书库导出失败：\(error.localizedDescription)")
        }
    }

    private func removeExportedArchive() {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("localbooks-export", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
    }

    private func restore(from picked: URL) async {
        isWorking = true
        defer { isWorking = false }
        // 选出来的文件只在安全作用域内可读；先拷进临时目录，解压和逐本导入都在 App 自己的目录里做。
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("localbooks-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: copy) }
        do {
            // 备份可能接近 4 GB、文件提供方也可能很慢：拷贝放到后台，安全作用域保持到拷完。
            try await Task.detached(priority: .userInitiated) {
                let scoped = picked.startAccessingSecurityScopedResource()
                defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
                try FileManager.default.copyItem(at: picked, to: copy)
            }.value
        } catch {
            report("读取本地书库备份失败：\(error.localizedDescription)")
            return
        }
        do {
            let result = try await LocalBookArchive.restore(from: copy, into: library)
            var message = "本地书库已恢复 \(result.restored) 本"
            if result.skippedExisting > 0 { message += "，\(result.skippedExisting) 本已在书架上，保留本地" }
            if !result.failed.isEmpty { message += "；\(result.failed.count) 本失败：\(result.failed.prefix(3).joined(separator: "、"))" }
            report(message + "。")
        } catch {
            report("本地书库恢复失败：\(error.localizedDescription)")
        }
    }
}

/// `UIDocumentPickerViewController(forExporting:asCopy:)`：把临时文件拷到用户选的位置（含 iCloud Drive）。
private struct ExportFilePicker: UIViewControllerRepresentable {
    let url: URL
    let completion: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let completion: (Bool) -> Void
        init(completion: @escaping (Bool) -> Void) { self.completion = completion }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { completion(true) }
        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { completion(false) }
    }
}
