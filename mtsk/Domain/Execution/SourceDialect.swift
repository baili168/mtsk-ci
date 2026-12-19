//
//  SourceDialect.swift
//  mtsk
//
//  Minimal execution-dialect seam for source routing. The coordinator only
//  needs to know whether a dialect can satisfy the prepare/commit capabilities
//  it uses; engine internals stay where they are.
//

import Foundation

/// The execution dialect a normalized source belongs to.
enum SourceDialect: String, CaseIterable, Equatable, Sendable {
    /// Reading/Legado rule engine.
    case legado
    /// Native Xiangse/XBS kernel.
    case xbs
    /// Single-file `mainJs` JavaScript source.
    case js

    struct Capabilities: OptionSet, Hashable, Sendable {
        let rawValue: Int

        static let bookDetail = Capabilities(rawValue: 1 << 0)
        static let chapterList = Capabilities(rawValue: 1 << 1)
        static let chapterContent = Capabilities(rawValue: 1 << 2)
        /// The source can answer a reader content precheck through the shared
        /// chapter-content pipeline.
        static let contentPrecheck = Capabilities(rawValue: 1 << 3)
        static let bookWorld = Capabilities(rawValue: 1 << 4)
    }

    var capabilities: Capabilities {
        switch self {
        case .legado:
            return [.bookDetail, .chapterList, .chapterContent, .contentPrecheck, .bookWorld]
        case .xbs:
            return [.bookDetail, .chapterList, .chapterContent, .contentPrecheck, .bookWorld]
        case .js:
            return [.bookDetail, .chapterList, .chapterContent, .contentPrecheck, .bookWorld]
        }
    }
}

/// Maps a normalized source onto its execution dialect. Only self-declared
/// fields are inspected: `ruleEngine` first, then `mainJs`, then the legacy
/// media-type shape used by native rows that predate an engine stamp.
enum SourceExecutionRouting {
    static func dialect(for source: NormalizedBookSource) -> SourceDialect {
        if isNativeXiangse(ruleEngine: source.ruleEngine) {
            return .xbs
        }
        if let mainJs = source.legadoSource?.mainJs,
           !mainJs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .js
        }
        if source.legadoSource == nil {
            // Rows produced by the native normalizer always have a nil Legado
            // payload. Older video/audio/image rows may miss the engine stamp;
            // their media sourceType still identifies the native kernel.
            switch normalizedSourceType(source.sourceType) {
            case "image", "audio", "video":
                return .xbs
            default:
                break
            }
        }
        return .legado
    }

    private static func isNativeXiangse(ruleEngine: String?) -> Bool {
        guard let ruleEngine = ruleEngine?.trimmingCharacters(in: .whitespacesAndNewlines),
              !ruleEngine.isEmpty else { return false }
        return ruleEngine == "xiangse-adapter" || ruleEngine == "legacy-xiangse"
    }
}
