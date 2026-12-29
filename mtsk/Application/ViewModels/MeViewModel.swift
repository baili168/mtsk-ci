//
//  MeViewModel.swift
//  mtsk
//
//  Created by Codex on 2026/3/20.
//

import Foundation

struct BackupExportArtifact: Sendable {
    let data: Data
    let suggestedFilename: String
    /// Whether the exported snapshot contains no sources, progress, subscriptions, or retained/local book data.
    /// Computed before JSON encoding so iCloud automatic backup skips empty snapshots without re-decoding.
    let isEmptyForAutomaticICloudBackup: Bool

    init(
        data: Data,
        suggestedFilename: String,
        isEmptyForAutomaticICloudBackup: Bool = false
    ) {
        self.data = data
        self.suggestedFilename = suggestedFilename
        self.isEmptyForAutomaticICloudBackup = isEmptyForAutomaticICloudBackup
    }
}

enum BackupContentCategory: String, Codable, CaseIterable, Identifiable, Hashable {
    case sources
    case bookshelf
    case readingHistory

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sources: return String(localized: "站点")
        case .bookshelf: return String(localized: "书架")
        case .readingHistory: return String(localized: "阅读足迹")
        }
    }

    var fileNameComponent: String {
        switch self {
        case .sources: return "sources"
        case .bookshelf: return "bookshelf"
        case .readingHistory: return "reading-history"
        }
    }
}

enum BackupSettingKind: String, Codable {
    case string
    case bool
    case int
    case double
    case stringArray
}

struct BackupSettingRecord: Codable, Hashable, Sendable {
    let key: String
    let kind: BackupSettingKind
    let value: String
}

struct BackupSettingValidationLimits: Equatable {
    let maxGenericValueBytes: Int
    let maxTotalValueBytes: Int
    let maxStringArrayCount: Int

    static let production = BackupSettingValidationLimits(
        maxGenericValueBytes: BackupConstants.maxSettingValueBytes,
        maxTotalValueBytes: BackupConstants.maxTotalSettingValueBytes,
        maxStringArrayCount: BackupConstants.maxStringArrayCount
    )

    static let iCloud = BackupSettingValidationLimits(
        maxGenericValueBytes: BackupConstants.maxSettingValueBytes,
        maxTotalValueBytes: ICloudBackupPackage.maximumDataBytes,
        maxStringArrayCount: BackupConstants.maxStringArrayCount
    )
}

struct BackupPackage: Codable, Sendable {
    let version: Int
    let exportedAt: Date
    let category: BackupContentCategory?
    let sources: [StoredSource]
    let readingProgress: [ReadingProgressEntry]
    let searchHistory: [String]
    let settings: [BackupSettingRecord]
    /// 漫画进度、书签、扩展资料；旧备份没有这一节。
    let bookData: BackupBookData?
    /// Local books have no online bookshelf progress row; iCloud carries their annotations separately.
    let localBookAnnotations: [BookAnnotationEntry]?
    /// Full backups may retain notes/bookmarks/extras for a trial footprint whose progress was cleared.
    /// Older backups have no manifest, and category backups never include detached book data.
    let retainedBookIDs: [String]?
    /// 完整备份的书源订阅；旧备份没有这一节，分类备份也不携带。
    let subscriptions: [BackupSourceSubscription]?

    init(
        version: Int,
        exportedAt: Date,
        category: BackupContentCategory? = nil,
        sources: [StoredSource],
        readingProgress: [ReadingProgressEntry],
        searchHistory: [String],
        settings: [BackupSettingRecord],
        bookData: BackupBookData? = nil,
        localBookAnnotations: [BookAnnotationEntry]? = nil,
        subscriptions: [BackupSourceSubscription]? = nil,
        retainedBookIDs: [String]? = nil
    ) {
        self.version = version
        self.exportedAt = exportedAt
        self.category = category
        self.sources = sources
        self.readingProgress = readingProgress
        self.searchHistory = searchHistory
        self.settings = settings
        self.bookData = bookData
        self.localBookAnnotations = localBookAnnotations
        self.subscriptions = subscriptions
        self.retainedBookIDs = retainedBookIDs
    }

    static func exportableProgressEntries(_ entries: [ReadingProgressEntry]) -> [ReadingProgressEntry] {
        sanitizedProgressEntries(entries.filter(\.isInBookshelf))
    }

    static func exportableReadingHistoryEntries(_ entries: [ReadingProgressEntry]) -> [ReadingProgressEntry] {
        sanitizedProgressEntries(entries.filter { !$0.isInBookshelf })
    }

    private static func sanitizedProgressEntries(_ entries: [ReadingProgressEntry]) -> [ReadingProgressEntry] {
        entries.map { entry in
            ReadingProgressEntry(
                bookID: entry.bookID,
                bookTitle: entry.bookTitle,
                author: entry.author,
                coverURL: entry.coverURL,
                coverLocalPath: "",
                chapterURL: entry.chapterURL,
                chapterTitle: entry.chapterTitle,
                offset: entry.offset,
                createdAt: entry.createdAt,
                updatedAt: entry.updatedAt,
                locator: entry.locator,
                isInBookshelf: entry.isInBookshelf
            )
        }
    }

    static func validatedSources(
        _ sources: [StoredSource],
        environment: AppEnvironment
    ) throws -> [StoredSource] {
        guard sources.count <= BackupConstants.maxSourceCount else {
            throw ReaderError.invalidSource(String(localized: "备份包含过多书源（上限 \(BackupConstants.maxSourceCount)）"))
        }
        let validator = SourceValidator(environment: environment)
        let normalizer = SourceNormalizer()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var seenAliases = Set<String>()

        return try sources.map { storedSource in
            let alias = storedSource.alias.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !alias.isEmpty else {
                throw ReaderError.invalidSource(String(localized: "备份中存在缺少标识的书源"))
            }
            guard seenAliases.insert(alias).inserted else {
                throw ReaderError.invalidSource(String(localized: "备份中存在重复书源标识：\(alias)"))
            }
            // 按备份当时保存过的字段核对 rawJSON，匹配后保留原生香色规则；模型有改动时重新编码。
            let preservedRaw = Self.preservedRawSource(storedSource)
            let source = preservedRaw?.source ?? storedSource.source
            let canonicalData = try preservedRaw == nil ? encoder.encode(storedSource.source) : Data()
            let sourceObject = preservedRaw?.object
                ?? (try? JSONSerialization.jsonObject(with: canonicalData)) as? [String: Any] ?? [:]
            // 与导入同一套复核：导入时放行的香色源（如 weight > 9999）恢复时也放行。
            let report = XBSImportCompatibility.reviewed(
                validator.validate(alias: alias, source: source), sourceObject: sourceObject, source: source
            )
            guard report.passed else {
                throw ReaderError.invalidSource(
                    String(localized: "备份书源 \(alias) 未通过校验：\(report.errors.joined(separator: "；"))")
                )
            }
            return StoredSource(
                alias: alias,
                rawJSON: preservedRaw?.rawJSON ?? String(decoding: canonicalData, as: UTF8.self),
                importedAt: storedSource.importedAt,
                updatedAt: storedSource.updatedAt,
                source: source,
                normalized: normalizer.normalize(alias: alias, source: source)
            )
        }
    }

