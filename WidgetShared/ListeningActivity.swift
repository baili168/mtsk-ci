#if !SELF_SIGNED_FULL_ACCESS || MTSK_WIDGET_EXTENSION
import ActivityKit
import AppIntents
import Foundation

@available(iOS 16.1, *)
struct ListeningAttributes: ActivityAttributes {
    enum Medium: String, Codable, Hashable { case audiobook, readAloud }

    let sessionID: String
    let medium: Medium
    let title: String

    // ActivityKit bounds the serialized payload. Limit source-provided text on whole-character boundaries.
    static func displayText(_ text: String) -> String {
        var bytes = 0
        return String(text.prefix { character in
            bytes += character.utf8.count
            return bytes <= 480
        })
    }

    struct ContentState: Codable, Hashable {
        let chapter: String
        let playing: Bool
        let elapsed: Double
        let duration: Double
        let rate: Double
        let sampledAt: Date

        init(chapter: String, playing: Bool, elapsed: Double, duration: Double, rate: Double, now: Date = Date()) {
            self.chapter = ListeningAttributes.displayText(chapter)
            self.playing = playing
            self.duration = duration.isFinite ? max(0, duration) : 0
            self.elapsed = elapsed.isFinite ? min(max(0, elapsed), self.duration) : 0
            self.rate = rate.isFinite && rate > 0 ? rate : 1
            sampledAt = now
        }

        var timerInterval: ClosedRange<Date>? {
            guard playing, duration > 0 else { return nil }
            let start = sampledAt.addingTimeInterval(-elapsed / rate)
            return start...start.addingTimeInterval(duration / rate)
        }

        func needsUpdate(after old: Self) -> Bool {
            guard chapter == old.chapter, playing == old.playing, rate == old.rate,
                  abs(duration - old.duration) < 1 else { return true }
            let advance = old.playing ? sampledAt.timeIntervalSince(old.sampledAt) * old.rate : 0
            return abs(elapsed - min(duration, old.elapsed + advance)) >= (playing ? 3 : 0.5)
        }
    }

    var url: URL? { URL(string: "mtsk://listening/\(sessionID)") }
}

@available(iOS 17, *)
enum ListeningAction: String, AppEnum {
    case previous, play, pause, next
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "播放操作"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .previous: "上一段", .play: "播放", .pause: "暂停", .next: "下一段"
    ]
}

@available(iOS 17, *)
struct ListeningControlIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "控制听书"
    static let isDiscoverable = false

    @Parameter(title: "播放会话") var sessionID: String
    @Parameter(title: "操作") var action: ListeningAction

    init() {}
    init(_ action: ListeningAction, sessionID: String) {
        self.action = action
        self.sessionID = sessionID
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !MTSK_WIDGET_EXTENSION
        ListeningActivityController.shared.perform(action, sessionID: sessionID)
        #endif
        return .result()
    }
}
#endif
