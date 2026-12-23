//
//  PersistenceModels.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

struct ChapterCacheEntry: Codable, Hashable, Identifiable {
    var id: String { persistedID ?? Self.id(sourceID: sourceID, chapterURL: chapterURL, bookURL: bookURL) }

    /// An older SQLite row may use an unnormalized key. Keep its exact identity
    /// for removal/resave; portable encoded entries derive identity from their fields.
    private let persistedID: String?

    let sourceID: String
    let chapterURL: String
    let bookURL: String?
    let title: String?
    let rawContent: String
    let cleanContent: String
    let preservesSourceParagraphs: Bool?
    let fetchedAt: Date

    init(
        sourceID: String,
        chapterURL: String,
        bookURL: String? = nil,
        title: String?,
        rawContent: String,
        cleanContent: String,
        fetchedAt: Date,
        preservesSourceParagraphs: Bool? = nil,
        persistedID: String? = nil
    ) {
        self.sourceID = sourceID
        self.chapterURL = chapterURL
        self.bookURL = bookURL
        self.title = title
        self.rawContent = rawContent
        self.cleanContent = cleanContent
        self.fetchedAt = fetchedAt
        self.preservesSourceParagraphs = preservesSourceParagraphs
        self.persistedID = persistedID == Self.id(sourceID: sourceID, chapterURL: chapterURL, bookURL: bookURL)
            ? nil : persistedID
    }

    private enum CodingKeys: String, CodingKey {
        case sourceID
        case chapterURL
        case bookURL
        case title
        case rawContent
        case cleanContent
        case preservesSourceParagraphs
        case fetchedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sourceID = try container.decode(String.self, forKey: .sourceID)
        chapterURL = try container.decode(String.self, forKey: .chapterURL)
        bookURL = try container.decodeIfPresent(String.self, forKey: .bookURL)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        rawContent = try container.decode(String.self, forKey: .rawContent)
        cleanContent = try container.decode(String.self, forKey: .cleanContent)
        preservesSourceParagraphs = try container.decodeIfPresent(Bool.self, forKey: .preservesSourceParagraphs)
        fetchedAt = try container.decode(Date.self, forKey: .fetchedAt)
        persistedID = nil
    }

    static func id(sourceID: String, chapterURL: String, bookURL: String? = nil) -> String {
        keyPrefix(sourceID: sourceID, bookURL: bookURL) + normalizedChapterURLMatchText(chapterURL)
    }

    static func keyPrefix(sourceID: String, bookURL: String?) -> String {
        guard let bookURL = trimmedNonEmptyString(bookURL) else { return "\(sourceID)::" }
        return "\(sourceID)::\(normalizedChapterURLMatchText(bookURL))::"
    }
}

/// 书架一本书的目录摘要：书架只要章数、最新一章标题和目录地址，不必每次加载都把整份目录解码出来
///（聚合源一份目录约 2 MB JSON，SE 实测 10 本书一次加载 7 秒、内存涨 100 MB）。
/// 摘要由完整目录按原逻辑（排序归一化）算出，绑定到目录缓存行（来源 + 地址 + 抓取时间）：
/// 行被替换或清掉就失效，下次按原路径重算。
struct BookshelfCatalogSummary: Hashable, Sendable {
    let bookID: String
    let sourceID: String
    let cacheChapterListURL: String
    let cacheFetchedAt: Double
    let chapterCount: Int
    let latestChapterTitle: String?
    /// 刷新、开书时用的目录地址（按章节 detailUrl 推出，与书架原逻辑一致），推不出时为 nil。
    let catalogURL: String?

    /// 缓存行版本：同一地址重新落库（抓取时间变）或换了地址都会变。
    var cacheRevision: String { "\(normalizedChapterURLMatchText(cacheChapterListURL))|\(cacheFetchedAt)" }
}

struct ChapterListCacheEntry: Codable, Hashable, Identifiable {
    var id: String { "\(sourceID)::\(normalizedChapterURLMatchText(chapterListURL))" }

    let sourceID: String
    let chapterListURL: String
    let chapters: [ChapterItem]
    let fetchedAt: Date
    let tocHtml: String?

