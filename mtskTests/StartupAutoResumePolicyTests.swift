import Foundation
import XCTest
@testable import mtsk

final class StartupAutoResumePolicyTests: XCTestCase {
    func testShouldAttemptHonorsEveryGuard() {
        XCTAssertTrue(StartupAutoResumePolicy.shouldAttempt(
            enabled: true, alreadyAttempted: false,
            hasRestoredNavigation: false, hasPendingExternalOpen: false
        ))
        XCTAssertFalse(StartupAutoResumePolicy.shouldAttempt(
            enabled: false, alreadyAttempted: false,
            hasRestoredNavigation: false, hasPendingExternalOpen: false
        ))
        XCTAssertFalse(StartupAutoResumePolicy.shouldAttempt(
            enabled: true, alreadyAttempted: true,
            hasRestoredNavigation: false, hasPendingExternalOpen: false
        ))
        XCTAssertFalse(StartupAutoResumePolicy.shouldAttempt(
            enabled: true, alreadyAttempted: false,
            hasRestoredNavigation: true, hasPendingExternalOpen: false
        ))
        XCTAssertFalse(StartupAutoResumePolicy.shouldAttempt(
            enabled: true, alreadyAttempted: false,
            hasRestoredNavigation: false, hasPendingExternalOpen: true
        ))
    }

    func testPreferredTargetUsesTheMostRecentOnlineOrLocalRead() {
        let online = ReadingProgressEntry(
            bookID: "source::book", bookTitle: "Online", author: "", coverURL: "",
            coverLocalPath: "", chapterURL: "chapter", chapterTitle: "第一章", offset: 0,
            createdAt: Date(timeIntervalSince1970: 10), updatedAt: Date(timeIntervalSince1970: 100),
            locator: nil, isInBookshelf: true
        )
        var local = LocalBook(
            id: "local-1", title: "Local", author: "", format: .txt,
            chapters: [], navigation: [], coverPath: nil,
            importedAt: Date(timeIntervalSince1970: 0)
        )
        local.lastReadAt = Date(timeIntervalSince1970: 200)

        switch StartupAutoResumePolicy.preferredTarget(online: online, localBook: local) {
        case .some(.local(let bookID)):
            XCTAssertEqual(bookID, "local-1")
        default:
            XCTFail("The later local read should win")
        }

        local.lastReadAt = Date(timeIntervalSince1970: 50)
        switch StartupAutoResumePolicy.preferredTarget(online: online, localBook: local) {
        case .some(.online(let bookID, let sourceID, _)):
            XCTAssertEqual(bookID, "source::book")
            XCTAssertEqual(sourceID, "source")
        default:
            XCTFail("The later online read should win")
        }
    }
}
