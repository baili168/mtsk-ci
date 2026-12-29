import Foundation
import PDFKit
import SwiftSoup
import ImageIO
import UIKit

/// Tracks TXT catalog generations referenced by immutable reader snapshots.
/// A reader may still need its previous path after a rebuild swaps the index.
final class LocalBookCatalogRevisionLeaseRegistry: @unchecked Sendable {
    static let shared = LocalBookCatalogRevisionLeaseRegistry()
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    private func key(bookID: String, revision: String) -> String { bookID + "\u{0}" + revision }

    func acquire(bookID: String, revision: String) {
        lock.lock()
        counts[key(bookID: bookID, revision: revision), default: 0] += 1
        lock.unlock()
    }

    func release(bookID: String, revision: String) {
        lock.lock()
        let key = key(bookID: bookID, revision: revision)
        let next = (counts[key] ?? 1) - 1
        if next <= 0 { counts.removeValue(forKey: key) } else { counts[key] = next }
        lock.unlock()
    }

    func isLeased(bookID: String, revision: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return counts[key(bookID: bookID, revision: revision), default: 0] > 0
    }

    func removeIfUnleased(bookID: String, revision: String, remove: () -> Void) {
        lock.lock()
        defer { lock.unlock() }
        guard counts[key(bookID: bookID, revision: revision), default: 0] == 0 else { return }
        remove()
    }
}

private final class LocalBookCatalogRevisionLease {
    private let bookID: String
    private let revision: String
    private let bookDirectory: URL

    init(bookID: String, revision: String, bookDirectory: URL) {
        self.bookID = bookID
        self.revision = revision
        self.bookDirectory = bookDirectory
        LocalBookCatalogRevisionLeaseRegistry.shared.acquire(bookID: bookID, revision: revision)
    }

    deinit {
        let registry = LocalBookCatalogRevisionLeaseRegistry.shared
        registry.release(bookID: bookID, revision: revision)
        guard !registry.isLeased(bookID: bookID, revision: revision) else { return }

        // If the index cannot be read, retain files rather than risking deletion
        // of the only readable catalog. Otherwise delete only an unreferenced one.
        let indexURL = bookDirectory.deletingLastPathComponent().appendingPathComponent("library.json")
        guard let data = try? Data(contentsOf: indexURL),
              let books = try? JSONDecoder().decode([LocalBook].self, from: data) else { return }
        let live = Set(books.first(where: { $0.id == bookID })?.chapters.compactMap { chapter -> String? in
            let component = chapter.path.split(separator: "/", omittingEmptySubsequences: true).first.map(String.init)
            return component?.hasPrefix("catalog-") == true ? component : nil
        } ?? [])
        guard !live.contains(revision) else { return }
        let stale = bookDirectory.appendingPathComponent("contents", isDirectory: true)
            .appendingPathComponent(revision, isDirectory: true)
        registry.removeIfUnleased(bookID: bookID, revision: revision) {
            try? FileManager.default.removeItem(at: stale)
        }
    }
}

/// A chapter has one UTF-16 coordinate system for pagination, anchors and speech.
struct LocalBookPublicationChapter: Sendable {
    struct FootnoteData: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let body: String?
        let targetPath: String
        let canNavigate: Bool
    }

    struct TableData: Identifiable, Equatable, Sendable {
        let id: String
        let caption: String?
        let headers: [String]
        let rows: [[String]]
    }

    struct ChapterImage: Identifiable, Equatable, Sendable {
        let path: String
        let alt: String
        var id: String { path }
    }

    let index: Int
    let path: String
    let text: String
    let mediaHTML: String
    let anchors: [String: Int]
    let footnotes: [String: FootnoteData]
    let tables: [String: TableData]
    let chapterImages: [ChapterImage]
    let pdfDisplayMode: LocalPDFDisplayMode

    func contentRevision(bookID: String, textTransform: Int, retry: Int) -> String {
        "local:\(bookID):\(index):\(textTransform):\(retry):\(pdfDisplayMode.rawValue)"
    }
    var speechText: String { text.replacingOccurrences(of: "\u{fffc}", with: " ") }

    init(
        index: Int,
        path: String,
        text: String,
        mediaHTML: String,
        anchors: [String: Int],
        footnotes: [String: FootnoteData] = [:],
        tables: [String: TableData] = [:],
        chapterImages: [ChapterImage] = [],
        pdfDisplayMode: LocalPDFDisplayMode = .original
    ) {
        self.index = index
        self.path = path
        self.text = text
        self.mediaHTML = mediaHTML
        self.anchors = anchors
        self.footnotes = footnotes
        self.tables = tables
        self.chapterImages = chapterImages
        self.pdfDisplayMode = pdfDisplayMode
    }
}

