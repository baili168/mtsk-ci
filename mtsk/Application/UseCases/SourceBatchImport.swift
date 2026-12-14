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
        var subscription: SourceSubscriptionImport? = nil
    }

    private struct Document {
        let label: String
        let json: Data
        let subscription: SourceSubscriptionImport?
        let aliases: [String: String] // Selection key -> original alias within this document.
    }

    private var documents: [Document] = []
    private(set) var warnings: [String] = []
    private(set) var preview = SourceImportPreview(items: [])

    /// Split on Character, not CharacterSet: CRLF is one newline. Keep empty lines for numbering.
    private static func links(in input: String, scanned: Set<String>) async throws -> [Input] {
        var seen = Set<String>()
        var links: [Input] = []
        for (index, part) in input.split(omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }).enumerated() {
            try Task.checkCancellation()
            let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let label = "第 \(index + 1) 行"
            guard let address = SourceSubscription.address(for: text), let url = URL(string: address) else {
                links.append(Input(number: index + 1, label: label, url: nil))
                continue
            }
            guard seen.insert(address).inserted else { continue }
            links.append(Input(number: index + 1, label: label, url: url,
                               subscription: scanned.contains(address) ? .subscribe(address) : nil))
        }
        return links
    }

    @MainActor
    static func prepare(_ input: String, using importer: ImportSourcesUseCase, scanned: Set<String> = [],
                        download: Download, progress: (String) -> Void) async throws -> Self {
        let inputs = try await links(in: input, scanned: scanned)
        return try await prepareLinks(inputs, using: importer, download: download, progress: progress)
    }

    @MainActor
    static func prepareUpdate(_ feed: SourceSubscription, using importer: ImportSourcesUseCase,
                              download: Download, progress: (String) -> Void) async throws -> Self {
        guard let address = SourceSubscription.address(for: feed.address), let url = URL(string: address) else {
            throw ReaderError.invalidSource("订阅地址无效，请重新扫码。")
        }
        let input = Input(number: 1, label: "书源订阅", url: url, subscription: .refresh(feed))
        return try await prepareLinks([input], using: importer, download: download, progress: progress)
    }

    @MainActor
    private static func prepareLinks(_ inputs: [Input], using importer: ImportSourcesUseCase,
                                     download: Download, progress: (String) -> Void) async throws -> Self {
        return try await prepare(inputs: inputs, using: importer, progress: progress) { url in
            let (data, response): (Data, URLResponse)
            do { (data, response) = try await download(url) }
            catch is CancellationError { throw CancellationError() }
            catch { throw ReaderError.networkFailure("下载失败，请检查网络或链接。") }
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
                var preview = try await importer.previewImport(decodedJSON: json)
                try Task.checkCancellation()
                if case .refresh(let feed) = input.subscription {
                    let eligible = preview.items.filter(feed.includes)
                    // Two remote rows resolving to one local alias have no deterministic winner.
                    let counts = Dictionary(grouping: eligible, by: \.alias)
                    let owned = eligible.filter { counts[$0.alias]?.count == 1 }
                    guard !owned.isEmpty else {
                        batch.warnings.append("没有匹配的已订阅书源，原书源已保留。")
                        continue
                    }
                    if owned.count < feed.members.count {
                        batch.warnings.append("有 \(feed.members.count - owned.count) 个订阅书源缺失、无效或重复，已保留原配置。")
                    }
                    preview = SourceImportPreview(items: owned, skipped: preview.skipped)
                }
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
                batch.documents.append(Document(label: input.label, json: json,
                                                subscription: preview.replacementRules == nil ? input.subscription : nil,
                                                aliases: aliases))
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

    func scannedAddresses(for selected: Set<String>) -> Set<String> {
        Set(documents.compactMap { document in
            guard case .subscribe(let address) = document.subscription,
                  !selected.isDisjoint(with: document.aliases.keys) else { return nil }
            return address
        })
    }

    struct UpdateSummary {
        var updated = 0
        var unchanged = 0
        var failed = 0
        var message: String { "订阅书源更新 \(updated) 个，未变化 \(unchanged) 个，失败 \(failed) 个" }
    }

    /// Serial downloads bound memory to one decoded feed. Only confirmed, still-owned rows reach commit.
    @MainActor
    static func updateAll(_ feeds: [SourceSubscription], using importer: ImportSourcesUseCase,
                          download: Download, progress: (String) -> Void) async -> UpdateSummary {
        var result = UpdateSummary()
        for (index, feed) in feeds.enumerated() {
            if Task.isCancelled { break }
            progress("正在更新订阅 \(index + 1)/\(feeds.count)")
            do {
                let batch = try await prepareUpdate(feed, using: importer, download: download, progress: { _ in })
                let changes = Set(batch.preview.items.filter { $0.status == .update }.map(\.selectionAlias))
                var updated = 0, failed = 0
                if !changes.isEmpty {
                    let report = try await batch.confirm(changes, using: importer)
                    updated = report.updatedCount
                    failed = report.failedCount
                }
                result.failed += feed.members.count - batch.preview.items.count + failed
                result.updated += updated
                result.unchanged += batch.preview.items.count - failed - updated
            } catch {
                result.failed += feed.members.count
            }
        }
        return result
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
            let result = try await importer.execute(decodedJSON: document.json, selectedInputAliases: aliases,
                                                    subscription: document.subscription)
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
