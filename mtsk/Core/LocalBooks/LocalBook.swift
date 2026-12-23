import Foundation
import UniformTypeIdentifiers

struct LocalBook: Codable, Identifiable, Equatable, Sendable {
    static let maximumImportBytes = 1_024 * 1_024 * 1_024

    enum Format: String, Codable, Sendable { case pdf, epub, txt }
    struct Chapter: Codable, Identifiable, Equatable, Sendable {
        struct TXTByteRange: Codable, Equatable, Sendable {
            let offset: UInt64
            let length: Int
        }

        let path: String
        let title: String
        var sourceUTF16Offset: Int? = nil
        var txtByteRange: TXTByteRange? = nil
        var id: String { path }
    }
    let id: String
    var title: String
    let author: String
    let format: Format
    var chapters: [Chapter]
    var navigation: [Chapter]
    var txtChapterPattern: String? = nil
    var txtChapterTitleReplacement: String? = nil
    let coverPath: String?
    var customCoverPath: String? = nil
    var effectiveCoverPath: String? { customCoverPath ?? coverPath }
    let importedAt: Date
    var chapterIndex: Int = 0
    var progression: Double = 0
    var lastReadAt: Date?
    var lastResourcePath: String?
    var textOffset: Int?
    /// Fraction of the current comic image above the viewport; absent in older libraries.
    var comicPageOffset: Double? = nil
    /// Written atomically with a newly imported backup record; cleared only after strict metadata/progress commits.
    var pendingArchiveRestore: Bool? = nil
    /// Custom bookshelf group ID; nil or missing in legacy libraries means the default shelf.
    var groupID: String? = nil
    /// PDF page count is not represented by `chapters`; persist it for shelf/history progress.
    var pdfPageCount: Int? = nil

    /// Whole-book progress (0…1): chapter index + in-chapter progress, divided
    /// by total chapters. Shelf and reader footer must use this one algorithm.
    func wholeBookProgress(chapterCount: Int, chapterProgression: Double, chapter: Int? = nil) -> Double {
        let progress = Self.clampUnit(chapterProgression)
        guard chapterCount > 0 else { return progress }
        let index = min(max(chapter ?? chapterIndex, 0), chapterCount - 1)
        return min(max((Double(index) + progress) / Double(chapterCount), 0), 1)
    }

    var storedWholeBookProgress: Double {
        if format == .pdf {
            let pages = max(pdfPageCount ?? chapters.count, 0)
            guard pages > 1 else { return 0 }
            return min(max(Double(chapterIndex) / Double(pages - 1), 0), 1)
        }
        return wholeBookProgress(chapterCount: chapters.count, chapterProgression: progression)
    }

    static func clampUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }

    var catalogEntries: [Chapter] {
        guard !navigation.isEmpty else { return chapters }
        guard format == .epub else { return navigation }

        // Publisher TOCs can omit linear pages. Keep their links and anchors,
        // inserting only the unlisted pages in the gaps of the reading order.
        let listed = Set(navigation.map { LocalBookFiles.documentPath($0.path) })
        let missing = chapters.enumerated().filter { !listed.contains(LocalBookFiles.documentPath($0.element.path)) }
        guard !missing.isEmpty else { return navigation }

        let readingIndices = Dictionary(chapters.enumerated().map {
            (LocalBookFiles.documentPath($0.element.path), $0.offset)
        }, uniquingKeysWith: { first, _ in first })
        var entries: [Chapter] = []
        entries.reserveCapacity(navigation.count + missing.count)
        var nextMissing = 0
        for link in navigation {
            if let index = readingIndices[LocalBookFiles.documentPath(link.path)] {
                while nextMissing < missing.count, missing[nextMissing].offset < index {
                    entries.append(missing[nextMissing].element)
                    nextMissing += 1
                }
            }
            entries.append(link)
        }
        entries.append(contentsOf: missing.dropFirst(nextMissing).map(\.element))
        return entries
    }

    func matchesShelf(_ selection: BookshelfShelfSelection, validGroupIDs: Set<String>?) -> Bool {
        let resolvedGroupID = BookshelfCustomGroups.resolvedGroupID(groupID, validGroupIDs: validGroupIDs)
        switch selection {
        case .primary:
            return resolvedGroupID == nil
        case .custom(let id):
            return resolvedGroupID == id
        }
    }

    static let epubType = UTType(importedAs: "org.idpf.epub-container", conformingTo: .data)
    static var importTypes: [UTType] {
        // Keep broad file types here: third-party providers often report EPUB
        // with a provider-specific UTI, so a restrictive picker hides it.
        [.pdf, UTType(filenameExtension: "epub") ?? epubType, .plainText, .data, .item]
    }

    var originalEPUBPreferenceKey: String { "local.epub.original.\(id)" }
    var pdfDisplayModePreferenceKey: String { "local.pdf.displayMode.\(id)" }
}

