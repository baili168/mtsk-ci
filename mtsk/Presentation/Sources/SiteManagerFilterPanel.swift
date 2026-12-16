import SwiftUI

/// Both lists use the same search field, spacing and skin-specific segmented control.
struct SiteManagerFilters<Value: Hashable, Extra: View>: View {
    @Binding var query: String
    let placeholder: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    let identifier: String
    @ViewBuilder let extra: () -> Extra

    var body: some View {
        VStack(spacing: AppSpacing.small) {
            AppSearchBar(text: $query, placeholder: placeholder, style: .capsule,
                         clearAccessibilityLabel: "清除搜索")
            if AppSkinLayout.active.siteManager.isInk {
                InkSegmentedControl(options: options, selection: $selection, accessibilityIdentifier: identifier)
            } else {
                Picker("", selection: $selection) {
                    ForEach(options, id: \.value) { option in
                        Text(option.title).tag(option.value)
                    }
                }
                .pickerStyle(.segmented)
                .frame(height: 32)
                .accessibilityIdentifier(identifier)
            }
            extra()
        }
        .padding(.horizontal, AppSpacing.standard)
        .padding(.vertical, AppSpacing.small)
        .background(InkPaper.groupedCanvas)
    }
}

struct SiteManagerFilterPanel: View {
    @Binding var filterState: SiteReplicaStateFilter
    @Binding var filterFormat: SiteReplicaFormatFilter
    /// 各格式的书源数；只有一种格式时不显示格式筛选。
    let formatCounts: [SourceFormat: Int]
    @Binding var searchText: String
    let isEditingList: Bool
    let selectedCount: Int
    let onExitEditing: () -> Void

    var body: some View {
        SiteManagerFilters(query: $searchText, placeholder: "搜索名称与 host", selection: $filterState,
                           options: SiteReplicaStateFilter.allCases.map { ($0, $0.rawValue) },
                           identifier: "site.filter.state") {
            if filterFormat != .all || formatCounts.filter({ $0.value > 0 }).count > 1 {
                formatPicker
            }

            if isEditingList {
                HStack(spacing: AppSpacing.compact) {
                    Text("点按书源可选择，批量操作仅应用于已选书源。")
                        .appFont(size: 12)
                        .foregroundStyle(InkPaper.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text("已选 \(selectedCount)")
                        .appFont(size: 12, weight: .semibold)
                        .foregroundStyle(XiangseStyle.readerAccent)

                    Button("退出") {
                        onExitEditing()
                    }
                    .buttonStyle(AppPressableButtonStyle())
                    .appFont(size: 12, weight: .medium)
                    .foregroundStyle(XiangseStyle.readerAccent)
                }
                .transition(.opacity)
            }
        }
    }

    /// 「全部格式 / 香色 753 / 阅读 86」：与上面的状态筛选同一套分段控件。
    @ViewBuilder
    private var formatPicker: some View {
        let options = SiteReplicaFormatFilter.allCases.filter { filter in
            filter == .all || filter == filterFormat || (filter.format.map { formatCounts[$0, default: 0] > 0 } ?? false)
        }
        let labeled = options.map { filter -> (SiteReplicaFormatFilter, String) in
            guard let format = filter.format else { return (filter, filter.rawValue) }
            return (filter, "\(format.title) \(formatCounts[format, default: 0])")
        }
        if AppSkinLayout.active.siteManager.isInk {
            InkSegmentedControl(options: labeled, selection: $filterFormat, accessibilityIdentifier: "site.filter.format")
        } else {
            Picker("书源格式", selection: $filterFormat) {
                ForEach(labeled, id: \.0) { option in
                    Text(option.1).tag(option.0)
                }
            }
            .pickerStyle(.segmented)
            .frame(height: 32)
        }
    }

}
