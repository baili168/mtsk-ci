//
//  XBSNativeTool.swift
//  mtsk
//
//  `params.nativeTool`：StandarReader 的 `LCJSTool`（白皮书 §9.2），23 个方法，
//  另加真实书源里出现的 `Base64DecodeToString`（1084 源里 7 个源用到，应来自改版 App）。
//
//  JS 里的方法名由 JSExport 按 Objective-C 选择子自动生成，与官方完全一致：
//  `dataByAesDecryptWithBase64String(_:withKey:withIv:)` → `dataByAesDecryptWithBase64StringWithKeyWithIv`，
//  `set(_:cache:)` → `setCache`。改 Swift 签名就会改 JS 名，务必对照白皮书的表。
//
//  与官方有意不同的两处：
//  - Cookie 经注入的读取器取，默认读系统共享存储；接入网络层时换成按书源隔离的 Cookie（用户 10-18 的决定）；
//  - 文件读写只允许内核自己的缓存目录。官方允许任意路径，书源脚本就能读到 App 里别的数据。
//

import CryptoKit
import Foundation
import JavaScriptCore

@objc protocol XBSNativeToolExports: JSExport {
    // 诊断日志、类型转换、设备 ID
    func log(_ value: Any?)
    func log(_ value: Any?, withKey key: String?)
    func stringByObject(_ object: Any?) -> String?
    func deviceId() -> String
    func deviceIdWithTemplate(_ template: Any?, withSeparator separator: Any?) -> String?

    // Base64、摘要、AES
    func base64Encode(_ text: String?) -> String?
    func base64EncodeWithData(_ data: Any?) -> String?
    func base64Decode(_ text: String?) -> String?
    func md5Encode(_ text: String?) -> String?
    func sha1Encode(_ text: String?) -> String?
    func dataByAesDecryptWithData(_ data: Any?, withKey key: String?, withIv iv: String?) -> Data?
    func dataByAesDecryptWithBase64String(_ base64: String?, withKey key: String?, withIv iv: String?) -> Data?
    func dataByAesDecryptWithBase64Data(_ base64: Any?, withKey key: String?, withIv iv: String?) -> Data?
    // swiftlint:disable:next identifier_name
    func Base64DecodeToString(_ base64: Any?, _ key: Any?, _ transformation: Any?, _ iv: Any?) -> String?

    // Cookie 与键值缓存
    func cookieByKey(_ name: String?) -> String?
    func cookiesByUrl(_ url: String?) -> [[String: String]]
    func getCache(_ key: String?) -> Any?
    /// 官方 `-[LCJSTool set:cache:]` 第一个参数是键（必须是字符串），第二个是值：JS 里是 `setCache(key, value)`。
    func set(_ key: Any?, cache value: Any?)

    // 文件、解压、XPath 解析器
    func readFile(_ path: String?) -> Data?
    func readTxtFile(_ path: String?) -> String?
    func unzipFile(_ path: String?) -> String?
    func unzipFile(_ path: String?, withPassword password: String?) -> String?
    func allFilesAtPath(_ path: String?) -> [String]?
    // swiftlint:disable:next identifier_name
    func XPathParserWithSource(_ html: String?) -> XBSHTMLDocument?
}

/// Cookie 的来源。默认系统共享存储；网络层接入后换成按书源隔离的存储。
protocol XBSCookieReading: Sendable {
    func allCookies() -> [HTTPCookie]
    func cookies(for url: URL) -> [HTTPCookie]
}

struct XBSSharedCookieReader: XBSCookieReading {
    func allCookies() -> [HTTPCookie] { HTTPCookieStorage.shared.cookies ?? [] }
    func cookies(for url: URL) -> [HTTPCookie] { HTTPCookieStorage.shared.cookies(for: url) ?? [] }
}

/// `getCache` / `setCache` 的持久化（官方的 `cct_jscache`）与设备 ID。
final class XBSScriptStore: @unchecked Sendable {
    static let shared = XBSScriptStore(defaults: UserDefaults(suiteName: "xbs.jscache") ?? .standard)

    private let defaults: UserDefaults
    private let lock = NSLock()

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    func value(for key: String) -> Any? {
        lock.lock(); defer { lock.unlock() }
        return defaults.object(forKey: "cache." + key)
    }

    func set(_ value: Any, for key: String) {
        lock.lock(); defer { lock.unlock() }
        defaults.set(value, forKey: "cache." + key)
    }

