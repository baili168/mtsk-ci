//
//  SiteManagerTableView.swift
//  mtsk
//
//  1:1 Replica of Xiangse (Tg@TrollstoreKios) ConfigSourceModelListCon UITableView.
//

import UIKit
import SwiftUI

/// 新版列表的尺寸（经典保持 44 / 28 不变）。
enum SiteManagerTableMetrics {
    static let inkRowHeight: CGFloat = 50
    static let inkHeaderHeight: CGFloat = 34

    static func rowHeight(ink: Bool) -> CGFloat { ink ? inkRowHeight : 44 }
    static func headerHeight(ink: Bool) -> CGFloat { ink ? inkHeaderHeight : 28 }
    static func titleSize(ink: Bool) -> CGFloat { ink ? 15.5 : 15 }
}

struct SiteManagerTableView: UIViewRepresentable {
    let sections: [SiteManagerSectionModel]
    let isEditingList: Bool
    let selectedSourceIDs: Set<String>
    let pinnedTopIDs: Set<String>
    /// 日常搜索连续失败的书源，启用中的行在标题后标「搜索屡次失败」。
    var searchFailingAliases: Set<String> = []
    var sourceSubscriptionCounts: [String: Int] = [:]
    let subscribedAliases: Set<String>
    let bottomPadding: CGFloat

    let onTap: (SourceSummary) -> Void
    var onToggleEnabled: ((SourceSummary) -> Void)? = nil
    let onLongPress: (SourceSummary) -> Void
    let onManage: (SourceSummary) -> Void
    let onTogglePin: (SourceSummary) -> Void
    let onDelete: (SourceSummary) -> Void
    let onShare: (SourceSummary) -> Void
    let onUpdate: (SourceSummary) -> Void
    let onToggleSelection: (SourceSummary) -> Void
    /// true = 向下滚（隐藏过滤栏），false = 向上滚（重新显示）。
    var onScrollDirectionChange: ((Bool) -> Void)? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITableView {
        let ink = AppSkinLayout.active.siteManager.isInk
        let tableView = UITableView(frame: .zero, style: .plain)
        tableView.backgroundColor = ink ? InkPaper.uiCanvas : .systemGroupedBackground
        tableView.separatorStyle = .singleLine
        if ink {
            // 纸墨的分隔线比系统的淡得多，行也高一点，整页看起来是一张纸。
            tableView.separatorColor = InkPaper.uiHairline
        }
        tableView.separatorInset = UIEdgeInsets(top: 0, left: 16, bottom: 0, right: 0)
        tableView.rowHeight = SiteManagerTableMetrics.rowHeight(ink: ink)
        tableView.estimatedRowHeight = tableView.rowHeight
        tableView.sectionHeaderHeight = SiteManagerTableMetrics.headerHeight(ink: ink)
        tableView.estimatedSectionHeaderHeight = tableView.sectionHeaderHeight
        tableView.sectionFooterHeight = 0
        tableView.estimatedSectionFooterHeight = 0
        tableView.sectionIndexColor = ink ? InkPaper.uiInkSecondary : .secondaryLabel
        tableView.sectionIndexBackgroundColor = .clear
        tableView.sectionIndexTrackingBackgroundColor = .clear
        tableView.showsVerticalScrollIndicator = false
        tableView.keyboardDismissMode = .onDrag

        tableView.register(SiteSourceCell.self, forCellReuseIdentifier: SiteSourceCell.reuseID)
        tableView.register(SiteSectionHeaderView.self, forHeaderFooterViewReuseIdentifier: SiteSectionHeaderView.reuseID)

        tableView.dataSource = context.coordinator
        tableView.delegate = context.coordinator

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.4
        tableView.addGestureRecognizer(longPress)

        return tableView
    }

    func updateUIView(_ tableView: UITableView, context: Context) {
        context.coordinator.parent = self
        tableView.contentInset.bottom = bottomPadding
        tableView.verticalScrollIndicatorInsets.bottom = bottomPadding
        let snapshot = RenderSnapshot(self)
        if context.coordinator.renderSnapshot != snapshot {
            let previous = context.coordinator.renderSnapshot
            context.coordinator.renderSnapshot = snapshot
            if let previous, previous.editing == snapshot.editing,
               previous.selected == snapshot.selected,
               previous.sections.map({ $0.rows.map(\.id) }) == snapshot.sections.map({ $0.rows.map(\.id) }) {
                let changed = snapshot.sections.enumerated().flatMap { section, value in
                    value.rows.enumerated().compactMap { row, value in
                        previous.sections[section].rows[row] == value ? nil : IndexPath(row: row, section: section)
                    }
                }
                if !changed.isEmpty { tableView.reloadRows(at: changed, with: .none) }
            } else {
                tableView.reloadData()
            }
        }
    }

