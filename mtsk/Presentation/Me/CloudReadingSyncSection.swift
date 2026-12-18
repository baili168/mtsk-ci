//
//  CloudReadingSyncSection.swift
//  mtsk
//
//  CloudKit 多端同步：独立于 iCloud 压缩包备份的「iCloud 同步」开关——
//  只同步阅读进度和划线/笔记这两类轻量元数据（不含正文缓存、封面大图）。
//  App Store/TestFlight 构建保留 Pro 门禁；自签/TrollStore 构建只看安装方式
//  是否保留 iCloud 能力，普通重签剥离 entitlement 时明确显示不可用。
//

import SwiftUI

struct CloudReadingSyncSection: View {
    @EnvironmentObject private var container: DependencyContainer
    @ObservedObject private var engine = CloudKitReadingSyncEngine.shared
    @State private var paywall: PremiumFeature?
    @State private var accessError: String?

    var body: some View {
        Section {
            LabeledContent("iCloud 账户") {
                Text(engine.availability.accountStatusText)
                    .foregroundStyle(engine.availability.canSync ? Color.secondary : Color.orange)
            }
            LabeledContent("上次同步") {
                Text(lastSyncText)
                    .foregroundStyle(.secondary)
            }

            Toggle("启用 iCloud 同步", isOn: Binding(
                get: { engine.isEnabled },
                set: { newValue in
                    accessError = nil
                    if !newValue {
                        engine.isEnabled = false
                        return
                    }
                    guard engine.availability.canSync else {
                        accessError = engine.availability.message
                        return
                    }
                    Task {
                        do {
                            // App Store/TestFlight 保留 Pro 门禁；自签/全功能包只看能力，
                            // 不在能力不可用时再弹一个无法解决的付费页。
                            if PremiumBuildPolicy.current != .selfSigned {
                                try await container.premiumGate.requireResolved(.iCloudBackup)
                            }
                            engine.isEnabled = true
                        } catch is PremiumRequiredError {
                            paywall = .iCloudBackup
                        } catch {
                            accessError = error.localizedDescription
                        }
                    }
                }
            ))
            .accessibilityIdentifier("cloudSync.reading.toggle")
            .disabled(!engine.availability.canSync)

            Button {
                Task { await engine.syncNow() }
            } label: {
                Label("立即同步", systemImage: "arrow.triangle.2.circlepath.icloud")
            }
            .accessibilityIdentifier("cloudSync.reading.now")
            .disabled(!engine.isEnabled || !engine.availability.canSync || engine.status == .syncing)

            if let accessError {
                Text(accessError).font(.footnote).foregroundStyle(.red)
            } else if let message = engine.availability.message {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .accessibilityIdentifier("cloudSync.reading.unavailable")
            } else {
                statusLine
            }
        } header: {
            Text("iCloud 同步")
        } footer: {
            Text("在这台和其它登录同一 iCloud 账号的设备之间，自动同步阅读进度与划线笔记；不含正文缓存与本地书原件。只同步新增和更新，暂不同步删除。当前安装方式不支持 iCloud 时，功能会明确显示不可用，阅读数据仍保存在本机。")
        }
        .premiumPaywallSheet(feature: $paywall)
        .task { await engine.refreshAvailability() }
    }

    private var lastSyncText: String {
        guard let date = engine.lastSyncAt else { return String(localized: "尚未同步") }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    @ViewBuilder
    private var statusLine: some View {
        switch engine.status {
        case .idle:
            EmptyView()
        case .syncing:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("正在同步…")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        case .succeeded(let date):
            Text("上次同步：\(date.formatted(date: .abbreviated, time: .shortened))")
                .font(.footnote)
                .foregroundStyle(.secondary)
        case .failed(let message):
            Text("同步失败：\(message)")
                .font(.footnote)
                .foregroundStyle(.red)
        }
    }
}

/// 设置 →「iCloud 同步」的独立页面。复用 `CloudReadingSyncSection`，
/// 不再维护第二套同步状态或另一个 CloudKit 栈。
struct ICloudSyncSettingsPage: View {
    var body: some View {
        List {
            CloudReadingSyncSection()
        }
        .appReadableListWidth()
        .inkScrollBackground()
        .navigationTitle("iCloud 同步")
        .navigationBarTitleDisplayMode(.inline)
        .hidesNavigationBarCompat(false)
    }
}
