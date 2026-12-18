import SwiftUI

/// Standard book cover dimensions used across shelf, feed, and detail surfaces.
enum AppBookCoverPreset {
    /// Bookshelf list row cover (60x84, 4pt radius).
    case shelfRow
    /// Bookshelf grid card cover (96x134, 8pt radius).
    case shelfGrid
    /// Search and Discover feed row cover (73x98, 4pt radius).
    case feedRow
    /// Book detail header cover (88x118, 6pt radius).
    case detailHeader
    /// Custom dimensions.
    case custom(width: CGFloat, height: CGFloat, cornerRadius: CGFloat)

    var width: CGFloat {
        switch self {
        case .shelfRow: return 60
        case .shelfGrid: return 96
        case .feedRow: return 73
        case .detailHeader: return 88
        case .custom(let width, _, _): return width
        }
    }

    var height: CGFloat {
        switch self {
        case .shelfRow: return 84
        case .shelfGrid: return 134
        case .feedRow: return 98
        case .detailHeader: return 118
        case .custom(_, let height, _): return height
        }
    }

    var cornerRadius: CGFloat {
        switch self {
        case .shelfRow: return 4
        case .shelfGrid: return AppRadius.small
        case .feedRow: return 4
        case .detailHeader: return 6
        case .custom(_, _, let cornerRadius): return cornerRadius
        }
    }

    var size: CGSize {
        CGSize(width: width, height: height)
    }
}

/// Unified book cover component wrapping `DecodedCoverImageView` and `BookTypePlaceholderCover`
/// with consistent corner radius and hairline border.
struct AppBookCoverView: View {
    let sourceID: String
    var coverURL: String? = nil
    var localPath: String? = nil
    let title: String?
    var kind: BookPlaceholderKind? = nil
    var sourceType: String? = nil
    var preset: AppBookCoverPreset = .shelfRow

    var body: some View {
        Group {
            if AppBookCoverAppearanceKind.active.usesInkCover {
                inkCover
            } else {
                classicCover
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if showsShelfAudioPlayBadge {
                Self.audioPlayBadge(diameter: isShelfGridPreset ? 26 : 20)
                    .padding(isShelfGridPreset ? 6 : 4)
            }
        }
    }

    private var isShelfGridPreset: Bool {
        if case .shelfGrid = preset { return true }
        return false
    }

    private var showsShelfAudioPlayBadge: Bool {
        let isShelfPreset: Bool = {
            switch preset {
            case .shelfRow, .shelfGrid: return true
            case .feedRow, .detailHeader, .custom: return false
            }
        }()
        guard isShelfPreset else { return false }
        return (kind ?? BookPlaceholderKind(sourceType: sourceType)) == .audio
    }

    static func audioPlayBadge(diameter: CGFloat = 24) -> some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.62))
            Circle()
                .strokeBorder(Color.white.opacity(0.78), lineWidth: 1)
            Image(systemName: "play.fill")
                .font(.system(size: max(8.5, diameter * 0.42), weight: .bold))
                .foregroundStyle(.white)
                .offset(x: 0.8)
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: .black.opacity(0.28), radius: 3, x: 0, y: 1)
        .accessibilityHidden(true)
    }

    /// 新版：同尺寸，圆角加 2pt，两层投影让封面像一本立在纸上的书。
    private var inkCover: some View {
        let radius = preset.cornerRadius + 2
        let placeholderKind = kind ?? BookPlaceholderKind(sourceType: sourceType)
        let appearance = AppBookCoverAppearanceKind.active
        return DecodedCoverImageView(
            sourceID: sourceID,
            coverURL: coverURL,
            localPath: localPath,
            width: preset.width,
            height: preset.height,
            cornerRadius: radius
        ) {
            InkPlaceholderCover(title: title, kind: placeholderKind, width: preset.width,
                                height: preset.height, cornerRadius: radius)
        }
        .overlay(
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .stroke(InkPaper.hairline, lineWidth: 0.5)
        )
        // 投影收在行间距以内（书架行上下各 12pt），不会被下一行的底色截断。
        .shadow(color: .black.opacity(appearance.shadowOpacity), radius: appearance.shadowRadius, x: 0, y: 3)
        .shadow(color: .black.opacity(0.06), radius: 1, x: 0, y: 1)
    }

    private var classicCover: some View {
        DecodedCoverImageView(
            sourceID: sourceID,
            coverURL: coverURL,
            localPath: localPath,
            width: preset.width,
            height: preset.height,
            cornerRadius: preset.cornerRadius
        ) {
            BookTypePlaceholderCover(
                title: title,
                kind: kind ?? BookPlaceholderKind(sourceType: sourceType),
                width: preset.width,
                height: preset.height,
                cornerRadius: preset.cornerRadius
            )
        }
        .overlay(
            RoundedRectangle(cornerRadius: preset.cornerRadius, style: .continuous)
                .stroke(AppPalette.hairline, lineWidth: 0.5)
        )
    }
}

struct BookshelfSelectionButton<Content: View>: View {
    let title: String
    let identifier: String
    let isSelected: Bool
    let isCover: Bool
    let action: () -> Void
    @ViewBuilder let label: () -> Content

    var body: some View {
        Button(action: action) {
            if isCover {
                label().overlay(alignment: .topTrailing) {
                    AppSelectionCheckmark(isSelected: isSelected)
                        .padding(3)
                        .background(Color(.systemBackground), in: Circle())
                        .padding(AppSpacing.small)
                }
                .contentShape(Rectangle())
            } else {
                HStack(spacing: 0) {
                    label()
                    AppSelectionCheckmark(isSelected: isSelected)
                        .padding(.trailing, AppSpacing.standard)
                }
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(AppRowHighlightButtonStyle())
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
