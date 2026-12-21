#if SELF_SIGNED_FULL_ACCESS
// The dependency container keeps its common initializer, with no widget implementation to inject.
enum ReadingWidgetPublisher {}
#else
import Foundation
import UIKit
import WidgetKit

struct ReadingWidgetCandidate {
    let book: ReadingWidgetLink
    let title: String
    let chapter: String
    let fraction: Double?
    let sourceID: String
    let coverURL: String?
    let localPath: String?

    var snapshot: ReadingWidgetSnapshot {
        let percent = fraction.flatMap { $0.isFinite ? Int((min(max($0, 0), 1) * 100).rounded()) : nil }
        // A custom cover can be replaced at the same path.
        let modified = localPath.flatMap { try? URL(fileURLWithPath: $0).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        let key = ReadingWidgetLink.digest([book.token, coverURL ?? "", localPath ?? "", modified?.description ?? ""].joined(separator: "|"))
        return ReadingWidgetSnapshot(book: book, title: title, chapter: chapter, percent: percent, coverKey: key, thumbnail: nil)
    }
}

private actor ReadingWidgetFile {
    let url: URL
    init(_ url: URL) { self.url = url }

    func publish(_ value: ReadingWidgetSnapshot?) throws -> Bool {
        var next = value
        let old = try? ReadingWidgetSnapshot.read(from: url)
        if next?.coverKey == old?.coverKey { next?.thumbnail = old?.thumbnail }
        if try ReadingWidgetSnapshot.write(next, to: url) { WidgetCenter.shared.reloadAllTimelines() }
        return next != nil && next?.thumbnail == nil
    }

    func attach(_ image: UIImage, coverKey: String) throws {
        guard var current = try ReadingWidgetSnapshot.read(from: url), current.coverKey == coverKey,
              let data = image.jpegData(compressionQuality: 0.75) else { return }
        current.thumbnail = data
        if try ReadingWidgetSnapshot.write(current, to: url) { WidgetCenter.shared.reloadAllTimelines() }
    }
}

@MainActor
final class ReadingWidgetPublisher {
    private weak var container: DependencyContainer?
    private var file: ReadingWidgetFile?
    private var refreshing = false
    private var requested = false
    private var coverTask: Task<Void, Never>?
    private var currentCover = ""
    private var attemptedAt = Date.distantPast

    func configure(_ container: DependencyContainer, fileURL: URL?) {
        self.container = container
        file = fileURL.map(ReadingWidgetFile.init)
        refresh()
    }

    func refresh() {
        guard let container, let file else { return }
        requested = true
        guard !refreshing else { return }
        refreshing = true
        Task {
            defer { refreshing = false }
            repeat {
                requested = false
                do {
                    let candidate = try await Self.latest(in: container)
                    if requested { continue }
                    let snapshot = candidate?.snapshot
                    let needsCover = try await file.publish(snapshot)
                    if currentCover != snapshot?.coverKey {
                        coverTask?.cancel()
                        currentCover = snapshot?.coverKey ?? ""
                        attemptedAt = .distantPast
                    }
                    guard needsCover, let candidate, let snapshot, candidate.localPath != nil || candidate.coverURL != nil,
                          Date().timeIntervalSince(attemptedAt) > 60 else { continue }
                    attemptedAt = Date()
                    coverTask = Task {
                        guard let image = await Self.thumbnail(for: candidate, container: container), !Task.isCancelled else { return }
                        try? await file.attach(image, coverKey: snapshot.coverKey)
                    }
                } catch { container.logger.log("无法更新继续阅读小组件", category: "widget") }
            } while requested
        }
    }

    private static func thumbnail(for candidate: ReadingWidgetCandidate, container: DependencyContainer) async -> UIImage? {
        // User-selected and imported covers may deliberately be a single flat color.
        if let path = candidate.localPath,
           let image = await DisplayImageDecoder.shared.image(contentsOfFile: path, identity: candidate.book.token,
                  size: CGSize(width: 192, height: 256), scale: 1, sizing: .fit) {
            return image
        }
        guard !Task.isCancelled else { return nil }
        return await container.playbackArtworkLoader(candidate.sourceID, candidate.coverURL, nil)
    }

    static func latest(in container: DependencyContainer) async throws -> ReadingWidgetCandidate? {
        let online = try await container.progressRepository.latestResumable()
        let library = container.localBookLibrary
        let local = try await library.lastReadBook()
        if let local, let date = local.lastReadAt, date >= (online?.updatedAt ?? .distantPast) {
            let path = local.effectiveCoverPath.flatMap {
                try? LocalBookFiles.resource($0, in: library.rootURL.appendingPathComponent(local.id)).path
            }
            let chapter: String
            if local.format == .pdf { chapter = String(localized: "第 \(min(max(0, local.chapterIndex), Int.max - 1) + 1) 页") }
            else if local.chapters.indices.contains(local.chapterIndex) { chapter = local.chapters[local.chapterIndex].title }
            else { chapter = String(localized: "正文") }
            return ReadingWidgetCandidate(book: .init(library: .local, bookID: local.id), title: local.title,
                chapter: chapter, fraction: local.format == .pdf ? nil : local.storedWholeBookProgress,
                sourceID: "", coverURL: nil, localPath: path)
        }
        guard let online else { return nil }
        let extra = try await container.bookExtraRepository.fetch(bookID: online.bookID)
        let custom = extra?.customCover.flatMap(BookCustomCoverFiles.url(for:))?.path
        let title = extra?.customTitle.flatMap { $0.isEmpty ? nil : $0 } ?? online.bookTitle
        return ReadingWidgetCandidate(book: .init(library: .online, bookID: online.bookID), title: title,
            chapter: online.chapterTitle.isEmpty ? String(localized: "正文") : online.chapterTitle,
            fraction: online.locator?.progressPercent, sourceID: ReadingDataHealth.sourceID(from: online.bookID),
            coverURL: online.coverURL.isEmpty ? nil : online.coverURL,
            localPath: custom ?? (online.coverLocalPath.isEmpty ? nil : online.coverLocalPath))
    }
}
#endif