/// Parsing, local image decoding and PDF rendering never run on the UI actor.
actor LocalBookPublicationReader {
    private struct CacheKey: Hashable {
        let index: Int
        let pdfDisplayMode: LocalPDFDisplayMode
    }
    private let book: LocalBook
    private let directoryURL: URL
    private let catalogRevisionLeases: [LocalBookCatalogRevisionLease]
    private var pdf: PDFDocument?
    private var cache: [CacheKey: LocalBookPublicationChapter] = [:]
    private var recent: [CacheKey] = []
    // Volume logos and decorations often recur across chapters. Reuse the
    // downsampled bytes without keeping their full-resolution bitmaps.
    private let rasterThumbnails = NSCache<NSURL, NSData>()

    init(book: LocalBook, directoryURL: URL? = nil, retainCatalogLeases: Bool = true) {
        self.book = book
        let resolvedDirectory = directoryURL ?? LocalBookFiles.directory(book.id)
        self.directoryURL = resolvedDirectory
        if retainCatalogLeases, book.format == .txt {
            let revisions = Set(book.chapters.compactMap { chapter -> String? in
                let component = chapter.path.split(separator: "/", omittingEmptySubsequences: true).first.map(String.init)
                return component?.hasPrefix("catalog-") == true ? component : nil
            })
            self.catalogRevisionLeases = revisions.map {
                LocalBookCatalogRevisionLease(bookID: book.id, revision: $0, bookDirectory: resolvedDirectory)
            }
        } else {
            self.catalogRevisionLeases = []
        }
        rasterThumbnails.totalCostLimit = 16 * 1024 * 1024
        rasterThumbnails.countLimit = 24
    }

    func chapter(
        at index: Int,
        transform: ReadAloudTextTransform = .original,
        pdfDisplayMode: LocalPDFDisplayMode = .original
    ) throws -> LocalBookPublicationChapter {
        let effectiveMode: LocalPDFDisplayMode = book.format == .pdf ? pdfDisplayMode : .original
        let value = try rawChapter(at: index, pdfDisplayMode: effectiveMode)
        guard transform != .original else { return value }
        let text = ReadAloudTextConverter.convert(value.text, mode: transform)
        let anchors = text.utf16.count == value.text.utf16.count ? value.anchors : value.anchors.mapValues { offset in
            ReadAloudTextConverter.convert((value.text as NSString).substring(to: min(offset, value.text.utf16.count)), mode: transform).utf16.count
        }
        return .init(
            index: value.index,
            path: value.path,
            text: text,
            mediaHTML: value.mediaHTML,
            anchors: anchors,
            footnotes: value.footnotes,
            tables: value.tables,
            chapterImages: value.chapterImages,
            pdfDisplayMode: value.pdfDisplayMode
        )
    }

    private func rawChapter(at index: Int, pdfDisplayMode: LocalPDFDisplayMode) throws -> LocalBookPublicationChapter {
        try Task.checkCancellation()
        let key = CacheKey(index: index, pdfDisplayMode: pdfDisplayMode)
        if let value = cache[key] { touch(key); return value }
        let result: LocalBookPublicationChapter
        if book.format == .pdf {
            if pdf == nil { pdf = PDFDocument(url: directoryURL.appendingPathComponent("original.pdf")) }
            guard let page = pdf?.page(at: index), pdf?.isLocked == false else {
                throw LocalBookImportError.invalid("PDF 页面无法读取。")
            }
            if pdfDisplayMode == .reflow, let text = PDFPageTextReflowExtractor.extractReflowText(from: page), !text.isEmpty {
                result = .init(index: index, path: "pdf-page-\(index)", text: text, mediaHTML: "", anchors: [:],
                               pdfDisplayMode: pdfDisplayMode)
            } else {
                let image = pdfDisplayMode == .original
                    ? page.thumbnail(of: CGSize(width: 1800, height: 2400), for: .cropBox)
                    : PDFPageMarginTrimmer.renderTrimmedImage(for: page)
                guard let data = image.jpegData(compressionQuality: 0.88) else {
                    throw LocalBookImportError.invalid("PDF 页面无法展示。")
                }
                let alt = pdfDisplayMode == .reflow ? "第 \(index + 1) 页无文字层，点按查看原页" : "PDF 第 \(index + 1) 页，点按缩放"
                result = .init(index: index, path: "pdf-page-\(index)", text: "\u{fffc}",
                               mediaHTML: imageTag(data: data, action: "local-pdf:\(index)", alt: alt),
                               anchors: [:], pdfDisplayMode: pdfDisplayMode)
            }
        } else {
            guard book.chapters.indices.contains(index) else { throw LocalBookImportError.invalid("章节不存在。") }
            result = try parse(index: index, images: true)
        }
        cache[key] = result; touch(key)
        // Keep only the current vicinity. A picture-heavy EPUB must not retain its entire decoded book.
        while recent.count > 3 { cache.removeValue(forKey: recent.removeFirst()) }
        return result
    }

    func speechText(at index: Int) throws -> String {
        try Task.checkCancellation()
        guard book.format != .pdf else {
            if pdf == nil { pdf = PDFDocument(url: directoryURL.appendingPathComponent("original.pdf")) }
            guard let page = pdf?.page(at: index),
                  let text = PDFPageTextReflowExtractor.extractReflowText(from: page), !text.isEmpty else {
                throw LocalBookImportError.invalid("第 \(index + 1) 页没有可朗读的文字层。扫描图片 PDF 需要先识别文字。")
            }
            return text
        }
        guard book.chapters.indices.contains(index) else {
            throw LocalBookImportError.invalid("章节不存在。")
        }
        return try (cache[CacheKey(index: index, pdfDisplayMode: .original)] ?? parse(index: index, images: false)).speechText
    }

    private func touch(_ key: CacheKey) { recent.removeAll { $0 == key }; recent.append(key) }
    private func imageTag(data: Data, action: String, alt: String, mimeType: String = "image/jpeg") -> String {
        let options = (JSONSafeValue.string(from: ["click": action, "style": "full", "alt": alt]) ?? "{}").replacingOccurrences(of: ">", with: "\\u003e").replacingOccurrences(of: "<", with: "\\u003c")
        // Native media metadata stays outside the HTML attribute, matching the existing reader protocol.
        return "<img src=\"data:\(mimeType);base64,\(data.base64EncodedString()),\(options)\">"
    }

    private func rasterThumbnail(at url: URL) -> Data? {
        if let cached = rasterThumbnails.object(forKey: url as NSURL) { return cached as Data }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: 1800,
                kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary),
              let bytes = UIImage(cgImage: image).jpegData(compressionQuality: 0.85) else { return nil }
        rasterThumbnails.setObject(bytes as NSData, forKey: url as NSURL, cost: bytes.count)
        return bytes
    }

    private static func hasLocalMediaSource(_ element: Element, relativeTo document: URL, in root: URL) throws -> Bool {
        let primary = try element.attr("src")
        let sources = primary.isEmpty
            ? try element.children().array().filter { $0.tagName() == "source" }.map { try $0.attr("src") }
            : [primary]
        return sources.contains { source in
            guard !source.isEmpty, let url = URL(string: source, relativeTo: document)?.absoluteURL,
                  let localURL = try? LocalBookFiles.resource(url, in: root) else { return false }
            return (try? localURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
        }
    }

    private func readDocument(at url: URL) throws -> Document {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        guard ((attributes[.size] as? NSNumber)?.intValue ?? Int.max) <= 64 * 1024 * 1024 else {
            throw LocalBookImportError.invalid("本章资源过大，无法读取。")
        }
        let data = try Data(contentsOf: url)
        guard let html = LocalTextEncodingDecoder.decodeHTML(data) else {
            throw LocalBookImportError.invalid("本章文字编码无法读取。")
        }
        let document = try SwiftSoup.parse(html)
        try document.select("script,style,noscript,iframe").remove()
        return document
    }

    private func readPackedTXT(index: Int, path: String, range: LocalBook.Chapter.TXTByteRange,
                               root: URL) throws -> LocalBookPublicationChapter {
        guard range.length > 0, range.length <= LocalTXTChapterCatalog.maximumChapterBytes else {
            throw LocalBookImportError.invalid("TXT 章节索引无效，请重新识别目录。")
        }
        let storage = try LocalBookFiles.txtChapterStorage(for: path, in: root)
        let handle = try FileHandle(forReadingFrom: storage)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        guard range.offset <= size, UInt64(range.length) <= size - range.offset else {
            throw LocalBookImportError.invalid("TXT 章节索引不完整，请重新识别目录。")
        }
        try handle.seek(toOffset: range.offset)
        guard let data = try handle.read(upToCount: range.length), data.count == range.length,
              let raw = String(data: data, encoding: .utf8) else {
            throw LocalBookImportError.invalid("TXT 章节数据不完整，请重新识别目录。")
        }
        let lines = raw.split(separator: "\n").lazy
            .map { Self.normalizedTextNode(String($0), trimLeadingSpace: true) }
            .filter { !$0.isEmpty }
        let text = ContentCleaner.mergeOrphanClosingPunctuationLines(lines.joined(separator: "\n") + "\n")
        return .init(index: index, path: path, text: text, mediaHTML: "", anchors: [:])
    }

    private static func normalizedTextNode(_ value: String, trimLeadingSpace: Bool) -> String {
        let text = value.replacingOccurrences(of: "[\\s\u{00a0}]+", with: " ", options: .regularExpression)
        return trimLeadingSpace ? String(text.drop(while: { $0 == " " })) : text
    }

    /// Notes in a separate XHTML file are loaded only when the reader taps their reference.
    func resolveFootnote(_ note: LocalBookPublicationChapter.FootnoteData) throws -> LocalBookPublicationChapter.FootnoteData? {
        if note.body != nil { return note }
        try Task.checkCancellation()
        let root = directoryURL.appendingPathComponent("contents", isDirectory: true)
        let url = try LocalBookFiles.resource(note.targetPath, in: root)
        guard ["xhtml", "html", "htm", "xml"].contains(url.pathExtension.lowercased()),
              let fragment = URLComponents(url: url, resolvingAgainstBaseURL: true)?.fragment else { return nil }
        let document = try readDocument(at: url)
        // SwiftSoup nodes hold weak parent links. Keep the document alive during the ancestor walk.
        return try withExtendedLifetime(document) {
            guard let target = try document.getElementById(fragment), let body = Self.noteBody(target) else { return nil }
            return .init(id: note.id, title: note.title, body: body, targetPath: note.targetPath, canNavigate: !Self.isHidden(target))
        }
    }

    private static func noteBody(_ element: Element) -> String? {
        guard let text = try? element.text().trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, text.count <= 2000 else { return nil }
        return text
    }

    private func parse(index: Int, images: Bool) throws -> LocalBookPublicationChapter {
        try Task.checkCancellation()
        let chapter = book.chapters[index]
        let path = chapter.path
        let root = directoryURL.appendingPathComponent("contents", isDirectory: true)
        if book.format == .txt, let range = chapter.txtByteRange {
            return try readPackedTXT(index: index, path: path, range: range, root: root)
        }
        let url = try LocalBookFiles.resource(path, in: root)
        let document = try readDocument(at: url)
        let indexedFootnotes = Self.extractFootnoteBodies(in: document)
        try document.select("[hidden],[aria-hidden=true]").remove()
        guard let body = document.body() ?? document.children().first() else { throw LocalBookImportError.invalid("本章没有正文。") }
        if Self.hasReadableContentExcludingNav(in: body) {
            try body.select("nav").remove()
        }
        let blocks: Set<String> = ["p", "div", "section", "article", "h1", "h2", "h3", "h4", "h5", "h6", "li", "blockquote", "pre", "tr", "br", "hr"]
        var stack: [(Node, Bool)] = [(body, false)]
        var output = "", media = "", anchors: [String: Int] = [:], visits = 0, imageBytes = 0
        var footnotes: [String: LocalBookPublicationChapter.FootnoteData] = [:]
        var tables: [String: LocalBookPublicationChapter.TableData] = [:]
        var chapterImages: [LocalBookPublicationChapter.ChapterImage] = []
        var seenChapterImagePaths = Set<String>()
        func newline() { if !output.isEmpty, !output.hasSuffix("\n") { output += "\n" } }
        while let (node, exiting) = stack.popLast() {
            visits += 1
            guard visits <= 400_000 else { throw LocalBookImportError.invalid("本章结构过于复杂。") }
            if visits % 256 == 0 { try Task.checkCancellation() }
            let element = node as? Element
            let tag = element?.tagName().lowercased() ?? ""
            let block = blocks.contains(tag)
            if exiting {
                if tag == "a", let element, let href = try? element.attr("href"), !href.isEmpty,
                   let destination = URL(string: href, relativeTo: url)?.absoluteURL, destination.isFileURL,
                   destination.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") {
                    let relative = String(destination.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
                        + (destination.fragment.map { "#" + $0 } ?? "")
                    _ = try LocalBookFiles.resource(relative, in: root)
                    let isSameFile = destination.standardizedFileURL.path == url.standardizedFileURL.path
                    let fragment = URLComponents(url: destination, resolvingAgainstBaseURL: true)?.fragment
                    let explicitNoteref = Self.isFootnoteLink(element)
                    let localNote = isSameFile ? fragment.flatMap { indexedFootnotes[$0] } : nil
                    if let fragment, !fragment.isEmpty, localNote != nil || explicitNoteref {
                        let noteID = "fn-\(footnotes.count + 1)"
                        let label = ((try? element.text()) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        footnotes[noteID] = .init(
                            id: noteID,
                            title: label.isEmpty ? "注释" : label,
                            body: localNote?.body,
                            targetPath: relative,
                            canNavigate: localNote?.visible ?? true
                        )
                        if images {
                            let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='26' height='24'><rect x='1' y='3' width='24' height='18' rx='5' fill='none' stroke='currentColor' stroke-width='1.5'/><text x='13' y='16' text-anchor='middle' font-size='12' fill='currentColor'>注</text></svg>"
                            let description = label.isEmpty ? "查看注释" : "查看注释，" + label
                            let options = (JSONSafeValue.string(from: ["click": "local-footnote:" + noteID, "style": "TEXT", "alt": description]) ?? "{}")
                                .replacingOccurrences(of: ">", with: "\\u003e").replacingOccurrences(of: "<", with: "\\u003c")
                            media += "<img src=\"data:image/svg+xml;base64,\(Data(svg.utf8).base64EncodedString()),\(options)\">"
                        }
                        output += "\u{fffc}"
                    } else {
                        if images {
                            let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='24' height='24'><text x='2' y='19' font-size='20'>↗</text></svg>"
                            let options = JSONSafeValue.string(from: ["click": "local-link:" + relative, "style": "TEXT", "alt": "打开书内链接"]) ?? "{}"
                            media += "<img src=\"data:image/svg+xml;base64,\(Data(svg.utf8).base64EncodedString()),\(options)\">"
                        }
                        output += "\u{fffc}"
                    }
                }
                if block { newline() }; continue
            }
            if block { newline() }
            if let element {
                for key in ["id", "name"] {
                    let anchor = try element.attr(key)
                    if !anchor.isEmpty, anchors[anchor] == nil { anchors[anchor] = output.utf16.count }
                }
                if tag == "table", let parsedTable = Self.extractTable(from: element, id: "tbl-\(tables.count + 1)") {
                    newline()
                    tables[parsedTable.id] = parsedTable
                    if images {
                        let colCount = max(parsedTable.headers.count, parsedTable.rows.map(\.count).max() ?? 0)
                        let rowCount = parsedTable.rows.count + (parsedTable.headers.isEmpty ? 0 : 1)
                        let title = parsedTable.caption ?? "表格"
                        let svgTitle = title
                            .replacingOccurrences(of: "&", with: "&amp;")
                            .replacingOccurrences(of: "<", with: "&lt;")
                            .replacingOccurrences(of: ">", with: "&gt;")
                        let dimensions = "\(rowCount)行 × \(colCount)列（点按查看）"
                        let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='320' height='46'><rect x='1' y='1' width='318' height='44' rx='8' fill='none' stroke='currentColor' stroke-opacity='0.35' stroke-width='1.2'/><text x='16' y='28' font-size='14' fill='currentColor'>\(svgTitle) · \(dimensions)</text></svg>"
                        let options = (JSONSafeValue.string(from: ["click": "local-table:" + parsedTable.id, "style": "full", "alt": "\(title) · \(dimensions)"]) ?? "{}")
                            .replacingOccurrences(of: ">", with: "\\u003e").replacingOccurrences(of: "<", with: "\\u003c")
                        media += "<img src=\"data:image/svg+xml;base64,\(Data(svg.utf8).base64EncodedString()),\(options)\">"
                    }
                    // Traverse the cells as well so their text, links and anchors stay available to speech and selection.
                    output += "\u{fffc}"
                    newline()
                }
                if (tag == "audio" || tag == "video"), try Self.hasLocalMediaSource(element, relativeTo: url, in: root) {
                    newline()
                    if images {
                        let label = tag == "audio" ? "在原书中播放音频" : "在原书中播放视频"
                        let svg = "<svg xmlns='http://www.w3.org/2000/svg' width='240' height='40'><rect x='1' y='1' width='238' height='38' rx='6' fill='none' stroke='currentColor'/><path d='M14 11 L27 20 L14 29 Z' fill='currentColor'/><text x='35' y='25' font-size='14' fill='currentColor'>\(label)</text></svg>"
                        media += imageTag(data: Data(svg.utf8), action: "local-epub-media", alt: label, mimeType: "image/svg+xml")
                    }
                    output += "\u{fffc}"
                    newline()
                    continue
                }
                if tag == "img" || tag == "image" {
                    newline()
                    // SVG 2 起 `<image>` 用标准的 `href`，旧书多写 `xlink:href`，两种都认。
                    let src = tag == "image"
                        ? try [element.attr("xlink:href"), element.attr("href")].first { !$0.isEmpty } ?? ""
                        : try element.attr("src")
                    let alt = try element.attr("alt")
                    if images {
                        guard let resource = URL(string: src, relativeTo: url)?.absoluteURL, resource.isFileURL,
                              resource.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") else {
                            output += alt.isEmpty ? "[图片不可用]" : "[\(alt)]"; newline(); continue
                        }
                        let relative = String(resource.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
                        let safeURL = try LocalBookFiles.resource(relative, in: root)
                        let imageSize = ((try FileManager.default.attributesOfItem(atPath: safeURL.path))[.size] as? NSNumber)?.intValue ?? Int.max
                        guard imageSize <= 32 * 1024 * 1024 else { throw LocalBookImportError.invalid("书籍插图过大，请使用原书页面查看。") }
                        if seenChapterImagePaths.insert(relative).inserted {
                            chapterImages.append(.init(path: relative, alt: alt))
                        }
                        if safeURL.pathExtension.lowercased() == "svg" {
                            let bytes = try Data(contentsOf: safeURL)
                            guard bytes.count <= 1_000_000, imageBytes + bytes.count <= 16 * 1024 * 1024 else { throw LocalBookImportError.invalid("本章矢量图片过大。") }
                            imageBytes += bytes.count
                            let options = (JSONSafeValue.string(from: ["click": "local-image:" + relative, "style": "full", "alt": alt.isEmpty ? "书籍插图，点按查看" : alt]) ?? "{}").replacingOccurrences(of: ">", with: "\\u003e").replacingOccurrences(of: "<", with: "\\u003c")
                            media += "<img src=\"data:image/svg+xml;base64,\(bytes.base64EncodedString()),\(options)\">"
                            output += "\u{fffc}"; newline(); continue
                        }
                        guard let bytes = rasterThumbnail(at: safeURL),
                              imageBytes + bytes.count <= 16 * 1024 * 1024 else {
                            throw LocalBookImportError.invalid("本章图片无法读取或过大，请使用原书页面查看。")
                        }
                        imageBytes += bytes.count
                        media += imageTag(data: bytes, action: "local-image:" + relative, alt: alt.isEmpty ? "书籍插图，点按查看" : alt)
                    } else {
                        // Resolve availability identically so speech and display offsets remain aligned.
                        guard let resource = URL(string: src, relativeTo: url)?.absoluteURL, resource.isFileURL,
                              resource.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") else {
                            output += alt.isEmpty ? "[图片不可用]" : "[\(alt)]"; newline(); continue
                        }
                    }
                    output += "\u{fffc}"; newline(); continue
                }
            }
            if let node = node as? TextNode {
                output += Self.normalizedTextNode(node.getWholeText(),
                                                  trimLeadingSpace: output.isEmpty || output.hasSuffix("\n") || output.hasSuffix(" "))
                continue
            }
            stack.append((node, true))
            for child in node.getChildNodes().reversed() { stack.append((child, false)) }
        }
        let orphanDeletions = ContentCleaner.orphanClosingPunctuationDeletionRanges(in: output)
        if !orphanDeletions.isEmpty {
            output = ContentCleaner.applyingDeletions(orphanDeletions, to: output)
            if !anchors.isEmpty {
                anchors = anchors.mapValues { ContentCleaner.adjustedUTF16Offset($0, afterDeleting: orphanDeletions) }
            }
        }
        if output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let pageTitle = (try? document.title())?.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackName = (pageTitle?.isEmpty == false ? pageTitle : nil)
                ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            let label = fallbackName.isEmpty ? "原书页面" : fallbackName
            output = "[\(label)]\n\n本页无可提取的纯文本，请点工具栏“原书”查看原版页面，或继续向后翻页。"
        }
        return .init(
            index: index,
            path: path,
            text: output,
            mediaHTML: media,
            anchors: anchors,
            footnotes: footnotes,
            tables: tables,
            chapterImages: chapterImages
        )
    }

    private static func isFootnoteLink(_ element: Element) -> Bool {
        let epubType = ((try? element.attr("epub:type")) ?? "").lowercased()
        let role = ((try? element.attr("role")) ?? "").lowercased()
        let cssClass = ((try? element.attr("class")) ?? "").lowercased()
        return epubType.contains("noteref")
            || role.contains("doc-noteref")
            || cssClass.contains("noteref")
            || cssClass.contains("footnote")
    }

    private static func isHidden(_ element: Element) -> Bool {
        var current: Element? = element
        while let node = current {
            if node.hasAttr("hidden") || (try? node.attr("aria-hidden").lowercased()) == "true" { return true }
            current = node.parent()
        }
        return false
    }

    private static func extractFootnoteBodies(in document: Document) -> [String: (body: String, visible: Bool)] {
        var result: [String: (body: String, visible: Bool)] = [:]
        guard let candidates = try? document.select("[id]") else { return result }
        for el in candidates.array() {
            guard let id = try? el.attr("id"), !id.isEmpty else { continue }
            let epubType = ((try? el.attr("epub:type")) ?? "").lowercased()
            let role = ((try? el.attr("role")) ?? "").lowercased()
            let cssClass = ((try? el.attr("class")) ?? "").lowercased()
            let isNote = epubType.contains("footnote") || epubType.contains("endnote") || epubType.contains("rearnote")
                || role.contains("doc-footnote") || role.contains("doc-endnote")
                || cssClass.contains("footnote") || cssClass.contains("endnote")
            guard isNote else { continue }
            guard let text = noteBody(el) else { continue }
            result[id] = (text, !isHidden(el))
        }
        return result
    }

    private static func extractTable(from element: Element, id: String) -> LocalBookPublicationChapter.TableData? {
        // A layout table may contain other independent tables or an illustration.
        guard (try? element.select("img, image").isEmpty()) == true else { return nil }
        var tableRows: [Element] = []
        for child in element.children().array() {
            switch child.tagName().lowercased() {
            case "tr": tableRows.append(child)
            case "thead", "tbody", "tfoot":
                tableRows.append(contentsOf: child.children().array().filter { $0.tagName().lowercased() == "tr" })
            default: break
            }
        }
        guard !tableRows.isEmpty else { return nil }
        let caption = try? element.select("caption").first()?.text().trimmingCharacters(in: .whitespacesAndNewlines)
        var headers: [[String]] = [], rows: [[String]] = []
        var carried: [Int: (text: String, remaining: Int)] = [:]
        var group: Element?
        var sourceCells = 0, expandedCells = 0
        for (index, row) in tableRows.enumerated() {
            let parent = row.parent()
            if group !== parent { carried.removeAll(); group = parent }
            var grid = carried.mapValues(\.text)
            carried = carried.compactMapValues { $0.remaining > 1 ? ($0.text, $0.remaining - 1) : nil }
            let cells = row.children().array().filter { ["td", "th"].contains($0.tagName().lowercased()) }
            var column = 0
            for cell in cells {
                guard (try? cell.select("table").isEmpty()) == true else { return nil }
                while grid[column] != nil { column += 1 }
                let width = max(1, Int((try? cell.attr("colspan")) ?? "") ?? 1)
                let height = Int((try? cell.attr("rowspan")) ?? "") ?? 1
                // Keep oversized or overlapping grids in the ordinary text traversal.
                guard width <= 128 - column else { return nil }
                let value = (try? cell.text()) ?? ""
                for col in column..<(column + width) {
                    guard grid[col] == nil else { return nil }
                    grid[col] = value
                    if height == 0 || height > 1 { carried[col] = (value, height == 0 ? tableRows.count : height - 1) }
                }
                column += width
            }
            guard let last = grid.keys.max() else { continue }
            sourceCells += cells.count
            expandedCells += last + 1
            guard expandedCells <= 50_000 else { return nil }
            let values = (0...last).map { grid[$0] ?? "" }
            if parent?.tagName().lowercased() == "thead" || (index == 0 && cells.allSatisfy({ $0.tagName().lowercased() == "th" })) {
                headers.append(values)
            } else {
                rows.append(values)
            }
        }
        guard sourceCells >= 2 else { return nil }
        let columnHeaders = (0..<(headers.map(\.count).max() ?? 0)).map { column in
            var labels: [String] = []
            for row in headers where column < row.count && !row[column].isEmpty && labels.last != row[column] {
                labels.append(row[column])
            }
            return labels.joined(separator: " / ")
        }
        return .init(id: id, caption: caption, headers: columnHeaders, rows: rows)
    }

    private static func hasReadableContentExcludingNav(in root: Element) -> Bool {
        var stack: [Node] = [root]
        while let node = stack.popLast() {
            if let element = node as? Element {
                let tag = element.tagName().lowercased()
                if tag == "nav" { continue }
                if tag == "img" || tag == "image" { return true }
                stack.append(contentsOf: element.getChildNodes())
            } else if let text = node as? TextNode,
                      !text.getWholeText().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return true
            }
        }
        return false
    }
}
