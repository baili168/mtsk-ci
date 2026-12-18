//
//  ReaderSettingsStores.swift
//  mtsk
//
//  Created by Codex on 2026/5/11.
//

import Combine
import Foundation
import enum SwiftUI.ColorScheme
#if canImport(UIKit)
import UIKit
#endif

struct ReaderTypographySettings: Hashable, Sendable {
    let headIndentCharacters: Double
    let fontWeight: Double
    let wordSpacing: Double
    let paragraphSpacing: Double
    let titleWordSpacing: Double
    let titleLineSpacing: Double
    let titleParagraphSpacing: Double
    let titleFontWeight: Double
    let titleFontSizeOffset: Double
    var titleAlignmentRaw: Int = 0

    static let standardReader = ReaderTypographySettings(
        headIndentCharacters: 2,
        fontWeight: 0,
        wordSpacing: 0,
        paragraphSpacing: 14,
        titleWordSpacing: 0,
        titleLineSpacing: 10,
        titleParagraphSpacing: 14,
        titleFontWeight: 3,
        titleFontSizeOffset: 1
    )

    var cacheSignature: String {
        [
            Self.signatureComponent(headIndentCharacters),
            Self.signatureComponent(fontWeight),
            Self.signatureComponent(wordSpacing),
            Self.signatureComponent(paragraphSpacing),
            Self.signatureComponent(titleWordSpacing),
            Self.signatureComponent(titleLineSpacing),
            Self.signatureComponent(titleParagraphSpacing),
            Self.signatureComponent(titleFontWeight),
            Self.signatureComponent(titleFontSizeOffset),
            String(titleAlignmentRaw)
        ].joined(separator: ",")
    }

    private static func signatureComponent(_ value: Double) -> String {
        guard value.isFinite else { return "invalid" }
        return String(Int((value * 10).rounded()))
    }
}

struct ReaderLayoutPreset: Identifiable, Hashable, Sendable {
    /// Stored picker value: justified body text, with a natural-aligned final line.
    static let defaultAlignmentRaw = 3
    enum DeviceClass: Sendable {
        case phone
        case notch
        case pad
    }

    let id: String
    let title: String
    let lineSpacing: Double
    let paragraphSpacing: Double
    let horizontalMargin: Double
    let topMargin: Double
    let bottomMargin: Double
    let widgetLeft: Double
    let widgetRight: Double
    let widgetBottom: Double
    let widgetTitleLeft: Double
    let widgetTitleTop: Double
    let typography: ReaderTypographySettings
    let alignmentRaw = Self.defaultAlignmentRaw

    static func presets(for deviceClass: DeviceClass) -> [ReaderLayoutPreset] {
        switch deviceClass {
        case .phone:
            return phonePresets
        case .notch:
            return notchPresets
        case .pad:
            return padPresets
        }
    }

    static func preset(id: String, deviceClass: DeviceClass) -> ReaderLayoutPreset {
        let presets = presets(for: deviceClass)
        return presets.first(where: { $0.id == id }) ?? presets[0]
    }

    /// 上/下边距是「在状态栏、页眉标题和页脚之外再留的空白」（不是到屏幕边的距离），默认不额外留。
    /// 旧版本存的是到屏幕边的距离，ReaderPreferencesStore.migrateMarginsToExtraSpace 会一次性换算。
    private static let phonePresets: [ReaderLayoutPreset] = [
        make(id: "default1", title: "默认排版", lineSpacing: 10, paragraphSpacing: 14, horizontalMargin: 20, topMargin: 0, bottomMargin: 0, widgetBottom: 13, widgetTitleTop: 20),
        make(id: "default2", title: "默认排版紧凑", lineSpacing: 6, paragraphSpacing: 10, horizontalMargin: 20, topMargin: 0, bottomMargin: 0, widgetBottom: 13, widgetTitleTop: 20),
        make(id: "default3", title: "默认排版宽松", lineSpacing: 14, paragraphSpacing: 18, horizontalMargin: 20, topMargin: 0, bottomMargin: 0, widgetBottom: 13, widgetTitleTop: 20)
    ]

    private static let notchPresets: [ReaderLayoutPreset] = [
        make(id: "default1", title: "默认排版", lineSpacing: 10, paragraphSpacing: 14, horizontalMargin: 20, topMargin: 0, bottomMargin: 0, widgetBottom: 27, widgetTitleTop: 43),
        make(id: "default2", title: "默认排版紧凑", lineSpacing: 6, paragraphSpacing: 10, horizontalMargin: 20, topMargin: 0, bottomMargin: 0, widgetBottom: 27, widgetTitleTop: 43),
        make(id: "default3", title: "默认排版宽松", lineSpacing: 14, paragraphSpacing: 18, horizontalMargin: 20, topMargin: 0, bottomMargin: 0, widgetBottom: 27, widgetTitleTop: 43)
    ]

    private static let padPresets: [ReaderLayoutPreset] = [
        make(id: "default1", title: "默认排版", lineSpacing: 10, paragraphSpacing: 14, horizontalMargin: 72, topMargin: 0, bottomMargin: 0, widgetBottom: 14, widgetTitleTop: 20),
        make(id: "default2", title: "默认排版紧凑", lineSpacing: 6, paragraphSpacing: 10, horizontalMargin: 72, topMargin: 0, bottomMargin: 0, widgetBottom: 14, widgetTitleTop: 20),
        make(id: "default3", title: "默认排版宽松", lineSpacing: 14, paragraphSpacing: 18, horizontalMargin: 72, topMargin: 0, bottomMargin: 0, widgetBottom: 14, widgetTitleTop: 20)
    ]

    private static func make(
        id: String,
        title: String,
        lineSpacing: Double,
        paragraphSpacing: Double,
        horizontalMargin: Double,
        topMargin: Double,
        bottomMargin: Double,
        widgetBottom: Double,
        widgetTitleTop: Double
    ) -> ReaderLayoutPreset {
        ReaderLayoutPreset(
            id: id,
            title: title,
            lineSpacing: lineSpacing,
            paragraphSpacing: paragraphSpacing,
            horizontalMargin: horizontalMargin,
            topMargin: topMargin,
            bottomMargin: bottomMargin,
            widgetLeft: horizontalMargin,
            widgetRight: horizontalMargin,
            widgetBottom: widgetBottom,
            widgetTitleLeft: horizontalMargin,
            widgetTitleTop: widgetTitleTop,
            typography: ReaderTypographySettings(
                headIndentCharacters: 2,
                fontWeight: 0,
                wordSpacing: 0,
                paragraphSpacing: paragraphSpacing,
                titleWordSpacing: 0,
                titleLineSpacing: lineSpacing,
                titleParagraphSpacing: paragraphSpacing,
                titleFontWeight: 3,
                titleFontSizeOffset: 1
            )
        )
    }
}

/// 阅读排版允许的取值范围。对齐香色闺阁 `plist_paibanKeyInfo.plist`（左右边距 0...200、上边距 0...200、下边距 0...120），
/// 设置页滑块、步进按钮、存储读取共用，避免各处写死的数字不一致。
enum ReaderTypographyLimits {
    static let fontSize: ClosedRange<Double> = 14...52
    static let fontWeight: ClosedRange<Double> = -3...6
    static let titleFontSizeOffset: ClosedRange<Double> = -2...8
    static let wordSpacing: ClosedRange<Double> = -2...6
    static let headIndentCharacters: ClosedRange<Double> = 0...4
    static let horizontalPadding: ClosedRange<Double> = 0...200
    static let topMargin: ClosedRange<Double> = 0...200
    static let bottomMargin: ClosedRange<Double> = 0...120
    static let widgetTitleTop: ClosedRange<Double> = -100...200
    static let widgetBottom: ClosedRange<Double> = -100...120

    static func clampedWidgetOffset(_ value: Double, to range: ClosedRange<Double>) -> Double {
        clamped(value.isFinite ? value : 0, to: range)
    }

