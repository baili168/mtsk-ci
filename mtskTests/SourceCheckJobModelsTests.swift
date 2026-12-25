import XCTest
@testable import mtsk

final class SourceCheckJobModelsTests: XCTestCase {
    func testItemStatusesSeparateTerminalVerdictsFromResumableWork() {
        XCTAssertFalse(SourceCheckItemStatus.pending.isTerminal)
        XCTAssertFalse(SourceCheckItemStatus.running.isTerminal)
        XCTAssertTrue(SourceCheckItemStatus.passed.isTerminal)
        XCTAssertTrue(SourceCheckItemStatus.failed.isTerminal)
        XCTAssertTrue(SourceCheckItemStatus.skipped.isTerminal)
        XCTAssertTrue(SourceCheckItemStatus.cancelled.isTerminal)
        XCTAssertTrue(SourceCheckItemStatus.interrupted.isTerminal)
    }

    func testOutcomeAndJobStatusRawValuesRemainStableForCheckpoints() {
        XCTAssertEqual(SourceCheckOutcome.success.rawValue, "success")
        XCTAssertEqual(SourceCheckOutcome.blocked.rawValue, "blocked")
        XCTAssertEqual(SourceCheckOutcome.fail.rawValue, "fail")
        XCTAssertEqual(SourceCheckOutcome.cancelled.rawValue, "cancelled")
        XCTAssertEqual(SourceCheckOutcome.skipped.rawValue, "skipped")
        XCTAssertEqual(SourceCheckJobStatus.running.rawValue, "running")
        XCTAssertEqual(SourceCheckJobStatus.paused.rawValue, "paused")
        XCTAssertEqual(SourceCheckJobStatus.done.rawValue, "done")
        XCTAssertEqual(SourceCheckJobStatus.cancelled.rawValue, "cancelled")
    }

    func testDisplayStateKeepsJobIdentityAcrossPauseCancelCompletionAndResume() {
        let jobID = "job-identity"
        let states: [SourceCheckDisplayState] = [
            .running(jobID: jobID),
            .paused(jobID: jobID),
            .cancelling(jobID: jobID),
            .cancelled(jobID: jobID, done: 1, total: 3),
            .completed(jobID: jobID, passed: 1, failed: 0, timeout: 0, skipped: 0, cancelled: 0, disabled: 0),
            .resumable(jobID: jobID, remaining: 2)
        ]
        XCTAssertEqual(states.map(\.jobID), Array(repeating: jobID, count: states.count))
        XCTAssertFalse(states[0].isResumable)
        XCTAssertFalse(states[1].isResumable)
        XCTAssertFalse(states[2].isResumable)
        XCTAssertFalse(states[3].isResumable)
        XCTAssertFalse(states[4].isResumable)
        XCTAssertTrue(states[5].isResumable)
    }

    func testCompletionSummaryDistinguishesCancelledAndIndeterminateOutcomes() {
        let success = SourceCheckDisplayState.completed(
            jobID: "done", passed: 2, failed: 0, timeout: 0, skipped: 0, cancelled: 0, disabled: 0
        )
        XCTAssertEqual(success.completionSummary, "检测成功")

        let skipped = SourceCheckDisplayState.completed(
            jobID: "skipped", passed: 1, failed: 0, timeout: 0, skipped: 1, cancelled: 0, disabled: 0
        )
        XCTAssertEqual(skipped.completionSummary, "检测完成：通过 1，跳过 1")

        let cancelled = SourceCheckDisplayState.completed(
            jobID: "cancelled", passed: 1, failed: 0, timeout: 1, skipped: 0, cancelled: 1, disabled: 0
        )
        XCTAssertEqual(cancelled.completionSummary, "检测完成：通过 1，超时 1，取消 1")
    }

    func testAutoDisableOnlyAcceptsDeterminateFailures() {
        let failed = SourceCheckResult(
            sourceAlias: "failed", sourceName: "失败", keyword: "k", outcome: .fail,
            failureGroup: "正文规则", stages: []
        )
        let timeout = SourceCheckResult(
            sourceAlias: "timeout", sourceName: "超时", keyword: "k", outcome: .fail,
            failureGroup: "校验超时", stages: []
        )
        let blocked = SourceCheckResult(
            sourceAlias: "blocked", sourceName: "阻断", keyword: "k", outcome: .blocked,
            failureGroup: "登录", stages: []
        )
        let successWithFailureGroup = SourceCheckResult(
            sourceAlias: "success", sourceName: "成功", keyword: "k", outcome: .success,
            failureGroup: "警告", stages: []
        )
        XCTAssertTrue(SourceCheckAutoDisablePolicy.shouldDisable(result: failed))
        XCTAssertFalse(SourceCheckAutoDisablePolicy.shouldDisable(result: timeout))
        XCTAssertFalse(SourceCheckAutoDisablePolicy.shouldDisable(result: blocked))
        XCTAssertFalse(SourceCheckAutoDisablePolicy.shouldDisable(result: successWithFailureGroup))
    }

    func testItemRoundTripPreservesInterruptedCheckpointAndRevision() throws {
        let item = SourceCheckItemRecord(
            jobID: "job", sourceAlias: "alias", sourceName: "名称", sourceRevision: 42.5,
            status: .interrupted, outcomeRaw: nil, note: "上次运行中断"
        )
        let data = try JSONEncoder().encode(item)
        let restored = try JSONDecoder().decode(SourceCheckItemRecord.self, from: data)
        XCTAssertEqual(restored.jobID, item.jobID)
        XCTAssertEqual(restored.sourceAlias, item.sourceAlias)
        XCTAssertEqual(restored.sourceRevision, item.sourceRevision)
        XCTAssertEqual(restored.status, .interrupted)
        XCTAssertEqual(restored.note, "上次运行中断")
    }
}
