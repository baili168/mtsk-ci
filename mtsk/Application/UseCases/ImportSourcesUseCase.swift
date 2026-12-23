//
//  ImportSourcesUseCase.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

/// Preview must compare the same effective rule that the subscription transaction writes.
enum SourceSubscriptionRules {
    static func preservingLocalOptions(of existing: StoredSource, source: BookSource,
                                       rawJSON: String) throws -> (source: BookSource, rawJSON: String) {
        var incoming = source
        var raw = rawJSON
        if (existing.source.sourceGroup ?? "") != (source.sourceGroup ?? "") {
            guard var object = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any] else {
                throw ReaderError.invalidJSON
            }
            let key = LegadoSourceAdapter.isLegadoSourceObject(object) ? "bookSourceGroup" : "sourceGroup"
            object[key] = existing.source.sourceGroup ?? ""
            incoming = try LegadoSourceAdapter.decodeBookSource(from: object)
            let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
            raw = String(decoding: data, as: UTF8.self)
        }
        return (incoming.withEnabled(existing.source.enable != 0), raw)
    }
}

struct ImportSourcesUseCase {
    private let validator: SourceValidator
    private let normalizer: SourceNormalizer
    private let repository: SourceRepositoryProtocol
    private let logger: AppLogger
    private let xbsDecoder: XBSDecoder
    /// 单文件 JS 书源（mainJs）的配置提取器。为 nil 时不识别 JS 文本，行为与此前一致。
    private let jsSourceExtractor: JSSourceConfigExtractor?
    /// 导入的 Legado 替换规则写进「内容过滤」：持久保存、可在设置里查看启停删除。为 nil 时用共享实例。
    private let contentFilterStore: ReaderContentFilterStore?

    init(
        validator: SourceValidator,
        normalizer: SourceNormalizer,
        repository: SourceRepositoryProtocol,
        logger: AppLogger,
        xbsDecoder: XBSDecoder,
        jsSourceExtractor: JSSourceConfigExtractor? = nil,
        contentFilterStore: ReaderContentFilterStore? = nil
    ) {
        self.validator = validator
        self.normalizer = normalizer
        self.repository = repository
        self.logger = logger
        self.xbsDecoder = xbsDecoder
        self.jsSourceExtractor = jsSourceExtractor
        self.contentFilterStore = contentFilterStore
    }

    @MainActor
    func execute(rawJSON: String) async throws -> SourceImportReport {
        try Task.checkCancellation()
        let data = await Task.detached(priority: Task.currentPriority) { Data(rawJSON.utf8) }.value
        return try await execute(rawData: data, fileExtension: "json")
    }

    @MainActor
    func execute(
        rawData: Data,
        fileExtension: String?,
        selectedAliases: Set<String>? = nil,
        selectedInputAliases: Set<String>? = nil
    ) async throws -> SourceImportReport {
        let jsonData = try await decodeImportPayload(rawData: rawData, fileExtension: fileExtension?.lowercased())
        try Task.checkCancellation()
        return try await execute(decodedJSON: jsonData, selectedAliases: selectedAliases, selectedInputAliases: selectedInputAliases)
    }

    /// Batch confirmation uses the exact JSON that was previewed, without running a JS extractor again.
    @MainActor
    func execute(decodedJSON jsonData: Data, selectedAliases: Set<String>? = nil,
                 selectedInputAliases: Set<String>?, subscription: SourceSubscriptionImport? = nil) async throws -> SourceImportReport {
        // Confirmation is a commit boundary. SQLite upsert checks the current task's cancellation
        // flag. Keep this whole document in an independent task so a disappearing sheet cannot
        // leave a partially imported list. Live identities are rechecked before each upsert.
        let worker = SourceImportWorker(validator: validator, normalizer: normalizer, repository: repository)
        let result = try await Task.detached(priority: Task.currentPriority) {
            try await worker.commit(jsonData, selectedAliases: selectedAliases, selectedInputAliases: selectedInputAliases,
                                    subscription: subscription)
        }.value
        switch result {
        case .rules(let rules): return importReplacementRules(rules)
        case .sources(let report):
            logger.log("source import added=\(report.importedCount) updated=\(report.updatedCount) failed=\(report.failedCount)", category: "source")
            for failed in report.reports where !failed.passed {
                logger.log("source import failed alias=\(failed.sourceAlias) errors=\(failed.errors.joined(separator: " | "))", category: "source", level: .warning)
            }
            return report
        }
    }