    /// rawJSON 按仓库读取时的同一顺序解码（`SQLiteSourceRepository.decodeStoredSource`），
    /// 解出的书源（启用状态以模型为准，仓库也是用 enable 列覆盖）必须与备份模型相等。
    private static func preservedRawSource(_ stored: StoredSource) -> (rawJSON: String, object: [String: Any], source: BookSource)? {
        let rawData = Data(stored.rawJSON.utf8)
        guard let object = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any] else { return nil }
        let decoded = (try? JSONDecoder().decode(BookSource.self, from: rawData))
            ?? (try? LegadoSourceAdapter.decodeBookSource(fromRawJSON: stored.rawJSON))
        let enabled = stored.source.enable != 0
        guard let source = decoded?.withEnabled(enabled) else { return nil }
        if source != stored.source {
            // 旧备份没有序列化命名函数等字段。其余所有字段仍须相等，否则采用用户的模型改动。
            let previous = JSONDecoder()
            previous.userInfo[SourceAction.previousBackupProjection] = true
            guard source.legadoSource == nil,
                  let older = try? previous.decode(BookSource.self, from: rawData),
                  older.withEnabled(enabled) == stored.source else { return nil }
        }
        return (stored.rawJSON, object, source)
    }

    static func validatedProgressEntries(_ entries: [ReadingProgressEntry]) throws -> [ReadingProgressEntry] {
        guard entries.count <= BackupConstants.maxProgressCount else {
            throw ReaderError.storageFailure(String(localized: "备份包含过多阅读记录（上限 \(BackupConstants.maxProgressCount)）"))
        }
        var seenBookIDs = Set<String>()
        return try entries.map { entry in
            let bookID = entry.bookID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard bookID == entry.bookID,
                  !bookID.isEmpty,
                  seenBookIDs.insert(bookID).inserted else {
                throw ReaderError.storageFailure(String(localized: "备份包含空白或重复的书籍标识"))
            }
            guard entry.offset.isFinite else {
                throw ReaderError.storageFailure(String(localized: "备份包含无效阅读进度：\(bookID)"))
            }
            if let locator = entry.locator {
                guard locator.bookID == entry.bookID,
                      locator.scrollOffset.isFinite,
                      locator.progressPercent.isFinite,
                      locator.fontSize.isFinite,
                      locator.lineHeight.isFinite,
                      locator.screenSize.width.isFinite,
                      locator.screenSize.height.isFinite else {
                    throw ReaderError.storageFailure(String(localized: "备份包含无效阅读定位：\(bookID)"))
                }
            }
            return entry
        }
    }

    func validated(
        environment: AppEnvironment,
        settingLimits: BackupSettingValidationLimits = .production
    ) throws -> BackupPackage {
        guard (1...BackupConstants.version).contains(version) else {
            throw ReaderError.storageFailure(String(localized: "备份文件版本不受支持。"))
        }
        guard exportedAt.timeIntervalSinceReferenceDate.isFinite else {
            throw ReaderError.storageFailure(String(localized: "备份文件时间无效。"))
        }
        guard searchHistory.count <= BackupConstants.maxSearchHistoryCount else {
            throw ReaderError.storageFailure(String(localized: "备份包含过多搜索历史。"))
        }
        guard settings.count <= BackupConstants.maxSettingCount else {
            throw ReaderError.storageFailure(String(localized: "备份包含过多设置项。"))
        }

        let validatedHistory = try searchHistory.map { keyword in
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw ReaderError.storageFailure(String(localized: "备份包含无效搜索历史。"))
            }
            guard trimmed.utf8.count <= BackupConstants.maxSearchKeywordBytes else {
                throw ReaderError.storageFailure(String(localized: "搜索历史中有词条超过 \(BackupConstants.maxSearchKeywordBytes) 字节，请检查超长词条后重试。"))
            }
            return trimmed
        }
        let validatedSettings = try Self.validatedSettings(settings, limits: settingLimits)

        let validatedSources = try Self.validatedSources(sources, environment: environment)
        let validatedProgress = try Self.validatedProgressEntries(readingProgress)
        let retainedIDs = retainedBookIDs ?? []
        guard retainedIDs.count <= BackupBookData.maxRecordCount,
              Set(retainedIDs).count == retainedIDs.count,
              retainedIDs.allSatisfy({ !$0.isEmpty && $0.utf8.count <= BackupBookData.maxTextBytes }),
              Set(retainedIDs).isDisjoint(with: Set(validatedProgress.map(\.bookID))),
              category == nil || retainedIDs.isEmpty,
              bookData != nil || retainedIDs.isEmpty else {
            throw ReaderError.storageFailure("备份包含无效的保留书籍标识。")
        }
        var bookDataIDs = Set<String>()
        if let bookData {
            bookDataIDs.formUnion(bookData.bookmarks.map(\.bookID))
            bookDataIDs.formUnion(bookData.readAloudProgress.map(\.bookID))
            bookDataIDs.formUnion(bookData.bookExtras.map(\.bookID))
            bookDataIDs.formUnion(bookData.annotations.map(\.bookID))
            bookDataIDs.formUnion(bookData.comicProgress.map(\.bookID))
        }
        guard Set(retainedIDs).isSubset(of: bookDataIDs) else {
            throw ReaderError.storageFailure("备份声明了没有对应书籍资料的保留标识。")
        }
        let validatedBookData = try bookData?.validated(
            bookIDs: Set(validatedProgress.map(\.bookID)).union(retainedIDs))
        let localNotes = localBookAnnotations ?? []
        guard localNotes.count <= BackupBookData.maxRecordCount,
              localNotes.allSatisfy({ LocalBookReadAloudSource.isLocalBookID($0.bookID) }),
              category == nil || localNotes.isEmpty else {
            throw ReaderError.storageFailure("备份包含无效的本地书籍笔记。")
        }
        let validatedLocalNotes = try BackupBookData(annotations: localNotes)
            .validated(bookIDs: Set(localNotes.map(\.bookID))).annotations
        let validatedSubscriptions = try Self.validatedSubscriptions(subscriptions ?? [])
        let sourceAliases = Set(validatedSources.map(\.alias))
        for feed in validatedSubscriptions {
            for file in feed.files {
                for binding in file.bindings where !sourceAliases.contains(binding.alias) {
                    throw ReaderError.storageFailure(
                        String(localized: "备份中的订阅绑定引用了不存在的书源：\(binding.alias)")
                    )
                }
            }
        }
        switch category {
        case .sources where !validatedProgress.isEmpty || !searchHistory.isEmpty || !settings.isEmpty
            || !(bookData?.isEmpty ?? true) || !validatedSubscriptions.isEmpty:
            throw ReaderError.storageFailure(String(localized: "站点备份包含其他分类的数据。"))
        case .bookshelf where !validatedSources.isEmpty || !validatedProgress.allSatisfy(\.isInBookshelf)
            || !searchHistory.isEmpty || !settings.isEmpty || !validatedSubscriptions.isEmpty:
            throw ReaderError.storageFailure(String(localized: "书架备份包含其他分类的数据。"))
        case .readingHistory where !validatedSources.isEmpty || !validatedProgress.allSatisfy({ !$0.isInBookshelf })
            || !settings.isEmpty || !validatedSubscriptions.isEmpty:
            throw ReaderError.storageFailure(String(localized: "阅读足迹备份包含其他分类的数据。"))
        default:
            break
        }

        return BackupPackage(
            version: version,
            exportedAt: exportedAt,
            category: category,
            sources: validatedSources,
            readingProgress: validatedProgress,
            searchHistory: validatedHistory,
            settings: validatedSettings,
            bookData: validatedBookData,
            localBookAnnotations: validatedLocalNotes.isEmpty ? nil : validatedLocalNotes,
            subscriptions: validatedSubscriptions.isEmpty ? nil : validatedSubscriptions,
            retainedBookIDs: retainedIDs.isEmpty ? nil : retainedIDs.sorted()
        )
    }

    static func validatedSettings(
        _ settings: [BackupSettingRecord],
        limits: BackupSettingValidationLimits = .production
    ) throws -> [BackupSettingRecord] {
        guard limits.maxGenericValueBytes >= 0,
              limits.maxTotalValueBytes >= 0,
              limits.maxStringArrayCount >= 0 else {
            throw ReaderError.storageFailure(String(localized: "备份设置校验额度无效。"))
        }

        var totalValueBytes = 0
        return try settings.map { setting in
            let valueBytes = setting.value.utf8.count
            guard BackupConstants.settingKinds[setting.key] == setting.kind,
                  valueBytes <= limits.maxGenericValueBytes,
                  valueBytes <= limits.maxTotalValueBytes,
                  totalValueBytes <= limits.maxTotalValueBytes - valueBytes,
                  Self.isValidSettingValue(setting, maxStringArrayCount: limits.maxStringArrayCount) else {
                throw ReaderError.storageFailure(String(localized: "备份包含未授权或无效的设置项：\(setting.key)"))
            }
            totalValueBytes += valueBytes
            return setting
        }
    }

    private static func isValidSettingValue(
        _ setting: BackupSettingRecord,
        maxStringArrayCount: Int
    ) -> Bool {
        switch setting.kind {
        case .string:
            if setting.key == BookshelfCustomGroups.storageKey {
                return (try? BookshelfCustomGroups(json: setting.value)) != nil
            }
            return true
        case .bool:
            return setting.value == "true" || setting.value == "false"
        case .int:
            return Int(setting.value) != nil
        case .double:
            return Double(setting.value)?.isFinite == true
        case .stringArray:
            guard let data = setting.value.data(using: .utf8),
                  let values = try? JSONDecoder().decode([String].self, from: data) else {
                return false
            }
            return values.count <= maxStringArrayCount
        }
    }

    /// 订阅是完整备份的新增可选节。旧备份解码为 nil，分类备份必须为空；
    /// 结构不合法时整份备份拒绝恢复，不能只丢弃部分订阅。
    private static func validatedSubscriptions(
        _ input: [BackupSourceSubscription]
    ) throws -> [BackupSourceSubscription] {
        guard input.count <= BackupConstants.maxSubscriptionFeedCount else {
            throw ReaderError.storageFailure(String(localized: "备份包含过多书源订阅。"))
        }
        var addresses = Set<String>()
        var aliases = Set<String>()
        var fileCount = 0
        var bindingCount = 0
        return try input.map { feed in
            guard let address = SourceSubscription.address(for: feed.address),
                  address.utf8.count <= BackupConstants.maxSubscriptionAddressBytes else {
                throw ReaderError.storageFailure(String(localized: "备份包含无效的书源订阅地址。"))
            }
            guard addresses.insert(address).inserted else {
                throw ReaderError.storageFailure(String(localized: "备份包含重复的书源订阅地址。"))
            }
            let kind = feed.kind.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !kind.isEmpty, kind.utf8.count <= BackupConstants.maxSubscriptionFieldBytes else {
                throw ReaderError.storageFailure(String(localized: "备份包含无效的书源订阅类型。"))
            }
            guard !feed.files.isEmpty else {
                throw ReaderError.storageFailure(String(localized: "备份中的书源订阅缺少文件。"))
            }
            var remoteKeys = Set<String>()
            let files = try feed.files.map { file -> BackupSourceSubscription.File in
                fileCount += 1
                guard fileCount <= BackupConstants.maxSubscriptionFileCount else {
                    throw ReaderError.storageFailure(String(localized: "备份包含过多书源订阅文件。"))
                }
                guard !file.remoteKey.isEmpty,
                      file.remoteKey.utf8.count <= BackupConstants.maxSubscriptionFieldBytes,
                      remoteKeys.insert(file.remoteKey).inserted else {
                    throw ReaderError.storageFailure(String(localized: "备份包含无效或重复的书源订阅文件标识。"))
                }
                guard let fileAddress = SourceSubscription.address(for: file.address),
                      fileAddress.utf8.count <= BackupConstants.maxSubscriptionAddressBytes else {
                    throw ReaderError.storageFailure(String(localized: "备份包含无效的书源订阅文件地址。"))
                }
                let customName: String?
                if let rawName = file.customName {
                    guard let valid = SourceSubscription.validCustomName(rawName) else {
                        throw ReaderError.storageFailure(String(localized: "备份包含无效的订阅名称。"))
                    }
                    customName = valid
                } else {
                    customName = nil
                }
                guard file.lastError.map({ $0.utf8.count <= BackupConstants.maxSubscriptionErrorBytes }) ?? true,
                      file.available.map({ $0 >= 0 }) ?? true else {
                    throw ReaderError.storageFailure(String(localized: "备份包含无效的订阅检查状态。"))
                }
                let bindings = try file.bindings.map { binding -> BackupSourceSubscription.File.Binding in
                    bindingCount += 1
                    guard bindingCount <= BackupConstants.maxSubscriptionBindingCount else {
                        throw ReaderError.storageFailure(String(localized: "备份包含过多书源订阅绑定。"))
                    }
                    guard !binding.alias.isEmpty,
                          binding.alias.utf8.count <= BackupConstants.maxSubscriptionFieldBytes,
                          aliases.insert(binding.alias).inserted else {
                        throw ReaderError.storageFailure(String(localized: "备份包含无效或重复的书源订阅成员。"))
                    }
                    guard binding.nativeKey.utf8.count <= BackupConstants.maxSubscriptionFieldBytes,
                          !binding.revision.isEmpty,
                          binding.revision.utf8.count <= BackupConstants.maxSubscriptionFieldBytes,
                          binding.lastError.map({ $0.utf8.count <= BackupConstants.maxSubscriptionErrorBytes }) ?? true,
                          binding.available.map({ $0 >= 0 }) ?? true else {
                        throw ReaderError.storageFailure(String(localized: "备份包含无效的书源订阅绑定。"))
                    }
                    return BackupSourceSubscription.File.Binding(
                        alias: binding.alias,
                        nativeKey: binding.nativeKey,
                        revision: binding.revision,
                        checkedAt: binding.checkedAt,
                        updatedAt: binding.updatedAt,
                        lastError: binding.lastError,
                        available: binding.available
                    )
                }
                return BackupSourceSubscription.File(
                    remoteKey: file.remoteKey,
                    address: fileAddress,
                    customName: customName,
                    checkedAt: file.checkedAt,
                    updatedAt: file.updatedAt,
                    lastError: file.lastError,
                    available: file.available,
                    bindings: bindings
                )
            }
            return BackupSourceSubscription(address: address, kind: kind, enabled: feed.enabled, files: files)
        }
    }
}

enum BackupConstants {
    static let version = 2
    static let maxDataBytes = 50 * 1_024 * 1_024
    static let webDAVRetainCountKey = "webdav.retainCount"
    static let defaultWebDAVRetainCount = 10
    static let maxSourceCount = 20_000
    static let maxProgressCount = 100_000
    static let maxSearchHistoryCount = 5_000
    static let maxSettingCount = 512
    static let maxSearchKeywordBytes = 2_048
    static let maxSettingValueBytes = 8 * 1_024 * 1_024
    static let maxTotalSettingValueBytes = maxDataBytes
    static let maxStringArrayCount = 100_000
    static let maxSubscriptionFeedCount = 20_000
    static let maxSubscriptionFileCount = 50_000
    static let maxSubscriptionBindingCount = 100_000
    static let maxSubscriptionAddressBytes = 8_192
    static let maxSubscriptionFieldBytes = 4_096
    static let maxSubscriptionErrorBytes = 4_096
    static let lastBackupAtKey = "mtsk.backup.lastExportAt"
    static let webDAVHistoryKey = "webdav.sync.history"
    static let webDAVRetryQueueKey = "webdav.retry.queue"
    static let dateFormat = "yyyyMMdd-HHmmss"

