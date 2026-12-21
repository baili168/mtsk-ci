import SwiftUI
import UIKit

/// Imperative scroll bridge for `CatalogPageView` so "去顶部 / 去底部" and programmatic jumps
/// cancel active inertial deceleration and scroll the underlying `UITableView` reliably.
@MainActor
final class CatalogScrollController: ObservableObject {
    fileprivate weak var coordinator: CatalogChapterTableView.Coordinator?

    func scrollToTop(animated: Bool = true) {
        coordinator?.scrollToTop(animated: animated)
    }

    func scrollToBottom(animated: Bool = true) {
        coordinator?.scrollToBottom(animated: animated)
    }

    var isAtBottom: Bool {
        coordinator?.isAtBottom ?? false
    }
}

struct CatalogEdgeTarget {
    private(set) var goesToTop = false
    private var directionStart: CGFloat?

    mutating func update(offset: CGFloat, top: CGFloat, bottom: CGFloat, isUserScrolling: Bool) {
        let position = min(max(offset, top), bottom)
        if bottom <= top + 1 || position <= top + 1 {
            goesToTop = false
        } else if position >= bottom - 1 {
            goesToTop = true
        } else if isUserScrolling, let directionStart {
            let delta = position - directionStart
            guard abs(delta) >= 4 else { return }
            goesToTop = delta < 0
        }
        directionStart = position
    }
}

/// Resolves the active chapter row ID in the displayed catalog, falling back to normalized URL + sourceID
/// match when `bookUrl` metadata drifted between the reader state and the catalog snapshot.
enum CatalogChapterIdentity {
    static func resolveCurrentChapterID(
        currentChapterID: String?,
        snapshot: ChapterCatalogSnapshot?,
        chapters: [ChapterItem]
    ) -> String? {
        guard let currentChapterID, !currentChapterID.isEmpty else { return nil }
        if let snapshot {
            if snapshot.firstOffsetByID[currentChapterID] != nil {
                return currentChapterID
            }
        } else if chapters.contains(where: { $0.id == currentChapterID }) {
            return currentChapterID
        }

        let parts = currentChapterID.components(separatedBy: "::")
        if parts.count >= 3 {
            let sourceID = parts[0]
            let rawChapterURL = parts.dropFirst(2).joined(separator: "::")
            let normalizedTarget = normalizedChapterURLMatchText(rawChapterURL)
            if !normalizedTarget.isEmpty {
                if let snapshot,
                   let match = snapshot.firstURLMatch(rawChapterURL),
                   match.sourceID == sourceID {
                    return match.id
                }
                if let match = chapters.first(where: {
                    !$0.isVolume && $0.sourceID == sourceID && normalizedChapterURLMatchText($0.url) == normalizedTarget
                }) {
                    return match.id
                }
            }
        }

        if let snapshot, let match = snapshot.firstURLMatch(currentChapterID) {
            return match.id
        }
        return nil
    }
}

/// UIKit-backed catalog chapter list providing synchronous, exact current-chapter centering across
/// variable-height rows and animated drawer/push presentations.
struct CatalogChapterTableView: UIViewRepresentable {
    let rows: [ChapterCatalogSnapshot.Row]
    let chapters: [ChapterItem]
    let snapshot: ChapterCatalogSnapshot?
    let generationKey: AnyHashable
    let resolvedCurrentChapterID: String?
    let cachedChapterIDs: Set<String>
    let currentIndex: Int?
    let hasVolumes: Bool
    let isInk: Bool
    /// 灯下的宋体平纸行（CatalogDengxiaChapterCell）；为 false 时按 isInk 选纸墨 / 经典行。
    var usesPaperRows: Bool = false
    let isReversed: Bool
    let isSearchActive: Bool
    let isVisible: Bool
    let isLoading: Bool
    let conversionMode: Int
    let accentColor: Color
    let controller: CatalogScrollController
    let onSelectChapter: (ChapterItem) -> Void
    let onRefresh: (() -> Void)?
    let onEdgeTargetChange: (Bool) -> Void
    #if DEBUG
    var onCurrentRowFrameChange: ((CGRect?) -> Void)? = nil
    #endif

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> CatalogTableContainerView {
        let container = CatalogTableContainerView()
        let tableView = container.tableView
        tableView.backgroundColor = (isInk || usesPaperRows) ? InkPaper.uiCanvas : AppSkinPalette.active.ui(.pageCanvas)
        container.backgroundColor = tableView.backgroundColor
        tableView.separatorStyle = .none
        tableView.cellLayoutMarginsFollowReadableWidth = false
        tableView.keyboardDismissMode = .onDrag
        tableView.showsVerticalScrollIndicator = false
        tableView.register(CatalogClassicChapterCell.self, forCellReuseIdentifier: CatalogClassicChapterCell.reuseIdentifier)
        tableView.register(CatalogInkChapterCell.self, forCellReuseIdentifier: CatalogInkChapterCell.reuseIdentifier)
        tableView.register(CatalogDengxiaChapterCell.self, forCellReuseIdentifier: CatalogDengxiaChapterCell.reuseIdentifier)

        let coordinator = context.coordinator
        coordinator.tableView = tableView
        coordinator.controller = controller
        controller.coordinator = coordinator
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        container.onLayout = { [weak coordinator] in
            coordinator?.handleTableLayoutPass()
        }
        coordinator.configureRefreshControl(on: tableView, hasRefresh: onRefresh != nil)
        coordinator.sync(from: self, dynamicTypeSize: dynamicTypeSize, isInitial: true)
        return container
    }

