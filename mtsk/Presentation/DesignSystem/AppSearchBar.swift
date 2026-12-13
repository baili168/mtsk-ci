import SwiftUI

/// Unified search input field used across Search, Site Manager, Catalog, and Debuggers.
struct AppSearchBar: View {
    enum Style {
        /// Standard 40pt capsule search bar for primary page headers.
        case capsule
        /// Compact 36pt rounded-rectangle search field for inline panels and drawers.
        case compact
    }

    @Binding var text: String
    let placeholder: String
    var style: Style = .capsule
    var textFieldAccessibilityIdentifier: String? = nil
    var clearAccessibilityLabel: String = String(localized: "清除搜索内容")
    var clearAccessibilityIdentifier: String? = nil
    var submitLabel: SubmitLabel = .search
    var onSubmit: (() -> Void)? = nil
    var onClear: (() -> Void)? = nil
    /// Bind the actual text field, rather than its surrounding HStack.
    var focus: FocusState<Bool>.Binding? = nil
    @FocusState private var localFocus: Bool

    private var height: CGFloat {
        switch style {
        case .capsule: return 40
        case .compact: return 36
        }
    }

    private var fontSize: CGFloat {
        switch style {
        case .capsule: return 16
        case .compact: return 15
        }
    }

    private var iconSize: CGFloat {
        switch style {
        case .capsule: return 15
        case .compact: return 14
        }
    }

    var body: some View {
        HStack(spacing: AppSpacing.small) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(AppSkinLayout.active.searchBar.isInk
                    ? AnyShapeStyle(text.isEmpty ? InkPaper.inkSecondary : InkPaper.accent)
                    : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)

            TextField(placeholder, text: $text)
                .focused(focus ?? $localFocus)
                .appChromeFont(size: fontSize)
                .foregroundStyle(.primary)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
                .submitLabel(submitLabel)
                .onSubmit {
                    onSubmit?()
                }
                .optionalAccessibilityIdentifier(textFieldAccessibilityIdentifier)

            if !text.isEmpty {
                Button {
                    if let onClear {
                        onClear()
                    } else {
                        text = ""
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: iconSize + 1))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(clearAccessibilityLabel)
                .optionalAccessibilityIdentifier(clearAccessibilityIdentifier)
            }
        }
        .padding(.horizontal, style == .capsule ? 14 : AppSpacing.compact)
        .frame(height: height)
        .background {
            if AppSkinLayout.active.searchBar.isInk {
                inkFieldBackground
            } else {
                classicFieldBackground
            }
        }
    }

    /// 新版：无描边的纸色填充，靠底色与页面区分。
    @ViewBuilder
    private var inkFieldBackground: some View {
        switch style {
        case .capsule:
            Capsule(style: .continuous).fill(InkPaper.fill)
        case .compact:
            RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous).fill(InkPaper.fill)
        }
    }

    @ViewBuilder
    private var classicFieldBackground: some View {
        switch style {
        case .capsule:
            Capsule(style: .continuous)
                .fill(AppPalette.searchFieldBackground)
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(AppPalette.hairline, lineWidth: 0.5)
                )
        case .compact:
            RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
                .fill(AppPalette.searchFieldBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
                        .stroke(AppPalette.hairline, lineWidth: 0.5)
                )
        }
    }
}
