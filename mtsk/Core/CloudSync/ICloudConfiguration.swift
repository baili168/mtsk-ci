//
//  ICloudConfiguration.swift
//  mtsk
//
//  iCloud 容器标识来自构建配置（Config/Version.xcconfig 的
//  MTSK_ICLOUD_CONTAINER_ID），不要再在 Swift 里写死某一个团队容器。
//  值为空或仍是未展开的 $(...) 时，视为当前构建未启用 iCloud。
//

import Foundation

enum ICloudConfiguration {
    static let containerIdentifier: String = {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "MTSKICloudContainerIdentifier") as? String) ?? ""
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty, !value.contains("$(") { return value }
        // Older archives may not have the custom key; the ubiquitous container
        // dictionary still names the same container in Info.plist.
        if let containers = Bundle.main.object(forInfoDictionaryKey: "NSUbiquitousContainers") as? [String: Any],
           let key = containers.keys.first, !key.isEmpty, !key.contains("$(") {
            return key
        }
        return ""
    }()

    static var isConfigured: Bool { !containerIdentifier.isEmpty }
}