    /// 按模板生成并持久化的随机 ID，同一模板每次取到同一个值。
    func deviceID(template: String, separator: String = "") -> String {
        lock.lock(); defer { lock.unlock() }
        // 原版的持久化键只包含模板，后续调用传入其他分隔符时也返回首次生成的值。
        let key = "deviceId.v2." + template
        if let existing = defaults.string(forKey: key) { return existing }
        let segments = separator.isEmpty ? [template] : template.components(separatedBy: separator)
        func alphabet(for segment: String) -> [Character] {
            switch segment.utf16.first {
            case 48: return Array("0123456789")
            case 97: return Array("abcdefghijklmnopqrstuvwxyz")
            case 65: return Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
            case 66: return Array("0123456789ABCDEF")
            default: return Array("0123456789abcdef")
            }
        }
        if let previous = defaults.string(forKey: "deviceId." + template) {
            let parts = separator.isEmpty ? [previous] : previous.components(separatedBy: separator)
            let valid = parts.count == segments.count && zip(parts, segments).allSatisfy { part, segment in
                part.utf16.count == segment.utf16.count && part.allSatisfy(alphabet(for: segment).contains)
            }
            if valid {
                defaults.set(previous, forKey: key)
                return previous
            }
        }
        let generated = segments.map { segment in
            let characters = alphabet(for: segment)
            return String((0..<segment.utf16.count).map { _ in characters.randomElement()! })
        }.joined(separator: separator)
        defaults.set(generated, forKey: key)
        return generated
    }
}

