//
//  CloudReadingSyncSection.swift
//  mtsk
//
//  CloudKit 多端同步 PR7：独立于 iCloud 压缩包备份的「多设备实时同步」开关——
//  只同步阅读进度和划线/笔记这两类轻量元数据（不含正文缓存、封面大图），
//  默认关闭，和 iCloud 备份一样需要 Pro（同一个「iCloud 相关」权益桶）。
//

#if !SELF_SIGNED_FULL_ACCESS
import SwiftUI

struct CloudReadingSyncSection: View {
    @EnvironmentObject private var container: DependencyContainer
    @ObservedObject private var engine = CloudKitReadingSyncEngine.shared
    @State private var paywall: PremiumFeature?
    @State private var accessError: String?

    var body: some View {
        Section {
            Toggle("多设备实时同步", isOn: Binding(
                get: { engine.isEnabled },
                set: { newValue in
                    accessError = nil
                    if !newValue {
                        engine.isEnabled = false
                        return
                    }
                    Task {
                        do {
                            try await container.premiumGate.requireResolved(.iCloudBackup)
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

            if engine.isEnabled {
                Button {
                    Task { await engine.syncNow() }
                } label: {
                    Label("立即同步", systemImage: "arrow.triangle.2.circlepath.icloud")
                }
                .accessibilityIdentifier("cloudSync.reading.now")

            }
            if let accessError {
                Text(accessError).font(.footnote).foregroundStyle(.red)
            } else {
                statusLine
            }
        } header: {
            Text("多设备同步")
        } footer: {
            Text("在这台和其它登录同一 iCloud 账号的设备之间，自动同步阅读进度与划线笔记；不含正文缓存与本地书原件。只同步新增和更新，暂不同步删除。")
        }
        .premiumPaywallSheet(feature: $paywall)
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
#endif