    /// PR-18/F4: 保存该行时的 bookContext 归一作用域哈希(16 hex)。空串 = 升级前旧行/
    /// 测试手工构造行, 命中读对空串宽容(见 FetchChapterListUseCase.scopeFiltered);
    /// 非空则须与本次调用 scope 相等才命中(异 context 隔离, 审计 F4)。
    var contextScope: String = ""
    /// Only confirmed complete catalogs are written by the current pipeline.
    /// The explicit value prevents a future partial writer from being treated
    /// as a full TOC; older rows decode as complete for compatibility.
    var catalogState: ChapterCatalogState = .complete
    var isUsableCompleteCatalog: Bool { catalogState == .complete }

    init(sourceID: String, chapterListURL: String, chapters: [ChapterItem], fetchedAt: Date,
         tocHtml: String?, contextScope: String = "", catalogState: ChapterCatalogState = .complete) {
        self.sourceID = sourceID
        self.chapterListURL = chapterListURL
        self.chapters = chapters
        self.fetchedAt = fetchedAt
        self.tocHtml = tocHtml
        self.contextScope = contextScope
        self.catalogState = catalogState
    }

    private enum CodingKeys: String, CodingKey {
        case sourceID, chapterListURL, chapters, fetchedAt, tocHtml, contextScope, catalogState
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        sourceID = try values.decode(String.self, forKey: .sourceID)
        chapterListURL = try values.decode(String.self, forKey: .chapterListURL)
        chapters = try values.decode([ChapterItem].self, forKey: .chapters)
        fetchedAt = try values.decode(Date.self, forKey: .fetchedAt)
        tocHtml = try values.decodeIfPresent(String.self, forKey: .tocHtml)
        contextScope = try values.decodeIfPresent(String.self, forKey: .contextScope) ?? ""
        catalogState = try values.decodeIfPresent(ChapterCatalogState.self, forKey: .catalogState) ?? .complete
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(sourceID, forKey: .sourceID)
        try values.encode(chapterListURL, forKey: .chapterListURL)
        try values.encode(chapters, forKey: .chapters)
        try values.encode(fetchedAt, forKey: .fetchedAt)
        try values.encodeIfPresent(tocHtml, forKey: .tocHtml)
        try values.encode(contextScope, forKey: .contextScope)
        try values.encode(catalogState, forKey: .catalogState)
    }
}

struct ReadingProgressEntry: Codable, Hashable, Identifiable, Sendable {
    var id: String { bookID }

    let bookID: String
    let bookTitle: String
    let author: String
    let coverURL: String
    let coverLocalPath: String
    let chapterURL: String
    let chapterTitle: String
    let offset: Double
    let createdAt: Date
    let updatedAt: Date
    let locator: ReaderLocator?
    let isInBookshelf: Bool

    init(
        bookID: String,
        bookTitle: String,
        author: String,
        coverURL: String,
        coverLocalPath: String,
        chapterURL: String,
        chapterTitle: String,
        offset: Double,
        createdAt: Date,
        updatedAt: Date,
        locator: ReaderLocator? = nil,
        isInBookshelf: Bool = true
    ) {
        self.bookID = bookID
        self.bookTitle = bookTitle
        self.author = author
        self.coverURL = coverURL
        self.coverLocalPath = coverLocalPath
        self.chapterURL = chapterURL
        self.chapterTitle = chapterTitle
        self.offset = offset
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.locator = locator
        self.isInBookshelf = isInBookshelf
    }

    enum CodingKeys: String, CodingKey {
        case bookID
        case bookTitle
        case author
        case coverURL
        case coverLocalPath
        case chapterURL
        case chapterTitle
        case offset
        case createdAt
        case updatedAt
        case locator
        case isInBookshelf
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        bookID = try container.decode(String.self, forKey: .bookID)
        bookTitle = try container.decode(String.self, forKey: .bookTitle)
        author = try container.decode(String.self, forKey: .author)
        coverURL = try container.decode(String.self, forKey: .coverURL)
        coverLocalPath = try container.decode(String.self, forKey: .coverLocalPath)
        chapterURL = try container.decode(String.self, forKey: .chapterURL)
        chapterTitle = try container.decode(String.self, forKey: .chapterTitle)
        offset = try container.decode(Double.self, forKey: .offset)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        locator = try container.decodeIfPresent(ReaderLocator.self, forKey: .locator)
        isInBookshelf = try container.decodeIfPresent(Bool.self, forKey: .isInBookshelf) ?? true
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(bookID, forKey: .bookID)
        try container.encode(bookTitle, forKey: .bookTitle)
        try container.encode(author, forKey: .author)
        try container.encode(coverURL, forKey: .coverURL)
        try container.encode(coverLocalPath, forKey: .coverLocalPath)
        try container.encode(chapterURL, forKey: .chapterURL)
        try container.encode(chapterTitle, forKey: .chapterTitle)
        try container.encode(offset, forKey: .offset)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
        try container.encodeIfPresent(locator, forKey: .locator)
        try container.encode(isInBookshelf, forKey: .isInBookshelf)
    }
}

