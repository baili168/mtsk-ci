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
        let inputAddress: String?
        let subscription: SourceSubscriptionImport?
        let aliases: [String: String] // Selection key -> original alias within this document.
    }

    private var documents: [Document] = []
    private(set) var warnings: [String] = []
    private(set) var preview = SourceImportPreview(items: [])
    private(set) var candidateSources: [String: Set<String>] = [:]
    private(set) var subscriptionFailure = "未识别到有效的书源文件，请检查更新地址。"

    /// Split on Character, not CharacterSet: CRLF is one newline. Keep empty lines for numbering.
    private static func links(in input: String, scanned: Set<String>, subscribeAll: Bool) async throws -> [Input] {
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
                               subscription: subscribeAll || scanned.contains(address) ? .subscribe(address) : nil))
        }
        return links
    }

    @MainActor
    static func prepare(_ input: String, using importer: ImportSourcesUseCase, scanned: Set<String> = [],
                        subscribeAll: Bool = false,
                        existingSubscriptionOwners: [String: String] = [:],
                        download: Download, progress: (String) -> Void) async throws -> Self {
        let inputs = try await links(in: input, scanned: scanned, subscribeAll: subscribeAll)
        return try await prepareLinks(inputs, using: importer, existingSubscriptionOwners: existingSubscriptionOwners,
                                      download: download, progress: progress)
    }

    @MainActor
    static func prepareUpdate(_ feed: SourceSubscription, using importer: ImportSourcesUseCase,
                              download: Download, progress: (String) -> Void) async throws -> Self {
        guard let address = SourceSubscription.address(for: feed.address), let url = URL(string: address) else {
            throw ReaderError.invalidSource("订阅地址无效，请更换更新地址。")
        }
        let input = Input(number: 1, label: "书源订阅", url: url, subscription: .refresh(feed))
        return try await prepareLinks([input], using: importer, download: download, progress: progress)
    }

    @MainActor
    private static func prepareLinks(_ inputs: [Input], using importer: ImportSourcesUseCase,
                                     existingSubscriptionOwners: [String: String] = [:],
                                     download: Download, progress: (String) -> Void) async throws -> Self {
        return try await prepare(inputs: inputs, using: importer, existingSubscriptionOwners: existingSubscriptionOwners,
                                 progress: progress) { url in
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
                                existingSubscriptionOwners: [String: String] = [:],
                                progress: (String) -> Void, load: ReadFile) async throws -> Self {
        var batch = Self()
        var items: [SourceImportPreview.Item] = []
        var skipped: [SourceImportPreview.Skipped] = []
        var claimedBy: [String: String] = [:]
        var candidateSources: [String: Set<String>] = [:]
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
                var preview: SourceImportPreview
                try Task.checkCancellation()
                if case .refresh(let feed) = input.subscription {
                    preview = try await importer.previewImport(decodedJSON: json, refreshing: feed)
                    // Full-feed refresh must include the feed's existing members
                    // and newly introduced rows, so additions are reviewable.
                    // Single-row bound refreshes stay scoped to that row.
                    let eligible = preview.items.filter {
                        feed.includes($0) || (!feed.isMemberScoped && $0.status == .new)
                    }
                    // Two remote rows resolving to one local alias have no deterministic winner.
                    let counts = Dictionary(grouping: eligible, by: \.alias)
                    let owned = eligible.filter { counts[$0.alias]?.count == 1 }
                    guard !owned.isEmpty else {
                        batch.subscriptionFailure = "没有唯一匹配的已订阅书源，原书源已保留。"
                        batch.warnings.append(batch.subscriptionFailure)
                        continue
                    }
                    if owned.count < feed.members.count {
                        batch.warnings.append("有 \(feed.members.count - owned.count) 个订阅书源缺失、无效或重复，已保留原配置。")
                    }
                    preview = SourceImportPreview(items: owned, skipped: preview.skipped)
                } else {
                    preview = try await importer.previewImport(decodedJSON: json)
                }
                if let address = input.subscription?.address {
                    for item in preview.items {
                        candidateSources[item.alias, default: []].insert(address)
                    }
                }
                if input.subscription != nil {
                    var accepted: [SourceImportPreview.Item] = []
                    for item in preview.items {
                        let owner = existingSubscriptionOwners[item.alias] ?? claimedBy[item.alias]
                        if let owner {
                            batch.warnings.append(
                                "\(input.label)：\(item.sourceName) 已由 \(owner) 订阅管理，已跳过。"
                            )
                        } else {
                            claimedBy[item.alias] = input.label
                            accepted.append(item)
                        }
                    }
                    preview = SourceImportPreview(items: accepted, skipped: preview.skipped)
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
                                       sourceUrl: item.sourceUrl, status: item.status, inputAlias: key, format: item.format,
                                       effectiveEnabled: item.effectiveEnabled, existingLocally: item.existingLocally))
                }
                batch.documents.append(Document(label: input.label, json: json,
                                                 inputAddress: url.isFileURL ? nil : url.absoluteString,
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
                if case ReaderError.networkFailure(let reason) = error {
                    // Only the transport's fixed messages, not an arbitrary nested error/URL.
                    if reason == "下载失败，请检查网络或链接。" || reason.hasPrefix("URL 请求失败（HTTP ") {
                        batch.subscriptionFailure = reason
                    }
                }
                batch.warnings.append("\(input.label)：导入失败：\(error.localizedDescription)")
            }
        }
        try Task.checkCancellation()
        batch.preview = SourceImportPreview(items: items, skipped: skipped)
        batch.candidateSources = candidateSources
        return batch
    }

    func scannedAddresses(for selected: Set<String>) -> Set<String> {
        Set(documents.compactMap { document in
            guard case .subscribe(let address) = document.subscription,
                  !selected.isDisjoint(with: document.aliases.keys) else { return nil }
            return address
        })
    }

    func importAddresses(for selected: Set<String>) -> Set<String> {
        Set(documents.compactMap { document in
            if case .refresh = document.subscription { return nil }
            return selected.isDisjoint(with: document.aliases.keys) ? nil : document.inputAddress
        })
    }

    var subscriptionHint: String? {
        guard preview.replacementRules == nil else { return nil }
        let retained = documents.filter { if case .subscribe = $0.subscription { return true }; return false }
        guard !retained.isEmpty else {
            return documents.contains { $0.inputAddress != nil && $0.subscription == nil } ? "仅导入一次，不保留更新地址。" : nil
        }
        return retained.count == documents.count ? "仅为确认导入的书源保留更新地址。" : "仅为来自扫码地址的已选书源保留更新地址。"
    }

    /// A selection is keyed by document + original input key, never the display name.
    /// Do not disclose the old or new signed URL in a dialog or debug description.
    func subscriptionConflicts(for selected: Set<String>, feeds: [SourceSubscription]) -> (blocked: String?, consent: String?) {
        var owners: [String: String] = [:]
        for feed in feeds { for alias in feed.members.keys { owners[alias] = feed.address } }
        var addresses: [String: String] = [:]
        for document in documents {
            guard let address = document.subscription?.address else { continue }
            for key in document.aliases.keys where selected.contains(key) { addresses[key] = address }
        }
        var changes = Set<String>(), removals = Set<String>()
        for item in preview.items where selected.contains(item.selectionAlias) && item.status != .new {
            guard let old = owners[item.alias] else { continue }
            if let address = addresses[item.selectionAlias] {
                if address != old { changes.insert(item.alias) }
            } else if item.status == .update {
                removals.insert(item.alias)
            }
        }
        let blocked = changes.isEmpty ? nil : "\(changes.count) 个书源已有其他更新来源。请取消勾选，或从书源左滑菜单修改更新地址。"
        let consent = removals.isEmpty ? nil : "\(removals.count) 个书源将被覆盖并解除原更新关联。确定继续导入吗？"
        return (blocked, consent)
    }

    /// Keep the reviewed document, but restrict both selection and commit to
    /// missing identities. The regular check/update paths never call this.
    func additions(for feed: SourceSubscription) throws -> Self {
        guard documents.count == 1, let input = documents.first,
              case .subscribe(let address) = input.subscription, address == feed.address,
              preview.replacementRules == nil else { throw ReaderError.invalidSource(subscriptionFailure) }
        let newItems = preview.items.filter { $0.status == .new && feed.members[$0.alias] == nil }
        let counts = Dictionary(grouping: newItems.filter { $0.format != .xiangse && !$0.sourceUrl.isEmpty },
                                by: { $0.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines) })
        let eligible = newItems.filter { item in
            item.format == .xiangse || item.sourceUrl.isEmpty || counts[item.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)]?.count == 1
        }
        let keys = Set(eligible.map(\.selectionAlias))
        var result = Self()
        result.preview = SourceImportPreview(items: eligible, skipped: preview.skipped)
        result.documents = [Document(label: input.label, json: input.json, inputAddress: address,
            subscription: .addMissing(feed), aliases: input.aliases.filter { keys.contains($0.key) })]
        if eligible.count != newItems.count { result.warnings.append("已跳过身份重复的书源。") }
        if !preview.skipped.isEmpty { result.warnings.append("有 \(preview.skipped.count) 个书源未通过校验。") }
        return result
    }

    /// Build an addition-only batch from a full refresh preview. The refresh
    /// document is retained for review, but new rows must commit through the
    /// addMissing path because `.refresh` rejects identities outside the feed.
    func additions(forRefresh feed: SourceSubscription) throws -> Self {
        guard documents.count == 1, let input = documents.first,
              preview.replacementRules == nil else { throw ReaderError.invalidSource(subscriptionFailure) }
        let newItems = preview.items.filter { $0.status == .new && feed.members[$0.alias] == nil }
        guard !newItems.isEmpty else { throw ReaderError.invalidSource("当前没有可新增的书源。") }
        let keys = Set(newItems.map(\.selectionAlias))
        var result = Self()
        result.preview = SourceImportPreview(items: newItems, skipped: preview.skipped)
        result.documents = [Document(label: input.label, json: input.json, inputAddress: input.inputAddress,
            subscription: .addMissing(feed), aliases: input.aliases.filter { keys.contains($0.key) })]
        return result
    }

    var additionsTarget: SourceSubscription? {
        guard documents.count == 1, case .addMissing(let feed) = documents[0].subscription else { return nil }
        return feed
    }

    /// A binding operation is deliberately stricter than refreshing an existing
    /// XBS subscription: the same native key from a new publisher is not proof of identity.
    func matchingBindings(for targets: [String: SourceSummary]) throws -> [String: String] {
        guard documents.count == 1, !targets.isEmpty, preview.replacementRules == nil else {
            throw ReaderError.invalidSource(subscriptionFailure)
        }
        var result: [String: String] = [:]
        for item in preview.items where item.status != .new {
            guard let local = targets[item.alias] else { continue }
            let remoteURL = item.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            guard result[item.alias] == nil, (local.format == .xiangse) == (item.format == .xiangse),
                  !remoteURL.isEmpty, local.sourceURL.trimmingCharacters(in: .whitespacesAndNewlines) == remoteURL else {
                throw ReaderError.invalidSource("存在重复或站点不匹配的书源，未更改更新地址。")
            }
            result[item.alias] = item.format == .xiangse ? item.selectionAlias : ""
        }
        guard result.count == targets.count else {
            throw ReaderError.invalidSource("新地址仅匹配 \(result.count)/\(targets.count) 个书源，未更改更新地址。")
        }
        return result
    }

    var checkedSubscription: SourceSubscription? {
        guard documents.count == 1, case .refresh(let snapshot) = documents[0].subscription else { return nil }
        return snapshot
    }

    func isUpdate(for feed: SourceSubscription) -> Bool {
        guard let snapshot = checkedSubscription else { return false }
        return snapshot.id == feed.id && snapshot.feedID == feed.feedID && snapshot.address == feed.address && snapshot.members == feed.members
    }

    struct UpdateSummary {
        var updated = 0
        /// Members present in the file but not yet installed by this subscription.
        var additions = 0
        var unchanged = 0
        var failed = 0
        var message: String {
            "订阅书源更新 \(updated) 个，新书源 \(additions) 个，未变化 \(unchanged) 个，失败 \(failed) 个"
        }
    }

    /// Only commit changed rows of this particular preview. The repository checks
    /// ownership and member versions again before touching any rule or chapter cache.
    @MainActor
    func applyUpdate(for feed: SourceSubscription, using importer: ImportSourcesUseCase) async throws -> UpdateSummary {
        guard isUpdate(for: feed) else { throw ReaderError.invalidSource("订阅范围已变更，请重新检查。") }
        let memberItems = preview.items.filter { feed.members[$0.alias] != nil }
        let changes = Set(memberItems.filter { $0.status == .update }.map(\.selectionAlias))
        var result = UpdateSummary()
        result.additions = preview.items.filter { $0.status == .new && feed.members[$0.alias] == nil }.count
        if !changes.isEmpty {
            let report = try await confirm(changes, using: importer)
            result.updated = report.updatedCount
            result.failed = report.failedCount
        }
        result.unchanged = max(0, memberItems.count - result.failed - result.updated)
        result.failed += max(0, feed.members.count - memberItems.count)
        return result
    }

    /// Serial downloads bound memory to one decoded feed. Only confirmed, still-owned rows reach commit.
    @MainActor
    static func updateAll(_ feeds: [SourceSubscription], using importer: ImportSourcesUseCase,
                          download: Download, progress: (String) -> Void) async -> UpdateSummary {
        var result = UpdateSummary()
        let active = feeds.filter(\.isEnabled)
        if !feeds.isEmpty && active.isEmpty { progress("全部订阅均已关闭，未发起更新。") }
        for (index, feed) in active.enumerated() {
            if Task.isCancelled { break }
            progress("正在更新订阅 \(index + 1)/\(active.count)")
            do {
                let batch = try await prepareUpdate(feed, using: importer, download: download, progress: { _ in })
                let next = try await batch.applyUpdate(for: feed, using: importer)
                result.failed += next.failed
                result.updated += next.updated
                result.unchanged += next.unchanged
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
