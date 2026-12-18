import Foundation

/// The logical stage currently executing a Legado source action.
///
/// The raw action identifier is kept separately because source definitions can
/// contain custom action names (especially for discovery and review actions).
enum SourceExecutionStage: String, Codable, CaseIterable, Hashable, Sendable {
    case search
    case bookWorld
    case detail
    case chapterList
    case chapterContent
    case chapterReviews
    case login
    case cover
    case other

    init(actionID: String) {
        let normalized = actionID
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if normalized.hasPrefix("search") {
            self = .search
        } else if normalized.hasPrefix("bookworld") || normalized.hasPrefix("explore") {
            self = .bookWorld
        } else if normalized.hasPrefix("detail") || normalized.hasPrefix("bookinfo") {
            self = .detail
        } else if normalized.hasPrefix("chapterlist") || normalized.hasPrefix("toc") {
            self = .chapterList
        } else if normalized.hasPrefix("chaptercontent") || normalized.hasPrefix("content") {
            self = .chapterContent
        } else if normalized.hasPrefix("chapterreview") || normalized.hasPrefix("review") {
            self = .chapterReviews
        } else if normalized.hasPrefix("login") {
            self = .login
        } else if normalized.hasPrefix("cover") {
            self = .cover
        } else {
            self = .other
        }
    }
}

/// Capabilities required by a source action. This is intentionally a value
/// type so the UI and the source check pipeline can inspect requirements before executing
/// untrusted source JavaScript or opening a WebView.
enum SourceRuntimeCapability: String, Codable, CaseIterable, Hashable, Sendable {
    case http
    case javaScript
    case crypto
    case webView
    case login
    case interactiveVerification
}

/// Immutable context shared by request construction, parsing and diagnostics.
///
/// It is deliberately independent from SwiftUI and keeps the original
/// LegadoBookSource alongside normalized runtime values. This prevents a
/// lossy normalized action from becoming the only source of truth.
struct SourceExecutionContext: Codable, Hashable, Sendable {
    let sourceID: String
    let source: LegadoBookSource
    let stage: SourceExecutionStage
    let actionID: String
    let key: String?
    let page: Int
    let baseURL: String
    let responseURL: String?
    let book: [String: String]
    let chapter: [String: String]
    let filters: [String: String]
    let extras: [String: String]
    let capabilities: Set<SourceRuntimeCapability>

    init(
        sourceID: String,
        source: LegadoBookSource,
        actionID: String,
        key: String? = nil,
        page: Int = 1,
        baseURL: String? = nil,
        responseURL: String? = nil,
        book: [String: String] = [:],
        chapter: [String: String] = [:],
        filters: [String: String] = [:],
        extras: [String: String] = [:],
        capabilities: Set<SourceRuntimeCapability> = [.http]
    ) {
        self.sourceID = sourceID
        self.source = source
        self.stage = SourceExecutionStage(actionID: actionID)
        self.actionID = actionID
        self.key = key
        self.page = page
        self.baseURL = Self.nonBlank(baseURL) ?? source.bookSourceUrl
        self.responseURL = Self.nonBlank(responseURL)
        self.book = book
        self.chapter = chapter
        self.filters = filters
        self.extras = extras
        self.capabilities = capabilities
    }

    init(
        source: LegadoBookSource,
        actionID: String,
        key: String? = nil,
        page: Int = 1,
        baseURL: String? = nil,
        responseURL: String? = nil,
        book: [String: String] = [:],
        chapter: [String: String] = [:],
        filters: [String: String] = [:],
        extras: [String: String] = [:],
        capabilities: Set<SourceRuntimeCapability> = [.http]
    ) {
        self.init(
            sourceID: source.bookSourceUrl,
            source: source,
            actionID: actionID,
            key: key,
            page: page,
            baseURL: baseURL,
            responseURL: responseURL,
            book: book,
            chapter: chapter,
            filters: filters,
            extras: extras,
            capabilities: capabilities
        )
    }

    /// The URL against which a rule should resolve links after a redirect.
    var effectiveResponseURL: String {
        responseURL ?? baseURL
    }