    @MainActor
    func previewImport(rawData: Data, fileExtension: String?) async throws -> SourceImportPreview {
        let jsonData = try await decodeImportPayload(rawData: rawData, fileExtension: fileExtension?.lowercased())
        return try await previewImport(decodedJSON: jsonData)
    }

    @MainActor
    func previewImport(decodedJSON jsonData: Data, refreshing: SourceSubscription? = nil) async throws -> SourceImportPreview {
        try Task.checkCancellation()
        let worker = SourceImportWorker(validator: validator, normalizer: normalizer, repository: repository)
        let work = Task.detached(priority: Task.currentPriority) { try await worker.preview(jsonData, refreshing: refreshing) }
        let preview = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
        if !preview.skipped.isEmpty {
            logger.log("preview import skipped=\(preview.skipped.count)", category: "source")
        }
        return preview
    }

    private enum Payload: Sendable {
        case json(Data)
        case script(String)
    }

    @MainActor
    func decodeImportPayload(rawData: Data, fileExtension: String?) async throws -> Data {
        try Task.checkCancellation()
        // Keep JSRuntime and the filter store out of detached tasks. Only pass the value decoder,
        // bytes and extension. Arbitrary JSON objects never cross executors.
        let decoder = xbsDecoder
        let acceptsJS = jsSourceExtractor != nil
        let work = Task.detached(priority: Task.currentPriority) {
            try Self.classify(rawData, fileExtension: fileExtension?.lowercased(), decoder: decoder, acceptsJS: acceptsJS)
        }
        let payload = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
        switch payload {
        case .json(let data): return data
        case .script(let script):
            guard let jsSourceExtractor else { throw ReaderError.invalidJSON }
            let extraction = try await jsSourceExtractor.extract(script: script)
            try Task.checkCancellation()
            guard let data = JSONSafeValue.data(from: extraction.sourceObject, options: [.sortedKeys]) else {
                throw ReaderError.invalidSource("JS书源对象不是合法 JSON 结构")
            }
            logger.log("js source extracted from script", category: "source")
            return data
        }
    }

    private static func classify(_ rawData: Data, fileExtension: String?, decoder: XBSDecoder, acceptsJS: Bool) throws -> Payload {
        try Task.checkCancellation()
        func xbs() throws -> Data {
            let data = try decoder.decode(rawData)
            try Task.checkCancellation()
            guard (try? JSONSerialization.jsonObject(with: data)) != nil else { throw ReaderError.invalidXBS }
            return data
        }
        if fileExtension == "xbs" { return .json(try xbs()) }
        // JSONSerialization already validates the input; avoid a second full isValidJSONObject traversal.
        if (try? JSONSerialization.jsonObject(with: rawData)) != nil { return .json(rawData) }
        try Task.checkCancellation()
        if let gbJSON = gb18030JSONData(from: rawData) { return .json(gbJSON) }
        try Task.checkCancellation()
        let mayBeXBS = fileExtension != nil && fileExtension != "json"
        if acceptsJS, let script = JSSourceConfigExtractor.scriptCandidate(from: rawData) {
            if mayBeXBS, let data = try? xbs() { return .json(data) }
            try Task.checkCancellation()
            // Validate the original payload length, before trimming.
            try JSSourceConfigExtractor.validatePayloadSize(rawData.count)
            return .script(script)
        }
        if mayBeXBS { return .json(try xbs()) }
        throw ReaderError.invalidJSON
    }

