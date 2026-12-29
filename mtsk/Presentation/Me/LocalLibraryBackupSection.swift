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
    let chooseArchive: () -> Void
    let report: (String) -> Void
    @State private var isWorking = false
    @State private var exportedArchive: ExportedFile?
    @State private var exportedArchiveDirectory: URL?
    @State private var paywallFeature: PremiumFeature?

    private struct ExportedFile: Identifiable {
        let url: URL
        let directory: URL
        var id: String { url.path }
    }

    static func temporaryExportDirectory(rootURL: URL = FileManager.default.temporaryDirectory,
                                          id: UUID = UUID()) -> URL {
        rootURL.appendingPathComponent("localbooks-export-\(id.uuidString)", isDirectory: true)
    }

    var body: some View {
        Section {
            Button {
                Task { await export() }
            } label: {
                Label("导出本地书库", systemImage: "books.vertical")
            }
            .disabled(isWorking || exportedArchive != nil || library.books.isEmpty)

            Button {
                chooseArchive()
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
        .task { if !library.hasLoadedOnce { await library.load() } }
        .premiumPaywallSheet(feature: $paywallFeature)
    }

    private func export() async {
        isWorking = true
        defer { isWorking = false }
        let directory = Self.temporaryExportDirectory()
        do {
            try await PremiumBackupAccess.requireExport(using: container.premiumGate)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = try await library.exportBackup(to: directory, premiumGate: container.premiumGate)
            exportedArchiveDirectory = directory
            exportedArchive = ExportedFile(url: url, directory: directory)
        } catch let error as PremiumRequiredError {
            try? FileManager.default.removeItem(at: directory)
            paywallFeature = error.feature
        } catch {
            try? FileManager.default.removeItem(at: directory)
            report("本地书库导出失败：\(error.localizedDescription)")
        }
    }

    private func removeExportedArchive() {
        guard let directory = exportedArchiveDirectory else { return }
        exportedArchiveDirectory = nil
        try? FileManager.default.removeItem(at: directory)
    }

    @MainActor static func restore(from picked: URL, into library: LocalBookLibrary, report: (String) -> Void) async {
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
