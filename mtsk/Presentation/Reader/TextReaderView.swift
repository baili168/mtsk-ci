//
//  TextReaderView.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
typealias ReaderTextAlignment = NSTextAlignment
typealias ReaderNativeColor = UIColor
#else
import CoreGraphics
enum ReaderTextAlignment: Int {
    case left
    case center
    case right
}
struct ReaderNativeColor {}
#endif

#if canImport(UIKit)
private final class ReaderTextRenderBox: @unchecked Sendable {
    let attributed: NSAttributedString

    init(_ attributed: NSAttributedString) {
        self.attributed = attributed
    }
}

struct TextReaderView: UIViewRepresentable {
    let text: String
    let initialOffset: Double
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let alignment: ReaderTextAlignment
    let textColor: ReaderNativeColor
    let readerBackgroundColor: ReaderNativeColor
    let onOffsetChange: (Double) -> Void

    func makeUIView(context: Context) -> UITextView {
        let textView: UITextView
        let topInset: CGFloat
        if #available(iOS 16.0, *) {
            textView = UITextView(usingTextLayoutManager: true)
            topInset = 20
        } else {
            textView = UITextView()
            topInset = 22
        }
        textView.isEditable = false
        textView.isSelectable = ReaderLongPressSelectionPreference.isEnabled
        textView.alwaysBounceVertical = true
        textView.backgroundColor = readerBackgroundColor
        textView.delegate = context.coordinator
        textView.textContainerInset = UIEdgeInsets(top: topInset, left: 18, bottom: 40, right: 18)
        textView.textContainer.lineFragmentPadding = 0
        textView.layoutManager.allowsNonContiguousLayout = true
        textView.layoutManager.usesFontLeading = true
        textView.showsVerticalScrollIndicator = false
        textView.keyboardDismissMode = .onDrag
        return textView
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        uiView.backgroundColor = readerBackgroundColor
        uiView.isSelectable = ReaderLongPressSelectionPreference.isEnabled
        let signature = "\(ReaderContentFingerprint.make(for: text))|\(fontSize)|\(lineSpacing)|\(alignment.rawValue)|\(textColor.cgColor.hashValue)"
        guard context.coordinator.signature != signature else { return }
        context.coordinator.signature = signature

        let previousOffset = uiView.contentOffset.y
        let shouldRestoreExistingOffset = context.coordinator.hasLoadedText
        let coordinator = context.coordinator
        uiView.adjustsFontForContentSizeCategory = true
        coordinator.renderTask?.cancel()
        coordinator.renderTask = Task.detached(priority: .userInitiated) {
            let renderBox = ReaderTextRenderBox(
                Self.makeAttributedString(
                    text: text,
                    fontSize: fontSize,
                    lineSpacing: lineSpacing,
                    alignment: alignment,
                    textColor: textColor
                )
            )
            await MainActor.run { [weak uiView, weak coordinator] in
                guard let uiView, let coordinator, coordinator.signature == signature else { return }
                uiView.attributedText = renderBox.attributed
                let restoreOffset = shouldRestoreExistingOffset ? previousOffset : initialOffset
                uiView.setContentOffset(CGPoint(x: 0, y: max(0, restoreOffset)), animated: false)
                coordinator.hasLoadedText = true
            }
        }
    }

    static func dismantleUIView(_ uiView: UITextView, coordinator: Coordinator) {
        coordinator.renderTask?.cancel()
        uiView.delegate = nil
    }

    nonisolated private static func makeAttributedString(
        text: String,
        fontSize: CGFloat,
        lineSpacing: CGFloat,
        alignment: ReaderTextAlignment,
        textColor: ReaderNativeColor
    ) -> NSAttributedString {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.lineSpacing = lineSpacing
        paragraphStyle.alignment = alignment
        paragraphStyle.paragraphSpacing = lineSpacing * 0.6
        paragraphStyle.firstLineHeadIndent = ReaderCJKIndentMetrics.firstLineIndent(
            fontName: "",
            fontSize: fontSize
        )

        return NSAttributedString(
            string: text,
            attributes: [
                .font: UIFontMetrics.default.scaledFont(for: UIFont.systemFont(ofSize: fontSize)),
                .foregroundColor: textColor,
                .paragraphStyle: paragraphStyle
            ]
        )
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onOffsetChange: onOffsetChange)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        let onOffsetChange: (Double) -> Void
        var signature: String = ""
        var hasLoadedText = false
        var renderTask: Task<Void, Never>?

        init(onOffsetChange: @escaping (Double) -> Void) {
            self.onOffsetChange = onOffsetChange
        }

        deinit {
            renderTask?.cancel()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            onOffsetChange(scrollView.contentOffset.y)
        }
    }
}
#else
struct TextReaderView: View {
    let text: String
    let initialOffset: Double
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let alignment: ReaderTextAlignment
    let textColor: ReaderNativeColor
    let readerBackgroundColor: ReaderNativeColor
    let onOffsetChange: (Double) -> Void

    var body: some View {
        ScrollView {
            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
    }
}
#endif
