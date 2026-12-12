#if !SELF_SIGNED_FULL_ACCESS
import Foundation

@MainActor
struct CarPlayListeningLibrary {
    struct Book {
        let publication: LocalBook
        let progress: ReadAloudProgressEntry?

        var id: String { LocalBookReadAloudSource.bookID(for: publication) }
    }

    struct Shelf {
        let recent: [Book]
        let local: [Book]
    }

    let library: LocalBookLibrary
    let progress: SQLiteReadAloudProgressRepository
    let readAloud: ReadAloudSessionStore
    let premiumGate: PremiumGate

    func load() async throws -> Shelf {
        async let history = progress.fetchRecentLocalBooks(limit: 30)
        let books = try await playableBooks()
        let recent = try await history
        let booksByID = Dictionary(uniqueKeysWithValues: books.map { (LocalBookReadAloudSource.bookID(for: $0), $0) })
        let progressByID = Dictionary(uniqueKeysWithValues: recent.map { ($0.bookID, $0) })
        return Shelf(
            recent: recent.compactMap { entry in
                booksByID[entry.bookID].map { Book(publication: $0, progress: entry) }
            },
            local: books.map { Book(publication: $0, progress: progressByID[LocalBookReadAloudSource.bookID(for: $0)]) }
        )
    }

    func play(_ bookID: String, usingSystemVoice: Bool = false) async throws {
        guard let book = try await playableBooks().first(where: { LocalBookReadAloudSource.bookID(for: $0) == bookID }) else {
            throw LocalBookImportError.invalid(String(localized: "这本书已不在本地书架。"))
        }
        if usingSystemVoice {
            let position = readAloud.readAloudBookID == bookID ? readAloud.currentResumeProgress : nil
            let resume = if let position { position } else { try await progress.fetch(bookID: bookID) }
            try Task.checkCancellation()
            try start(book, resuming: resume, usingSystemVoice: true)
            return
        }
        let plan = try await ReadAloudStartResolver.plan(currentBookID: bookID, session: readAloud, repository: progress)
        try Task.checkCancellation()
        switch plan.decision {
        case .none:
            return
        case .resumePaused:
            readAloud.resume()
        case .resumeStored, .fromCurrentLocation:
            try start(book, resuming: plan.resume)
        }
    }

    private func playableBooks() async throws -> [LocalBook] {
        try await library.snapshotForBackup().filter {
            ($0.format == .txt || $0.format == .epub) && !$0.chapters.isEmpty && $0.pendingArchiveRestore != true
        }
    }

    private func start(_ book: LocalBook, resuming progress: ReadAloudProgressEntry?, usingSystemVoice: Bool = false) throws {
        let preferences = ReaderPreferencesStore()
        let transform = ReadAloudTextTransform(rawValue: preferences.fanjianMode) ?? .original
        let source = LocalBookReadAloudSource.make(book: book, pdfPageCount: 0, transform: transform)
        let resumed = progress.flatMap { source.resolveResumeDescriptor(for: $0) }
        let readingChapter = source.chapters.first(where: { $0.index == book.chapterIndex })
        guard let chapter = resumed ?? readingChapter ?? source.chapters.first else {
            throw LocalBookImportError.invalid(String(localized: "本书暂无可朗读的章节。"))
        }

        let configuration = SpeechRoleStore.shared.configuration(for: source.context.bookID)
        let allowsMultiple = SpeechAccessPolicy.allowsMultiRole(gate: premiumGate)
        let allowsCustomThirdParty = SpeechAccessPolicy.allowsCustomThirdPartyTTS(gate: premiumGate)
        let allowsOfficial = SpeechAccessPolicy.hasUnlimitedOfficialListening(gate: premiumGate)
            || !OfficialListeningQuotaStore.shared.isExhausted()
        let prepared = usingSystemVoice ? nil : SpeechListeningQuickStart.readyProfile(
            for: configuration,
            profiles: TTSProfileStore.shared.profiles,
            allowsMultiple: allowsMultiple,
            allowsCustomThirdParty: allowsCustomThirdParty,
            allowsOfficial: allowsOfficial,
            isConsentGranted: { CloudTTSConsentStore.shared.isGranted(for: $0) }
        )
        readAloud.startFromSource(
            context: source.context, source: source, startChapterIndex: chapter.index, initialTitle: chapter.title,
            startUTF16Offset: resumed == nil ? (readingChapter == nil ? 0 : book.textOffset) : progress?.textOffset,
            resumeAnchor: resumed == nil ? nil : progress?.anchorText,
            resumeAnchorPrefix: resumed == nil ? nil : progress?.anchorPrefix,
            resumeChapterLength: resumed == nil ? nil : progress?.chapterLength,
            voiceProfile: prepared ?? .defaultSystem,
            singleVoiceOnly: prepared == nil || !allowsMultiple
        )
    }
}
#endif