    /// UTF-8 无效时才按 GB18030 解码；解码结果必须是合法 JSON，才转成 UTF-8 交给后续流程。
    static func gb18030JSONData(from rawData: Data) -> Data? {
        guard String(data: rawData, encoding: .utf8) == nil else { return nil }
        let gb18030 = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
        guard let text = String(data: rawData, encoding: gb18030),
              let utf8 = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: utf8),
              JSONSerialization.isValidJSONObject(object) else { return nil }
        return utf8
    }

    @MainActor
    private func importReplacementRules(_ preview: ReaderFilterRuleCodec.ImportPreview) -> SourceImportReport {
        let result = (contentFilterStore ?? .shared).importRules(preview.rules)
        let failed = preview.skippedCount + result.overLimitCount
        logger.log("imported replace rules count=\(result.addedCount) duplicate=\(result.duplicateCount) skipped=\(failed)", category: "source")
        return SourceImportReport(
            importedCount: result.addedCount,
            updatedCount: 0,
            failedCount: failed,
            reports: [
                SourceValidationReport(
                    sourceAlias: "replaceRule.json",
                    passed: result.addedCount > 0 || failed == 0,
                    errors: [],
                    warnings: preview.skipMessages + result.messages
                )
            ]
        )
    }

}

/// Per-document value worker. There is deliberately no UI, JS runtime or shared mutable cache here.
private struct SourceImportWorker: Sendable {
    let validator: SourceValidator
    let normalizer: SourceNormalizer
    let repository: SourceRepositoryProtocol

    enum Commit: Sendable {
        case rules(ReaderFilterRuleCodec.ImportPreview)
        case sources(SourceImportReport)
    }

    func commit(_ jsonData: Data, selectedAliases: Set<String>?, selectedInputAliases: Set<String>?,
                subscription: SourceSubscriptionImport?) async throws -> Commit {
        guard subscription == nil || repository is SourceImportCommitting else {
            throw ReaderError.storageFailure("当前书源库不支持订阅。")
        }
        let jsonObject = try JSONSerialization.jsonObject(with: jsonData)
        if let rules = ReaderFilterRuleCodec.previewImport(jsonObject: jsonObject) {
            return .rules(rules)
        }
        let object = try normalizeTopLevelObject(jsonObject)

        var imported = 0
        var updated = 0
        var failed = 0
        var reports: [SourceValidationReport] = []
        for (alias, sourceObject) in object {
            // Preview destinations can collide and change as preceding rows are saved.
            // Selection must follow the input row, not its provisional stored alias.
            if let selectedInputAliases, !selectedInputAliases.contains(alias) { continue }
            do {
                guard let sourceDictionary = sourceObject as? [String: Any] else {
                    throw ReaderError.invalidSource("顶层书源对象不是字典")
                }
                guard JSONSerialization.isValidJSONObject(sourceDictionary) else {
                    throw ReaderError.invalidSource("顶层书源对象不是合法 JSON 结构")
                }
                let importSafe = normalizeImportSourceObject(sourceDictionary)
                if !importSafe.errors.isEmpty {
                    reports.append(
                        SourceValidationReport(
                            sourceAlias: alias,
                            passed: false,
                            errors: importSafe.errors,
                            warnings: importSafe.warnings
                        )
                    )
                    failed += 1
                    continue
                }

                // 香色源补上官方缺省后再解码、存库：仓库每次读取都会按 raw_json 重新解码，
                // 存缺字段的原样字典会在读取时被静默丢弃。已能导入的书源补前补后完全一样。
                let importObject = XBSImportCompatibility.decodableCopy(of: importSafe.sourceObject)
                let source = try LegadoSourceAdapter.decodeBookSource(from: importObject)
                let report = XBSImportCompatibility.reviewed(
                    validator.validate(alias: alias, source: source), sourceObject: importObject, source: source
                )
                let mergedWarnings = importSafe.warnings + report.warnings
                let mergedReport = SourceValidationReport(
                    sourceAlias: report.sourceAlias,
                    passed: report.passed,
                    errors: report.errors,
                    warnings: mergedWarnings
                )
                reports.append(mergedReport)
                guard report.passed else {
                    failed += 1
                    continue
                }

                guard let prettyRaw = JSONSafeValue.data(from: importObject, options: [.prettyPrinted, .sortedKeys]) else {
                    throw ReaderError.invalidSource("顶层书源对象不是合法 JSON 结构")
                }
                let rawJSONString = String(decoding: prettyRaw, as: UTF8.self)
                let isNativeXBS = XBSImportCompatibility.isXBSSourceObject(importObject)
                if let atomic = repository as? SourceImportCommitting {
                    let result = try await atomic.commitImportedSource(preferredAlias: alias, source: source,
                        rawJSON: rawJSONString, isNativeXBS: isNativeXBS, selectedAliases: selectedAliases,
                        subscription: subscription)
                    switch result {
                    case .inserted: imported += 1
                    case .updated: updated += 1
                    case .unchanged, .skipped: break
                    }
                    continue
                }
                // Non-persistent/test repositories retain their existing sequential contract.
                let identity = try await resolveImportIdentity(preferredAlias: alias, sourceURL: source.sourceUrl,
                    xbsIdentity: isNativeXBS ? alias : nil)
                if let selectedAliases, !selectedAliases.contains(alias), !selectedAliases.contains(identity.alias) { continue }
                if let existing = identity.existing,
                   Self.isImportUnchanged(
                       existing: existing,
                       source: source,
                       rawJSON: rawJSONString,
                       isNativeXBS: isNativeXBS
                   ) {
                    // 与 preview 共用同一谓词：有效配置未变则跳过写库，
                    // 不碰 updated_at，不计 updated，不触发无意义重验。
                    // resolveImportIdentity 已取回 existing，无新增查询。
                    continue
                }

                let normalized = normalizer.normalize(alias: identity.alias, source: source)
                let stored = StoredSource(
                    alias: identity.alias,
                    rawJSON: rawJSONString,
                    importedAt: Date(),
                    updatedAt: Date(),
                    source: source,
                    normalized: normalized
                )

                let inserted = try await repository.upsert(stored)
                if inserted {
                    imported += 1
                } else {
                    updated += 1
                }
            } catch {
                let message = importFailureMessage(error)
                reports.append(
                    SourceValidationReport(
                        sourceAlias: alias,
                        passed: false,
                        errors: [message],
                        warnings: []
                    )
                )
                failed += 1
            }
        }

        return .sources(SourceImportReport(
            importedCount: imported,
            updatedCount: updated,
            failedCount: failed,
            reports: reports
        ))
    }