    static let settingKinds: [String: BackupSettingKind] = [
        "reader.theme.index": .int,
        "reader.theme.previousIndex": .int,
        "reader.theme.preferredNightIndex": .int,
        "app.theme": .string,
        "tr_turnPageType": .int,
        "reader.layout.presetID": .string,
        "reader.layout.topMargin": .double,
        "reader.layout.bottomMargin": .double,
        "reader.layout.marginsAreExtraSpace.v1": .bool,
        "reader.layout.widgetLeft": .double,
        "reader.layout.widgetRight": .double,
        "reader.layout.widgetBottom": .double,
        "reader.layout.widgetTitleLeft": .double,
        "reader.layout.widgetTitleTop": .double,
        "reader.typography.fontWeight": .double,
        "reader.typography.wordSpacing": .double,
        "reader.typography.paragraphSpacing": .double,
        "reader.typography.titleWordSpacing": .double,
        "reader.typography.titleLineSpacing": .double,
        "reader.typography.titleParagraphSpacing": .double,
        "reader.typography.titleFontWeight": .double,
        "reader.typography.titleFontSizeOffset": .double,
        "reader.typography.titleAlignment": .int,
        "reader.padding.horizontal": .double,
        "reader.padding.vertical": .double,
        "reader.typeset.style": .int,
        "reader.header.fontSize": .double,
        "reader.header.fontWeight": .double,
        "tr_fontName": .string,
        "tr_fontSize": .double,
        "reader.line.spacing": .double,
        "reader.typography.headIndentCharacters": .double,
        "reader.alignment": .int,
        "tr_speakType": .int,
        "tr_speechRate": .double,
        "tr_speechPitch": .double,
        "tr_speechVoiceIdentifier": .string,
        "tr_speechEngine": .int,
        "tr_speechHTTPEndpoint": .string,
        "tr_speechHTTPMethod": .string,
        "tr_speechHTTPContentType": .string,
        "tr_speechHTTPAuthTemplate": .string,
        "tr_speechHTTPVoice": .string,
        "tr_speechHTTPVoiceListURL": .string,
        "tr_speechHTTPVoiceListCache": .string,
        "tr_speechHTTPBodyTemplate": .string,
        "fanjianZi": .int,
        "tr_iPadDoubleCol": .bool,
        "changLiang": .bool,
        "reader.dayNight.mode": .string,
        "reader.selectionToolbar.config.v1": .string,
        "tr_autoHomeIndicator": .bool,
        "r_statusBarStatus": .int,
        ReaderStatusBarVisibility.defaultsKey: .int,
        "r_popGestureType": .int,
        "reader.page.turn.animation": .bool,
        "tr_showTime": .bool,
        "tr_showBatView": .bool,
        "tr_showBatLabel": .bool,
        "tr_showCpTitle": .bool,
        "tr_showProgress": .bool,
        "tr_showFProgress": .bool,
        "tr_useLongPress": .bool,
        "search_showHis": .bool,
        "search_showRel": .bool,
        "search_showFilterTip": .bool,
        "search_filterSourceT": .string,
        "search_filterResultT": .string,
        "autoRead": .bool,
        "bs_sortType": .string,
        "bs_updateType": .string,
        "bs_showUpdateBadge": .bool,
        "bookshelf.display.mode": .string,
        "bookshelf.customGroups": .string,
        "bookshelf.filter.finishedOnly": .bool,
        "site_manager_pinned_top_ids": .stringArray,
        "bs_pinnedBookIDs": .stringArray,
        "autoCloud": .bool,
        "incCloud": .bool,
        "webdav.endpoint": .string,
        "webdav.username": .string,
        "webdav.autoSync": .bool,
        "webdav.autoSyncIntervalHours": .int,
        "webdav.lastAutoSyncAt": .double,
        "reader.bookmarks": .stringArray
    ]
}

enum MeDestination: String, CaseIterable, Identifiable, Hashable, Codable, Sendable {
    case readerSettings
    case searchSettings
    case bookshelfSettings
    case comicReaderSettings
    case cacheManagement
    case cloudBackup
    case iCloudSync
    case about
    /// 阅读统计 PR2。
    case readingStats

    var id: String { rawValue }

    var title: String {
        switch self {
        case .readerSettings:
            return String(localized: "文本阅读界面设置")
        case .searchSettings:
            return String(localized: "书本搜索界面设置")
        case .bookshelfSettings:
            return String(localized: "书架界面设置")
        case .comicReaderSettings:
            return String(localized: "漫画阅读界面设置")
        case .cacheManagement:
            return String(localized: "缓存管理")
        case .cloudBackup:
            return PremiumBuildPolicy.current == .selfSigned ? String(localized: "备份与恢复") : String(localized: "云备份")
        case .iCloudSync:
            return String(localized: "iCloud 同步")
        case .about:
            return String(localized: "关于我们")
        case .readingStats:
            return String(localized: "阅读统计")
        }
    }

    var subtitle: String {
        switch self {
        case .readerSettings:
            return String(localized: "字体、排版、朗读与阅读时状态栏")
        case .searchSettings:
            return String(localized: "搜索历史、热词与过滤方式")
        case .bookshelfSettings:
            return String(localized: "排序、更新策略与启动续读")
        case .comicReaderSettings:
            return String(localized: "预留漫画阅读器设置入口")
        case .cacheManagement:
            return String(localized: "正文缓存、封面缓存与搜索历史")
        case .cloudBackup:
            return PremiumBuildPolicy.current == .selfSigned ? String(localized: "创建本地完整备份、导出与恢复") : String(localized: "自动备份、增量备份与同步状态")
        case .iCloudSync:
            return String(localized: "账号状态、上次同步与立即同步")
        case .about:
            return String(localized: "应用说明、数据目录与版本信息")
        case .readingStats:
            return String(localized: "今日/本周时长、连续阅读天数与常读排行")
        }
    }

    var symbolName: String {
        switch self {
        case .readerSettings:
            return "textformat.size"
        case .searchSettings:
            return "magnifyingglass"
        case .bookshelfSettings:
            return "books.vertical"
        case .comicReaderSettings:
            return "photo.on.rectangle"
        case .cacheManagement:
            return "externaldrive.badge.timemachine"
        case .cloudBackup:
            return "icloud"
        case .iCloudSync:
            return "icloud.and.arrow.up"
        case .about:
            return "info.circle"
        case .readingStats:
            return "chart.bar"
        }
    }
}

/// 「缓存管理」里两块图片缓存的统计与清理（漫画页图、正文 imageDecode 结果）。
struct ImageCacheMaintenance: Sendable {
    let comicPipeline: ComicImagePipeline?
    let decodedImages: LegadoDecodedImageStore

    func bytes() async -> (comic: Int64, content: Int64) {
        let comic = await comicPipeline?.diskCacheBytes() ?? 0
        let content = await decodedImages.totalBytes()
        return (Int64(comic), Int64(content))
    }

    func clearComicImages() async {
        await comicPipeline?.removeAllCachedImages()
    }

    func clearContentImages() async {
        await decodedImages.removeAll()
    }
}

struct CacheSummary: Equatable {
    let chapterCacheCount: Int
    let coverCacheCount: Int
    let coverCacheBytes: Int64
    let searchHistoryCount: Int
    var comicImageBytes: Int64 = 0
    var contentImageBytes: Int64 = 0
    var chapterCacheBytes: Int64 = 0
    var speechCacheBytes: Int64 = 0

    static let empty = CacheSummary(
        chapterCacheCount: 0,
        coverCacheCount: 0,
        coverCacheBytes: 0,
        searchHistoryCount: 0
    )

    var totalCacheCount: Int {
        chapterCacheCount + coverCacheCount
    }
}

struct LibrarySummary: Equatable {
    let sourceCount: Int
    let bookshelfCount: Int
    let readingHistoryCount: Int

    static let empty = LibrarySummary(sourceCount: 0, bookshelfCount: 0, readingHistoryCount: 0)
}

enum BackupRestoreMergeStrategy: String, CaseIterable, Identifiable {
    case keepNewer
    case remoteWins
    case localWins

    var id: String { rawValue }

    var title: String {
        switch self {
        case .keepNewer:
            return String(localized: "保留较新")
        case .remoteWins:
            return String(localized: "云端覆盖")
        case .localWins:
            return String(localized: "本地优先")
        }
    }
}

enum WebDAVRestoreRecordDecision: String, CaseIterable, Identifiable {
    case useGlobal
    case useRemote
    case keepLocal
    case skip

    var id: String { rawValue }

    var title: String {
        switch self {
        case .useGlobal: return String(localized: "跟随全局")
        case .useRemote: return String(localized: "用云端")
        case .keepLocal: return String(localized: "保留本地")
        case .skip: return String(localized: "跳过")
        }
    }
}

struct WebDAVRestorePreview: Equatable {
    let file: WebDAVBackupRemoteFile
    let sourceCount: Int
    let remoteProgressCount: Int
    let localNewerCount: Int
    let remoteNewerCount: Int
    let onlyRemoteCount: Int
    let sameOrOlderRemoteCount: Int
    let conflictDetails: [WebDAVRestoreConflictDetail]

    var conflictSummary: String {
        String(localized: "书源 \(sourceCount) 个，书架 \(remoteProgressCount) 条；云端较新 \(remoteNewerCount)，本地较新 \(localNewerCount)，云端新增 \(onlyRemoteCount)。")
    }
}

struct WebDAVRestoreConflictDetail: Equatable, Identifiable {
    enum RecordKind: String, Equatable {
        case source
        case bookshelf

        var title: String {
            switch self {
            case .source: return String(localized: "书源")
            case .bookshelf: return String(localized: "书架")
            }
        }
    }

    enum Kind: String, Equatable {
        case localNewer
        case remoteNewer
        case onlyRemote
        case same

        var title: String {
            switch self {
            case .localNewer: return String(localized: "本地较新")
            case .remoteNewer: return String(localized: "云端较新")
            case .onlyRemote: return String(localized: "云端新增")
            case .same: return String(localized: "相同或旧")
            }
        }
    }

    let id: String
    let recordID: String
    let recordKind: RecordKind
    let title: String
    let author: String
    let localUpdatedAt: Date?
    let remoteUpdatedAt: Date
    let kind: Kind

    init(
        recordID: String,
        recordKind: RecordKind,
        title: String,
        author: String = "",
        localUpdatedAt: Date?,
        remoteUpdatedAt: Date,
        kind: Kind
    ) {
        self.id = "\(recordKind.rawValue)::\(recordID)"
        self.recordID = recordID
        self.recordKind = recordKind
        self.title = title
        self.author = author
        self.localUpdatedAt = localUpdatedAt
        self.remoteUpdatedAt = remoteUpdatedAt
        self.kind = kind
    }
}

enum WebDAVRetryKind: String, Codable, CaseIterable {
    case upload
    case list
    case restore
    case delete

    var title: String {
        switch self {
        case .upload: return String(localized: "上传备份")
        case .list: return String(localized: "读取列表")
        case .restore: return String(localized: "恢复备份")
        case .delete: return String(localized: "删除远端")
        }
    }
}

struct WebDAVRetryItem: Codable, Hashable, Identifiable {
    let id: String
    let kind: WebDAVRetryKind
    let file: WebDAVBackupRemoteFile?
    let message: String
    let createdAt: Date

    init(kind: WebDAVRetryKind, file: WebDAVBackupRemoteFile? = nil, message: String) {
        self.id = UUID().uuidString
        self.kind = kind
        self.file = file
        self.message = message
        self.createdAt = Date()
    }
}

struct WebDAVSyncHistoryEntry: Codable, Hashable, Identifiable {
    let id: String
    let date: Date
    let operation: WebDAVRetryKind
    let success: Bool
    let message: String
    let fileName: String?

    init(operation: WebDAVRetryKind, success: Bool, message: String, fileName: String? = nil) {
        self.id = UUID().uuidString
        self.date = Date()
        self.operation = operation
        self.success = success
        self.message = message
        self.fileName = fileName
    }
}

struct BookshelfBatchExportItem: Hashable, Identifiable {
    let id: String
    let title: String
    let author: String
    let chapterTitle: String
    let updatedAt: Date
}

struct BookshelfBatchExportFailure: Hashable, Identifiable {
    let id: String
    let title: String
    let message: String
}

struct BookshelfBatchExportProgress: Equatable {
    let current: Int
    let total: Int
    let title: String
    let isCancelling: Bool

    static let idle = BookshelfBatchExportProgress(current: 0, total: 0, title: "", isCancelling: false)

    var fraction: Double {
        guard total > 0 else { return 0 }
        return Double(current) / Double(total)
    }
}

