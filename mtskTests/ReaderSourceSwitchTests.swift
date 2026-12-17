import XCTest
@testable import mtsk

final class ReaderSourceSwitchTests: XCTestCase {
    private let bookID = "new::https://books.invalid/book"
    private func chapter(_ title: String, _ url: String, _ index: Int, volume: Bool = false) -> ChapterItem {
        ChapterItem(sourceID: "new", title: title, url: url, detailUrl: "https://books.invalid/toc", index: index, isVolume: volume)
    }

    private func map(_ title: String, _ candidates: [ChapterItem], index: Int = 1, url: String = "old") -> ChapterMappingResult? {
        let original = ChapterItem(sourceID: "old", title: title, url: url, detailUrl: "https://books.invalid/toc", index: index)
        return SwitchBookSourceUseCase.mapChapter(currentChapter: original, currentChapterIndex: index,
            currentOffset: 4, candidateChapters: candidates, bookID: bookID)
    }

    func testSharedTocAndChangedOrderDoNotOverrideChapterTitle() throws {
        let result = try XCTUnwrap(map("第二章 继续", [chapter("序言", "intro", 0), chapter("第一章 起点", "a", 1),
                                                   chapter("第二章 继续", "b", 2)]))
        XCTAssertEqual(result.index, 2)
        XCTAssertEqual(result.method, .titleMatch)
        XCTAssertEqual(result.suggestedOffset, 4)
    }

    func testSameNumberInAnotherVolumeDoesNotBeatExactTitle() throws {
        let candidates = [chapter("第一卷", "v", 0, volume: true), chapter("第12章 北上", "a", 1),
                          chapter("第二卷", "v2", 2, volume: true), chapter("第十二章 南归", "b", 3)]
        XCTAssertEqual(try XCTUnwrap(map("第12章 南归", candidates)).index, 3)
        XCTAssertTrue(try XCTUnwrap(map("第12章 失踪", candidates)).isFallbackToFirstChapter)
        XCTAssertTrue(try XCTUnwrap(map("第12章 南归", Array(candidates.prefix(2)))).isFallbackToFirstChapter)
    }

    func testRelativeIdsAndPageParametersCannotStealMatch() throws {
        for (old, other) in [("1", "1"), ("https://books.invalid/read?page=2", "https://books.invalid/read?page=1")] {
            let r = try XCTUnwrap(map("第八章", [chapter("第一章", other, 0), chapter("第三章", "c", 1),
                                                 chapter("第8章", "d", 2)], url: old))
            XCTAssertEqual(r.index, 2)
            XCTAssertFalse(r.isFallbackToFirstChapter)
        }
    }

    func testUnusableCatalogAndMissingChapterNeverRetainPageNumber() throws {
        let invalid = [chapter("卷一", "v", 0, volume: true), chapter("第一章", " ", 1), chapter("下一页", "next", 2)]
        XCTAssertNil(map("第一章", invalid))
        XCTAssertNil(map("第一章", []))
        let result = try XCTUnwrap(map("第一章", invalid + [chapter("第十一章", "ok", 3)]))
        XCTAssertTrue(result.isFallbackToFirstChapter)
        XCTAssertEqual(result.suggestedOffset, 0)
    }

    func testContentPrecheckRejectsAccessMessagesAndEmptyText() {
        func accepts(_ text: String, _ code: Int) -> Bool {
            var report = SourceRunReport(sourceID: "new", sourceName: "fixture", actionID: "chapterContent",
                success: true, runtimeEngine: "fixture", requestURL: nil, message: nil, elapsedMs: 0)
            report.responseStatusCode = code
            let content = ChapterContentModel(sourceID: "new", title: nil, rawContent: text,
                cleanContent: text, nextPageUrl: nil, finalURL: nil)
            return SwitchBookSourceUseCase.hasReadableBody(content, report: report)
        }
        XCTAssertFalse(accepts("登录后阅读", 401))
        XCTAssertFalse(accepts("不可用", 403))
        XCTAssertFalse(accepts(" \n", 200))
        XCTAssertTrue(accepts("可阅读的正文", 200))
    }

    private func candidate(_ source: String, author: String = "作者甲") -> PreparedSourceSwitch {
        let url = "https://switch.invalid/\(source)"
        let detail = BookDetailModel(sourceID: source, sourceName: "书源\(source)", title: "测试书",
                                     author: author, chapterListUrl: url + "/toc", url: url)
        let chapters = (0..<4).map { ChapterItem(sourceID: source, title: "第\($0 + 1)章",
                                                url: url + "/\($0)", index: $0) }
        return PreparedSourceSwitch(targetSourceID: source, targetBookID: source + "::" + url,
            targetDetail: detail, targetChapters: chapters, mappedChapter: chapters[0],
            mappingMethod: .titleMatch, isFallbackToFirstChapter: false, suggestedOffset: 0)
    }

