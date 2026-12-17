import Foundation
import XCTest
@testable import mtsk

final class FeedUpdateTests: XCTestCase {
    private let address = "https://feed.example/one"
    private let replacement = "https://feed.example/two"

    @MainActor private final class Fixture {
        var rows = [("甲", "a"), ("乙", "b")]
        var requests = 0
        var requestedPaths: [String] = []
        var failure = false
        func download(_ url: URL) async throws -> (Data, URLResponse) {
            requests += 1
            requestedPaths.append(url.path)
            if failure { throw NSError(domain: url.absoluteString, code: 17) }
            let data = try JSONSerialization.data(withJSONObject: rows.map { name, key in
                ["bookSourceName": name, "bookSourceUrl": "https://books.example/\(key)", "bookSourceGroup": "远程"]
            })
            return (data, try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        }
    }

    @MainActor private func model(_ fixture: Fixture) -> SourceLibraryViewModel {
        let file = "feeds-\(UUID()).sqlite"
        if let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            let directory = root.appendingPathComponent("mtsk", isDirectory: true)
            addTeardownBlock {
                for suffix in ["", "-wal", "-shm"] {
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent(file + suffix))
                }
            }
        }
        let container = DependencyContainer(databaseFilename: file)
        return SourceLibraryViewModel(importSourcesUseCase: container.importSourcesUseCase,
            sourceRepository: container.sourceRepository, logger: container.logger,
            fetchSourceBookWorldUseCase: container.fetchSourceBookWorldUseCase,
            replaySourceWorkflowUseCase: container.replaySourceWorkflowUseCase,
            discoverEntryResolver: container.discoverEntryResolver,
            sourceCheckService: container.sourceCheckService, checkCoordinator: container.sourceCheckCoordinator,
            subscriptionDownload: { url in try await fixture.download(url) })
    }

    @MainActor func testDisabledFeedSkipsBothBulkPathsButManualCheckAndUpdateStillWork() async throws {
        let fixture = Fixture()
        let vm = model(fixture)
        await vm.importFromURL(address, subscribeAll: true)
        await vm.confirmImportPreview(selectedAliases: ["甲", "乙"])
        let feed = try XCTUnwrap(vm.subscriptionFeeds.first)
        XCTAssertTrue(feed.isEnabled)
        let original = vm.sources
        await vm.setSubscriptionEnabled(feed, enabled: false)
        let paused = try XCTUnwrap(vm.subscriptionFeeds.first)
        XCTAssertFalse(paused.isEnabled)
        XCTAssertEqual(paused.scoped(to: "甲")?.isEnabled, false)
        fixture.rows = [("新版甲", "a"), ("新版乙", "b")]
        await vm.checkAllSubscriptions()
        XCTAssertTrue(vm.notice?.message.contains("全部订阅均已关闭") == true)
        await vm.updateAllSubscriptions()
        XCTAssertTrue(vm.notice?.message.contains("全部订阅均已关闭") == true)
        XCTAssertEqual(fixture.requests, 1)
        XCTAssertEqual(vm.sources, original)
        XCTAssertFalse(vm.isUpdatingSubscriptions)
        let one = try XCTUnwrap(paused.scoped(to: "甲"))
        let batch = try await vm.checkSubscription(one)
        _ = try await vm.applySubscriptionUpdate(batch, feed: one)
        XCTAssertEqual(fixture.requests, 2)
        XCTAssertEqual(Set(vm.sources.map(\.name)), ["新版甲", "乙"])
        let checked = try XCTUnwrap(vm.subscriptionFeeds.first)
        XCTAssertFalse(checked.isEnabled)
        await vm.setSubscriptionEnabled(checked, enabled: true)
        await vm.updateAllSubscriptions()
        XCTAssertEqual(fixture.requests, 3)
        XCTAssertEqual(Set(vm.sources.map(\.name)), ["新版甲", "新版乙"])
    }

    @MainActor func testMixedSubscriptionsOnlyDownloadEnabledAddresses() async throws {
        let fixture = Fixture()
        let vm = model(fixture)
        await vm.importFromURL(address, subscribeAll: true)
        await vm.confirmImportPreview(selectedAliases: ["甲"])
        await vm.importFromURL(replacement, subscribeAll: true)
        await vm.confirmImportPreview(selectedAliases: ["乙"])
        let feed = try XCTUnwrap(vm.subscriptionFeeds.first { $0.address == address })
        await vm.setSubscriptionEnabled(feed, enabled: false)
        fixture.rows = [("新版甲", "a"), ("新版乙", "b")]
        fixture.requestedPaths = []
        await vm.checkAllSubscriptions()
        await vm.updateAllSubscriptions()
        XCTAssertEqual(fixture.requestedPaths, ["/two", "/two"])
        XCTAssertEqual(Set(vm.sources.map(\.name)), ["甲", "新版乙"])
        XCTAssertNil(vm.subscriptionFeeds.first { $0.address == address }?.lastCheckedAt)
    }

    @MainActor func testCheckIsReadOnlyAndSingleApplyUsesExactPreview() async throws {
        let fixture = Fixture()
        let vm = model(fixture)
        await vm.importFromURL(address, subscribeAll: true)
        XCTAssertEqual(vm.selectedImportAddresses(["甲"]), [address])
        await vm.confirmImportPreview(selectedAliases: ["甲", "乙"])
        let feed = try XCTUnwrap(vm.subscriptionFeeds.first)
        XCTAssertEqual(feed.members.count, 2)
        fixture.rows = [("新版甲", "a"), ("新版乙", "b"), ("新增", "new")]
        await vm.checkAllSubscriptions()
        XCTAssertEqual(vm.subscriptionFeeds.first?.availableUpdates, 2)
        XCTAssertEqual(Set(vm.sources.map(\.name)), ["甲", "乙"])
        let single = try XCTUnwrap(feed.scoped(to: "甲"))
        let batch = try await vm.checkSubscription(single)
        XCTAssertNil(vm.importPreview)
        XCTAssertNil(vm.subscriptionProgress)
        XCTAssertEqual(batch.preview.items.map(\.sourceName), ["新版甲"])
        do {
            _ = try await vm.applySubscriptionUpdate(batch, feed: feed)
            XCTFail("Cannot widen a single-row preview")
        } catch { }
        fixture.rows = [("不可下载", "a")]
        _ = try await vm.applySubscriptionUpdate(batch, feed: single)
        XCTAssertEqual(fixture.requests, 3)
        XCTAssertEqual(Set(vm.sources.map(\.name)), ["新版甲", "乙"])
        XCTAssertNil(vm.importPreview)
    }

    @MainActor func testRebindingNeedsUniqueMatchesAndDoesNotApplyRules() async throws {
        let fixture = Fixture()
        let vm = model(fixture)
        await vm.importFromURL(address, subscribeAll: true)
        await vm.confirmImportPreview(selectedAliases: ["甲", "乙"])
        let feed = try XCTUnwrap(vm.subscriptionFeeds.first)
        let initial = vm.sources
        fixture.rows = [("新版甲", "a"), ("重复甲", "a")]
        do {
            _ = try await vm.previewSubscriptionBinding(address: replacement, aliases: ["甲"])
            XCTFail("Two rules map to one installed source")
        } catch { }
        fixture.rows = [("新版甲", "a")]
        do {
            _ = try await vm.previewSubscriptionBinding(address: replacement, aliases: ["甲", "乙"])
            XCTFail("Missing a required member")
        } catch { }
        XCTAssertEqual(vm.subscriptionFeeds.map(\.address), [address])
        let members = try await vm.previewSubscriptionBinding(address: replacement, aliases: ["甲"])
        XCTAssertEqual(members, ["甲": ""])
        try await vm.bindSubscription(feed.scoped(to: "甲"), address: replacement, members: members)
        XCTAssertEqual(vm.sources, initial)
        XCTAssertEqual(vm.subscriptionFeeds.first(where: { $0.address == address })?.members, ["乙": ""])
        XCTAssertEqual(vm.subscriptionFeeds.first(where: { $0.address == replacement })?.members, members)
        await vm.loadSources()
        XCTAssertEqual(vm.sources, initial)
    }

    @MainActor func testImportRequiresConsentAndFailureDoesNotExposeLink() async throws {
        let fixture = Fixture()
        let vm = model(fixture)
        let signed = address + "?private=hidden"
        await vm.importFromURL(signed, subscribeAll: true)
        await vm.confirmImportPreview(selectedAliases: ["甲"])
        let feed = try XCTUnwrap(vm.subscriptionFeeds.first)
        await vm.importFromURL(replacement, subscribeAll: true)
        let warning = try XCTUnwrap(vm.importSubscriptionBlockMessage(for: ["甲"]))
        XCTAssertFalse(warning.contains("hidden"))
        XCTAssertNil(vm.importSubscriptionBlockMessage(for: ["乙"]))
        await vm.confirmImportPreview(selectedAliases: ["甲"], allowSubscriptionChange: true)
        XCTAssertNotNil(vm.importPreview)
        vm.cancelImportPreview()
        fixture.rows = [("新甲", "a")]
        await vm.importFromURL(replacement, subscribeAll: false)
        XCTAssertNotNil(vm.importSubscriptionConflictMessage(for: ["新甲"]))
        await vm.confirmImportPreview(selectedAliases: ["新甲"])
        XCTAssertNotNil(vm.importPreview)
        XCTAssertEqual(vm.subscriptionFeeds.map(\.address), [signed])
        vm.cancelImportPreview()
        fixture.failure = true
        do {
            _ = try await vm.checkSubscription(feed)
            XCTFail("Failed download did not throw")
        } catch { XCTAssertFalse(error.localizedDescription.contains("hidden")) }
        let message = try XCTUnwrap(vm.subscriptionFeeds.first?.lastError)
        XCTAssertFalse(message.contains("hidden"))
        XCTAssertEqual(vm.subscriptionFeeds.map(\.address), [signed])
        XCTAssertNil(vm.importPreview)
        XCTAssertFalse(vm.isUpdatingSubscriptions)
    }
}
