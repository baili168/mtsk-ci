import UIKit

/// 选区与已有划线的浮窗菜单动作。
public enum ReaderSelectionMenuAction: Equatable {
    case readFromHere
    case copy
    case underline
    case share
    case writeNote
    case addBookmark
    case configureRole
    case lookupDictionary
    case updateAnnotationStyle(id: String, style: BookHighlightStyle, color: BookHighlightColor)
    case deleteAnnotation(id: String)
}

/// 纯几何布局计算：根据选区包围盒与安全区计算深色悬浮菜单的最佳坐标与箭头指向。
public struct ReaderSelectionMenuLayout: Equatable {
    public let frame: CGRect
    public let arrowPointsDown: Bool
    public let arrowCenterX: CGFloat

    public static let arrowHeight: CGFloat = 7
    public static let arrowWidth: CGFloat = 14
    public static let verticalGapAbove: CGFloat = 14
    public static let verticalGapBelow: CGFloat = 16
    public static let horizontalMargin: CGFloat = 12

    public static func compute(
        selectionRect: CGRect,
        menuSize: CGSize,
        containerBounds: CGRect,
        safeAreaInsets: UIEdgeInsets
    ) -> ReaderSelectionMenuLayout {
        let clampedWidth = min(menuSize.width, max(160, containerBounds.width - horizontalMargin * 2))
        let totalHeight = menuSize.height + arrowHeight

        let minX = containerBounds.minX + horizontalMargin
        let maxX = max(minX, containerBounds.maxX - horizontalMargin - clampedWidth)
        let preferredX = selectionRect.midX - clampedWidth / 2
        let originX = min(max(preferredX, minX), maxX)

        let topLimit = containerBounds.minY + safeAreaInsets.top + 10
        let bottomLimit = containerBounds.maxY - safeAreaInsets.bottom - 10

        let aboveY = selectionRect.minY - verticalGapAbove - totalHeight
        let belowY = selectionRect.maxY + verticalGapBelow

        let originY: CGFloat
        let arrowPointsDown: Bool
        if aboveY >= topLimit {
            originY = aboveY
            arrowPointsDown = true
        } else if belowY + totalHeight <= bottomLimit {
            originY = belowY
            arrowPointsDown = false
        } else {
            // 跨整页大段选中时退回安全区顶部或中部边缘，防止菜单被裁出屏幕。
            let topSpace = selectionRect.minY - topLimit
            let bottomSpace = bottomLimit - selectionRect.maxY
            if bottomSpace >= topSpace {
                originY = min(max(topLimit, belowY), max(topLimit, bottomLimit - totalHeight))
                arrowPointsDown = false
            } else {
                originY = topLimit
                arrowPointsDown = false
            }
        }

        let arrowPadding: CGFloat = 18
        let arrowCenterX = min(
            max(selectionRect.midX - originX, arrowPadding),
            max(arrowPadding, clampedWidth - arrowPadding)
        )

        return ReaderSelectionMenuLayout(
            frame: CGRect(x: originX, y: originY, width: clampedWidth, height: totalHeight),
            arrowPointsDown: arrowPointsDown,
            arrowCenterX: arrowCenterX
        )
    }
}

/// 「划线」按钮的菜单衔接结果。
public enum ReaderUnderlineMenuPlan: Equatable {
    /// 同一位置已有划线（且无笔记）：视为取消划线，收起菜单。
    case removeExisting
    /// 保留选区，并把菜单切换为颜色 / 样式条（与点按已有划线时一致）。
    case presentStyle(ReaderTextAnnotationItem)

    public var presentedItem: ReaderTextAnnotationItem? {
        if case .presentStyle(let item) = self { return item }
        return nil
    }
}