@MainActor
final class MeViewModel: ObservableObject {
    @Published private(set) var cacheSummary: CacheSummary = .empty
    @Published private(set) var librarySummary: LibrarySummary = .empty
    @Published private(set) var lastBackupAt: Date?
    @Published private(set) var isLoading = false
    @Published private(set) var isClearing = false
    @Published private(set) var isSyncingBackup = false
    @Published private(set) var isRefreshingWebDAV = false
    @Published private(set) var webDAVRemoteFiles: [WebDAVBackupRemoteFile] = []
    @Published private(set) var webDAVRestorePreview: WebDAVRestorePreview?
    @Published private(set) var webDAVRestoreDecisions: [String: WebDAVRestoreRecordDecision] = [:]
    @Published private(set) var webDAVSyncHistory: [WebDAVSyncHistoryEntry] = []
    @Published private(set) var webDAVRetryQueue: [WebDAVRetryItem] = []
    @Published private(set) var bookshelfExportItems: [BookshelfBatchExportItem] = []
    @Published private(set) var selectedBookshelfExportIDs: Set<String> = []
    @Published private(set) var bookshelfBatchExportProgress: BookshelfBatchExportProgress = .idle
    @Published private(set) var bookshelfBatchExportFailures: [BookshelfBatchExportFailure] = []
    @Published var actionMessage: String?

    let primaryDestinations: [MeDestination] = [
        .readerSettings,
        .searchSettings,
        .bookshelfSettings,
        .comicReaderSettings,
    ]

    let secondaryDestinations: [MeDestination] = [
        .cacheManagement,
        .cloudBackup,
        .about
    ]

    private let sourceRepository: SQLiteSourceRepository
    private let cacheRepository: SQLiteCacheRepository
    private let progressRepository: SQLiteProgressRepository
    private let coverStore: CoverStore
    private let fetchSearchHistoryUseCase: FetchSearchHistoryUseCase
    private let saveSearchHistoryUseCase: SaveSearchHistoryUseCase
    private let fetchBookDetailUseCase: FetchBookDetailUseCase
    private let fetchChapterListUseCase: FetchChapterListUseCase
    private let fetchChapterContentUseCase: FetchChapterContentUseCase
    private let userDefaults: UserDefaults
    /// Set by factories with container access; backup/restore outcomes land
    /// in diagnostic exports when present.
    private let appLogger: AppLogger?
    private let bookDataStore: BackupBookDataStore?
    private let localBookLibrary: LocalBookLibrary?
    private let imageCaches: ImageCacheMaintenance?
    private let speechCache: TTSAudioCache
    private let premiumGate: PremiumGate?
    private let skinStore: AppSkinStore?
    let backupOperationCoordinator: BackupOperationCoordinator
    private var backupOperationToken: UUID?
    private var shouldCancelBookshelfBatchExport = false
    private var bookshelfExportBookTask: Task<ReaderExportDocument, Error>?

    init(
        sourceRepository: SQLiteSourceRepository,
        cacheRepository: SQLiteCacheRepository,
        progressRepository: SQLiteProgressRepository,
        coverStore: CoverStore,
        fetchSearchHistoryUseCase: FetchSearchHistoryUseCase,
        saveSearchHistoryUseCase: SaveSearchHistoryUseCase,
        fetchBookDetailUseCase: FetchBookDetailUseCase,
        fetchChapterListUseCase: FetchChapterListUseCase,
        fetchChapterContentUseCase: FetchChapterContentUseCase,
        userDefaults: UserDefaults = .standard,
        appLogger: AppLogger? = nil,
        bookDataStore: BackupBookDataStore? = nil,
        imageCaches: ImageCacheMaintenance? = nil,
        premiumGate: PremiumGate? = nil,
        speechCache: TTSAudioCache = .shared,
        skinStore: AppSkinStore? = nil,
        localBookLibrary: LocalBookLibrary? = nil
    ) {
        self.sourceRepository = sourceRepository
        self.backupOperationCoordinator = BackupOperationCoordinator.shared(for: sourceRepository)
        self.cacheRepository = cacheRepository
        self.progressRepository = progressRepository
        self.coverStore = coverStore
        self.fetchSearchHistoryUseCase = fetchSearchHistoryUseCase
        self.saveSearchHistoryUseCase = saveSearchHistoryUseCase
        self.fetchBookDetailUseCase = fetchBookDetailUseCase
        self.fetchChapterListUseCase = fetchChapterListUseCase
        self.fetchChapterContentUseCase = fetchChapterContentUseCase
        self.userDefaults = userDefaults
        self.appLogger = appLogger
        self.bookDataStore = bookDataStore
        self.localBookLibrary = localBookLibrary
        self.imageCaches = imageCaches
        self.premiumGate = premiumGate
        self.speechCache = speechCache
        self.skinStore = skinStore
    }

    func loadSummary() async {
        isLoading = true
        defer { isLoading = false }

        async let sourceList = sourceRepository.fetchSummaries()
        async let bookshelfCount = progressRepository.countBookshelf()
        async let allProgressEntries = progressRepository.fetchAll(limit: 10_000)
        async let chapterCacheCount = cacheRepository.count()
        async let chapterCacheBytes = cacheRepository.contentBytes()
        async let coverCacheCount = coverStore.cacheFileCount()
        async let coverCacheBytes = coverStore.cacheSizeInBytes()
        async let imageCacheBytes = imageCaches?.bytes() ?? (comic: 0, content: 0)
        async let speechCacheBytes = speechCache.currentDiskUsageBytes()

        do {
            let searchHistoryCount = fetchSearchHistoryUseCase.execute().count
            let sources = try await sourceList
            let bookshelfCountValue = try await bookshelfCount
            let allProgressEntriesValue = try await allProgressEntries
            let chapterCacheCountValue = try await chapterCacheCount
            let chapterCacheBytesValue = (try? await chapterCacheBytes) ?? 0
            let coverCacheCountValue = await coverCacheCount
            let coverCacheBytesValue = await coverCacheBytes
            let imageCacheBytesValue = await imageCacheBytes
            lastBackupAt = userDefaults.object(forKey: BackupConstants.lastBackupAtKey) as? Date
            loadWebDAVSyncState()

            librarySummary = LibrarySummary(
                sourceCount: sources.count,
                bookshelfCount: bookshelfCountValue,
                readingHistoryCount: allProgressEntriesValue.filter { !$0.isInBookshelf }.count
            )
            cacheSummary = CacheSummary(
                chapterCacheCount: chapterCacheCountValue,
                coverCacheCount: coverCacheCountValue,
                coverCacheBytes: coverCacheBytesValue,
                searchHistoryCount: searchHistoryCount,
                comicImageBytes: imageCacheBytesValue.comic,
                contentImageBytes: imageCacheBytesValue.content,
                chapterCacheBytes: chapterCacheBytesValue,
                speechCacheBytes: await speechCacheBytes
            )
        } catch {
            actionMessage = String(localized: "统计信息刷新失败：\(error.localizedDescription)")
        }
    }

    func clearChapterCache() async {
        await runClearingTask(successMessage: String(localized: "已清理正文缓存")) { [self] in
            try await self.cacheRepository.clear()
            // 缓存正文引用这些解码图片，随正文一起清。
            await self.imageCaches?.clearContentImages()
        }
    }

    func clearComicImageCache() async {
        await runClearingTask(successMessage: String(localized: "已清理漫画图片缓存")) { [self] in
            await self.imageCaches?.clearComicImages()
        }
    }

    func clearCoverCache() async {
        await runClearingTask(successMessage: String(localized: "已清理封面缓存")) { [self] in
            try await self.coverStore.clearCache()
        }
    }

    func clearSpeechCache() async {
        await runClearingTask(successMessage: String(localized: "已清理朗读音频缓存")) { [self] in
            self.speechCache.clearAll(preservingPlayback: true)
        }
    }

    func clearSearchHistory() async {
        isClearing = true
        saveSearchHistoryUseCase.clear()
        cacheSummary = CacheSummary(
            chapterCacheCount: cacheSummary.chapterCacheCount,
            coverCacheCount: cacheSummary.coverCacheCount,
            coverCacheBytes: cacheSummary.coverCacheBytes,
            searchHistoryCount: 0,
            comicImageBytes: cacheSummary.comicImageBytes,
            contentImageBytes: cacheSummary.contentImageBytes,
            chapterCacheBytes: cacheSummary.chapterCacheBytes,
            speechCacheBytes: cacheSummary.speechCacheBytes
        )
        isClearing = false
        actionMessage = String(localized: "已清理搜索历史")
    }

    func clearAllCache() async {
        await runClearingTask(successMessage: String(localized: "缓存已全部清理")) { [self] in
            try await self.cacheRepository.clear()
            try await self.coverStore.clearCache()
            await self.imageCaches?.clearContentImages()
            await self.imageCaches?.clearComicImages()
            self.speechCache.clearAll(preservingPlayback: true)
            self.saveSearchHistoryUseCase.clear()
        }
    }

    func exportBackupData(
        category: BackupContentCategory? = nil, localBooks: [LocalBook] = [], forICloud: Bool = false,
        operationClaim: UUID? = nil
    ) async throws -> BackupExportArtifact {
        try await PremiumBackupAccess.requireExport(using: premiumGate)
        let ownedToken: UUID?
        if let operationClaim {
            guard backupOperationCoordinator.owns(operationClaim) else { throw ICloudBackupError.busy }
            ownedToken = nil
        } else {
            guard let token = beginBackupOperation() else {
                throw ReaderError.storageFailure(String(localized: "备份任务正在处理中，请稍后再试。"))
            }
            ownedToken = token
        }
        defer { if let ownedToken { endBackupOperation(ownedToken) } }

        let sources = category == nil || category == .sources ? try await sourceRepository.fetchAllForBackup() : []
        // 订阅只属于完整备份；分类备份保持原有内容边界。
        let subscriptions: [BackupSourceSubscription]
        if category == nil {
            subscriptions = try await sourceRepository.fetchSourceSubscriptionsForBackup()
        } else {
            subscriptions = []
        }
        let progressEntries: [ReadingProgressEntry]
        if category == .sources {
            progressEntries = []
        } else {
            let history = category == .readingHistory
            let entries = try await progressRepository.backupProgress(
                inBookshelf: !history, maximum: BackupConstants.maxProgressCount
            )
            progressEntries = history ? BackupPackage.exportableReadingHistoryEntries(entries)
                                      : BackupPackage.exportableProgressEntries(entries)
        }
        let searchHistory = category == nil || category == .readingHistory
            ? fetchSearchHistoryUseCase.execute().map(\.keyword)
            : []
        let settings = category == nil ? collectBackupSettings() : []
        // 只有全量和书架备份带书籍资料；阅读足迹与站点备份不带。
        let bookData: BackupBookData?
        if let bookDataStore, category == nil || category == .bookshelf {
            let exported: BackupBookData
            if category == nil {
                let localBookIDs = Set(localBooks.filter { $0.pendingArchiveRestore != true }
                    .map { LocalBookReadAloudSource.bookID(for: $0) })
                exported = try await bookDataStore.exportAllRetainedData(excludingBookIDs: localBookIDs)
            } else {
                exported = try await bookDataStore.export(bookIDs: progressEntries.map(\.bookID))
            }
            bookData = exported.isEmpty ? nil : exported
        } else {
            bookData = nil
        }
        let retainedBookIDs: [String]?
        if category == nil, let bookData {
            let progressIDs = Set(progressEntries.map(\.bookID))
            retainedBookIDs = Set(bookData.bookmarks.map(\.bookID)
                + bookData.readAloudProgress.map(\.bookID)
                + bookData.bookExtras.map(\.bookID)
                + bookData.annotations.map(\.bookID)
                + bookData.comicProgress.map(\.bookID))
                .subtracting(progressIDs).sorted()
        } else {
            retainedBookIDs = nil
        }

        let localNotes: [BookAnnotationEntry]
        if category == nil, let bookDataStore {
            let ids = localBooks.filter { $0.pendingArchiveRestore != true }.map { LocalBookReadAloudSource.bookID(for: $0) }
            localNotes = try await bookDataStore.export(bookIDs: ids).annotations
        } else {
            localNotes = []
        }

        let package = BackupPackage(
            version: BackupConstants.version,
            exportedAt: Date(),
            category: category,
            sources: sources,
            readingProgress: progressEntries,
            searchHistory: searchHistory,
            settings: settings,
            bookData: bookData,
            localBookAnnotations: localNotes.isEmpty ? nil : localNotes,
            subscriptions: subscriptions.isEmpty ? nil : subscriptions,
            retainedBookIDs: retainedBookIDs
        )

        let validation = Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = forICloud ? [.sortedKeys] : [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(package)
            try Task.checkCancellation()
            // Validate the actual serialized bytes with the same limits as the corresponding restore path.
            _ = try Self.decodeValidatedBackupPackage(
                from: data,
                maximumBytes: forICloud ? ICloudBackupPackage.maximumDataBytes : BackupConstants.maxDataBytes,
                settingLimits: forICloud ? .iCloud : .production
            )
            return data
        }
        let encodedData = try await withTaskCancellationHandler {
            try await validation.value
        } onCancel: {
            validation.cancel()
        }

        let formatter = DateFormatter()
        formatter.dateFormat = BackupConstants.dateFormat
        formatter.locale = Locale(identifier: "en_US_POSIX")

        let categoryPrefix = category.map { "-\($0.fileNameComponent)" } ?? ""
        try await PremiumBackupAccess.requireExport(using: premiumGate)
        return BackupExportArtifact(
            data: encodedData,
            suggestedFilename: "mtsk\(categoryPrefix)-backup-\(formatter.string(from: package.exportedAt)).mtskbackup",
            isEmptyForAutomaticICloudBackup: sources.isEmpty && progressEntries.isEmpty
                && (bookData?.isEmpty ?? true) && subscriptions.isEmpty && localNotes.isEmpty
        )
    }

