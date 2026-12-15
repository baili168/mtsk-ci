import SwiftUI

/// Observe the same catalog used by the media picker and playback launch.
/// Missing latest-chapter metadata does not imply a missing episode catalog.
struct MediaDetailCatalogSummary: View {
    @ObservedObject var list: ChapterListViewModel
    let progress: ReadingProgressEntry?
    let isVideo: Bool
    let conversionMode: Int
    let onPlay: (ChapterItem) -> Void
    let onShowAll: () -> Void

    private var playable: [ChapterItem] {
        list.chapters.filter { !$0.isVolume && !$0.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var body: some View {
        let chapters = playable
        VStack(alignment: .leading, spacing: AppSpacing.small) {
            if list.isLoading && chapters.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(isVideo ? "正在加载选集…" : "正在加载目录…")
                }
                .accessibilityIdentifier("detail.media.catalog.loading")
            } else if !chapters.isEmpty {
                Text(isVideo ? "共 \(chapters.count) 集" : "共 \(chapters.count) 章")
                    .appFont(size: 15, weight: .medium)
                    .accessibilityIdentifier("detail.media.catalog.summary")
                ForEach(Array(chapters.prefix(3))) { chapter in
                    let title = ChineseConverter.convert(chapter.title, mode: conversionMode)
                    if isVideo {
                        Button { onPlay(chapter) } label: {
                            HStack {
                                Image(systemName: "play.circle").foregroundStyle(XiangseStyle.accent)
                                Text(title).appFont(size: 15).lineLimit(1)
                                Spacer()
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(AppRowHighlightButtonStyle())
                        .accessibilityIdentifier("detail.episode.\(chapter.index)")
                    } else {
                        Text(title).appFont(size: 14).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } else if let error = list.errorMessage {
                Text(error)
                    .appFont(size: 14)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("detail.media.catalog.error")
                Button("重新加载目录") { Task { await list.load(forceRefresh: true) } }
                    .accessibilityIdentifier("detail.media.catalog.retry")
            } else {
                Text(isVideo ? "暂无可播放选集" : "目录为空")
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("detail.media.catalog.empty")
            }
            if let progress, !progress.chapterTitle.isEmpty {
                Text("\(isVideo ? "观看至" : "阅读至")：\(ChineseConverter.convert(progress.chapterTitle, mode: conversionMode))")
                    .appFont(size: 15)
                    .foregroundStyle(.secondary)
            }
            Button(action: onShowAll) {
                HStack {
                    Text("查看所有目录").appFont(size: 16, weight: .semibold)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
                .padding(12)
                .background(InkPaper.fill, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
            }
            .buttonStyle(AppRowHighlightButtonStyle())
            .accessibilityIdentifier("detail.catalog.button")
        }
    }
}
