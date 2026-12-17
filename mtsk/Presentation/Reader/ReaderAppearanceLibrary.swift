import CoreText
import ImageIO
import SwiftUI
import UIKit

enum ReaderBackgroundStyle: Int, Codable, CaseIterable, Identifiable {
    case fill = 0, stretch = 1, tile = 2
    var id: Int { rawValue }
    var title: String {
        switch self {
        case .fill: return "等比例铺满"
        case .stretch: return "拉伸铺满"
        case .tile: return "平铺"
        }
    }
}

struct ReaderImportedFont: Codable, Identifiable, Equatable {
    let id: UUID
    let title: String
    let fileName: String
    let postScriptName: String
    var option: ReaderFontOption {
        .init(title: title, fontName: postScriptName, detail: "已导入", previewImage: nil)
    }
}

struct ReaderImportedTheme: Codable, Identifiable, Equatable {
    let id: UUID
    let storageIndex: Int
    var title: String
    var imageFileName: String?
    var bundledImageName: String?
    var style: ReaderBackgroundStyle
    var backgroundHex: String
    var textHex: String
    var secondaryHex: String
    /// 背景图浓度；旧清单里没有这个字段，解码为 nil（按主题明暗取默认）。
    var imageOpacity: Double?

    var option: ReaderThemeOption {
        let background = ReaderAppearanceColor.uiColor(backgroundHex)
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        background.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return ReaderThemeOption(
            id: id.uuidString, title: title,
            textColor: Color(uiColor: ReaderAppearanceColor.uiColor(textHex)),
            subTextColor: Color(uiColor: ReaderAppearanceColor.uiColor(secondaryHex)),
            fallbackBackgroundColor: Color(uiColor: background),
            isDark: red * 0.2126 + green * 0.7152 + blue * 0.0722 < 0.4,
            storageIndex: storageIndex, shouldTileImage: style == .tile,
            customImageFileName: imageFileName, customBundledImageName: bundledImageName,
            backgroundStyle: style, isCustom: true, imageOpacity: imageOpacity
        )
    }
}

enum ReaderAppearanceError: LocalizedError {
    case invalid(String)
    var errorDescription: String? {
        switch self { case .invalid(let message): return message }
    }
}

enum ReaderAppearanceColor {
    static func normalized(_ value: String) throws -> String {
        var hex = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "").uppercased()
        // 三位简写（如 FA0）按 CSS 习惯展开为 FFAA00。
        if hex.count == 3, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) {
            hex = hex.map { "\($0)\($0)" }.joined()
        }
        guard hex.count == 6, hex.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            throw ReaderAppearanceError.invalid("颜色请输入六位十六进制值，例如 FFFFFF（也可输入三位简写，如 FFF）。")
        }
        return hex
    }

    static func uiColor(_ hex: String) -> UIColor {
        let value = UInt32(hex, radix: 16) ?? 0
        return UIColor(red: CGFloat((value >> 16) & 255) / 255,
                       green: CGFloat((value >> 8) & 255) / 255,
                       blue: CGFloat(value & 255) / 255, alpha: 1)
    }

    /// 与 `ReaderImportedTheme.option` 相同的明暗判断（相对亮度 < 0.4 视为深色）。
    static func isDark(_ hex: String) -> Bool {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        uiColor(hex).getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        return red * 0.2126 + green * 0.7152 + blue * 0.0722 < 0.4
    }

    static func hex(_ color: UIColor, over background: UIColor? = nil) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        if let background {
            var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
            background.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
            r = r * a + br * (1 - a)
            g = g * a + bg * (1 - a)
            b = b * a + bb * (1 - a)
        }
        return String(format: "%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    static func referenceColor(_ value: Any?, fallback: String) throws -> String {
        guard let value else { return fallback }
        if let text = value as? String {
            if text.isEmpty { return fallback }
            if !text.contains(",") { return try normalized(text) }
            let components = text.split(separator: ",", omittingEmptySubsequences: false)
            guard components.count == 3 else { throw ReaderAppearanceError.invalid("主题颜色格式无效。") }
            return try rgb(components.map { Double($0.trimmingCharacters(in: .whitespaces)) })
        }
        if let components = value as? [NSNumber], components.count == 3 {
            return try rgb(components.map { $0.doubleValue })
        }
        throw ReaderAppearanceError.invalid("主题颜色格式无效。")
    }

    private static func rgb(_ values: [Double?]) throws -> String {
        guard values.allSatisfy({ value in value.map { $0.isFinite && (0...255).contains($0) } ?? false }) else {
            throw ReaderAppearanceError.invalid("主题 RGB 颜色必须在 0 到 255 之间。")
        }
        return values.map { String(format: "%02X", Int($0!.rounded())) }.joined()
    }

    static func referenceRGB(_ hex: String) -> String {
        let value = UInt32(hex, radix: 16) ?? 0
        return "\((value >> 16) & 255),\((value >> 8) & 255),\(value & 255)"
    }
}