    static func clamped(_ value: Double, to range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return range.lowerBound }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

struct ReaderLayoutPreferences: Equatable {
    var fontName: String
    var fontSize: Double
    var layoutPresetID: String
    var alignmentRaw: Int
    var lineSpacing: Double
    var horizontalPadding: Double
    var verticalPadding: Double
    var topMargin: Double
    var bottomMargin: Double
    var widgetLeft: Double
    var widgetRight: Double
    var widgetBottom: Double
    var widgetTitleLeft: Double
    var widgetTitleTop: Double
    var headIndentCharacters: Double
    var fontWeight: Double
    var wordSpacing: Double
    var paragraphSpacing: Double
    var titleWordSpacing: Double
    var titleLineSpacing: Double
    var titleParagraphSpacing: Double
    var titleFontWeight: Double
    var titleFontSizeOffset: Double

    init(fontName: String, fontSize: Double, layoutPresetID: String, alignmentRaw: Int,
         lineSpacing: Double, horizontalPadding: Double, verticalPadding: Double,
         topMargin: Double, bottomMargin: Double, widgetLeft: Double, widgetRight: Double,
         widgetBottom: Double, widgetTitleLeft: Double, widgetTitleTop: Double,
         headIndentCharacters: Double, fontWeight: Double, wordSpacing: Double,
         paragraphSpacing: Double, titleWordSpacing: Double, titleLineSpacing: Double,
         titleParagraphSpacing: Double, titleFontWeight: Double, titleFontSizeOffset: Double) {
        self.fontName = fontName
        self.fontSize = fontSize
        self.layoutPresetID = layoutPresetID
        self.alignmentRaw = alignmentRaw
        self.lineSpacing = lineSpacing
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.topMargin = topMargin
        self.bottomMargin = bottomMargin
        self.widgetLeft = widgetLeft
        self.widgetRight = widgetRight
        self.widgetBottom = widgetBottom
        self.widgetTitleLeft = widgetTitleLeft
        self.widgetTitleTop = widgetTitleTop
        self.headIndentCharacters = headIndentCharacters
        self.fontWeight = fontWeight
        self.wordSpacing = wordSpacing
        self.paragraphSpacing = paragraphSpacing
        self.titleWordSpacing = titleWordSpacing
        self.titleLineSpacing = titleLineSpacing
        self.titleParagraphSpacing = titleParagraphSpacing
        self.titleFontWeight = titleFontWeight
        self.titleFontSizeOffset = titleFontSizeOffset
    }
}

extension ReaderLayoutPreferences: Codable {
    /// Fallback used while migrating older per-book profiles or reading-config
    /// files that predate the full typography payload. Values match the phone
    /// `default1` preset so an incomplete import keeps the familiar layout.
    init() {
        self.init(
            fontName: "",
            fontSize: 20,
            layoutPresetID: "default1",
            alignmentRaw: ReaderLayoutPreset.defaultAlignmentRaw,
            lineSpacing: 10,
            horizontalPadding: 20,
            verticalPadding: 0,
            topMargin: 0,
            bottomMargin: 0,
            widgetLeft: 20,
            widgetRight: 20,
            widgetBottom: 13,
            widgetTitleLeft: 20,
            widgetTitleTop: 20,
            headIndentCharacters: 2,
            fontWeight: 0,
            wordSpacing: 0,
            paragraphSpacing: 14,
            titleWordSpacing: 0,
            titleLineSpacing: 10,
            titleParagraphSpacing: 14,
            titleFontWeight: 3,
            titleFontSizeOffset: 1
        )
    }

    /// Older per-book profiles and hand-authored config files may only carry a
    /// subset of the typography keys. Decode missing fields from the standard
    /// phone preset instead of rejecting the whole profile.
    init(from decoder: Decoder) throws {
        let defaults = ReaderLayoutPreferences()
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            fontName: try container.decodeIfPresent(String.self, forKey: .fontName) ?? defaults.fontName,
            fontSize: try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? defaults.fontSize,
            layoutPresetID: try container.decodeIfPresent(String.self, forKey: .layoutPresetID) ?? defaults.layoutPresetID,
            alignmentRaw: try container.decodeIfPresent(Int.self, forKey: .alignmentRaw) ?? defaults.alignmentRaw,
            lineSpacing: try container.decodeIfPresent(Double.self, forKey: .lineSpacing) ?? defaults.lineSpacing,
            horizontalPadding: try container.decodeIfPresent(Double.self, forKey: .horizontalPadding) ?? defaults.horizontalPadding,
            verticalPadding: try container.decodeIfPresent(Double.self, forKey: .verticalPadding) ?? defaults.verticalPadding,
            topMargin: try container.decodeIfPresent(Double.self, forKey: .topMargin) ?? defaults.topMargin,
            bottomMargin: try container.decodeIfPresent(Double.self, forKey: .bottomMargin) ?? defaults.bottomMargin,
            widgetLeft: try container.decodeIfPresent(Double.self, forKey: .widgetLeft) ?? defaults.widgetLeft,
            widgetRight: try container.decodeIfPresent(Double.self, forKey: .widgetRight) ?? defaults.widgetRight,
            widgetBottom: try container.decodeIfPresent(Double.self, forKey: .widgetBottom) ?? defaults.widgetBottom,
            widgetTitleLeft: try container.decodeIfPresent(Double.self, forKey: .widgetTitleLeft) ?? defaults.widgetTitleLeft,
            widgetTitleTop: try container.decodeIfPresent(Double.self, forKey: .widgetTitleTop) ?? defaults.widgetTitleTop,
            headIndentCharacters: try container.decodeIfPresent(Double.self, forKey: .headIndentCharacters) ?? defaults.headIndentCharacters,
            fontWeight: try container.decodeIfPresent(Double.self, forKey: .fontWeight) ?? defaults.fontWeight,
            wordSpacing: try container.decodeIfPresent(Double.self, forKey: .wordSpacing) ?? defaults.wordSpacing,
            paragraphSpacing: try container.decodeIfPresent(Double.self, forKey: .paragraphSpacing) ?? defaults.paragraphSpacing,
            titleWordSpacing: try container.decodeIfPresent(Double.self, forKey: .titleWordSpacing) ?? defaults.titleWordSpacing,
            titleLineSpacing: try container.decodeIfPresent(Double.self, forKey: .titleLineSpacing) ?? defaults.titleLineSpacing,
            titleParagraphSpacing: try container.decodeIfPresent(Double.self, forKey: .titleParagraphSpacing) ?? defaults.titleParagraphSpacing,
            titleFontWeight: try container.decodeIfPresent(Double.self, forKey: .titleFontWeight) ?? defaults.titleFontWeight,
            titleFontSizeOffset: try container.decodeIfPresent(Double.self, forKey: .titleFontSizeOffset) ?? defaults.titleFontSizeOffset
        )
    }

    enum CodingKeys: String, CodingKey {
        case fontName, fontSize, layoutPresetID, alignmentRaw, lineSpacing
        case horizontalPadding, verticalPadding, topMargin, bottomMargin
        case widgetLeft, widgetRight, widgetBottom, widgetTitleLeft, widgetTitleTop
        case headIndentCharacters, fontWeight, wordSpacing, paragraphSpacing
        case titleWordSpacing, titleLineSpacing, titleParagraphSpacing
        case titleFontWeight, titleFontSizeOffset
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(fontName, forKey: .fontName)
        try container.encode(fontSize, forKey: .fontSize)
        try container.encode(layoutPresetID, forKey: .layoutPresetID)
        try container.encode(alignmentRaw, forKey: .alignmentRaw)
        try container.encode(lineSpacing, forKey: .lineSpacing)
        try container.encode(horizontalPadding, forKey: .horizontalPadding)
        try container.encode(verticalPadding, forKey: .verticalPadding)
        try container.encode(topMargin, forKey: .topMargin)
        try container.encode(bottomMargin, forKey: .bottomMargin)
        try container.encode(widgetLeft, forKey: .widgetLeft)
        try container.encode(widgetRight, forKey: .widgetRight)
        try container.encode(widgetBottom, forKey: .widgetBottom)
        try container.encode(widgetTitleLeft, forKey: .widgetTitleLeft)
        try container.encode(widgetTitleTop, forKey: .widgetTitleTop)
        try container.encode(headIndentCharacters, forKey: .headIndentCharacters)
        try container.encode(fontWeight, forKey: .fontWeight)
        try container.encode(wordSpacing, forKey: .wordSpacing)
        try container.encode(paragraphSpacing, forKey: .paragraphSpacing)
        try container.encode(titleWordSpacing, forKey: .titleWordSpacing)
        try container.encode(titleLineSpacing, forKey: .titleLineSpacing)
        try container.encode(titleParagraphSpacing, forKey: .titleParagraphSpacing)
        try container.encode(titleFontWeight, forKey: .titleFontWeight)
        try container.encode(titleFontSizeOffset, forKey: .titleFontSizeOffset)
    }

