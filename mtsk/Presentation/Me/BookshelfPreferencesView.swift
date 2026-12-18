//
//  BookshelfPreferencesView.swift
//  mtsk
//
//  书架偏好设置页 - 从 MeTabView 拆分
//  注意：此组件已创建但尚未在 MeTabView 中集成
//

import SwiftUI

struct BookshelfPreferencesView: View {
    @AppStorage("bs_sortType") private var sortTypeRaw = BookshelfSortMode.mixed.rawValue
    @AppStorage("bs_updateType") private var updateTypeRaw = BookshelfUpdatePolicy.everyHalfHour.rawValue
    @AppStorage("autoRead") private var autoRead = false
    @AppStorage("bs_tapCoverOpensDetail") private var tapCoverOpensDetail = false
    @AppStorage("bs_showUpdateBadge") private var showsUpdateBadge = true
    
    var body: some View {
        Form {
            Section {
                Picker("排序方式", selection: $sortTypeRaw) {
                    ForEach(BookshelfSortMode.allCases) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
            } footer: {
                Text("控制书架上书籍的默认排列顺序")
            }
            
            Section {
                Picker("更新策略", selection: $updateTypeRaw) {
                    ForEach(BookshelfUpdatePolicy.allCases) { policy in
                        Text(policy.title).tag(policy.rawValue)
                    }
                }
            } footer: {
                Text("设置书架书籍自动检查更新的频率")
            }
            
            Section {
                Toggle("启动后继续上次阅读", isOn: $autoRead)
            } footer: {
                Text("App 启动后自动打开上次阅读的书籍")
            }
            
            Section("操作方式") {
                Toggle("点击书封进入详情页", isOn: $tapCoverOpensDetail)
                    .accessibilityIdentifier("settings.bookshelf.tapDetail")
                
                Toggle("显示书架更新标记", isOn: $showsUpdateBadge)
                    .accessibilityIdentifier("settings.bookshelf.updateBadge")
            }
        }
        .navigationTitle("书架设置")
        .navigationBarTitleDisplayMode(.inline)
    }
}
