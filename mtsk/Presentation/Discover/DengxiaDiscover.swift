import SwiftUI

// 灯下的发现页：精选 / 分类 / 榜单，内容全部来自当前书源自己定义的发现入口，不编造排名。
//
// · 精选：第一个入口的前 5 本做成可左右滑的封面大卡，其余入口每个一行横滑（取第一页，滚到才加载）。
//   点封面或书名进详情，点行标题进这个入口的完整列表（上滑自动翻页）。
// · 分类：全部分类入口排成两列卡片，卡角斜插两张这个分类里的封面。
// · 榜单：书源的榜单入口加上名字带「榜」的分类入口，顶部芯片切换，前三名领奖台，其余带名次。
// · 没有任何入口的书源只显示一句提示（搜索在顶栏）。

/// 精选 / 分类卡 / 榜单共用的入口首页缓存：同一书源、同一筛选条件下每个入口只请求一次。
@MainActor
final class DengxiaDiscoverStore: ObservableObject {
    enum Row: Equatable {
        case loading
        case loaded([SearchBookItem])
        case failed
    }

    @Published private(set) var rows: [String: Row] = [:]
    private var scope = ""
    private var generation = 0
    /// 进行中的请求。请求独立于发起它的视图：横排滚出屏幕、或这一行被提升成精选大卡时，
    /// 视图的 .task 会被取消，但请求照常跑完写回 `rows`；后来的调用者等同一个请求。
    private var inFlight: [String: Task<Void, Never>] = [:]

    /// 书源或筛选条件变了：清空，重新按需加载。
    func reset(scope: String) {
        guard scope != self.scope else { return }
        self.scope = scope
        generation &+= 1
        rows = [:]
        inFlight.values.forEach { $0.cancel() }
        inFlight = [:]
    }

    func items(_ entry: DiscoverFilterEntry) -> [SearchBookItem]? {
        if case .loaded(let items) = rows[entry.id] { return items }
        return nil
    }

    func load(_ entry: DiscoverFilterEntry, using viewModel: DiscoverViewModel,
              priority: BookWorldRequestPriority = .prefetch) async {
        guard !Task.isCancelled else { return }
        if let running = inFlight[entry.id] {
            await running.value
            return
        }
        if let row = rows[entry.id], row != .failed { return }
        let requestGeneration = generation
        rows[entry.id] = .loading
        let task = Task { @MainActor [weak self] in
            let result: Row
            do {
                result = .loaded(Self.deduplicated(try await viewModel.page(of: entry, priority: priority).items))
            } catch {
                result = .failed
            }
            guard let self, requestGeneration == self.generation else { return }
            self.rows[entry.id] = result
            self.inFlight[entry.id] = nil
        }
        inFlight[entry.id] = task
        await task.value
    }

    static func deduplicated(_ items: [SearchBookItem]) -> [SearchBookItem] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }
}

struct DengxiaDiscoverHome<Detail: View>: View {
    enum Tab: String, CaseIterable, Identifiable {
        case featured = "精选", categories = "分类", rankings = "榜单"
        var id: String { rawValue }

        var title: String {
            switch self {
            case .featured: String(localized: "精选")
            case .categories: String(localized: "分类")
            case .rankings: String(localized: "榜单")
            }
        }
    }

    @ObservedObject var viewModel: DiscoverViewModel
    let sourceName: String
    let detailFactory: (SearchBookItem) -> Detail
    let onSwitchSource: () -> Void
    let onOpenSourceSettings: (String) -> Void
    let onOpenControls: (() -> Void)?
    let notice: String?
    /// 外部要求重新取数（下拉刷新、登录完成）时变化。
    var reloadKey = 0

    @EnvironmentObject private var container: DependencyContainer
    @EnvironmentObject private var authCoordinator: SourceAuthenticationCoordinator

    @StateObject private var store = DengxiaDiscoverStore()
    @State private var tab: Tab = .featured
    @State private var rankingEntryID: String?
    @State private var heroPage = 0
    /// 推进的详情页 / 列表页。不用懒加载容器里的 NavigationLink：横排、轮播滚出屏幕后
    /// 链接被回收，推进去的详情页里再推阅读器会被立刻退回。
    @State private var pushedBook: SearchBookItem?
    @State private var pushedEntry: DiscoverFilterEntry?

