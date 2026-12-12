import Foundation
import CryptoKit

/// A role references an existing credential-backed profile; credentials are never duplicated.
struct SpeechRole: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var profileID: UUID?
    var voice = ""
    var automaticKey: String?
    var traits: SpeechRoleTraits?
    var usesAgeAdjustment: Bool?
    var manuallyConfigured: Bool?
    /// Age used for the initial automatic voice. The character traits can improve later.
    var automaticVoiceAge: SpeechRoleAge?
    var aliases: [String]?
    /// Independent of the user's offline voice. Persist once per canonical role in this book.
    var officialVoice: String?
    var officialVoiceConfirmed: Bool?
    /// Confirmed voices for separately selectable synthesis profiles.
    var castVoices: [String: String]?

    var acceptsOfficialVoiceSuggestion: Bool {
        officialVoiceConfirmed != true && manuallyConfigured != true &&
            (followsOfficialCast || (profileID == nil && voice.isEmpty))
    }

    var followsOfficialCast: Bool {
        automaticKey != nil && manuallyConfigured != true && (profileID == nil || profileID == TTSProviderProfile.defaultSystem.id)
    }

    var primaryNames: [String] {
        if let automaticKey { return [name, automaticKey] }
        return [name]
    }

    var attributionNames: [String] { primaryNames + (aliases ?? []) }

    func profile(in profiles: [TTSProviderProfile], fallback: TTSProviderProfile) -> TTSProviderProfile? {
        if manuallyConfigured != true, let chosen = castVoices?[fallback.id.uuidString] {
            var result = fallback
            result.voice = chosen
            return result
        }
        if fallback.isOfficial && (followsOfficialCast || (officialVoiceConfirmed == true && profileID == nil && voice.isEmpty)) {
            var official = fallback
            if let officialVoice { official.voice = officialVoice }
            return official
        }
        var result: TTSProviderProfile
        if let profileID {
            if let configured = profiles.first(where: { $0.id == profileID && $0.isEnabled }) {
                // A model's numeric speaker ID is not an iOS voice identifier.
                guard configured.kind.isAvailableInBuild else { return SpeechAccessPolicy.systemFallbackProfile(in: profiles) }
                result = configured
            } else if profileID == TTSProviderProfile.defaultSystem.id {
                // The built-in offline engine has no credentials and remains available without a saved preset.
                result = .defaultSystem
            } else { return nil }
        } else {
            result = fallback
        }
        if !voice.isEmpty { result.voice = voice }
        if usesAgeAdjustment == true, result.kind == .system {
            let age = manuallyConfigured == true ? traits?.age : automaticVoiceAge ?? traits?.age
            switch age {
            case .child: result.synthesisOptions.pitch = 1.15
            case .elder: result.synthesisOptions.pitch = 0.9
            default: break
            }
        }
        return result
    }
}

struct SpeechRoleAnnotation: Identifiable, Codable, Equatable, Sendable {
    var id = UUID()
    let sourceID: String
    let chapterID: String
    let chapterDigest: String
    var location: Int
    var length: Int
    var text: String
    var roleID: UUID
    /// Missing in v1 documents means a manual annotation.
    var origin: SpeechRoleAnnotationOrigin?
    var range: NSRange { NSRange(location: location, length: length) }
}

enum SpeechRoleIdentityError: LocalizedError, Equatable {
    case roleUnavailable
    case invalidName
    case invalidAlias
    case nameInUse(String, role: String)

    var errorDescription: String? {
        switch self {
        case .invalidName: String(localized: "请输入角色名，最多 40 字。旁白和代词不能用作角色名。")
        case .roleUnavailable: String(localized: "角色已变更，请重新选择。")
        case .invalidAlias: String(localized: "别名最多 40 字，且不能使用旁白或代词。")
        case .nameInUse(let name, let role): String(localized: "“\(name)”已属于“\(role)”。")
        }
    }
}