    func withResponseURL(_ responseURL: String?) -> Self {
        Self(
            sourceID: sourceID,
            source: source,
            actionID: actionID,
            key: key,
            page: page,
            baseURL: baseURL,
            responseURL: responseURL,
            book: book,
            chapter: chapter,
            filters: filters,
            extras: extras,
            capabilities: capabilities
        )
    }

    private static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Android Legado's mutable rule objects expose one logical variable scope
/// while the request, detail, toc and content stages replace only the values
/// that belong to the new stage. This immutable value type models that scope
/// explicitly so every stage can derive a child context without rebuilding a
/// partially overlapping dictionary by hand.
struct LegadoRuleScopeContext: Hashable, Sendable {
    /// Fully-qualified storage keys used by the native `java.put/get` bridge.
    /// The source key is intentionally not represented here because it is the
    /// root scope and is always bound by the active JS context.
    let bookScopeID: String?
    let chapterScopeID: String?
    let hasBookContext: Bool
    let hasChapterContext: Bool
    let isExplicit: Bool

    init(
        sourceID: String,
        bookID: String? = nil,
        chapterID: String? = nil,
        hasBookContext: Bool? = nil,
        hasChapterContext: Bool? = nil,
        explicit: Bool = true
    ) {
        let normalizedSource = sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedBookID = Self.nonBlank(bookID)
        let normalizedChapterID = Self.nonBlank(chapterID)
        let bookActive = hasBookContext ?? (normalizedBookID != nil)
        let chapterActive = hasChapterContext ?? (normalizedChapterID != nil)
        self.hasBookContext = bookActive
        self.hasChapterContext = chapterActive
        self.isExplicit = explicit
        self.bookScopeID = bookActive
            ? "\(normalizedSource)::book::\(normalizedBookID ?? "")"
            : nil
        self.chapterScopeID = chapterActive
            ? "\(normalizedSource)::chapter::\(normalizedChapterID ?? "")"
            : nil
    }

    /// Compatibility adapter for callers that still only have the legacy
    /// book/chapter dictionaries. Scope activation is based on stable object
    /// identifiers, never on whether a dictionary happens to contain fields.
    static func compatibility(
        sourceID: String,
        book: [String: String],
        chapter: [String: String]
    ) -> Self {
        Self(
            sourceID: sourceID,
            bookID: firstNonBlank(
                book["bookUrl"], book["bookURL"], book["url"],
                book["name"], book["title"], book["bookName"]
            ),
            chapterID: firstNonBlank(
                chapter["url"], chapter["chapterUrl"], chapter["chapterURL"],
                chapter["title"]
            ),
            explicit: false
        )
    }

    private static func firstNonBlank(_ values: String?...) -> String? {
        values.lazy.compactMap(nonBlank).first
    }

    private static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// A reference-backed model object shared by the JavaScript bridge and the
/// native Legado pipeline.  Android exposes real mutable Book/BookChapter/
/// BookSource instances to Rhino; keeping the storage behind a small locked
/// reference gives Swift callers the same write-through behavior without
/// leaking a mutable dictionary across threads.
final class LegadoRuntimeModelObject: @unchecked Sendable {
    let identity: String

    struct RuntimeFieldStamp: Equatable {
        let scopeID: String
        let generation: UInt64
    }

    private let lock = NSRecursiveLock()
    private var fields: [String: Any]
    private var runtimeFieldStamp: [RuntimeFieldStamp] = []

    var appliedRuntimeFieldStamp: [RuntimeFieldStamp] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return runtimeFieldStamp
        }
        set {
            lock.lock()
            defer { lock.unlock() }
            runtimeFieldStamp = newValue
        }
    }

    init(identity: String = UUID().uuidString, fields: [String: Any] = [:]) {
        self.identity = identity
        self.fields = fields
    }

