import Foundation

enum ChapterCatalogState: String, Codable, Sendable, Equatable {
    case prefix
    case loading
    case complete
    case truncated
    case failed

    var mayHaveMoreChapters: Bool { self != .complete }
}

/// One immutable projection per catalog replacement. Identity deliberately uses
/// ChapterItem.id verbatim: source/book scope, URL options and volume rows survive.
struct ChapterCatalogSnapshot: Sendable {
    struct Row: Sendable {
        let offset: Int
        let id: String
        let displayTitle: String
        let numberSearchText: String
    }

    private(set) var generation: UUID
    let chapters: [ChapterItem]
    let state: ChapterCatalogState
    private(set) var rows: [Row]
    private(set) var hasFilteredTitles = false
    let firstOffsetByID: [String: Int]
    let chapterIDsBySource: [String: [String]]
    private let firstOffsetByURL: [String: Int]
    private let firstOffsetByTitle: [String: Int]
    private let canonicalPromotion: String?
    let forwardOffsets: [Int]
    let reverseOffsets: [Int]

    init(chapters: [ChapterItem], state: ChapterCatalogState = .complete) {
        let start = ProcessInfo.processInfo.systemUptime
        self = try! Self(chapters: chapters, state: state, checkCancellation: {})
        // 同步版会在调用方线程上建（打开阅读器时是主线程）：长目录记一笔，真机上看它占了多久。
        if chapters.count >= 500 {
            PerfTrace.mark("catalog.snapshotSync", "ms=\(PerfTrace.elapsedMs(since: start)) chapters=\(chapters.count) main=\(Thread.isMainThread)")
        }
    }

    private init(chapters: [ChapterItem], state: ChapterCatalogState = .complete,
                 checkCancellation: () throws -> Void) throws {
        generation = UUID()
        self.chapters = chapters
        self.state = state
        var rows: [Row] = []
        var ids: [String: Int] = [:]
        var urls: [String: Int] = [:]
        var titles: [String: Int] = [:]
        var idsBySource: [String: [String]] = [:]
        rows.reserveCapacity(chapters.count)
        ids.reserveCapacity(chapters.count)
        urls.reserveCapacity(chapters.count)
        titles.reserveCapacity(chapters.count)
        for (offset, chapter) in chapters.enumerated() {
            if offset.isMultiple(of: 128) { try checkCancellation() }
            let id = chapter.id
            let url = normalizedChapterURLMatchText(chapter.url)
            if ids[id] == nil { ids[id] = offset }
            if urls[url] == nil { urls[url] = offset }
            if titles[chapter.title] == nil { titles[chapter.title] = offset }
            idsBySource[chapter.sourceID, default: []].append(id)
            rows.append(Row(offset: offset, id: id, displayTitle: Self.displayTitle(chapter.title), numberSearchText: "\(chapter.index + 1)"))
        }
        self.rows = rows
        firstOffsetByID = ids
        firstOffsetByURL = urls
        firstOffsetByTitle = titles
        chapterIDsBySource = idsBySource
        canonicalPromotion = try ChapterListURLResolver.promotedURL(chapters: chapters, contentURLKeys: Set(urls.keys.filter { !$0.isEmpty }), checkCancellation: checkCancellation)
        forwardOffsets = Array(chapters.indices)
        reverseOffsets = Array(chapters.indices.reversed())
    }

