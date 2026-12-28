import Foundation

struct RemoveBookFromBookshelfUseCase: Sendable {
    typealias PrepareSourceRemoval = @Sendable (String, String?) async -> (@MainActor @Sendable () -> Void)?
    private let repository: any BookshelfRemovalRepositoryProtocol
    /// 仅在确认永久删除后清理孤立的封面文件。
    private let bookExtraRepository: (any BookExtraRepositoryProtocol)?
    /// 漫画书：移出时连同漫画进度一起删，事先从进度里取书源 ID 定位图片缓存分片。
    private let comicProgressRepository: (any ComicReadingProgressRepositoryProtocol)?
    private let comicImageCache: ComicImageCache?
    private let prepareSourceRemoval: PrepareSourceRemoval?

    init(
        repository: any BookshelfRemovalRepositoryProtocol,
        bookExtraRepository: (any BookExtraRepositoryProtocol)? = nil,
        comicProgressRepository: (any ComicReadingProgressRepositoryProtocol)? = nil,
        comicImageCache: ComicImageCache? = nil,
        prepareSourceRemoval: PrepareSourceRemoval? = nil
    ) {
        self.repository = repository
        self.bookExtraRepository = bookExtraRepository
        self.comicProgressRepository = comicProgressRepository
        self.comicImageCache = comicImageCache
        self.prepareSourceRemoval = prepareSourceRemoval
    }

    /// The detail button must never invoke the destructive shelf deletion path.
    func detach(bookID: String, catalogURL: String?, progress: any ProgressRepositoryProtocol) async throws -> ReadingProgressEntry? {
        let sourceRemoval = await prepareSourceRemoval?(bookID, catalogURL)
        try Task.checkCancellation()
        let saved = try await progress.detachFromShelf(bookID: bookID)
        if saved != nil, let sourceRemoval { await sourceRemoval() }
        return saved
    }

    func deleteConfirmedBook(bookID: String) async throws {
        let trimmedBookID = bookID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBookID.isEmpty else {
            throw ReaderError.storageFailure("书籍标识为空，无法移出书架")
        }
        // 移出会连同 book_extra 一起删掉；先记下自定义封面文件名，否则之后无从知道该删哪张图。
        let customCover = (try? await bookExtraRepository?.fetch(bookID: trimmedBookID))?.customCover
        let comicSourceID = (try? await comicProgressRepository?.fetch(bookID: trimmedBookID))?.sourceID
        let sourceRemoval = await prepareSourceRemoval?(trimmedBookID, nil)
        try await repository.remove(bookID: trimmedBookID)
        if let sourceRemoval { await sourceRemoval() }
        await removeOrphanedCover(customCover)
        if let comicSourceID, let comicImageCache {
            await comicImageCache.removeBook(sourceID: comicSourceID, bookID: trimmedBookID)
        }
    }

    /// 换源迁移后的另一条记录可能共用同一张封面：只有没有任何记录再引用时才删文件。
    private func removeOrphanedCover(_ name: String?) async {
        guard let name, let url = BookCustomCoverFiles.url(for: name),
              let remaining = try? await bookExtraRepository?.fetchAll(),
              !remaining.contains(where: { $0.customCover == name }) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
