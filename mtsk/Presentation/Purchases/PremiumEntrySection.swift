//
//  PremiumEntrySection.swift
//  mtsk
//
//  设置页顶部的 Pro 入口。是否显示由 `PremiumAvailability.isEntryVisible` 控制（正式版可见）。
//

import SwiftUI

struct PremiumEntrySection: View {
    @ObservedObject var store: EntitlementStore

    #if SELF_SIGNED_FULL_ACCESS
    var body: some View { EmptyView() }
    #else
    var body: some View {
        Section {
            NavigationLink {
                PremiumPaywallView(store: store)
            } label: {
                HStack {
                    Label("红笺墨语 Pro", systemImage: "crown")
                        .foregroundStyle(.primary)
                    Spacer()
                    Text(statusText)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("settings.premium")
        } footer: {
            Text(store.isSelfSignedBuild
                 ? String(localized: "此自签版本已开放全部功能，无需购买。")
                 : store.proAccessSource == .testFlight
                 ? String(localized: "测试期间可直接使用 Pro 功能；正式版按购买权益解锁。")
                 : String(localized: "解锁多人朗读、自定义第三方听书语音与语音包、官方模型不限时长听书，以及灯下主题、自定义主题与字体、备份导出等权益。阅读、书源与 iOS 系统朗读保持免费。"))
        }
    }

    private var statusText: String {
        [store.proStatusText, store.has(.aiListening) ? PremiumEntitlement.aiListening.title : ""]
            .filter { !$0.isEmpty }.joined(separator: "、")
    }
    #endif
}