final class XBSNativeTool: NSObject, XBSNativeToolExports, @unchecked Sendable {
    /// `responseFormatType = "filePath"` 的落盘目录，也是文件类方法唯一允许访问的范围。
    static var defaultFileRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("xbs-lpnetcache", isDirectory: true)
    }

    let fileRoot: URL
    private let cookies: XBSCookieReading
    private let store: XBSScriptStore
    /// `getCache` / `setCache` 的键前缀：按书源隔离（见 `XBSSourcePartition`）。
    private let cacheNamespace: String
    private let privateSource: (namespace: String, fileRoot: URL)?
    private let anonymousSession: XBSAnonymousScriptSession?
    private let logSink: (String) -> Void

    init(
        cookies: XBSCookieReading = XBSSharedCookieReader(),
        store: XBSScriptStore = .shared,
        cacheNamespace: String = "",
        fileRoot: URL = XBSNativeTool.defaultFileRoot,
        privateSource: (namespace: String, fileRoot: URL)? = nil,
        anonymousSession: XBSAnonymousScriptSession? = nil,
        logSink: @escaping (String) -> Void = { _ in }
    ) {
        self.cookies = cookies
        self.store = store
        self.cacheNamespace = cacheNamespace
        self.fileRoot = fileRoot.standardizedFileURL
        self.privateSource = privateSource
        self.anonymousSession = anonymousSession
        self.logSink = logSink
        super.init()
    }

    // MARK: 日志与转换

    func log(_ value: Any?) { log(value, withKey: nil) }

    func log(_ value: Any?, withKey key: String?) {
        let text = stringByObject(value) ?? "null"
        logSink(key.map { "[\($0)] \(text)" } ?? text)
    }

    /// `parseObjectToString:`：Data 按 UTF-8 / GB18030 解码，数字转文本，字典 / 数组转 JSON。
    func stringByObject(_ object: Any?) -> String? {
        guard let object, !(object is NSNull) else { return nil }
        return XBSRuleEvaluator.stringValue(object)
    }

    func deviceId() -> String { store.deviceID(template: String(repeating: "b", count: 32)) }

    func deviceIdWithTemplate(_ template: Any?, withSeparator separator: Any?) -> String? {
        guard let template = template as? String, template.utf16.count <= 128 else { return deviceId() }
        guard !template.isEmpty else { return nil }
        return store.deviceID(template: template, separator: separator as? String ?? "")
    }

    // MARK: Base64 与摘要

    func base64Encode(_ text: String?) -> String? {
        text.map { Data($0.utf8).base64EncodedString() }
    }

    func base64EncodeWithData(_ data: Any?) -> String? {
        (data as? Data)?.base64EncodedString()
    }

    func base64Decode(_ text: String?) -> String? {
        guard let text, let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters) else { return nil }
        return XBSTextDecoder.decode(data)
    }

    func md5Encode(_ text: String?) -> String? {
        text.map { Insecure.MD5.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
    }

    func sha1Encode(_ text: String?) -> String? {
        text.map { Insecure.SHA1.hash(data: Data($0.utf8)).map { String(format: "%02x", $0) }.joined() }
    }

    // MARK: AES：CBC + PKCS7，密钥与 IV 按 UTF-8 取字节（白皮书 §9.2）

    func dataByAesDecryptWithData(_ data: Any?, withKey key: String?, withIv iv: String?) -> Data? {
        guard let data = data as? Data else { return nil }
        return decrypt(data, transformation: "AES/CBC/PKCS5Padding", key: key, iv: iv)
    }

    func dataByAesDecryptWithBase64String(_ base64: String?, withKey key: String?, withIv iv: String?) -> Data? {
        guard let base64, let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else { return nil }
        return dataByAesDecryptWithData(data, withKey: key, withIv: iv)
    }

    func dataByAesDecryptWithBase64Data(_ base64: Any?, withKey key: String?, withIv iv: String?) -> Data? {
        guard let encoded = base64 as? Data,
              let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters) else { return nil }
        return dataByAesDecryptWithData(data, withKey: key, withIv: iv)
    }

    /// 白皮书之外的方法：`Base64DecodeToString(result, key, "AES/CBC/PKCS5Padding", iv)`，Base64 → 解密 → 文本。
    func Base64DecodeToString(_ base64: Any?, _ key: Any?, _ transformation: Any?, _ iv: Any?) -> String? {
        guard let text = base64 as? String,
              let data = Data(base64Encoded: text, options: .ignoreUnknownCharacters),
              let plain = decrypt(data, transformation: (transformation as? String) ?? "AES/CBC/PKCS5Padding",
                                  key: key as? String, iv: iv as? String) else { return nil }
        return XBSTextDecoder.decode(plain)
    }

    private func decrypt(_ data: Data, transformation: String, key: String?, iv: String?) -> Data? {
        guard let key else { return nil }
        return try? CryptoBridge().decryptSymmetricData(
            data, transformation: transformation, key: Data(key.utf8), iv: Data((iv ?? "").utf8)
        )
    }

    // MARK: Cookie 与缓存

    func cookieByKey(_ name: String?) -> String? {
        guard let name else { return nil }
        return cookies.allCookies().first { $0.name == name }?.value
    }

    func cookiesByUrl(_ url: String?) -> [[String: String]] {
        guard let url, let parsed = URL(string: url) else { return [] }
        return cookies.cookies(for: parsed).map { ["name": $0.name, "value": $0.value] }
    }

    func getCache(_ key: String?) -> Any? {
        guard let key else { return nil }
        return store.value(for: cacheNamespace + key) ?? privateSource.flatMap { store.value(for: $0.namespace + key) }
            ?? anonymousSession?.value(for: key)
    }

    func set(_ key: Any?, cache value: Any?) {
        guard let key = key as? String, let value, !(value is NSNull) else { return }
        anonymousSession?.save(value, for: key)
        // UserDefaults 只能存属性列表；脚本对象一律转成 JSON 文本再存。
        if PropertyListSerialization.propertyList(value, isValidFor: .binary) {
            store.set(value, for: cacheNamespace + key)
        } else if let text = stringByObject(value) {
            store.set(text, for: cacheNamespace + key)
        }
    }

    // MARK: 文件

    func readFile(_ path: String?) -> Data? {
        allowedPath(path).flatMap { FileManager.default.contents(atPath: $0) }
    }

    func readTxtFile(_ path: String?) -> String? {
        readFile(path).flatMap { XBSTextDecoder.decode($0) }
    }

    func unzipFile(_ path: String?) -> String? { unzipFile(path, withPassword: nil) }

    /// 解压到 `<path>_uzip`，解压后删除原压缩包，返回解压目录（白皮书 §9.2）。
    func unzipFile(_ path: String?, withPassword password: String?) -> String? {
        guard let path = allowedPath(path) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else { return nil }
        let extracted = ArchiveManager().unzipFile(path: path, password: password)
        guard !extracted.isEmpty else { return nil }
        let destination = path + "_uzip"
        try? FileManager.default.removeItem(atPath: destination)
        guard (try? FileManager.default.moveItem(atPath: extracted, toPath: destination)) != nil else { return nil }
        try? FileManager.default.removeItem(atPath: path)
        return destination
    }

    func allFilesAtPath(_ path: String?) -> [String]? {
        guard let path = allowedPath(path),
              let enumerator = FileManager.default.enumerator(atPath: path) else { return nil }
        let root = URL(fileURLWithPath: path)
        return enumerator.compactMap { ($0 as? String).map { root.appendingPathComponent($0).path } }
    }

    /// 只放行内核缓存目录之内的路径（解析 `..` 之后再比较）。
    private func allowedPath(_ path: String?) -> String? {
        guard let path, !path.isEmpty else { return nil }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        let roots = [fileRoot, privateSource?.fileRoot].compactMap { $0 }
        return roots.contains {
            let root = $0.resolvingSymlinksInPath().standardizedFileURL.path
            return resolved == root || resolved.hasPrefix(root + "/")
        } ? resolved : nil
    }

    // MARK: XPath

    func XPathParserWithSource(_ html: String?) -> XBSHTMLDocument? {
        html.flatMap { XBSHTMLDocument(html: $0) }
    }
}
