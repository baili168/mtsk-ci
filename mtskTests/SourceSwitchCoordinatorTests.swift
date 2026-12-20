import Combine
import Foundation
import XCTest
@testable import mtsk

@MainActor
final class SourceSwitchCoordinatorTests: XCTestCase {
    private let candidateSource = AlternativeSource(
        sourceID: "new",
        sourceName: "书源新",
        detailUrl: "https://switch.invalid/new/detail",
        weight: 1,
        sourceType: "text",
        bookName: "测试书",
        author: "作者甲"
    )

    private func prepared() -> PreparedSourceSwitch {
        let detail = BookDetailModel(
            sourceID: "new",
            sourceName: "书源新",
            title: "测试书",
            author: "作者甲",
            chapterListUrl: "https://switch.invalid/new/toc",
            url: "https://switch.invalid/new/detail"
        )
        let chapters = (0..<3).map {
            ChapterItem(sourceID: "new", title: "第\($0 + 1)章",
                        url: "https://switch.invalid/new/\($0)", index: $0)
        }
        return PreparedSourceSwitch(
            targetSourceID: "new",
            targetBookID: "new::https://switch.invalid/new/detail",
            targetDetail: detail,
            targetChapters: chapters,
            mappedChapter: chapters[1],
            mappingMethod: .titleMatch,
            isFallbackToFirstChapter: false,
            suggestedOffset: 12
        )
    }

    private func progress(bookID: String, title: String = "第一章", percent: Double = 0.1,
                          inShelf: Bool = true) -> ReadingProgressEntry {
        let locator = ReaderLocator(
            bookID: bookID, sourceID: "new", chapterID: "\(bookID)-chapter",
            chapterURL: "https://switch.invalid/chapter", chapterTitle: title, chapterIndex: 0,
            paragraphIndex: 0, textOffset: 0, scrollOffset: 0, pageIndex: 1, totalPages: 2,
            progressPercent: percent, fontSize: 18, lineHeight: 1.5, screenSize: .zero,
            readingMode: .paged, updatedAt: Date()
        )
        return ReadingProgressEntry(
            bookID: bookID, bookTitle: "测试书", author: "作者甲", coverURL: "",
            coverLocalPath: "", chapterURL: "https://switch.invalid/chapter", chapterTitle: title,
            offset: percent, createdAt: Date(), updatedAt: Date(), locator: locator,
            isInBookshelf: inShelf
        )
    }

    private func makeCoordinator(
        prepared: PreparedSourceSwitch,
        commit: StubCommitUseCase = StubCommitUseCase(.failure(.storageFailure("unused"))),
        progress: StubProgressRepository = StubProgressRepository()
    ) -> SourceSwitchCoordinator {
        SourceSwitchCoordinator(
            switchBookSourceUseCase: StubSwitchBookSourceUseCase(result: prepared),
            commitPreparedSourceSwitchUseCase: commit,
            progressRepository: progress
        )
    }

    func testPrepareBuildsCatalogAndRejectsStaleOperation() async throws {
        let prepared = prepared()
        let coordinator = makeCoordinator(prepared: prepared)
        let request = SourceSwitchPrepareRequest(
            candidate: candidateSource,
            currentDetail: nil,
            currentChapter: nil,
            currentChapterIndex: nil,
            currentOffset: 0,
            precheckContent: false,
            expectedSourceType: "text"
        )

        let preparation = try await coordinator.prepare(request, isCurrent: { true })
        XCTAssertEqual(preparation.prepared.targetBookID, prepared.targetBookID)
        XCTAssertEqual(preparation.catalog.chapters.count, 3)
        XCTAssertEqual(preparation.catalog.firstOffsetByID[prepared.targetChapters[1].id] ?? -1, 1)
        XCTAssertEqual(preparation.dialect, .legado)
        XCTAssertEqual(preparation.targetSourceName, "书源新")

        do {
            _ = try await coordinator.prepare(request, isCurrent: { false })
            XCTFail("A superseded prepare must not reach the commit phase")
        } catch is CancellationError {
            // expected
        }
    }

