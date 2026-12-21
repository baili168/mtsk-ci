//
//  XBSSourceActionRunner.swift
//  mtsk
//
//  香色书源的分流装饰器（先例：`JSSourceActionRunner`、`AdmissionControlledSourceActionRunner`），不改冻结文件。
//
//  同时满足下面几条才交给新内核，否则原样交给底层运行器：
//    1. 该动作在 `XBSKernelRollout` 里已开启；
//    2. 书源是原生香色格式（`ruleEngine == "xiangse-adapter"`）；
//    3. 注册表能取到有效的原始字典。
//  装在准入闸门以内：新内核同样在调用线程上跑规则和脚本，要受同一道并发上限约束。
//

import Foundation

struct XBSSourceActionRunner: SourceActionRunning, LegadoChapterRuleVariableCarrying, BatchContentSourceActionRunning {
    let base: SourceActionRunning
    let rollout: XBSKernelRollout
    let registry: any XBSSourceProviding
    /// 还没有实现时为 nil，此时一律透传。
    let kernel: (any XBSKernelExecuting)?
    /// 每个走新内核的动作记一行（动作、书源、条数或长度、地址、耗时、错误），真机日志靠它排查。
    var logger: AppLogger?

    /// 包住一次新内核调用：成功记结果摘要，失败记错误后原样抛出。
    private func logged<T>(
        _ action: XBSKernelAction,
        _ source: NormalizedBookSource,
        level: (T, SourceRunReport) -> LogLevel = { _, _ in .info },
        summary: (T, SourceRunReport) -> String,
        _ work: () async throws -> (T, SourceRunReport)
    ) async throws -> (T, SourceRunReport) {
        let started = Date()
        func elapsed() -> Int { Int(Date().timeIntervalSince(started) * 1000) }
        do {
            let (value, report) = try await work()
            logger?.logRuntime(
                "[xbs.\(action.rawValue)] source=\(source.alias) ok \(summary(value, report)) url=\(report.finalResponseURL ?? report.requestURL ?? "-") \(elapsed())ms",
                category: "engine", level: level(value, report)
            )
            return (value, report)
        } catch is CancellationError {
            logger?.logRuntime("[xbs.\(action.rawValue)] source=\(source.alias) cancelled \(elapsed())ms", category: "engine", level: .debug)
            throw CancellationError()
        } catch {
            logger?.logRuntime(
                "[xbs.\(action.rawValue)] source=\(source.alias) failed \(elapsed())ms error=\(error.sourceRuleDiagnosticMessage)",
                category: "engine", level: .warning
            )
            // Keep one structured line in the pinned diagnostic category so a
            // user export never loses the failing action, even after engine
            // debug logs roll out of the tail window.
            if let js = error as? XBSJavaScriptError {
                logger?.logRuntime(
                    "[xbs.diagnostic] action=\(action.rawValue) source=\(source.alias) "
                        + "stage=\(js.stage ?? "js") jsName=\(js.jsName ?? "-") message=\(js.message) "
                        + "line=\(js.line.map { String($0) } ?? "-") column=\(js.column.map { String($0) } ?? "-") "
                        + "host=\(js.requestHost ?? "-") status=\(js.httpStatus.map { String($0) } ?? "-") "
                        + "fallback=\(js.fallbackApplied.map { $0 ? "true" : "false" } ?? "unknown") "
                        + "elapsed=\(elapsed())ms",
                    category: "diagnostic", level: .warning
                )
            } else {
                let stage: String
                if case XBSKernelError.mediaResolverFailed = error {
                    stage = "mediaResolver"
                } else {
                    stage = "runtime"
                }
                logger?.logRuntime(
                    "[xbs.diagnostic] action=\(action.rawValue) source=\(source.alias) stage=\(stage) "
                        + "message=\(error.sourceRuleDiagnosticMessage) elapsed=\(elapsed())ms",
                    category: "diagnostic", level: .warning
                )
            }
            throw error
        }
    }

    private func route(_ action: XBSKernelAction, _ source: NormalizedBookSource) async -> (any XBSKernelExecuting, XBSSource)? {
        guard let kernel, rollout.routes(action),
              SourceRuntimeEngine.isNativeXiangse(source.ruleEngine),
              let xbs = await registry.xbsSource(alias: source.alias) else { return nil }
        return (kernel, xbs)
    }

    func runSearch(
        source: NormalizedBookSource,
        keyword: String,
        page: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        if let (kernel, xbs) = await route(.searchBook, source) {
            return try await logged(.searchBook, source, summary: { items, report in
                if items.isEmpty, let detail = report.message, detail.contains("fieldError=") {
                    return "items=\(items.count) \(detail)"
                }
                return "items=\(items.count)"
            }) {
                try await kernel.search(source: xbs, normalized: source, keyword: keyword, page: page)
            }
        }
        return try await base.runSearch(source: source, keyword: keyword, page: page)
    }