    private var scope: String {
        let info = viewModel.exploreInfo.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        return "\(viewModel.selectedSource?.alias ?? "")|\(info)|\(allEntries.map(\.id).joined(separator: ","))|\(reloadKey)"
    }

    private var allEntries: [DiscoverFilterEntry] {
        viewModel.categoryEntries + viewModel.rankingEntries
    }

    private var rankingEntries: [DiscoverFilterEntry] {
        viewModel.rankingEntries + viewModel.categoryEntries.filter { $0.label.contains("榜") }
    }

    private var categoryEntries: [DiscoverFilterEntry] {
        viewModel.categoryEntries.filter { !$0.label.contains("榜") }
    }

    private var tabs: [Tab] {
        var result: [Tab] = [.featured]
        if !categoryEntries.isEmpty { result.append(.categories) }
        if !rankingEntries.isEmpty { result.append(.rankings) }
        return result
    }

    private var heroVerticalPadding: CGFloat { 24 }

    var body: some View {
        // Lazy：横排滚到才出现，出现才请求。
        LazyVStack(alignment: .leading, spacing: 0) {
            sourceRow
            if allEntries.isEmpty {
                emptyState
            } else {
                if tabs.count > 1 { tabBar }
                if let notice {
                    Text(notice)
                        .appFont(size: 12)
                        .foregroundStyle(InkPaper.inkSecondary)
                        .padding(.horizontal, 24)
                        .padding(.top, 8)
                }
                switch tabs.contains(tab) ? tab : .featured {
                case .featured: featured
                case .categories: categories
                case .rankings: rankings
                }
            }
        }
        .padding(.bottom, 32)
        .compatibleNavigationDestination(item: $pushedBook) { detailFactory($0) }
        .compatibleNavigationDestination(item: $pushedEntry) { entry in
            DengxiaEntryListPage(entry: entry, sourceName: sourceName, viewModel: viewModel,
                                 detailFactory: detailFactory)
        }
        .onAppear { store.reset(scope: scope) }
        .onChangeCompat(of: scope) { store.reset(scope: $0) }
    }

    // MARK: 书源行与标签

