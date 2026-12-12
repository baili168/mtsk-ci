import Foundation

/// Keep each decoded document intact. A selection key belongs to an input row, not its
/// provisional database alias: unrelated sources in different lists can have the same name.
struct SourceBatchImport {
    typealias Download = @MainActor (URL) async throws -> (Data, URLResponse)
    typealias ReadFile = @MainActor (URL) async throws -> Data

    private struct Input: Sendable {
        let number: Int
        let label: String
        let url: URL?
    }

    private struct Document {
        let label: String
        let json: Data
        let aliases: [String: String] // Selection key -> original alias within this document.
    }

    private var documents: [Document] = []
    private(set) var warnings: [String] = []
    private(set) var preview = SourceImportPreview(items: [])

    /// Split on Character, not CharacterSet: CRLF is one newline. Keep empty lines for numbering.
    private static func links(in input: String) async throws -> [Input] {
        var seen = Set<String>()
        var links: [Input] = []
        for (index, part) in input.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }).enumerated() {
            try Task.checkCancellation()
            let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let label = "第 \(index + 1) 行"
            guard !text.contains(where: { $0.isWhitespace }),
                  var components = URLComponents(string: text), let scheme = components.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", let host = components.host, !host.isEmpty,
                  !host.contains(where: { $0.isWhitespace }), let url = components.url else {
                links.append(Input(number: index + 1, label: label, url: nil))
                continue
            }
            components.scheme = scheme
            components.host = host.lowercased()
            components.fragment = nil
            guard seen.insert(components.string ?? text).inserted else { continue }
            links.append(Input(number: index + 1, label: label, url: url))
        }
        return links
    }

    @MainActor
    static func prepare(_ input: String, using importer: ImportSourcesUseCase,
                        download: Download, progress: (String) -> Void) async throws -> Self {
        let inputs = try await links(in: input)
        return try await prepare(inputs: inputs, using: importer, progress: progress) { url in
            let (data, response) = try await download(url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                let status = (response as? HTTPURLResponse).map { "HTTP \($0.statusCode)" } ?? "非 HTTP 响应"
                throw ReaderError.networkFailure("URL 请求失败（\(status)），请检查网络或链接。")
            }
            return data
        }
    }

    @MainActor
    static func prepare(files: [URL], using importer: ImportSourcesUseCase,
                        readFile: ReadFile, progress: (String) -> Void) async throws -> Self {
        let inputs = files.enumerated().map { index, file in
            Input(number: index + 1, label: "第 \(index + 1) 个文件（\(file.lastPathComponent)）", url: file)
        }
        return try await prepare(inputs: inputs, using: importer, progress: progress, load: readFile)
    }

    /// Process serially: decoding can run JS and each list can be several MB. One bad
    /// document never invalidates earlier previews. Nothing writes to the DB in this phase.
    @MainActor
    private static func prepare(inputs: [Input], using importer: ImportSourcesUseCase,
                                progress: (String) -> Void, load: ReadFile) async throws -> Self {
        var batch = Self()
        var items: [SourceImportPreview.Item] = []
        var skipped: [SourceImportPreview.Skipped] = []
        for (index, input) in inputs.enumerated() {
            try Task.checkCancellation()
            guard let url = input.url else {
                batch.warnings.append("\(input.label)：URL 格式不正确，需要 http 或 https 开头并包含主机名。")
                continue
            }
            progress("正在处理\(input.label)（\(index + 1)/\(inputs.count)）")
            do {
                let data = try await load(url)
                try Task.checkCancellation()
                // An empty extension lets the existing decoder also try XBS on download endpoints.
                let json = try await importer.decodeImportPayload(rawData: data, fileExtension: url.pathExtension.lowercased())
                try Task.checkCancellation()
                let preview = try await importer.previewImport(decodedJSON: json)
                try Task.checkCancellation()
                if preview.replacementRules != nil && inputs.count > 1 {
                    batch.warnings.append("\(input.label)：包含替换规则，请单独导入。")
                    continue
                }
                if !preview.skipped.isEmpty {
                    skipped.append(contentsOf: preview.skipped)
                    let summary = preview.skippedReasonSummary.map { "\($0.reason) \($0.count) 个" }.joined(separator: "，")
                    batch.warnings.append("\(input.label)：已跳过 \(preview.skipped.count) 个书源：\(summary)")
                }
                guard !preview.items.isEmpty || preview.replacementRules != nil else {
                    if preview.skipped.isEmpty { batch.warnings.append("\(input.label)：没有可导入的书源。") }
                    continue
                }
                let prefix = inputs.count == 1 ? "" : "\(input.number)|"
                var aliases: [String: String] = [:]
                for (offset, item) in preview.items.enumerated() {
                    if offset.isMultiple(of: 128) {
                        await Task.yield()
                        try Task.checkCancellation()
                    }
                    let key = prefix + item.selectionAlias
                    aliases[key] = item.selectionAlias
                    if inputs.count == 1 { continue }
                    items.append(.init(id: prefix + item.id, alias: item.alias, sourceName: item.sourceName,
                                       sourceUrl: item.sourceUrl, status: item.status, inputAlias: key, format: item.format))
                }
                batch.documents.append(Document(label: input.label, json: json, aliases: aliases))
                if inputs.count == 1 {
                    batch.preview = preview
                    return batch
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                batch.warnings.append("\(input.label)：导入失败：\(error.localizedDescription)")
            }
        }
        try Task.checkCancellation()
        batch.preview = SourceImportPreview(items: items, skipped: skipped)
        return batch
    }

    @MainActor
    func confirm(_ selected: Set<String>, using importer: ImportSourcesUseCase) async throws -> SourceImportReport {
        try Task.checkCancellation()
        var imported = 0, updated = 0, failed = 0
        var reports: [SourceValidationReport] = []
        var hasSelection = false
        for document in documents {
            let aliases = Set(document.aliases.compactMap { selected.contains($0.key) ? $0.value : nil })
            guard !aliases.isEmpty || preview.replacementRules != nil else { continue }
            hasSelection = true
            let result = try await importer.execute(decodedJSON: document.json, selectedInputAliases: aliases)
            if documents.count == 1 { return result }
            imported += result.importedCount
            updated += result.updatedCount
            failed += result.failedCount
            reports += result.reports.map { report in
                SourceValidationReport(sourceAlias: "\(document.label)：\(report.sourceAlias)", passed: report.passed,
                                       errors: report.errors.map { "\(document.label)：\($0)" }, warnings: report.warnings)
            }
        }
        guard hasSelection else { throw ReaderError.invalidSource("请选择当前预览中的书源。") }
        return SourceImportReport(importedCount: imported, updatedCount: updated, failedCount: failed, reports: reports)
    }
}