/// 纯函数：根据当前选区与引擎内已渲染的划线，决定划线后的菜单行为。
public enum ReaderUnderlineMenuPlanner {
    public static func plan(
        selectedRange: NSRange,
        chapterID: String,
        chapterIndex: Int,
        annotations: [ReaderTextAnnotationItem]
    ) -> ReaderUnderlineMenuPlan {
        let existing = annotations.first { $0.range == selectedRange }
        if let existing, !existing.hasNote {
            return .removeExisting
        }
        return .presentStyle(ReaderTextAnnotationItem(
            id: existing?.id ?? UUID().uuidString,
            chapterID: chapterID,
            chapterIndex: chapterIndex,
            range: selectedRange,
            style: existing?.style ?? .wave,
            color: existing?.color ?? .terracotta,
            hasNote: existing?.hasNote ?? false
        ))
    }
}

/// 仿番茄/起点/微信读书样式的深色悬浮操作条（图标在上 + 文案在下 + 带箭头胶囊背景）。
public final class ReaderSelectionMenuBar: UIView {
    public enum Mode: Equatable {
        case newSelection
        case existingAnnotation(ReaderTextAnnotationItem)
    }

    public var onAction: ((ReaderSelectionMenuAction) -> Void)?

    private var mode: Mode = .newSelection
    private var showingSecondaryPage = false
    private var currentStyle: BookHighlightStyle = .wave
    private var currentColor: BookHighlightColor = .terracotta
    private var lastAnchorRect: CGRect = .zero