    private var sourceRow: some View {
        HStack(spacing: 8) {
            Button(action: onSwitchSource) {
                HStack(spacing: 4) {
                    Text(sourceName)
                        .dengxiaSerif(size: 22, bold: true)
                        .foregroundStyle(InkPaper.ink)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(InkPaper.inkTertiary)
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityLabel("当前书源\(sourceName)，切换书源")
            .accessibilityIdentifier("root.discover.source.button")
            Spacer(minLength: 0)
            // 需要登录的书源（大灰狼、书山等）：登录 / 注册入口，显示当前登录状态；登录完成后重新加载发现内容。
            DiscoverSourceLoginButton(
                source: viewModel.selectedSource,
                container: container,
                viewModel: viewModel,
                authCoordinator: authCoordinator
            ) { source in
                SourceLoginStatusLabel(source: source, compact: true)
                    .appFont(size: 14, weight: .medium)
                    .foregroundStyle(InkPaper.ink)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: 34)
                    .background(Capsule().fill(InkPaper.surface.opacity(0.75)))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
            sourceActions
        }
        .padding(.leading, 24)
        .padding(.trailing, 14)
        .padding(.top, 2)
    }

    @ViewBuilder
    private var sourceActions: some View {
        if let source = viewModel.selectedSource {
            Button { onOpenSourceSettings(source.alias) } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 15))
                    .foregroundStyle(InkPaper.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("书源设置")
            .accessibilityIdentifier("discover.source.settings")
        }
        if let onOpenControls {
            Button(action: onOpenControls) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 14))
                    .foregroundStyle(InkPaper.ink)
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(InkPaper.surface.opacity(0.6)))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(AppPressableButtonStyle())
            .accessibilityLabel("筛选")
            .accessibilityIdentifier("discover.source.controls")
        }
    }

    private var tabBar: some View {
        HStack(alignment: .lastTextBaseline, spacing: 22) {
            ForEach(tabs) { item in
                let selected = item == tab
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { tab = item }
                } label: {
                    Text(item.title)
                        .dengxiaSerif(size: selected ? 18 : 16, bold: selected)
                        .foregroundStyle(selected ? InkPaper.ink : InkPaper.inkSecondary)
                        .padding(.bottom, 6)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(selected ? InkPaper.accent : .clear).frame(height: 2)
                        }
                        .frame(minHeight: 40, alignment: .bottom)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("dengxia.discover.tab.\(item.rawValue)")
            }
        }
        .padding(.horizontal, 24)
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(InkPaper.inkTertiary)
            Text("这个书源没有发现页")
                .dengxiaSerif(size: 17, bold: true)
                .foregroundStyle(InkPaper.ink)
            Text("可以点右上角直接搜索，或换一个书源")
                .appFont(size: 13)
                .foregroundStyle(InkPaper.inkSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 120)
    }

    // MARK: 精选

    /// 精选大卡用哪个入口：靠前的第一个能取到书的入口。很多书源的头几个入口是分组标题
    /// 或需要登录，取回来是空的或失败——跳过它们，最多往后试 6 个。
    private var heroEntry: DiscoverFilterEntry? {
        allEntries.prefix(6).first { entry in
            switch store.rows[entry.id] {
            case .failed: return false
            case .loaded(let items): return !items.isEmpty
            default: return true
            }
        }
    }

    @ViewBuilder
    private var featured: some View {
        let hero = heroEntry
        if let hero {
            heroCarousel(hero)
                .task(id: "\(scope)#\(hero.id)") { await store.load(hero, using: viewModel) }
        }
        ForEach(allEntries.filter { $0.id != hero?.id }) { entry in
            featuredRow(entry)
        }
    }

    @ViewBuilder
    private func heroCarousel(_ entry: DiscoverFilterEntry) -> some View {
        let items = Array((store.items(entry) ?? []).prefix(5))
        if items.isEmpty {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(InkPaper.surface.opacity(0.5))
                .frame(height: 230)
                .overlay {
                    if case .failed = store.rows[entry.id] {
                        Text("「\(entry.label)」没有取到书").appFont(size: 13).foregroundStyle(InkPaper.inkSecondary)
                    } else {
                        ProgressView()
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
        } else {
            Group {
                heroPages(items, entry: entry, pageWidth: WindowMetrics.current.width)
            }
            .padding(.vertical, -14)
            HStack(spacing: 6) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, _ in
                    Capsule()
                        .fill(index == heroPage ? InkPaper.ink : InkPaper.ink.opacity(0.2))
                        .frame(width: index == heroPage ? 18 : 5, height: 5)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 0)
            .animation(.easeOut(duration: 0.2), value: heroPage)
            .accessibilityHidden(true)
        }
    }

    private func heroPages(_ items: [SearchBookItem], entry: DiscoverFilterEntry, pageWidth: CGFloat) -> some View {
        // 保留封面色晕，不使用自带背景的分页 TabView。
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    let kicker = [entry.label, item.category?.nonEmptySingleLine].compactMap { $0 }.joined(separator: " · ")
                    let subtitle = Self.meta(item, includeWordCount: false)
                    let blurb = item.desc?.nonEmptySingleLine
                    Button { pushedBook = item } label: {
                        DengxiaHeroCard(
                            sourceID: item.sourceID, coverURL: item.cover, title: item.bookName,
                            author: item.author, kicker: kicker, subtitle: subtitle, blurb: blurb,
                            buttonTitle: String(localized: "查看书籍"), coverWidth: 136
                        )
                    }
                    .buttonStyle(AppPressableButtonStyle())
                    .accessibilityIdentifier("dengxia.discover.hero.\(index)")
                    .frame(width: pageWidth)
                    .background(GeometryReader { proxy in
                        Color.clear.preference(key: DengxiaHeroOffsetKey.self,
                                               value: [index: proxy.frame(in: .named("dengxia.hero")).minX])
                    })
                }
            }
            .padding(.vertical, heroVerticalPadding)
        }
        .coordinateSpace(name: "dengxia.hero")
        .modifier(DengxiaPagingIfAvailable())
        .onPreferenceChange(DengxiaHeroOffsetKey.self) { offsets in
            if let nearest = offsets.min(by: { abs($0.value) < abs($1.value) })?.key, nearest != heroPage {
                heroPage = nearest
            }
        }
    }

    private func featuredRow(_ entry: DiscoverFilterEntry) -> some View {
        let row = store.rows[entry.id]
        return Group {
            if case .loaded(let items) = row, items.isEmpty {
                // 空入口不占位。
                EmptyView()
            } else if case .failed = row {
                EmptyView()
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Button { pushedEntry = entry } label: {
                        HStack {
                            DengxiaHeading(title: entry.label, chevron: true)
                            Spacer(minLength: 8)
                            if let items = store.items(entry) {
                                Text("\(items.count) 本").appFont(size: 12).foregroundStyle(InkPaper.inkSecondary)
                            }
                        }
                        .padding(.horizontal, 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(AppPressableButtonStyle())
                    .accessibilityIdentifier("dengxia.discover.row.\(entry.label)")
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            if let items = store.items(entry) {
                                ForEach(items) { item in
                                    bookTile(item, width: 100)
                                }
                            } else {
                                ForEach(0..<4, id: \.self) { _ in
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(InkPaper.surface.opacity(0.55))
                                        .frame(width: 100, height: 142)
                                }
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.bottom, 16)
                    }
                }
                .padding(.top, 26)
                .task(id: "\(scope)#\(entry.id)") { await store.load(entry, using: viewModel) }
            }
        }
    }

    private func bookTile(_ item: SearchBookItem, width: CGFloat) -> some View {
        Button { pushedBook = item } label: {
            VStack(alignment: .leading, spacing: 7) {
                DengxiaCover(sourceID: item.sourceID, coverURL: item.cover, title: item.bookName,
                             author: item.author, width: width, height: (width * 1.42).rounded())
                Text(item.bookName)
                    .appFont(size: 15, weight: .medium)
                    .foregroundStyle(InkPaper.ink)
                    .lineLimit(1)
                if let author = item.author?.nonEmptySingleLine {
                    Text(author).appFont(size: 12).foregroundStyle(InkPaper.inkSecondary).lineLimit(1)
                }
            }
            .frame(width: width, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityElement(children: .combine)
    }

    // MARK: 分类

    private var categories: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(categoryEntries) { entry in
                Button { pushedEntry = entry } label: {
                    categoryTile(entry)
                }
                .buttonStyle(AppPressableButtonStyle())
                .accessibilityIdentifier("dengxia.discover.category.\(entry.label)")
                .task(id: "\(scope)#\(entry.id)") { await store.load(entry, using: viewModel) }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 22)
    }

    private func categoryTile(_ entry: DiscoverFilterEntry) -> some View {
        let covers = Array((store.items(entry) ?? []).prefix(2))
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(InkPaper.surface.opacity(0.82))
            Text(entry.label)
                .dengxiaSerif(size: 19, bold: true)
                .foregroundStyle(InkPaper.ink)
                .lineLimit(2)
                .minimumScaleFactor(0.75)
                .padding(.leading, 16)
                .padding(.trailing, covers.isEmpty ? 16 : 84)
            if covers.count > 0 {
                ZStack {
                    if covers.count > 1 {
                        DengxiaCover(sourceID: covers[1].sourceID, coverURL: covers[1].cover, title: covers[1].bookName,
                                     width: 46, height: 64, cornerRadius: 4)
                            .rotationEffect(.degrees(6))
                            .offset(x: 22, y: 8)
                    }
                    DengxiaCover(sourceID: covers[0].sourceID, coverURL: covers[0].cover, title: covers[0].bookName,
                                 width: 46, height: 64, cornerRadius: 4)
                        .rotationEffect(.degrees(-8))
                        .offset(x: 0, y: 14)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.trailing, 30)
                .accessibilityHidden(true)
            }
        }
        .frame(height: 92)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(Rectangle())
    }

    // MARK: 榜单

    @ViewBuilder
    private var rankings: some View {
        let entries = rankingEntries
        let selected = entries.first { $0.id == rankingEntryID } ?? entries.first
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(entries) { entry in
                    DengxiaChip(title: entry.label, isSelected: entry.id == selected?.id) {
                        rankingEntryID = entry.id
                    }
                }
            }
            .padding(.horizontal, 24)
        }
        .padding(.top, 16)
        if let selected {
            rankingBoard(selected)
                .task(id: "\(scope)#\(selected.id)") {
                    await store.load(selected, using: viewModel, priority: .interactive)
                }
        }
    }

    @ViewBuilder
    private func rankingBoard(_ entry: DiscoverFilterEntry) -> some View {
        if let items = store.items(entry), !items.isEmpty {
            let podium = Array(items.prefix(3))
            HStack(alignment: .bottom, spacing: 14) {
                // 领奖台：二、一、三。
                ForEach([1, 0, 2].filter { $0 < podium.count }, id: \.self) { index in
                    podiumItem(podium[index], rank: index + 1)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 24)
            if items.count > 3 {
                VStack(spacing: 0) {
                    ForEach(Array(items.dropFirst(3).enumerated()), id: \.element.id) { offset, item in
                        Button { pushedBook = item } label: {
                            HStack(spacing: 14) {
                                Text("\(offset + 4)")
                                    .dengxiaSerif(size: 17, bold: true)
                                    .foregroundStyle(InkPaper.inkTertiary)
                                    .frame(width: 26)
                                DengxiaCover(sourceID: item.sourceID, coverURL: item.cover, title: item.bookName,
                                             width: 44, height: 62, cornerRadius: 5, shadow: false)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.bookName).appFont(size: 15, weight: .medium)
                                        .foregroundStyle(InkPaper.ink).lineLimit(1)
                                    Text(Self.meta(item, includeWordCount: false) ?? "")
                                        .appFont(size: 12).foregroundStyle(InkPaper.inkSecondary).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(AppPressableButtonStyle())
                        if offset < items.count - 4 {
                            Rectangle().fill(InkPaper.hairline).frame(height: 0.5)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
                .modifier(DengxiaGlassCard())
                .padding(.horizontal, 16)
                .padding(.top, 22)
            }
        } else if case .loaded = store.rows[entry.id] {
            Text("这个榜单暂时没有书").appFont(size: 13).foregroundStyle(InkPaper.inkSecondary)
                .frame(maxWidth: .infinity).padding(.top, 60)
        } else if case .failed = store.rows[entry.id] {
            Text("榜单没有取到，下拉可重试").appFont(size: 13).foregroundStyle(InkPaper.inkSecondary)
                .frame(maxWidth: .infinity).padding(.top, 60)
        } else {
            ProgressView().frame(maxWidth: .infinity).padding(.top, 60)
        }
    }

    private func podiumItem(_ item: SearchBookItem, rank: Int) -> some View {
        let width: CGFloat = rank == 1 ? 112 : 92
        return Button { pushedBook = item } label: {
            VStack(spacing: 6) {
                Text("\(rank)")
                    .dengxiaSerif(size: rank == 1 ? 26 : 20, bold: true)
                    .foregroundStyle(Dengxia.link)
                DengxiaCover(sourceID: item.sourceID, coverURL: item.cover, title: item.bookName,
                             author: item.author, width: width, height: (width * 1.41).rounded())
                Text(item.bookName)
                    .appFont(size: 14, weight: .medium)
                    .foregroundStyle(InkPaper.ink)
                    .lineLimit(1)
                    .frame(width: width)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityLabel("第\(rank)名，\(item.bookName)")
    }

    /// 「作者 · 连载 · 仙侠」
    static func meta(_ item: SearchBookItem, includeWordCount: Bool) -> String? {
        var parts = [item.author, item.status, item.category].compactMap { $0?.nonEmptySingleLine }
        if includeWordCount, let words = item.wordCount?.nonEmptySingleLine { parts.append(words) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct DengxiaHeroOffsetKey: PreferenceKey {
    static var defaultValue: [Int: CGFloat] = [:]
    static func reduce(value: inout [Int: CGFloat], nextValue: () -> [Int: CGFloat]) {
        value.merge(nextValue()) { $1 }
    }
}

/// iOS 17 起按页吸附；更早的系统自由滑动。
private struct DengxiaPagingIfAvailable: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.scrollTargetBehavior(.paging)
        } else {
            content
        }
    }
}

// MARK: - 列表页

/// 点行标题或分类卡进来的完整列表：封面 + 书名 + 作者 / 状态 / 字数 + 简介 + 最新章节，
/// 上滑到底自动加载下一页；右上角可切成三列封面。
struct DengxiaEntryListPage<Detail: View>: View {
    let entry: DiscoverFilterEntry
    let sourceName: String
    @ObservedObject var viewModel: DiscoverViewModel
    let detailFactory: (SearchBookItem) -> Detail

    @State private var items: [SearchBookItem] = []
    @State private var page = 0
    @State private var canLoadMore = true
    @State private var isLoading = false
    @State private var failed = false
    @AppStorage("dengxia.discover.listGrid") private var showsGrid = false
    @State private var pushedBook: SearchBookItem?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("\(sourceName) · 按书源顺序")
                    .appFont(size: 12)
                    .foregroundStyle(InkPaper.inkSecondary)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 6)
                if showsGrid {
                    grid
                } else {
                    ForEach(items) { item in
                        row(item).onAppear { loadMoreIfNeeded(after: item) }
                    }
                }
                footer
            }
            .padding(.top, 8)
        }
        .background(DengxiaBackdrop())
        .navigationTitle(entry.label)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button { showsGrid.toggle() } label: {
                    Image(systemName: showsGrid ? "list.bullet" : "square.grid.3x3")
                }
                .accessibilityLabel(showsGrid ? String(localized: "切换为列表") : String(localized: "切换为三列封面"))
            }
        }
        .compatibleNavigationDestination(item: $pushedBook) { detailFactory($0) }
        .task { if items.isEmpty { await loadNextPage() } }
    }

    private var grid: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .top), count: 3), spacing: 20) {
            ForEach(items) { item in
                Button { pushedBook = item } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        GeometryReader { proxy in
                            DengxiaCover(sourceID: item.sourceID, coverURL: item.cover, title: item.bookName,
                                         author: item.author, width: proxy.size.width, height: proxy.size.width * 1.41)
                        }
                        .aspectRatio(1 / 1.41, contentMode: .fit)
                        Text(item.bookName).appFont(size: 14, weight: .medium).foregroundStyle(InkPaper.ink).lineLimit(1)
                    }
                }
                .buttonStyle(AppPressableButtonStyle())
                .onAppear { loadMoreIfNeeded(after: item) }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 10)
    }

    private func row(_ item: SearchBookItem) -> some View {
        Button { pushedBook = item } label: {
            HStack(alignment: .top, spacing: 14) {
                DengxiaCover(sourceID: item.sourceID, coverURL: item.cover, title: item.bookName,
                             author: item.author, width: 74, height: 104, cornerRadius: 7)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.bookName).dengxiaSerif(size: 18, bold: true).foregroundStyle(InkPaper.ink).lineLimit(1)
                    if let meta = DengxiaDiscoverHome<Detail>.meta(item, includeWordCount: true) {
                        Text(meta).appFont(size: 12).foregroundStyle(InkPaper.inkSecondary).lineLimit(1)
                    }
                    if let desc = item.desc?.nonEmptySingleLine {
                        Text(desc).appFont(size: 13).foregroundStyle(InkPaper.ink.opacity(0.8))
                            .lineSpacing(3).lineLimit(2)
                    }
                    if let latest = item.lastChapterTitle?.nonEmptySingleLine {
                        Text("最新 · \(latest)").appFont(size: 12).foregroundStyle(InkPaper.inkTertiary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var footer: some View {
        Group {
            if isLoading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text(page == 0 ? String(localized: "正在加载") : String(localized: "正在加载第 \(page + 1) 页"))
                }
            } else if failed {
                Button("没有取到，点这里重试") { Task { await loadNextPage() } }
                    .foregroundStyle(Dengxia.link)
            } else if !canLoadMore, !items.isEmpty {
                Text("没有更多了")
            } else if !canLoadMore {
                Text("这个分类暂时没有书")
            }
        }
        .appFont(size: 13)
        .foregroundStyle(InkPaper.inkTertiary)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
    }

    private func loadMoreIfNeeded(after item: SearchBookItem) {
        guard item.id == items.last?.id else { return }
        Task { await loadNextPage() }
    }

    private func loadNextPage() async {
        guard !isLoading, canLoadMore else { return }
        isLoading = true
        failed = false
        defer { isLoading = false }
        do {
            let result = try await viewModel.page(of: entry, pageIndex: page + 1)
            let known = Set(items.map(\.id))
            let fresh = DengxiaDiscoverStore.deduplicated(result.items).filter { !known.contains($0.id) }
            items.append(contentsOf: fresh)
            page += 1
            canLoadMore = result.canLoadMore && !fresh.isEmpty
        } catch is CancellationError {
            return
        } catch {
            failed = true
        }
    }
}