    func updateUIView(_ container: CatalogTableContainerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.controller = controller
        controller.coordinator = coordinator
        let bgColor = (isInk || usesPaperRows) ? InkPaper.uiCanvas : AppSkinPalette.active.ui(.pageCanvas)
        if container.backgroundColor != bgColor {
            container.backgroundColor = bgColor
            container.tableView.backgroundColor = bgColor
        }
        coordinator.configureRefreshControl(on: container.tableView, hasRefresh: onRefresh != nil)
        coordinator.sync(from: self, dynamicTypeSize: dynamicTypeSize, isInitial: false)
    }

    static func dismantleUIView(_ uiView: CatalogTableContainerView, coordinator: Coordinator) {
        coordinator.stopEdgeScroll()
    }

    @MainActor
    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        struct TriggerState: Equatable {
            let generationKey: AnyHashable
            let isReversed: Bool
            let resolvedCurrentChapterID: String?
            let isSearchActive: Bool
            let isVisible: Bool
        }

        struct SettledKey: Equatable {
            let trigger: TriggerState
            let boundsSize: CGSize
            let adjustedInset: UIEdgeInsets
            let rowCount: Int
        }

        var parent: CatalogChapterTableView
        weak var controller: CatalogScrollController?
        weak var tableView: UITableView?

        private var dynamicTypeSize: DynamicTypeSize = .large
        private var titleCache: [Int: String] = [:]
        private var lastGenerationKey: AnyHashable?
        private var lastConversionMode: Int = 0
        private var lastTrigger: TriggerState?
        private var edgeScrollLink: CADisplayLink?
        private var edgeScrollStart: CFTimeInterval = 0
        private var edgeScrollStartY: CGFloat = 0
        private var edgeScrollToBottom = false
        private var pendingAutoCenter = false
        private var userInteractedSinceTrigger = false
        private var settledKey: SettledKey?
        private var edgeTarget = CatalogEdgeTarget()
        private var reportedEdgeTarget: Bool?
        private var deferredCenter: DispatchWorkItem?
        #if DEBUG
        private var reportedCurrentRowFrame: CGRect?
        private var pendingFrameReport = false
        #endif

        init(parent: CatalogChapterTableView) {
            self.parent = parent
        }

        var isAtBottom: Bool {
            guard let tableView else { return false }
            let maxOffset = max(
                -tableView.adjustedContentInset.top,
                tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height
            )
            guard maxOffset > -tableView.adjustedContentInset.top + 1 else { return false }
            return tableView.contentOffset.y >= maxOffset - 24
        }

