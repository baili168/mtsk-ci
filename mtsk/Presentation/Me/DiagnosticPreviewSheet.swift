//
//  DiagnosticPreviewSheet.swift
//  mtsk
//
//  预览与导出共用一份本地快照，确认后才生成文件。
//

import SwiftUI

struct DiagnosticExportSection: View {
    let logger: AppLogger
    @StateObject private var presenter = SystemSharePresenter()
    @State private var preview: AppLogger.DiagnosticExportPreview?
    @State private var preparing = false
    @State private var pendingURL: URL?
    @State private var errorMessage: String?
    @State private var resetMessage: String?

    var body: some View {
        Section {
            Button(action: prepare) {
                HStack {
                    Label("诊断日志", systemImage: "doc.text.magnifyingglass")
                    Spacer()
                    if preparing { ProgressView() }
                }
            }
            .accessibilityIdentifier("settings.diagnostics.export")
            .disabled(preparing || preview != nil || pendingURL != nil || presenter.isBusy)
            .background(SystemShareAnchor(presenter: presenter).frame(width: 0, height: 0))
            .sheet(item: $preview, onDismiss: shareIfConfirmed) { snapshot in
                DiagnosticPreviewSheet(preview: snapshot, logger: logger, onReset: {
                    logger.resetFeedbackLog()
                    resetMessage = String(localized: "已重置。请现在复现问题，然后重新打开诊断日志导出。")
                }) { url in
                    pendingURL = url
                    preview = nil
                }
            }
            .alert("提示", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("知道了", role: .cancel) { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
            .alert("日志已重置", isPresented: Binding(get: { resetMessage != nil }, set: { if !$0 { resetMessage = nil } })) {
                Button("知道了", role: .cancel) { resetMessage = nil }
            } message: {
                Text(resetMessage ?? "")
            }
        } header: {
            Text("诊断与反馈")
        } footer: {
            Text("日志仅保存在本机，不会自动上传。")
        }
    }

    private func prepare() {
        guard !preparing, preview == nil, pendingURL == nil, !presenter.isBusy else { return }
        preparing = true
        Task { @MainActor in
            let snapshot = await Task.detached(priority: .userInitiated) { [logger] in
                logger.buildExportPreview()
            }.value
            preparing = false
            if snapshot.hasExportableContent {
                preview = snapshot
            } else {
                errorMessage = String(localized: "暂无可导出的日志。")
            }
        }
    }

    private func shareIfConfirmed() {
        guard let url = pendingURL else { return }
        pendingURL = nil
        presenter.present(items: [url]) { result in
            if case .unavailable = result {
                errorMessage = String(localized: "暂时无法打开分享，请关闭其他弹窗后重试。")
            }
        }
    }
}

private struct DiagnosticPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let preview: AppLogger.DiagnosticExportPreview
    let logger: AppLogger
    let onReset: () -> Void
    let onExport: (URL) -> Void
    @State private var excludedCategories: Set<LogCategory> = []
    @State private var excludingSensitive = true
    @State private var exporting = false
    @State private var exportFailed = false

    var body: some View {
        let selected = preview.selectedLines(excluding: excludedCategories, excludingSensitive: excludingSensitive)
        VStack(spacing: 0) {
            Capsule()
                .fill(Color.secondary.opacity(0.4))
                .frame(width: 36, height: 5)
                .padding(.top, 10)

            Text("导出前确认")
                .appFont(size: 17, weight: .semibold)
                .padding(.top, AppSpacing.small)
                .accessibilityIdentifier("diagnostics.preview")

            Text("已选 \(selected.count) / \(preview.totalCount) 条日志")
                .appFont(size: 13)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, AppSpacing.large)
                .padding(.top, AppSpacing.xSmall)

            List {
                Section("级别统计") {
                    ForEach(preview.levelCounts, id: \.level) { item in
                        HStack {
                            Text(item.level)
                                .appFont(size: 14, weight: .medium)
                            Spacer()
                            Text("\(item.count) 条")
                                .appFont(size: 14)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section("按分类剔除") {
                    ForEach(preview.categoryCounts, id: \.category) { item in
                        if let category = LogCategory(rawValue: item.category) {
                            Toggle(isOn: exclusionBinding(for: category)) {
                                HStack {
                                    Text(item.category)
                                        .appFont(size: 14)
                                    Spacer()
                                    Text("\(item.count) 条")
                                        .appFont(size: 13)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                Section {
                    Toggle(isOn: $excludingSensitive) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("剔除敏感行")
                                .appFont(size: 14)
                        }
                    }
                    .accessibilityIdentifier("diagnostics.excludeSensitive")
                } header: {
                    Text("敏感内容（\(preview.sensitiveCount) 行）")
                }

                if preview.systemCrashReportCount > 0 {
                    Section("系统崩溃诊断") {
                        HStack {
                            Text("附带 \(preview.systemCrashReportCount) 份系统崩溃/卡死记录（仅调用栈，不含阅读内容）")
                                .appFont(size: 14)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                    }
                }

                Section("最近 \(min(selected.count, 100)) 条") {
                    ForEach(selected.suffix(100).reversed()) { line in
                        VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                            HStack(spacing: 6) {
                                Text("[\(line.level)]")
                                    .appFont(size: 11, weight: .semibold)
                                    .foregroundStyle(.secondary)
                                Text(line.category)
                                    .appFont(size: 11)
                                    .foregroundStyle(.secondary)
                                if line.isSensitive {
                                    Text("敏感")
                                        .appFont(size: 11, weight: .semibold)
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1)
                                        .background(Color.orange)
                                        .clipShape(Capsule())
                                }
                                Spacer()
                                Text(shortTime(line.timestamp))
                                    .appFont(size: 11)
                                    .foregroundStyle(.tertiary)
                            }
                            Text(line.message)
                                .appFont(size: 13)
                                .foregroundStyle(.primary)
                                .lineLimit(3)
                        }
                        .padding(.vertical, 2)
                        .listRowBackground(line.isSensitive ? Color.yellow.opacity(0.12) : Color.clear)
                    }
                }

                Section {
                    Text("日志可能包含书源和阅读记录，请仅分享给信任的人。")
                        .appFont(size: 12)
                        .foregroundStyle(.secondary)
                }
            }
            .listStyle(.insetGrouped)

            HStack(spacing: AppSpacing.compact) {
                Button("重置") {
                    onReset()
                    dismiss()
                }
                .buttonStyle(AppSecondaryButtonStyle())
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("diagnostics.reset")

                Button("取消") { dismiss() }
                    .buttonStyle(AppSecondaryButtonStyle())
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("diagnostics.cancel")

                Button(action: export) {
                    if exporting { ProgressView() } else { Label("导出", systemImage: "square.and.arrow.up") }
                }
                .buttonStyle(AppPrimaryButtonStyle())
                .frame(maxWidth: .infinity)
                .disabled(selected.isEmpty && preview.crashReports.isEmpty)
                .accessibilityIdentifier("diagnostics.confirm")
            }
            .padding(.horizontal, AppSpacing.standard)
            .padding(.vertical, AppSpacing.compact)
            .background(InkPaper.pageCanvas)
        }
        .disabled(exporting)
        .interactiveDismissDisabled(exporting)
        .alert("日志导出失败，请稍后重试。", isPresented: $exportFailed) {
            Button("知道了", role: .cancel) { }
        }
    }

    private func export() {
        guard !exporting else { return }
        exporting = true
        Task { @MainActor in
            do {
                let url = try await logger.exportDiagnosticLog(preview: preview, excludingCategories: excludedCategories,
                                                               excludingSensitive: excludingSensitive)
                onExport(url)
            } catch {
                exporting = false
                exportFailed = true
            }
        }
    }

    private func exclusionBinding(for category: LogCategory) -> Binding<Bool> {
        Binding(
            get: { excludedCategories.contains(category) },
            set: { isExcluded in
                if isExcluded {
                    excludedCategories.insert(category)
                } else {
                    excludedCategories.remove(category)
                }
            }
        )
    }

    private func shortTime(_ isoTimestamp: String) -> String {
        // "2026-09-15T16:00:01Z" -> "16:00:01"
        if let range = isoTimestamp.range(of: "T") {
            let tail = String(isoTimestamp[range.upperBound...])
            return String(tail.prefix(8))
        }
        return isoTimestamp
    }
}