    private struct Candidate {
        let alias: String
        let source: BookSource
        let native: Bool
        let object: [String: Any]
    }

    func preview(_ jsonData: Data, refreshing: SourceSubscription?) async throws -> SourceImportPreview {
        try Task.checkCancellation()
        let jsonObject = try JSONSerialization.jsonObject(with: jsonData)
        try Task.checkCancellation()
        if let rules = ReaderFilterRuleCodec.previewImport(jsonObject: jsonObject) {
            return SourceImportPreview(items: [], skipped: [], replacementRules: rules)
        }
        let object = try normalizeTopLevelObject(jsonObject)
        var items: [SourceImportPreview.Item] = []
        var skipped: [SourceImportPreview.Skipped] = []
        var candidates: [Candidate] = []
        items.reserveCapacity(object.count)
        // Retain only one chunk of decoded source models and existing rules at a time.
        for (index, pair) in object.enumerated() {
            try Task.checkCancellation()
            let (alias, value) = pair
            do {
                let candidate = try autoreleasepool { () throws -> Candidate in
                    guard let dictionary = value as? [String: Any] else {
                        throw ReaderError.invalidSource("top-level source is not dictionary")
                    }
                    let safe = normalizeImportSourceObject(dictionary)
                    guard safe.errors.isEmpty else { throw ReaderError.invalidSource(safe.errors.joined(separator: " | ")) }
                    let input = XBSImportCompatibility.decodableCopy(of: safe.sourceObject)
                    let source = try LegadoSourceAdapter.decodeBookSource(from: input)
                    let validation = XBSImportCompatibility.reviewed(
                        validator.validate(alias: alias, source: source), sourceObject: input, source: source
                    )
                    guard validation.passed else { throw ReaderError.invalidSource(validation.errors.joined(separator: " | ")) }
                    return Candidate(alias: alias, source: source, native: XBSImportCompatibility.isXBSSourceObject(input), object: input)
                }
                candidates.append(candidate)
            } catch {
                skipped.append(.init(alias: alias, reason: importFailureMessage(error)))
            }
            if candidates.count == 64 || index + 1 == object.count {
                try await appendPreview(candidates, refreshing: refreshing, items: &items, skipped: &skipped)
                candidates.removeAll(keepingCapacity: true)
                await Task.yield()
            }
        }
        try Task.checkCancellation()
        var comparisons = 0
        try items.sort { lhs, rhs in
            comparisons += 1
            if comparisons.isMultiple(of: 128) { try Task.checkCancellation() }
            if lhs.status != rhs.status { return importPreviewStatusRank(lhs.status) < importPreviewStatusRank(rhs.status) }
            return lhs.sourceName.localizedStandardCompare(rhs.sourceName) == .orderedAscending
        }
        try skipped.sort {
            try Task.checkCancellation()
            return $0.alias < $1.alias
        }
        return SourceImportPreview(items: items, skipped: skipped)
    }