        func configureRefreshControl(on tableView: UITableView, hasRefresh: Bool) {
            if hasRefresh {
                if tableView.refreshControl == nil {
                    let control = UIRefreshControl()
                    control.addTarget(self, action: #selector(handleRefresh(_:)), for: .valueChanged)
                    tableView.refreshControl = control
                } else if !parent.isLoading, tableView.refreshControl?.isRefreshing == true {
                    tableView.refreshControl?.endRefreshing()
                }
            } else if tableView.refreshControl != nil {
                tableView.refreshControl = nil
            }
        }

        @objc private func handleRefresh(_ sender: UIRefreshControl) {
            parent.onRefresh?()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self, weak sender] in
                guard let self, let sender else { return }
                if !self.parent.isLoading, sender.isRefreshing {
                    sender.endRefreshing()
                }
            }
        }

        func sync(from next: CatalogChapterTableView, dynamicTypeSize: DynamicTypeSize, isInitial: Bool) {
            self.parent = next
            let fontChanged = self.dynamicTypeSize != dynamicTypeSize
            self.dynamicTypeSize = dynamicTypeSize
            let generationChanged = lastGenerationKey != next.generationKey || lastConversionMode != next.conversionMode
            if generationChanged {
                titleCache.removeAll(keepingCapacity: true)
                lastGenerationKey = next.generationKey
                lastConversionMode = next.conversionMode
            }

            let trigger = TriggerState(
                generationKey: next.generationKey,
                isReversed: next.isReversed,
                resolvedCurrentChapterID: next.resolvedCurrentChapterID,
                isSearchActive: next.isSearchActive,
                isVisible: next.isVisible
            )

            let triggerChanged = lastTrigger != trigger
            if isInitial || triggerChanged {
                stopEdgeScroll()
                edgeTarget = CatalogEdgeTarget()
                lastTrigger = trigger
                if next.isVisible, !next.isSearchActive, next.resolvedCurrentChapterID != nil {
                    pendingAutoCenter = true
                    userInteractedSinceTrigger = false
                    settledKey = nil
                } else {
                    pendingAutoCenter = false
                }
            }

            if let tableView {
                let targetEstimated: CGFloat = next.usesPaperRows ? 50 : (next.isInk ? 56.5 : 46)
                if tableView.estimatedRowHeight != targetEstimated {
                    tableView.estimatedRowHeight = targetEstimated
                }
                if isInitial || generationChanged || triggerChanged || fontChanged {
                    tableView.reloadData()
                } else {
                    reloadVisibleCells(in: tableView)
                }
                handleTableLayoutPass()
            }
        }

        func handleTableLayoutPass() {
            guard let tableView else { return }
            performPendingAutoCenterIfNeeded(in: tableView)
            updateEdgeTarget()
            scheduleCurrentRowFrameReportIfNeeded()
        }

        private func reloadVisibleCells(in tableView: UITableView) {
            guard let indexPaths = tableView.indexPathsForVisibleRows, !indexPaths.isEmpty else { return }
            for indexPath in indexPaths {
                guard let cell = tableView.cellForRow(at: indexPath),
                      parent.rows.indices.contains(indexPath.row) else { continue }
                configure(cell: cell, at: indexPath)
            }
        }

        private func displayTitle(for row: ChapterCatalogSnapshot.Row, chapter: ChapterItem) -> String {
            if let cached = titleCache[row.offset] { return cached }
            let raw = parent.snapshot == nil
                ? ChapterCatalogSnapshot.displayTitle(chapter.title)
                : row.displayTitle
            let converted = ChineseConverter.convert(raw, mode: parent.conversionMode)
            titleCache[row.offset] = converted
            return converted
        }

        private func performPendingAutoCenterIfNeeded(in tableView: UITableView) {
            guard pendingAutoCenter,
                  !userInteractedSinceTrigger,
                  parent.isVisible,
                  !parent.isSearchActive,
                  let targetID = parent.resolvedCurrentChapterID,
                  tableView.window != nil,
                  tableView.bounds.width > 1,
                  tableView.bounds.height > 1 else {
                return
            }

            let key = SettledKey(
                trigger: TriggerState(
                    generationKey: parent.generationKey,
                    isReversed: parent.isReversed,
                    resolvedCurrentChapterID: parent.resolvedCurrentChapterID,
                    isSearchActive: parent.isSearchActive,
                    isVisible: parent.isVisible
                ),
                boundsSize: tableView.bounds.size,
                adjustedInset: tableView.adjustedContentInset,
                rowCount: parent.rows.count
            )
            guard settledKey != key,
                  let displayRow = parent.rows.firstIndex(where: { $0.id == targetID }) else { return }
            // Scrolling and layout can synchronously call handleTableLayoutPass again.
            settledKey = key
            deferredCenter?.cancel()

            let perfStart = ProcessInfo.processInfo.systemUptime
            let indexPath = IndexPath(row: displayRow, section: 0)
            // Cancel any inertial motion before two-pass center scroll so variable-height cells resolve cleanly.
            tableView.setContentOffset(tableView.contentOffset, animated: false)
            tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
            tableView.layoutIfNeeded()
            tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
            PerfTrace.mark("catalog.jump", "ms=\(PerfTrace.elapsedMs(since: perfStart)) chapters=\(parent.chapters.count)")
            scheduleCurrentRowFrameReportIfNeeded()

            guard settledKey == key else { return }
            let verify = DispatchWorkItem { [weak self, weak tableView] in
                guard let self, let tableView, self.settledKey == key,
                      self.pendingAutoCenter, !self.userInteractedSinceTrigger,
                      tableView.window != nil else { return }
                tableView.scrollToRow(at: indexPath, at: .middle, animated: false)
                self.updateEdgeTarget()
                self.scheduleCurrentRowFrameReportIfNeeded()
            }
            deferredCenter = verify
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: verify)
        }

        private func scheduleCurrentRowFrameReportIfNeeded() {
            #if DEBUG
            guard parent.onCurrentRowFrameChange != nil, !pendingFrameReport else { return }
            pendingFrameReport = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.pendingFrameReport = false
                guard let onFrameChange = self.parent.onCurrentRowFrameChange else { return }
                let nextFrame = self.computeCurrentRowFrameInWindow()
                if self.reportedCurrentRowFrame != nextFrame {
                    self.reportedCurrentRowFrame = nextFrame
                    onFrameChange(nextFrame)
                }
            }
            #endif
        }

        #if DEBUG
        private func computeCurrentRowFrameInWindow() -> CGRect? {
            guard let tableView,
                  let window = tableView.window,
                  parent.isVisible,
                  let targetID = parent.resolvedCurrentChapterID,
                  let displayRow = parent.rows.firstIndex(where: { $0.id == targetID }) else {
                return nil
            }
            let indexPath = IndexPath(row: displayRow, section: 0)
            guard tableView.indexPathsForVisibleRows?.contains(indexPath) == true else {
                return nil
            }
            tableView.layoutIfNeeded()
            let rowRect = tableView.rectForRow(at: indexPath)
            guard !rowRect.isEmpty else { return nil }
            return tableView.convert(rowRect, to: window)
        }
        #endif

        func scrollToTop(animated: Bool) { scrollToEdge(bottom: false, animated: animated) }
        func scrollToBottom(animated: Bool) { scrollToEdge(bottom: true, animated: animated) }

        private func scrollToEdge(bottom: Bool, animated: Bool) {
            stopEdgeScroll()
            guard let tableView, !parent.rows.isEmpty else { return }
            userInteractedSinceTrigger = true
            pendingAutoCenter = false
            tableView.setContentOffset(tableView.contentOffset, animated: false)
            edgeScrollToBottom = bottom
            if !animated || UIAccessibility.isReduceMotionEnabled {
                finishEdgeScroll(in: tableView)
                return
            }
            edgeScrollStartY = tableView.contentOffset.y
            edgeScrollStart = CACurrentMediaTime()
            let link = CADisplayLink(target: self, selector: #selector(stepEdgeScroll))
            edgeScrollLink = link
            link.add(to: .main, forMode: .common)
            publishEdgeTarget(bottom)
        }

        @objc private func stepEdgeScroll() {
            guard let tableView, !parent.rows.isEmpty, tableView.window != nil else {
                stopEdgeScroll()
                return
            }
            let progress = CGFloat(min((CACurrentMediaTime() - edgeScrollStart) / 0.35, 1))
            if progress >= 1 {
                finishEdgeScroll(in: tableView)
                return
            }
            let top = -tableView.adjustedContentInset.top
            let bottom = max(top, tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height)
            let target = edgeScrollToBottom ? bottom : top
            let y = edgeScrollStartY + (target - edgeScrollStartY) * progress * (2 - progress)
            tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: y), animated: false)
        }

        private func finishEdgeScroll(in tableView: UITableView) {
            stopEdgeScroll()
            let row = edgeScrollToBottom ? parent.rows.count - 1 : 0
            tableView.scrollToRow(at: IndexPath(row: row, section: 0), at: edgeScrollToBottom ? .bottom : .top, animated: false)
            tableView.layoutIfNeeded()
            let top = -tableView.adjustedContentInset.top
            let bottom = max(top, tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height)
            tableView.setContentOffset(CGPoint(x: tableView.contentOffset.x, y: edgeScrollToBottom ? bottom : top), animated: false)
            updateEdgeTarget()
        }

        func stopEdgeScroll() {
            edgeScrollLink?.invalidate()
            edgeScrollLink = nil
        }

        private func updateEdgeTarget(isUserScrolling: Bool? = nil) {
            guard let tableView, edgeScrollLink == nil else { return }
            let top = -tableView.adjustedContentInset.top
            let bottom = max(top, tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height)
            edgeTarget.update(
                offset: tableView.contentOffset.y, top: top, bottom: bottom,
                isUserScrolling: isUserScrolling ?? (tableView.isDragging || tableView.isDecelerating)
            )
            publishEdgeTarget(edgeTarget.goesToTop)
        }

        private func publishEdgeTarget(_ goesToTop: Bool) {
            guard reportedEdgeTarget != goesToTop else { return }
            reportedEdgeTarget = goesToTop
            DispatchQueue.main.async { [weak self] in
                guard let self, self.reportedEdgeTarget == goesToTop else { return }
                self.parent.onEdgeTargetChange(goesToTop)
            }
        }

        // MARK: - UITableViewDataSource

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            parent.rows.count
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            let identifier: String = {
                if parent.usesPaperRows { return CatalogDengxiaChapterCell.reuseIdentifier }
                if parent.isInk { return CatalogInkChapterCell.reuseIdentifier }
                return CatalogClassicChapterCell.reuseIdentifier
            }()
            let cell = tableView.dequeueReusableCell(withIdentifier: identifier, for: indexPath)
            configure(cell: cell, at: indexPath)
            return cell
        }

        private func configure(cell: UITableViewCell, at indexPath: IndexPath) {
            guard parent.rows.indices.contains(indexPath.row) else { return }
            let row = parent.rows[indexPath.row]
            let chapter = parent.chapters[row.offset]
            let isCurrent = row.id == parent.resolvedCurrentChapterID
            let isCached = parent.cachedChapterIDs.contains(row.id)
            let isRead = parent.currentIndex.map { chapter.index < $0 } ?? false
            let title = displayTitle(for: row, chapter: chapter)

            if let dengxiaCell = cell as? CatalogDengxiaChapterCell {
                dengxiaCell.configure(
                    chapter: chapter,
                    title: title,
                    isCurrent: isCurrent,
                    isCached: isCached,
                    dynamicTypeSize: dynamicTypeSize
                )
            } else if let inkCell = cell as? CatalogInkChapterCell {
                inkCell.configure(
                    chapter: chapter,
                    title: title,
                    isCurrent: isCurrent,
                    isCached: isCached,
                    hasVolumes: parent.hasVolumes,
                    dynamicTypeSize: dynamicTypeSize
                )
            } else if let classicCell = cell as? CatalogClassicChapterCell {
                let textColor: UIColor = {
                    if isCurrent { return UIColor(parent.accentColor) }
                    if chapter.isVolume || isRead { return AppSkinPalette.active.ui(.labelText) }
                    if isCached { return UIColor(parent.accentColor.opacity(0.55)) }
                    return AppSkinPalette.active.ui(.secondaryLabelText).withAlphaComponent(0.8)
                }()
                classicCell.tintColor = UIColor(parent.accentColor)
                classicCell.configure(
                    chapter: chapter,
                    numberText: chapter.isVolume ? "卷" : "\(chapter.index + 1).",
                    title: title,
                    isCurrent: isCurrent,
                    isCached: isCached,
                    textColor: textColor,
                    dynamicTypeSize: dynamicTypeSize
                )
            }
            let metadata = [chapter.updateTime, isCached ? String(localized: "已缓存") : nil].compactMap { $0 }
            cell.accessibilityValue = chapter.isVolume || metadata.isEmpty ? nil : metadata.joined(separator: "，")
        }

        // MARK: - UITableViewDelegate

        func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
            if parent.isInk || parent.usesPaperRows {
                return UITableView.automaticDimension
            }
            return 46
        }

        func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
            guard parent.rows.indices.contains(indexPath.row) else { return nil }
            let row = parent.rows[indexPath.row]
            return parent.chapters[row.offset].isVolume ? nil : indexPath
        }

        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: true)
            guard parent.rows.indices.contains(indexPath.row) else { return }
            let row = parent.rows[indexPath.row]
            let chapter = parent.chapters[row.offset]
            guard !chapter.isVolume else { return }
            parent.onSelectChapter(chapter)
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            stopEdgeScroll()
            userInteractedSinceTrigger = true
            pendingAutoCenter = false
            updateEdgeTarget(isUserScrolling: false)
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            updateEdgeTarget()
            scheduleCurrentRowFrameReportIfNeeded()
        }
    }
}

