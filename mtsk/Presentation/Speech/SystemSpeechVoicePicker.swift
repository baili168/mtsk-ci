import AVFoundation
import SwiftUI

/// All settings surfaces persist AVSpeech identifiers, not display names or
/// a language code that always resolves to that language's default speaker.
struct SystemSpeechVoicePicker: View {
    @Binding var identifier: String
    var defaultIdentifier = "zh-CN"
    var defaultTitle = "普通话 · 系统默认"
    var reload = 0
    var onLoaded: ((Bool) -> Void)? = nil
    @State private var voices: [VoiceOption] = []
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Picker("系统声音", selection: $identifier) {
            Text(defaultTitle).tag(defaultIdentifier)
            if defaultIdentifier != "zh-CN" { Text("普通话 · 系统默认").tag("zh-CN") }
            Text("粤语 · 系统默认").tag("zh-HK")
            Text("国语 · 系统默认").tag("zh-TW")
            Text("英语 · 系统默认").tag("en-US")
            if !identifier.isEmpty, ![defaultIdentifier, "zh-CN", "zh-HK", "zh-TW", "en-US"].contains(identifier),
               !voices.contains(where: { $0.identifier == identifier }) {
                Text("当前声音（未安装）").tag(identifier)
            }
            ForEach(voices, id: \.identifier) { voice in
                Text("\(voice.name) · \(voice.language)\(quality(voice))").tag(voice.identifier)
                    .accessibilityIdentifier("tts.voice." + voice.identifier)
            }
        }
        .accessibilityIdentifier("tts.system.voice")
        .task(id: "\(scenePhase)-\(reload)") {
            guard scenePhase == .active else { return }
            await refresh()
        }
    }

    private struct VoiceOption: Sendable {
        let identifier: String
        let name: String
        let language: String
        let quality: Int
    }

    @MainActor
    private func refresh() async {
        // The system voice service can block during initialization. Keep that
        // synchronous work off the UI executor and transfer only value data.
        let catalog = await SystemSpeechVoiceCatalog.load(refresh: true)
        guard !Task.isCancelled else { return }
        let loaded = await Self.options(from: catalog)
        guard !Task.isCancelled else { return }
        voices = loaded
        onLoaded?(!loaded.isEmpty)
    }

    private nonisolated static func options(from catalog: SystemSpeechVoiceCatalog.Snapshot) async -> [VoiceOption] {
        let loaded = catalog.voices.map {
            VoiceOption(identifier: $0.identifier, name: $0.name,
                        language: $0.language, quality: $0.quality.rawValue)
        }.sorted {
            if $0.language.hasPrefix("zh") != $1.language.hasPrefix("zh") { return $0.language.hasPrefix("zh") }
            return "\($0.language)-\($0.name)-\($0.quality)".localizedStandardCompare("\($1.language)-\($1.name)-\($1.quality)") == .orderedAscending
        }
        return loaded
    }

    private func quality(_ voice: VoiceOption) -> String {
        if voice.quality == AVSpeechSynthesisVoiceQuality.enhanced.rawValue { return " · 增强" }
        if voice.quality > AVSpeechSynthesisVoiceQuality.enhanced.rawValue { return " · 高品质" }
        return ""
    }
}
