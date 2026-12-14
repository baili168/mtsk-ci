#if targetEnvironment(simulator)
import SwiftUI
import UIKit
import XCTest
@testable import mtsk

/// Exercises the real SwiftUI push/pop path without the separate UI runner.
/// Coordinate hit testing remains covered by SearchDetailFlowSmokeTests.
@MainActor
final class HostedSearchTests: XCTestCase {
    func testStreamFinishResubmitAndNavigateAcrossPages() async throws {
        guard ProcessInfo.processInfo.arguments.contains("-ui-test-search-multi-source-finish") else {
            throw XCTSkip("Requires the isolated multi-source launch configuration")
        }
        let container = DependencyContainer(databaseFilename: "hosted-\(UUID()).sqlite")
        let imported = try await container.importSourcesUseCase.execute(rawJSON: C15ReadingFlowFixture.sourceJSON)
        XCTAssertEqual(imported.importedCount, 5)
        let key = "hosted-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        let model = SearchViewModel(searchBooksUseCase: container.searchBooksUseCase,
            fetchSearchHistoryUseCase: FetchSearchHistoryUseCase(defaults: defaults),
            saveSearchHistoryUseCase: SaveSearchHistoryUseCase(defaults: defaults),
            userDefaults: defaults, logger: container.logger)
        model.scope = .all
        model.resultFilterMode = .noFilter
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let original = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let probe = HostedSearchProbe()
        let detail = DetailState()
        let host = UIHostingController(rootView: SearchHost(model: model, container: container, probe: probe, detail: detail)
            .environmentObject(container).environmentObject(container.sourceAuthCoordinator))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
            original?.makeKey()
            probe.rows.removeAll()
            probe.resubmit = nil
            detail.close = nil
            model.cancelSearch()
        }
        try await until("streamed row") { model.isSearching && probe.rows["夜无疆"] != nil }
        try await until("all five sources finished") { probe.submissions == 1 && !model.isSearching }
        XCTAssertEqual(model.successfulSourceCount, 5)
        let names = Set(model.results.map(\.bookName))
        XCTAssertEqual(names, ["夜无疆", "他书也能打开", "另一本搜索结果"])
        let session = model.sessionState.runID
        XCTAssertFalse(session.isEmpty)
        XCTAssertNotNil(probe.rows["夜无疆"])
        let submit = try XCTUnwrap(probe.resubmit)
        submit()
        try await until("duplicate submission completed") { probe.submissions == 2 }
        XCTAssertEqual(model.sessionState.runID, session)
        for title in ["他书也能打开", "夜无疆", "C15 第二页结果"] {
            if title == "C15 第二页结果" {
                XCTAssertTrue(model.canLoadNextPage)
                await model.loadNextPage()
                XCTAssertEqual(model.sessionState.page, 2)
            }
            try await until("row visible \(title)") { probe.visible && probe.rows[title] != nil }
            let select = try XCTUnwrap(probe.rows[title])
            print("Hosted selection \(title)")
            select()
            try await until("detail visible \(title)") { !probe.visible && detail.model?.item.bookName == title }
            try await until("detail loaded \(title)") { detail.model?.report?.success == true && detail.model?.detail?.title == title }
            let close = try XCTUnwrap(detail.close)
            close()
            try await until("back to results \(title)") { probe.visible && detail.model == nil && probe.rows[title] != nil }
            XCTAssertEqual(model.sessionState.query, "夜无疆")
            XCTAssertEqual(model.sessionState.scope, .all)
            XCTAssertEqual(model.sessionState.runID, session)
            XCTAssertTrue(names.isSubset(of: Set(model.results.map(\.bookName))))
        }
    }

    private func until(_ step: String, _ ready: () -> Bool) async throws {
        let start = ProcessInfo.processInfo.systemUptime
        while !ready() {
            if ProcessInfo.processInfo.systemUptime - start > 25 {
                XCTFail("Timed out during \(step)")
                throw CancellationError()
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        print("Hosted completed \(step)")
    }
}

@MainActor private final class DetailState {
    var model: BookDetailViewModel?
    var close: (() -> Void)?
}

private struct SearchHost: View {
    let model: SearchViewModel
    let container: DependencyContainer
    let probe: HostedSearchProbe
    let detail: DetailState
    @State private var route: String?
    var body: some View {
        CompatibleNavigationRoot {
            Color.clear.onAppear { route = "夜无疆" }
                .compatibleNavigationDestination(item: $route) { query in
                    searchPage(query)
                }
        }
    }
    private func searchPage(_ query: String) -> some View {
        var page = SearchView(viewModel: model, initialQuery: query) { item in
            HostedDetail(container: container, item: item, state: detail)
        }
        page.hostedProbe = probe
        return page
    }
}

private struct HostedDetail: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: BookDetailViewModel
    let state: DetailState
    init(container: DependencyContainer, item: SearchBookItem, state: DetailState) {
        self.state = state
        _model = StateObject(wrappedValue: BookDetailViewModel(item: item,
            searchBooksUseCase: container.searchBooksUseCase,
            fetchBookDetailUseCase: container.fetchBookDetailUseCase,
            fetchChapterListUseCase: container.fetchChapterListUseCase,
            fetchChapterContentUseCase: container.fetchChapterContentUseCase,
            saveReadingProgressUseCase: container.saveReadingProgressUseCase,
            progressRepository: container.progressRepository, bookExtraRepository: container.bookExtraRepository,
            removeBookFromBookshelfUseCase: container.removeBookFromBookshelfUseCase,
            sourceRepository: container.sourceRepository, switchBookSourceUseCase: container.switchBookSourceUseCase,
            commitPreparedSourceSwitchUseCase: container.commitPreparedSourceSwitchUseCase,
            appLogger: container.logger, comicProgressRepository: container.comicReadingProgressRepository))
    }
    var body: some View {
        BookDetailView(viewModel: model)
            .onAppear { state.model = model; state.close = { dismiss() } }
            .onDisappear { state.model = nil; state.close = nil }
    }
}
#endif
