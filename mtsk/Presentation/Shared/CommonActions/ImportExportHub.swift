//
//  ImportExportHub.swift
//  mtsk
//
//  统一导入导出功能 - 整合15+处分散的导入导出逻辑
//

import SwiftUI
import UniformTypeIdentifiers

/// 导入导出类型
enum ImportExportType {
    case bookSources           // 书源
    case readingTheme          // 阅读主题
    case contentFilters        // 内容过滤规则
    case txtChapterRules       // TXT章节规则
    case voicePacks            // 语音包
    case backup                // 备份文件
    
    var title: String {
        switch self {
        case .bookSources: return "书源"
        case .readingTheme: return "阅读主题"
        case .contentFilters: return "内容过滤"
        case .txtChapterRules: return "章节规则"
        case .voicePacks: return "语音包"
        case .backup: return "备份"
        }
    }
    
    var importFileTypes: [UTType] {
        switch self {
        case .bookSources:
            return [.json, UTType(filenameExtension: "xml")].compactMap { $0 }
        case .readingTheme:
            return [UTType(filenameExtension: "xms"), .json].compactMap { $0 }
        case .contentFilters, .txtChapterRules, .voicePacks:
            return [.json]
        case .backup:
            return [UTType(filenameExtension: "mtskbackup"), .zip].compactMap { $0 }
        }
    }
    
    var exportFormat: ExportFormat {
        switch self {
        case .bookSources:
            return .multipleFormats([.json, .xml])
        case .readingTheme:
            return .multipleFormats([.xms, .json])
        case .voicePacks:
            return .multipleFormats([.mtskVoice, .legadoHttpTTS])
        default:
            return .singleFormat(.json)
        }
    }
}

/// 导出格式
enum ExportFormat {
    case singleFormat(ExportFileType)
    case multipleFormats([ExportFileType])
    
    enum ExportFileType {
        case json
        case xml
        case xms        // 阅读主题
        case mtskVoice  // 红笺语音包
        case legadoHttpTTS  // 阅读HttpTTS
    }
}

/// 统一的导入按钮
struct ImportButton: View {
    let type: ImportExportType
    @Binding var isPresented: Bool
    let icon: String?
    
    init(
        type: ImportExportType,
        isPresented: Binding<Bool>,
        icon: String? = "square.and.arrow.down"
    ) {
        self.type = type
        self._isPresented = isPresented
        self.icon = icon
    }
    
    var body: some View {
        Button {
            AppHaptics.light()
            isPresented = true
        } label: {
            if let icon {
                Label("导入\(type.title)", systemImage: icon)
            } else {
                Text("导入\(type.title)")
            }
        }
    }
}

/// 统一的导出按钮
struct ExportButton: View {
    let type: ImportExportType
    let items: [Any]  // 待导出的项目
    @State private var showingFormatPicker = false
    @State private var exportTask: Task<Void, Never>?
    
    var body: some View {
        Button {
            AppHaptics.light()
            if case .multipleFormats(let formats) = type.exportFormat, formats.count > 1 {
                showingFormatPicker = true
            } else {
                startExport(format: type.exportFormat.defaultFormat)
            }
        } label: {
            Label("导出\(type.title)", systemImage: "square.and.arrow.up")
        }
        .disabled(items.isEmpty)
        .confirmationDialog(
            "选择导出格式",
            isPresented: $showingFormatPicker,
            titleVisibility: .visible
        ) {
            if case .multipleFormats(let formats) = type.exportFormat {
                ForEach(formats, id: \.self) { format in
                    Button(format.displayName) {
                        startExport(format: format)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
    }
    
    private func startExport(format: ExportFormat.ExportFileType) {
        exportTask?.cancel()
        exportTask = Task {
            await performExport(format: format)
        }
    }
    
    private func performExport(format: ExportFormat.ExportFileType) async {
        // TODO: 实际导出逻辑
        print("导出 \(type.title) 为 \(format.displayName)")
    }
}

extension ExportFormat {
    var defaultFormat: ExportFileType {
        switch self {
        case .singleFormat(let format):
            return format
        case .multipleFormats(let formats):
            return formats.first ?? .json
        }
    }
}

extension ExportFormat.ExportFileType: Hashable {
    var displayName: String {
        switch self {
        case .json: return "JSON（通用格式）"
        case .xml: return "XML"
        case .xms: return "XMS 主题文件"
        case .mtskVoice: return "红笺语音包"
        case .legadoHttpTTS: return "阅读 HttpTTS"
        }
    }
}

/// 导入文件选择器Modifier
struct ImportFilePicker: ViewModifier {
    let type: ImportExportType
    @Binding var isPresented: Bool
    let onImport: (Result<[URL], Error>) -> Void
    
    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: $isPresented,
                allowedContentTypes: type.importFileTypes,
                allowsMultipleSelection: type.allowsMultipleFiles
            ) { result in
                onImport(result)
            }
    }
}

extension ImportExportType {
    var allowsMultipleFiles: Bool {
        switch self {
        case .bookSources, .contentFilters, .voicePacks:
            return true
        case .readingTheme, .txtChapterRules, .backup:
            return false
        }
    }
}

extension View {
    /// 添加导入文件选择器
    func importPicker(
        type: ImportExportType,
        isPresented: Binding<Bool>,
        onImport: @escaping (Result<[URL], Error>) -> Void
    ) -> some View {
        modifier(ImportFilePicker(
            type: type,
            isPresented: isPresented,
            onImport: onImport
        ))
    }
}

/// 导入预览Sheet（批量导入时显示预览）
struct ImportPreviewSheet<Item: Identifiable>: View {
    let type: ImportExportType
    let items: [Item]
    let itemName: (Item) -> String
    @State private var selectedItems: Set<Item.ID>
    @Environment(\.dismiss) private var dismiss
    let onConfirm: ([Item.ID]) -> Void
    
    init(
        type: ImportExportType,
        items: [Item],
        itemName: @escaping (Item) -> String,
        onConfirm: @escaping ([Item.ID]) -> Void
    ) {
        self.type = type
        self.items = items
        self.itemName = itemName
        self.onConfirm = onConfirm
        _selectedItems = State(initialValue: Set(items.map { $0.id }))
    }
    
    var body: some View {
        NavigationView {
            List(items) { item in
                Button {
                    if selectedItems.contains(item.id) {
                        selectedItems.remove(item.id)
                    } else {
                        selectedItems.insert(item.id)
                    }
                } label: {
                    HStack {
                        Image(systemName: selectedItems.contains(item.id) ? "checkmark.circle.fill" : "circle")
                            .foregroundColor(selectedItems.contains(item.id) ? .accentColor : .secondary)
                        Text(itemName(item))
                        Spacer()
                    }
                }
                .buttonStyle(.plain)
            }
            .navigationTitle("确认导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入 (\(selectedItems.count))") {
                        onConfirm(Array(selectedItems))
                        dismiss()
                    }
                    .disabled(selectedItems.isEmpty)
                }
            }
            .toolbar {
                ToolbarItem(placement: .bottomBar) {
                    Button(selectedItems.count == items.count ? "取消全选" : "全选") {
                        if selectedItems.count == items.count {
                            selectedItems.removeAll()
                        } else {
                            selectedItems = Set(items.map { $0.id })
                        }
                    }
                }
            }
        }
    }
}