    /// Runs `body` with this object's lock held. The lock is recursive, so
    /// `setValue` and `appliedRuntimeFieldStamp` inside `body` are fine. A runtime
    /// uses it to apply field buckets and record their stamp as one step.
    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    func value(forKey key: String) -> Any? {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }
        lock.lock()
        let value = fields[normalized]
        lock.unlock()
        return value
    }

    func setValue(_ value: Any?, forKey key: String) {
        let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        lock.lock()
        if let value {
            fields[normalized] = value
        } else {
            fields.removeValue(forKey: normalized)
        }
        lock.unlock()
    }

    func snapshot() -> [String: Any] {
        lock.lock()
        let value = fields
        lock.unlock()
        return value
    }

    func stringSnapshot() -> [String: String] {
        snapshot().reduce(into: [String: String]()) { result, entry in
            switch entry.value {
            case let value as String:
                result[entry.key] = value
            case let value as Bool:
                result[entry.key] = value ? "true" : "false"
            case let value as NSNumber:
                result[entry.key] = value.stringValue
            case let value as NSNull:
                _ = value
            default:
                result[entry.key] = String(describing: entry.value)
            }
        }
    }
}

/// The three Android rule-data objects used by one source workflow.  Their
/// identities are intentionally independent of URLs: a new Book instance
/// must not inherit direct-property mutations from an older instance merely
/// because both point at the same book URL.
final class LegadoRuntimeModelObjects: @unchecked Sendable {
    let source: LegadoRuntimeModelObject
    let book: LegadoRuntimeModelObject
    let chapter: LegadoRuntimeModelObject
    /// Android may bind a standalone RuleDataInterface. When a Book is the
    /// rule data, Android's `book` and `ruleData` refer to the same object.
    let ruleData: LegadoRuntimeModelObject?

    init(
        book: [String: Any] = [:],
        chapter: [String: Any] = [:],
        source: LegadoBookSource,
        ruleData: [String: Any]? = nil
    ) {
        self.source = LegadoRuntimeModelObject(fields: Self.sourceFields(from: source))
        self.book = LegadoRuntimeModelObject(fields: Self.bookFields(book))
        self.chapter = LegadoRuntimeModelObject(fields: chapter)
        self.ruleData = ruleData.map { LegadoRuntimeModelObject(fields: $0) }
            ?? (book.isEmpty ? nil : self.book)
    }

    convenience init(
        book: [String: String] = [:],
        chapter: [String: String] = [:],
        source: LegadoBookSource,
        ruleData: [String: String]? = nil
    ) {
        self.init(
            book: book.mapValues { $0 as Any },
            chapter: chapter.mapValues { $0 as Any },
            source: source,
            ruleData: ruleData?.mapValues { $0 as Any }
        )
    }

    init(
        source: LegadoRuntimeModelObject,
        book: LegadoRuntimeModelObject,
        chapter: LegadoRuntimeModelObject,
        ruleData: LegadoRuntimeModelObject? = nil
    ) {
        self.source = source
        self.book = book
        self.chapter = chapter
        self.ruleData = ruleData ?? (book.snapshot().isEmpty ? nil : book)
    }

    func replacing(
        book: [String: Any]? = nil,
        chapter: [String: Any]? = nil,
        ruleData: [String: Any]? = nil
    ) -> LegadoRuntimeModelObjects {
        let nextBook = book.map { LegadoRuntimeModelObject(fields: Self.bookFields($0)) } ?? self.book
        let nextRuleData: LegadoRuntimeModelObject? = {
            if let ruleData {
                return LegadoRuntimeModelObject(fields: ruleData)
            }
            if self.ruleData === self.book {
                return nextBook
            }
            return self.ruleData
        }()
        return LegadoRuntimeModelObjects(
            source: source,
            book: nextBook,
            chapter: chapter.map { LegadoRuntimeModelObject(fields: $0) } ?? self.chapter,
            ruleData: nextRuleData
        )
    }

    /// iOS callers use SearchBookItem.bookName; Android scripts read
    /// Book.name. Project the alias only when constructing a Book model.
    /// Explicit canonical values (including empty/null) and later JS model
    /// mutations must win; rule variables remain a separate namespace.
    private static func bookFields(_ input: [String: Any]) -> [String: Any] {
        var fields = input
        if fields["name"] == nil {
            if let name = fields["bookName"] {
                fields["name"] = name
            } else if !fields.isEmpty {
                // PR-11b: Android Book.name is a non-null String (default "");
                // keep `typeof book.name === "string"` for nameless-but-present
                // contexts (e.g. the searchDetailFallback url-only book). Empty
                // book dicts stay untouched so hasBookContext semantics hold.
                fields["name"] = ""
            }
        }
        return fields
    }

