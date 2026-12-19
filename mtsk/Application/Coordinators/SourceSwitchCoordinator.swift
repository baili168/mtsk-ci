//
//  SourceSwitchCoordinator.swift
//  mtsk
//
//  One prepare -> commit -> publish pipeline shared by ReaderStore,
//  BookDetailViewModel and ChapterListViewModel. Callers keep their UI state;
//  this type owns candidate preparation, identity/conflict checks, persistence
//  and the single AppliedBookSourceSwitch event.
//

import Foundation

/// Inputs for the shared prepare phase.
struct SourceSwitchPrepareRequest {
    let candidate: AlternativeSource
    let currentDetail: BookDetailModel?
    let currentChapter: ChapterItem?
    let currentChapterIndex: Int?
    let currentOffset: Double
    let precheckContent: Bool
    let expectedSourceType: String
}

/// A prepared switch plus the catalog snapshot every caller installs after commit.
struct SourceSwitchPreparation {
    let candidate: AlternativeSource?
    let prepared: PreparedSourceSwitch
    let catalog: ChapterCatalogSnapshot
    let dialect: SourceDialect

    init(
        candidate: AlternativeSource? = nil,
        prepared: PreparedSourceSwitch,
        catalog: ChapterCatalogSnapshot,
        dialect: SourceDialect = .legado
    ) {
        self.candidate = candidate
        self.prepared = prepared
        self.catalog = catalog
        self.dialect = dialect
    }

    var targetSourceName: String {
        candidate?.sourceName ?? prepared.targetDetail.sourceName
    }
}

/// A committed switch. `change` is both the value returned to the caller and
/// the value published on AppliedBookSourceSwitch.changes.
struct SourceSwitchApplication {
    let preparation: SourceSwitchPreparation
    let commitResult: SourceSwitchCommitResult
    let change: AppliedBookSourceSwitch
}

enum SourceSwitchCommitOutcome {
    case applied(SourceSwitchApplication)
    case conflict(SourceSwitchConflict)
}

@MainActor
final class SourceSwitchCoordinator {
    private let switchBookSourceUseCase: any SwitchBookSourceUseCaseProtocol
    private let commitPreparedSourceSwitchUseCase: any CommitPreparedSourceSwitchUseCaseProtocol
    private let progressRepository: any ProgressRepositoryProtocol
    private let sourceRepository: (any SourceRepositoryProtocol)?

    init(
        switchBookSourceUseCase: any SwitchBookSourceUseCaseProtocol,
        commitPreparedSourceSwitchUseCase: any CommitPreparedSourceSwitchUseCaseProtocol,
        progressRepository: any ProgressRepositoryProtocol,
        sourceRepository: (any SourceRepositoryProtocol)? = nil
    ) {
        self.switchBookSourceUseCase = switchBookSourceUseCase
        self.commitPreparedSourceSwitchUseCase = commitPreparedSourceSwitchUseCase
        self.progressRepository = progressRepository
        self.sourceRepository = sourceRepository
    }

    /// Fetch the target detail/catalog and validate the prepared result.
    ///
    /// `isCurrent` is the caller's identity/staleness token (operation ID,
    /// book/source identity, visibility). It is checked after every await so a
    /// superseded switch never reaches the commit phase.
    func prepare(
        _ request: SourceSwitchPrepareRequest,
        isCurrent: () -> Bool
    ) async throws -> SourceSwitchPreparation {
        try Task.checkCancellation()
        let prepared = try await switchBookSourceUseCase.prepareSwitch(
            candidate: request.candidate,
            currentDetail: request.currentDetail,
            currentChapter: request.currentChapter,
            currentChapterIndex: request.currentChapterIndex,
            currentOffset: request.currentOffset,
            precheckContent: request.precheckContent,
            expectedSourceType: request.expectedSourceType
        )
        let catalog = try await ChapterCatalogSnapshot.prepare(chapters: prepared.targetChapters)
        let dialect = await resolveDialect(sourceID: prepared.targetSourceID)
        if request.precheckContent {
            guard dialect.capabilities.contains(.contentPrecheck) else {
                throw SourceSwitchError.unreadableContent("目标书源不支持正文预检")
            }
        }
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        if request.precheckContent, prepared.prefetchedContent == nil {
            throw SourceSwitchError.unreadableContent("换源预检未获取到正文")
        }
        return SourceSwitchPreparation(
            candidate: request.candidate,
            prepared: prepared,
            catalog: catalog,
            dialect: dialect
        )
    }