    /// Writes every global layout key. Used by the reading-config importer so
    /// imported values and in-reader changes go through one canonical mapping.
    @MainActor
    func persist(to defaults: UserDefaults) {
        defaults.set(fontName, forKey: ReaderPreferencesStore.Key.fontName)
        defaults.set(fontSize, forKey: ReaderPreferencesStore.Key.fontSize)
        defaults.set(layoutPresetID, forKey: ReaderPreferencesStore.Key.layoutPresetID)
        defaults.set(alignmentRaw, forKey: ReaderPreferencesStore.Key.alignmentRaw)
        defaults.set(lineSpacing, forKey: ReaderPreferencesStore.Key.lineSpacing)
        defaults.set(horizontalPadding, forKey: ReaderPreferencesStore.Key.horizontalPadding)
        defaults.set(verticalPadding, forKey: ReaderPreferencesStore.Key.verticalPadding)
        defaults.set(topMargin, forKey: ReaderPreferencesStore.Key.topMargin)
        defaults.set(bottomMargin, forKey: ReaderPreferencesStore.Key.bottomMargin)
        defaults.set(widgetLeft, forKey: ReaderPreferencesStore.Key.widgetLeft)
        defaults.set(widgetRight, forKey: ReaderPreferencesStore.Key.widgetRight)
        defaults.set(widgetBottom, forKey: ReaderPreferencesStore.Key.widgetBottom)
        defaults.set(widgetTitleLeft, forKey: ReaderPreferencesStore.Key.widgetTitleLeft)
        defaults.set(widgetTitleTop, forKey: ReaderPreferencesStore.Key.widgetTitleTop)
        defaults.set(headIndentCharacters, forKey: ReaderPreferencesStore.Key.headIndentCharacters)
        defaults.set(fontWeight, forKey: ReaderPreferencesStore.Key.fontWeight)
        defaults.set(wordSpacing, forKey: ReaderPreferencesStore.Key.wordSpacing)
        defaults.set(paragraphSpacing, forKey: ReaderPreferencesStore.Key.paragraphSpacing)
        defaults.set(titleWordSpacing, forKey: ReaderPreferencesStore.Key.titleWordSpacing)
        defaults.set(titleLineSpacing, forKey: ReaderPreferencesStore.Key.titleLineSpacing)
        defaults.set(titleParagraphSpacing, forKey: ReaderPreferencesStore.Key.titleParagraphSpacing)
        defaults.set(titleFontWeight, forKey: ReaderPreferencesStore.Key.titleFontWeight)
        defaults.set(titleFontSizeOffset, forKey: ReaderPreferencesStore.Key.titleFontSizeOffset)
    }
}

@MainActor
final class ReaderPreferencesStore: ObservableObject {
    nonisolated static let readerTutorialNeverShowKey = "reader.tutorial.never.show"
    private static let dialogueHighlightDidChange = Notification.Name("reader.dialogueHighlight.didChange")

    enum Key {
        static let themeIndex = "reader.theme.index"
        static let previousThemeIndex = "reader.theme.previousIndex"
        static let preferredNightTheme = "reader.theme.preferredNightIndex"
        static let fontName = "tr_fontName"
        static let fontSize = "tr_fontSize"
        static let lineSpacing = "reader.line.spacing"
        static let layoutPresetID = "reader.layout.presetID"
        static let topMargin = "reader.layout.topMargin"
        static let bottomMargin = "reader.layout.bottomMargin"
        static let marginsAreExtraSpace = "reader.layout.marginsAreExtraSpace.v1"
        static let widgetLeft = "reader.layout.widgetLeft"
        static let widgetRight = "reader.layout.widgetRight"
        static let widgetBottom = "reader.layout.widgetBottom"
        static let widgetTitleLeft = "reader.layout.widgetTitleLeft"
        static let widgetTitleTop = "reader.layout.widgetTitleTop"
        static let headIndentCharacters = "reader.typography.headIndentCharacters"
        static let fontWeight = "reader.typography.fontWeight"
        static let wordSpacing = "reader.typography.wordSpacing"
        static let paragraphSpacing = "reader.typography.paragraphSpacing"
        static let titleWordSpacing = "reader.typography.titleWordSpacing"
        static let titleLineSpacing = "reader.typography.titleLineSpacing"
        static let titleParagraphSpacing = "reader.typography.titleParagraphSpacing"
        static let titleFontWeight = "reader.typography.titleFontWeight"
        static let titleFontSizeOffset = "reader.typography.titleFontSizeOffset"
        static let titleAlignmentRaw = "reader.typography.titleAlignment"
        static let horizontalPadding = "reader.padding.horizontal"
        static let verticalPadding = "reader.padding.vertical"
        static let alignmentRaw = "reader.alignment"
        static let typesetStyle = "reader.typeset.style"
        static let fanjianMode = "fanjianZi"
        static let iPadDoubleCol = "tr_iPadDoubleCol"
        static let keepScreenOn = "changLiang"
        static let autoDarkMode = "tr_autoDarkModel"
        static let dayNightMode = "reader.dayNight.mode"
        static let autoHideHomeIndicator = "tr_autoHomeIndicator"
        static let statusBarStatus = "r_statusBarStatus"
        static let popGestureType = "r_popGestureType"
        static let turnPageType = "tr_turnPageType"
        static let pageTurnAnimationEnabled = "reader.page.turn.animation"
        static let showTime = "tr_showTime"
        static let showBatteryView = "tr_showBatView"
        static let showBatteryLabel = "tr_showBatLabel"
        static let headerFontSize = "reader.header.fontSize"
        static let headerFontWeight = "reader.header.fontWeight"
        static let showChapterTitle = "tr_showCpTitle"
        static let showChapterProgress = "tr_showProgress"
        static let showBookProgress = "tr_showFProgress"
        static let readerTutorialCompleted = "reader.tutorial.completed"
        static let hapticsEnabled = AppHaptics.userDefaultsKey
        static let globalDialogueHighlight = "reader.dialogueHighlightDefault"
        static let bookDialogueHighlightPrefix = "reader.dialogueHighlight."
        static let bookAppearancePrefix = "reader.bookAppearance."
    }

    private let defaults: UserDefaults
    private var chapterTitleObservation: AnyCancellable?
    @Published private(set) var dialogueHighlightRevision = 0
    private var dialogueHighlightObserver: NSObjectProtocol?

    var globalDialogueHighlight: ReaderDialogueHighlightSettings {
        storedDialogueHighlight(forKey: Key.globalDialogueHighlight) ?? .init()
    }

    func dialogueHighlight(for bookID: String) -> ReaderDialogueHighlightSettings {
        storedDialogueHighlight(forKey: Key.bookDialogueHighlightPrefix + bookID) ?? globalDialogueHighlight
    }

    func effectiveDialogueHighlight(for bookID: String, allowed: Bool) -> ReaderDialogueHighlightSettings {
        allowed ? dialogueHighlight(for: bookID) : .init()
    }

    func hasDialogueHighlightOverride(for bookID: String) -> Bool {
        storedDialogueHighlight(forKey: Key.bookDialogueHighlightPrefix + bookID) != nil
    }

    func setGlobalDialogueHighlight(_ settings: ReaderDialogueHighlightSettings) {
        saveDialogueHighlight(settings, forKey: Key.globalDialogueHighlight)
    }

    func setDialogueHighlight(_ settings: ReaderDialogueHighlightSettings, for bookID: String) {
        saveDialogueHighlight(settings, forKey: Key.bookDialogueHighlightPrefix + bookID)
    }

