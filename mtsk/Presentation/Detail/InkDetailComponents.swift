import SwiftUI

// 新版「纸墨」详情页的几个小部件。它们各自观察 `ChapterListViewModel`，目录数据到了就刷新；
// 只读取已经在内存里的目录，不会为了详情页额外发起网络请求。经典详情页不使用这些视图。

/// 阅读进度条 + 百分比（有阅读记录且目录已知时才显示）。
struct InkDetailReadingProgress: View {
    @ObservedObject var list: ChapterListViewModel
    let progress: ReadingProgressEntry?
    let accent: Color

    var body: some View {
        if let position = InkDetailProgressPosition.resolve(progress, in: list.catalogSnapshot),
           BookDetailAppearanceKind.active.usesFlatPaper {
            let fraction = position.fraction
            HStack(spacing: 10) {
                Text("读到").appFont(size: 12).foregroundStyle(InkPaper.inkTertiary)
                DengxiaProgressLine(progress: fraction)
                Text("\(Int((fraction * 100).rounded()))%")
                    .appFont(size: 12).monospacedDigit()
                    .foregroundStyle(InkPaper.inkSecondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("阅读进度 \(Int((fraction * 100).rounded()))%，阅读至：\(progress?.chapterTitle ?? "")")
            .accessibilityIdentifier("detail.readingProgress")
        } else if let position = InkDetailProgressPosition.resolve(progress, in: list.catalogSnapshot) {
            let fraction = position.fraction
            HStack(spacing: 14) {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(InkPaper.fill)
                        Capsule().fill(accent).frame(width: max(proxy.size.width * fraction, 6))
                    }
                }
                .frame(height: 6)
                Text("\(Int((fraction * 100).rounded()))%")
                    .appFont(size: 15, weight: .bold)
                    .monospacedDigit()
                    .foregroundStyle(accent)
            }
            .padding(.horizontal, 4)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("阅读进度 \(Int((fraction * 100).rounded()))%，阅读至：\(progress?.chapterTitle ?? "")")
            .accessibilityIdentifier("detail.readingProgress")
        }
    }
}

/// 「目录 共 N 章」+ 带序号的章节卡片：上次读到的那一章标朱砂并注「上次读到」。
/// 读到后面时，卡片显示上次读到附近的几章；没有目录数据时显示最新章节。
struct InkDetailCatalogCard: View {
    @State private var cachedIDs: Set<String> = []
    @ObservedObject var list: ChapterListViewModel
    let progress: ReadingProgressEntry?
    let latestTitle: String?
    let conversionMode: Int