    private static func sourceFields(from source: LegadoBookSource) -> [String: Any] {
        let fields: [String: Any] = [
            "bookSourceUrl": source.bookSourceUrl,
            "bookSourceName": source.bookSourceName,
            "bookSourceGroup": source.bookSourceGroup ?? NSNull(),
            "enabledCookieJar": source.enabledCookieJar?.anyValue ?? NSNull(),
            "concurrentRate": source.concurrentRate ?? NSNull(),
            "jsLib": source.jsLib ?? NSNull(),
            "header": source.header ?? NSNull(),
            "loginUrl": source.loginUrl ?? NSNull(),
            "loginUi": source.loginUi ?? NSNull(),
            "bookSourceComment": source.bookSourceComment ?? NSNull(),
            "variableComment": source.variableComment ?? NSNull(),
            "exploreUrl": source.exploreUrl ?? NSNull(),
            "searchUrl": source.searchUrl ?? NSNull()
        ]
        return fields
    }
}

struct LegadoRuntimeContext {
    let sourceID: String
    let source: LegadoBookSource
    let stage: SourceExecutionStage
    let actionID: String
    let key: String?
    let page: Int
    let baseURL: String
    let responseURL: String?
    let modelObjects: LegadoRuntimeModelObjects
    var book: [String: String] { modelObjects.book.stringSnapshot() }
    var chapter: [String: String] { modelObjects.chapter.stringSnapshot() }
    var ruleData: [String: String] { modelObjects.ruleData?.stringSnapshot() ?? [:] }
    let filters: [String: String]
    let extras: [String: Any]
    let ruleScope: LegadoRuleScopeContext

    init(
        sourceID: String? = nil,
        source: LegadoBookSource,
        actionID: String,
        key: String? = nil,
        page: Int = 1,
        baseURL: String? = nil,
        responseURL: String? = nil,
        book: [String: String] = [:],
        chapter: [String: String] = [:],
        filters: [String: String] = [:],
        extras: [String: Any] = [:],
        ruleScope: LegadoRuleScopeContext? = nil,
        modelObjects: LegadoRuntimeModelObjects? = nil
    ) {
        self.sourceID = Self.nonBlank(sourceID) ?? source.bookSourceUrl
        self.source = source
        self.stage = SourceExecutionStage(actionID: actionID)
        self.actionID = actionID
        self.key = key
        self.page = max(page, 1)
        self.baseURL = Self.nonBlank(baseURL) ?? source.bookSourceUrl
        self.responseURL = Self.nonBlank(responseURL)
        self.modelObjects = modelObjects ?? LegadoRuntimeModelObjects(
            book: book,
            chapter: chapter,
            source: source
        )
        self.filters = filters
        self.extras = extras
        self.ruleScope = ruleScope
            ?? LegadoRuleScopeContext.compatibility(
                sourceID: self.sourceID,
                book: book,
                chapter: chapter
            )
    }

    var effectiveResponseURL: String {
        responseURL ?? baseURL
    }

    /// Creates a child stage. `key` and `responseURL` intentionally reset by
    /// default, matching Android's per-action AnalyzeRule/AnalyzeUrl scope;
    /// book, chapter, filters and extras inherit and can be selectively
    /// replaced or extended.
    func transitioning(
        to actionID: String,
        key: String? = nil,
        page: Int? = nil,
        baseURL: String? = nil,
        responseURL: String? = nil,
        book: [String: String]? = nil,
        chapter: [String: String]? = nil,
        filters: [String: String]? = nil,
        extraValues: [String: Any] = [:],
        ruleScope: LegadoRuleScopeContext? = nil
    ) -> Self {
        var mergedExtras = extras
        for (key, value) in extraValues {
            mergedExtras[key] = value
        }
        let nextBook = book ?? self.book
        let nextChapter = chapter ?? self.chapter
        let nextModelObjects = (book == nil && chapter == nil)
            ? modelObjects
            : modelObjects.replacing(
                book: book?.mapValues { $0 as Any },
                chapter: chapter?.mapValues { $0 as Any }
            )
        let nextScope = ruleScope
            ?? (self.ruleScope.isExplicit
                ? self.ruleScope
                : ((book != nil || chapter != nil)
                ? LegadoRuleScopeContext.compatibility(
                    sourceID: sourceID,
                    book: nextBook,
                    chapter: nextChapter
                )
                : self.ruleScope))
        return Self(
            sourceID: sourceID,
            source: source,
            actionID: actionID,
            key: key,
            page: page ?? self.page,
            baseURL: baseURL ?? self.baseURL,
            responseURL: responseURL,
            book: nextBook,
            chapter: nextChapter,
            filters: filters ?? self.filters,
            extras: mergedExtras,
            ruleScope: nextScope,
            modelObjects: nextModelObjects
        )
    }