struct BookExtraEntry: Codable, Hashable, Identifiable, Sendable {
    var id: String { bookID }

    let bookID: String
    var customCover: String?
    var customIntro: String?
    var groupID: String?
    var stopUpdate: Bool
    var totalChapterNum: Int
    var lastCheckTime: Date
    var customTag: String?
    var extraJSON: String?

    init(
        bookID: String,
        customCover: String? = nil,
        customIntro: String? = nil,
        groupID: String? = nil,
        stopUpdate: Bool = false,
        totalChapterNum: Int = 0,
        lastCheckTime: Date = Date(timeIntervalSince1970: 0),
        customTag: String? = nil,
        extraJSON: String? = nil
    ) {
        self.bookID = bookID
        self.customCover = customCover
        self.customIntro = customIntro
        self.groupID = groupID
        self.stopUpdate = stopUpdate
        self.totalChapterNum = totalChapterNum
        self.lastCheckTime = lastCheckTime
        self.customTag = customTag
        self.extraJSON = extraJSON
    }
}

/// 单条书签。
///
/// 旧版本的 id 是 `bookID + chapterURL` 的确定值，因此同一章只能存一条；新版本用独立 UUID，
/// 同一章可以有多条（不同页、不同摘录或备注）。旧数据解码时仍会得到原来的确定 id，可继续读取和删除。
struct BookmarkEntry: Codable, Hashable, Identifiable, Sendable {
    let id: String
    let bookID: String
    let bookTitle: String
    let chapterURL: String
    let chapterTitle: String
    let chapterIndex: Int
    let pageIndex: Int
    /// 章节正文中的 UTF-16 位置；本地 TXT/EPUB 与在线正文共用同一套锚点语义。
    let textOffset: Int?
    /// 原书 EPUB 模式的滚动进度（0…1）；native 排版使用 textOffset。
    let progress: Double?
    /// 书签位置的摘录，以及前后各最多 24 个 UTF-16 字符的上下文。
    let quoteText: String
    let prefixContext: String
    let suffixContext: String
    let noteText: String?
    let createdAt: Date
    let updatedAt: Date