    /// Persist the switch and publish exactly one AppliedBookSourceSwitch.
    ///
    /// `install` runs synchronously on the main actor before the event is
    /// published, so the initiating view model has already installed its UI
    /// state when other screens observe the change.
    func commit(
        _ preparation: SourceSwitchPreparation,
        previousBookID: String,
        previousProgress: ReadingProgressEntry?,
        previousExtra: BookExtraEntry?,
        mode: SourceSwitchCommitMode,
        overwriteTarget: Bool = false,
        preservedOffset: Double? = nil,
        isCurrent: () -> Bool,
        install: (AppliedBookSourceSwitch, SourceSwitchCommitResult) -> Void
    ) async throws -> SourceSwitchCommitOutcome {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        let request = SourceSwitchCommitRequest(
            previousBookID: previousBookID,
            previousProgress: previousProgress,
            previousExtra: previousExtra,
            prepared: preparation.prepared,
            mode: mode,
            overwriteTarget: overwriteTarget
        )
        let commitResult: SourceSwitchCommitResult
        do {
            commitResult = try await commitPreparedSourceSwitchUseCase.execute(request: request)
        } catch SourceSwitchCommitError.targetAlreadyExists(let targetBookID) {
            guard isCurrent() else { throw CancellationError() }
            let existingProgress = try? await progressRepository.fetch(bookID: targetBookID)
            guard isCurrent() else { throw CancellationError() }
            let conflict = SourceSwitchConflict(
                targetBookID: targetBookID,
                targetSourceName: preparation.targetSourceName,
                bookTitle: preparation.prepared.targetDetail.displayTitle,
                existingChapterTitle: existingProgress?.chapterTitle,
                existingProgressPercent: existingProgress?.locator?.progressPercent,
                prepared: preparation.prepared,
                mode: mode,
                preservedOffset: preservedOffset
            )
            return .conflict(conflict)
        }
        guard isCurrent() else { throw CancellationError() }
        let change = makeAppliedChange(
            previousBookID: previousBookID,
            prepared: preparation.prepared,
            catalog: preparation.catalog,
            progress: commitResult.targetProgress,
            extra: commitResult.targetExtra
        )
        install(change, commitResult)
        publish(change)
        return .applied(SourceSwitchApplication(
            preparation: preparation,
            commitResult: commitResult,
            change: change
        ))
    }

    /// Build the one event shape used by every switch entry point (including
    /// reopening an existing target, which does not commit a new migration).
    func makeAppliedChange(
        previousBookID: String,
        prepared: PreparedSourceSwitch,
        catalog: ChapterCatalogSnapshot,
        progress: ReadingProgressEntry?,
        extra: BookExtraEntry?
    ) -> AppliedBookSourceSwitch {
        AppliedBookSourceSwitch(
            previousBookID: previousBookID,
            prepared: prepared,
            catalog: catalog,
            progress: progress,
            extra: extra
        )
    }

    func publish(_ change: AppliedBookSourceSwitch) {
        AppliedBookSourceSwitch.publish(change)
    }

    private func resolveDialect(sourceID: String) async -> SourceDialect {
        guard let sourceRepository,
              let stored = try? await sourceRepository.resolveBookSource(alias: sourceID) else {
            return .legado
        }
        return SourceExecutionRouting.dialect(for: stored.normalized)
    }
}