    func testCommitInstallsThenPublishesExactlyOnce() async throws {
        let prepared = prepared()
        let catalog = try await ChapterCatalogSnapshot.prepare(chapters: prepared.targetChapters)
        let preparation = SourceSwitchPreparation(
            candidate: candidateSource,
            prepared: prepared,
            catalog: catalog,
            dialect: .legado
        )
        let commitResult = SourceSwitchCommitResult(
            targetBookID: prepared.targetBookID,
            targetProgress: progress(bookID: prepared.targetBookID, inShelf: true),
            targetExtra: BookExtraEntry(bookID: prepared.targetBookID, totalChapterNum: 3),
            didReplaceBookshelfEntry: true
        )
        let commit = StubCommitUseCase(.success(commitResult))
        let coordinator = makeCoordinator(prepared: prepared, commit: commit)

        var order: [String] = []
        var events: [AppliedBookSourceSwitch] = []
        let token = AppliedBookSourceSwitch.changes.sink { change in
            events.append(change)
            order.append("publish")
        }
        defer { token.cancel() }

        let outcome = try await coordinator.commit(
            preparation,
            previousBookID: "old::https://switch.invalid/old",
            previousProgress: progress(bookID: "old::https://switch.invalid/old"),
            previousExtra: nil,
            mode: .replaceBookshelfEntry,
            isCurrent: { true },
            install: { change, result in
                order.append("install")
                XCTAssertEqual(change.previousBookID, "old::https://switch.invalid/old")
                XCTAssertEqual(change.progress, commitResult.targetProgress)
                XCTAssertEqual(change.extra, commitResult.targetExtra)
                XCTAssertEqual(result, commitResult)
            }
        )

        guard case .applied(let application) = outcome else {
            XCTFail("Expected an applied outcome")
            return
        }
        XCTAssertEqual(application.commitResult, commitResult)
        XCTAssertEqual(application.change.prepared, prepared)
        XCTAssertEqual(order, ["install", "publish"])
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.previousBookID ?? "", "old::https://switch.invalid/old")

        let requests = await commit.recordedRequests()
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.previousBookID ?? "", "old::https://switch.invalid/old")
        XCTAssertEqual(requests.first?.mode, SourceSwitchCommitMode.replaceBookshelfEntry)
        XCTAssertFalse(requests.first?.overwriteTarget ?? true)
    }

    func testCommitReturnsConflictWithoutPublishing() async throws {
        let prepared = prepared()
        let catalog = try await ChapterCatalogSnapshot.prepare(chapters: prepared.targetChapters)
        let preparation = SourceSwitchPreparation(
            candidate: candidateSource,
            prepared: prepared,
            catalog: catalog,
            dialect: .legado
        )
        let existing = progress(bookID: prepared.targetBookID, title: "旧章", percent: 0.42, inShelf: true)
        let coordinator = makeCoordinator(
            prepared: prepared,
            commit: StubCommitUseCase(.failure(.targetAlreadyExists(prepared.targetBookID))),
            progress: StubProgressRepository(entries: [prepared.targetBookID: existing])
        )

        var eventCount = 0
        let token = AppliedBookSourceSwitch.changes.sink { _ in eventCount += 1 }
        defer { token.cancel() }

        let outcome = try await coordinator.commit(
            preparation,
            previousBookID: "old::https://switch.invalid/old",
            previousProgress: nil,
            previousExtra: nil,
            mode: .transient,
            preservedOffset: 7,
            isCurrent: { true },
            install: { _, _ in XCTFail("A conflict must not install a change") }
        )

        guard case .conflict(let conflict) = outcome else {
            XCTFail("Expected a conflict outcome")
            return
        }
        XCTAssertEqual(conflict.targetBookID, prepared.targetBookID)
        XCTAssertEqual(conflict.targetSourceName, "书源新")
        XCTAssertEqual(conflict.bookTitle, "测试书")
        XCTAssertEqual(conflict.existingChapterTitle ?? "", "旧章")
        XCTAssertEqual(conflict.existingProgressPercent ?? -1, 0.42)
        XCTAssertEqual(conflict.mode, .transient)
        XCTAssertEqual(conflict.preservedOffset ?? -1, 7)
        XCTAssertEqual(eventCount, 0)
    }
}

final class SourceDialectTests: XCTestCase {
    func testDialectUsesRuleEngineThenMainJsThenNativeMediaFallback() {
        XCTAssertEqual(SourceExecutionRouting.dialect(for: source(ruleEngine: "xiangse-adapter")), .xbs)
        XCTAssertEqual(SourceExecutionRouting.dialect(for: source(ruleEngine: "legacy-xiangse")), .xbs)
        XCTAssertEqual(SourceExecutionRouting.dialect(for: source(ruleEngine: "legado", mainJs: "function search() {}")), .js)
        XCTAssertEqual(SourceExecutionRouting.dialect(for: source(ruleEngine: "legado")), .legado)
        XCTAssertEqual(SourceExecutionRouting.dialect(for: source(ruleEngine: nil, sourceType: "video", hasLegado: false)), .xbs)
        XCTAssertEqual(SourceExecutionRouting.dialect(for: source(ruleEngine: nil, sourceType: "text", hasLegado: false)), .legado)
    }