    static func prepare(chapters: [ChapterItem]) async throws -> Self {
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let snapshot = try Self(chapters: chapters, state: .complete, checkCancellation: { try Task.checkCancellation() })
            try Task.checkCancellation()
            return snapshot
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func applyingTitleFilter(_ filter: ReaderContentFilter) async throws -> Self {
        guard filter.hasTitleRules else { return self }
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated) {
            var timedOut: Set<UUID> = []
            let projectedRows = try rows.map { row in
                try Task.checkCancellation()
                let filtered = filter.applyToTitle(chapters[row.offset].title, skippingTimedOut: &timedOut)
                return Row(offset: row.offset, id: row.id, displayTitle: Self.displayTitle(filtered),
                           numberSearchText: row.numberSearchText)
            }
            // Only the display projection changes. URLs, offsets and progress
            // matching still address the canonical chapter records.
            var result = self
            result.generation = UUID()
            result.rows = projectedRows
            result.hasFilteredTitles = true
            return result
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func resolvedChapterListURL(requestedURL: String) -> String {
        canonicalPromotion ?? requestedURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The immutable snapshot retains its Array storage. Comparing live buffers
    /// only within both scoped accesses is an O(1) reuse check; a different
    /// allocation simply rebuilds the projection, even if its values are equal.
    func sharesChapterStorage(with other: [ChapterItem]) -> Bool {
        guard chapters.count == other.count else { return false }
        return chapters.withUnsafeBufferPointer { stored in
            other.withUnsafeBufferPointer { supplied in stored.baseAddress == supplied.baseAddress }
        }
    }

    /// Preserve `chapters.first { normalizedURL == progressURL || title == progressTitle }`.
    /// A title match earlier in the array must win over a later URL match.
    /// Pass `includingEmptyURL: false` so volume headers or placeholders with `url == ""`
    /// never hijack title-based relocation.
    func firstProgressMatch(url: String?, title: String, includingEmptyURL: Bool = true) -> ChapterItem? {
        let urlKey = normalizedChapterURLMatchText(url)
        let urlOffset = (!includingEmptyURL && urlKey.isEmpty) ? nil : firstOffsetByURL[urlKey]
        let titleOffset = (!includingEmptyURL && title.isEmpty) ? nil : firstOffsetByTitle[title]
        let offset: Int?
        if let urlOffset, let titleOffset { offset = min(urlOffset, titleOffset) }
        else { offset = urlOffset ?? titleOffset }
        return offset.map { chapters[$0] }
    }

    func firstURLMatch(_ url: String?, includingEmpty: Bool = false) -> ChapterItem? {
        let key = normalizedChapterURLMatchText(url)
        guard includingEmpty || !key.isEmpty, let offset = firstOffsetByURL[key] else { return nil }
        return chapters[offset]
    }

    func displayOffsets(keyword: String, reversed: Bool) -> [Int] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return reversed ? reverseOffsets : forwardOffsets }
        let offsets = forwardOffsets.filter {
            chapters[$0].title.localizedCaseInsensitiveContains(trimmed)
                || (hasFilteredTitles && rows[$0].displayTitle.localizedCaseInsensitiveContains(trimmed))
                || rows[$0].numberSearchText.contains(trimmed)
        }
        return reversed ? Array(offsets.reversed()) : offsets
    }

    private static let leadingNumber = try! NSRegularExpression(pattern: #"^\d+\s*[\.\、,，]\s*"#)

    static func displayTitle(_ title: String) -> String {
        let original = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let match = leadingNumber.firstMatch(in: original, range: NSRange(original.startIndex..., in: original)),
           let range = Range(match.range, in: original) {
            let stripped = String(original[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty { return stripped }
        }
        return original
    }
}

enum ReaderCatalogOrder {
    static func normalize(_ chapters: [ChapterItem]) -> [ChapterItem] {
        let ordered = ChapterListOrderNormalizer.normalize(chapters)
        guard ordered.count >= 5,
              let introduction = ordered.last,
              hasChapterNumber(0, title: introduction.title),
              ordered.prefix(4).enumerated().allSatisfy({ hasChapterNumber($0.offset + 1, title: $0.element.title) }),
              !ordered.contains(where: \.isVolume),
              !ordered.dropLast().contains(where: { hasChapterNumber(0, title: $0.title) })
        else { return ordered }

        // An explicit chapter zero is the introduction to this numbered catalog.
        // Repair existing cached orders too, keeping URL identity and parsed rule data.
        return ([introduction] + ordered.dropLast()).enumerated().map { index, chapter in
            ChapterItem(sourceID: chapter.sourceID, title: chapter.title, url: chapter.url, baseUrl: chapter.baseUrl,
                        detailUrl: chapter.detailUrl, bookUrl: chapter.bookUrl, index: index,
                        isVolume: chapter.isVolume, updateTime: chapter.updateTime, ruleVariables: chapter.ruleVariables)
        }
    }

    private static func hasChapterNumber(_ number: Int, title: String) -> Bool {
        let chapter = ChapterCatalogSnapshot.displayTitle(title).precomposedStringWithCompatibilityMapping
        let ordinal = number == 0 ? "[0零〇]" : "\(number)"
        return chapter.range(of: #"^第\s*"# + ordinal + #"\s*[章回话話节節]"#,
                             options: .regularExpression) != nil
    }
}