/// Wrapper view notifying the coordinator when UIKit finishes sizing or moving the table into a window,
/// including after SwiftUI slide transitions settle.
final class CatalogTableContainerView: UIView {
    let tableView = UITableView(frame: .zero, style: .plain)
    var onLayout: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        tableView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tableView)
        NSLayoutConstraint.activate([
            tableView.topAnchor.constraint(equalTo: topAnchor),
            tableView.leadingAnchor.constraint(equalTo: leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil {
            onLayout?()
        }
    }

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        onLayout?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard window != nil, bounds.width > 1, bounds.height > 1 else { return }
        tableView.layoutIfNeeded()
        onLayout?()
    }
}

private func makeReadableWidthContainer(in contentView: UIView) -> UIView {
    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(container)

    let preferredWidth = container.widthAnchor.constraint(equalToConstant: AppWideLayout.readableWidth)
    preferredWidth.priority = .defaultHigh

    NSLayoutConstraint.activate([
        container.topAnchor.constraint(equalTo: contentView.topAnchor),
        container.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        container.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
        container.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor),
        container.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor),
        preferredWidth
    ])
    return container
}

/// The text stays legible beside a long title and is announced once via the cell's accessibility value.
private func makeCatalogCacheLabel() -> UILabel {
    let label = UILabel()
    label.text = String(localized: "已缓存")
    label.font = UIFont.preferredFont(forTextStyle: .caption1)
    label.adjustsFontForContentSizeCategory = true
    label.isAccessibilityElement = false
    label.setContentHuggingPriority(.required, for: .horizontal)
    label.setContentCompressionResistancePriority(.required, for: .horizontal)
    return label
}