    func clearDialogueHighlightOverride(for bookID: String) {
        let key = Key.bookDialogueHighlightPrefix + bookID
        guard defaults.object(forKey: key) != nil else { return }
        defaults.removeObject(forKey: key)
        notifyDialogueHighlightChange()
    }

    /// A source switch changes the online book ID. Preserve the current book's
    /// choice, without replacing an explicit choice already saved for the target.
    func inheritDialogueHighlight(from oldBookID: String, to newBookID: String) {
        guard !oldBookID.isEmpty, !newBookID.isEmpty, oldBookID != newBookID,
              let settings = storedDialogueHighlight(forKey: Key.bookDialogueHighlightPrefix + oldBookID),
              !hasDialogueHighlightOverride(for: newBookID) else { return }
        setDialogueHighlight(settings, for: newBookID)
    }

    private func storedDialogueHighlight(forKey key: String) -> ReaderDialogueHighlightSettings? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(ReaderDialogueHighlightSettings.self, from: data)
    }

    private func saveDialogueHighlight(_ settings: ReaderDialogueHighlightSettings, forKey key: String) {
        guard storedDialogueHighlight(forKey: key) != settings,
              let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
        notifyDialogueHighlightChange()
    }

    private func notifyDialogueHighlightChange() {
        NotificationCenter.default.post(name: Self.dialogueHighlightDidChange, object: defaults)
    }

    private struct BookAppearance: Equatable {
        var scope: ReaderBookAppearanceScope
        var saved: ReaderBookAppearanceProfile?
    }

    private static let bookAppearanceUpdates =
        PassthroughSubject<(defaults: UserDefaults, bookID: String, profile: ReaderBookAppearanceProfile), Never>()
    private let bookAppearanceGate: PremiumGate?
    private var bookAppearanceAccessObservation: AnyCancellable?
    private var bookAppearanceUpdatesObservation: AnyCancellable?
    @Published private var allowsBookAppearance: Bool
    @Published private var bookAppearance: BookAppearance?
    @Published private var standardLayout: ReaderLayoutPreferences
    @Published private(set) var isAdjustingTypography = false
    private var fontObserver: NSObjectProtocol?

    private var activeBookAppearance: ReaderBookAppearanceProfile? {
        guard allowsBookAppearance, bookAppearanceGate?.allows(.readerBookAppearance) != false,
              let saved = bookAppearance?.saved, saved.enabled else { return nil }
        return saved
    }

    var bookAppearanceIsDark: Bool? {
        guard let activeBookAppearance, let scope = bookAppearance?.scope else { return nil }
        return activeBookAppearance.mode.isDark(systemIsDark: scope.systemIsDark)
    }

    private var bookAppearanceVariant: ReaderBookAppearanceProfile.Variant? {
        guard let bookAppearanceIsDark else { return nil }
        return activeBookAppearance?[bookAppearanceIsDark]
    }

    private var layout: ReaderLayoutPreferences { bookAppearanceVariant?.layout ?? standardLayout }
    var isBookAppearanceAvailable: Bool { bookAppearance != nil }
    /// True when the current book has an enabled per-book scheme that overrides
    /// the app-wide reading appearance.
    var hasBookAppearanceOverride: Bool { bookAppearanceIsDark != nil }

    @Published private var standardThemeIndex: Int { didSet { defaults.set(standardThemeIndex, forKey: Key.themeIndex) } }
    var themeIndex: Int {
        get { bookAppearanceVariant?.themeIndex ?? standardThemeIndex }
        set {
            if bookAppearanceIsDark != nil {
                applyBookAppearanceTheme(ReaderAppearanceLibrary.shared.theme(for: newValue))
            } else {
                standardThemeIndex = newValue
            }
        }
    }
    @Published var preferredNightThemeIndex: Int? {
        didSet { defaults.set(preferredNightThemeIndex, forKey: Key.preferredNightTheme) }
    }
    @Published var previousThemeIndex: Int { didSet { defaults.set(previousThemeIndex, forKey: Key.previousThemeIndex) } }
    var fontName: String {
        get { layout.fontName }
        set { updateLayout(\.fontName, value: newValue, key: Key.fontName) }
    }
    var fontSize: Double {
        get { layout.fontSize }
        set { updateLayout(\.fontSize, value: ReaderTypographyLimits.clamped(newValue, to: ReaderTypographyLimits.fontSize), key: Key.fontSize) }
    }
    var lineSpacing: Double {
        get { layout.lineSpacing }
        set { updateLayout(\.lineSpacing, value: newValue, key: Key.lineSpacing) }
    }
    var layoutPresetID: String {
        get { layout.layoutPresetID }
        set { updateLayout(\.layoutPresetID, value: newValue, key: Key.layoutPresetID) }
    }
    var topMargin: Double {
        get { layout.topMargin }
        set {
            let clamped = ReaderTypographyLimits.clamped(newValue, to: ReaderTypographyLimits.topMargin)
            updateLayout(\.topMargin, value: clamped, key: Key.topMargin)
        }
    }
    var bottomMargin: Double {
        get { layout.bottomMargin }
        set {
            let clamped = ReaderTypographyLimits.clamped(newValue, to: ReaderTypographyLimits.bottomMargin)
            updateLayout(\.bottomMargin, value: clamped, key: Key.bottomMargin)
        }
    }
    var widgetLeft: Double {
        get { layout.widgetLeft }
        set { updateLayout(\.widgetLeft, value: newValue, key: Key.widgetLeft) }
    }
    var widgetRight: Double {
        get { layout.widgetRight }
        set { updateLayout(\.widgetRight, value: newValue, key: Key.widgetRight) }
    }
    var widgetBottom: Double {
        get { layout.widgetBottom }
        set { updateLayout(\.widgetBottom, value: ReaderTypographyLimits.clampedWidgetOffset(newValue, to: ReaderTypographyLimits.widgetBottom), key: Key.widgetBottom) }
    }
    var widgetTitleLeft: Double {
        get { layout.widgetTitleLeft }
        set { updateLayout(\.widgetTitleLeft, value: newValue, key: Key.widgetTitleLeft) }
    }
    var widgetTitleTop: Double {
        get { layout.widgetTitleTop }
        set { updateLayout(\.widgetTitleTop, value: ReaderTypographyLimits.clampedWidgetOffset(newValue, to: ReaderTypographyLimits.widgetTitleTop), key: Key.widgetTitleTop) }
    }
    var headIndentCharacters: Double {
        get { layout.headIndentCharacters }
        set { updateLayout(\.headIndentCharacters, value: newValue, key: Key.headIndentCharacters) }
    }
    var fontWeight: Double {
        get { layout.fontWeight }
        set { updateLayout(\.fontWeight, value: ReaderTypographyLimits.clamped(newValue, to: ReaderTypographyLimits.fontWeight), key: Key.fontWeight) }
    }
    var wordSpacing: Double {
        get { layout.wordSpacing }
        set { updateLayout(\.wordSpacing, value: ReaderTypographyLimits.clamped(newValue, to: ReaderTypographyLimits.wordSpacing), key: Key.wordSpacing) }
    }
    var paragraphSpacing: Double {
        get { layout.paragraphSpacing }
        set { updateLayout(\.paragraphSpacing, value: newValue, key: Key.paragraphSpacing) }
    }
    var titleWordSpacing: Double {
        get { layout.titleWordSpacing }
        set { updateLayout(\.titleWordSpacing, value: newValue, key: Key.titleWordSpacing) }
    }
    var titleLineSpacing: Double {
        get { layout.titleLineSpacing }
        set { updateLayout(\.titleLineSpacing, value: newValue, key: Key.titleLineSpacing) }
    }
    var titleParagraphSpacing: Double {
        get { layout.titleParagraphSpacing }
        set { updateLayout(\.titleParagraphSpacing, value: newValue, key: Key.titleParagraphSpacing) }
    }
    var titleFontWeight: Double {
        get { layout.titleFontWeight }
        set { updateLayout(\.titleFontWeight, value: newValue, key: Key.titleFontWeight) }
    }
    var titleFontSizeOffset: Double {
        get { layout.titleFontSizeOffset }
        set { updateLayout(\.titleFontSizeOffset, value: ReaderTypographyLimits.clamped(newValue, to: ReaderTypographyLimits.titleFontSizeOffset), key: Key.titleFontSizeOffset) }
    }
    var horizontalPadding: Double {
        get { layout.horizontalPadding }
        set {
            let clamped = ReaderTypographyLimits.clamped(newValue, to: ReaderTypographyLimits.horizontalPadding)
            updateLayout(\.horizontalPadding, value: clamped, key: Key.horizontalPadding)
            updateLayout(\.widgetLeft, value: clamped, key: Key.widgetLeft)
            updateLayout(\.widgetRight, value: clamped, key: Key.widgetRight)
            updateLayout(\.widgetTitleLeft, value: clamped, key: Key.widgetTitleLeft)
        }
    }
    var verticalPadding: Double {
        get { layout.verticalPadding }
        set { updateLayout(\.verticalPadding, value: newValue, key: Key.verticalPadding) }
    }
    var alignmentRaw: Int {
        get { layout.alignmentRaw }
        set { updateLayout(\.alignmentRaw, value: newValue, key: Key.alignmentRaw) }
    }
    /// 章首标题对齐：0 靠左、1 居中、2 靠右。
    @Published var titleAlignmentRaw: Int { didSet { defaults.set(titleAlignmentRaw, forKey: Key.titleAlignmentRaw) } }
    /// 正文排版算法（经典 / 精排）。不随排版预设变化，阅读内切换后立即重排。
    @Published var typesetStyle: ReaderTypesetStyle { didSet { defaults.set(typesetStyle.rawValue, forKey: Key.typesetStyle) } }
    @Published var fanjianMode: Int { didSet { defaults.set(fanjianMode, forKey: Key.fanjianMode) } }
    @Published var iPadDoubleCol: Bool { didSet { defaults.set(iPadDoubleCol, forKey: Key.iPadDoubleCol) } }
    @Published var keepScreenOn: Bool { didSet { defaults.set(keepScreenOn, forKey: Key.keepScreenOn) } }
    /// App-wide day / night / system reading mode. Per-book appearance still
    /// takes precedence through `bookAppearanceIsDark`.
    @Published var dayNightMode: ReaderDayNightMode {
        didSet {
            defaults.set(dayNightMode.rawValue, forKey: Key.dayNightMode)
            // Keep the legacy key in sync for older viewers and backups.
            defaults.set(dayNightMode == .system, forKey: Key.autoDarkMode)
            if dayNightMode != .system, sessionAppearanceOverride != nil {
                sessionAppearanceOverride = nil
            }
        }
    }
    @Published private(set) var sessionAppearanceOverride: ColorScheme?
    var autoDarkMode: Bool {
        get { activeBookAppearance.map { $0.mode == .system } ?? (dayNightMode == .system) }
        set {
            clearSessionAppearanceOverride()
            if let isDark = bookAppearanceIsDark {
                updateBookAppearance { $0.mode = newValue ? .system : (isDark ? .night : .day) }
            } else {
                let currentIsDark = ReaderAppearanceLibrary.shared.theme(for: themeIndex).isDark
                dayNightMode = newValue ? .system : (currentIsDark ? .night : .day)
            }
        }
    }

    func toggleSessionAppearanceIfFollowingSystem(isDark: Bool) -> Bool {
        guard autoDarkMode else { return false }
        sessionAppearanceOverride = isDark ? .light : .dark
        return true
    }

    func clearSessionAppearanceOverride() {
        if sessionAppearanceOverride != nil { sessionAppearanceOverride = nil }
    }
    @Published var autoHideHomeIndicator: Bool { didSet { defaults.set(autoHideHomeIndicator, forKey: Key.autoHideHomeIndicator) } }
    @Published var statusBarStatus: Int { didSet { defaults.set(statusBarStatus, forKey: Key.statusBarStatus) } }
    @Published var popGestureType: Int { didSet { defaults.set(popGestureType, forKey: Key.popGestureType) } }
    @Published var turnPageType: Int { didSet { defaults.set(turnPageType, forKey: Key.turnPageType) } }
    @Published var pageTurnAnimationEnabled: Bool { didSet { defaults.set(pageTurnAnimationEnabled, forKey: Key.pageTurnAnimationEnabled) } }
    @Published var showTime: Bool { didSet { defaults.set(showTime, forKey: Key.showTime) } }
    @Published var showBatteryView: Bool { didSet { defaults.set(showBatteryView, forKey: Key.showBatteryView) } }
    @Published var showBatteryLabel: Bool { didSet { defaults.set(showBatteryLabel, forKey: Key.showBatteryLabel) } }
    @Published var headerFontSize: Double {
        didSet { defaults.set(headerFontSize, forKey: Key.headerFontSize) }
    }
    @Published var headerFontWeight: Double {
        didSet { defaults.set(headerFontWeight, forKey: Key.headerFontWeight) }
    }
    var headerStyle: ReaderPageHeaderStyle {
        ReaderPageHeaderStyle(fontSize: headerFontSize, fontWeight: headerFontWeight)
    }
    @Published var showChapterTitle: Bool {
        didSet {
            if defaults.bool(forKey: Key.showChapterTitle) != showChapterTitle {
                defaults.set(showChapterTitle, forKey: Key.showChapterTitle)
            }
        }
    }
    @Published var showChapterProgress: Bool { didSet { defaults.set(showChapterProgress, forKey: Key.showChapterProgress) } }
    @Published var showBookProgress: Bool { didSet { defaults.set(showBookProgress, forKey: Key.showBookProgress) } }
    @Published var readerTutorialCompleted: Bool { didSet { defaults.set(readerTutorialCompleted, forKey: Key.readerTutorialCompleted) } }
    @Published var readerTutorialNeverShow: Bool { didSet { defaults.set(readerTutorialNeverShow, forKey: Self.readerTutorialNeverShowKey) } }
    @Published var hapticsEnabled: Bool {
        didSet {
            defaults.set(hapticsEnabled, forKey: Key.hapticsEnabled)
        }
    }

    init(defaults: UserDefaults = .standard, premiumGate: PremiumGate? = nil) {
        _ = ReaderAppearanceLibrary.shared
        self.defaults = defaults
        let bookAppearanceGate = premiumGate ?? PremiumGate.current
        self.bookAppearanceGate = bookAppearanceGate
        allowsBookAppearance = bookAppearanceGate?.allows(.readerBookAppearance) ?? true
        standardThemeIndex = defaults.integer(forKey: Key.themeIndex)
        preferredNightThemeIndex = defaults.object(forKey: Key.preferredNightTheme) as? Int
        previousThemeIndex = defaults.integer(forKey: Key.previousThemeIndex)
        let preset = ReaderLayoutPreset.preset(
            id: defaults.string(forKey: Key.layoutPresetID) ?? "default1",
            deviceClass: Self.defaultDeviceClass
        )
        let typography = preset.typography
        Self.migrateMarginsToExtraSpace(defaults: defaults, preset: preset, deviceClass: Self.defaultDeviceClass)
        let storedHorizontal = defaults.object(forKey: Key.horizontalPadding) as? Double
        let storedTop = defaults.object(forKey: Key.topMargin) as? Double
        let storedBottom = defaults.object(forKey: Key.bottomMargin) as? Double
        let isLegacyPadPreset = storedHorizontal == 44 && storedTop == 87 && storedBottom == 60
        standardLayout = ReaderLayoutPreferences(
            fontName: defaults.string(forKey: Key.fontName) ?? "",
            fontSize: ReaderTypographyLimits.clamped(defaults.object(forKey: Key.fontSize) as? Double ?? 20, to: ReaderTypographyLimits.fontSize),
            layoutPresetID: preset.id,
            alignmentRaw: defaults.object(forKey: Key.alignmentRaw) as? Int ?? preset.alignmentRaw,
            lineSpacing: defaults.object(forKey: Key.lineSpacing) as? Double ?? preset.lineSpacing,
            horizontalPadding: ReaderTypographyLimits.clamped((isLegacyPadPreset ? nil : storedHorizontal) ?? preset.horizontalMargin, to: ReaderTypographyLimits.horizontalPadding),
            verticalPadding: (isLegacyPadPreset ? nil : (defaults.object(forKey: Key.verticalPadding) as? Double)) ?? preset.topMargin,
            topMargin: ReaderTypographyLimits.clamped((isLegacyPadPreset ? nil : storedTop) ?? preset.topMargin, to: ReaderTypographyLimits.topMargin),
            bottomMargin: ReaderTypographyLimits.clamped((isLegacyPadPreset ? nil : storedBottom) ?? preset.bottomMargin, to: ReaderTypographyLimits.bottomMargin),
            widgetLeft: (isLegacyPadPreset ? nil : (defaults.object(forKey: Key.widgetLeft) as? Double)) ?? preset.widgetLeft,
            widgetRight: (isLegacyPadPreset ? nil : (defaults.object(forKey: Key.widgetRight) as? Double)) ?? preset.widgetRight,
            widgetBottom: ReaderTypographyLimits.clampedWidgetOffset((isLegacyPadPreset ? nil : (defaults.object(forKey: Key.widgetBottom) as? Double)) ?? preset.widgetBottom, to: ReaderTypographyLimits.widgetBottom),
            widgetTitleLeft: (isLegacyPadPreset ? nil : (defaults.object(forKey: Key.widgetTitleLeft) as? Double)) ?? preset.widgetTitleLeft,
            widgetTitleTop: ReaderTypographyLimits.clampedWidgetOffset((isLegacyPadPreset ? nil : (defaults.object(forKey: Key.widgetTitleTop) as? Double)) ?? preset.widgetTitleTop, to: ReaderTypographyLimits.widgetTitleTop),
            headIndentCharacters: defaults.object(forKey: Key.headIndentCharacters) as? Double ?? typography.headIndentCharacters,
            fontWeight: defaults.object(forKey: Key.fontWeight) as? Double ?? typography.fontWeight,
            wordSpacing: ReaderTypographyLimits.clamped(defaults.object(forKey: Key.wordSpacing) as? Double ?? typography.wordSpacing, to: ReaderTypographyLimits.wordSpacing),
            paragraphSpacing: defaults.object(forKey: Key.paragraphSpacing) as? Double ?? typography.paragraphSpacing,
            titleWordSpacing: defaults.object(forKey: Key.titleWordSpacing) as? Double ?? typography.titleWordSpacing,
            titleLineSpacing: defaults.object(forKey: Key.titleLineSpacing) as? Double ?? typography.titleLineSpacing,
            titleParagraphSpacing: defaults.object(forKey: Key.titleParagraphSpacing) as? Double ?? typography.titleParagraphSpacing,
            titleFontWeight: defaults.object(forKey: Key.titleFontWeight) as? Double ?? typography.titleFontWeight,
            titleFontSizeOffset: ReaderTypographyLimits.clamped(defaults.object(forKey: Key.titleFontSizeOffset) as? Double ?? typography.titleFontSizeOffset, to: ReaderTypographyLimits.titleFontSizeOffset)
        )
        titleAlignmentRaw = min(max(defaults.integer(forKey: Key.titleAlignmentRaw), 0), 2)
        typesetStyle = ReaderTypesetStyle(rawValue: defaults.integer(forKey: Key.typesetStyle)) ?? .classic
        fanjianMode = defaults.integer(forKey: Key.fanjianMode)
        iPadDoubleCol = defaults.bool(forKey: Key.iPadDoubleCol)
        keepScreenOn = defaults.bool(forKey: Key.keepScreenOn)
        let legacyAutoDarkMode = defaults.object(forKey: Key.autoDarkMode) as? Bool ?? false
        let storedDayNightMode = defaults.string(forKey: Key.dayNightMode)
            .flatMap(ReaderDayNightMode.init(rawValue:))
        dayNightMode = storedDayNightMode
            ?? (legacyAutoDarkMode
                ? .system
                : (ReaderAppearanceLibrary.shared.theme(for: defaults.integer(forKey: Key.themeIndex)).isDark ? .night : .day))
        autoHideHomeIndicator = defaults.object(forKey: Key.autoHideHomeIndicator) as? Bool ?? true
        statusBarStatus = defaults.integer(forKey: Key.statusBarStatus)
        popGestureType = defaults.object(forKey: Key.popGestureType) as? Int ?? ReaderPopGestureMode.guarded.rawValue
        turnPageType = defaults.object(forKey: Key.turnPageType) as? Int ?? 0
        pageTurnAnimationEnabled = defaults.object(forKey: Key.pageTurnAnimationEnabled) as? Bool ?? true
        showTime = defaults.bool(forKey: Key.showTime)
        showBatteryView = defaults.bool(forKey: Key.showBatteryView)
        showBatteryLabel = defaults.bool(forKey: Key.showBatteryLabel)
        let header = ReaderPageHeaderStyle(
            fontSize: defaults.object(forKey: Key.headerFontSize) as? Double ?? 12,
            fontWeight: defaults.object(forKey: Key.headerFontWeight) as? Double ?? 0
        )
        headerFontSize = header.fontSize
        headerFontWeight = header.fontWeight
        showChapterTitle = defaults.bool(forKey: Key.showChapterTitle)
        showChapterProgress = defaults.object(forKey: Key.showChapterProgress) as? Bool ?? true
        showBookProgress = defaults.bool(forKey: Key.showBookProgress)
        readerTutorialCompleted = defaults.bool(forKey: Key.readerTutorialCompleted)
        readerTutorialNeverShow = defaults.bool(forKey: Self.readerTutorialNeverShowKey)
        hapticsEnabled = defaults.object(forKey: Key.hapticsEnabled) as? Bool ?? true

        // 全局设置用 @AppStorage，已打开的在线、本地阅读器各自持有一个 store。
        // 在主队列读取最终值，防止较早的通知覆盖刚刚在阅读器里做的选择。
        chapterTitleObservation = NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification, object: defaults)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                let enabled = self.defaults.bool(forKey: Key.showChapterTitle)
                if self.showChapterTitle != enabled { self.showChapterTitle = enabled }
                let modeRaw = self.defaults.string(forKey: Key.dayNightMode)
                if let modeRaw, let mode = ReaderDayNightMode(rawValue: modeRaw), self.dayNightMode != mode {
                    self.dayNightMode = mode
                }
            }

        fontObserver = NotificationCenter.default.addObserver(
            forName: .readerFontDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let self else { return }
                let newFont = (notification.userInfo?["fontName"] as? String) ?? self.defaults.string(forKey: Key.fontName) ?? ""
                if self.standardLayout.fontName != newFont {
                    self.standardLayout.fontName = newFont
                }
            }
        }
        dialogueHighlightObserver = NotificationCenter.default.addObserver(
            forName: Self.dialogueHighlightDidChange,
            object: defaults,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.dialogueHighlightRevision &+= 1 }
        }
        bookAppearanceAccessObservation = bookAppearanceGate?.accessChanges(for: .readerBookAppearance).sink { [weak self] allowed in
            MainActor.assumeIsolated {
                guard let self, self.allowsBookAppearance != allowed else { return }
                self.allowsBookAppearance = allowed
            }
        }
        bookAppearanceUpdatesObservation = Self.bookAppearanceUpdates.sink { [weak self] update in
            guard let self, self.defaults === update.defaults,
                  self.bookAppearance?.scope.bookID == update.bookID,
                  self.bookAppearance?.saved != update.profile else { return }
            self.bookAppearance?.saved = update.profile
        }
    }

    deinit {
        if let fontObserver {
            NotificationCenter.default.removeObserver(fontObserver)
        }
        if let dialogueHighlightObserver {
            NotificationCenter.default.removeObserver(dialogueHighlightObserver)
        }
    }

    func bindBookAppearance(to scope: ReaderBookAppearanceScope?) {
        let next = scope.map {
            BookAppearance(scope: $0, saved: bookAppearance?.scope.bookID == $0.bookID
                ? bookAppearance?.saved : loadBookAppearance(for: $0.bookID))
        }
        if bookAppearance != next { bookAppearance = next }
    }

    func inheritBookAppearance(from oldBookID: String, to newBookID: String) {
        guard oldBookID != newBookID, let saved = loadBookAppearance(for: oldBookID),
              defaults.object(forKey: Key.bookAppearancePrefix + newBookID) == nil else { return }
        try? storeBookAppearance(saved, for: newBookID)
    }

    func editBookAppearance(using appearance: ReaderAppearanceLibrary) async throws -> ReaderBookAppearanceDraft? {
        guard let scope = bookAppearance?.scope else { return nil }
        try await bookAppearanceGate?.requireResolved(.readerBookAppearance)
        try Task.checkCancellation()
        guard let current = bookAppearance, current.scope.bookID == scope.bookID else { return nil }
        let selected = appearance.theme(for: standardThemeIndex)
        let previous = appearance.theme(for: previousThemeIndex)
        let day = selected.isDark ? appearance.bookAppearanceTheme(for: previous.storageIndex, isDark: false) : selected
        let night = selected.isDark ? selected : (appearance.preferredNightPaper(for: self) ?? appearance.bookAppearanceTheme(for: 11, isDark: true))
        let stored = loadBookAppearance(for: scope.bookID)
        let profile = stored ?? ReaderBookAppearanceProfile(enabled: true, mode: .system,
            day: .init(themeIndex: day.storageIndex, layout: standardLayout),
            night: .init(themeIndex: night.storageIndex, layout: standardLayout))
        return ReaderBookAppearanceDraft(bookID: scope.bookID, systemIsDark: current.scope.systemIsDark,
                                         profileAtOpen: stored, profile: profile)
    }

    func saveBookAppearance(_ draft: ReaderBookAppearanceDraft) async throws {
        try await bookAppearanceGate?.requireResolved(.readerBookAppearance)
        try Task.checkCancellation()
        guard bookAppearance?.scope.bookID == draft.bookID else { throw CancellationError() }
        guard loadBookAppearance(for: draft.bookID) == draft.profileAtOpen else {
            throw ReaderAppearanceError.invalid("这本书的阅读方案已更新，请关闭后重新打开。")
        }
        try storeBookAppearance(draft.profile, for: draft.bookID)
    }

    @discardableResult
    func applyBookAppearanceTheme(_ selected: ReaderThemeOption) -> Bool {
        guard let isDark = bookAppearanceIsDark else { return false }
        updateBookAppearance {
            $0[selected.isDark].themeIndex = selected.storageIndex
            if selected.isDark != isDark { $0.mode = selected.isDark ? .night : .day }
        }
        return true
    }

    func toggleBookAppearance() -> Bool {
        guard let isDark = bookAppearanceIsDark else { return false }
        updateBookAppearance { $0.mode = isDark ? .day : .night }
        return true
    }

    private func loadBookAppearance(for bookID: String) -> ReaderBookAppearanceProfile? {
        guard let data = defaults.data(forKey: Key.bookAppearancePrefix + bookID) else { return nil }
        return try? JSONDecoder().decode(ReaderBookAppearanceProfile.self, from: data)
    }

    private func storeBookAppearance(_ profile: ReaderBookAppearanceProfile, for bookID: String) throws {
        let data = try JSONEncoder().encode(profile)
        defaults.set(data, forKey: Key.bookAppearancePrefix + bookID)
        // Deliver on the main actor before a second window can edit its cached copy.
        Self.bookAppearanceUpdates.send((defaults, bookID, profile))
    }

    private func updateBookAppearance(persist: Bool = true, _ update: (inout ReaderBookAppearanceProfile) -> Void) {
        guard let bookID = bookAppearance?.scope.bookID, let profile = activeBookAppearance else { return }
        var next = profile
        update(&next)
        guard next != profile else { return }
        if persist {
            try? storeBookAppearance(next, for: bookID)
        } else {
            bookAppearance?.saved = next
        }
    }

    func applyLayoutPreset(_ preset: ReaderLayoutPreset) {
        var next = layout
        next.layoutPresetID = preset.id
        next.alignmentRaw = preset.alignmentRaw
        next.lineSpacing = preset.lineSpacing
        next.horizontalPadding = preset.horizontalMargin
        next.verticalPadding = preset.topMargin
        next.topMargin = preset.topMargin
        next.bottomMargin = preset.bottomMargin
        next.widgetLeft = preset.widgetLeft
        next.widgetRight = preset.widgetRight
        next.widgetBottom = preset.widgetBottom
        next.widgetTitleLeft = preset.widgetTitleLeft
        next.widgetTitleTop = preset.widgetTitleTop
        next.headIndentCharacters = preset.typography.headIndentCharacters
        next.fontWeight = preset.typography.fontWeight
        next.wordSpacing = preset.typography.wordSpacing
        next.paragraphSpacing = preset.typography.paragraphSpacing
        next.titleWordSpacing = preset.typography.titleWordSpacing
        next.titleLineSpacing = preset.typography.titleLineSpacing
        next.titleParagraphSpacing = preset.typography.titleParagraphSpacing
        next.titleFontWeight = preset.typography.titleFontWeight
        next.titleFontSizeOffset = preset.typography.titleFontSizeOffset
        guard next != layout else { return }
        if let isDark = bookAppearanceIsDark {
            updateBookAppearance { $0[isDark].layout = next }
            return
        }
        standardLayout = next
        persistLayout()
    }

    private func updateLayout<Value: Equatable>(_ path: WritableKeyPath<ReaderLayoutPreferences, Value>, value: Value, key: String) {
        guard layout[keyPath: path] != value else { return }
        var next = layout
        next[keyPath: path] = value
        if let isDark = bookAppearanceIsDark {
            updateBookAppearance(persist: !isAdjustingTypography) { $0[isDark].layout = next }
            return
        }
        standardLayout = next
        if !isAdjustingTypography { defaults.set(value, forKey: key) }
    }

    func setTypographyEditing(_ editing: Bool) {
        guard isAdjustingTypography != editing else { return }
        isAdjustingTypography = editing
        ReaderPerformance.event(editing ? "TypographyEditingBegin" : "TypographyEditingEnd")
        if !editing { persistLayout() }
    }

    /// Snapshot of the app-wide layout regardless of any bound book override.
    func globalReadingLayoutSnapshot() -> ReaderLayoutPreferences { standardLayout }

    private func persistLayout() {
        if let bookID = bookAppearance?.scope.bookID, let profile = activeBookAppearance {
            try? storeBookAppearance(profile, for: bookID)
            return
        }
        defaults.set(layout.fontName, forKey: Key.fontName)
        defaults.set(layout.fontSize, forKey: Key.fontSize)
        defaults.set(layout.layoutPresetID, forKey: Key.layoutPresetID)
        defaults.set(layout.alignmentRaw, forKey: Key.alignmentRaw)
        defaults.set(layout.lineSpacing, forKey: Key.lineSpacing)
        defaults.set(layout.horizontalPadding, forKey: Key.horizontalPadding)
        defaults.set(layout.verticalPadding, forKey: Key.verticalPadding)
        defaults.set(layout.topMargin, forKey: Key.topMargin)
        defaults.set(layout.bottomMargin, forKey: Key.bottomMargin)
        defaults.set(layout.widgetLeft, forKey: Key.widgetLeft)
        defaults.set(layout.widgetRight, forKey: Key.widgetRight)
        defaults.set(layout.widgetBottom, forKey: Key.widgetBottom)
        defaults.set(layout.widgetTitleLeft, forKey: Key.widgetTitleLeft)
        defaults.set(layout.widgetTitleTop, forKey: Key.widgetTitleTop)
        defaults.set(layout.headIndentCharacters, forKey: Key.headIndentCharacters)
        defaults.set(layout.fontWeight, forKey: Key.fontWeight)
        defaults.set(layout.wordSpacing, forKey: Key.wordSpacing)
        defaults.set(layout.paragraphSpacing, forKey: Key.paragraphSpacing)
        defaults.set(layout.titleWordSpacing, forKey: Key.titleWordSpacing)
        defaults.set(layout.titleLineSpacing, forKey: Key.titleLineSpacing)
        defaults.set(layout.titleParagraphSpacing, forKey: Key.titleParagraphSpacing)
        defaults.set(layout.titleFontWeight, forKey: Key.titleFontWeight)
        defaults.set(layout.titleFontSizeOffset, forKey: Key.titleFontSizeOffset)
    }

    /// 旧版本（构建 39 及以前）存的上/下边距是「正文到屏幕边的距离」，而且只有超过状态栏、页眉标题
    /// 或页脚占的位置才生效；现在改成在这些位置之外「额外」留的空白。换算一次：减去旧版本本来就会让出的那段，
    /// 保持老用户的版面不变（默认值 72/46 等都换成 0）。窗口安全区此时还拿不到，按各设备类型的常见值估。
    static func migrateMarginsToExtraSpace(
        defaults: UserDefaults,
        preset: ReaderLayoutPreset,
        deviceClass: ReaderLayoutPreset.DeviceClass
    ) {
        guard !defaults.bool(forKey: Key.marginsAreExtraSpace) else { return }
        defaults.set(true, forKey: Key.marginsAreExtraSpace)
        let storedTop = defaults.object(forKey: Key.topMargin) as? Double
        let storedBottom = defaults.object(forKey: Key.bottomMargin) as? Double
        guard storedTop != nil || storedBottom != nil else { return }
        // 旧 iPad 预设（44/87/60）由 init 整体换回当前预设，这里不动，免得改了数值认不出来。
        let storedHorizontal = defaults.object(forKey: Key.horizontalPadding) as? Double
        guard !(storedHorizontal == 44 && storedTop == 87 && storedBottom == 60) else { return }
        let safeArea: UIEdgeInsets
        switch deviceClass {
        case .notch: safeArea = UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        case .phone: safeArea = UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0)
        case .pad: safeArea = UIEdgeInsets(top: 24, left: 0, bottom: 20, right: 0)
        }
        func stored(_ key: String, _ fallback: Double) -> CGFloat {
            CGFloat(defaults.object(forKey: key) as? Double ?? fallback)
        }
        let widgets = ReaderPageWidgetInsets(
            left: stored(Key.widgetLeft, preset.widgetLeft),
            right: stored(Key.widgetRight, preset.widgetRight),
            bottom: stored(Key.widgetBottom, preset.widgetBottom),
            titleLeft: stored(Key.widgetTitleLeft, preset.widgetTitleLeft),
            titleTop: stored(Key.widgetTitleTop, preset.widgetTitleTop)
        )
        let visibility = ReaderPageInfoVisibility(
            showChapterTitle: defaults.bool(forKey: Key.showChapterTitle),
            showChapterProgress: defaults.object(forKey: Key.showChapterProgress) as? Bool ?? true,
            showBookProgress: defaults.bool(forKey: Key.showBookProgress),
            showTime: defaults.bool(forKey: Key.showTime),
            showBattery: defaults.bool(forKey: Key.showBatteryView),
            showBatteryLevel: defaults.bool(forKey: Key.showBatteryLabel)
        )
        let isScroll = (defaults.object(forKey: Key.turnPageType) as? Int) == 3
        let protected = ReaderViewportLayout.protectedInsets(
            safeAreaInsets: safeArea, widgetInsets: widgets, visibility: visibility, isScroll: isScroll
        )
        if let storedTop {
            defaults.set(max(0, storedTop - Double(protected.top)).rounded(), forKey: Key.topMargin)
        }
        if let storedBottom {
            defaults.set(max(0, storedBottom - Double(protected.bottom)).rounded(), forKey: Key.bottomMargin)
        }
    }

    static var defaultDeviceClass: ReaderLayoutPreset.DeviceClass {
        // 按当前窗口判断，而不是设备型号 / 主屏：分屏、台前调度与折叠屏展开后随窗口变化。
        WindowMetrics.current.readerDeviceClass
    }
}