    /// Compare only what the table displays; source scripts and JSON can be
    /// large and changes to other page state do not require reloading cells.
    fileprivate struct RenderSnapshot: Equatable {
        struct Row: Equatable {
            let id: String
            let title: String
            let enabled: Bool
            let searchFailing: Bool
            let subscribed: Bool
            let sourceSubscriptionCount: Int
            let format: SourceFormat
        }
        struct Section: Equatable {
            let title: String
            let rows: [Row]
        }
        let sections: [Section]
        let editing: Bool
        let selected: Set<String>

        init(_ view: SiteManagerTableView) {
            sections = view.sections.map { section in
                Section(title: section.title, rows: section.sources.map { source in
                    Row(id: source.id, title: SiteManagerFormatter.formatSiteTitle(for: source),
                        enabled: source.isEnabled,
                        searchFailing: view.searchFailingAliases.contains(source.alias),
                        subscribed: view.subscribedAliases.contains(source.alias),
                        sourceSubscriptionCount: view.sourceSubscriptionCounts[source.alias] ?? 0,
                        format: source.format)
                })
            }
            editing = view.isEditingList
            selected = view.selectedSourceIDs
        }
    }

    final class Coordinator: NSObject, UITableViewDataSource, UITableViewDelegate {
        var parent: SiteManagerTableView
        fileprivate var renderSnapshot: RenderSnapshot?
        private var lastScrollOffset: CGFloat = 0

        init(_ parent: SiteManagerTableView) {
            self.parent = parent
            super.init()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            let offset = scrollView.contentOffset.y
            guard offset > 0 else {
                lastScrollOffset = offset
                parent.onScrollDirectionChange?(false)
                return
            }
            if offset > lastScrollOffset + 8 {
                lastScrollOffset = offset
                parent.onScrollDirectionChange?(true)
            } else if offset < lastScrollOffset - 8 {
                lastScrollOffset = offset
                parent.onScrollDirectionChange?(false)
            }
        }

        /// 索引字母与分组是按**位置**对应的：0=TOP，1=文本，2=图片，3=音频，4=视频。
        private static let sectionIndexLetters = ["Top", "文", "图", "音", "视"]

        /// 只保留有内容的分组。空分组连表头都不画了，索引里再留着就是一个点下去没反应的字母
        /// （86 个源里没有音频和视频源时，`音` / `视` 就是这种）。
        private var visibleIndexEntries: [(letter: String, section: Int)] {
            Self.sectionIndexLetters.enumerated().compactMap { section, letter in
                guard section < parent.sections.count,
                      !parent.sections[section].sources.isEmpty else { return nil }
                return (letter, section)
            }
        }

        /// 字母之间插一根分隔条，和香色的索引栏形态一致。
        private var indexTitles: [String] {
            var titles: [String] = []
            for (offset, entry) in visibleIndexEntries.enumerated() {
                if offset > 0 { titles.append("|") }
                titles.append(entry.letter)
            }
            return titles
        }

        // MARK: - UITableViewDataSource

        func numberOfSections(in tableView: UITableView) -> Int {
            parent.sections.count
        }

        func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
            guard section < parent.sections.count else { return 0 }
            return parent.sections[section].sources.count
        }