private final class CatalogChapterUpdateTimeLabel: UILabel {
    init() {
        super.init(frame: .zero)
        font = .preferredFont(forTextStyle: .caption2)
        adjustsFontForContentSizeCategory = true
        numberOfLines = 1
        lineBreakMode = .byTruncatingTail
        textAlignment = .right
        isAccessibilityElement = false
        setContentHuggingPriority(.required, for: .horizontal)
        // Bound long source strings so the title and other row indicators
        // still have room at narrow widths.
        let maximumWidth = widthAnchor.constraint(lessThanOrEqualToConstant: 112)
        maximumWidth.priority = .defaultHigh
        maximumWidth.isActive = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(_ chapter: ChapterItem, color: UIColor) {
        text = chapter.isVolume ? nil : chapter.updateTime
        isHidden = text?.isEmpty != false
        textColor = color
    }
}

final class CatalogClassicChapterCell: UITableViewCell {
    static let reuseIdentifier = "CatalogClassicChapterCell"

    private let cacheLabel = makeCatalogCacheLabel()
    private let updateTimeLabel = CatalogChapterUpdateTimeLabel()
    private let numberLabel = UILabel()
    private let titleLabel = UILabel()
    private let dividerView = UIView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let canvas = AppSkinPalette.active.ui(.pageCanvas)
        backgroundColor = canvas
        contentView.backgroundColor = canvas

        let container = makeReadableWidthContainer(in: contentView)

        numberLabel.translatesAutoresizingMaskIntoConstraints = false
        numberLabel.setContentHuggingPriority(.required, for: .horizontal)
        numberLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail

        dividerView.translatesAutoresizingMaskIntoConstraints = false
        dividerView.backgroundColor = .separator

        let stack = UIStackView(arrangedSubviews: [numberLabel, titleLabel, updateTimeLabel, cacheLabel])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.alignment = .center
        stack.spacing = AppSpacing.xSmall

        container.addSubview(stack)
        container.addSubview(dividerView)