    private func appendPreview(_ candidates: [Candidate], refreshing: SourceSubscription?, items: inout [SourceImportPreview.Item],
                               skipped: inout [SourceImportPreview.Skipped]) async throws {
        var lookup: SourceImportPreviewLookup?
        // Use the same strict alias/URL keys for single rows and the last partial
        // window. A generic fetch by URL could return a native source at that site.
        if !candidates.isEmpty, let reader = repository as? SourceImportPreviewReading {
            var keys = Set<SourceImportPreviewLookup.Key>()
            for candidate in candidates {
                let url = candidate.source.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                let alias = candidate.alias.trimmingCharacters(in: .whitespacesAndNewlines)
                keys.insert(.alias(alias.isEmpty ? url : alias))
                if (!candidate.native || alias.isEmpty) && !url.isEmpty { keys.insert(.url(url)) }
            }
            try Task.checkCancellation()
            // Failure of the optional prefetch preserves per-row error handling.
            do { lookup = try await reader.lookupForImportPreview(keys) }
            catch is CancellationError { throw CancellationError() }
            catch { try Task.checkCancellation() }
        }
        for candidate in candidates {
            try Task.checkCancellation()
            let source = candidate.source
            do {
                let identity = try await resolveImportIdentity(preferredAlias: candidate.alias, sourceURL: source.sourceUrl,
                    xbsIdentity: candidate.native ? candidate.alias : nil, lookup: lookup)
                try Task.checkCancellation()
                if let refreshing, refreshing.isMemberScoped,
                   refreshing.members[identity.alias] == nil { continue }
                let status: SourceImportPreview.Item.Status
                if let refreshing, refreshing.members[identity.alias] == nil {
                    // A source installed locally before it was added to the
                    // subscription is still a new member for this feed. The old
                    // guard dropped it entirely, so refreshing never showed it.
                    status = .new
                } else if let existing = identity.existing {
                    let preserveGroup = refreshing != nil && (existing.source.sourceGroup ?? "") != (source.sourceGroup ?? "")
                    var raw = candidate.native || preserveGroup ? JSONSafeValue.data(from: candidate.object, options: [.prettyPrinted, .sortedKeys])
                        .map { String(decoding: $0, as: UTF8.self) } ?? "" : ""
                    var incoming = source
                    if refreshing != nil {
                        (incoming, raw) = try SourceSubscriptionRules.preservingLocalOptions(of: existing, source: source, rawJSON: raw)
                    }
                    status = Self.isImportUnchanged(existing: existing, source: incoming, rawJSON: raw,
                                                     isNativeXBS: candidate.native) ? .unchanged : .update
                } else { status = .new }
                items.append(.init(id: "\(items.count + 1)|\(identity.alias)|\(source.sourceUrl)", alias: identity.alias,
                    sourceName: source.sourceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? identity.alias : source.sourceName,
                    sourceUrl: source.sourceUrl, status: status, inputAlias: candidate.alias,
                    format: candidate.native ? .xiangse : SourceFormat(ruleEngine: nil, mainJs: source.legadoSource?.mainJs),
                    effectiveEnabled: (identity.existing?.source.enable ?? source.enable) != 0,
                    existingLocally: identity.existing != nil))
            } catch is CancellationError { throw CancellationError() }
            catch { skipped.append(.init(alias: candidate.alias, reason: importFailureMessage(error))) }
        }
    }

