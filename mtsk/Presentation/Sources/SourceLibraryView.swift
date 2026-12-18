//
//  SourceLibraryView.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SourceLibraryView: View {
    @StateObject var viewModel: SourceLibraryViewModel
    @State private var isFileImporterPresented = false
    @State private var isImportResultPresented = false
    @State private var selectedDetailSource: SourceSummary?

    init(viewModel: SourceLibraryViewModel) {
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    var body: some View {
        List {
            Section("导入书源") {
                HStack {
                    Button("从剪贴板导入") {
                        Task {
                            viewModel.importText = UIPasteboard.general.string ?? ""
                            await viewModel.importCurrentText()
                            if viewModel.importReport != nil {
                                isImportResultPresented = true
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(viewModel.isImporting)

                    Button("导入文件") {
                        isFileImporterPresented = true
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isImporting)

                    #if !SELF_SIGNED_FULL_ACCESS
                    Button("载入样例") {
                        Task {
                            await viewModel.importBundledSamples()
                            if viewModel.importReport != nil {
                                isImportResultPresented = true
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(viewModel.isImporting)
                    #endif
                }

                if let report = viewModel.importReport {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("导入成功 \(report.importedCount)，更新 \(report.updatedCount)，失败 \(report.failedCount)")
                            .font(.footnote)
                        Button("查看批量导入结果") {
                            isImportResultPresented = true
                        }
                        .font(.caption)
                    }
                }

                if let notice = viewModel.notice {
                    AppNoticeView(notice: notice)
                }
            }

            Section("已导入书源") {
                if !viewModel.sourceGroups.isEmpty {
                    Picker("分组", selection: $viewModel.selectedSourceGroup) {
                        Text("全部").tag(Optional<String>.none)
                        ForEach(viewModel.sourceGroups, id: \.self) { group in
                            Text(group).tag(Optional<String>.some(group))
                        }
                    }
                }

                Button {
                    Task {
                        await viewModel.checkFilteredSources()
                    }
                } label: {
                    Label("校验当前列表", systemImage: "checkmark.shield")
                }
                .disabled(viewModel.isCheckingSources || viewModel.filteredSources.isEmpty)

                if viewModel.filteredSources.isEmpty {
                    Text(emptySourceListText)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(viewModel.filteredSources) { source in
                        Button {
                            selectedDetailSource = source
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(source.name)
                                    .font(.headline)
                                Text(source.alias)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(source.sourceURL)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                let groups = viewModel.sourceGroupNames(for: source)
                                if !groups.isEmpty {
                                    Text(groups.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if let checkResult = viewModel.sourceCheckResults[source.alias] {
                                    Text(sourceCheckSummary(checkResult))
                                        .font(.caption)
                                        .foregroundStyle(outcomeColor(checkResult.outcome))
                                }
                                HStack {
                                    Text(source.isEnabled ? "已启用" : "已禁用")
                                    Text("权重 \(source.weight)")
                                    Text(source.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("校验书源") {
                                Task {
                                    await viewModel.checkSource(source)
                                }
                            }
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button("校验") {
                                Task {
                                    await viewModel.checkSource(source)
                                }
                            }
                            .tint(.teal)
                        }
                    }
                }
            }
        }
        .appReadableListWidth()
        .inkScrollBackground()
        .navigationTitle("书源")
        .sourceDetailPresentation(item: $selectedDetailSource, library: viewModel)
        .fileImporter(
            isPresented: $isFileImporterPresented,
            allowedContentTypes: supportedImportTypes,
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task {
                    await viewModel.importFile(at: url)
                    if viewModel.importReport != nil {
                        isImportResultPresented = true
                    }
                }
            case .failure(let error):
                viewModel.presentError(error.localizedDescription)
            }
        }
        .sheet(isPresented: $isImportResultPresented) {
            if let report = viewModel.importReport {
                BatchImportResultView(report: report)
            } else {
                CompatibleNavigationRoot {
                    VStack(spacing: AppSpacing.compact) {
                        Text("暂无导入结果")
                            .foregroundStyle(.secondary)
                    }
                    .inkScrollBackground()
                    .navigationTitle("导入结果")
                }
            }
        }
        .task {
            await viewModel.loadSources()
        }
        .pageLifecycleLog("SourceLibraryView") {
            "sources=\(viewModel.sources.count) importing=\(viewModel.isImporting)"
        }
    }

    private var supportedImportTypes: [UTType] {
        SourceImportFileTypes.contentTypes
    }

    private func outcomeColor(_ outcome: SourceCheckOutcome) -> Color {
        switch outcome {
        case .success:
            return .green
        case .blocked:
            return .orange
        case .fail:
            return .red
        case .cancelled, .skipped:
            return .gray
        }
    }

    private func sourceCheckSummary(_ result: SourceCheckResult) -> String {
        if result.outcome == .success {
            return "校验通过"
        }
        return result.failureGroup ?? "校验失败"
    }

    private var emptySourceListText: String {
        if viewModel.errorMessage?.hasPrefix("书源读取失败：") == true {
            return "书源读取失败，请检查导入数据或重启后重试。"
        }
        if viewModel.sources.isEmpty {
            #if !SELF_SIGNED_FULL_ACCESS
            return "还没有书源，先导入一份 JSON 或载入样例。"
            #else
            return "还没有书源，请先导入书源文件。"
            #endif
        }
        return "当前分组没有书源。"
    }
}

private struct BatchImportResultView: View {
    let report: SourceImportReport
    @Environment(\.dismiss) private var dismiss
    @State private var showOnlyFailures = true

    private var displayedRows: [SourceValidationReport] {
        if showOnlyFailures {
            return report.reports.filter { !$0.passed }
        }
        return report.reports
    }

    var body: some View {
        CompatibleNavigationRoot {
            List {
                Section("汇总") {
                    summaryRow("总数", value: "\(report.reports.count)")
                    summaryRow("新增", value: "\(report.importedCount)")
                    summaryRow("更新", value: "\(report.updatedCount)")
                    summaryRow("失败", value: "\(report.failedCount)", valueColor: report.failedCount > 0 ? .red : .green)
                }

                Section("筛选") {
                    Toggle("仅显示失败项", isOn: $showOnlyFailures)
                }

                Section("明细（\(displayedRows.count)）") {
                    if displayedRows.isEmpty {
                        Text(showOnlyFailures ? "本次无失败项" : "暂无结果")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(displayedRows) { row in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(row.sourceAlias)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    Spacer()
                                    Text(row.passed ? "通过" : "失败")
                                        .font(.caption)
                                        .foregroundStyle(row.passed ? .green : .red)
                                }

                                if !row.errors.isEmpty {
                                    ForEach(row.errors, id: \.self) { error in
                                        Text("错误：\(error)")
                                            .font(.caption)
                                            .foregroundStyle(.red)
                                    }
                                }
                                if !row.warnings.isEmpty {
                                    ForEach(row.warnings, id: \.self) { warning in
                                        Text("警告：\(warning)")
                                            .font(.caption)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .appReadableListWidth()
            .inkScrollBackground()
            .navigationTitle("批量导入结果")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func summaryRow(_ title: String, value: String, valueColor: Color = .primary) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .foregroundStyle(valueColor)
                .monospacedDigit()
        }
    }
}
