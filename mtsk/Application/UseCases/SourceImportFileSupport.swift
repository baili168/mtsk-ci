import Foundation
import UniformTypeIdentifiers

enum SourceImportFileTypes {
    /// Keep both source pickers consistent. Data/text remain available for legacy source formats.
    static var contentTypes: [UTType] {
        var types: [UTType] = [.json, .javaScript, .plainText, .data]
        if let xbs = UTType(filenameExtension: "xbs") { types.append(xbs) }
        return types
    }
}

/// Classifies external file opens before they enter the source, publication or appearance importer.
/// Content validation remains the responsibility of the selected importer.
enum ExternalFileImportKind: Equatable, Sendable {
    case source
    case publication
    case appearance
    /// `.mtsktheme`：App 界面主题包。
    case appTheme
    /// 朗读语音包 JSON（Legado HttpTTS 或 `mtsk-voicepack`）。
    case voicePack
    case chapterRules

    init?(fileURL: URL) {
        guard fileURL.isFileURL else { return nil }
        switch fileURL.pathExtension.lowercased() {
        // xbs：香色书源包（官方 App 声明的 `xsreader.config.xbs`，我们导入同一个类型，微信、隔空投送、文件里可直接用本 App 打开）。
        // 单独的 theme.json（AI 生成的界面主题）也是 .json，与语音包 JSON 一起按内容和书源区分开。
        case "json":
            if ThemePackage.looksLikeThemeManifest(at: fileURL) {
                self = .appTheme
            } else if VoicePackImportParser.looksLikeVoicePackJSON(at: fileURL) {
                self = .voicePack
            } else if LocalTXTChapterRuleImport.looksLikeRuleFile(at: fileURL) {
                self = .chapterRules
            } else {
                self = .source
            }
        case "js", "xbs": self = .source
        case "pdf", "epub", "txt": self = .publication
        case "ttf", "otf", "ttc", "xms": self = .appearance
        case ThemePackage.fileExtension: self = .appTheme
        case VoicePackArchiveInstaller.fileExtension: self = .voicePack
        case "zip", "tar", "tbz", "tbz2", "tgz", "txz", "bz2", "gz", "xz":
            guard VoicePackArchiveInstaller.looksLikeOfflineVoicePackArchive(at: fileURL) else {
                return nil
            }
            self = .voicePack
        default: return nil
        }
    }
}