struct SpeechRoleConfiguration: Codable, Equatable, Sendable {
    // Identities are scoped to a book. Two reads of a new, unsaved book must agree on its narrator.
    var narrator = SpeechRole(id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)), name: "旁白")
    var roles: [SpeechRole] = []
    var annotations: [SpeechRoleAnnotation] = []
    var listeningMode: SpeechListeningMode?
    var singleProfileID: UUID?
    var singleVoice: String?
    var castProfileID: UUID?
    var recognitionSource: SpeechBookRecognition?
    var automaticEnabled: Bool?
    var analyzedChapters: [String: String]?
    var isAutomaticEnabled: Bool { automaticEnabled ?? true }
    var knownSpeakerNames: [String] { roles.flatMap(\.attributionNames) }

    var singleVoicePlayback: SpeechRoleConfiguration {
        .init(listeningMode: .single, singleProfileID: singleProfileID, singleVoice: singleVoice)
    }

    var speakerRoleIndices: [String: Int] {
        var indices: [String: Int] = [:]
        for index in roles.indices {
            for name in roles[index].primaryNames {
                let key = Self.speakerNameKey(name)
                if indices[key] == nil { indices[key] = index }
            }
        }
        for index in roles.indices {
            for alias in roles[index].aliases ?? [] {
                let key = Self.speakerNameKey(alias)
                if indices[key] == nil { indices[key] = index }
            }
        }
        return indices
    }

    private static let ambiguousNames: Set<String> = [
        "旁白", "narrator", "未知", "unknown", "我", "你", "他", "她", "它",
        "我们", "你们", "他们", "她们", "它们", "有人", "大家", "自己", "他说", "她说", "上写", "上寫"
    ]

    static func speakerNameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
    }

    static func isExplicitSpeakerName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 40 && !name.contains(where: \.isNewline)
            && !ambiguousNames.contains(name.lowercased())
    }

    static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Inline image placeholders occupy one UTF-16 unit in the reader and a space in speech.
    static func chapterDigest(_ text: String) -> String {
        digest(text.replacingOccurrences(of: "\u{fffc}", with: " "))
    }

    /// Local reader uses "local" while persisted speech descriptors intentionally use "".
    static func sourceID(_ sourceID: String, bookID: String) -> String {
        bookID.hasPrefix("local-book::") && sourceID == "local" ? "" : sourceID
    }

    func assignedRanges(sourceID: String, chapterID: String, digest: String, length: Int) -> [NSRange] {
        annotations.compactMap { annotation in
            guard annotation.sourceID == sourceID, annotation.chapterID == chapterID, annotation.chapterDigest == digest,
                  annotation.location >= 0, annotation.length > 0, annotation.location <= length,
                  annotation.length <= length - annotation.location else { return nil }
            return annotation.range
        }
    }

    static func uncoveredRanges(in range: NSRange, assigned: [NSRange]) -> [NSRange] {
        assigned.reduce([range]) { remaining, assignedRange in
            remaining.flatMap { range -> [NSRange] in
                let overlap = NSIntersectionRange(range, assignedRange)
                guard overlap.length > 0 else { return [range] }
                return [NSRange(location: range.location, length: overlap.location - range.location),
                        NSRange(location: NSMaxRange(overlap), length: NSMaxRange(range) - NSMaxRange(overlap))]
                    .filter { $0.length > 0 }
            }
        }
    }

    /// New assignments replace only the overlapping portion, keeping either side intact.
    mutating func assign(roleID: UUID?, sourceID: String, chapterID: String, text: String, range: NSRange) {
        let ns = text as NSString
        guard range.location >= 0, range.length > 0, range.location <= ns.length,
              range.length <= ns.length - range.location,
              ns.rangeOfComposedCharacterSequences(for: range) == range,
              roleID == nil || roles.contains(where: { $0.id == roleID }) else { return }
        let digest = Self.chapterDigest(text)
        annotations = annotations.flatMap { old -> [SpeechRoleAnnotation] in
            guard old.location >= 0, old.length > 0, old.location <= Int.max - old.length else { return [] }
            if old.chapterDigest == digest {
                guard old.location <= ns.length, old.length <= ns.length - old.location else { return [] }
            }
            guard old.sourceID == sourceID, old.chapterID == chapterID,
                  old.chapterDigest == digest, NSIntersectionRange(old.range, range).length > 0 else { return [old] }
            var remainder: [SpeechRoleAnnotation] = []
            for part in [NSRange(location: old.location, length: max(0, range.location - old.location)),
                         NSRange(location: NSMaxRange(range), length: max(0, NSMaxRange(old.range) - NSMaxRange(range)))] where part.length > 0 {
                var kept = old
                kept.id = UUID()
                kept.location = part.location
                kept.length = part.length
                kept.text = ns.substring(with: part)
                remainder.append(kept)
            }
            return remainder
        }
        annotations.append(SpeechRoleAnnotation(sourceID: sourceID, chapterID: chapterID,
            chapterDigest: digest, location: range.location, length: range.length,
            text: ns.substring(with: range), roleID: roleID ?? narrator.id))
    }

    /// Reserve previously cast voices before assigning new characters, including roles introduced by AI confirmation.
    @discardableResult
    mutating func assignOfficialVoices(_ catalog: OfficialReaderSpeechConfig, fallback: TTSProviderProfile) -> Bool {
        guard listeningMode != .single, fallback.isOfficial else { return false }
        let localized = catalog.catalog.voices.filter { $0.language.hasPrefix("zh") }
        let pool = (localized.isEmpty ? catalog.catalog.voices : localized).sorted { $0.id < $1.id }
        var usage: [String: Int] = [:]
        if let narratorProfile = narrator.profile(in: [fallback], fallback: fallback), narratorProfile.isOfficial,
           let voice = try? catalog.voiceID(for: narratorProfile.voice) { usage[voice, default: 0] += 1 }
        for role in roles {
            if role.followsOfficialCast, let assigned = role.officialVoice, let id = try? catalog.voiceID(for: assigned) {
                usage[id, default: 0] += 1
            } else if !role.followsOfficialCast, let profile = role.profile(in: [fallback], fallback: fallback), profile.isOfficial,
                      let id = try? catalog.voiceID(for: profile.voice) {
                usage[id, default: 0] += 1
            }
        }
        var changed = false
        for index in roles.indices where roles[index].followsOfficialCast && roles[index].officialVoiceConfirmed != true {
            if let saved = roles[index].officialVoice, (try? catalog.voiceID(for: saved)) != nil { continue }
            let gender = roles[index].traits?.gender.rawValue
            let matching = pool.filter { $0.gender == gender && gender != nil && gender != "unknown" }
            let choices = matching.isEmpty ? pool : matching
            let lowest = choices.map { usage[$0.id, default: 0] }.min()
            let ties = choices.filter { usage[$0.id, default: 0] == lowest }
            guard !ties.isEmpty else { continue }
            let seed = Int(Self.digest(roles[index].automaticKey ?? roles[index].name).prefix(6), radix: 16) ?? 0
            let selected = ties[seed % ties.count].id
            roles[index].officialVoice = selected
            usage[selected, default: 0] += 1
            changed = true
        }
        return changed
    }

    @discardableResult
    mutating func confirmOfficialVoice(_ voice: String, for roleID: UUID) -> Bool {
        guard !voice.isEmpty, let index = roles.firstIndex(where: { $0.id == roleID }),
              roles[index].acceptsOfficialVoiceSuggestion else { return false }
        roles[index].officialVoice = voice
        roles[index].officialVoiceConfirmed = true
        return true
    }

    func usesOfflineCasting(fallback: TTSProviderProfile) -> Bool {
        listeningMode != .single && (castProfileID != fallback.id || fallback.kind == .system)
    }

    func profile(for roleID: UUID?, profiles: [TTSProviderProfile], fallback: TTSProviderProfile) -> TTSProviderProfile? {
        if listeningMode == .single {
            var profile = fallback
            if singleProfileID == fallback.id, let singleVoice { profile.voice = singleVoice }
            return profile
        }
        let role = roleID.flatMap { id in roles.first { $0.id == id } } ?? narrator
        if listeningMode == .multiple, castProfileID == fallback.id, !fallback.isOfficial, fallback.kind != .system,
           role.followsOfficialCast, role.castVoices?[fallback.id.uuidString] == nil { return fallback }
        return role.profile(in: profiles, fallback: fallback)
    }

    mutating func updateRoleVoice(_ updated: SpeechRole, isNew: Bool) throws {
        if updated.id == narrator.id {
            narrator = updated
            return
        }
        let index = roles.firstIndex { $0.id == updated.id }
        guard isNew == (index == nil) else { throw SpeechRoleIdentityError.roleUnavailable }
        var role = updated
        if let index {
            let aliases = Self.uniqueNames(roles[index].aliases ?? [], excluding: role.primaryNames)
            role.aliases = aliases.isEmpty ? nil : aliases
        }
        try storeRole(role, at: index)
    }

    mutating func setAliases(_ names: [String], for roleID: UUID) throws {
        guard let index = roles.firstIndex(where: { $0.id == roleID }) else {
            throw SpeechRoleIdentityError.roleUnavailable
        }
        var role = roles[index]
        let aliases = Self.uniqueNames(names, excluding: role.primaryNames)
        let previous = Set((role.aliases ?? []).map(Self.speakerNameKey))
        guard aliases.allSatisfy({ previous.contains($0) || Self.isExplicitSpeakerName($0) }) else {
            throw SpeechRoleIdentityError.invalidAlias
        }
        role.aliases = aliases.isEmpty ? nil : aliases
        try storeRole(role, at: index)
    }

    mutating func mergeRole(_ sourceID: UUID, into targetID: UUID) throws {
        guard sourceID != targetID, sourceID != narrator.id, targetID != narrator.id,
              let source = roles.firstIndex(where: { $0.id == sourceID }),
              let target = roles.firstIndex(where: { $0.id == targetID }) else {
            throw SpeechRoleIdentityError.roleUnavailable
        }
        var kept = roles[target]
        let aliases = Self.uniqueNames((kept.aliases ?? []) + roles[source].attributionNames, excluding: kept.primaryNames)
        let existing = Set(kept.attributionNames.map(Self.speakerNameKey))
        try checkNames(Set(aliases).subtracting(existing), excluding: [sourceID, targetID])
        kept.aliases = aliases.isEmpty ? nil : aliases
        roles[target] = kept
        roles.remove(at: source)
        for index in annotations.indices where annotations[index].roleID == sourceID {
            annotations[index].roleID = targetID
        }
        analyzedChapters = nil
    }

    private mutating func storeRole(_ role: SpeechRole, at index: Int?) throws {
        let priorKeys = Set((index.map { roles[$0].attributionNames } ?? []).map(Self.speakerNameKey))
        let keys = Set(role.attributionNames.map(Self.speakerNameKey))
        try checkNames(keys.subtracting(priorKeys), excluding: [role.id])
        if let index { roles[index] = role } else { roles.append(role) }
        if keys != priorKeys { analyzedChapters = nil }
    }

    private func checkNames(_ names: Set<String>, excluding ids: Set<UUID>) throws {
        guard !names.isEmpty else { return }
        for role in roles where !ids.contains(role.id) {
            if let name = role.attributionNames.first(where: { names.contains(Self.speakerNameKey($0)) }) {
                throw SpeechRoleIdentityError.nameInUse(name, role: role.name)
            }
        }
    }

    private static func uniqueNames(_ names: [String], excluding existing: [String]) -> [String] {
        var seen = Set(existing.map(speakerNameKey))
        return names.map(speakerNameKey).filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    mutating func removeRole(_ id: UUID) {
        roles.removeAll { $0.id == id }
        annotations = annotations.map { old in
            guard old.roleID == id else { return old }
            return SpeechRoleAnnotation(sourceID: old.sourceID, chapterID: old.chapterID,
                chapterDigest: old.chapterDigest, location: old.location, length: old.length,
                text: old.text, roleID: narrator.id)
        }
    }

    /// File-based providers return just one completion for an audio file. Give each sentence its
    /// own cache key and queue entry so that one completion cannot consume the rest of a paragraph.
    func playbackSegments(text: String, chapterID: String, sourceID: String, segmentChapterID: String,
                          profiles: [TTSProviderProfile], fallback: TTSProviderProfile) -> [SpeechSegment] {
        segments(text: text, chapterID: chapterID, sourceID: sourceID, segmentChapterID: segmentChapterID).flatMap { segment -> [SpeechSegment] in
            guard let first = segment.cues.first else { return [] }
            guard profile(for: segment.roleID, profiles: profiles, fallback: fallback)?.kind != .system,
                  segment.cues.count > 1 || first.sourceUTF16Range != segment.sourceUTF16Range else {
                return [segment]
            }
            return segment.cues.map { cue in
                var sentence = SpeechSegment(id: cue.id, chapterID: segment.chapterID,
                    sourceParagraphIndex: segment.sourceParagraphIndex, sourceUTF16Range: cue.sourceUTF16Range, text: cue.text)
                sentence.roleID = segment.roleID
                return sentence
            }
        }
    }

    func segments(text: String, chapterID: String, sourceID: String, segmentChapterID: String) -> [SpeechSegment] {
        let base = SpeechTextSegmenter.segment(text: text, chapterID: segmentChapterID)
        guard listeningMode != .single, !annotations.isEmpty, !roles.isEmpty else { return base }
        let digest = Self.chapterDigest(text)
        let ns = text as NSString
        let valid = annotations.filter { annotation in
            (isAutomaticEnabled || annotation.origin == nil) &&
            annotation.chapterID == chapterID && annotation.sourceID == sourceID && annotation.chapterDigest == digest &&
            (annotation.roleID == narrator.id || roles.contains(where: { $0.id == annotation.roleID })) &&
            annotation.location >= 0 && annotation.length > 0 && annotation.location <= ns.length && annotation.length <= ns.length - annotation.location &&
            ns.rangeOfComposedCharacterSequences(for: annotation.range) == annotation.range && ns.substring(with: annotation.range).replacingOccurrences(of: "\u{fffc}", with: " ") == annotation.text.replacingOccurrences(of: "\u{fffc}", with: " ")
        }.sorted { $0.location < $1.location }
        guard !valid.isEmpty else { return base }
        return base.flatMap { segment -> [SpeechSegment] in
            let intersections = valid.filter { NSIntersectionRange(segment.sourceUTF16Range, $0.range).length > 0 }
            guard !intersections.isEmpty else { return [segment] }
            var edges = Set([segment.sourceUTF16Range.location, NSMaxRange(segment.sourceUTF16Range)])
            for annotation in intersections {
                let overlap = NSIntersectionRange(segment.sourceUTF16Range, annotation.range)
                edges.insert(overlap.location)
                edges.insert(NSMaxRange(overlap))
            }
            let sorted = edges.sorted()
            return zip(sorted, sorted.dropFirst()).compactMap { start, end in
                let range = NSRange(location: start, length: end - start)
                let value = ns.substring(with: range)
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                var result = SpeechSegment(id: "\(segment.id)_role_\(start)", chapterID: segment.chapterID,
                    sourceParagraphIndex: segment.sourceParagraphIndex, sourceUTF16Range: range, text: value)
                result.roleID = intersections.first { NSLocationInRange(start, $0.range) }?.roleID
                if result.roleID == narrator.id { result.roleID = nil }
                return result
            }
        }
    }
}
