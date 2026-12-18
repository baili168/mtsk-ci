//
//  ReadingPreferencesView.swift
//  mtsk
//
//  阅读偏好设置页 - 从 MeTabView 拆分
//  注意：此组件已创建但尚未在 MeTabView 中集成
//

import SwiftUI

struct ReadingPreferencesView: View {
    @AppStorage("bs_autoAddOnRead") private var autoAddOnRead = false
    @AppStorage("changLiang") private var keepScreenOn = false
    @AppStorage("tr_useLongPress") private var longPressSelectText = true
    
    var body: some View {
        Form {
            Section {
                Toggle("开始阅读自动加入书架", isOn: $autoAddOnRead)
            } footer: {
                Text("打开书籍阅读后自动添加到书架")
            }
            
            Section {
                Toggle("阅读时屏幕常亮", isOn: $keepScreenOn)
            } footer: {
                Text("阅读页面保持屏幕不自动熄灭")
            }
            
            Section {
                Toggle("文本阅读界面长按选择文字", isOn: $longPressSelectText)
            } footer: {
                Text("关闭后改为双击选择文字")
            }
        }
        .navigationTitle("阅读偏好")
        .navigationBarTitleDisplayMode(.inline)
    }
}
