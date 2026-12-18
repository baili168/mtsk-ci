import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct ReaderReadingConfigDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    let data: Data
    let suggestedFilename: String

    init(data: Data, suggestedFilename: String = "mtsk-reading-config.json") {
        self.data = data
        self.suggestedFilename = suggestedFilename
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw ReaderError.storageFailure("阅读配置文件为空。")
        }
        self.data = data
        self.suggestedFilename = configuration.file.filename ?? "mtsk-reading-config.json"
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct ReaderReadingConfigTransferView: View {
    @ObservedObject var appearance: ReaderAppearanceLibrary
    @Environment(\.dismiss) private var dismiss

    @State private var exportDocument: ReaderReadingConfigDocument?
    @State private var exporting = false
    @State private var importing = false
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        CompatibleNavigationRoot {
            VStack(spacing: 0) {
                AppChromeBar(
                    title: "阅读配置",
                    leading: {
                        Color.clear
                            .frame(width: AppControlMetrics.minimumTouchTarget,
                                   height: AppControlMetrics.minimumTouchTarget)
                    },
                    trailing: {
                        Button("完成") { dismiss() }
                            .appChromeFont(size: 16, weight: .medium)
                            .foregroundStyle(XiangseStyle.accent)
                            .frame(minWidth: 44, minHeight: AppControlMetrics.minimumTouchTarget)
                            .accessibilityIdentifier("reader.readingConfig.done")
                    }
                )
                List {
                    Section {
                        Button(action: exportConfig) {
                            Label("导出阅读配置", systemImage: "square.and.arrow.up")
                        }
                        .disabled(busy)
                        .accessibilityIdentifier("reader.readingConfig.export")
                        Button { importing = true } label: {
                            Label("导入阅读配置", systemImage: "square.and.arrow.down")
                        }
                        .disabled(busy)
                        .accessibilityIdentifier("reader.readingConfig.import")
                    } header: {
                        Text("JSON 配置文件")
                    } footer: {
                        Text("导出全局排版与主题、所有单书阅读方案、选字工具栏和自定义阅读主题。不包含字体文件、书源、书架和本地书原件。")
                    }
                    if busy {
                        Section {
                            ProgressView("正在处理…")
                        }
                    }
                }
                .listStyle(.plain)
                .tint(XiangseStyle.accent)
            }
            .background(Color(.systemBackground).ignoresSafeArea())
            .hidesNavigationBarCompat(isNavigationRoot: true)
        }
        .fileExporter(
            isPresented: $exporting,
            document: exportDocument,
            contentType: .json,
            defaultFilename: exportDocument?.suggestedFilename ?? "mtsk-reading-config.json"
        ) { result in
            if case .failure(let error) = result {
                message = "导出失败：\(error.localizedDescription)"
            }
            exportDocument = nil
        }
        .sheet(isPresented: $importing) {
            LocalDocumentImportPicker(
                allowedContentTypes: [.json],
                allowsMultipleSelection: false,
                asCopy: true,
                onPick: { result in
                    importing = false
                    Task { @MainActor in await importConfig(result) }
                },
                onCancel: { importing = false }
            )
        }
        .alert("阅读配置", isPresented: Binding(
            get: { message != nil },
            set: { if !$0 { message = nil } }
        )) {
            Button("确定", role: .cancel) { message = nil }
        } message: {
            Text(message ?? "")
        }
    }

    @MainActor
    private func exportConfig() {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let result = try ReaderReadingConfigTransfer.exportData(appearance: appearance)
            exportDocument = ReaderReadingConfigDocument(data: result.data)
            exporting = true
            if !result.warnings.isEmpty {
                message = result.warnings.joined(separator: "\n")
            }
        } catch {
            message = "导出失败：\(error.localizedDescription)"
        }
    }

    @MainActor
    private func importConfig(_ result: Result<[URL], Error>) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            guard let url = try result.get().first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let summary = try await ReaderReadingConfigTransfer.importData(data, appearance: appearance)
            var lines = ["已导入全局设置、\(summary.bookProfileCount) 本书的阅读方案和选字工具栏。"]
            if summary.importedThemeCount > 0 || summary.reusedThemeCount > 0 {
                lines.append("主题：新增 \(summary.importedThemeCount) 个，复用 \(summary.reusedThemeCount) 个。")
            }
            lines.append(contentsOf: summary.warnings)
            message = lines.joined(separator: "\n")
        } catch {
            message = "导入失败：\(error.localizedDescription)"
        }
    }
}
