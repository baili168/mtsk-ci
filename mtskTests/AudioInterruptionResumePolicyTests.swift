import XCTest
@testable import mtsk

final class AudioInterruptionResumePolicyTests: XCTestCase {
    func testInterruptionResumesOnlyWhenPlaybackWasActiveAndSystemAllowsIt() {
        var policy = AudioInterruptionResumePolicy()
        policy.began(wasPlaying: true)

        XCTAssertTrue(policy.hasPendingResume)
        XCTAssertTrue(policy.ended(systemAllowsResume: true))
        XCTAssertFalse(policy.hasPendingResume, "Resume intent is consumed exactly once")
        XCTAssertFalse(policy.ended(systemAllowsResume: true), "Unrelated later end events cannot restart playback")
    }

    func testInitiallyPausedPlaybackDoesNotResumeAfterInterruption() {
        var policy = AudioInterruptionResumePolicy()
        policy.began(wasPlaying: false)

        XCTAssertFalse(policy.hasPendingResume)
        XCTAssertFalse(policy.ended(systemAllowsResume: true))
    }

    func testSystemDeniedResumeConsumesPreviouslyActiveIntent() {
        var policy = AudioInterruptionResumePolicy()
        policy.began(wasPlaying: true)

        XCTAssertFalse(policy.ended(systemAllowsResume: false))
        XCTAssertFalse(policy.hasPendingResume)
        XCTAssertFalse(policy.ended(systemAllowsResume: true))
    }

    func testExplicitUserPauseDuringInterruptionCancelsAutomaticResume() {
        var policy = AudioInterruptionResumePolicy()
        policy.began(wasPlaying: true)
        policy.cancel()

        XCTAssertFalse(policy.hasPendingResume)
        XCTAssertFalse(policy.ended(systemAllowsResume: true),
                       "A manual pause must win over a later interruption-ended notification")
    }

    func testNewInterruptionReplacesOldResumeIntent() {
        var policy = AudioInterruptionResumePolicy()
        policy.began(wasPlaying: true)
        policy.began(wasPlaying: false)

        XCTAssertFalse(policy.ended(systemAllowsResume: true),
                       "A later interruption that starts while already paused must not inherit stale intent")
    }
}
