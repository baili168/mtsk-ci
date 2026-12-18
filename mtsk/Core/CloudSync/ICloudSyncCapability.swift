//
//  ICloudSyncCapability.swift
//  mtsk
//
//  安装方式能力检测：TrollStore/巨魔安装保留二进制 entitlements，iCloud 可用；
//  AltStore/Sideloadly 等普通重签会剥离 iCloud entitlement，此时必须明确显示
//  不可用，不能把失败伪装成同步成功。
//

import CloudKit
import Foundation

enum ICloudSyncAvailability: Equatable {
    case checking
    case available
    case unsupported
    case temporarilyUnavailable(String)

    var canSync: Bool {
        if case .available = self { return true }
        return false
    }

    var accountStatusText: String {
        switch self {
        case .checking: return String(localized: "正在检查…")
        case .available: return String(localized: "已登录 iCloud")
        case .unsupported: return String(localized: "未登录或不可用")
        case .temporarilyUnavailable: return String(localized: "暂时不可用")
        }
    }

    var message: String? {
        switch self {
        case .checking, .available:
            return nil
        case .unsupported:
            return String(localized: "当前安装方式未包含 iCloud 能力，此安装方式不支持 iCloud 同步。若已登录 iCloud 仍显示此提示，说明当前签名/重签工具剥离了 iCloud 权限。阅读进度和笔记仍保存在本机，可通过本地备份或 WebDAV 迁移。")
        case .temporarilyUnavailable(let reason):
            return String(localized: "iCloud 暂时不可用：\(reason)")
        }
    }
}

enum ICloudSyncCapability {
    /// Only probes APIs that are safe without an iCloud entitlement.
    ///
    /// `ubiquityIdentityToken` and the ubiquity container URL both return nil when
    /// the running signature has no iCloud entitlement, so this never constructs a
    /// CloudKit container that could trap on a re-signed build.
    static func probe(containerIdentifier: String = ICloudConfiguration.containerIdentifier) async -> ICloudSyncAvailability {
        guard !containerIdentifier.isEmpty else { return .unsupported }
        let result = await Task.detached(priority: .utility) { () -> (url: URL?, signedIn: Bool) in
            let url = FileManager.default.url(forUbiquityContainerIdentifier: containerIdentifier)
            return (url, FileManager.default.ubiquityIdentityToken != nil)
        }.value
        if result.url != nil { return .available }
        if result.signedIn {
            // The identity token is non-nil, so this process definitely carries an
            // iCloud entitlement; asking CloudKit is safe here.
            do {
                switch try await CKContainer(identifier: containerIdentifier).accountStatus() {
                case .available:
                    return .available
                case .noAccount:
                    return .unsupported
                case .restricted:
                    return .temporarilyUnavailable(String(localized: "iCloud 访问受限。"))
                case .temporarilyUnavailable:
                    return .temporarilyUnavailable(String(localized: "iCloud 暂时不可用，请稍后重试。"))
                case .couldNotDetermine:
                    return .temporarilyUnavailable(String(localized: "暂时无法确认 iCloud 账户状态。"))
                @unknown default:
                    return .unsupported
                }
            } catch let error as CKError where error.code == .missingEntitlement {
                return .unsupported
            } catch {
                return .temporarilyUnavailable(error.localizedDescription)
            }
        }
        return .unsupported
    }
}