    private static func isImportUnchanged(
        existing: StoredSource,
        source: BookSource,
        rawJSON: String,
        isNativeXBS: Bool
    ) -> Bool {
        guard BookSourceImportComparator.isEquivalent(existing.source, source) else {
            return false
        }
        if isNativeXBS {
            return existing.rawJSON == rawJSON
        }
        return true
    }

    private func normalizeTopLevelObject(_ jsonObject: Any) throws -> [String: Any] {
        if let root = jsonObject as? [String: Any],
           let sourceModelList = root["sourceModelList"] {
            if let list = sourceModelList as? [Any] {
                return try normalizeArraySources(list)
            }
            if let dictionary = sourceModelList as? [String: Any] {
                return try normalizeEnvelopeSources(dictionary)
            }
            throw ReaderError.invalidSource("sourceModelList 必须是数组或字典")
        }

        if let envelope = jsonObject as? [String: Any], isSourceObject(envelope) == false {
            return try normalizeEnvelopeSources(envelope)
        }

        if let sourceList = jsonObject as? [Any] {
            return try normalizeArraySources(sourceList)
        }

        if let sourceObject = jsonObject as? [String: Any], isSourceObject(sourceObject) {
            let alias = try inferAlias(from: sourceObject)
            return [alias: sourceObject]
        }

        throw ReaderError.invalidSource("顶层结构必须是书源对象或别名到书源对象的映射")
    }

    private struct ImportIdentityResolution {
        let alias: String
        let existing: StoredSource?
    }

    private func find(_ key: SourceImportPreviewLookup.Key, in lookup: SourceImportPreviewLookup?) async throws -> StoredSource? {
        try Task.checkCancellation()
        if let lookup, lookup.keys.contains(key) { return lookup.hits[key] }
        // A generated suffix (e.g. 同名#2) may not have been in the first window.
        if lookup != nil, let reader = repository as? SourceImportPreviewReading {
            return try await reader.lookupForImportPreview([key]).hits[key]
        }
        switch key {
        case .url(let url): return try await repository.fetchSource(bookSourceUrl: url)
        case .alias(let alias): return try await repository.fetchSource(alias: alias)
        }
    }

    private func resolveImportIdentity(
        preferredAlias: String,
        sourceURL: String,
        xbsIdentity: String? = nil,
        lookup: SourceImportPreviewLookup? = nil
    ) async throws -> ImportIdentityResolution {
        let trimmedURL = sourceURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name = xbsIdentity?.trimmingCharacters(in: .whitespacesAndNewlines) {
            return try await resolveXBSImportIdentity(name: name.isEmpty ? trimmedURL : name, lookup: lookup)
        }
        // 按网址认身份只在 Legado 源之间成立；同网址的香色源是另一本书源，不能被当成「已有」覆盖。
        if !trimmedURL.isEmpty, let existingByURL = try await find(.url(trimmedURL), in: lookup),
           !SourceRuntimeEngine.isNativeXiangse(existingByURL.normalized.ruleEngine) {
            return ImportIdentityResolution(alias: existingByURL.alias, existing: existingByURL)
        }

        let preferred = preferredAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseAlias = preferred.isEmpty ? trimmedURL : preferred
        var candidate = baseAlias
        var suffix = 2
        while let existingByAlias = try await find(.alias(candidate), in: lookup) {
            let existingURL = existingByAlias.source.sourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            if existingURL == trimmedURL, !SourceRuntimeEngine.isNativeXiangse(existingByAlias.normalized.ruleEngine) {
                return ImportIdentityResolution(alias: existingByAlias.alias, existing: existingByAlias)
            }
            candidate = "\(baseAlias)#\(suffix)"
            suffix += 1
        }
        return ImportIdentityResolution(alias: candidate, existing: nil)
    }