        func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: SiteSourceCell.reuseID,
                for: indexPath
            ) as? SiteSourceCell else {
                return UITableViewCell()
            }

            let source = parent.sections[indexPath.section].sources[indexPath.row]
            let isSelected = parent.selectedSourceIDs.contains(source.id)
            cell.configure(
                with: source,
                isEditing: parent.isEditingList,
                isSelected: isSelected,
                isSearchFailing: parent.searchFailingAliases.contains(source.alias),
                subscribed: parent.subscribedAliases.contains(source.alias),
                sourceSubscriptionCount: parent.sourceSubscriptionCounts[source.alias] ?? 0
            )
            let toggle = UISwitch()
            toggle.isOn = source.isEnabled
            toggle.accessibilityLabel = "启用\(source.name)"
            toggle.addAction(UIAction { [weak self] _ in
                self?.parent.onToggleEnabled?(source)
            }, for: .valueChanged)
            cell.accessoryView = parent.isEditingList || parent.onToggleEnabled == nil ? nil : toggle
            return cell
        }

        // MARK: - Section Headers

        func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
            guard section < parent.sections.count else { return nil }
            // 分组固定是 5 个（TOP / 文本 / 图片 / 音频 / 视频），右侧索引条按**位置**跳转，
            // 所以空分组不能从数组里删掉，只能不画表头——否则会出现一个底下没有任何行的
            // 孤立标题（实测：86 个源里没有音频和视频源，顶部和底部各留一截空标题）。
            guard !parent.sections[section].sources.isEmpty else { return nil }
            let title = parent.sections[section].title
            guard let header = tableView.dequeueReusableHeaderFooterView(
                withIdentifier: SiteSectionHeaderView.reuseID
            ) as? SiteSectionHeaderView else {
                return nil
            }
            header.configure(title: title)
            return header
        }

        func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
            guard section < parent.sections.count,
                  !parent.sections[section].sources.isEmpty else {
                // 0 会被 UITableView 当成「用默认高度」，要用这个值才真的收掉。
                return .leastNormalMagnitude
            }
            return SiteManagerTableMetrics.headerHeight(ink: AppSkinLayout.active.siteManager.isInk)
        }

        // MARK: - Section Index

        func sectionIndexTitles(for tableView: UITableView) -> [String]? {
            guard !parent.isEditingList else { return nil }
            // 只剩一个分组时索引栏没有导航意义，整条收掉。
            let titles = indexTitles
            return titles.count > 1 ? titles : nil
        }

        func tableView(_ tableView: UITableView, sectionForSectionIndexTitle title: String, at index: Int) -> Int {
            AppHaptics.selection()
            let entries = visibleIndexEntries
            guard !entries.isEmpty else { return 0 }
            if let match = entries.first(where: { $0.letter == title }) {
                return match.section
            }
            // `|` 是装饰：标题数组是「字母、分隔条、字母…」，第 index 项属于第 index/2 个字母。
            return entries[min(index / 2, entries.count - 1)].section
        }

        // MARK: - UITableViewDelegate

        func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
            tableView.deselectRow(at: indexPath, animated: true)
            guard indexPath.section < parent.sections.count,
                  indexPath.row < parent.sections[indexPath.section].sources.count else { return }
            let source = parent.sections[indexPath.section].sources[indexPath.row]

            if parent.isEditingList {
                parent.onToggleSelection(source)
            } else {
                parent.onTap(source)
            }
        }

        // MARK: - Trailing Swipe Actions

        func tableView(
            _ tableView: UITableView,
            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
        ) -> UISwipeActionsConfiguration? {
            if parent.isEditingList { return nil }
            guard indexPath.section < parent.sections.count,
                  indexPath.row < parent.sections[indexPath.section].sources.count else { return nil }
            let source = parent.sections[indexPath.section].sources[indexPath.row]
            let isPinned = parent.pinnedTopIDs.contains(source.id)
            let pin = UIContextualAction(style: .normal, title: isPinned ? "取消" : "置顶") { [weak self] _, _, completion in
                completion(true)
                self?.parent.onTogglePin(source)
            }
            pin.backgroundColor = .systemIndigo

            let manage = UIContextualAction(style: .normal, title: "管理") { [weak self] _, _, completion in
                completion(true)
                self?.parent.onManage(source)
            }
            manage.backgroundColor = .systemGray

            let shareAction = UIContextualAction(
                style: .normal,
                title: "分享"
            ) { [weak self] _, _, completion in
                self?.parent.onShare(source)
                completion(true)
            }
            shareAction.backgroundColor = AppRowActionColor.share

            let isSubscribed = parent.subscribedAliases.contains(source.alias)
            let actionTitle = isSubscribed ? "更新" : "绑定"
            let update = UIContextualAction(style: .normal, title: actionTitle) { [weak self] _, _, completion in
                completion(true)
                self?.parent.onUpdate(source)
            }
            update.backgroundColor = UIColor(AppPalette.selectionAccent)

            let delete = UIContextualAction(style: .destructive, title: "删除") { [weak self] _, _, completion in
                completion(true)
                self?.parent.onDelete(source)
            }

            // The array's first action sits nearest the trailing edge. UIKit has
            // no documented action-count cap; keep action titles short so
            // all five distinct operations fit a standard phone-width row.
            let config = UISwipeActionsConfiguration(actions: [delete, pin, manage, shareAction, update])
            config.performsFirstActionWithFullSwipe = false
            return config
        }

        // MARK: - Long Press to Select

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began else { return }
            guard let tableView = gesture.view as? UITableView else { return }
            let point = gesture.location(in: tableView)
            if let indexPath = tableView.indexPathForRow(at: point),
               indexPath.section < parent.sections.count,
               indexPath.row < parent.sections[indexPath.section].sources.count {
                let source = parent.sections[indexPath.section].sources[indexPath.row]
                parent.onLongPress(source)
            }
        }
    }
}

