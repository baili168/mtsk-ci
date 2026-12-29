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
            discoverEntryResolver: container.discoverEntryResolver,
            checkCoordinator: container.sourceCheckCoordinator,
            subscriptionDownload: { url in try await fixture.download(url) })
    }

    @MainActor private func confirmAllReviewedUpdates(_ vm: SourceLibraryViewModel) async {
        XCTAssertFalse(vm.isImporting, "importing before review confirm")
        XCTAssertFalse(vm.isUpdatingSubscriptions, "feed operation before review confirm")
        XCTAssertNil(vm.importPreview, "preview left over before review confirm")
        let selections = Dictionary(uniqueKeysWithValues: vm.subscriptionReview.map { group in
            (group.id, Set(group.preview.items.filter {
                $0.status == .update && group.feed.members[$0.alias] != nil
            }.map(\.selectionAlias)))
        })
        XCTAssertFalse(vm.subscriptionReview.isEmpty, "review groups before confirm")
        XCTAssertTrue(selections.values.contains { !$0.isEmpty }, "no update selections: \(selections)")
        let confirmed = await vm.confirmSubscriptionReview(selections)
        XCTAssertTrue(confirmed, "confirmSubscriptionReview returned false")
    }

    @MainActor func testAdditionsOnlyInsertSelectedNewMembersAndUseReviewedBytes() async throws {
        let fixture = Fixture()
        let vm = model(fixture)
        await vm.importFromURL(address, subscribeAll: true)
        await vm.confirmImportPreview(selectedAliases: ["甲"])
        let original = try XCTUnwrap(vm.subscriptionFeeds.first)
        await vm.setSubscriptionEnabled(original, enabled: false)
        let paused = try XCTUnwrap(vm.subscriptionFeeds.first)
        fixture.rows = [("不应替换甲", "a"), ("乙", "b"), ("丙", "c")]
        let proposal = try await vm.previewAdditions(to: paused)
        XCTAssertNil(vm.importPreview)
        XCTAssertEqual(Set(proposal.preview.items.map(\.sourceName)), ["乙", "丙"])
        XCTAssertEqual(vm.sources.map(\.name), ["甲"])
        fixture.rows = [("下载后已变化", "b")]
        let report = try await vm.addMissingSources(proposal, selected: ["乙"])
        XCTAssertEqual(report.importedCount, 1)
        XCTAssertEqual(report.updatedCount, 0)
        XCTAssertEqual(fixture.requests, 2)
        XCTAssertEqual(Set(vm.sources.map(\.name)), ["甲", "乙"])
        let updated = try XCTUnwrap(vm.subscriptionFeeds.first)
        XCTAssertEqual(updated.id, original.id)
        XCTAssertFalse(updated.isEnabled)
        XCTAssertEqual(Set(updated.members.keys), ["甲", "乙"])
        do {
            _ = try await vm.addMissingSources(proposal, selected: ["丙"])
            XCTFail("Changed feed must require a fresh preview")
        } catch { }
    }

    @MainActor func testAdditionBindsMatchingLocalSourceWithoutOverwritingItAndCannotResurrectDeletedFeed() async throws {
        let fixture = Fixture()
        let vm = model(fixture)
        await vm.importFromURL(address, subscribeAll: true)
        await vm.confirmImportPreview(selectedAliases: ["甲"])
        let feed = try XCTUnwrap(vm.subscriptionFeeds.first)
        let proposal = try await vm.previewAdditions(to: feed)
        fixture.rows = [("本机另行安装", "b")]
        await vm.importFromURL(replacement, subscribeAll: false)
        await vm.confirmImportPreview(selectedAliases: ["本机另行安装"])
        let result = try await vm.addMissingSources(proposal, selected: ["乙"])
        XCTAssertEqual(result.failedCount, 0)
        XCTAssertEqual(result.importedCount, 0, "Matching local identity is attached without replacing rules")
        XCTAssertEqual(result.updatedCount, 0, "Attaching an existing identity does not rewrite its local rules")
        XCTAssertEqual(Set(vm.sources.map(\.name)), ["甲", "本机另行安装"])
        await vm.reloadSubscriptions()
        let expanded = try XCTUnwrap(vm.subscriptionFeeds.first)
        XCTAssertEqual(expanded.members.count, 2)
        XCTAssertTrue(expanded.members["本机另行安装"] != nil)
        try await vm.unsubscribe(expanded)
        do {
            _ = try await vm.addMissingSources(proposal, selected: ["乙"])
            XCTFail("A removed subscription must not be recreated")
        } catch { }
        XCTAssertTrue(vm.subscriptionFeeds.isEmpty)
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
        await vm.checkAllSubscriptions()
        await confirmAllReviewedUpdates(vm)
        // One extra download when confirming the reviewed update.
        XCTAssertEqual(fixture.requests, 4)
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
        await confirmAllReviewedUpdates(vm)
        // Check downloads once; confirming the review refreshes the updated feed once.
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

    @MainActor func testStaleCombinedReviewDoesNotCountAlreadyAppliedUpdatesAsFailures() async throws {
        let fixture = Fixture()
        let vm = model(fixture)
        await vm.importFromURL(address, subscribeAll: true)
        await vm.confirmImportPreview(selectedAliases: ["甲", "乙"])

        fixture.rows = [("新版甲", "a"), ("新版乙", "b")]
        await vm.checkAllSubscriptions()
        let selections = Dictionary(uniqueKeysWithValues: vm.subscriptionReview.map { group in
            (group.id, Set(group.preview.items.filter {
                $0.status == .update && group.feed.members[$0.alias] != nil
            }.map(\.selectionAlias)))
        })
        XCTAssertTrue(selections.values.contains { !$0.isEmpty })

        // Simulate another screen applying the same reviewed source changes
        // after this combined review was built but before its confirm callback.
        let currentFeed = try XCTUnwrap(vm.subscriptionFeeds.first)
        let anotherReview = try await vm.checkSubscription(currentFeed)
        _ = try await vm.applySubscriptionUpdate(anotherReview, feed: currentFeed)
        XCTAssertEqual(Set(vm.sources.map(\.name)), ["新版甲", "新版乙"])

        // The original selection is now stale, but its desired state is already
        // present. Confirming that old review must be an idempotent success,
        // not a fabricated failure count from an empty changeset.
        let confirmed = await vm.confirmSubscriptionReview(selections)
        XCTAssertTrue(confirmed)
        XCTAssertFalse(vm.notice?.message.contains("失败 2 个") == true)
        XCTAssertEqual(Set(vm.sources.map(\.name)), ["新版甲", "新版乙"])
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

    @MainActor func testReboundFeedPreviewIncludesExistingRowsAndNewRows() async throws {
        let fixture = Fixture()
        let vm = model(fixture)
        await vm.importFromURL(address, subscribeAll: true)
        await vm.confirmImportPreview(selectedAliases: ["甲", "乙"])
        let original = try XCTUnwrap(vm.subscriptionFeeds.first)
        fixture.rows = [("新版甲", "a"), ("乙", "b"), ("丙", "c")]
        let members = try await vm.previewSubscriptionBinding(address: replacement, aliases: Set(original.members.keys))
        try await vm.bindSubscription(original, address: replacement, members: members)

        await vm.importFromURL(replacement, subscribeAll: true, allowingExistingOwnerFeedID: original.feedID)
        let preview = try XCTUnwrap(vm.importPreview)
        XCTAssertEqual(preview.items.count, 3)
        XCTAssertEqual(Set(preview.items.filter { $0.status == .update }.map(\.sourceName)), ["新版甲"])
        XCTAssertEqual(Set(preview.items.filter { $0.status == .unchanged }.map(\.sourceName)), ["乙"])
        XCTAssertEqual(Set(preview.items.filter { $0.status == .new }.map(\.sourceName)), ["丙"])

        await vm.confirmImportPreview(selectedAliases: Set(preview.items.map(\.selectionAlias)))
        let rebound = try XCTUnwrap(vm.subscriptionFeeds.first)
        XCTAssertEqual(rebound.address, replacement)
        XCTAssertEqual(Set(rebound.members.keys), ["甲", "乙", "丙"])
        XCTAssertEqual(Set(vm.sources.map(\.name)), ["新版甲", "乙", "丙"])
    }

    @MainActor func testOtherFeedOwnerIsSkippedAndFailureDoesNotExposeLink() async throws {
        let fixture = Fixture()
        let vm = model(fixture)
        let signed = address + "?private=hidden"
        await vm.importFromURL(signed, subscribeAll: true)
        await vm.confirmImportPreview(selectedAliases: ["甲"])
        let feed = try XCTUnwrap(vm.subscriptionFeeds.first)
        await vm.importFromURL(replacement, subscribeAll: true)
        let preview = try XCTUnwrap(vm.importPreview)
        XCTAssertFalse(preview.items.contains(where: { $0.alias == "甲" }),
                       "A source owned by another feed is filtered out of a generic subscription import")
        XCTAssertTrue(vm.importWarnings.joined().contains("已由"))
        XCTAssertFalse(vm.importWarnings.joined().contains("hidden"))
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
