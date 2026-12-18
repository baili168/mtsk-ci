import Foundation
import SwiftUI

/// Global selection-toolbar editor. The menu bar reads the same value on each
/// presentation, so changes apply without restarting the reader.
struct ReaderSelectionToolbarSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var configuration = ReaderSelectionToolbarPreferences.load()

    var body: some View {
        CompatibleNavigationRoot {
            VStack(spacing: 0) {
                AppChromeBar(
                    title: "选字工具栏",
                    leading: {
                        Color.clear
                            .frame(width: AppControlMetrics.minimumTouchTarget,
                                   height: AppControlMetrics.minimumTouchTarget)
                    },
                    trailing: {
                        HStack(spacing: AppSpacing.small) {
                            EditButton()
                                .appChromeFont(size: 15, weight: .medium)
                            Button("完成") { dismiss() }
                                .appChromeFont(size: 16, weight: .medium)
                                .foregroundStyle(XiangseStyle.accent)
                                .frame(minWidth: 44, minHeight: AppControlMetrics.minimumTouchTarget)
                                .accessibilityIdentifier("reader.selectionToolbar.done")
                        }
                    }
                )
                List {
                    Section {
                        ForEach(configuration.order) { action in
                            HStack(spacing: AppSpacing.small) {
                                Image(systemName: action.systemImage)
                                    .appChromeFont(size: 16, weight: .medium)
                                    .foregroundStyle(XiangseStyle.accent)
                                    .frame(width: 28)
                                Text(action.title)
                                    .appChromeFont(size: 16)
                                Spacer()
                                Toggle("", isOn: visibilityBinding(for: action))
                                    .labelsHidden()
                                    .tint(XiangseStyle.accent)
                                    .accessibilityLabel("显示\(action.title)")
                            }
                            .accessibilityIdentifier("reader.selectionToolbar.\(action.rawValue)")
                        }
                        .onMove { offsets, destination in
                            configuration.move(fromOffsets: offsets, toOffset: destination)
                            save()
                        }
                    } header: {
                        Text("显示与顺序")
                    } footer: {
                        Text("拖动右侧把手调整顺序，关闭开关隐藏按钮。第一页最多显示 5 个动作，其余会自动收进第二页。")
                    }

                    Section {
                        Button("恢复默认顺序与显示") {
                            configuration = .default
                            save()
                        }
                        .foregroundStyle(XiangseStyle.accent)
                        .accessibilityIdentifier("reader.selectionToolbar.reset")
                    } footer: {
                        Text("默认：从本段听、复制、划线、分享、写笔记、角色、词典、书签。")
                    }
                }
                .listStyle(.plain)
                .tint(XiangseStyle.accent)
            }
            .background(Color(.systemBackground).ignoresSafeArea())
            .hidesNavigationBarCompat(isNavigationRoot: true)
        }
    }

    private func visibilityBinding(for action: ReaderSelectionToolbarAction) -> Binding<Bool> {
        Binding(
            get: { configuration.isVisible(action) },
            set: { visible in
                configuration.setVisible(visible, for: action)
                save()
            }
        )
    }

    private func save() {
        ReaderSelectionToolbarPreferences.save(configuration)
    }
}
