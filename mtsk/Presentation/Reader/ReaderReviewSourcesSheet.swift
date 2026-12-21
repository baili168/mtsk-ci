import SwiftUI

struct ReaderReviewSourcesSheet: View {
    @ObservedObject var viewModel: ReaderStore
    let onCurrent: () -> Void
    @EnvironmentObject private var container: DependencyContainer
    @Environment(\.dismiss) private var dismiss
    @State private var declared: [AlternativeSource] = []
    @State private var other: [AlternativeSource] = []
    @State private var lookupFinished = false
    @State private var selected: AlternativeSource?
    @State private var page: ReviewPage?
    @State private var errorMessage: String?
    @State private var retry = 0

    private struct ReviewPage {
        let source: LegadoBookSource
        let book: [String: String]
        let chapter: ChapterItem
        let reviews: [LegadoChapterReviewItem]
        let inline: [ReaderInlineMedia.ParagraphComment]
    }

    var body: some View {
        CompatibleNavigationRoot {
            List {
                if let selected {
                    Section(selected.sourceName) {
                        if let page {
                            ForEach(Array(page.reviews.enumerated()), id: \.offset) { _, review in Text(review.content) }
                            ForEach(Array(page.inline.enumerated()), id: \.offset) { _, comment in
                                Button { runAction(page, comment: comment) } label: {
                                    Text("\(comment.excerpt) · \(comment.count)条")
                                }
                            }
                            if page.source.hasContentCustomButton {
                                Button("打开书源功能") { runAction(page, comment: nil) }
                            }
                            if page.reviews.isEmpty && page.inline.isEmpty { Text("这个书源没有返回本章段评") }
                        } else if errorMessage == nil { ProgressView("正在读取段评…") }
                        if let errorMessage { Text(errorMessage); Button("重试") { retry += 1 } }
                    }
                } else {
                    Section { Button("当前书源的段评", action: onCurrent) }
                    if !declared.isEmpty {
                        Section("提供段评的同书书源") { providerRows(declared) }
                    }
                    let checking = lookupFinished ? other : viewModel.availableSources.filter { candidate in
                        ReaderStore.reviewBookMatches(title: viewModel.bookTitle, author: viewModel.bookAuthor,
                                                      otherTitle: candidate.bookName, otherAuthor: candidate.author)
                    }
                    if !checking.isEmpty {
                        Section("可检查正文段评的同书书源") { providerRows(checking) }
                    }
                    if !lookupFinished { ProgressView("正在查找同书书源…") }
                    else if declared.isEmpty && other.isEmpty {
                        Text(viewModel.sourceSearchErrorMessage ?? "没有找到其他同书书源")
                    }
                }
            }
            // Grouped list style reserves tall section headers/footers in a
            // sheet, which showed up as large blank bands above and below the
            // title rows.
            .listStyle(.plain)
            .navigationTitle(selected?.sourceName ?? String(localized: "段评来源"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if selected != nil { Button("返回") { selected = nil; page = nil; errorMessage = nil } }
                    else { Button("关闭") { dismiss() } }
                }
            }
        }
        .task { await findProviders() }
        .task(id: "\(selected?.id ?? "")#\(retry)") {
            guard let selected else { return }
            page = nil
            errorMessage = nil
            do {
                let result = try await load(selected)
                try Task.checkCancellation()
                page = result
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
    }

    private func providerRows(_ candidates: [AlternativeSource]) -> some View {
        ForEach(candidates) { source in Button(source.sourceName) { selected = source } }
    }

    private func findProviders() async {
        await viewModel.loadAlternativeSources()
        var advertised: [AlternativeSource] = []
        var others: [AlternativeSource] = []
        for candidate in viewModel.availableSources {
            guard !Task.isCancelled else { return }
            guard ReaderStore.reviewBookMatches(title: viewModel.bookTitle, author: viewModel.bookAuthor,
                                                otherTitle: candidate.bookName, otherAuthor: candidate.author),
                  let stored = try? await container.sourceRepository.resolveBookSource(alias: candidate.sourceID) else { continue }
            let source = LegadoExecutionSourceFactory.make(from: stored.normalized)
            if hasReviewRule(source, stored: stored) { advertised.append(candidate) }
            else { others.append(candidate) }
        }
        guard !Task.isCancelled else { return }
        declared = advertised
        other = others
        lookupFinished = true
    }

    private func hasReviewRule(_ source: LegadoBookSource, stored: StoredSource) -> Bool {
        [source.ruleReview?.reviewUrl, stored.normalized.chapterContent.moreKeys["reviewUrl"]]
            .contains { $0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
    }

    private func load(_ candidate: AlternativeSource) async throws -> ReviewPage {
        let original = viewModel.currentChapter
        let target = try await viewModel.prepareReviewChapter(from: candidate)
        guard let chapter = ReaderStore.matchingReviewChapter(original, in: target.targetChapters),
              chapter.sourceID == target.targetSourceID,
              let stored = try await container.sourceRepository.resolveBookSource(alias: target.targetSourceID) else {
            throw ReaderError.parserFailure("这个书源未找到可以唯一匹配的同名章节")
        }
        let source = LegadoExecutionSourceFactory.make(from: stored.normalized)
        var context = target.catalogBookContext ?? [:]
        context["bookUrl"] = target.targetDetailURL
        context["tocUrl"] = target.targetChapterListURL
        context["name"] = target.targetDetail.displayTitle
        context["bookName"] = target.targetDetail.displayTitle
        let requests = BookExportPreparation.requests(chapters: target.targetChapters, bookContextForChapter: { _ in context })
        guard let request = requests.first(where: { $0.chapter.id == chapter.id }) else { throw ReaderError.invalidRequestInfo }
        let fetcher = container.fetchChapterContentUseCase
        var reviews: [LegadoChapterReviewItem] = []
        var inline: [ReaderInlineMedia.ParagraphComment] = []
        if hasReviewRule(source, stored: stored) {
            reviews = try await fetcher.executeReviews(sourceID: target.targetSourceID, chapterURL: chapter.url,
                                                        title: chapter.title, nextChapterURL: request.nextChapterURL).0
        }
        if reviews.isEmpty {
            let content = try await fetcher.execute(sourceID: target.targetSourceID, chapterURL: chapter.url,
                nextChapterURL: request.nextChapterURL, chapterTitle: chapter.title, bookContext: request.bookContext,
                chapterVariables: chapter.ruleVariables, prepareDisplayRichText: false).0
            inline = ReaderStore.inlineParagraphComments(in: content)
        }
        return ReviewPage(source: source, book: request.bookContext, chapter: chapter, reviews: reviews, inline: inline)
    }

    private func runAction(_ page: ReviewPage, comment: ReaderInlineMedia.ParagraphComment?) {
        let service = container.legadoAccessActionService
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    if let comment {
                        try service.performReaderInlineAction(source: page.source, script: comment.action,
                            bookURL: page.book["bookUrl"] ?? "", bookTitle: page.book["bookName"] ?? "",
                            chapterURL: page.chapter.url, chapterTitle: page.chapter.title)
                    } else {
                        let handled = try service.performContentEvent(.clickCustomButton, source: page.source,
                            book: page.book, chapter: ["url": page.chapter.url, "title": page.chapter.title, "index": String(page.chapter.index)])
                        if !handled { throw ReaderError.parserFailure("暂时无法打开书源功能") }
                    }
                }.value
            } catch { errorMessage = error.localizedDescription }
        }
    }
}