    func testAllDialectsExposeTheCapabilitiesSwitchPreparationUses() {
        for dialect in SourceDialect.allCases {
            XCTAssertTrue(dialect.capabilities.contains(.bookDetail))
            XCTAssertTrue(dialect.capabilities.contains(.chapterList))
            XCTAssertTrue(dialect.capabilities.contains(.chapterContent))
            XCTAssertTrue(dialect.capabilities.contains(.contentPrecheck))
        }
    }

    private func source(
        ruleEngine: String?,
        mainJs: String? = nil,
        sourceType: String = "text",
        hasLegado: Bool = true
    ) -> NormalizedBookSource {
        let legado = hasLegado || mainJs != nil
            ? LegadoBookSource(bookSourceUrl: "https://dialect.invalid", bookSourceName: "方言测试", mainJs: mainJs)
            : nil
        let action = NormalizedSourceAction(
            actionID: "searchBook", parserID: "default", host: "", httpHeaders: [:],
            validConfig: nil, success: nil, responseFormatType: "html", responseDecryptType: nil,
            jsParser: nil, requestInfo: "", list: nil, bookName: nil, title: nil, detailUrl: nil,
            url: nil, author: nil, cover: nil, desc: nil, cat: nil, status: nil,
            lastChapterTitle: nil, updateTime: nil, chapterListUrl: nil, content: nil,
            nextPageUrl: nil, moreKeys: [:]
        )
        return NormalizedBookSource(
            alias: "dialect", sourceName: "方言测试", sourceUrl: "https://dialect.invalid",
            sourceType: sourceType, isEnabled: true, weight: 0, miniAppVersion: nil,
            lastModifyTime: nil, httpHeaders: [:], searchBook: action, bookDetail: action,
            chapterList: action, chapterContent: action, bookWorld: [:],
            ruleEngine: ruleEngine, legadoSource: legado
        )
    }
}

private struct StubSwitchBookSourceUseCase: SwitchBookSourceUseCaseProtocol {
    let result: PreparedSourceSwitch

    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        forceRefresh: Bool
    ) async throws -> [AlternativeSource] {
        []
    }

    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        forceRefresh: Bool,
        onProgress: @escaping @Sendable (CandidateSearchProgress) -> Void
    ) async throws -> [AlternativeSource] {
        []
    }

    func disableCandidateSource(_ candidate: AlternativeSource) async throws {}

    func prepareSwitch(
        candidate: AlternativeSource,
        currentDetail: BookDetailModel?,
        currentChapter: ChapterItem?,
        currentChapterIndex: Int?,
        currentOffset: Double,
        precheckContent: Bool,
        expectedSourceType: String
    ) async throws -> PreparedSourceSwitch {
        result
    }
}

private actor StubCommitUseCase: CommitPreparedSourceSwitchUseCaseProtocol {
    enum Outcome {
        case success(SourceSwitchCommitResult)
        case failure(SourceSwitchCommitError)
    }

    private let outcome: Outcome
    private var requests: [SourceSwitchCommitRequest] = []

    init(_ outcome: Outcome) {
        self.outcome = outcome
    }

    func execute(request: SourceSwitchCommitRequest) async throws -> SourceSwitchCommitResult {
        requests.append(request)
        switch outcome {
        case .success(let result):
            return result
        case .failure(let error):
            throw error
        }
    }

    func discardReplacedShelfEntry(bookID: String) async throws {}

    func recordedRequests() -> [SourceSwitchCommitRequest] { requests }
}

private struct StubProgressRepository: ProgressRepositoryProtocol {
    var entries: [String: ReadingProgressEntry] = [:]

    func fetch(bookID: String) async throws -> ReadingProgressEntry? { entries[bookID] }
    func fetchAll(limit: Int) async throws -> [ReadingProgressEntry] {
        Array(entries.values.prefix(limit))
    }
    func fetchBookshelf(limit: Int) async throws -> [ReadingProgressEntry] {
        Array(entries.values.filter(\.isInBookshelf).prefix(limit))
    }
    func fetchBookshelfProgress(limit: Int) async throws -> [BookshelfProgressSnapshot] { [] }
    func save(_ entry: ReadingProgressEntry) async throws {}
    func saveToBookshelf(_ entry: ReadingProgressEntry, groupID: String?) async throws {}
    func saveReplacingNewer(_ entry: ReadingProgressEntry) async throws {}
    func remove(bookID: String) async throws {}
    func count() async throws -> Int { entries.count }
    func countBookshelf() async throws -> Int { entries.values.filter(\.isInBookshelf).count }
}
