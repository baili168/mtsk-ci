import Foundation

/// Reads/writes the portable reading-settings JSON. Theme payloads are
/// embedded as base64 XMS data so a single file can carry custom backgrounds
/// without depending on the app's private resource directory layout.
@MainActor
enum ReaderReadingConfigTransfer {
    struct ExportResult {
        let data: Data
        let warnings: [String]
    }

    struct ImportSummary {
        let bookProfileCount: Int
        let importedThemeCount: Int
        let reusedThemeCount: Int
        let warnings: [String]
    }

    static func exportData(appearance: ReaderAppearanceLibrary,
                           defaults: UserDefaults = .standard) throws -> ExportResult {
        var themes: [ReaderReadingConfig.Theme] = []
        var warnings: [String] = []
        for theme in appearance.themes {
            do {
                let data = try appearance.exportTheme(theme)
                themes.append(ReaderReadingConfig.Theme(
                    originalStorageIndex: theme.storageIndex,
                    title: theme.title,
                    xmsDataBase64: data.base64EncodedString(),
                    backgroundHex: theme.backgroundHex,
                    textHex: theme.textHex,
                    secondaryHex: theme.secondaryHex
                ))
            } catch {
                warnings.append("主题「\(theme.title)」未能导出：\(error.localizedDescription)")
            }
        }
        let preferences = ReaderPreferencesStore(defaults: defaults)
        let config = ReaderReadingConfigCodec.capture(
            preferences: preferences,
            defaults: defaults,
            themes: themes
        )
        return ExportResult(data: try ReaderReadingConfigCodec.encode(config), warnings: warnings)
    }

    static func importData(_ data: Data,
                           appearance: ReaderAppearanceLibrary,
                           defaults: UserDefaults = .standard) async throws -> ImportSummary {
        let config = try ReaderReadingConfigCodec.decode(data)
        var mapping: [Int: Int] = [:]
        var warnings: [String] = []
        var importedThemes = 0
        var reusedThemes = 0

        for payload in config.themes {
            if let existing = appearance.themes.first(where: { existing in
                existing.title == payload.title
                    && (payload.backgroundHex.map { existing.backgroundHex == $0 } ?? true)
                    && (payload.textHex.map { existing.textHex == $0 } ?? true)
                    && (payload.secondaryHex.map { existing.secondaryHex == $0 } ?? true)
            }) {
                mapping[payload.originalStorageIndex] = existing.storageIndex
                reusedThemes += 1
                continue
            }
            guard let themeData = Data(base64Encoded: payload.xmsDataBase64) else {
                warnings.append("主题「\(payload.title)」的数据无效，已跳过。")
                continue
            }
            do {
                let imported = try await appearance.importThemeData(themeData)
                mapping[payload.originalStorageIndex] = imported.storageIndex
                importedThemes += 1
            } catch {
                warnings.append("主题「\(payload.title)」导入失败：\(error.localizedDescription)")
            }
        }

        let remapped = config.remappingThemeIndices(mapping)
        let applyResult = ReaderReadingConfigCodec.apply(remapped, to: defaults)
        return ImportSummary(
            bookProfileCount: applyResult.bookProfileCount,
            importedThemeCount: importedThemes,
            reusedThemeCount: reusedThemes,
            warnings: warnings + applyResult.warnings
        )
    }
}