    /// 香色以名字为全局唯一主键（白皮书 §3.1）：同名即同一书源，不同名即使是同一站点也是不同书源。
    /// 按网址认身份会让同站的多个香色源互相覆盖（1084 源实测有 287 个源因此被覆盖）。
    /// 名字取容器的键（`sourceModelList.xbs` 是「sourceName → 书源」，单个书源取 sourceName），
    /// 不另取 `sourceName` 字段：已导入书源的 alias 不会因此改变，书架上按 alias 关联的书不会断开。
    /// 同名的 Legado 书源不覆盖，改用 `名字#2` 这样的别名。
    private func resolveXBSImportIdentity(name: String, lookup: SourceImportPreviewLookup?) async throws -> ImportIdentityResolution {
        var candidate = name
        var suffix = 2
        while let existing = try await find(.alias(candidate), in: lookup) {
            if SourceRuntimeEngine.isNativeXiangse(existing.normalized.ruleEngine) {
                return ImportIdentityResolution(alias: existing.alias, existing: existing)
            }
            candidate = "\(name)#\(suffix)"
            suffix += 1
        }
        return ImportIdentityResolution(alias: candidate, existing: nil)
    }

    private func normalizeEnvelopeSources(_ envelope: [String: Any]) throws -> [String: Any] {
        var normalized: [String: Any] = [:]
        for (alias, value) in envelope {
            try Task.checkCancellation()
            guard let sourceObject = value as? [String: Any] else {
                throw ReaderError.invalidSource("别名 \(alias) 对应的书源对象不是字典")
            }
            normalized[alias] = sourceObject
        }
        if normalized.isEmpty {
            throw ReaderError.invalidSource("批量导入为空")
        }
        return normalized
    }

    /// 香色书源不一定有 searchBook（只发现、只书单的源），有任意一个香色动作就算单个书源。
    private func isSourceObject(_ object: [String: Any]) -> Bool {
        (object["sourceName"] != nil && object["sourceUrl"] != nil && object["searchBook"] != nil)
            || XBSImportCompatibility.isXBSSourceObject(object)
            || LegadoSourceAdapter.isLegadoSourceObject(object)
    }