    func markBackupExported() {
        let now = Date()
        userDefaults.set(now, forKey: BackupConstants.lastBackupAtKey)
        lastBackupAt = now
        actionMessage = String(localized: "备份文件已导出，可保存到 iCloud Drive 或本地文件夹。")
    }

    func loadBookshelfExportItems() async {
        do {
            let entries = try await progressRepository.fetchBookshelf(limit: 10_000)
                .sorted { $0.updatedAt > $1.updatedAt }
            bookshelfExportItems = entries.map {
                BookshelfBatchExportItem(
                    id: $0.bookID,
                    title: $0.bookTitle,
                    author: $0.author,
                    chapterTitle: $0.chapterTitle,
                    updatedAt: $0.updatedAt
                )
            }
            selectedBookshelfExportIDs = Set(bookshelfExportItems.map(\.id))
        } catch {
            actionMessage = String(localized: "读取书架导出列表失败：\(error.localizedDescription)")
        }
    }

    func setBookshelfExportSelection(bookID: String, selected: Bool) {
        if selected {
            selectedBookshelfExportIDs.insert(bookID)
        } else {
            selectedBookshelfExportIDs.remove(bookID)
        }
    }

    func selectAllBookshelfExportItems() {
        selectedBookshelfExportIDs = Set(bookshelfExportItems.map(\.id))
    }

    func clearBookshelfExportSelection() {
        selectedBookshelfExportIDs.removeAll()
    }

    func selectFailedBookshelfExportItems() {
        selectedBookshelfExportIDs = Set(bookshelfBatchExportFailures.map(\.id))
    }

    func cancelBookshelfBatchExport() {
        shouldCancelBookshelfBatchExport = true
        bookshelfExportBookTask?.cancel()
        bookshelfBatchExportProgress = BookshelfBatchExportProgress(
            current: bookshelfBatchExportProgress.current,
            total: bookshelfBatchExportProgress.total,
            title: bookshelfBatchExportProgress.title,
            isCancelling: true
        )
    }

    func exportBookshelfArchiveData(format: ReaderExportFormat) async throws -> BackupExportArtifact {
        try await PremiumBackupAccess.requireExport(using: premiumGate)
        guard let token = beginBackupOperation() else {
            throw ReaderError.storageFailure(String(localized: "导出任务正在处理中，请稍后再试。"))
        }
        shouldCancelBookshelfBatchExport = false
        bookshelfBatchExportFailures = []
        defer {
            bookshelfExportBookTask?.cancel()
            bookshelfExportBookTask = nil
            endBackupOperation(token)
            shouldCancelBookshelfBatchExport = false
            bookshelfBatchExportProgress = .idle
        }

        let allEntries = try await progressRepository.fetchBookshelf(limit: 10_000)
            .sorted { $0.updatedAt > $1.updatedAt }
        let selectedIDs = selectedBookshelfExportIDs
        let entries = selectedIDs.isEmpty ? allEntries : allEntries.filter { selectedIDs.contains($0.bookID) }
        guard !entries.isEmpty else {
            throw ReaderError.storageFailure(String(localized: "请至少选择一本书。"))
        }
        var exportedBooks: [BookExportArchiveEntry] = []
        var failures: [BookshelfBatchExportFailure] = []
        for (index, entry) in entries.enumerated() {
            if shouldCancelBookshelfBatchExport {
                break
            }
            bookshelfBatchExportProgress = BookshelfBatchExportProgress(
                current: index,
                total: entries.count,
                title: entry.bookTitle,
                isCancelling: false
            )
            let bookTask = Task { try await self.exportBook(entry: entry, format: format) }
            bookshelfExportBookTask = bookTask
            defer { bookshelfExportBookTask = nil }
            do {
                let document = try await withTaskCancellationHandler {
                    try await bookTask.value
                } onCancel: {
                    bookTask.cancel()
                }
                exportedBooks.append(
                    BookExportArchiveEntry(
                        filename: document.suggestedFilename,
                        data: document.data
                    )
                )
            } catch is CancellationError {
                if Task.isCancelled { throw CancellationError() }
                break
            } catch {
                if Task.isCancelled { throw CancellationError() }
                if shouldCancelBookshelfBatchExport { break }
                failures.append(
                    BookshelfBatchExportFailure(
                        id: entry.bookID,
                        title: entry.bookTitle,
                        message: error.localizedDescription
                    )
                )
            }
        }
        bookshelfBatchExportFailures = failures
        try Task.checkCancellation()
        guard !exportedBooks.isEmpty else {
            if shouldCancelBookshelfBatchExport {
                throw CancellationError()
            }
            throw ReaderError.storageFailure(String(localized: "没有成功导出的书籍。"))
        }
        bookshelfBatchExportProgress = BookshelfBatchExportProgress(
            current: entries.count,
            total: entries.count,
            title: "",
            isCancelling: shouldCancelBookshelfBatchExport
        )
        let formatter = DateFormatter()
        formatter.dateFormat = BackupConstants.dateFormat
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let artifact = BookExportService.makeArchive(
            entries: exportedBooks,
            suggestedFilename: "mtsk-bookshelf-\(format.fileExtension)-\(formatter.string(from: Date())).zip"
        )
        let cancelSuffix = shouldCancelBookshelfBatchExport ? String(localized: "，已取消未完成的导出") : ""
        actionMessage = failures.isEmpty
            ? String(localized: "批量导出完成：成功 \(exportedBooks.count) 本\(cancelSuffix)。")
            : String(localized: "批量导出完成：成功 \(exportedBooks.count) 本，失败 \(failures.count) 本\(cancelSuffix)。")
        try await PremiumBackupAccess.requireExport(using: premiumGate)
        return BackupExportArtifact(data: artifact.data, suggestedFilename: artifact.suggestedFilename)
    }

    private func logBackup(_ message: String, level: LogLevel = .info) {
        appLogger?.log(message, category: .backup, level: level)
    }

    /// Endpoint host only — never username/password.
    private static func backupHost(of configuration: WebDAVBackupConfiguration) -> String {
        URL(string: configuration.endpoint)?.host ?? "unknown-host"
    }

    @discardableResult
    func uploadBackupToWebDAV(configuration: WebDAVBackupConfiguration) async -> Bool {
        guard let token = beginBackupOperation() else { return false }
        defer { endBackupOperation(token) }

        do {
            let localBooks = try await localBookLibrary?.snapshotForBackup() ?? []
            let artifact = try await exportBackupData(localBooks: localBooks, operationClaim: token)
            let result = try await WebDAVBackupClient().upload(
                data: artifact.data,
                suggestedFilename: artifact.suggestedFilename,
                configuration: configuration
            )
            markBackupExported()
            actionMessage = String(localized: "WebDAV 上传完成：\(result.finalURL.lastPathComponent)")
            let pruned = await pruneOldWebDAVBackups(configuration: configuration, keeping: result.finalURL)
            if pruned > 0 {
                actionMessage = (actionMessage ?? "") + String(localized: "，已清理 \(pruned) 份旧备份")
            }
            recordWebDAVHistory(operation: .upload, success: true, message: actionMessage ?? String(localized: "上传完成"), fileName: result.finalURL.lastPathComponent)
            logBackup("backup upload ok: host=\(Self.backupHost(of: configuration)) file=\(result.finalURL.lastPathComponent) size=\(artifact.data.count) status=\(result.statusCode)")
            return true
        } catch {
            actionMessage = String(localized: "WebDAV 上传失败：\(error.localizedDescription)")
            recordWebDAVHistory(operation: .upload, success: false, message: actionMessage ?? error.localizedDescription, retry: WebDAVRetryItem(kind: .upload, message: error.localizedDescription))
            logBackup("backup upload failed: host=\(Self.backupHost(of: configuration)) error=\(error.localizedDescription)", level: .error)
            return false
        }
    }

    /// 本机为空时是否跳过自动上传：云端已有备份（或列不出来、无法判断）就跳过；
    /// 云端确实一份都没有时照常上传，第一次配置的空设备也能建立起备份。
    static func shouldSkipAutoUploadOfEmptyData(remoteFiles: [WebDAVBackupRemoteFile]?) -> Bool {
        guard let remoteFiles else { return true }
        // 与云端列表同一套识别：.mtskbackup、.json 和 backup*/mtsk-backup* 都算已有备份。
        return remoteFiles.contains(where: \.isLikelyBackup)
    }

    func isLocalBackupDataEmpty() async -> Bool {
        do {
            let sourceCount = try await sourceRepository.fetchSummaries().count
            let progressCount = try await progressRepository.count()
            guard sourceCount == 0, progressCount == 0 else { return false }
            if let localBookLibrary {
                let localBooks = try await localBookLibrary.snapshotForBackup()
                if !localBooks.isEmpty { return false }
            }
            if let bookDataStore {
                let retainedData = try await bookDataStore.exportAllRetainedData(limit: 1)
                if !retainedData.isEmpty { return false }
            }
            return true
        } catch {
            // 读不出本地数据时同样不该自动覆盖云端。
            return true
        }
    }

    static func isAutoUploadedBackupName(_ name: String) -> Bool {
        let lowered = name.lowercased()
        guard lowered.hasPrefix("mtsk-backup-"), lowered.hasSuffix(".mtskbackup") else { return false }
        let stamp = lowered.dropFirst("mtsk-backup-".count).dropLast(".mtskbackup".count)
        return stamp.count == BackupConstants.dateFormat.count && stamp.allSatisfy { $0.isNumber || $0 == "-" || $0 == "_" }
    }

