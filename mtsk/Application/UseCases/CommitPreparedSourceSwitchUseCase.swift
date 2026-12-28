//
//  CommitPreparedSourceSwitchUseCase.swift
//  mtsk
//
//  Created by Codex on 2026/9/10.
//

import CoreGraphics
import Foundation
import Combine

/// Published synchronously after the caller installs a successful switch. Reuse
/// the already prepared catalog, including for a reader covering a catalog sheet.
struct AppliedBookSourceSwitch: Sendable {
    let previousBookID: String
    let prepared: PreparedSourceSwitch
    let catalog: ChapterCatalogSnapshot
    let progress: ReadingProgressEntry?
    let extra: BookExtraEntry?

    @MainActor static let changes = PassthroughSubject<AppliedBookSourceSwitch, Never>()

    @MainActor static func publish(previousBookID: String, prepared: PreparedSourceSwitch,
                                   catalog: ChapterCatalogSnapshot, progress: ReadingProgressEntry?, extra: BookExtraEntry?) {
        publish(Self(previousBookID: previousBookID, prepared: prepared, catalog: catalog, progress: progress, extra: extra))
    }

    /// Publish the exact value the caller installed. Keeping one instance makes
    /// the coordinator's result and the observed event identical.
    @MainActor static func publish(_ change: AppliedBookSourceSwitch) {
        guard !change.previousBookID.isEmpty, change.previousBookID != change.prepared.targetBookID else { return }
        changes.send(change)
    }
}

extension PreparedSourceSwitch {
    func searchItem(sourceType: String) -> SearchBookItem {
        let detail = targetDetail
        return SearchBookItem(sourceID: targetSourceID, sourceName: detail.sourceName, sourceType: sourceType,
            weight: 0, bookName: detail.displayTitle, author: detail.author, detailUrl: targetDetailURL,
            url: detail.url, cover: detail.cover, desc: detail.desc, category: detail.category,
            status: detail.status, lastChapterTitle: detail.lastChapterTitle, wordCount: nil, infoHtml: detail.infoHtml)
    }
}

protocol CommitPreparedSourceSwitchUseCaseProtocol: Sendable {
    func execute(request: SourceSwitchCommitRequest) async throws -> SourceSwitchCommitResult
    /// 打开现有目标书籍后，清理原书源的书架记录，避免同一本书出现两条。
    func discardReplacedShelfEntry(bookID: String, replacedBy targetID: String) async throws
}

struct CommitPreparedSourceSwitchUseCase: CommitPreparedSourceSwitchUseCaseProtocol {
    private let migrationRepository: SourceSwitchMigrationRepositoryProtocol
    private let progressRepository: ProgressRepositoryProtocol
    private let bookExtraRepository: BookExtraRepositoryProtocol

    init(
        migrationRepository: SourceSwitchMigrationRepositoryProtocol,
        progressRepository: ProgressRepositoryProtocol,
        bookExtraRepository: BookExtraRepositoryProtocol
    ) {
        self.migrationRepository = migrationRepository
        self.progressRepository = progressRepository
        self.bookExtraRepository = bookExtraRepository
    }

    func execute(request: SourceSwitchCommitRequest) async throws -> SourceSwitchCommitResult {
        try Task.checkCancellation()
        // 1. Transient Mode: atomic replacement via the migration repository.
        // Without explicit overwrite the transaction refuses a bookshelf
        // target; with overwriteTarget (user-confirmed force from a transient
        // conflict) it uses replacement semantics inside the same transaction.
        if request.mode == .transient {
            let transientProgress = makeTargetProgress(
                prepared: request.prepared,
                previousProgress: request.previousProgress,
                isInBookshelf: false
            )
            let previousBookID = request.previousBookID.trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                try await migrationRepository.commitTransientReplacement(
                    previousBookID: previousBookID.isEmpty ? nil : previousBookID,
                    targetProgress: transientProgress,
                    overwriteTarget: request.overwriteTarget
                )
            } catch let error as SourceSwitchCommitError {
                throw error
            } catch {
                throw SourceSwitchCommitError.storageFailure("保存临时阅读进度失败: \(error.localizedDescription)")
            }

            return SourceSwitchCommitResult(
                targetBookID: request.prepared.targetBookID,
                targetProgress: transientProgress,
                targetExtra: nil,
                didReplaceBookshelfEntry: false
            )
        }

        // 2. Replace Bookshelf Entry Mode: only a real bookshelf record blocks the switch.
        // A transient target (in_bookshelf == false) is overwritten atomically instead.
        // The pre-check below is an early exit for conflict UX; the migration
        // repository rechecks inside the same BEGIN IMMEDIATE transaction, so a
        // target promoted between the check and the commit aborts instead of
        // being deleted. Only an explicit user-confirmed overwrite skips the
        // in-transaction recheck.
        var effectiveOverwriteTarget = request.overwriteTarget
        var requireTargetNotBookshelf = false
        if !request.overwriteTarget {
            let targetStatus: SourceSwitchTargetStatus
            do {
                targetStatus = try await migrationRepository.checkTargetStatus(
                    targetBookID: request.prepared.targetBookID
                )
            } catch let error as SourceSwitchCommitError {
                throw error
            } catch {
                throw SourceSwitchCommitError.storageFailure("检查目标书源冲突失败: \(error.localizedDescription)")
            }

            if targetStatus == .bookshelf {
                throw SourceSwitchCommitError.targetAlreadyExists(request.prepared.targetBookID)
            }
            requireTargetNotBookshelf = true
            if targetStatus == .transient {
                effectiveOverwriteTarget = true
            }
        }