    var body: some View {
        let chapters = list.chapters
        let currentOffset = InkDetailProgressPosition.resolve(progress, in: list.catalogSnapshot)?.offset
        let rows = visibleRows(chapters: chapters, currentOffset: currentOffset)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("目录")
                    .modifier(CatalogCardTitleFont())
                    .foregroundStyle(InkPaper.ink)
                if !chapters.isEmpty {
                    Text("共 \(chapters.count) 章")
                        .appFont(size: 14)
                        .foregroundStyle(InkPaper.inkTertiary)
                }
                Spacer()
                HStack(spacing: 2) {
                    Text("全部")
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold))
                }
                .appFont(size: 14, weight: .medium)
                .foregroundStyle(InkPaper.inkSecondary)
            }
            .padding(.horizontal, flat ? 0 : 4)

            VStack(spacing: 0) {
                if rows.isEmpty {
                    row(number: nil, title: latestTitle.map { "最新：\($0)" } ?? "查看全部目录", isCurrent: false, isCached: false)
                } else {
                    ForEach(Array(rows.enumerated()), id: \.offset) { position, offset in
                        if offset < 0 {
                            Text("···")
                                .appFont(size: 14)
                                .foregroundStyle(InkPaper.inkTertiary)
                                .frame(maxWidth: .infinity, minHeight: 30)
                        } else {
                            let chapter = chapters[offset]
                            row(number: chapter.index + 1,
                                title: ChineseConverter.convert(ChapterCatalogSnapshot.displayTitle(chapter.title), mode: conversionMode),
                                isCurrent: currentOffset == offset, isCached: !chapter.isVolume && cachedIDs.contains(chapter.id))
                        }
                        if position < rows.count - 1 {
                            Rectangle().fill(InkPaper.hairline).frame(height: 0.5).padding(.leading, flat ? 40 : 70)
                        }
                    }
                }
            }
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(flat ? Color.clear : InkPaper.surface.opacity(0.92)))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(flat ? Color.clear : InkPaper.hairline, lineWidth: 0.6))
        }
        .padding(.horizontal, flat ? 18 : 0)
        .padding(.vertical, flat ? 16 : 0)
        .modifier(DengxiaGlassIfNeeded(enabled: flat))
        .contentShape(Rectangle())
        .modifier(CatalogCacheMarks(
            snapshot: list.catalogSnapshot, bookID: list.bookID, sourceID: list.detail.sourceID,
            bookURL: list.catalogCacheBookURL, offsets: rows.filter { $0 >= 0 }, cachedIDs: $cachedIDs
        ))
    }

    /// 宋体平纸、卡片不铺底（灯下），取值见 CatalogAppearanceKind。
    private var flat: Bool { CatalogAppearanceKind.active.usesFlatPaper }

    /// 前 5 章；读到第 5 章以后时改为「前 2 章 · … · 上次读到附近 3 章」。-1 表示省略号。
    private func visibleRows(chapters: [ChapterItem], currentOffset: Int?) -> [Int] {
        guard !chapters.isEmpty else { return [] }
        let head = Array(0..<min(5, chapters.count))
        guard let currentOffset, currentOffset >= 5 else { return head }
        let window = Array(max(currentOffset - 1, 2)...min(currentOffset + 1, chapters.count - 1))
        return [0, 1, -1] + window
    }

    private func row(number: Int?, title: String, isCurrent: Bool, isCached: Bool) -> some View {
        HStack(spacing: 14) {
            if let number {
                Text(flat ? "\(number)" : String(format: "%02d", number))
                    .font(.system(size: flat ? 12 : 14, weight: .medium, design: flat ? .default : .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(isCurrent ? InkPaper.accent : InkPaper.inkTertiary)
                    .frame(width: flat ? 26 : 40, alignment: .leading)
            }
            Text(title)
                .modifier(CatalogCardRowFont(dengxia: flat, isCurrent: isCurrent))
                .foregroundStyle(isCurrent ? InkPaper.accent : InkPaper.ink)
                .lineLimit(1)
            Spacer(minLength: 8)
            if isCached {
                Text("已缓存")
                    .appFont(size: 12.5)
                    .foregroundStyle(InkPaper.accent)
                    .fixedSize(horizontal: true, vertical: false)
            }
            if isCurrent {
                Text("上次读到")
                    .appFont(size: 12.5)
                    .foregroundStyle(InkPaper.accent.opacity(0.85))
            }
        }
        .padding(.horizontal, flat ? 0 : 18)
        .frame(minHeight: flat ? 46 : 52)
    }
}

/// Resolve against the current catalog, including progress saved before locators existed.
/// Chapter indexes can be sparse and volume headings do not count as readable chapters.
struct InkDetailProgressPosition {
    let offset: Int
    let fraction: Double

    static func resolve(_ progress: ReadingProgressEntry?, in catalog: ChapterCatalogSnapshot) -> Self? {
        guard let progress else { return nil }
        let chapter = catalog.firstURLMatch(progress.chapterURL)
            ?? catalog.chapters.first { !$0.isVolume && $0.title == progress.chapterTitle }
        let offset = chapter.flatMap { catalog.firstOffsetByID[$0.id] }
            ?? progress.locator.flatMap { catalog.firstOffsetByID[$0.chapterID] }
        guard let offset, !catalog.chapters[offset].isVolume else { return nil }
        let readable = catalog.chapters.indices.filter { !catalog.chapters[$0].isVolume }
        guard let ordinal = readable.firstIndex(of: offset), !readable.isEmpty else { return nil }
        return Self(offset: offset, fraction: Double(ordinal + 1) / Double(readable.count))
    }
}

private struct CatalogCardTitleFont: ViewModifier {
    func body(content: Content) -> some View {
        if CatalogAppearanceKind.active.usesFlatPaper { content.dengxiaSerif(size: 17, bold: true) }
        else { content.appFont(size: 24, weight: .bold) }
    }
}

private struct CatalogCardRowFont: ViewModifier {
    let dengxia: Bool
    let isCurrent: Bool
    func body(content: Content) -> some View {
        if dengxia { content.dengxiaSerif(size: 15.5, bold: isCurrent) }
        else { content.appFont(size: 16, weight: isCurrent ? .semibold : .regular) }
    }
}

private struct DengxiaGlassIfNeeded: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if enabled { content.modifier(DengxiaGlassCard()) } else { content }
    }
}