        let dividerHeight = 1.0 / max(1.0, UIScreen.main.scale)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: AppSpacing.standard),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -AppSpacing.standard),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.bottomAnchor.constraint(equalTo: dividerView.topAnchor),
            dividerView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: AppSpacing.standard),
            dividerView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            dividerView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            dividerView.heightAnchor.constraint(equalToConstant: dividerHeight)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        chapter: ChapterItem,
        numberText: String,
        title: String,
        isCurrent: Bool,
        isCached: Bool,
        textColor: UIColor,
        dynamicTypeSize: DynamicTypeSize
    ) {
        let canvas = AppSkinPalette.active.ui(.pageCanvas)
        backgroundColor = canvas
        contentView.backgroundColor = canvas

        let fontSize = AppScaledFont.scaledSize(15, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .regular)
        numberLabel.font = font
        numberLabel.textColor = textColor
        numberLabel.text = numberText

        titleLabel.font = font
        titleLabel.textColor = textColor
        titleLabel.text = title
        cacheLabel.isHidden = chapter.isVolume || !isCached
        cacheLabel.textColor = tintColor
        updateTimeLabel.configure(chapter, color: .secondaryLabel)

        selectionStyle = chapter.isVolume ? .none : .default
        isAccessibilityElement = true
        accessibilityElementsHidden = false
        if chapter.isVolume {
            accessibilityIdentifier = nil
            accessibilityTraits = .header
            accessibilityLabel = "\(numberText) \(title)"
        } else {
            accessibilityIdentifier = "chapter.row.\(chapter.index)"
            accessibilityTraits = isCurrent ? [.button, .selected] : [.button]
            accessibilityLabel = "\(numberText) \(title)"
        }
    }
}

final class CatalogInkChapterCell: UITableViewCell {
    static let reuseIdentifier = "CatalogInkChapterCell"

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let cacheLabel = makeCatalogCacheLabel()
    private let updateTimeLabel = CatalogChapterUpdateTimeLabel()
    private let indexLabel = UILabel()
    private let hairlineView = UIView()
    private let rowStack: UIStackView
    private var rowLeadingConstraint: NSLayoutConstraint?
    private var hairlineLeadingConstraint: NSLayoutConstraint?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        let stack = UIStackView()
        self.rowStack = stack
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let canvas = InkPaper.uiCanvas
        backgroundColor = canvas
        contentView.backgroundColor = canvas

        let container = makeReadableWidthContainer(in: contentView)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.contentMode = .scaleAspectFit
        iconView.setContentHuggingPriority(.required, for: .horizontal)
        iconView.setContentCompressionResistancePriority(.required, for: .horizontal)

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textAlignment = .left

        indexLabel.translatesAutoresizingMaskIntoConstraints = false
        indexLabel.setContentHuggingPriority(.required, for: .horizontal)
        indexLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        hairlineView.translatesAutoresizingMaskIntoConstraints = false
        hairlineView.backgroundColor = InkPaper.uiHairline

        let trailingGroup = UIStackView(arrangedSubviews: [updateTimeLabel, cacheLabel, indexLabel])
        trailingGroup.translatesAutoresizingMaskIntoConstraints = false
        trailingGroup.axis = .horizontal
        trailingGroup.alignment = .center
        trailingGroup.spacing = 8
        trailingGroup.setContentHuggingPriority(.required, for: .horizontal)
        trailingGroup.setContentCompressionResistancePriority(.required, for: .horizontal)

        rowStack.addArrangedSubview(iconView)
        rowStack.addArrangedSubview(titleLabel)
        rowStack.addArrangedSubview(trailingGroup)
        rowStack.translatesAutoresizingMaskIntoConstraints = false
        rowStack.axis = .horizontal
        rowStack.alignment = .center
        rowStack.spacing = 8

        container.addSubview(rowStack)
        container.addSubview(hairlineView)

        let minHeight = container.heightAnchor.constraint(greaterThanOrEqualToConstant: 56.5)
        minHeight.priority = .defaultHigh

