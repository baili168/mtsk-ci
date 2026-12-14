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
        func activeScene() -> UIWindowScene? {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .filter { $0.activationState == .foregroundActive }
            return scenes.first { $0.windows.contains(where: { $0.isKeyWindow }) } ?? scenes.first
        }
        try await until("active app scene") { activeScene() != nil }
        let scene = try XCTUnwrap(activeScene())
        let original = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let probe = HostedSearchProbe()
        let detail = DetailState()
        let route = SearchRoute()
        let host = UIHostingController(rootView: SearchHost(model: model, container: container, probe: probe, detail: detail, route: route)
            .environmentObject(container).environmentObject(container.sourceAuthCoordinator))
        window.frame = scene.coordinateSpace.bounds
        window.rootViewController = host
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        print("Hosted window \(window.bounds) scene=\(scene.activationState.rawValue)")
        defer {
            print("Hosted end visible=\(probe.visible) submissions=\(probe.submissions) rows=\(probe.rows.keys.sorted()) results=\(model.results.map(\.bookName)) reports=\(model.reports.count) diagnostic=\(model.lastSessionDiagnostic ?? "none") error=\(model.errorMessage ?? "none")")
            window.isHidden = true
            window.rootViewController = nil
            original?.makeKey()
            probe.rows.removeAll()
            probe.resubmit = nil
            detail.close = nil
            model.cancelSearch()
        }
        try await until("root mounted") {
            route.mounted && host.view.window === window && !host.view.bounds.isEmpty && window.isKeyWindow && !window.isHidden
        }
        await Task.yield()
        route.query = "夜无疆"
        try await until("search page appeared") { probe.visible }
        try await until("search started") { model.isSearching || probe.submissions > 0 }
        try await until("first source delivered results") { !model.results.isEmpty }
        try await until("streamed row or completion") { probe.streamedTitles.contains("夜无疆") || probe.submissions > 0 }
        XCTAssertTrue(probe.streamedTitles.contains("夜无疆"), "No matching row appeared during streaming")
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
            NSLog("Hosted selection %@", title)
            select()
            // A full-screen presentation can keep the underlying SwiftUI view
            // mounted on iOS 16. Check the presented controller and the actual
            // detail's onAppear rather than relying on search.onDisappear.
            try await until("detail visible \(title)") {
                guard detail.model?.item.bookName == title else { return false }
                if #available(iOS 17, *) { return !probe.visible }
                guard let presented = host.presentedViewController else { return false }
                return presented.viewIfLoaded?.window != nil && !presented.isBeingPresented
            }
            try await until("detail loaded \(title)") { detail.model?.report?.success == true && detail.model?.detail?.title == title }
            let close = try XCTUnwrap(detail.close)
            close()
            try await until("back to results \(title)") {
                probe.visible && detail.model == nil && probe.rows[title] != nil && host.presentedViewController == nil
            }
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

@MainActor private final class SearchRoute: ObservableObject {
    var mounted = false
    @Published var query: String?
}

private struct SearchHost: View {
    let model: SearchViewModel
    let container: DependencyContainer
    let probe: HostedSearchProbe
    let detail: DetailState
    @ObservedObject var route: SearchRoute
    var body: some View {
        CompatibleNavigationRoot {
            Text("Search test root").onAppear { route.mounted = true }
                .hidesNavigationBarCompat(isNavigationRoot: true)
                .compatibleNavigationDestination(item: $route.query) { query in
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