@MainActor
final class ReaderSpeechSettingsStore: ObservableObject {
    private enum Key {
        static let speakType = "tr_speakType"
        static let speechRate = "tr_speechRate"
        static let speechPitch = "tr_speechPitch"
        static let speechVoiceIdentifier = "tr_speechVoiceIdentifier"
        static let speechEngine = "tr_speechEngine"
        static let speechHTTPEndpoint = "tr_speechHTTPEndpoint"
        static let speechHTTPMethod = "tr_speechHTTPMethod"
        static let speechHTTPContentType = "tr_speechHTTPContentType"
        static let speechHTTPAuthTemplate = "tr_speechHTTPAuthTemplate"
        static let speechHTTPAuthToken = "tr_speechHTTPAuthToken"
        static let speechHTTPVoice = "tr_speechHTTPVoice"
        static let speechHTTPBodyTemplate = "tr_speechHTTPBodyTemplate"
    }

    private let defaults: UserDefaults
    private let secureStore: any SecureCredentialStoring

    @Published var speakType: Int { didSet { defaults.set(speakType, forKey: Key.speakType) } }
    @Published var speechRate: Double { didSet { defaults.set(speechRate, forKey: Key.speechRate) } }
    @Published var speechPitch: Double { didSet { defaults.set(speechPitch, forKey: Key.speechPitch) } }
    @Published var speechVoiceIdentifier: String { didSet { defaults.set(speechVoiceIdentifier, forKey: Key.speechVoiceIdentifier) } }
    @Published var speechEngine: Int { didSet { defaults.set(speechEngine, forKey: Key.speechEngine) } }
    @Published var speechHTTPEndpoint: String { didSet { defaults.set(speechHTTPEndpoint, forKey: Key.speechHTTPEndpoint) } }
    @Published var speechHTTPMethod: String { didSet { defaults.set(speechHTTPMethod, forKey: Key.speechHTTPMethod) } }
    @Published var speechHTTPContentType: String { didSet { defaults.set(speechHTTPContentType, forKey: Key.speechHTTPContentType) } }
    @Published var speechHTTPAuthTemplate: String { didSet { defaults.set(speechHTTPAuthTemplate, forKey: Key.speechHTTPAuthTemplate) } }
    @Published var speechHTTPAuthToken: String {
        didSet {
            _ = SensitiveCredentialMigration.saveSpeechHTTPAuthToken(
                speechHTTPAuthToken,
                defaults: defaults,
                secureStore: secureStore
            )
        }
    }
    @Published var speechHTTPVoice: String { didSet { defaults.set(speechHTTPVoice, forKey: Key.speechHTTPVoice) } }
    @Published var speechHTTPBodyTemplate: String { didSet { defaults.set(speechHTTPBodyTemplate, forKey: Key.speechHTTPBodyTemplate) } }

