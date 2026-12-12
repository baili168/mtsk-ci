#if SELF_SIGNED_FULL_ACCESS
// Keep the playback callers independent of ActivityKit. System Now Playing is managed separately.
@MainActor
struct ListeningActivityController {
    struct State {
        init(chapter: String, playing: Bool, elapsed: Double, duration: Double, rate: Double) {}
    }

    static let shared = ListeningActivityController()
    func update(owner: PlaybackOwnership.Claim, bookID: String, title: String, state: @autoclosure () -> State) {}
    func finish(owner: PlaybackOwnership.Claim) {}
}
#else
import ActivityKit
import Foundation

@available(iOS 16.1, *)
@MainActor
final class ListeningActivityController {
    static let shared = ListeningActivityController(ownership: .shared)
    private let ownership: PlaybackOwnership
    private typealias Session = Activity<ListeningAttributes>

    private struct Playback {
        let owner: PlaybackOwnership.Claim
        let bookID: String
        let attributes: ListeningAttributes
        var state: ListeningAttributes.ContentState
    }

    private var enabled = false
    private var needsCleanup = false
    private var desired: Playback?
    private var activity: Session?
    private var lastSent: ListeningAttributes.ContentState?
    private var dismissedSessionID: String?
    private var revision = 0
    private var worker: Task<Void, Never>?

    init(ownership: PlaybackOwnership) { self.ownership = ownership }

    func start() {
        guard !enabled else { return }
        enabled = true
        ownership.onOwnerChange = { [weak self] owner in self?.ownerChanged(to: owner) }
        needsCleanup = true
        reconcile()
    }

    private func ownerChanged(to owner: PlaybackOwnership.Claim?) {
        guard let desired, desired.owner != owner else { return }
        finish(owner: desired.owner)
    }

    func finish(owner: PlaybackOwnership.Claim) {
        guard desired?.owner == owner else { return }
        desired = nil
        reconcile()
    }

    func update(owner: PlaybackOwnership.Claim, bookID: String, title: String, state: ListeningAttributes.ContentState) {
        guard enabled, ownership.current == owner, owner.kind != .video else { return }
        if var previous = desired, previous.owner == owner, previous.bookID == bookID {
            guard state.needsUpdate(after: previous.state) else { return }
            previous.state = state
            desired = previous
        } else {
            guard state.playing else { return }
            desired = Playback(owner: owner, bookID: bookID,
                attributes: ListeningAttributes(sessionID: UUID().uuidString, medium: owner.kind == .audioBook ? .audiobook : .readAloud,
                                                title: ListeningAttributes.displayText(title)), state: state)
        }
        reconcile()
    }

    func activeOwner(sessionID: String) -> PlaybackOwnership.Claim? {
        guard let desired, desired.attributes.sessionID == sessionID, ownership.current == desired.owner else { return nil }
        return desired.owner
    }

    @available(iOS 17, *)
    func perform(_ action: ListeningAction, sessionID: String) {
        guard activeOwner(sessionID: sessionID) != nil else { return }
        let command: AudioPlaybackRemoteCommand
        switch action {
        case .previous: command = .previous
        case .play: command = .play
        case .pause: command = .pause
        case .next: command = .next
        }
        ownership.dispatchRemoteCommand(command)
    }

    /// Keep requests, updates and endings in order even when playback changes during an ActivityKit await.
    private func reconcile() {
        revision &+= 1
        guard worker == nil else { return }
        worker = Task {
            if needsCleanup {
                needsCleanup = false
                for stale in Session.activities { await end(stale) }
            }
            while true {
                let currentRevision = revision
                await applyDesired()
                if currentRevision == revision { break }
            }
            worker = nil
        }
    }

    private func applyDesired() async {
        if let activity, activity.attributes.sessionID != desired?.attributes.sessionID {
            self.activity = nil
            lastSent = nil
            await end(activity)
        }
        guard let desired else { return }
        if let activity {
            guard activity.activityState != .dismissed, activity.activityState != .ended else {
                dismissedSessionID = activity.attributes.sessionID
                self.activity = nil
                lastSent = nil
                return
            }
            guard lastSent != desired.state else { return }
            lastSent = desired.state
            if #available(iOS 16.2, *) {
                await activity.update(ActivityContent(state: desired.state, staleDate: nil))
            } else { await activity.update(using: desired.state) }
        } else if dismissedSessionID != desired.attributes.sessionID, ActivityAuthorizationInfo().areActivitiesEnabled {
            do {
                if #available(iOS 16.2, *) {
                    activity = try Session.request(attributes: desired.attributes, content: ActivityContent(state: desired.state, staleDate: nil))
                } else { activity = try Session.request(attributes: desired.attributes, contentState: desired.state) }
                lastSent = desired.state
            } catch {
                // ActivityKit can disallow creation in the background. Retry when the app returns to the foreground.
            }
        }
    }

    func foregrounded() {
        if desired != nil { reconcile() }
    }

    private func end(_ activity: Session) async {
        if #available(iOS 16.2, *) { await activity.end(nil, dismissalPolicy: .immediate) }
        else { await activity.end(dismissalPolicy: .immediate) }
    }
}
#endif