/// Files and their manifest live together. Selections retain the existing preference keys.
@MainActor
final class ReaderAppearanceLibrary: ObservableObject {
    static let shared = ReaderAppearanceLibrary()
    @Published private(set) var fonts: [ReaderImportedFont] = []
    @Published private(set) var themes: [ReaderImportedTheme] = []
    @Published private(set) var loadError: String?
    @Published private(set) var resourceWarnings: [String] = []
    private let directory: URL
    private let defaults: UserDefaults
    private let premiumGateOverride: PremiumGate?
    private var nextThemeIndex = -1
    private let imageCache = NSCache<NSString, UIImage>()
    private var importingFontNames: Set<String> = []

    private struct Manifest: Codable {
        var fonts: [ReaderImportedFont]
        var themes: [ReaderImportedTheme]
        var nextThemeIndex: Int
    }

    init(directory: URL? = nil, defaults: UserDefaults = .standard, premiumGate: PremiumGate? = nil) {
        self.defaults = defaults
        self.premiumGateOverride = premiumGate
        self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ReaderAppearance", isDirectory: true)
        imageCache.totalCostLimit = 32 * 1024 * 1024
        imageCache.countLimit = 24
        dimmedImageCache.totalCostLimit = 16 * 1024 * 1024
        dimmedImageCache.countLimit = 16
        do {
            try FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
            let manifestURL = self.directory.appendingPathComponent("manifest.json")
            if FileManager.default.fileExists(atPath: manifestURL.path) {
                let manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: manifestURL))
                guard manifest.nextThemeIndex < 0,
                      Set(manifest.themes.map(\.storageIndex)).count == manifest.themes.count,
                      manifest.themes.allSatisfy({ $0.storageIndex < 0 && $0.storageIndex > manifest.nextThemeIndex }) else {
                    throw ReaderAppearanceError.invalid("主题资源索引损坏。")
                }
                // Never resolve paths supplied by a manifest outside this resource directory.
                for font in manifest.fonts { _ = try resourceURL(font.fileName) }
                for theme in manifest.themes {
                    if let name = theme.imageFileName { _ = try resourceURL(name) }
                    _ = try ReaderAppearanceColor.normalized(theme.backgroundHex)
                    _ = try ReaderAppearanceColor.normalized(theme.textHex)
                    _ = try ReaderAppearanceColor.normalized(theme.secondaryHex)
                }
                fonts = manifest.fonts
                themes = manifest.themes
                nextThemeIndex = manifest.nextThemeIndex
                for font in fonts {
                    do { try registerFont(at: resourceURL(font.fileName), expectedName: font.postScriptName) }
                    catch { resourceWarnings.append("\(font.title)：字体无法恢复，可切换字体后删除并重新导入。") }
                }
                for theme in themes {
                    if let name = theme.imageFileName, !FileManager.default.fileExists(atPath: try resourceURL(name).path) {
                        resourceWarnings.append("\(theme.title)：背景图片缺失，暂时使用背景颜色。")
                    }
                }
            }
        } catch { loadError = "阅读资源恢复失败：\(error.localizedDescription)" }
    }

    private var availablePresetFonts: [ReaderFontOption] {
        let importedNames = Set(fonts.map(\.postScriptName))
        // A preset name may become available only because its file was imported.
        // Keep it under the imported entry so it has one row and follows the font entitlement.
        return ReaderFontOption.presets.filter { $0.isAvailable && !importedNames.contains($0.fontName) }
    }

    /// 各处字体选择器只列出当前能加载的字体；导入的字体沿用 Pro 权益。
    var fontOptions: [ReaderFontOption] {
        let presets = availablePresetFonts
        if let gate = PremiumGate.current, !gate.allows(.customFonts) { return presets }
        return presets + fonts.map(\.option).filter(\.isAvailable)
    }

    /// 管理页保留已导入的记录，用户可以处理损坏或缺失的字体文件。
    var allFontOptions: [ReaderFontOption] { availablePresetFonts + fonts.map(\.option) }
    var themeOptions: [ReaderThemeOption] { ReaderThemeOption.presets + themes.map(\.option) }
    func theme(for index: Int) -> ReaderThemeOption {
        themes.first(where: { $0.storageIndex == index })?.option ?? .option(forStorageIndex: index)
    }

    private var wallpaperGate: PremiumGate? { premiumGateOverride ?? PremiumGate.current }

    func requireWallpaperAccess() async throws {
        try Task.checkCancellation()
        try await wallpaperGate?.requireResolved(.readerWallpaper)
    }

    func requireThemeSelection(_ option: ReaderThemeOption) async throws {
        try Task.checkCancellation()
        if option.requiresProWallpaper {
            try await requireWallpaperAccess()
        }
    }

    /// Retain the active background. Day/night shortcuts can restore a saved
    /// alternative wallpaper only while the reader has access to it.
    func canRestoreTheme(_ option: ReaderThemeOption) -> Bool {
        !option.requiresProWallpaper || wallpaperGate?.allows(.readerWallpaper) != false
    }

    func preferredNightPaper(for preferences: ReaderPreferencesStore) -> ReaderThemeOption? {
        guard let index = preferences.preferredNightThemeIndex else { return nil }
        let option = theme(for: index)
        return option.storageIndex == index && option.isDark && canRestoreTheme(option) ? option : nil
    }

    func readingTheme(for preferences: ReaderPreferencesStore, systemScheme: ColorScheme?,
                      appTheme: AppTheme = .current) -> ReaderThemeOption {
        if let isDark = preferences.bookAppearanceIsDark {
            return bookAppearanceTheme(for: preferences.themeIndex, isDark: isDark)
        }
        let selected = theme(for: preferences.themeIndex)
        let targetDark = preferences.autoDarkMode ? systemScheme.map { $0 == .dark } : nil
        if !canDisplayTheme(selected) {
            return .option(forStorageIndex: (targetDark ?? selected.isDark) ? 11 : 12)
        }
        guard let dark = targetDark else { return selected }
        guard selected.isDark != dark else { return selected }

        let usesYelanPaper = appTheme.id == AppTheme.yelanID && selected.isYelanPaper
        if dark, let night = preferredNightPaper(for: preferences),
           !usesYelanPaper || night.isYelanPaper { return night }
        let previous = theme(for: preferences.previousThemeIndex)
        if previous.isDark == dark, canRestoreTheme(previous),
           !usesYelanPaper || previous.isYelanPaper { return previous }
        if appTheme.id == AppTheme.blackHoleID {
            return .option(forStorageIndex: dark ? ReaderThemeOption.blackHoleNightIndex : ReaderThemeOption.blackHoleDayIndex)
        }
        let chrome = ReaderChromeAppearanceKind(appTheme.layout.readerChrome)
        let id = dark ? chrome.defaultNightThemeID : chrome.defaultDayThemeID
        let fallback = ReaderThemeOption.presets.first { $0.id == id } ?? selected
        return canDisplayTheme(fallback) ? fallback : .option(forStorageIndex: dark ? 11 : 12)
    }

    private func canDisplayTheme(_ option: ReaderThemeOption) -> Bool {
        guard option.isYelanPaper, let gate = wallpaperGate,
              gate.entitlements.hasResolvedAccess(to: .readerWallpaper) else { return true }
        return gate.allows(.readerWallpaper)
    }

    func bookAppearanceTheme(for index: Int, isDark: Bool) -> ReaderThemeOption {
        let option = theme(for: index)
        if option.storageIndex == index, option.isDark == isDark, canRestoreTheme(option) {
            return option
        }
        return .option(forStorageIndex: isDark ? 11 : 12)
    }

    /// Explicitly choosing paper in the opposite scheme switches to manual
    /// appearance. Choosing paper in the current scheme keeps automatic mode.
    func selectReadingTheme(_ selected: ReaderThemeOption, for preferences: ReaderPreferencesStore,
                            systemScheme: ColorScheme?) async throws {
        try await requireThemeSelection(selected)
        if preferences.applyBookAppearanceTheme(selected) { return }
        if preferences.autoDarkMode, let systemScheme, selected.isDark != (systemScheme == .dark) {
            preferences.autoDarkMode = false
        }
        let previous = theme(for: preferences.themeIndex)
        if selected.isDark { preferences.preferredNightThemeIndex = selected.storageIndex }
        if previous.isDark != selected.isDark {
            preferences.previousThemeIndex = previous.storageIndex
        }
        preferences.themeIndex = selected.storageIndex
    }

    func fontURL(for name: String) -> URL? {
        guard let font = fonts.first(where: { $0.postScriptName == name }) else { return nil }
        return try? resourceURL(font.fileName)
    }

    private func resourceURL(_ name: String) throws -> URL {
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\") else {
            throw ReaderAppearanceError.invalid("资源文件名无效。")
        }
        return directory.appendingPathComponent(name)
    }

    private func save(fonts: [ReaderImportedFont], themes: [ReaderImportedTheme], nextIndex: Int) throws {
        guard loadError == nil else { throw ReaderAppearanceError.invalid(loadError!) }
        let manifest = Manifest(fonts: fonts, themes: themes, nextThemeIndex: nextIndex)
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"), options: .atomic)
        self.fonts = fonts
        self.themes = themes
        nextThemeIndex = nextIndex
    }

    /// 思源黑体/宋体、Noto Sans CJK、霞鹜文楷等完整中文字体单文件常达 100MB~200MB。
    /// 支持高达 300MB 的字体文件导入。
    nonisolated static let maximumFontFileSize = 300 * 1024 * 1024

    private struct PreparedFontMetadata: Sendable {
        let ext: String
        let postScriptName: String
        let title: String
    }

    nonisolated private static func inspectFontFile(at url: URL) throws -> PreparedFontMetadata {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }

        let sizeValues = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard sizeValues.isRegularFile == true,
              let count = sizeValues.fileSize,
              count > 0,
              count <= maximumFontFileSize else {
            throw ReaderAppearanceError.invalid("请选择有效文件，文件大小不能超过 \(maximumFontFileSize / 1024 / 1024) MB。")
        }

        // 仅读取前 512 字节校验魔数与扩展名，杜绝 100MB+ 大字体全量读入内存
        let headerData: Data
        do {
            let handle = try FileHandle(forReadingFrom: url)
            headerData = (try handle.read(upToCount: 512)) ?? Data()
            try? handle.close()
        } catch {
            throw ReaderAppearanceError.invalid("读取字体文件失败：\(error.localizedDescription)")
        }

        guard let ext = fontExtension(pathExtension: url.pathExtension, data: headerData) else {
            throw ReaderAppearanceError.invalid("请选择 TTF、OTF 或 TTC 字体。")
        }

        // 使用 CGDataProvider(url:) 实现系统级内存映射（mmap），不将整份 100M+ 字体加载到堆内存
        guard let provider = CGDataProvider(url: url as CFURL),
              let font = CGFont(provider),
              let rawPostScriptName = font.postScriptName else {
            throw ReaderAppearanceError.invalid("字体文件损坏或不受支持。")
        }

        let postScriptName = rawPostScriptName as String
        let resolvedTitle: String
        if let fullName = font.fullName as String?, !fullName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            resolvedTitle = fullName.trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            resolvedTitle = url.deletingPathExtension().lastPathComponent
        }

        return PreparedFontMetadata(ext: ext, postScriptName: postScriptName, title: resolvedTitle)
    }

    nonisolated static func readFile(_ url: URL, maximum: Int = 32 * 1024 * 1024) throws -> Data {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard size.isRegularFile == true, let count = size.fileSize, count > 0, count <= maximum else {
            throw ReaderAppearanceError.invalid("请选择有效文件，文件大小不能超过 \(maximum / 1024 / 1024) MB。")
        }
        let data = try Data(contentsOf: url)
        guard data.count <= maximum else { throw ReaderAppearanceError.invalid("文件过大。") }
        return data
    }

    private func registerFont(at url: URL, expectedName: String) throws {
        _ = try Self.registerFontFile(at: url)
        guard UIFont(name: expectedName, size: 20) != nil || CTFontCreateWithName(expectedName as CFString, 20, nil) != nil else {
            throw ReaderAppearanceError.invalid("字体注册失败，请选择有效的 TTF、OTF 或 TTC 字体。")
        }
    }

    nonisolated private static func registerFontFile(at url: URL) throws -> Bool {
        var error: Unmanaged<CFError>?
        let registered = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        let registrationError = error?.takeRetainedValue()
        guard registered || registrationError.map({ CFErrorGetCode($0) == CTFontManagerError.alreadyRegistered.rawValue }) == true else {
            throw ReaderAppearanceError.invalid("字体注册失败，请选择有效的 TTF、OTF 或 TTC 字体。")
        }
        return registered
    }

    @discardableResult
    func importFont(_ url: URL, reusingExisting: Bool = false) async throws -> ReaderImportedFont {
        try await PremiumGate.current?.requireResolved(.customFonts)
        let metadata = try await Task.detached {
            try Self.inspectFontFile(at: url)
        }.value
        try Task.checkCancellation()
        try PremiumGate.current?.require(.customFonts)
        let name = metadata.postScriptName
        if let existing = fonts.first(where: { $0.postScriptName == name }) {
            guard reusingExisting else { throw ReaderAppearanceError.invalid("这个字体已经导入。") }
            return existing
        }
        guard importingFontNames.insert(name).inserted else {
            throw ReaderAppearanceError.invalid("正在导入这个字体，请稍候。")
        }
        defer { importingFontNames.remove(name) }
        let id = UUID()
        let fileName = "\(id.uuidString).\(metadata.ext)"
        let target = try resourceURL(fileName)
        // 复制与注册大字体在后台线程执行：利用 APFS copy-on-write 瞬间完成，内存占用近乎为零
        let didRegister = try await Task.detached {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            do {
                if FileManager.default.fileExists(atPath: target.path) {
                    try FileManager.default.removeItem(at: target)
                }
                try FileManager.default.copyItem(at: url, to: target)
                return try Self.registerFontFile(at: target)
            } catch {
                try? FileManager.default.removeItem(at: target)
                throw error
            }
        }.value
        do {
            try Task.checkCancellation()
            try PremiumGate.current?.require(.customFonts)
            guard UIFont(name: name, size: 20) != nil else {
                throw ReaderAppearanceError.invalid("字体注册失败，请选择有效的 TTF、OTF 或 TTC 字体。")
            }
            let result = ReaderImportedFont(id: id, title: metadata.title,
                                            fileName: fileName, postScriptName: name)
            try save(fonts: fonts + [result], themes: themes, nextIndex: nextThemeIndex)
            return result
        } catch {
            // A failed manifest write must not leave a process-only imported font behind.
            await Task.detached {
                if didRegister { CTFontManagerUnregisterFontsForURL(target as CFURL, .process, nil) }
                try? FileManager.default.removeItem(at: target)
            }.value
            throw error
        }
    }

    /// 返回 "ttf" / "otf" / "ttc"；扩展名可信时直接用，否则看文件头（TrueType 0x00010000/"true"，OpenType "OTTO"，Collection "ttcf"）。
    nonisolated static func fontExtension(pathExtension: String, data: Data) -> String? {
        let ext = pathExtension.lowercased()
        let magic = [UInt8](data.prefix(4))
        let isTrueType = magic == [0, 1, 0, 0] || magic == Array("true".utf8)
        let isOpenType = magic == Array("OTTO".utf8)
        let isCollection = magic == Array("ttcf".utf8)
        guard isTrueType || isOpenType || isCollection else { return nil }
        if ext == "ttf" || ext == "otf" || ext == "ttc" { return ext }
        if isCollection { return "ttc" }
        return isOpenType ? "otf" : "ttf"
    }

    func deleteFont(_ font: ReaderImportedFont, selectedName: String) throws {
        guard selectedName != font.postScriptName, defaults.string(forKey: "tr_fontName") != font.postScriptName else {
            throw ReaderAppearanceError.invalid("不能删除正在使用的字体，请先切换字体。")
        }
        try save(fonts: fonts.filter { $0.id != font.id }, themes: themes, nextIndex: nextThemeIndex)
        let url = try resourceURL(font.fileName)
        CTFontManagerUnregisterFontsForURL(url as CFURL, .process, nil)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        resourceWarnings.removeAll { $0.hasPrefix("\(font.title)：") }
    }

    nonisolated static func preparedImage(_ data: Data) throws -> Data {
        guard !data.isEmpty, data.count <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw ReaderAppearanceError.invalid("图片损坏或格式不受支持。") }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil) else {
            throw ReaderAppearanceError.invalid("图片保存失败。")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ReaderAppearanceError.invalid("图片保存失败。") }
        return output as Data
    }

    @discardableResult
    func addTheme(title: String, imageData: Data?, bundledImage: String? = nil,
                  style: ReaderBackgroundStyle = .fill, background: String = "F5F0E6",
                  text: String = "242424", secondary: String = "666666",
                  imageOpacity: Double? = nil) async throws -> ReaderImportedTheme {
        let hasWallpaper = imageData != nil || bundledImage != nil
        if hasWallpaper { try await requireWallpaperAccess() }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 40 else { throw ReaderAppearanceError.invalid("主题名称请输入 1 到 40 个字。") }
        let background = try ReaderAppearanceColor.normalized(background)
        let text = try ReaderAppearanceColor.normalized(text)
        let secondary = try ReaderAppearanceColor.normalized(secondary)
        let prepared: Data?
        if let imageData { prepared = try await Task.detached { try Self.preparedImage(imageData) }.value }
        else { prepared = nil }
        try Task.checkCancellation()
        if hasWallpaper { try wallpaperGate?.require(.readerWallpaper) }
        let id = UUID()
        let fileName = prepared == nil ? nil : "\(id.uuidString).png"
        if let fileName, let prepared { try prepared.write(to: resourceURL(fileName), options: .atomic) }
        let theme = ReaderImportedTheme(id: id, storageIndex: nextThemeIndex, title: title,
                                        imageFileName: fileName, bundledImageName: bundledImage, style: style,
                                        backgroundHex: background, textHex: text, secondaryHex: secondary,
                                        imageOpacity: imageOpacity.map { min(max($0, 0.1), 1) })
        do { try save(fonts: fonts, themes: themes + [theme], nextIndex: nextThemeIndex - 1) }
        catch { if let fileName { try? FileManager.default.removeItem(at: resourceURL(fileName)) }; throw error }
        return theme
    }

    func deleteTheme(_ theme: ReaderImportedTheme, selectedIndex: Int) throws {
        guard theme.storageIndex != selectedIndex, defaults.integer(forKey: "reader.theme.index") != theme.storageIndex else {
            throw ReaderAppearanceError.invalid("不能删除正在使用的主题，请先切换主题。")
        }
        try save(fonts: fonts, themes: themes.filter { $0.id != theme.id }, nextIndex: nextThemeIndex)
        if let fileName = theme.imageFileName {
            imageCache.removeObject(forKey: fileName as NSString)
            let url = try resourceURL(fileName)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
        resourceWarnings.removeAll { $0.hasPrefix("\(theme.title)：") }
    }

    /// The page background image. Swatch-only bundled assets return nil so the page draws its solid color.
    func image(for theme: ReaderThemeOption) -> UIImage? {
        if theme.customImageFileName == nil,
           ReaderThemeOption.swatchOnlyAssetNames.contains(theme.customBundledImageName ?? theme.id) { return nil }
        guard let base = thumbnailImage(for: theme) else { return nil }
        let opacity = theme.effectiveImageOpacity
        guard opacity < 0.999 else { return base }
        // 夜间/深色背景：让图案以较低浓度叠在底色上，保留质感又不抢正文。
        let background = UIColor(theme.fallbackBackgroundColor)
        let key = "\(theme.customImageFileName ?? theme.customBundledImageName ?? theme.id)|\(Int(opacity * 100))|\(ReaderAppearanceColor.hex(background))" as NSString
        if let cached = dimmedImageCache.object(forKey: key) { return cached }
        let dimmed = Self.blend(base, over: background, opacity: opacity)
        dimmedImageCache.setObject(dimmed, forKey: key, cost: Int(dimmed.size.width * dimmed.size.height * dimmed.scale * dimmed.scale * 4))
        return dimmed
    }

    private let dimmedImageCache = NSCache<NSString, UIImage>()

    func clearMemoryCache() {
        imageCache.removeAllObjects()
        dimmedImageCache.removeAllObjects()
    }

    #if DEBUG
    var dimmedImageCacheCountLimit: Int { dimmedImageCache.countLimit }
    var dimmedImageCacheTotalCostLimit: Int { dimmedImageCache.totalCostLimit }
    #endif

    /// 先铺底色，再以 `opacity` 画图；保持原图的 size/scale，平铺图案的节奏不变。
    nonisolated static func blend(_ image: UIImage, over background: UIColor, opacity: Double) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        let rect = CGRect(origin: .zero, size: image.size)
        return UIGraphicsImageRenderer(size: image.size, format: format).image { context in
            background.setFill()
            context.fill(rect)
            image.draw(in: rect, blendMode: .normal, alpha: CGFloat(opacity))
        }
    }

    /// The picker thumbnail image, which may be a framed swatch asset.
    func thumbnailImage(for theme: ReaderThemeOption) -> UIImage? {
        if let name = theme.customImageFileName {
            if let cached = imageCache.object(forKey: name as NSString) { return cached }
            guard let url = try? resourceURL(name), let image = UIImage(contentsOfFile: url.path) else { return nil }
            imageCache.setObject(image, forKey: name as NSString, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
            return image
        }
        if theme.isCustom, theme.customBundledImageName == nil { return nil }
        let name = theme.customBundledImageName ?? theme.id
        // Older themes can still request this byte-identical texture by its alias.
        return UIImage(named: name == "ReaderSepiaTexture" ? "theme_bg7" : name)
    }

    struct SharedFileImportResult: Sendable {
        let font: ReaderImportedFont?
        let isTheme: Bool
        let isNew: Bool
    }

    /// Imports a font or XMS theme opened from another app and makes it the reading font or theme.
    /// Returns whether the resource was newly added; an already imported font is reused instead of failing.
    @discardableResult
    func importAndSelectSharedFile(_ url: URL) async throws -> SharedFileImportResult {
        if url.pathExtension.lowercased() == "xms" {
            let theme = try await importTheme(url)
            defaults.set(theme.storageIndex, forKey: "reader.theme.index")
            return SharedFileImportResult(font: nil, isTheme: true, isNew: true)
        }
        let count = fonts.count
        let font = try await importFont(url, reusingExisting: true)
        defaults.set(font.postScriptName, forKey: "tr_fontName")
        NotificationCenter.default.post(
            name: .readerFontDidChange,
            object: nil,
            userInfo: ["fontName": font.postScriptName]
        )
        return SharedFileImportResult(font: font, isTheme: false, isNew: fonts.count != count)
    }

    @discardableResult
    func importTheme(_ url: URL) async throws -> ReaderImportedTheme {
        let data = try await Task.detached { try Self.readFile(url) }.value
        return try await importThemeData(data)
    }

    func importThemeData(_ data: Data) async throws -> ReaderImportedTheme {
        guard data.count <= 32 * 1024 * 1024,
              let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let title = dict["title"] as? String else { throw ReaderAppearanceError.invalid("错误的 XMS 主题文件。") }
        let rawStyle = dict["imgStyle"] as? NSNumber
        guard dict["imgStyle"] == nil || rawStyle != nil,
              let style = ReaderBackgroundStyle(rawValue: rawStyle?.intValue ?? 0),
              rawStyle == nil || rawStyle!.doubleValue == Double(style.rawValue) else {
            throw ReaderAppearanceError.invalid("主题图片样式无效。")
        }
        let background = try ReaderAppearanceColor.referenceColor(dict["bg"], fallback: "F5F0E6")
        let text = try ReaderAppearanceColor.referenceColor(dict["content"], fallback: "242424")
        let secondary = try ReaderAppearanceColor.referenceColor(dict["header"], fallback: "666666")
        var imageData: Data?
        var bundledImage: String?
        if let value = dict["imgData"] {
            guard let bytes = value as? Data else { throw ReaderAppearanceError.invalid("主题内嵌图片无效。") }
            imageData = bytes
        } else if let imageName = dict["img"] as? String, !imageName.isEmpty {
            let name = (imageName as NSString).lastPathComponent
                .replacingOccurrences(of: "@2x", with: "").replacingOccurrences(of: "@3x", with: "")
            let asset = (name as NSString).deletingPathExtension
            guard ReaderThemeOption.presets.contains(where: { $0.id == asset }) else {
                throw ReaderAppearanceError.invalid("主题缺少内嵌背景图片，请使用包含图片的 XMS 文件。")
            }
            bundledImage = asset
        } else if dict["img"] != nil && !(dict["img"] is String) {
            throw ReaderAppearanceError.invalid("主题图片字段无效。")
        }
        return try await addTheme(title: title, imageData: imageData, bundledImage: bundledImage,
                                  style: style, background: background, text: text, secondary: secondary)
    }

    func exportTheme(_ theme: ReaderImportedTheme) throws -> Data {
        var dict: [String: Any] = ["title": theme.title, "imgStyle": theme.style.rawValue,
                                 "bg": ReaderAppearanceColor.referenceRGB(theme.backgroundHex),
                                 "content": ReaderAppearanceColor.referenceRGB(theme.textHex),
                                 "header": ReaderAppearanceColor.referenceRGB(theme.secondaryHex)]
        if let fileName = theme.imageFileName {
            dict["img"] = fileName
            dict["imgData"] = try Data(contentsOf: resourceURL(fileName))
        } else { dict["img"] = theme.bundledImageName ?? "" }
        return try PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)
    }
}