enum LocalBookImportError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let message): return message }
    }
}

/// Navigation documents can point to notes outside the linear reading spine.
/// Opening those resources must not relocate the saved chapter to chapter zero.
enum LocalBookNavigationTarget: Equatable {
    case chapter(Int)
    case resource

    static func resolve(_ path: String, book: LocalBook, root: URL) throws -> Self {
        if book.format == .txt, let index = book.chapters.firstIndex(where: { $0.path == path }),
           book.chapters[index].txtByteRange != nil {
            let storage = try LocalBookFiles.txtChapterStorage(for: path, in: root)
            guard FileManager.default.fileExists(atPath: storage.path) else {
                throw LocalBookImportError.invalid("书籍中的目标页面不存在。")
            }
            return .chapter(index)
        }
        let target = try LocalBookFiles.resource(path, in: root)
        guard FileManager.default.fileExists(atPath: target.path) else {
            throw LocalBookImportError.invalid("书籍中的目标页面不存在。")
        }
        let document = LocalBookFiles.documentPath(path)
        if let index = book.chapters.firstIndex(where: { LocalBookFiles.documentPath($0.path) == document }) {
            return .chapter(index)
        }

        // Older saved links can spell the same file differently. The target is
        // already validated, so comparing path spellings requires no extra I/O.
        let targetPath = target.standardizedFileURL.path
        if let index = book.chapters.firstIndex(where: {
            (try? LocalBookFiles.relativeURL($0.path, in: root).standardizedFileURL.path) == targetPath
        }) {
            return .chapter(index)
        }
        return .resource
    }
}

struct LocalEPUBResumePosition {
    let chapter: Int
    let path: String?
    let progression: Double
    let textOffset: Int?

    init(book: LocalBook, root: URL) {
        let fallback = min(max(0, book.chapterIndex), max(0, book.chapters.count - 1))
        progression = book.progression.isFinite ? min(max(0, book.progression), 1) : 0
        if let saved = book.lastResourcePath, book.chapters.indices.contains(fallback),
           saved == book.chapters[fallback].path {
            chapter = fallback
            path = saved
        } else if let saved = book.lastResourcePath,
                  case .chapter(let index) = try? LocalBookNavigationTarget.resolve(saved, book: book, root: root) {
            chapter = index
            path = saved
        } else {
            chapter = fallback
            path = book.chapters.indices.contains(fallback) ? book.chapters[fallback].path : nil
        }
        textOffset = chapter == book.chapterIndex ? book.textOffset : nil
    }
}

/// Paths in the catalogue are relative to a publication directory, never to a
/// transient iCloud provider URL or an absolute app-container UUID.
enum LocalBookFiles {
    static let txtChapterStorageName = "chapters.bin"

    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LocalBooks", isDirectory: true)
    }
    static func directory(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    static func txtChapterStorage(for path: String, in root: URL) throws -> URL {
        _ = try resource(path, in: root)
        let prefix = path.lastIndex(of: "/").map { String(path[...$0]) } ?? ""
        return try resource(prefix + txtChapterStorageName, in: root)
    }

    static func documentPath(_ path: String) -> Substring { path.prefix { $0 != "#" } }

    /// Resolves a stored spelling for comparisons. Use resource(_:in:) before reading a file.
    static func relativeURL(_ path: String, in root: URL) throws -> URL {
        guard !path.hasPrefix("/"), !path.contains("\\"),
              let escaped = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.union(CharacterSet(charactersIn: "#%?"))) ,
              let url = URL(string: escaped, relativeTo: root.appendingPathComponent("", isDirectory: true))?.absoluteURL,
              url.isFileURL else { throw LocalBookImportError.invalid("书籍资源路径无效。") }
        return url
    }

    static func resource(_ path: String, in root: URL) throws -> URL {
        try resource(relativeURL(path, in: root), in: root)
    }

    static func resource(_ url: URL, in root: URL) throws -> URL {
        guard url.isFileURL else { throw LocalBookImportError.invalid("书籍资源路径无效。") }
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard resolved.path.hasPrefix(base + "/") else {
            throw LocalBookImportError.invalid("书籍资源超出本书目录。")
        }
        return url
    }
}
