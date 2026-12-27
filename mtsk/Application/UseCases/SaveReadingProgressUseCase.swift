//
//  SaveReadingProgressUseCase.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

struct SaveReadingProgressUseCase {
    private let progressRepository: ProgressRepositoryProtocol
    private let coverStore: CoverStore

    init(progressRepository: ProgressRepositoryProtocol, coverStore: CoverStore) {
        self.progressRepository = progressRepository
        self.coverStore = coverStore
    }

    func buildEntry(
        bookID: String,
        bookTitle: String,
        bookAuthor: String?,
        coverURL: String?,
        chapterURL: String,
        chapterTitle: String,
        offset: Double,
        locator: ReaderLocator? = nil,
        isInBookshelf: Bool? = nil,
        updatedAt: Date = Date(),
        shouldCacheCover: Bool = false
    ) async throws -> ReadingProgressEntry {
        let existing = try await progressRepository.fetch(bookID: bookID)
        let resolvedAuthor = normalizedString(bookAuthor) ?? existing?.author ?? ""
        let resolvedCoverURL = normalizedString(coverURL) ?? existing?.coverURL ?? ""
        let resolvedLocator = locator ?? existing?.locator
        let resolvedInBookshelf = isInBookshelf ?? existing?.isInBookshelf ?? false

        let localCoverPath: String
        if !resolvedCoverURL.isEmpty {
            // 旧的本地封面只在封面地址没变时沿用：地址换了还拿旧文件，会一直显示旧封面，也跳过新封面的缓存。
            let sameCover = existing.map { $0.coverURL == resolvedCoverURL } ?? false
            let cachedPath = await coverStore.cachedPath(forRemoteURL: resolvedCoverURL)
                ?? (sameCover ? existing?.coverLocalPath : nil)
                ?? ""
            if cachedPath.isEmpty, shouldCacheCover {
                localCoverPath = await coverStore.cacheCoverIfNeeded(remoteURLString: resolvedCoverURL) ?? ""
            } else {
                localCoverPath = cachedPath
            }
        } else {
            localCoverPath = existing?.coverLocalPath ?? ""
        }

        return ReadingProgressEntry(
            bookID: bookID,
            bookTitle: bookTitle,
            author: resolvedAuthor,
            coverURL: resolvedCoverURL,
            coverLocalPath: localCoverPath,
            chapterURL: chapterURL,
            chapterTitle: chapterTitle,
            offset: offset,
            createdAt: existing?.createdAt ?? updatedAt,
            updatedAt: updatedAt,
            locator: resolvedLocator,
            isInBookshelf: resolvedInBookshelf
        )
    }

    func execute(
        bookID: String,
        bookTitle: String,
        bookAuthor: String?,
        coverURL: String?,
        chapterURL: String,
        chapterTitle: String,
        offset: Double,
        locator: ReaderLocator? = nil,
        isInBookshelf: Bool? = nil,
        updatedAt: Date = Date(),
        shouldCacheCover: Bool = false,
        shelfIntent: ShelfWriteIntent? = nil
    ) async throws {
        let entry = try await buildEntry(
            bookID: bookID,
            bookTitle: bookTitle,
            bookAuthor: bookAuthor,
            coverURL: coverURL,
            chapterURL: chapterURL,
            chapterTitle: chapterTitle,
            offset: offset,
            locator: locator,
            isInBookshelf: isInBookshelf,
            updatedAt: updatedAt,
            shouldCacheCover: shouldCacheCover
        )
        if let shelfIntent {
            try await progressRepository.save(entry, intent: shelfIntent)
        } else {
            try await progressRepository.save(entry)
        }
    }

    private func normalizedString(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }
}