    private func inferAlias(from sourceObject: [String: Any]) throws -> String {
        if let alias = sourceObject["sourceName"] as? String,
           alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            return alias
        }
        if let alias = sourceObject["bookSourceName"] as? String,
           alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false {
            return alias
        }
        throw ReaderError.invalidSource("单个书源对象缺少 sourceName，无法自动补 alias")
    }

    private func normalizeArraySources(_ list: [Any]) throws -> [String: Any] {
        var normalized: [String: Any] = [:]
        var nextSuffix: [String: Int] = [:]
        // Reserve real input names first. Automatic suffixes may never consume the
        // identity of a later row whose actual name already contains that suffix.
        let named: [(String, [String: Any])] = try list.enumerated().map { index, item in
            try Task.checkCancellation()
            guard let object = item as? [String: Any] else {
                throw ReaderError.invalidSource("批量导入第 \(index + 1) 项不是书源对象")
            }
            return (try inferAlias(from: object), object)
        }
        let reserved = Set(named.map { $0.0 })
        for (base, object) in named {
            try Task.checkCancellation()
            var alias = base
            if normalized[alias] != nil {
                var suffix = nextSuffix[base, default: 2]
                repeat {
                    alias = "\(base)#\(suffix)"
                    suffix += 1
                } while reserved.contains(alias) || normalized[alias] != nil
                nextSuffix[base] = suffix
            }
            normalized[alias] = object
        }

        if normalized.isEmpty {
            throw ReaderError.invalidSource("批量导入为空")
        }
        return normalized
    }

    private func importFailureMessage(_ error: Error) -> String {
        if let readerError = error as? ReaderError {
            return readerError.errorDescription ?? "书源导入失败"
        }
        if let decodingError = error as? DecodingError {
            return readableDecodingError(decodingError)
        }
        return error.localizedDescription
    }

    private func readableDecodingError(_ error: DecodingError) -> String {
        switch error {
        case .typeMismatch(_, let context):
            return "字段类型不匹配：\(prettyCodingPath(context.codingPath))"
        case .valueNotFound(_, let context):
            return "字段值缺失：\(prettyCodingPath(context.codingPath))"
        case .keyNotFound(let key, let context):
            let path = prettyCodingPath(context.codingPath + [key])
            return "缺少字段：\(path)"
        case .dataCorrupted(let context):
            return "数据损坏：\(prettyCodingPath(context.codingPath))"
        @unknown default:
            return "书源格式不兼容"
        }
    }

    private func prettyCodingPath(_ path: [CodingKey]) -> String {
        let names = path.map(\.stringValue).filter { !$0.isEmpty }
        return names.isEmpty ? "根节点" : names.joined(separator: ".")
    }

    private struct ImportSafeNormalizationResult {
        var sourceObject: [String: Any]
        var errors: [String]
        var warnings: [String]
    }

    private func normalizeImportSourceObject(_ sourceObject: [String: Any]) -> ImportSafeNormalizationResult {
        var normalized = sourceObject
        var errors: [String] = []
        var warnings: [String] = []

        // JS 源（mainJs）：搜索、发现、详情、目录、正文已接入 JS 引擎；批量下载、段评、登录界面 V2 尚未实现
        // （docs/LEGADO_MAINJS_CONTRACT.md）。这条同时覆盖脚本文本导入和 JSON 里自带 mainJs 的两种来源。
        if let mainJs = sourceObject["mainJs"] as? String,
           !mainJs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            warnings.append("JS 单文件书源（mainJs）：搜索、发现、详情、目录、正文可用；批量下载、段评、登录界面 V2 暂未实现")
        }

        if let weight = sourceObject["weight"], !(weight is String) {
            if let normalizedWeight = normalizeWeightToString(weight) {
                normalized["weight"] = normalizedWeight
                warnings.append("导入兼容：weight 已自动归一化为字符串 \"\(normalizedWeight)\"")
            } else {
                errors.append("导入兼容：weight 类型不受支持，仅支持字符串/数字/布尔")
            }
        }

        if let bookWorld = sourceObject["bookWorld"] {
            guard let dictionary = bookWorld as? [String: Any] else {
                errors.append("导入兼容：bookWorld 必须是对象结构")
                return ImportSafeNormalizationResult(sourceObject: normalized, errors: errors, warnings: warnings)
            }
            if dictionary.keys.contains(where: { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "categories" }) {
                errors.append("导入兼容：bookWorld 不允许包含 categories 键")
            }
        }

        return ImportSafeNormalizationResult(sourceObject: normalized, errors: errors, warnings: warnings)
    }

    private func normalizeWeightToString(_ value: Any) -> String? {
        switch value {
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        case let intValue as Int:
            return String(intValue)
        case let int64Value as Int64:
            return String(int64Value)
        case let doubleValue as Double:
            guard doubleValue.isFinite else { return nil }
            if floor(doubleValue) == doubleValue, let integer = Int(exactly: doubleValue) {
                return String(integer)
            }
            return String(doubleValue)
        case let boolValue as Bool:
            return boolValue ? "1" : "0"
        case let number as NSNumber:
            let numericType = String(cString: number.objCType)
            if numericType == "c" {
                return number.boolValue ? "1" : "0"
            }
            let doubleValue = number.doubleValue
            // 超出 Int 的整数值（如 `1e100`）直接 Int(_:) 会让进程崩溃，交给 stringValue。
            if floor(doubleValue) == doubleValue, let integer = Int(exactly: doubleValue) {
                return String(integer)
            }
            return number.stringValue
        default:
            return nil
        }
    }

    private func importPreviewStatusRank(_ status: SourceImportPreview.Item.Status) -> Int {
        switch status {
        case .new:
            return 0
        case .update:
            return 1
        case .unchanged:
            return 2
        }
    }
}