    /// 香色的分类按名字取（`bookWorld` 的二级键）；`filterValue` 是 `requestFilters` 里选中的值，
    /// 各组的选择（`filterKey` 加 `extraFilters`）合成 `params.filters`。`actionOverride` 是 Legado 的概念，香色不用。
    func runBookWorld(
        source: NormalizedBookSource,
        category: String,
        filterKey: String?,
        filterValue: String?,
        extraFilters: [String: String],
        actionOverride: NormalizedSourceAction?,
        pageIndex: Int
    ) async throws -> ([SearchBookItem], SourceRunReport) {
        if let (kernel, xbs) = await route(.bookWorld, source) {
            var filters = extraFilters
            if let filterKey, let filterValue { filters[filterKey] = filterValue }
            return try await logged(
                .bookWorld,
                source,
                level: { items, report in
                    if items.isEmpty,
                       let kind = report.bookWorldParseDiagnostics?.parseFailureKind,
                       kind != .emptyConfirmed {
                        return .warning
                    }
                    return .info
                },
                summary: { items, report in
                    let diag = report.bookWorldParseDiagnostics
                    let needsDetail = items.isEmpty
                        || (diag?.droppedNodeCount ?? 0) > 0
                        || (report.message?.contains("fieldError=") ?? false)
                    guard needsDetail, let detail = report.message, !detail.isEmpty else {
                        return "category=\(category) items=\(items.count)"
                    }
                    return "category=\(category) items=\(items.count) \(detail)"
                }
            ) {
                try await kernel.bookWorld(
                    source: xbs, normalized: source, category: category, filterValue: filterValue, filters: filters, page: pageIndex
                )
            }
        }
        return try await base.runBookWorld(
            source: source,
            category: category,
            filterKey: filterKey,
            filterValue: filterValue,
            extraFilters: extraFilters,
            actionOverride: actionOverride,
            pageIndex: pageIndex
        )
    }

    func runBookDetail(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String]
    ) async throws -> (BookDetailModel, SourceRunReport) {
        if let (kernel, xbs) = await route(.bookDetail, source) {
            return try await logged(.bookDetail, source, summary: { detail, _ in "title=\(detail.title)" }) {
                try await kernel.bookDetail(source: xbs, normalized: source, inputURL: inputURL, book: book)
            }
        }
        return try await base.runBookDetail(source: source, inputURL: inputURL, book: book)
    }

    /// `runPreUpdateJs` 是 Legado 的目录前置脚本，香色没有。
    func runChapterList(
        source: NormalizedBookSource,
        inputURL: String,
        book: [String: String],
        runPreUpdateJs: Bool
    ) async throws -> ([ChapterItem], SourceRunReport) {
        if let (kernel, xbs) = await route(.chapterList, source) {
            return try await logged(.chapterList, source, summary: { chapters, _ in "chapters=\(chapters.count)" }) {
                try await kernel.chapterList(source: xbs, normalized: source, inputURL: inputURL, book: book)
            }
        }
        return try await base.runChapterList(
            source: source,
            inputURL: inputURL,
            book: book,
            runPreUpdateJs: runPreUpdateJs
        )
    }

    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        if let (kernel, xbs) = await route(.chapterContent, source) {
            return try await logged(.chapterContent, source, summary: { content, _ in "length=\(content.rawContent.count)" }) {
                try await kernel.chapterContent(
                    source: xbs, normalized: source, inputURL: inputURL,
                    chapterTitle: chapterTitle, maxPageCount: maxPageCount, book: book, chapterVariables: [:]
                )
            }
        }
        return try await base.runChapterContent(
            source: source,
            inputURL: inputURL,
            maxPageCount: maxPageCount,
            nextChapterURL: nextChapterURL,
            chapterTitle: chapterTitle,
            book: book
        )
    }

    /// 章节变量：Legado 目录规则的变量，或香色章节的额外字段（`XBSKernelService.chapterInfoKey`）。两条路都必须原样带到。
    func runChapterContent(
        source: NormalizedBookSource,
        inputURL: String,
        maxPageCount: Int,
        nextChapterURL: String?,
        chapterTitle: String?,
        book: [String: String],
        chapterVariables: [String: String]
    ) async throws -> (ChapterContentModel, SourceRunReport) {
        if let (kernel, xbs) = await route(.chapterContent, source) {
            return try await logged(.chapterContent, source, summary: { content, _ in "length=\(content.rawContent.count)" }) {
                try await kernel.chapterContent(
                    source: xbs, normalized: source, inputURL: inputURL,
                    chapterTitle: chapterTitle, maxPageCount: maxPageCount, book: book, chapterVariables: chapterVariables
                )
            }
        }
        return try await base.runChapterContent(
            source: source,
            inputURL: inputURL,
            maxPageCount: maxPageCount,
            nextChapterURL: nextChapterURL,
            chapterTitle: chapterTitle,
            book: book,
            chapterVariables: chapterVariables
        )
    }

    /// 段评是 Legado 的能力，香色没有对应动作。
    func runChapterReviews(
        source: NormalizedBookSource,
        chapterURL: String,
        title: String?,
        nextChapterURL: String?
    ) async throws -> ([LegadoChapterReviewItem], SourceRunReport) {
        try await base.runChapterReviews(
            source: source,
            chapterURL: chapterURL,
            title: title,
            nextChapterURL: nextChapterURL
        )
    }

    /// 香色没有批量正文；照既有装饰器的写法：底层支持就转交，不支持返回「不支持」报告，让调用方退回单章。
    func runBatchContent(
        source: NormalizedBookSource,
        book: [String: String],
        chapters: [ChapterItem],
        batchContext: BatchContentContext?
    ) async throws -> ([ChapterItem], SourceRunReport) {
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
