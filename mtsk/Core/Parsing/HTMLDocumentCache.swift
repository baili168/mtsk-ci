//
//  HTMLDocumentCache.swift
//  mtsk
//
//  Bounded, thread-safe read-only cache for parsed SwiftSoup Documents.
//  Eliminates repeated HTML/XML parsing when multiple Legado selectors
//  query the same page or element fragment.
//

import Foundation
import SwiftSoup

enum HTMLDocumentParseKind: UInt8, Hashable, Sendable {
    case htmlDocument = 0
    case xmlDocument = 1
    case htmlBodyFragment = 2
    case htmlBodyFragmentNoPrettyPrint = 3
}

/// Bounded read-only cache of parsed `SwiftSoup.Document` instances.
///
/// Every cached document carries its own `NSLock`, so read-only queries on the
/// same HTML page are serialized safely while queries on distinct pages execute
/// concurrently. Callers that mutate the DOM (such as removing `<script>` tags)
/// must parse a fresh document instead of mutating a cached instance.
final class HTMLDocumentCache: @unchecked Sendable {
    static let shared = HTMLDocumentCache(registerForMemoryPressure: true)

    /// Upper bound for a single HTML document eligible for caching (4 MB UTF-8).
    static let defaultMaxDocumentBytes = 4 * 1024 * 1024
    static let defaultCountLimit = 32
    static let defaultTotalCostLimit = 16 * 1024 * 1024

    private final class CacheKey: NSObject {
        let html: String
        let kind: HTMLDocumentParseKind
        let cachedHash: Int

        init(html: String, kind: HTMLDocumentParseKind) {
            self.kind = kind
            var utf8HTML = html
            var hasher = Hasher()
            hasher.combine(kind.rawValue)
            utf8HTML.withUTF8 { bytes in
                hasher.combine(bytes.count)
                hasher.combine(bytes: UnsafeRawBufferPointer(bytes))
            }
            self.html = utf8HTML
            self.cachedHash = hasher.finalize()
        }

        override var hash: Int { cachedHash }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? CacheKey else { return false }
            // Swift String equality folds canonically equivalent spellings.
            // Selectors can return verbatim attribute values and URL bytes.
            return kind == other.kind && html.utf8.elementsEqual(other.html.utf8)
        }
    }

    private final class CachedEntry {
        let lock = NSLock()
        private var document: Document?

        func document(parsing parser: () throws -> Document) throws -> Document {
            if let document {
                return document
            }
            let parsed = try parser()
            self.document = parsed
            return parsed
        }
    }

    private let cache = NSCache<CacheKey, CachedEntry>()
    private let lookupLock = NSLock()
    private let maxDocumentBytes: Int
    private let memoryPressureHandlerKey: String?
    private let statsLock = NSLock()
    private var _hitCount = 0
    private var _missCount = 0

    var hitCount: Int {
        statsLock.lock()
        defer { statsLock.unlock() }
        return _hitCount
    }

    var missCount: Int {
        statsLock.lock()
        defer { statsLock.unlock() }
        return _missCount
    }

    init(
        countLimit: Int = HTMLDocumentCache.defaultCountLimit,
        totalCostLimit: Int = HTMLDocumentCache.defaultTotalCostLimit,
        maxDocumentBytes: Int = HTMLDocumentCache.defaultMaxDocumentBytes,
        registerForMemoryPressure: Bool = false
    ) {
        self.maxDocumentBytes = maxDocumentBytes
        self.memoryPressureHandlerKey = registerForMemoryPressure
            ? "HTMLDocumentCache-\(UUID().uuidString)"
            : nil
        cache.countLimit = countLimit
        cache.totalCostLimit = totalCostLimit
        if let memoryPressureHandlerKey {
            MemoryPressureCoordinator.shared.registerHandler(name: memoryPressureHandlerKey) { [weak self] in
                self?.removeAll()
            }
        }
    }

    deinit {
        if let memoryPressureHandlerKey {
            MemoryPressureCoordinator.shared.unregisterHandler(name: memoryPressureHandlerKey)
        }
    }

    /// Executes `body` against a cached read-only `SwiftSoup.Document`.
    /// Callers must NOT mutate the provided document.
    func withDocument<T>(
        html: String,
        kind: HTMLDocumentParseKind,
        _ body: (Document) throws -> T
    ) throws -> T {
        let byteCount = html.utf8.count
        guard byteCount <= maxDocumentBytes else {
            recordMiss()
            let document = try Self.parse(html: html, kind: kind)
            return try body(document)
        }

        let key = CacheKey(html: html, kind: kind)
        let entry: CachedEntry
        let isHit: Bool

        lookupLock.lock()
        if let existing = cache.object(forKey: key) {
            entry = existing
            isHit = true
        } else {
            let fresh = CachedEntry()
            cache.setObject(fresh, forKey: key, cost: max(1, byteCount))
            entry = fresh
            isHit = false
        }
        lookupLock.unlock()

        if isHit {
            recordHit()
        } else {
            recordMiss()
        }

        entry.lock.lock()
        defer { entry.lock.unlock() }
        do {
            let document = try entry.document {
                try Self.parse(html: html, kind: kind)
            }
            return try body(document)
        } catch {
            // If parsing failed on a fresh placeholder, evict it so a later
            // attempt does not hold a broken empty entry.
            if !isHit {
                lookupLock.lock()
                if cache.object(forKey: key) === entry {
                    cache.removeObject(forKey: key)
                }
                lookupLock.unlock()
            }
            throw error
        }
    }

    func removeAll() {
        cache.removeAllObjects()
    }

    func resetStats() {
        statsLock.lock()
        _hitCount = 0
        _missCount = 0
        statsLock.unlock()
    }

    private func recordHit() {
        statsLock.lock()
        _hitCount += 1
        statsLock.unlock()
    }

    private func recordMiss() {
        statsLock.lock()
        _missCount += 1
        statsLock.unlock()
    }

    private static func parse(html: String, kind: HTMLDocumentParseKind) throws -> Document {
        switch kind {
        case .htmlDocument:
            return try SwiftSoup.parse(html)
        case .xmlDocument:
            return try SwiftSoup.parse(html, "", Parser.xmlParser())
        case .htmlBodyFragment:
            return try SwiftSoup.parseBodyFragment(html, "")
        case .htmlBodyFragmentNoPrettyPrint:
            let document = try SwiftSoup.parseBodyFragment(html, "")
            document.outputSettings().prettyPrint(pretty: false)
            return document
        }
    }
}