    @MainActor
    func testSearchFollowsOnlyCommittedSwitchAcrossReopenAndReturnsToSavedChapter() async throws {
        let file = "switch-reopen-\(UUID()).sqlite"
        let folder = try XCTUnwrap(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first)
            .appendingPathComponent("mtsk", isDirectory: true)
        addTeardownBlock {
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: folder.appendingPathComponent(file + suffix)) }
        }
        let container = DependencyContainer(databaseFilename: file)
        let db = container.database
        for alias in ["A", "B", "C"] {
            try await db.execute("""
                INSERT INTO sources(id,alias,book_source_url,source_name,source_url,enable,weight,raw_json,
                                    normalized_json,created_at,updated_at) VALUES(?,?,?,?,?,1,1,'{}','{}',1,2)
                """, bindings: [.text(alias), .text(alias), .text("https://switch.invalid/\(alias)"),
                                .text("书源\(alias)"), .text("https://switch.invalid/\(alias)")])
        }
        let a = candidate("A"), b = candidate("B"), c = candidate("C")
        let item = a.searchItem(sourceType: "text")
        let detail = BookDetailViewModel(item: item, searchBooksUseCase: container.searchBooksUseCase,
            fetchBookDetailUseCase: container.fetchBookDetailUseCase, fetchChapterListUseCase: container.fetchChapterListUseCase,
            fetchChapterContentUseCase: container.fetchChapterContentUseCase, saveReadingProgressUseCase: container.saveReadingProgressUseCase,
            progressRepository: container.progressRepository, bookExtraRepository: container.bookExtraRepository,
            removeBookFromBookshelfUseCase: container.removeBookFromBookshelfUseCase, sourceRepository: container.sourceRepository,
            commitPreparedSourceSwitchUseCase: container.commitPreparedSourceSwitchUseCase)
        let commit = container.commitPreparedSourceSwitchUseCase
        let first = try await commit.execute(request: .init(previousBookID: a.targetBookID, prepared: b, mode: .transient))
        AppliedBookSourceSwitch.publish(previousBookID: a.targetBookID, prepared: b,
            catalog: ChapterCatalogSnapshot(chapters: b.targetChapters), progress: first.targetProgress, extra: nil)
        let catalog = try XCTUnwrap(detail.chapterListViewModel)
        XCTAssertEqual(detail.item.id, b.targetBookID)
        XCTAssertEqual(catalog.bookID, b.targetBookID)
        XCTAssertFalse(detail.isInBookshelf)
        let last = try XCTUnwrap(b.targetChapters.last)
        let now = Date().addingTimeInterval(2)
        let location = ReaderLocator(bookID: b.targetBookID, sourceID: b.targetSourceID, chapterID: last.id,
            chapterURL: last.url, chapterTitle: last.title, chapterIndex: last.index, paragraphIndex: 0,
            textOffset: 26, scrollOffset: 1, pageIndex: 1, totalPages: 2, progressPercent: 0.5, fontSize: 18,
            lineHeight: 22, screenSize: .zero, readingMode: .paged, updatedAt: now)
        try await container.progressRepository.save(ReadingProgressEntry(bookID: b.targetBookID,
            bookTitle: item.bookName, author: "作者甲", coverURL: "", coverLocalPath: "", chapterURL: last.url,
            chapterTitle: last.title, offset: 1, createdAt: first.targetProgress.createdAt, updatedAt: now,
            locator: location, isInBookshelf: false))
        await detail.refreshReadingProgress()
        await catalog.refreshProgress()
        XCTAssertEqual(detail.currentProgress?.chapterURL, last.url)
        XCTAssertEqual(catalog.progress?.chapterURL, last.url)
        let search = SearchViewModel(searchBooksUseCase: container.searchBooksUseCase,
            fetchSearchHistoryUseCase: container.fetchSearchHistoryUseCase,
            saveSearchHistoryUseCase: container.saveSearchHistoryUseCase, logger: container.logger)
        let reopened = Database(filename: file)
        await search.refreshSwitchedBooks(in: reopened)
        XCTAssertEqual(search.preferredResult(item).id, b.targetBookID)
        let differentAuthor = candidate("A", author: "作者乙").searchItem(sourceType: "text")
        XCTAssertEqual(search.preferredResult(differentAuthor).id, a.targetBookID)
        search.scope = .single(sourceID: "A", sourceName: "书源A")
        XCTAssertEqual(search.preferredResult(item).id, a.targetBookID)
        search.scope = .all
        let second = try await commit.execute(request: .init(previousBookID: b.targetBookID, prepared: c, mode: .transient))
        AppliedBookSourceSwitch.publish(previousBookID: b.targetBookID, prepared: c,
            catalog: ChapterCatalogSnapshot(chapters: c.targetChapters), progress: second.targetProgress, extra: nil)
        XCTAssertEqual(catalog.bookID, c.targetBookID, "The catalog still covered by a full-screen reader must follow the switch")
        await search.refreshSwitchedBooks(in: reopened)
        XCTAssertEqual(search.preferredResult(item).id, c.targetBookID)
        _ = try await commit.execute(request: .init(previousBookID: c.targetBookID, prepared: a, mode: .transient))
        let reversed = try await reopened.searchSourceSwitches()
        XCTAssertNil(reversed[a.targetBookID])
        XCTAssertEqual(reversed[b.targetBookID]?.id, a.targetBookID)
        XCTAssertEqual(reversed[c.targetBookID]?.id, a.targetBookID)
        try await container.progressRepository.save(first.targetProgress)
        let recreated = try await reopened.searchSourceSwitches()
        XCTAssertNil(recreated[b.targetBookID])
        try await container.progressRepository.remove(bookID: a.targetBookID)
        let removed = try await reopened.searchSourceSwitches()
        XCTAssertTrue(removed.isEmpty)
    }
}
