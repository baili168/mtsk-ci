import SwiftUI
import UniformTypeIdentifiers
import Foundation

/// Rebuilds from the retained original; a preview never modifies the library.
struct LocalTXTChapterEditor: View {
    let book: LocalBook
    @ObservedObject var library: LocalBookLibrary
    var onApplied: () -> Void = {}
    @EnvironmentObject private var container: DependencyContainer
    @Environment(\.dismiss) private var dismiss
    @State private var pattern: String
    @State private var replacement: String
    @State private var preview: [LocalBook.Chapter] = []
    @State private var previewedPattern: String?
    @State private var previewedReplacement: String?
    @State private var busy = false
    @State private var error: String?
    @State private var isImporting = false
    @State private var importedRules: LocalTXTChapterRuleImport?

    init(book: LocalBook, library: LocalBookLibrary, onApplied: @escaping () -> Void = {}) {
        self.book = book; self.library = library; self.onApplied = onApplied
        _pattern = State(initialValue: book.txtChapterPattern ?? LocalBookLibraryWorker.defaultTXTChapterPattern)
        _replacement = State(initialValue: book.txtChapterTitleReplacement ?? "")
    }

    var body: some View {
        CompatibleNavigationRoot {
            Form {
                Section("章节标题规则") {
                    Button("中文章节 / Chapter") {
                        selectRule(pattern: LocalBookLibraryWorker.defaultTXTChapterPattern)
                    }
                    Button("数字序号，如 1. 标题") {
                        selectRule(pattern: "^[\\t 　]*[0-9０-９一二三四五六七八九十百千万零〇两]+[.、． \\t].{0,50}$")
                    }
                    .accessibilityIdentifier("local.catalog.preset.numbered")
                    Button("带括号序号，如 【第一章】") {
                        selectRule(pattern: "^[\\t 　]*[【\\[]第.{1,16}[章节回卷部][】\\]].{0,50}$")
                    }
                    Button("从文件导入目录规则") { isImporting = true }
                        .accessibilityIdentifier("local.catalog.import")
                    Text("选择常用规则或导入规则文件，预览匹配结果后再应用。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("预览匹配结果") { Task { await loadPreview() } }
                        .accessibilityIdentifier("local.catalog.preview")
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                if previewedPattern == pattern, previewedReplacement == replacement {
                    Section("识别到 \(preview.count) 章（预览前 50 章）") {
                        ForEach(preview.prefix(50)) { chapter in Text(chapter.title) }
                    }
                }
                Section {
                    Button("应用新目录") { Task { await apply() } }
                        .accessibilityIdentifier("local.catalog.apply")
                        .disabled(previewedPattern != pattern || previewedReplacement != replacement || preview.isEmpty)
                    Text("保留原 TXT 文件并尽量按原文保留阅读位置。完成后重新打开本书；本书的旧听书章节进度将重置。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(busy)
            .overlay { if busy { ProgressView("正在处理…").padding().background(.regularMaterial).cornerRadius(12) } }
            .navigationTitle("重新识别目录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) } }
            .onChangeCompat(of: pattern) { _ in previewedPattern = nil; error = nil }
            .onChangeCompat(of: replacement) { _ in previewedPattern = nil; error = nil }
            .task { await loadPreview() }
            .interactiveDismissDisabled(busy)
        }
        .sheet(isPresented: $isImporting) {
            LocalDocumentImportPicker(
                allowedContentTypes: [.json, .plainText],
                allowsMultipleSelection: false,
                asCopy: true,
                onPick: { result in
                    isImporting = false
                    switch result {
                    case .success(let urls):
                        guard let url = urls.first else { return }
                        importRuleFile(url)
                    case .failure(let error):
                        self.error = error.localizedDescription
                    }
                },
                onCancel: { isImporting = false }
            )
        }
        .sheet(item: $importedRules) { rules in
            CompatibleNavigationRoot {
                List {
                    if rules.skippedCount > 0 {
                        Text("已跳过 \(rules.skippedCount) 条停用或无效规则。").foregroundStyle(.secondary)
                    }
                    ForEach(rules.rules) { rule in
                        Button {
                            selectRule(pattern: rule.pattern, replacement: rule.replacement)
                            importedRules = nil
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(rule.name)
                                Text(rule.pattern).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                    }
                }
                .navigationTitle("选择导入的目录规则")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { importedRules = nil }
                    }
                }
            }
        }
    }

    private func selectRule(pattern: String, replacement: String = "") {
        self.pattern = pattern
        self.replacement = replacement
    }

    private func importRuleFile(_ url: URL) {
        do {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size <= ReaderFilterURLImporter.maxPayloadBytes else {
                throw LocalBookImportError.invalid("规则文件过大或无法读取。")
            }
            importedRules = try LocalTXTChapterRuleImport.decode(Data(contentsOf: url))
        } catch { self.error = error.localizedDescription }
    }

    private func loadPreview() async {
        guard !busy else { return }
        busy = true; error = nil
        defer { busy = false }
        let requested = pattern
        let titleReplacement = replacement
        do {
            let result = try await library.previewTXTChapters(id: book.id, pattern: requested, replacement: titleReplacement)
            guard pattern == requested, replacement == titleReplacement else { return }
            preview = result; previewedPattern = requested
            previewedReplacement = titleReplacement
        } catch { self.error = error.localizedDescription; previewedPattern = nil }
    }

    private func apply() async {
        guard !busy, previewedPattern == pattern, previewedReplacement == replacement else { return }
        busy = true; error = nil
        defer { busy = false }
        let session = ReadAloudSessionStore.shared
        let id = LocalBookReadAloudSource.bookID(for: book)
        let wasPlaying = session.readAloudBookID == id && session.isPlaying
        if wasPlaying { session.pause() }
        do {
            try await library.rebuildTXTChapters(id: book.id, pattern: pattern, replacement: replacement)
        } catch {
            self.error = error.localizedDescription
            if wasPlaying, session.readAloudBookID == id { session.resume() }
            return
        }
        await session.abandonResume(for: id)
        do {
            try await container.readAloudProgressRepository.retire(bookID: id)
            try await container.readAloudProgressRepository.remove(bookID: id)
        } catch { library.errorMessage = "目录已更新，旧听书进度清理失败：\(error.localizedDescription)" }
        onApplied()
        dismiss()
    }
}

/// Global TXT import defaults. Import a Legado rule file once, choose one rule,
/// and every newly imported TXT uses it automatically.
struct LocalBookSettingsView: View {
    @ObservedObject var library: LocalBookLibrary
    var initialRuleURL: URL? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var rules: [LocalTXTChapterRuleImport.Rule] = []
    @State private var defaultRule = LocalTXTChapterDefaults.current
    @State private var showingImporter = false
    @State private var ruleURL = ""
    @State private var busy = false
    @State private var message: String?
    @State private var showApplyAll = false
    @State private var didLoadInitialRule = false

    var body: some View {
        Form {
            Section {
                if let defaultRule {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(defaultRule.name)
                        Text(defaultRule.pattern)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                } else {
                    Text("未设置，使用内置章节规则")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("默认目录规则")
            } footer: {
                Text("新导入的 TXT 会自动使用这套规则；单本书仍可在「重新识别目录」里临时覆盖。")
            }

            Section {
                Button {
                    showingImporter = true
                } label: {
                    Label("从本地文件导入规则", systemImage: "doc.badge.plus")
                }
                TextField("https://example.com/目录规则.json", text: $ruleURL)
                    .textInputAutocapitalization(.never)
                    .disableAutocorrection(true)
                    .keyboardType(.URL)
                Button {
                    importFromURL()
                } label: {
                    Label(busy ? "正在导入…" : "从链接导入规则", systemImage: "link")
                }
                .disabled(busy || ruleURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let message {
                    Text(message).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("导入目录规则")
            } footer: {
                Text("支持 Legado 目录规则 JSON；文件内可包含多条规则，启用且正则有效的规则会列出。")
            }

            if !rules.isEmpty {
                Section("选择默认规则") {
                    ForEach(rules) { rule in
                        Button {
                            setDefault(rule)
                        } label: {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rule.name)
                                    Text(rule.pattern)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Spacer()
                                if defaultRule?.pattern == rule.pattern {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                }
            }

            Section {
                Button(role: .destructive) {
                    showApplyAll = true
                } label: {
                    Label("按默认规则重新识别所有 TXT", systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(defaultRule == nil || busy || library.books.filter { $0.format == .txt }.isEmpty)
            } footer: {
                Text("会重建所有 TXT 的目录，尽量按原文保留阅读位置；旧听书章节进度会重置。")
            }
        }
        .disabled(busy)
        .navigationTitle("本地书设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("完成") { dismiss() }
            }
        }
        .sheet(isPresented: $showingImporter) {
            LocalDocumentImportPicker(
                allowedContentTypes: [.json, .plainText],
                allowsMultipleSelection: false,
                asCopy: true,
                onPick: { result in
                    showingImporter = false
                    switch result {
                    case .success(let urls):
                        guard let url = urls.first else { return }
                        do {
                            let data = try Data(contentsOf: url)
                            try loadRules(data)
                        } catch {
                            message = error.localizedDescription
                        }
                    case .failure(let error):
                        message = error.localizedDescription
                    }
                },
                onCancel: { showingImporter = false }
            )
        }
        .alert("重新识别所有 TXT？", isPresented: $showApplyAll) {
            Button("取消", role: .cancel) {}
            Button("开始", role: .destructive) { applyAll() }
        } message: {
            Text("会重建所有 TXT 的目录，并重置这些书的听书章节进度。阅读位置会尽量保留。")
        }
        .task {
            if rules.isEmpty, let saved = LocalTXTChapterDefaults.importedRulesData,
               let imported = try? LocalTXTChapterRuleImport.decode(saved) {
                rules = imported.rules
            }
            guard !didLoadInitialRule, let initialRuleURL else { return }
            didLoadInitialRule = true
            do { try loadRules(Data(contentsOf: initialRuleURL)) }
            catch { message = "读取规则失败：\(error.localizedDescription)" }
        }
    }

    private func importFromURL() {
        guard let url = URL(string: ruleURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            message = "链接格式不正确"
            return
        }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                try loadRules(data)
            } catch {
                message = "导入失败：\(error.localizedDescription)"
            }
        }
    }

    private func loadRules(_ data: Data) throws {
        guard data.count <= ReaderFilterURLImporter.maxPayloadBytes else {
            throw LocalBookImportError.invalid("规则文件过大。")
        }
        let imported = try LocalTXTChapterRuleImport.decode(data)
        LocalTXTChapterDefaults.saveImportedRules(data)
        rules = imported.rules
        message = imported.skippedCount > 0
            ? "已读取 \(imported.rules.count) 条规则，跳过 \(imported.skippedCount) 条停用或无效规则。"
            : "已读取 \(imported.rules.count) 条规则。"
    }

    private func setDefault(_ rule: LocalTXTChapterRuleImport.Rule) {
        let value = LocalTXTChapterDefaultRule(name: rule.name, pattern: rule.pattern, replacement: rule.replacement)
        LocalTXTChapterDefaults.save(value)
        defaultRule = value
        message = "已设为默认规则：\(rule.name)"
    }

    private func applyAll() {
        guard let defaultRule else { return }
        busy = true
        message = nil
        Task {
            defer { busy = false }
            do {
                let count = try await library.rebuildAllTXTChapters(
                    pattern: defaultRule.pattern,
                    replacement: defaultRule.replacement
                )
                message = "已重新识别 \(count) 本 TXT。"
            } catch {
                message = "重新识别失败：\(error.localizedDescription)"
            }
        }
    }
}
