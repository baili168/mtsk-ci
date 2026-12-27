//
//  SourceLoginRejectionStore.swift
//  mtsk
//
//  书源“登录失效”标记：按真实请求结果判断，而不是凭保存过表单。
//  - 记录：用户触发的搜索 / 发现 / 详情 / 目录 / 正文请求被服务器拒绝——
//    HTTP 401 或响应中明确的 401。限流、服务错误和普通业务错误不算登录失效。
//    书源检测不计入。
//  - 清除：登录页登录成功（脚本没抛错、页面关闭）或清除登录状态。
//  - 按书源 alias 隔离，只在进程内保留：重启后回到「已登录」，等下一次真实请求再判定。
//  状态标签只在书源没有专用校验器时参考它；专用校验器的结论优先。
//

import Combine
import Foundation

@MainActor
final class SourceLoginRejectionStore: ObservableObject {
    let displayMemory = SourceLoginStatusMemory()
    @Published private(set) var rejectedAliases: Set<String> = []

    func isRejected(alias: String) -> Bool {
        rejectedAliases.contains(alias)
    }

    func markRejected(alias: String) {
        guard !alias.isEmpty, !rejectedAliases.contains(alias) else { return }
        displayMemory.clear(alias: alias)
        rejectedAliases.insert(alias)
    }

    func clear(alias: String) {
        displayMemory.clear(alias: alias)
        guard rejectedAliases.contains(alias) else { return }
        rejectedAliases.remove(alias)
    }
}

/// 一次真实请求是否表示“登录已失效”。只认 401 与发现接口明确拒绝；
/// 403（账号权限不足 / 站点拒绝访问）与网络错误不算。
enum SourceLoginRejection {
    static func isRejection(_ error: Error) -> Bool {
        switch error as? ReaderError {
        case .sourceAccessDenied(let failure):
            return failure.kind == .authentication
        case .networkFailure(let message):
            // ResponseLoader / WebViewRunner：“书源请求失败（HTTP 401）”
            return message.contains("HTTP 401")
        default:
            return false
        }
    }

    static func isRejection(_ report: SourceRunReport) -> Bool {
        report.responseStatusCode == 401 || report.bookWorldParseDiagnostics?.authenticationRejected == true
    }
}

/// 给用户触发的书源请求记“登录失效”信号的运行器包装。规则引擎本身是冻结内核，
/// 这里只在外面观察结果，原样返回或抛出。
struct SourceLoginRejectionObservingRunner: SourceActionRunning, LegadoChapterRuleVariableCarrying, BatchContentSourceActionRunning {
    let base: SourceActionRunning
    let rejections: SourceLoginRejectionStore?
    var resolveAnchor: @Sendable (NormalizedBookSource) async -> SourceTrustAnchor? = { _ in nil }

    func runSearch(source: NormalizedBookSource, keyword: String, page: Int) async throws -> ([SearchBookItem], SourceRunReport) {
        try await observingReport(source) {
            try await base.runSearch(source: source, keyword: keyword, page: page)
        }
    }

    func runBookWorld(
        source: NormalizedBookSource,
        category: String,
        filterKey: String?,
        filterValue: String?,
        extraFilters: [String: String],
        actionOverride: NormalizedSourceAction?,
        pageIndex: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        try await observingReport(source) {
            try await base.runBookWorld(
                source: source,
                category: category,
                filterKey: filterKey,
                filterValue: filterValue,
                extraFilters: extraFilters,
                actionOverride: actionOverride,
                pageIndex: pageIndex
            )
        }
    }

    func runBookDetail(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String]
    ) async throws -> (BookDetailModel, SourceRunReport) {
        try await observingReport(source) {
            try await base.runBookDetail(source: source, inputURL: inputURL, book: book)
        }
    }

    func runChapterList(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String],
        runPreUpdateJs: Bool
    ) async throws -> ([ChapterItem], SourceRunReport) {
        try await observingReport(source) {
            try await base.runChapterList(source: source, inputURL: inputURL, book: book, runPreUpdateJs: runPreUpdateJs)
        }
    }

    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        try await observingReport(source) {
            try await base.runChapterContent(
                source: source,
                inputURL: inputURL,
                maxPageCount: maxPageCount,
                nextChapterURL: nextChapterURL,
                chapterTitle: chapterTitle,
                book: book
            )
        }
    }

    /// 目录携带的章节变量照样转给底层运行器（它负责判断是否支持）。
    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String],
        chapterVariables: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        try await observingReport(source) {
            try await base.runChapterContent(
                source: source,
                inputURL: inputURL,
                maxPageCount: maxPageCount,
                nextChapterURL: nextChapterURL,
                chapterTitle: chapterTitle,
                book: book,
                chapterVariables: chapterVariables
            )
        }
    }

    func runChapterReviews(
        source: NormalizedBookSource,
        chapterURL: String,
        title: String?,
        nextChapterURL: String?
    ) async throws -> ([LegadoChapterReviewItem], SourceRunReport) {
        try await observingReport(source) {
            try await base.runChapterReviews(source: source, chapterURL: chapterURL, title: title, nextChapterURL: nextChapterURL)
        }
    }

    func runBatchContent(
        source: NormalizedBookSource,
        book: [String: String],
        chapters: [ChapterItem],
        batchContext: BatchContentContext?
    ) async throws -> ([ChapterItem], SourceRunReport) {
        try await observing(source) {
            if let batchRunner = base as? BatchContentSourceActionRunning {
                return try await batchRunner.runBatchContent(
                    source: source,
                    book: book,
                    chapters: chapters,
                    batchContext: batchContext
                )
            }
            return (chapters, SourceRunReport(
                sourceID: source.alias,
                sourceName: source.sourceName,
                actionID: "batchContent",
                success: false,
                runtimeEngine: "legado",
                requestURL: nil,
                message: "底层运行器不支持批量正文",
                elapsedMs: 0
            ))
        }
    }

    private func observing<Output>(
        _ source: NormalizedBookSource,
        _ body: () async throws -> Output
    ) async throws -> Output {
        do {
            let anchor = await resolveAnchor(source)
            try Task.checkCancellation()
            return try await SourceTrustAnchor.$current.withValue(anchor, operation: body)
        } catch {
            if SourceLoginRejection.isRejection(error) {
                await rejections?.markRejected(alias: source.alias)
            }
            throw error
        }
    }

    /// Observes completed user requests as well as thrown request failures.
    /// Batch/update/internal work intentionally stays on `observing` only.
    private func observingReport<Output>(
        _ source: NormalizedBookSource,
        _ body: () async throws -> (Output, SourceRunReport)
    ) async throws -> (Output, SourceRunReport) {
        let result = try await observing(source, body)
        if SourceLoginRejection.isRejection(result.1) {
            await rejections?.markRejected(alias: source.alias)
        }
        return result
    }
}