        let leading = rowStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 22)
        let lineLeading = hairlineView.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 22)
        rowLeadingConstraint = leading
        hairlineLeadingConstraint = lineLeading

        NSLayoutConstraint.activate([
            leading,
            rowStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -22),
            rowStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
            rowStack.bottomAnchor.constraint(equalTo: hairlineView.topAnchor, constant: -6),
            minHeight,
            lineLeading,
            hairlineView.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -22),
            hairlineView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            hairlineView.heightAnchor.constraint(equalToConstant: 0.5)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        chapter: ChapterItem,
        title: String,
        isCurrent: Bool,
        isCached: Bool,
        hasVolumes: Bool,
        dynamicTypeSize: DynamicTypeSize
    ) {
        let canvas = InkPaper.uiCanvas
        backgroundColor = canvas
        contentView.backgroundColor = canvas
        hairlineView.backgroundColor = InkPaper.uiHairline

        updateTimeLabel.configure(chapter, color: InkPaper.uiInkSecondary)
        let indent: CGFloat = chapter.isVolume ? 0 : (hasVolumes ? 16 : 0)
        rowStack.spacing = chapter.isVolume ? 6 : 8
        rowLeadingConstraint?.constant = 22 + indent
        hairlineLeadingConstraint?.constant = 22 + indent

        let titleSize = AppScaledFont.scaledSize(16, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
        let indexSize = AppScaledFont.scaledSize(13, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
        let indexFont = UIFont.monospacedDigitSystemFont(ofSize: indexSize, weight: .regular)
        indexLabel.font = indexFont
        indexLabel.text = "\(chapter.index + 1)"

        if chapter.isVolume {
            let chevronSize = AppScaledFont.scaledSize(11, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
            iconView.isHidden = false
            iconView.image = UIImage(
                systemName: "chevron.down",
                withConfiguration: UIImage.SymbolConfiguration(pointSize: chevronSize, weight: .bold)
            )
            iconView.tintColor = InkPaper.uiInkTertiary

            titleLabel.font = UIFont.systemFont(ofSize: titleSize, weight: .semibold)
            titleLabel.textColor = InkPaper.uiInk
            titleLabel.text = title

            cacheLabel.isHidden = true
            indexLabel.textColor = InkPaper.uiInkTertiary
            selectionStyle = .none

            isAccessibilityElement = true
            accessibilityElementsHidden = false
            accessibilityIdentifier = nil
            accessibilityTraits = .header
            accessibilityLabel = title
        } else {
            let bookSize = AppScaledFont.scaledSize(15, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
            iconView.isHidden = !isCurrent
            if isCurrent {
                iconView.image = UIImage(
                    systemName: "book",
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: bookSize, weight: .semibold)
                )
                iconView.tintColor = InkPaper.uiAccent
            } else {
                iconView.image = nil
            }

            titleLabel.font = UIFont.systemFont(ofSize: titleSize, weight: isCurrent ? .semibold : .regular)
            titleLabel.textColor = isCurrent ? InkPaper.uiAccent : InkPaper.uiInk
            titleLabel.text = title

            cacheLabel.isHidden = !isCached
            cacheLabel.textColor = InkPaper.uiAccent

            indexLabel.textColor = isCurrent ? InkPaper.uiAccent : InkPaper.uiInkTertiary
            selectionStyle = .default

            isAccessibilityElement = true
            accessibilityElementsHidden = false
            accessibilityIdentifier = "chapter.row.\(chapter.index)"
            accessibilityTraits = isCurrent ? [.button, .selected] : [.button]
            accessibilityLabel = "\(chapter.index + 1), \(title)"
        }
    }
}

final class CatalogDengxiaChapterCell: UITableViewCell {
    static let reuseIdentifier = "CatalogDengxiaChapterCell"

    private let volumeContainer = UIView()
    private let volumeLabel = UILabel()
    private let chapterContainer = UIView()
    private let accentStripe = UIView()
    private let indexLabel = UILabel()
    private let titleLabel = UILabel()
    private let statusLabel = UILabel()
    private let cacheLabel = makeCatalogCacheLabel()
    private let updateTimeLabel = CatalogChapterUpdateTimeLabel()
    private let hairlineView = UIView()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        let canvas = InkPaper.uiCanvas
        backgroundColor = canvas
        contentView.backgroundColor = canvas

        let container = makeReadableWidthContainer(in: contentView)

        volumeContainer.translatesAutoresizingMaskIntoConstraints = false
        volumeLabel.translatesAutoresizingMaskIntoConstraints = false
        volumeLabel.numberOfLines = 1
        volumeLabel.lineBreakMode = .byTruncatingTail
        volumeContainer.addSubview(volumeLabel)
        NSLayoutConstraint.activate([
            volumeLabel.topAnchor.constraint(equalTo: volumeContainer.topAnchor, constant: 22),
            volumeLabel.bottomAnchor.constraint(equalTo: volumeContainer.bottomAnchor, constant: -8),
            volumeLabel.leadingAnchor.constraint(equalTo: volumeContainer.leadingAnchor, constant: Dengxia.gutter),
            volumeLabel.trailingAnchor.constraint(equalTo: volumeContainer.trailingAnchor, constant: -Dengxia.gutter)
        ])

        chapterContainer.translatesAutoresizingMaskIntoConstraints = false

        accentStripe.translatesAutoresizingMaskIntoConstraints = false
        accentStripe.backgroundColor = InkPaper.uiAccent

        indexLabel.translatesAutoresizingMaskIntoConstraints = false
        indexLabel.textAlignment = .left

        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.numberOfLines = 2
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.textAlignment = .left

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.text = "在读"
        statusLabel.setContentHuggingPriority(.required, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let trailingGroup = UIStackView(arrangedSubviews: [updateTimeLabel, statusLabel, cacheLabel])
        trailingGroup.spacing = 8
        trailingGroup.translatesAutoresizingMaskIntoConstraints = false
        trailingGroup.axis = .horizontal
        trailingGroup.alignment = .center
        trailingGroup.setContentHuggingPriority(.required, for: .horizontal)
        trailingGroup.setContentCompressionResistancePriority(.required, for: .horizontal)

        hairlineView.translatesAutoresizingMaskIntoConstraints = false
        hairlineView.backgroundColor = InkPaper.uiHairline

        let minChapterHeight = chapterContainer.heightAnchor.constraint(greaterThanOrEqualToConstant: 50)
        minChapterHeight.priority = .defaultHigh

        chapterContainer.addSubview(accentStripe)
        chapterContainer.addSubview(indexLabel)
        chapterContainer.addSubview(titleLabel)
        chapterContainer.addSubview(trailingGroup)
        chapterContainer.addSubview(hairlineView)

        NSLayoutConstraint.activate([
            accentStripe.leadingAnchor.constraint(equalTo: chapterContainer.leadingAnchor),
            accentStripe.topAnchor.constraint(equalTo: chapterContainer.topAnchor, constant: 12),
            accentStripe.bottomAnchor.constraint(equalTo: chapterContainer.bottomAnchor, constant: -12),
            accentStripe.widthAnchor.constraint(equalToConstant: 2),

            indexLabel.leadingAnchor.constraint(equalTo: chapterContainer.leadingAnchor, constant: Dengxia.gutter),
            indexLabel.widthAnchor.constraint(equalToConstant: 44),
            indexLabel.firstBaselineAnchor.constraint(equalTo: titleLabel.firstBaselineAnchor),

            titleLabel.leadingAnchor.constraint(equalTo: indexLabel.trailingAnchor),
            titleLabel.topAnchor.constraint(equalTo: chapterContainer.topAnchor, constant: 12),
            titleLabel.bottomAnchor.constraint(equalTo: hairlineView.topAnchor, constant: -12),

            trailingGroup.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 10),
            trailingGroup.trailingAnchor.constraint(equalTo: chapterContainer.trailingAnchor, constant: -Dengxia.gutter),
            trailingGroup.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),

            hairlineView.leadingAnchor.constraint(equalTo: chapterContainer.leadingAnchor, constant: Dengxia.gutter + 44),
            hairlineView.trailingAnchor.constraint(equalTo: chapterContainer.trailingAnchor, constant: -Dengxia.gutter),
            hairlineView.bottomAnchor.constraint(equalTo: chapterContainer.bottomAnchor),
            hairlineView.heightAnchor.constraint(equalToConstant: 0.5),
            minChapterHeight
        ])

        let rootStack = UIStackView(arrangedSubviews: [volumeContainer, chapterContainer])
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        rootStack.axis = .vertical
        container.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: container.topAnchor),
            rootStack.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            rootStack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            rootStack.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        chapter: ChapterItem,
        title: String,
        isCurrent: Bool,
        isCached: Bool,
        dynamicTypeSize: DynamicTypeSize
    ) {
        let canvas = InkPaper.uiCanvas
        backgroundColor = canvas
        contentView.backgroundColor = canvas
        hairlineView.backgroundColor = InkPaper.uiHairline

        updateTimeLabel.configure(chapter, color: InkPaper.uiInkSecondary)
        if chapter.isVolume {
            volumeContainer.isHidden = false
            chapterContainer.isHidden = true

            let volumeSize = AppScaledFont.scaledSize(12, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: volumeSize, weight: .medium),
                .foregroundColor: InkPaper.uiInkSecondary,
                .kern: 1.2
            ]
            volumeLabel.attributedText = NSAttributedString(string: title, attributes: attrs)
            selectionStyle = .none

            isAccessibilityElement = true
            accessibilityElementsHidden = false
            accessibilityIdentifier = nil
            accessibilityTraits = .header
            accessibilityLabel = title
        } else {
            volumeContainer.isHidden = true
            chapterContainer.isHidden = false

            let indexSize = AppScaledFont.scaledSize(12, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
            indexLabel.font = UIFont.monospacedDigitSystemFont(ofSize: indexSize, weight: .regular)
            indexLabel.textColor = isCurrent ? InkPaper.uiAccent : InkPaper.uiInkTertiary
            indexLabel.text = "\(chapter.index + 1)"

            let titleSize = AppScaledFont.scaledSize(16, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
            if let serifName = DengxiaSerif.installedName(bold: isCurrent),
               let serifFont = UIFont(name: serifName, size: titleSize) {
                titleLabel.font = serifFont
            } else {
                titleLabel.font = UIFont.systemFont(ofSize: titleSize, weight: isCurrent ? .semibold : .regular)
            }
            titleLabel.textColor = isCurrent ? InkPaper.uiAccent : InkPaper.uiInk
            titleLabel.text = title

            accentStripe.isHidden = !isCurrent
            accentStripe.backgroundColor = InkPaper.uiAccent

            statusLabel.isHidden = !isCurrent
            let statusSize = AppScaledFont.scaledSize(12, dynamicTypeSize: dynamicTypeSize, cap: AppScaledFont.contentCap)
            statusLabel.font = UIFont.systemFont(ofSize: statusSize, weight: .regular)
            statusLabel.textColor = InkPaper.uiAccent

            cacheLabel.isHidden = !isCached
            cacheLabel.textColor = InkPaper.uiAccent

            selectionStyle = .default
            isAccessibilityElement = true
            accessibilityElementsHidden = false
            accessibilityIdentifier = "chapter.row.\(chapter.index)"
            accessibilityTraits = isCurrent ? [.button, .selected] : [.button]
            accessibilityLabel = isCurrent ? "\(chapter.index + 1), \(title), 在读" : "\(chapter.index + 1), \(title)"
        }
    }
}