        // 3. Resolve previous records strictly (never swallow errors or missing book as transient)
        let previousProgress: ReadingProgressEntry
        if let passed = request.previousProgress {
            previousProgress = passed
        } else {
            let fetched: ReadingProgressEntry?
            do {
                fetched = try await progressRepository.fetch(bookID: request.previousBookID)
            } catch {
                throw SourceSwitchCommitError.storageFailure("获取原书籍进度失败: \(error.localizedDescription)")
            }
            guard let valid = fetched else {
                throw SourceSwitchCommitError.previousBookNotFound(request.previousBookID)
            }
            previousProgress = valid
        }

        let previousExtra: BookExtraEntry?
        if let passed = request.previousExtra {
            previousExtra = passed
        } else {
            do {
                previousExtra = try await bookExtraRepository.fetch(bookID: request.previousBookID)
            } catch {
                throw SourceSwitchCommitError.storageFailure("获取原书籍扩展信息失败: \(error.localizedDescription)")
            }
        }

        // 4. Build target reading progress
        let targetProgress = makeTargetProgress(
            prepared: request.prepared,
            previousProgress: previousProgress,
            isInBookshelf: true
        )

        // 5. Build target book extra (migrating user-customized fields, updating total chapter count)
        let targetExtra = makeTargetBookExtra(
            prepared: request.prepared,
            previousExtra: previousExtra
        )

        // 6. Execute atomic transaction in SQLite
        let payload = SourceSwitchMigrationPayload(
            previousBookID: request.previousBookID,
            targetProgress: targetProgress,
            targetExtra: targetExtra,
            overwriteTarget: effectiveOverwriteTarget,
            requireTargetNotBookshelf: requireTargetNotBookshelf
        )
        try Task.checkCancellation()
        try await migrationRepository.commitMigration(payload)

        return SourceSwitchCommitResult(
            targetBookID: request.prepared.targetBookID,
            targetProgress: targetProgress,
            targetExtra: targetExtra,
            didReplaceBookshelfEntry: true
        )
    }

    func discardReplacedShelfEntry(bookID: String, replacedBy targetID: String) async throws {
        guard !bookID.isEmpty, !targetID.isEmpty, bookID != targetID else { return }
        try await migrationRepository.deleteReplacedShelfEntry(bookID: bookID, replacedBy: targetID)
    }

    private func makeTargetProgress(
        prepared: PreparedSourceSwitch,
        previousProgress: ReadingProgressEntry?,
        isInBookshelf: Bool
    ) -> ReadingProgressEntry {
        let effectiveOffset = prepared.isFallbackToFirstChapter ? 0.0 : prepared.suggestedOffset
        let resolvedAuthor = trimmedNonEmptyString(prepared.targetDetail.author)
            ?? previousProgress?.author
            ?? ""
        // Candidate source's cover takes precedence; fallback to previous cover if candidate has none
        let resolvedCover = trimmedNonEmptyString(prepared.targetDetail.cover)
            ?? previousProgress?.coverURL
            ?? ""

        let locator = makeTargetLocator(
            prepared: prepared,
            previousLocator: previousProgress?.locator
        )

        let createdAt = previousProgress?.createdAt ?? Date()
        let updatedAt = Date()

        return ReadingProgressEntry(
            bookID: prepared.targetBookID,
            bookTitle: prepared.targetDetail.displayTitle,
            author: resolvedAuthor,
            coverURL: resolvedCover,
            coverLocalPath: "", // Cleared: candidate source cover must be re-cached
            chapterURL: prepared.mappedChapter.url,
            chapterTitle: prepared.mappedChapter.title,
            offset: effectiveOffset,
            createdAt: createdAt,
            updatedAt: updatedAt,
            locator: locator,
            isInBookshelf: isInBookshelf
        )
    }

    private func makeTargetLocator(
        prepared: PreparedSourceSwitch,
        previousLocator: ReaderLocator?
    ) -> ReaderLocator {
        let effectiveOffset = prepared.isFallbackToFirstChapter ? 0.0 : prepared.suggestedOffset
        return ReaderLocator(
            bookID: prepared.targetBookID,
            sourceID: prepared.targetSourceID,
            chapterID: prepared.mappedChapter.id,
            chapterURL: prepared.mappedChapter.url,
            chapterTitle: prepared.mappedChapter.title,
            chapterIndex: prepared.mappedChapter.index,
            paragraphIndex: 0, // Reset: old text coordinates do not apply to candidate source
            textOffset: 0,     // Reset: old text coordinates do not apply to candidate source
            scrollOffset: effectiveOffset,
            pageIndex: prepared.isFallbackToFirstChapter ? 0 : Int(effectiveOffset.rounded()),
            totalPages: 1,
            progressPercent: 0.0,
            fontSize: previousLocator?.fontSize ?? 18.0,
            lineHeight: previousLocator?.lineHeight ?? 1.5,
            screenSize: previousLocator?.screenSize ?? .zero,
            readingMode: previousLocator?.readingMode ?? .paged,
            updatedAt: Date()
        )
    }

    private func makeTargetBookExtra(
        prepared: PreparedSourceSwitch,
        previousExtra: BookExtraEntry?
    ) -> BookExtraEntry {
        BookExtraEntry(
            bookID: prepared.targetBookID,
            customCover: previousExtra?.customCover,
            customIntro: previousExtra?.customIntro,
            groupID: previousExtra?.groupID,
            stopUpdate: previousExtra?.stopUpdate ?? false,
            totalChapterNum: prepared.targetChapters.count,
            lastCheckTime: Date(),
            customTag: previousExtra?.customTag,
            extraJSON: previousExtra?.extraJSON
        )
    }
}