    func withResponseURL(_ responseURL: String?) -> Self {
        Self(
            sourceID: sourceID,
            source: source,
            actionID: actionID,
            key: key,
            page: page,
            baseURL: baseURL,
            responseURL: responseURL,
            book: book,
            chapter: chapter,
            filters: filters,
            extras: extras,
            ruleScope: ruleScope,
            modelObjects: modelObjects
        )
    }

    /// Converts the scope to the legacy AnalyzeRule parameter object while
    /// retaining Android aliases such as keyWord/pageIndex/redirectURL.
    var runtimeParams: LegadoRuntimeParams {
        var enrichedExtras = extras
        enrichedExtras["actionID"] = enrichedExtras["actionID"] ?? actionID
        let requestURL = Self.nonBlank(
            enrichedExtras["requestInfo"] as? String
        ) ?? effectiveResponseURL
        enrichedExtras["requestInfo"] = requestURL
        let responseURL = Self.nonBlank(
            self.responseURL
                ?? (enrichedExtras["responseUrl"] as? String)
                ?? (enrichedExtras["responseURL"] as? String)
        ) ?? effectiveResponseURL
        enrichedExtras["responseUrl"] = responseURL
        enrichedExtras["responseURL"] = responseURL
        var queryInfo = enrichedExtras["queryInfo"] as? [String: Any] ?? [:]
        queryInfo["url"] = Self.nonBlank(queryInfo["url"] as? String) ?? requestURL
        queryInfo["requestInfo"] = Self.nonBlank(queryInfo["requestInfo"] as? String) ?? requestURL
        queryInfo["detailUrl"] = Self.nonBlank(queryInfo["detailUrl"] as? String)
            ?? Self.nonBlank(book["detailUrl"])
            ?? Self.nonBlank(book["bookUrl"])
            ?? Self.nonBlank(book["url"])
            ?? requestURL
        enrichedExtras["queryInfo"] = queryInfo
        return LegadoRuntimeParams(
            key: key,
            page: page,
            baseURL: baseURL,
            redirectURL: responseURL,
            book: book,
            chapter: chapter,
            filters: filters,
            source: source,
            extras: enrichedExtras,
            ruleScope: ruleScope,
            modelObjects: modelObjects
        )
    }

    private static func nonBlank(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Response-side context. Request URL and final response URL intentionally
/// remain separate because Legado rules commonly resolve links against the
/// redirected document URL while parameters still refer to the original URL.
struct SourceResponseContext: Hashable, Sendable {
    let requestURL: String
    let baseURL: String
    let response: LoadedResponse

    init(requestURL: String, baseURL: String, response: LoadedResponse) {
        self.requestURL = requestURL
        self.baseURL = baseURL
        self.response = response
    }

    var responseURL: String {
        let finalURL = response.finalURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return finalURL.isEmpty ? requestURL : finalURL
    }

    var statusCode: Int? { response.statusCode }
    var headers: [String: String] { response.headers }
    var rawData: Data { response.rawData }
    var text: String? { response.text }
    var runtimeEngine: RuntimeEngine { response.runtimeEngine }

    var isSuccessful: Bool {
        guard let statusCode else { return true }
        return (200 ... 299).contains(statusCode)
    }
}