// MARK: - SiteSourceCell

private final class SiteSourceCell: UITableViewCell {
    static let reuseID = "SiteSourceCell"

    private let checkmarkImageView: UIImageView = {
        let iv = UIImageView()
        iv.translatesAutoresizingMaskIntoConstraints = false
        iv.contentMode = .scaleAspectFit
        iv.tintColor = UIColor(AppPalette.selectionAccent)
        return iv
    }()

    private let titleLabelView: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = UIFont.systemFont(ofSize: 15)
        label.lineBreakMode = .byTruncatingTail
        label.numberOfLines = 1
        return label
    }()

    /// 格式标签（香色 / 阅读 / JS），靠右；名字过长时先截名字。
    private let formatBadge: SiteFormatBadgeLabel = {
        let label = SiteFormatBadgeLabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = UIFont.systemFont(ofSize: 10.5, weight: .medium)
        label.textAlignment = .center
        label.layer.cornerRadius = 4
        label.layer.masksToBounds = true
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.setContentHuggingPriority(.required, for: .horizontal)
        return label
    }()

    private var checkmarkWidthConstraint: NSLayoutConstraint?
    private var checkmarkTrailingConstraint: NSLayoutConstraint?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        backgroundColor = AppSkinPalette.active.ui(.pageCanvas)
        contentView.backgroundColor = backgroundColor

        contentView.addSubview(checkmarkImageView)
        contentView.addSubview(titleLabelView)
        contentView.addSubview(formatBadge)
        titleLabelView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let widthC = checkmarkImageView.widthAnchor.constraint(equalToConstant: 0)
        let trailingC = titleLabelView.leadingAnchor.constraint(equalTo: checkmarkImageView.trailingAnchor, constant: 0)
        checkmarkWidthConstraint = widthC
        checkmarkTrailingConstraint = trailingC

        NSLayoutConstraint.activate([
            checkmarkImageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            checkmarkImageView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            checkmarkImageView.heightAnchor.constraint(equalToConstant: 22),
            widthC,

            trailingC,
            titleLabelView.trailingAnchor.constraint(lessThanOrEqualTo: formatBadge.leadingAnchor, constant: -8),
            titleLabelView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),

            formatBadge.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            formatBadge.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with source: SourceSummary, isEditing: Bool, isSelected: Bool, isSearchFailing: Bool = false,
                   subscribed: Bool = false, sourceSubscriptionCount: Int = 0) {
        let ink = AppSkinLayout.active.siteManager.isInk
        backgroundColor = ink ? InkPaper.uiCanvas : .systemBackground
        contentView.backgroundColor = backgroundColor
        titleLabelView.font = .systemFont(ofSize: SiteManagerTableMetrics.titleSize(ink: ink))
        accessibilityIdentifier = "source.manager.row.\(source.alias)"
        let baseTitle = SiteManagerFormatter.formatSiteTitle(for: source)
        titleLabelView.text = sourceSubscriptionCount > 1 ? "\(baseTitle)  \(sourceSubscriptionCount)源" : baseTitle
        if ink {
            titleLabelView.textColor = source.isEnabled ? InkPaper.uiInk : InkPaper.uiInkTertiary
        } else {
            titleLabelView.textColor = source.isEnabled ? .label : .secondaryLabel
        }
        // 禁用的源不参与搜索，标记对它没有意义。
        if isSearchFailing, source.isEnabled, let title = titleLabelView.text {
            let text = NSMutableAttributedString(string: title, attributes: [
                .font: titleLabelView.font as Any,
                .foregroundColor: titleLabelView.textColor as Any
            ])
            text.append(NSAttributedString(
                string: "  搜索屡次失败",
                attributes: [
                    .font: UIFont.systemFont(ofSize: 12),
                    .foregroundColor: ink ? InkPaper.uiInkTertiary : UIColor.tertiaryLabel
                ]
            ))
            titleLabelView.attributedText = text
        }

        configureFormatBadge(source.format, ink: ink, enabled: source.isEnabled)
        if subscribed {
            formatBadge.text = "↻ " + source.format.title
            formatBadge.accessibilityLabel = "\(source.format.title)书源，已绑定更新"
        }

        if isEditing {
            checkmarkWidthConstraint?.constant = 22
            checkmarkTrailingConstraint?.constant = 12
            checkmarkImageView.isHidden = false
            let config = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
            if isSelected {
                checkmarkImageView.image = UIImage(systemName: "checkmark.circle.fill", withConfiguration: config)
                checkmarkImageView.tintColor = UIColor(AppPalette.selectionAccent)
            } else {
                checkmarkImageView.image = UIImage(systemName: "circle", withConfiguration: config)
                checkmarkImageView.tintColor = ink ? InkPaper.uiInkTertiary : .systemGray3
            }
        } else {
            checkmarkWidthConstraint?.constant = 0
            checkmarkTrailingConstraint?.constant = 0
            checkmarkImageView.isHidden = true
            checkmarkImageView.image = nil
        }

        contentView.layoutIfNeeded()
    }
}