    /// Keeps only the newest `retainCount` app-generated backups. Foreign files
    /// (plain `.json`, other names) are never touched. Failures are non-fatal.
    private func pruneOldWebDAVBackups(configuration: WebDAVBackupConfiguration, keeping latest: URL) async -> Int {
        let stored = userDefaults.integer(forKey: BackupConstants.webDAVRetainCountKey)
        let retain = stored > 0 ? stored : BackupConstants.defaultWebDAVRetainCount
        let client = WebDAVBackupClient()
        guard let files = try? await client.listBackups(configuration: configuration) else { return 0 }
        // 只认 App 自动上传的全量备份名（`mtsk-backup-<时间>.mtskbackup`）：同目录里用户自己留的、
        // 或分类导出的 `.mtskbackup` 不算「旧备份」，不会被清掉。
        let owned = files.filter { Self.isAutoUploadedBackupName($0.name) }
        guard owned.count > retain else { return 0 }
        // Without server timestamps the age order is unknowable; skip rather than risk deleting the newest.
        guard owned.allSatisfy({ $0.modifiedAt != nil }) else { return 0 }
        let sorted = owned.sorted { ($0.modifiedAt ?? .distantPast) > ($1.modifiedAt ?? .distantPast) }
        let stale = sorted.dropFirst(retain).filter { $0.url != latest }
        var removed = 0
        for file in stale {
            do {
                try await client.delete(file: file, configuration: configuration)
                removed += 1
            } catch {
                logBackup("backup prune failed: file=\(file.name) error=\(error.localizedDescription)", level: .error)
            }
        }
        if removed > 0 {
            webDAVRemoteFiles.removeAll { remote in stale.contains { $0.id == remote.id } }
        }
        return removed
    }

    private func exportBook(entry: ReadingProgressEntry, format: ReaderExportFormat) async throws -> ReaderExportDocument {
        let sourceID = entry.locator?.sourceID.nonEmpty ?? entry.bookID.components(separatedBy: "::").first ?? ""
        let detailURL = detailURL(for: entry)
        guard !sourceID.isEmpty, !detailURL.isEmpty else {
            throw ReaderError.storageFailure(String(localized: "缺少书籍来源或详情地址。"))
        }
        let (detail, _) = try await fetchBookDetailUseCase.execute(
            sourceID: sourceID,
            detailURL: detailURL,
            book: [
                "name": entry.bookTitle,
                "author": entry.author,
                "bookUrl": detailURL
            ]
        )
        let chapterListURL = detail.chapterListUrl?.nonEmpty ?? detail.url?.nonEmpty ?? detailURL
        let context = BookExportPreparation.bookContext(
            title: detail.displayTitle, author: detail.author ?? entry.author,
            bookURL: detail.url?.nonEmpty ?? detailURL, tocURL: chapterListURL,
            coverURL: detail.cover ?? entry.coverURL
        )
        try BookExportPreparation.checkCancellation { shouldCancelBookshelfBatchExport }
        let (chapters, _) = try await fetchChapterListUseCase.execute(
            sourceID: sourceID,
            chapterListURL: chapterListURL,
            forceRefresh: false,
            bookContext: context
        )
        let requests = BookExportPreparation.requests(chapters: chapters) { _ in context }
        let exportChapters = try await BookExportPreparation.loadChapters(
            requests: requests, isCancelled: { self.shouldCancelBookshelfBatchExport }
        ) { request in
            try await self.fetchChapterContentUseCase.execute(
                sourceID: request.chapter.sourceID,
                chapterURL: request.chapter.url,
                nextChapterURL: request.nextChapterURL,
                chapterTitle: request.chapter.title,
                bookContext: request.bookContext,
                chapterVariables: request.chapter.ruleVariables,
                prepareDisplayRichText: false
            ).0
        }
        let cover = await fetchCoverData(urlString: detail.cover ?? entry.coverURL)
        try BookExportPreparation.checkCancellation { shouldCancelBookshelfBatchExport }
        return BookExportService.makeDocument(
            format: format,
            bookTitle: detail.displayTitle,
            author: detail.author ?? entry.author,
            chapters: exportChapters,
            coverData: cover?.data,
            coverMediaType: cover?.mimeType
        )
    }

    private func detailURL(for entry: ReadingProgressEntry) -> String {
        if let detail = entry.locator?.bookID.components(separatedBy: "::").dropFirst().joined(separator: "::").nonEmpty {
            return detail
        }
        let parts = entry.bookID.components(separatedBy: "::")
        if parts.count >= 2 {
            return parts.dropFirst().joined(separator: "::")
        }
        return entry.chapterURL
    }