    init(
        id: String = UUID().uuidString,
        bookID: String,
        bookTitle: String,
        chapterURL: String,
        chapterTitle: String,
        chapterIndex: Int = 0,
        pageIndex: Int = 0,
        textOffset: Int? = nil,
        progress: Double? = nil,
        quoteText: String = "",
        prefixContext: String = "",
        suffixContext: String = "",
        noteText: String? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.bookID = bookID
        self.bookTitle = bookTitle
        self.chapterURL = chapterURL
        self.chapterTitle = chapterTitle
        self.chapterIndex = max(0, chapterIndex)
        self.pageIndex = max(0, pageIndex)
        self.textOffset = textOffset.map { max(0, $0) }
        self.progress = progress
        self.quoteText = quoteText
        self.prefixContext = prefixContext
        self.suffixContext = suffixContext
        self.noteText = noteText
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, bookID, bookTitle, chapterURL, chapterTitle, chapterIndex, pageIndex
        case textOffset, progress, quoteText, prefixContext, suffixContext, noteText
        case createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let bookID = try container.decode(String.self, forKey: .bookID)
        let chapterURL = try container.decode(String.self, forKey: .chapterURL)
        self.id = try container.decodeIfPresent(String.self, forKey: .id)
            ?? Self.legacyID(bookID: bookID, chapterURL: chapterURL)
        self.bookID = bookID
        self.bookTitle = try container.decodeIfPresent(String.self, forKey: .bookTitle) ?? ""
        self.chapterURL = chapterURL
        self.chapterTitle = try container.decodeIfPresent(String.self, forKey: .chapterTitle) ?? ""
        let chapterIndex = try container.decodeIfPresent(Int.self, forKey: .chapterIndex) ?? 0
        let pageIndex = try container.decodeIfPresent(Int.self, forKey: .pageIndex) ?? 0
        self.chapterIndex = max(0, chapterIndex)
        self.pageIndex = max(0, pageIndex)
        let decodedTextOffset = try container.decodeIfPresent(Int.self, forKey: .textOffset)
        self.textOffset = decodedTextOffset.map { max(0, $0) }
        self.progress = try container.decodeIfPresent(Double.self, forKey: .progress)
        self.quoteText = try container.decodeIfPresent(String.self, forKey: .quoteText) ?? ""
        self.prefixContext = try container.decodeIfPresent(String.self, forKey: .prefixContext) ?? ""
        self.suffixContext = try container.decodeIfPresent(String.self, forKey: .suffixContext) ?? ""
        self.noteText = try container.decodeIfPresent(String.self, forKey: .noteText)
        if let createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) {
            self.createdAt = createdAt
        } else {
            self.createdAt = try container.decode(Date.self, forKey: .updatedAt)
        }
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(bookID, forKey: .bookID)
        try container.encode(bookTitle, forKey: .bookTitle)
        try container.encode(chapterURL, forKey: .chapterURL)
        try container.encode(chapterTitle, forKey: .chapterTitle)
        try container.encode(chapterIndex, forKey: .chapterIndex)
        try container.encode(pageIndex, forKey: .pageIndex)
        try container.encodeIfPresent(textOffset, forKey: .textOffset)
        try container.encodeIfPresent(progress, forKey: .progress)
        try container.encode(quoteText, forKey: .quoteText)
        try container.encode(prefixContext, forKey: .prefixContext)
        try container.encode(suffixContext, forKey: .suffixContext)
        try container.encodeIfPresent(noteText, forKey: .noteText)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(updatedAt, forKey: .updatedAt)
    }

    /// 旧版本使用的确定性 id，仅用于兼容旧存档/旧数据库行。
    static func legacyID(bookID: String, chapterURL: String) -> String {
        "\(bookID)::\(normalizedChapterURLMatchText(chapterURL))"
    }

    var trimmedNote: String? {
        guard let trimmed = noteText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }
}

/// 听书进度（speech-resume）：与文字阅读进度彻底解耦。
/// 阅读位置用 ReadingProgressEntry.locator，听书位置用本表 + 整章 UTF-16 坐标。
/// 耳朵听到第 35 章时，眼睛仍可停在第 20 章，互不覆盖。
struct ReadAloudProgressEntry: Codable, Hashable, Identifiable, Sendable {
    var id: String { bookID }

    let bookID: String
    let sourceID: String
    let chapterID: String
    let chapterURL: String
    let chapterTitle: String
    let chapterIndex: Int
    /// 整章 UTF-16 坐标（与 ReadAloudSessionStore.currentUTF16Offset 同坐标系）。
    let textOffset: Int
    /// 可选：更精确恢复到句。
    let cueID: String?
    /// 偏移处开头的一小段原文（见 ReadAloudAnchor）：文本变化后用来重新定位。旧数据为 nil。
    let anchorText: String?
    /// 偏移之前的一小段上下文，用来区分重复对白。
    let anchorPrefix: String?
    /// 保存时的章节长度（UTF-16），锚点文字找不到时用来按百分比估算。
    let chapterLength: Int?
    let updatedAt: Date

    init(
        bookID: String,
        sourceID: String = "",
        chapterID: String = "",
        chapterURL: String = "",
        chapterTitle: String = "",
        chapterIndex: Int = 0,
        textOffset: Int = 0,
        cueID: String? = nil,
        anchorText: String? = nil,
        anchorPrefix: String? = nil,
        chapterLength: Int? = nil,
        updatedAt: Date = Date()
    ) {
        self.bookID = bookID
        self.sourceID = sourceID
        self.chapterID = chapterID
        self.chapterURL = chapterURL
        self.chapterTitle = chapterTitle
        self.chapterIndex = chapterIndex
        self.textOffset = textOffset
        self.cueID = cueID
        self.anchorText = anchorText
        self.anchorPrefix = anchorPrefix
        self.chapterLength = chapterLength
        self.updatedAt = updatedAt
    }
}
