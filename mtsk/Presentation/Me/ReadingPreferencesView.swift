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
    @AppStorage("bs_shiDu") private var showTrialHint = false
    @AppStorage("changLiang") private var keepScreenOn = false
    @AppStorage("tr_useLongPress") private var longPressSelectText = true
    @AppStorage("autoRead") private var autoRead = false
    
    var body: some View {
        Form {
            Section {
                Toggle("试读提示", isOn: $showTrialHint)
            } footer: {
                Text("首次阅读时显示试读章节数量提示")
            }
            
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

            Section {
                Toggle("启动后继续上次阅读", isOn: $autoRead)
            } footer: {
                Text("App 启动后自动打开上次阅读的书籍，并从已保存的进度继续。默认关闭。")
            }
            
            Section {
                NavigationLink("词典规则") {
                    ReaderDictionaryRulesView()
                }
            } header: {
                Text("高级设置")
            } footer: {
                Text("更多外观、语音、内容过滤设置可在阅读页内工具栏中调整")
            }
        }
        .navigationTitle("阅读偏好")
        .navigationBarTitleDisplayMode(.inline)
    }
}