    private func fetchCoverData(urlString: String?) async -> (data: Data, mimeType: String)? {
        guard let raw = urlString?.nonEmpty,
              let url = URL(string: raw) else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard !data.isEmpty, let response = response as? HTTPURLResponse,
                  (200...299).contains(response.statusCode) else { return nil }
            return (data, response.mimeType ?? "image/jpeg")
        } catch {
            return nil
        }
    }

    func refreshWebDAVBackups(configuration: WebDAVBackupConfiguration) async {
        guard !isRefreshingWebDAV else { return }
        isRefreshingWebDAV = true
        defer { isRefreshingWebDAV = false }

        do {
            webDAVRemoteFiles = try await WebDAVBackupClient().listBackups(configuration: configuration)
            actionMessage = webDAVRemoteFiles.isEmpty ? String(localized: "WebDAV 目录里没有备份文件。") : String(localized: "已读取 \(webDAVRemoteFiles.count) 个云端备份。")
            recordWebDAVHistory(operation: .list, success: true, message: actionMessage ?? String(localized: "列表读取完成"))
            logBackup("backup list ok: host=\(Self.backupHost(of: configuration)) count=\(webDAVRemoteFiles.count)")
        } catch {
            actionMessage = String(localized: "WebDAV 列表读取失败：\(error.localizedDescription)")
            recordWebDAVHistory(operation: .list, success: false, message: actionMessage ?? error.localizedDescription, retry: WebDAVRetryItem(kind: .list, message: error.localizedDescription))
            logBackup("backup list failed: host=\(Self.backupHost(of: configuration)) error=\(error.localizedDescription)", level: .error)
        }
    }

    func previewWebDAVBackup(_ file: WebDAVBackupRemoteFile, configuration: WebDAVBackupConfiguration) async {
        guard !isRefreshingWebDAV else { return }
        isRefreshingWebDAV = true
        defer { isRefreshingWebDAV = false }

        do {
            let data = try await WebDAVBackupClient().download(file: file, configuration: configuration)
            webDAVRestorePreview = try await makeRestorePreview(file: file, data: data)
            webDAVRestoreDecisions = [:]
            actionMessage = webDAVRestorePreview?.conflictSummary
            recordWebDAVHistory(operation: .restore, success: true, message: String(localized: "已预览 \(file.name)"), fileName: file.name)
        } catch {
            actionMessage = String(localized: "WebDAV 预览失败：\(error.localizedDescription)")
            recordWebDAVHistory(operation: .restore, success: false, message: actionMessage ?? error.localizedDescription, fileName: file.name, retry: WebDAVRetryItem(kind: .restore, file: file, message: error.localizedDescription))
        }
    }

    func restoreWebDAVBackup(
        _ file: WebDAVBackupRemoteFile,
        configuration: WebDAVBackupConfiguration,
        strategy: BackupRestoreMergeStrategy = .keepNewer
    ) async {
        guard let token = beginBackupOperation() else { return }
        defer { endBackupOperation(token) }

        do {
            let data = try await WebDAVBackupClient().download(file: file, configuration: configuration)
            let package = try Self.decodeValidatedBackupPackage(from: data)
            let localBooks = try await localBookLibrary?.snapshotForBackup() ?? []
            try await restoreICloudBackup(package: package, localBooks: localBooks, strategy: strategy,
                                          recordDecisions: webDAVRestoreDecisions, operationClaim: token)
            recordWebDAVHistory(operation: .restore, success: true, message: String(localized: "已恢复 \(file.name)，策略：\(strategy.title)"), fileName: file.name)
            logBackup("backup restore ok: file=\(file.name) size=\(data.count)")
        } catch {
            actionMessage = String(localized: "WebDAV 恢复失败：\(error.localizedDescription)")
            recordWebDAVHistory(operation: .restore, success: false, message: actionMessage ?? error.localizedDescription, fileName: file.name, retry: WebDAVRetryItem(kind: .restore, file: file, message: error.localizedDescription))
            logBackup("backup restore failed: file=\(file.name) error=\(error.localizedDescription)", level: .error)
        }
    }

    func setWebDAVRestoreDecision(recordKey: String, decision: WebDAVRestoreRecordDecision) {
        if decision == .useGlobal {
            webDAVRestoreDecisions.removeValue(forKey: recordKey)
        } else {
            webDAVRestoreDecisions[recordKey] = decision
        }
    }

    func deleteWebDAVBackup(_ file: WebDAVBackupRemoteFile, configuration: WebDAVBackupConfiguration) async {
        guard let token = beginBackupOperation() else { return }
        defer { endBackupOperation(token) }

        do {
            try await WebDAVBackupClient().delete(file: file, configuration: configuration)
            webDAVRemoteFiles.removeAll { $0.id == file.id }
            actionMessage = String(localized: "已删除远端备份：\(file.name)")
            recordWebDAVHistory(operation: .delete, success: true, message: actionMessage ?? String(localized: "删除完成"), fileName: file.name)
            logBackup("backup delete ok: file=\(file.name)")
        } catch {
            actionMessage = String(localized: "WebDAV 删除失败：\(error.localizedDescription)")
            recordWebDAVHistory(operation: .delete, success: false, message: actionMessage ?? error.localizedDescription, fileName: file.name, retry: WebDAVRetryItem(kind: .delete, file: file, message: error.localizedDescription))
            logBackup("backup delete failed: file=\(file.name) error=\(error.localizedDescription)", level: .error)
        }
    }

    func retryWebDAVOperation(_ item: WebDAVRetryItem, configuration: WebDAVBackupConfiguration) async {
        webDAVRetryQueue.removeAll { $0.id == item.id }
        persistWebDAVRetryQueue()
        switch item.kind {
        case .upload:
            await uploadBackupToWebDAV(configuration: configuration)
        case .list:
            await refreshWebDAVBackups(configuration: configuration)
        case .restore:
            if let file = item.file {
                await restoreWebDAVBackup(file, configuration: configuration)
            }
        case .delete:
            if let file = item.file {
                await deleteWebDAVBackup(file, configuration: configuration)
            }
        }
    }

    /// Returns whether the background task should be reported as completed.
    /// Skipping (disabled, interval not reached, empty local data) counts as
    /// success; only an actual upload failure reports `false`.
    @discardableResult
    func performWebDAVAutoSyncIfNeeded(
        configuration: WebDAVBackupConfiguration,
        enabled: Bool,
        intervalHours: Int
    ) async -> Bool {
        guard enabled else { return true }
        // Disabled is an intentional skip. Broken configuration and contention
        // are not success: ask BGTaskScheduler to retry instead of advancing
        // the auto-sync interval as if a snapshot were uploaded.
        guard !BackgroundBackupTaskPolicy.shouldRetryWebDAV(automaticEnabled: true,
                                                            configurationIsUsable: configuration.isUsable,
                                                            busy: isSyncingBackup) else { return false }
        do { try await PremiumBackupAccess.requireExport(using: premiumGate) }
        catch { actionMessage = String(localized: "WebDAV 自动备份未执行：\(error.localizedDescription)"); return true }
        let interval = TimeInterval(WebDAVAutoSyncPolicy.normalizedIntervalHours(intervalHours)) * 3600
        let timestampKey = WebDAVCredentialStore.autoSyncTimestampKey(endpoint: configuration.endpoint,
                                                                        username: configuration.username)
        let lastTimestamp = userDefaults.double(forKey: timestampKey)
        if lastTimestamp > 0, Date().timeIntervalSince1970 - lastTimestamp < interval {
            return true
        }
        // 新装/重置后的空数据不能自动传上去：它会排在恢复列表第一位，
        // 再按保留份数清理几轮，云端原来的正常备份就被挤掉了。
        if await isLocalBackupDataEmpty() {
            let remoteFiles = try? await WebDAVBackupClient().listBackups(configuration: configuration)
            if Self.shouldSkipAutoUploadOfEmptyData(remoteFiles: remoteFiles) {
                actionMessage = String(localized: "本机还没有书源和阅读记录，已跳过自动备份，避免覆盖云端已有备份。可先从云端恢复。")
                logBackup("backup auto upload skipped: local data empty, remote listing=\(remoteFiles.map { "\($0.count)" } ?? "unavailable")")
                return true
            }
        }
        let previousBackupDate = lastBackupAt
        let succeeded = await uploadBackupToWebDAV(configuration: configuration)
        if lastBackupAt != previousBackupDate {
            userDefaults.set(Date().timeIntervalSince1970, forKey: timestampKey)
        }
        return succeeded
    }

    func restoreICloudBackup(package: BackupPackage, localBooks: [LocalBook] = [],
                             strategy: BackupRestoreMergeStrategy = .keepNewer,
                             recordDecisions: [String: WebDAVRestoreRecordDecision] = [:],
                             operationClaim: UUID? = nil) async throws {
        let ownedToken: UUID?
        if let operationClaim {
            guard backupOperationCoordinator.owns(operationClaim) else { throw ICloudBackupError.busy }
            ownedToken = nil
        } else {
            guard let token = beginBackupOperation() else { throw ICloudBackupError.busy }
            ownedToken = token
        }
        defer { if let ownedToken { endBackupOperation(ownedToken) } }
        let package = try await restoreValidatedBackupPackage(package, strategy: strategy, recordDecisions: recordDecisions)
        // Notes have their own modification dates. A newer reading position must not suppress them.
        if let bookDataStore {
            let annotatedIDs = Set((package.bookData?.annotations ?? []).map(\.bookID))
            let onlineIDs = annotatedIDs.intersection(package.readingProgress.map(\.bookID))
            let existing = try await progressRepository.progressDates(for: Array(onlineIDs))
            let localIDs = Set(localBooks.filter { $0.pendingArchiveRestore != true }
                .map { LocalBookReadAloudSource.bookID(for: $0) })
            let notes = (package.bookData?.annotations ?? []) + (package.localBookAnnotations ?? [])
            try await bookDataStore.restore(BackupBookData(annotations: notes),
                                            accepted: localIDs.union(existing.keys)) { _ in false }
        }
    }

    func restoreBackup(from data: Data, expectedCategory: BackupContentCategory? = nil) async {
        guard let token = beginBackupOperation() else { return }
        defer { endBackupOperation(token) }

        do {
            let package = try Self.decodeValidatedBackupPackage(from: data)
            if let expectedCategory {
                guard package.category == expectedCategory else {
                    throw ReaderError.storageFailure(String(localized: "所选文件不是“\(expectedCategory.title)”分类备份。"))
                }
            }
            let localBooks = try await localBookLibrary?.snapshotForBackup() ?? []
            try await restoreICloudBackup(package: package, localBooks: localBooks, strategy: .keepNewer,
                                          operationClaim: token)
        } catch {
            actionMessage = String(localized: "恢复失败：\(error.localizedDescription)")
        }
    }

    func dismissMessage() {
        actionMessage = nil
    }

    private func beginBackupOperation() -> UUID? {
        guard !isSyncingBackup, let token = backupOperationCoordinator.acquire() else { return nil }
        backupOperationToken = token
        isSyncingBackup = true
        return token
    }

    private func endBackupOperation(_ token: UUID) {
        guard backupOperationToken == token else { return }
        backupOperationToken = nil
        isSyncingBackup = false
        backupOperationCoordinator.release(token)
    }

    private func makeRestorePreview(file: WebDAVBackupRemoteFile, data: Data) async throws -> WebDAVRestorePreview {
        let package = try Self.decodeValidatedBackupPackage(from: data)
        let localSources = try await sourceRepository.fetchAllForBackup()
        let aliases = Dictionary(uniqueKeysWithValues: package.sources.map { source in
            (source.alias, BackupRestoreIdentityMap.matchingSource(source, in: localSources)?.alias ?? source.alias)
        })
        let identityMap = BackupRestoreIdentityMap(aliases: aliases)
        let localByID = try await progressRepository.progressDates(for: package.readingProgress.map { identityMap.reference($0.bookID) })
        var localNewer = 0
        var remoteNewer = 0
        var onlyRemote = 0
        var sameOrOlderRemote = 0
        var details: [WebDAVRestoreConflictDetail] = []
        for source in package.sources {
            guard let local = BackupRestoreIdentityMap.matchingSource(source, in: localSources) else {
                details.append(
                    WebDAVRestoreConflictDetail(
                        recordID: source.alias,
                        recordKind: .source,
                        title: source.source.sourceName,
                        localUpdatedAt: nil,
                        remoteUpdatedAt: source.updatedAt,
                        kind: .onlyRemote
                    )
                )
                continue
            }
            if local.updatedAt > source.updatedAt {
                details.append(
                    WebDAVRestoreConflictDetail(
                        recordID: source.alias,
                        recordKind: .source,
                        title: source.source.sourceName,
                        localUpdatedAt: local.updatedAt,
                        remoteUpdatedAt: source.updatedAt,
                        kind: .localNewer
                    )
                )
            } else if source.updatedAt > local.updatedAt {
                details.append(
                    WebDAVRestoreConflictDetail(
                        recordID: source.alias,
                        recordKind: .source,
                        title: source.source.sourceName,
                        localUpdatedAt: local.updatedAt,
                        remoteUpdatedAt: source.updatedAt,
                        kind: .remoteNewer
                    )
                )
            }
        }
        for entry in package.readingProgress {
            guard let local = localByID[identityMap.reference(entry.bookID)] else {
                onlyRemote += 1
                details.append(
                    WebDAVRestoreConflictDetail(
                        recordID: entry.bookID,
                        recordKind: .bookshelf,
                        title: entry.bookTitle,
                        author: entry.author,
                        localUpdatedAt: nil,
                        remoteUpdatedAt: entry.updatedAt,
                        kind: .onlyRemote
                    )
                )
                continue
            }
            if local > entry.updatedAt {
                localNewer += 1
                details.append(
                    WebDAVRestoreConflictDetail(
                        recordID: entry.bookID,
                        recordKind: .bookshelf,
                        title: entry.bookTitle,
                        author: entry.author,
                        localUpdatedAt: local,
                        remoteUpdatedAt: entry.updatedAt,
                        kind: .localNewer
                    )
                )
            } else if entry.updatedAt > local {
                remoteNewer += 1
                details.append(
                    WebDAVRestoreConflictDetail(
                        recordID: entry.bookID,
                        recordKind: .bookshelf,
                        title: entry.bookTitle,
                        author: entry.author,
                        localUpdatedAt: local,
                        remoteUpdatedAt: entry.updatedAt,
                        kind: .remoteNewer
                    )
                )
            } else {
                sameOrOlderRemote += 1
            }
        }
        return WebDAVRestorePreview(
            file: file,
            sourceCount: package.sources.count,
            remoteProgressCount: package.readingProgress.count,
            localNewerCount: localNewer,
            remoteNewerCount: remoteNewer,
            onlyRemoteCount: onlyRemote,
            sameOrOlderRemoteCount: sameOrOlderRemote,
            conflictDetails: details.sorted { lhs, rhs in
                if lhs.recordKind != rhs.recordKind {
                    return lhs.recordKind.title.localizedStandardCompare(rhs.recordKind.title) == .orderedAscending
                }
                if lhs.kind != rhs.kind {
                    return lhs.kind.title.localizedStandardCompare(rhs.kind.title) == .orderedAscending
                }
                return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        )
    }

    private struct SourceRestoreMapping {
        let package: BackupPackage
        let decisions: [String: WebDAVRestoreRecordDecision]
        let aliases: [String: String]
        let written: Int
        let skipped: Int
    }

    /// Match and mutate each source under the repository's identity gate. In particular, a backup
    /// alias is never allowed to replace another local source or rename the source under a local shelf.
    private func restoreSourcesAndMap(_ package: BackupPackage, strategy: BackupRestoreMergeStrategy,
                                     recordDecisions: [String: WebDAVRestoreRecordDecision]) async throws -> SourceRestoreMapping {
        // Validate the local group definition before any mutation, rather than after a half restore.
        if let groups = package.settings.first(where: { $0.key == BookshelfCustomGroups.storageKey }) {
            _ = try BookshelfCustomGroups.mergingBackup(groups.value,
                into: userDefaults.string(forKey: BookshelfCustomGroups.storageKey) ?? "")
        }
        var aliases: [String: String] = [:]
        var written = 0
        for source in package.sources {
            let policy: SourceRestorePolicy
            switch recordDecisions["source::\(source.alias)"] ?? .useGlobal {
            case .useRemote: policy = .remoteWins
            case .keepLocal, .skip: policy = .skip
            case .useGlobal:
                switch strategy {
                case .keepNewer: policy = .keepNewer
                case .localWins: policy = .localWins
                case .remoteWins: policy = .remoteWins
                }
            }
            let result = try await sourceRepository.restoreSourcePreservingIdentity(source, policy: policy)
            aliases[source.alias] = result.alias
            if result.didWrite { written += 1 }
        }
        let map = BackupRestoreIdentityMap(aliases: aliases)
        return SourceRestoreMapping(package: try map.package(package), decisions: try map.decisions(recordDecisions),
            aliases: aliases, written: written, skipped: package.sources.count - written)
    }

    @discardableResult
    private func restoreCategoryPackage(
        _ package: BackupPackage,
        category: BackupContentCategory,
        strategy: BackupRestoreMergeStrategy,
        recordDecisions: [String: WebDAVRestoreRecordDecision]
    ) async throws -> BackupPackage {
        let sourceRestore = try await restoreSourcesAndMap(package, strategy: strategy, recordDecisions: recordDecisions)
        let package = sourceRestore.package
        let recordDecisions = sourceRestore.decisions
        var restoredCount = 0
        var skippedCount = 0

        switch category {
        case .sources:
            restoredCount = sourceRestore.written
            skippedCount = sourceRestore.skipped
        case .bookshelf, .readingHistory:
            var restoredBookIDs = Set<String>()
            let localByID = try await progressRepository.progressDates(for: package.readingProgress.map(\.bookID))
            for entry in package.readingProgress {
                let keyPrefix = category == .bookshelf ? "bookshelf" : "readingHistory"
                if shouldSkipRestore(
                    decision: recordDecisions["\(keyPrefix)::\(entry.bookID)"],
                    strategy: strategy,
                    localUpdatedAt: localByID[entry.bookID],
                    remoteUpdatedAt: entry.updatedAt
                ) {
                    skippedCount += 1
                    continue
                }
                try await saveRestoredProgress(entry, decision: recordDecisions["\(keyPrefix)::\(entry.bookID)"], strategy: strategy)
                restoredBookIDs.insert(entry.bookID)
                restoredCount += 1
            }
            if category == .bookshelf {
                try await restoreBookData(package, restoredBookIDs: restoredBookIDs, keyPrefix: "bookshelf",
                                          strategy: strategy, recordDecisions: recordDecisions)
            }
            if category == .readingHistory {
                for keyword in package.searchHistory.reversed() {
                    saveSearchHistoryUseCase.save(keyword: keyword)
                }
            }
        }

        await loadSummary()
        if category != .sources { NotificationCenter.default.post(name: .bookshelfDidChange, object: nil) }
        let restored = category == .readingHistory
            ? String(localized: "已恢复\(category.title)：\(restoredCount) 条记录")
            : String(localized: "已恢复\(category.title)：\(restoredCount) 项")
        let skipped: String
        if skippedCount == 0 {
            skipped = ""
        } else if category == .readingHistory {
            skipped = String(localized: "，按“\(strategy.title)”跳过 \(skippedCount) 条记录")
        } else {
            skipped = String(localized: "，按“\(strategy.title)”跳过 \(skippedCount) 项")
        }
        actionMessage = restored + skipped + String(localized: "。", comment: "Sentence terminator")
        return package
    }

    @discardableResult
    private func restoreValidatedBackupPackage(
        _ package: BackupPackage,
        strategy: BackupRestoreMergeStrategy,
        recordDecisions: [String: WebDAVRestoreRecordDecision] = [:]
    ) async throws -> BackupPackage {
        if let category = package.category {
            return try await restoreCategoryPackage(
                package,
                category: category,
                strategy: strategy,
                recordDecisions: recordDecisions
            )
        }

        let incomingSubscriptions = package.subscriptions ?? []
        let sourceRestore = try await restoreSourcesAndMap(package, strategy: strategy, recordDecisions: recordDecisions)
        let package = sourceRestore.package
        let recordDecisions = sourceRestore.decisions
        let restoredSourceCount = sourceRestore.written
        let skippedSourceCount = sourceRestore.skipped
        let subscriptionRestore = try await sourceRepository.restoreSourceSubscriptions(
            incomingSubscriptions,
            aliases: sourceRestore.aliases
        )

        let localProgressByID = try await progressRepository.progressDates(for: package.readingProgress.map(\.bookID))
        var restoredProgressCount = 0
        var restoredBookIDs = Set<String>()
        var skippedNewerLocalProgressCount = 0
        for entry in package.readingProgress {
            let local = localProgressByID[entry.bookID]
            let recordKey = "bookshelf::\(entry.bookID)"
            if shouldSkipRestore(
                decision: recordDecisions[recordKey],
                strategy: strategy,
                localUpdatedAt: local,
                remoteUpdatedAt: entry.updatedAt
            ) {
                skippedNewerLocalProgressCount += 1
                continue
            }
            try await saveRestoredProgress(entry, decision: recordDecisions[recordKey], strategy: strategy)
            restoredBookIDs.insert(entry.bookID)
            restoredProgressCount += 1
        }

        try await restoreBookData(package, restoredBookIDs: restoredBookIDs.union(package.retainedBookIDs ?? []), keyPrefix: "bookshelf",
                                  strategy: strategy, recordDecisions: recordDecisions)

        saveSearchHistoryUseCase.clear()
        for keyword in package.searchHistory.reversed() {
            saveSearchHistoryUseCase.save(keyword: keyword)
        }

        try applyBackupSettings(package.settings)
        await loadSummary()
        // 首页书架只在收到这个通知时重载；不发的话恢复的书要下拉或重启才出现。
        NotificationCenter.default.post(name: .bookshelfDidChange, object: nil)
        var message: String
        if skippedNewerLocalProgressCount > 0 || skippedSourceCount > 0 {
            message = String(localized: "恢复完成：已合并 \(restoredSourceCount) 个书源、\(restoredProgressCount) 条书架记录，按“\(strategy.title)”策略跳过 \(skippedSourceCount) 个书源、\(skippedNewerLocalProgressCount) 条书架记录。")
        } else {
            message = String(localized: "恢复完成：已合并 \(restoredSourceCount) 个书源、\(restoredProgressCount) 条书架记录，策略：\(strategy.title)。")
        }
        if subscriptionRestore.skippedBindings > 0 {
            message += String(localized: " 另有 \(subscriptionRestore.skippedBindings) 个订阅绑定与本地冲突，已跳过。")
        }
        actionMessage = message
        logBackup("backup subscription restore: feeds=\(subscriptionRestore.restoredFeeds) files=\(subscriptionRestore.restoredFiles) bindings=\(subscriptionRestore.restoredBindings) skipped=\(subscriptionRestore.skippedBindings)")
        return package
    }

    func decodeValidatedICloudBackup(from data: Data) throws -> BackupPackage {
        try Self.decodeValidatedBackupPackage(
            from: data, maximumBytes: ICloudBackupPackage.maximumDataBytes, settingLimits: .iCloud
        )
    }

    /// Pure decode + business validation for off-main-actor restore work.
    /// Keeps size, JSON, settings, source, and integrity checks identical to the MainActor path.
    nonisolated static func decodeValidatedICloudBackupOffMainActor(from data: Data) throws -> BackupPackage {
        try decodeValidatedBackupPackage(
            from: data, maximumBytes: ICloudBackupPackage.maximumDataBytes, settingLimits: .iCloud
        )
    }

    private nonisolated static func decodeValidatedBackupPackage(
        from data: Data,
        maximumBytes: Int = BackupConstants.maxDataBytes,
        settingLimits: BackupSettingValidationLimits = .production
    ) throws -> BackupPackage {
        guard data.count <= maximumBytes else {
            let limit = maximumBytes / (1024 * 1024)
            throw ReaderError.storageFailure(String(localized: "备份数据超过 \(limit) MB。"))
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(BackupPackage.self, from: data)
            .validated(environment: .current, settingLimits: settingLimits)
    }

    private func restoreBookData(
        _ package: BackupPackage,
        restoredBookIDs: Set<String>,
        keyPrefix: String,
        strategy: BackupRestoreMergeStrategy,
        recordDecisions: [String: WebDAVRestoreRecordDecision]
    ) async throws {
        guard let bookDataStore, let bookData = package.bookData, !bookData.isEmpty else { return }
        try await bookDataStore.restore(bookData, accepted: restoredBookIDs) { bookID in
            switch recordDecisions["\(keyPrefix)::\(bookID)"] ?? .useGlobal {
            case .useRemote: return true
            case .useGlobal: return strategy == .remoteWins
            case .keepLocal, .skip: return false
            }
        }
    }

    /// 用户选了以备份为准（单条「用远端」或全局「远端优先」）时覆盖写；
    /// 普通 `save` 会被「只接受不更旧的进度」守卫静默丢掉较旧的备份记录，却仍计入「已恢复」。
    private func saveRestoredProgress(
        _ entry: ReadingProgressEntry,
        decision: WebDAVRestoreRecordDecision?,
        strategy: BackupRestoreMergeStrategy
    ) async throws {
        let remoteWins: Bool
        switch decision ?? .useGlobal {
        case .useRemote: remoteWins = true
        case .useGlobal: remoteWins = strategy == .remoteWins
        case .keepLocal, .skip: remoteWins = false
        }
        if remoteWins {
            try await progressRepository.saveReplacingNewer(entry)
        } else {
            try await progressRepository.save(entry)
        }
    }

    private func shouldSkipRestore(
        decision: WebDAVRestoreRecordDecision?,
        strategy: BackupRestoreMergeStrategy,
        localUpdatedAt: Date?,
        remoteUpdatedAt: Date
    ) -> Bool {
        switch decision ?? .useGlobal {
        case .useRemote:
            return false
        case .keepLocal, .skip:
            return true
        case .useGlobal:
            switch strategy {
            case .keepNewer:
                return localUpdatedAt.map { $0 > remoteUpdatedAt } ?? false
            case .remoteWins:
                return false
            case .localWins:
                return localUpdatedAt != nil
            }
        }
    }

    private func runClearingTask(
        successMessage: String,
        work: @escaping () async throws -> Void
    ) async {
        guard !isClearing else { return }
        isClearing = true
        defer { isClearing = false }

        do {
            try await work()
            await loadSummary()
            actionMessage = successMessage
        } catch {
            actionMessage = String(localized: "操作失败：\(error.localizedDescription)")
        }
    }

    private func loadWebDAVSyncState() {
        webDAVSyncHistory = decodeStored([WebDAVSyncHistoryEntry].self, key: BackupConstants.webDAVHistoryKey) ?? []
        webDAVRetryQueue = decodeStored([WebDAVRetryItem].self, key: BackupConstants.webDAVRetryQueueKey) ?? []
    }

    private func recordWebDAVHistory(
        operation: WebDAVRetryKind,
        success: Bool,
        message: String,
        fileName: String? = nil,
        retry: WebDAVRetryItem? = nil
    ) {
        let entry = WebDAVSyncHistoryEntry(
            operation: operation,
            success: success,
            message: message,
            fileName: fileName
        )
        webDAVSyncHistory.insert(entry, at: 0)
        webDAVSyncHistory = Array(webDAVSyncHistory.prefix(50))
        encodeStored(webDAVSyncHistory, key: BackupConstants.webDAVHistoryKey)
        if let retry {
            webDAVRetryQueue.removeAll { existing in
                existing.kind == retry.kind && existing.file?.id == retry.file?.id
            }
            webDAVRetryQueue.insert(retry, at: 0)
            webDAVRetryQueue = Array(webDAVRetryQueue.prefix(20))
            persistWebDAVRetryQueue()
        }
    }

    private func persistWebDAVRetryQueue() {
        encodeStored(webDAVRetryQueue, key: BackupConstants.webDAVRetryQueueKey)
    }

    private func encodeStored<T: Encodable>(_ value: T, key: String) {
        guard let data = try? JSONEncoder.webDAVStateEncoder.encode(value) else { return }
        userDefaults.set(data, forKey: key)
    }

    private func decodeStored<T: Decodable>(_ type: T.Type, key: String) -> T? {
        guard let data = userDefaults.data(forKey: key) else { return nil }
        return try? JSONDecoder.webDAVStateDecoder.decode(type, from: data)
    }

    private func collectBackupSettings() -> [BackupSettingRecord] {
        let settings: [BackupSettingRecord] = BackupConstants.settingKinds.compactMap { entry in
            let key = entry.key
            let kind = entry.value
            guard let object = userDefaults.object(forKey: key) else { return nil }

            switch kind {
            case .string:
                guard let value = object as? String else { return nil }
                return BackupSettingRecord(key: key, kind: kind, value: value)
            case .bool:
                let value = (object as? Bool) ?? ((object as? NSNumber)?.boolValue)
                guard let value else { return nil }
                return BackupSettingRecord(key: key, kind: kind, value: value ? "true" : "false")
            case .int:
                let value = (object as? Int) ?? ((object as? NSNumber)?.intValue)
                guard let value else { return nil }
                return BackupSettingRecord(key: key, kind: kind, value: String(value))
            case .double:
                let value = (object as? Double) ?? ((object as? NSNumber)?.doubleValue)
                guard let value else { return nil }
                return BackupSettingRecord(key: key, kind: kind, value: String(value))
            case .stringArray:
                guard let value = object as? [String],
                      let data = try? JSONEncoder().encode(value),
                      let json = String(data: data, encoding: .utf8) else {
                    return nil
                }
                return BackupSettingRecord(key: key, kind: kind, value: json)
            }
        }
        return settings.sorted { $0.key < $1.key }
    }

    private func applyBackupSettings(_ settings: [BackupSettingRecord]) throws {
        let savedReaderThemeIndex = settings.first(where: { $0.key == "reader.theme.index" }).flatMap { Int($0.value) }
        for item in settings {
            switch item.kind {
            case .string:
                let value = item.key == BookshelfCustomGroups.storageKey
                    ? try BookshelfCustomGroups.mergingBackup(item.value, into: userDefaults.string(forKey: item.key) ?? "")
                    : item.value
                userDefaults.set(value, forKey: item.key)
            case .bool:
                userDefaults.set(item.value == "true", forKey: item.key)
            case .int:
                if let value = Int(item.value) {
                    userDefaults.set(value, forKey: item.key)
                }
            case .double:
                if let value = Double(item.value) {
                    userDefaults.set(value, forKey: item.key)
                }
            case .stringArray:
                if let data = item.value.data(using: .utf8),
                   let value = try? JSONDecoder().decode([String].self, from: data) {
                    userDefaults.set(value, forKey: item.key)
                }
            }
        }
        if let themeID = userDefaults.string(forKey: AppSkinStore.themeDefaultsKey) {
            try? skinStore?.apply(themeID: themeID)
            if let savedReaderThemeIndex {
                userDefaults.set(savedReaderThemeIndex, forKey: "reader.theme.index")
            }
        } else if let savedReaderThemeIndex, (13...19).contains(savedReaderThemeIndex) {
            // Older full backups did not contain app.theme. The dengxia paper
            // indexes (13...19) are a safe fallback for that legacy format.
            try? skinStore?.apply(themeID: AppTheme.dengxiaID)
        }
    }
}

private extension JSONEncoder {
    static var webDAVStateEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}

private extension JSONDecoder {
    static var webDAVStateDecoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private extension String {
    var nonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
