//
//  SQLiteSourceSwitchMigrationRepository.swift
//  mtsk
//
//  Created by Codex on 2026/9/10.
//

import Foundation

actor SQLiteSourceSwitchMigrationRepository: SourceSwitchMigrationRepositoryProtocol {
    private let database: Database
    private let didChange: (@MainActor @Sendable () -> Void)?

    init(database: Database, didChange: (@MainActor @Sendable () -> Void)? = nil) {
        self.database = database
        self.didChange = didChange
    }

    func checkTargetStatus(targetBookID: String) async throws -> SourceSwitchTargetStatus {
        // Aggregate both tables before deciding: a transient progress row must
        // not shadow a bookshelf book_extra for the same target. Uses the same
        // COUNT/MAX aggregate semantics as the in-transaction guard.
        let progressRows = try await database.query(
            """
            SELECT COUNT(*) AS progress_count,
                   MAX(CASE WHEN in_bookshelf != 0 THEN 1 ELSE 0 END) AS has_bookshelf
            FROM reading_progress WHERE id = ? OR book_id = ?;
            """,
            bindings: [.text(targetBookID), .text(targetBookID)]
        )
        let extraRows = try await database.query(
            "SELECT COUNT(*) AS extra_count FROM book_extra WHERE book_id = ?;",
            bindings: [.text(targetBookID)]
        )
        let progressCount = progressRows.first?.integer("progress_count") ?? 0
        let hasBookshelfProgress = (progressRows.first?.integer("has_bookshelf") ?? 0) != 0
        let hasExtra = (extraRows.first?.integer("extra_count") ?? 0) > 0
        if hasBookshelfProgress || hasExtra {
            return .bookshelf
        }
        return progressCount > 0 ? .transient : .none
    }

    func checkTargetExists(targetBookID: String) async throws -> Bool {
        try await checkTargetStatus(targetBookID: targetBookID) == .bookshelf
    }

    func commitTransientReplacement(
        previousBookID: String?,
        targetProgress: ReadingProgressEntry,
        overwriteTarget: Bool
    ) async throws {
        // The bookshelf guard and all writes run inside one BEGIN IMMEDIATE
        // transaction in Database: a concurrent book_extra (or bookshelf
        // progress) write cannot slip between the check and the insert, and a
        // lone book_extra no longer needs a progress UNIQUE conflict to block us.
        // An explicit user-confirmed overwrite skips the guard and removes the
        // target rows unconditionally inside the same transaction.
        do {
            try await database.executeGuardedTransientReplacement(
                targetBookID: targetProgress.bookID,
                previousBookID: previousBookID,
                insertTarget: makeInsertProgressStatement(for: targetProgress),
                overwriteTarget: overwriteTarget
            )
            await didChange?()
        } catch let violation as DatabaseTransientGuardViolation {
            switch violation {
            case .targetBlockedByBookshelf(let bookID):
                throw SourceSwitchCommitError.targetAlreadyExists(bookID)
            }
        } catch {
            let message = error.localizedDescription
            if message.localizedCaseInsensitiveContains("UNIQUE constraint")
                || message.localizedCaseInsensitiveContains("constraint failed") {
                throw SourceSwitchCommitError.targetAlreadyExists(targetProgress.bookID)
            }
            throw SourceSwitchCommitError.storageFailure(message)
        }
    }

    func commitMigration(_ payload: SourceSwitchMigrationPayload) async throws {
        var statements: [SQLiteStatement] = []

        // If overwriteTarget is enabled, purge existing target records first within this atomic transaction
        if payload.overwriteTarget {
            statements.append(
                SQLiteStatement(
                    "DELETE FROM reading_progress WHERE id = ? OR book_id = ?;",
                    bindings: [.text(payload.targetProgress.bookID), .text(payload.targetProgress.bookID)]
                )
            )
            statements.append(
                SQLiteStatement(
                    "DELETE FROM book_extra WHERE book_id = ?;",
                    bindings: [.text(payload.targetProgress.bookID)]
                )
            )
            // 漫画入口优先读这张表；目标以前读过的话，残留行会盖过换源带过来的位置。
            statements.append(
                SQLiteStatement(
                    "DELETE FROM comic_reading_progress WHERE book_id = ?;",
                    bindings: [.text(payload.targetProgress.bookID)]
                )
            )
        }

        // 1. Insert target reading progress (strictly fails on conflict if not overwritten)
        statements.append(makeInsertProgressStatement(for: payload.targetProgress))

        // 2. Insert target book extra if provided (strictly fails on conflict if not overwritten)
        if let targetExtra = payload.targetExtra {
            statements.append(makeInsertExtraStatement(for: targetExtra))
        }

        // 3. Delete previous book's records if previousBookID is present and different from target
        if let previousBookID = payload.previousBookID,
           !previousBookID.isEmpty,
           previousBookID != payload.targetProgress.bookID {
            statements += Database.sourceSwitchStatements(from: previousBookID, to: payload.targetProgress.bookID)
            statements.append(
                SQLiteStatement(
                    "DELETE FROM reading_progress WHERE id = ? OR book_id = ?;",
                    bindings: [.text(previousBookID), .text(previousBookID)]
                )
            )
            statements.append(
                SQLiteStatement(
                    "DELETE FROM book_extra WHERE book_id = ?;",
                    bindings: [.text(previousBookID)]
                )
            )
        }

        do {
            try await database.executeGuardedReplaceMigration(
                targetBookID: payload.targetProgress.bookID,
                requireTargetNotBookshelf: payload.requireTargetNotBookshelf,
                statements: statements
            )
            await didChange?()
        } catch let violation as DatabaseTransientGuardViolation {
            switch violation {
            case .targetBlockedByBookshelf(let bookID):
                throw SourceSwitchCommitError.targetAlreadyExists(bookID)
            }
        } catch {
            let message = error.localizedDescription
            if message.localizedCaseInsensitiveContains("UNIQUE constraint")
                || message.localizedCaseInsensitiveContains("constraint failed") {
                throw SourceSwitchCommitError.targetAlreadyExists(payload.targetProgress.bookID)
            }
            throw SourceSwitchCommitError.storageFailure(message)
        }
    }

    func deleteReplacedShelfEntry(bookID: String, replacedBy targetID: String) async throws {
        do {
            try await database.deleteReplacedShelfEntry(bookID: bookID, replacedBy: targetID)
            await didChange?()
        } catch {
            throw SourceSwitchCommitError.storageFailure(error.localizedDescription)
        }
    }

    private func makeInsertProgressStatement(for entry: ReadingProgressEntry) -> SQLiteStatement {
        SQLiteStatement(
            """
            INSERT INTO reading_progress (
                id, book_id, book_title, author, cover_url, cover_local_path,
                chapter_url, chapter_title, offset, in_bookshelf, created_at, updated_at,
                source_id, chapter_id, chapter_index, paragraph_index, text_offset,
                scroll_offset, page_index, total_pages, progress_percent, reading_mode,
                font_size, line_height, screen_width, screen_height
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(entry.bookID),
                .text(entry.bookID),
                .text(entry.bookTitle),
                .text(entry.author),
                .text(entry.coverURL),
                .text(entry.coverLocalPath),
                .text(entry.chapterURL),
                .text(entry.chapterTitle),
                .double(entry.offset),
                .integer(entry.isInBookshelf ? 1 : 0),
                .double(entry.createdAt.timeIntervalSince1970),
                .double(entry.updatedAt.timeIntervalSince1970),
                .text(entry.locator?.sourceID ?? ""),
                .text(entry.locator?.chapterID ?? ""),
                .integer(Int64(entry.locator?.chapterIndex ?? 0)),
                .integer(Int64(entry.locator?.paragraphIndex ?? 0)),
                .integer(Int64(entry.locator?.textOffset ?? 0)),
                .double(entry.locator?.scrollOffset ?? entry.offset),
                .integer(Int64(entry.locator?.pageIndex ?? Int(entry.offset.rounded()))),
                .integer(Int64(max(entry.locator?.totalPages ?? 1, 1))),
                .double(entry.locator?.progressPercent ?? 0),
                .text(entry.locator?.readingMode.rawValue ?? ReaderReadingMode.paged.rawValue),
                .double(entry.locator?.fontSize ?? 0),
                .double(entry.locator?.lineHeight ?? 0),
                .double(entry.locator?.screenSize.width ?? 0),
                .double(entry.locator?.screenSize.height ?? 0)
            ]
        )
    }

    private func makeInsertExtraStatement(for entry: BookExtraEntry) -> SQLiteStatement {
        SQLiteStatement(
            """
            INSERT INTO book_extra (
                book_id, custom_cover, custom_intro, group_id, stop_update,
                total_chapter_num, last_check_time, custom_tag, extra_json
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """,
            bindings: [
                .text(entry.bookID),
                optionalText(entry.customCover),
                optionalText(entry.customIntro),
                optionalText(entry.groupID),
                .integer(entry.stopUpdate ? 1 : 0),
                .integer(Int64(max(entry.totalChapterNum, 0))),
                .double(entry.lastCheckTime.timeIntervalSince1970),
                optionalText(entry.customTag),
                optionalText(entry.extraJSON)
            ]
        )
    }

    private func optionalText(_ value: String?) -> SQLiteValue {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return .null
        }
        return .text(trimmed)
    }
}

extension Database {
    // Called after inserting the new progress and before removing the previous
    // one, inside the same guarded transaction. A → B → C becomes A → C, B → C.
    nonisolated static func sourceSwitchStatements(from previous: String, to target: String) -> [SQLiteStatement] {
        [SQLiteStatement("UPDATE reading_source_switches SET target_id = ? WHERE target_id = ?;",
                         bindings: [.text(target), .text(previous)]),
         SQLiteStatement("INSERT OR REPLACE INTO reading_source_switches(previous_id, target_id) VALUES (?, ?);",
                         bindings: [.text(previous), .text(target)])]
    }

    func recordTransientSourceSwitch(from previous: String, to target: String) throws {
        guard try query("SELECT 1 FROM reading_progress WHERE id = ? AND in_bookshelf != 0 UNION ALL SELECT 1 FROM book_extra WHERE book_id = ?;",
                        bindings: [.text(previous), .text(previous)]).isEmpty else { return }
        for statement in Self.sourceSwitchStatements(from: previous, to: target) {
            try execute(statement.sql, bindings: statement.bindings)
        }
    }

    func searchSourceSwitches() throws -> [String: SearchBookItem] {
        let rows = try query("""
            SELECT m.previous_id, m.target_id, p.source_id, p.book_title, p.author, p.cover_url,
                   s.source_name, s.weight
            FROM reading_source_switches m
            JOIN reading_progress p ON p.id = m.target_id
            JOIN sources s ON s.alias = p.source_id AND s.enable != 0
            """)
        var destinations = [String: SearchBookItem]()
        for row in rows {
            let alias = row.string("source_id"), id = row.string("target_id")
            guard !alias.isEmpty, id.hasPrefix(alias + "::") else { continue }
            let url = String(id.dropFirst(alias.count + 2))
            guard !url.isEmpty else { continue }
            destinations[row.string("previous_id")] = SearchBookItem(sourceID: alias, sourceName: row.string("source_name"),
                sourceType: nil, weight: Int(row.integer("weight")), bookName: row.string("book_title"),
                author: row.optionalString("author"), detailUrl: url, url: url, cover: row.optionalString("cover_url"),
                desc: nil, category: nil, status: nil, lastChapterTitle: nil, wordCount: nil)
        }
        return destinations
    }
}