extension SiteSourceCell {
    /// 颜色只用皮肤的令牌：香色用品牌强调色，阅读用次要文字色，JS 用三级文字色；底色是同色 12%。
    /// 禁用的源整体减淡，与标题一致。
    fileprivate func configureFormatBadge(_ format: SourceFormat, ink: Bool, enabled: Bool) {
        let tint: UIColor
        switch format {
        case .xiangse: tint = ink ? InkPaper.uiAccent : UIColor(XiangseStyle.readerAccent)
        case .legado: tint = ink ? InkPaper.uiInkSecondary : .secondaryLabel
        case .js: tint = ink ? InkPaper.uiInkTertiary : .tertiaryLabel
        }
        formatBadge.text = format.title
        formatBadge.textColor = tint.withAlphaComponent(enabled ? 1 : 0.5)
        formatBadge.backgroundColor = tint.withAlphaComponent(enabled ? 0.12 : 0.06)
        formatBadge.accessibilityLabel = "\(format.title)书源"
    }
}

/// 带内边距的小标签。
private final class SiteFormatBadgeLabel: UILabel {
    private let insets = UIEdgeInsets(top: 2, left: 5, bottom: 2, right: 5)

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + insets.left + insets.right, height: size.height + insets.top + insets.bottom)
    }

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: insets))
    }
}

// MARK: - SiteSectionHeaderView

private final class SiteSectionHeaderView: UITableViewHeaderFooterView {
    static let reuseID = "SiteSectionHeaderView"

    private let titleLabelView: UILabel = {
        let label = UILabel()
        label.translatesAutoresizingMaskIntoConstraints = false
        let ink = AppSkinLayout.active.siteManager.isInk
        label.font = UIFont.systemFont(ofSize: 13, weight: ink ? .semibold : .regular)
        label.textColor = ink ? InkPaper.uiInkSecondary : .secondaryLabel
        return label
    }()

    /// 吸顶时 UITableView 会把表头宽度缩掉右侧索引条的位置，底色就在索引条下面断出一条白缝。
    /// 底色改由这个加宽的垫片画，往右多伸一段并关掉裁剪，吸顶和随滚两种状态下band 都是整宽的。
    private let bandView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        contentView.backgroundColor = .clear
        bandView.backgroundColor = AppSkinPalette.active.ui(.groupedCanvas)
        clipsToBounds = false
        contentView.clipsToBounds = false

        contentView.addSubview(bandView)
        contentView.addSubview(titleLabelView)
        NSLayoutConstraint.activate([
            bandView.topAnchor.constraint(equalTo: contentView.topAnchor),
            bandView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            bandView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            bandView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: 44),

            titleLabelView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 16),
            titleLabelView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -16),
            titleLabelView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String) {
        titleLabelView.text = title
    }
}
