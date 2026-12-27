//
//  ReaderProgressService.swift
//  mtsk
//
//  Created by Codex on 2026/5/3.
//

import Foundation

struct ReaderProgressService {
    private let saveReadingProgressUseCase: SaveReadingProgressUseCase
    private let progressRepository: ProgressRepositoryProtocol

    init(
        saveReadingProgressUseCase: SaveReadingProgressUseCase,
        progressRepository: ProgressRepositoryProtocol
    ) {
        self.saveReadingProgressUseCase = saveReadingProgressUseCase
        self.progressRepository = progressRepository
    }

    func fetch(bookID: String) async throws -> ReadingProgressEntry? {
        try await progressRepository.fetch(bookID: bookID)
    }

    func save(
        bookID: String,
        bookTitle: String,
        bookAuthor: String?,
        coverURL: String?,
        chapterURL: String,
        chapterTitle: String,
        offset: Double,
        locator: ReaderLocator?,
        isInBookshelf: Bool? = nil,
        updatedAt: Date = Date(),
        shelfIntent: ShelfWriteIntent? = nil
    ) async throws {
        try await saveReadingProgressUseCase.execute(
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
            shelfIntent: shelfIntent
        )
    }
}