    init(
        defaults: UserDefaults = .standard,
        secureStore: any SecureCredentialStoring = KeychainCredentialStore.shared
    ) {
        self.defaults = defaults
        self.secureStore = secureStore
        speakType = defaults.integer(forKey: Key.speakType)
        speechRate = defaults.object(forKey: Key.speechRate) as? Double ?? 0.45
        speechPitch = defaults.object(forKey: Key.speechPitch) as? Double ?? 1.0
        speechVoiceIdentifier = defaults.string(forKey: Key.speechVoiceIdentifier) ?? ""
        speechEngine = defaults.integer(forKey: Key.speechEngine)
        speechHTTPEndpoint = defaults.string(forKey: Key.speechHTTPEndpoint) ?? ""
        speechHTTPMethod = defaults.string(forKey: Key.speechHTTPMethod) ?? CustomTTSHTTPMethod.post.rawValue
        speechHTTPContentType = defaults.string(forKey: Key.speechHTTPContentType) ?? CustomTTSEnginePreset.genericJSON.contentType
        speechHTTPAuthTemplate = defaults.string(forKey: Key.speechHTTPAuthTemplate) ?? ""
        speechHTTPAuthToken = SensitiveCredentialMigration.loadSpeechHTTPAuthToken(
            defaults: defaults,
            secureStore: secureStore
        )
        speechHTTPVoice = defaults.string(forKey: Key.speechHTTPVoice) ?? ""
        speechHTTPBodyTemplate = defaults.string(forKey: Key.speechHTTPBodyTemplate) ?? CustomTTSEnginePreset.genericJSON.bodyTemplate
    }
}