    private let bubbleLayer = CAShapeLayer()
    private let contentStack = UIStackView()
    private let actionsRow = UIStackView()
    private let styleRow = UIStackView()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        setupView()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupView()
    }

    private func setupView() {
        backgroundColor = .clear
        isOpaque = false

        bubbleLayer.fillColor = UIColor(white: 0.16, alpha: 0.96).cgColor
        bubbleLayer.shadowColor = UIColor.black.cgColor
        bubbleLayer.shadowOpacity = 0.26
        bubbleLayer.shadowRadius = 12
        bubbleLayer.shadowOffset = CGSize(width: 0, height: 4)
        layer.insertSublayer(bubbleLayer, at: 0)

        contentStack.axis = .vertical
        contentStack.spacing = 6
        contentStack.alignment = .fill
        addSubview(contentStack)

        actionsRow.axis = .horizontal
        actionsRow.spacing = 2
        actionsRow.alignment = .center
        actionsRow.distribution = .fill
        contentStack.addArrangedSubview(actionsRow)

        styleRow.axis = .horizontal
        styleRow.spacing = 6
        styleRow.alignment = .center
        styleRow.distribution = .fill
        styleRow.isHidden = true
        contentStack.addArrangedSubview(styleRow)
    }

    public func present(
        mode: Mode,
        around selectionRect: CGRect,
        in containerView: UIView,
        safeAreaInsets: UIEdgeInsets
    ) {
        self.mode = mode
        self.showingSecondaryPage = false
        self.lastAnchorRect = selectionRect
        if case .existingAnnotation(let item) = mode {
            self.currentStyle = item.style
            self.currentColor = item.color
        }
        rebuildButtons()
        if superview !== containerView {
            removeFromSuperview()
            containerView.addSubview(self)
        }
        isHidden = false
        relayout(around: selectionRect, in: containerView, safeAreaInsets: safeAreaInsets)
    }

    public func dismiss() {
        isHidden = true
        removeFromSuperview()
    }

    private func relayout(
        around selectionRect: CGRect,
        in containerView: UIView,
        safeAreaInsets: UIEdgeInsets
    ) {
        let maxWidth = max(200, containerView.bounds.width - ReaderSelectionMenuLayout.horizontalMargin * 2)
        let fitting = contentStack.systemLayoutSizeFitting(
            CGSize(width: maxWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .fittingSizeLevel,
            verticalFittingPriority: .fittingSizeLevel
        )
        let horizontalPad: CGFloat = 10
        let verticalPad: CGFloat = 8
        let bubbleSize = CGSize(
            width: min(maxWidth, ceil(fitting.width) + horizontalPad * 2),
            height: ceil(fitting.height) + verticalPad * 2
        )
        let layout = ReaderSelectionMenuLayout.compute(
            selectionRect: selectionRect,
            menuSize: bubbleSize,
            containerBounds: containerView.bounds,
            safeAreaInsets: safeAreaInsets
        )
        frame = layout.frame
        let topOffset = layout.arrowPointsDown ? verticalPad : (ReaderSelectionMenuLayout.arrowHeight + verticalPad)
        contentStack.frame = CGRect(
            x: horizontalPad,
            y: topOffset,
            width: max(0, layout.frame.width - horizontalPad * 2),
            height: max(0, bubbleSize.height - verticalPad * 2)
        )
        updateBubblePath(layout: layout)
    }

    private func updateBubblePath(layout: ReaderSelectionMenuLayout) {
        let rect = bounds
        let arrowH = ReaderSelectionMenuLayout.arrowHeight
        let arrowHalfW = ReaderSelectionMenuLayout.arrowWidth / 2
        let radius: CGFloat = 12

        let bodyRect = layout.arrowPointsDown
            ? CGRect(x: 0, y: 0, width: rect.width, height: max(0, rect.height - arrowH))
            : CGRect(x: 0, y: arrowH, width: rect.width, height: max(0, rect.height - arrowH))

        let path = UIBezierPath()
        let left = bodyRect.minX
        let right = bodyRect.maxX
        let top = bodyRect.minY
        let bottom = bodyRect.maxY
        let cx = min(max(layout.arrowCenterX, left + radius + arrowHalfW), right - radius - arrowHalfW)

        path.move(to: CGPoint(x: left + radius, y: top))
        if !layout.arrowPointsDown {
            path.addLine(to: CGPoint(x: cx - arrowHalfW, y: top))
            path.addLine(to: CGPoint(x: cx, y: 0))
            path.addLine(to: CGPoint(x: cx + arrowHalfW, y: top))
        }
        path.addLine(to: CGPoint(x: right - radius, y: top))
        path.addArc(withCenter: CGPoint(x: right - radius, y: top + radius), radius: radius,
                    startAngle: -.pi / 2, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: right, y: bottom - radius))
        path.addArc(withCenter: CGPoint(x: right - radius, y: bottom - radius), radius: radius,
                    startAngle: 0, endAngle: .pi / 2, clockwise: true)
        if layout.arrowPointsDown {
            path.addLine(to: CGPoint(x: cx + arrowHalfW, y: bottom))
            path.addLine(to: CGPoint(x: cx, y: rect.height))
            path.addLine(to: CGPoint(x: cx - arrowHalfW, y: bottom))
        }
        path.addLine(to: CGPoint(x: left + radius, y: bottom))
        path.addArc(withCenter: CGPoint(x: left + radius, y: bottom - radius), radius: radius,
                    startAngle: .pi / 2, endAngle: .pi, clockwise: true)
        path.addLine(to: CGPoint(x: left, y: top + radius))
        path.addArc(withCenter: CGPoint(x: left + radius, y: top + radius), radius: radius,
                    startAngle: .pi, endAngle: -.pi / 2, clockwise: true)
        path.close()
        bubbleLayer.path = path.cgPath
        bubbleLayer.frame = bounds
    }

    private func rebuildButtons() {
        actionsRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        styleRow.arrangedSubviews.forEach { $0.removeFromSuperview() }

        switch mode {
        case .newSelection:
            styleRow.isHidden = true
            if showingSecondaryPage {
                actionsRow.addArrangedSubview(makeChevronButton(pointingLeft: true) { [weak self] in
                    self?.togglePage()
                })
                actionsRow.addArrangedSubview(makeActionButton(
                    title: "角色",
                    systemImage: "person.wave.2",
                    identifier: "reader.selection.role"
                ) { [weak self] in
                    self?.onAction?(.configureRole)
                })
                actionsRow.addArrangedSubview(makeActionButton(
                    title: "词典",
                    systemImage: "book",
                    identifier: "reader.selection.dict"
                ) { [weak self] in
                    self?.onAction?(.lookupDictionary)
                })
                actionsRow.addArrangedSubview(makeActionButton(
                    title: "书签",
                    systemImage: "bookmark",
                    identifier: "reader.selection.bookmark"
                ) { [weak self] in
                    self?.onAction?(.addBookmark)
                })
            } else {
                actionsRow.addArrangedSubview(makeActionButton(
                    title: "从本段听",
                    systemImage: "headphones",
                    identifier: "reader.selection.listen"
                ) { [weak self] in
                    self?.onAction?(.readFromHere)
                })
                actionsRow.addArrangedSubview(makeActionButton(
                    title: "复制",
                    systemImage: "doc.on.doc",
                    identifier: "reader.selection.copy"
                ) { [weak self] in
                    self?.onAction?(.copy)
                })
                actionsRow.addArrangedSubview(makeActionButton(
                    title: "划线",
                    systemImage: "underline",
                    identifier: "reader.selection.underline"
                ) { [weak self] in
                    self?.onAction?(.underline)
                })
                actionsRow.addArrangedSubview(makeActionButton(
                    title: "分享",
                    systemImage: "square.and.arrow.up",
                    identifier: "reader.selection.share"
                ) { [weak self] in
                    self?.onAction?(.share)
                })
                actionsRow.addArrangedSubview(makeActionButton(
                    title: "写笔记",
                    systemImage: "square.and.pencil",
                    identifier: "reader.selection.note"
                ) { [weak self] in
                    self?.onAction?(.writeNote)
                })
                actionsRow.addArrangedSubview(makeChevronButton(pointingLeft: false) { [weak self] in
                    self?.togglePage()
                })
            }

        case .existingAnnotation(let item):
            styleRow.isHidden = false
            actionsRow.addArrangedSubview(makeActionButton(
                title: "从本段听",
                systemImage: "headphones",
                identifier: "reader.selection.listen"
            ) { [weak self] in
                self?.onAction?(.readFromHere)
            })
            actionsRow.addArrangedSubview(makeActionButton(
                title: "复制",
                systemImage: "doc.on.doc",
                identifier: "reader.selection.copy"
            ) { [weak self] in
                self?.onAction?(.copy)
            })
            actionsRow.addArrangedSubview(makeActionButton(
                title: "分享",
                systemImage: "square.and.arrow.up",
                identifier: "reader.selection.share"
            ) { [weak self] in
                self?.onAction?(.share)
            })
            actionsRow.addArrangedSubview(makeActionButton(
                title: item.hasNote ? "改笔记" : "写笔记",
                systemImage: "square.and.pencil",
                identifier: "reader.selection.note"
            ) { [weak self] in
                self?.onAction?(.writeNote)
            })
            actionsRow.addArrangedSubview(makeActionButton(
                title: "删划线",
                systemImage: "trash",
                tintColor: UIColor(red: 1.0, green: 0.48, blue: 0.44, alpha: 1.0),
                identifier: "reader.selection.delete"
            ) { [weak self] in
                self?.onAction?(.deleteAnnotation(id: item.id))
            })

            rebuildStyleRow(itemID: item.id)
        }
    }

    private func rebuildStyleRow(itemID: String) {
        let swatchContainer = UIStackView()
        swatchContainer.axis = .horizontal
        swatchContainer.spacing = 7
        swatchContainer.alignment = .center
        for color in BookHighlightColor.allCases {
            let swatch = UIButton(type: .custom)
            swatch.frame = CGRect(x: 0, y: 0, width: 20, height: 20)
            swatch.widthAnchor.constraint(equalToConstant: 20).isActive = true
            swatch.heightAnchor.constraint(equalToConstant: 20).isActive = true
            swatch.layer.cornerRadius = 10
            swatch.backgroundColor = color.strokeUIColor
            swatch.layer.borderWidth = (color == currentColor) ? 2.2 : 1.0
            swatch.layer.borderColor = (color == currentColor ? UIColor.white : UIColor.white.withAlphaComponent(0.3)).cgColor
            swatch.accessibilityLabel = color.title
            swatch.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.currentColor = color
                if case .existingAnnotation(let item) = self.mode {
                    self.mode = .existingAnnotation(ReaderTextAnnotationItem(
                        id: item.id, chapterID: item.chapterID, chapterIndex: item.chapterIndex,
                        range: item.range, style: self.currentStyle, color: color, hasNote: item.hasNote
                    ))
                    self.rebuildButtons()
                }
                self.onAction?(.updateAnnotationStyle(id: itemID, style: self.currentStyle, color: color))
            }, for: .touchUpInside)
            swatchContainer.addArrangedSubview(swatch)
        }
        styleRow.addArrangedSubview(swatchContainer)

        let divider = UIView()
        divider.backgroundColor = UIColor.white.withAlphaComponent(0.22)
        divider.widthAnchor.constraint(equalToConstant: 0.5).isActive = true
        divider.heightAnchor.constraint(equalToConstant: 16).isActive = true
        styleRow.addArrangedSubview(divider)

        let styleContainer = UIStackView()
        styleContainer.axis = .horizontal
        styleContainer.spacing = 4
        styleContainer.alignment = .center
        for style in BookHighlightStyle.allCases {
            var config = UIButton.Configuration.plain()
            config.title = style.title
            config.baseForegroundColor = (style == currentStyle) ? .white : UIColor.white.withAlphaComponent(0.68)
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
            var titleAttr = AttributedString(style.title)
            titleAttr.font = .systemFont(ofSize: 11, weight: style == currentStyle ? .semibold : .regular)
            config.attributedTitle = titleAttr
            let button = UIButton(configuration: config)
            button.backgroundColor = (style == currentStyle) ? UIColor.white.withAlphaComponent(0.18) : .clear
            button.layer.cornerRadius = 6
            button.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                self.currentStyle = style
                if case .existingAnnotation(let item) = self.mode {
                    self.mode = .existingAnnotation(ReaderTextAnnotationItem(
                        id: item.id, chapterID: item.chapterID, chapterIndex: item.chapterIndex,
                        range: item.range, style: style, color: self.currentColor, hasNote: item.hasNote
                    ))
                    self.rebuildButtons()
                }
                self.onAction?(.updateAnnotationStyle(id: itemID, style: style, color: self.currentColor))
            }, for: .touchUpInside)
            styleContainer.addArrangedSubview(button)
        }
        styleRow.addArrangedSubview(styleContainer)
    }

    private func togglePage() {
        showingSecondaryPage.toggle()
        rebuildButtons()
        if let container = superview {
            relayout(around: lastAnchorRect, in: container, safeAreaInsets: container.safeAreaInsets)
        }
    }

    private func makeActionButton(
        title: String,
        systemImage: String,
        tintColor: UIColor = .white,
        identifier: String,
        action: @escaping () -> Void
    ) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(systemName: systemImage, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium))
        config.imagePlacement = .top
        config.imagePadding = 4
        config.baseForegroundColor = tintColor
        config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8)
        var titleAttr = AttributedString(title)
        titleAttr.font = .systemFont(ofSize: 10.5, weight: .medium)
        config.attributedTitle = titleAttr

        let button = UIButton(configuration: config)
        button.accessibilityIdentifier = identifier
        button.accessibilityLabel = title
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }

    private func makeChevronButton(pointingLeft: Bool, action: @escaping () -> Void) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.image = UIImage(
            systemName: pointingLeft ? "chevron.left" : "chevron.right",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        )
        config.baseForegroundColor = UIColor.white.withAlphaComponent(0.75)
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 4)
        let button = UIButton(configuration: config)
        button.accessibilityLabel = pointingLeft ? "返回主菜单" : "更多操作"
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        button.addAction(UIAction { _ in action() }, for: .touchUpInside)
        return button
    }
}
