import SwiftUI

struct SpeechListeningRequest: Identifiable {
    let id = UUID()
    let bookID: String
    let source: any ReadAloudChapterSource
    let chapter: Int
    let startPlayback: () -> Void
}

/// 缩短起播：这本书已经在听书设置里选过模式和服务，且那个服务现在还能直接用（已启用、配置完整、
/// 已同意发送），就不再每次弹设置页，直接按上次的选择开播。改模式 / 音色从「朗读模式与配音」
/// 或播放页的音色胶囊进入。
enum SpeechListeningQuickStart {
    struct Defaults: Codable {
        let mode: SpeechListeningMode
        let profileID: UUID
        let voice: String
    }

    static let defaultsKey = "reader.listening.defaultsForNewBooks"

    #if DEBUG
    // UserDefaults can outlive a fresh UI-test database (including retries).
    static let usesOfflineSetup = ProcessInfo.processInfo.arguments.contains("-ui-testing")
        && ProcessInfo.processInfo.arguments.contains("-ui-test-listening-system")
    #endif

    @MainActor
    static func readyProfile(
        for configuration: SpeechRoleConfiguration,
        profiles: [TTSProviderProfile],
        allowsMultiple: Bool = true,
        allowsCustomThirdParty: Bool = true,
        allowsOfficial: Bool = true,
        defaultsForNewBooks: Defaults? = nil,
        isConsentGranted: (TTSProviderProfile) -> Bool
    ) -> TTSProviderProfile? {
        let fallback = configuration.listeningMode == nil && configuration.roles.isEmpty ? defaultsForNewBooks : nil
        guard let mode = configuration.listeningMode ?? fallback?.mode, mode == .single || allowsMultiple else { return nil }
        let savedID = fallback?.profileID ?? (mode == .single ? configuration.singleProfileID : configuration.castProfileID)
        guard let savedID,
              var profile = profiles.first(where: { $0.id == savedID && $0.isEnabled }) else { return nil }
        let requiresFallback = !profile.kind.isAvailableInBuild
        if requiresFallback { profile = SpeechAccessPolicy.systemFallbackProfile(in: profiles) }
        switch profile.accessTier {
        case .system:
            break
        case .customThirdParty:
            guard allowsCustomThirdParty else { return nil }
        case .official:
            guard allowsOfficial else { return nil }
        }
        if let fallback, !requiresFallback { profile.voice = fallback.voice }
        guard profile.isCredentialConfigurationComplete, isConsentGranted(profile) else { return nil }
        return profile
    }

    @MainActor
    static func readyProfile(forBook bookID: String) -> TTSProviderProfile? {
        #if DEBUG
        if usesOfflineSetup { return nil }
        #endif
        let roles = SpeechRoleStore.shared
        let configuration = roles.configuration(for: bookID)
        let defaults = UserDefaults.standard.data(forKey: defaultsKey)
            .flatMap { try? JSONDecoder().decode(Defaults.self, from: $0) }
        let allowsOfficial = SpeechAccessPolicy.hasUnlimitedOfficialListening()
            || !OfficialListeningQuotaStore.shared.isExhausted()
        guard let profile = readyProfile(
            for: configuration,
            profiles: TTSProfileStore.shared.profiles,
            allowsMultiple: SpeechAccessPolicy.allowsMultiRole(),
            allowsCustomThirdParty: SpeechAccessPolicy.allowsCustomThirdPartyTTS(),
            allowsOfficial: allowsOfficial,
            defaultsForNewBooks: defaults,
            isConsentGranted: { CloudTTSConsentStore.shared.isGranted(for: $0) }
        ) else { return nil }
        if configuration.listeningMode == nil, let defaults {
            do {
                switch defaults.mode {
                case .single: try roles.selectSingleVoice(profile, for: bookID)
                case .multiple: try roles.selectCastProfile(profile, for: bookID)
                }
            } catch {
                return nil
            }
        }
        return profile
    }
}

extension View {
    func listeningSetup(_ request: Binding<SpeechListeningRequest?>,
                        onDismiss: (() -> Void)? = nil) -> some View {
        modifier(ListeningSetupSheet(request: request, onDismiss: onDismiss))
    }
}

private struct ListeningSetupSheet: ViewModifier {
    @Binding var request: SpeechListeningRequest?
    let onDismiss: (() -> Void)?
    @State private var afterDismiss: (() -> Void)?
    func body(content: Content) -> some View {
        content.sheet(item: $request, onDismiss: {
            request = nil
            let action = afterDismiss
            afterDismiss = nil
            action?()
            onDismiss?()
        }) { item in
            SpeechListeningSetupView(request: item) { start in
                guard request?.id == item.id else { return }
                afterDismiss = start ? item.startPlayback : nil
                request = nil
            }
        }
    }
}

struct SpeechListeningSetupView: View {
    let request: SpeechListeningRequest
    let onFinish: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var isFinishing = false
    @ObservedObject private var profiles = TTSProfileStore.shared
    @ObservedObject private var officialQuota = OfficialListeningQuotaStore.shared
    @State private var requestedMode: SpeechListeningMode
    @State private var allowsMultiple = SpeechAccessPolicy.allowsMultiRole()
    @State private var allowsCustomThirdParty = SpeechAccessPolicy.allowsCustomThirdPartyTTS()
    @State private var paywallFeature: PremiumFeature?
    @State private var recognition: SpeechBookRecognition
    @State private var profileID: UUID
    @State private var book: SpeechRoleConfiguration
    private struct RoleEdit: Identifiable {
        let role: SpeechRole
        var original: SpeechRole?
        var id: UUID { role.id }
    }
    @State private var editing: RoleEdit?
    @State private var showingRecognition = false
    @State private var showingAllRoles = false
    @State private var roleSearch = ""
    @FocusState private var roleSearchFocused: Bool
    @State private var scope = Scope.current
    @State private var count = 2
    @State private var voice = ""
    @State private var voices: [TTSVoice] = []
    @State private var catalogReady = false
    @State private var draft: SpeechBookCastDraft?
    @State private var analysis: Task<Void, Never>?
    @State private var message: String?
    @State private var status = ""
    @State private var consent: TTSProviderProfile?
    @State private var afterConsent: Action?
    @State private var consentGranted = false
    @State private var reload = 0
    @StateObject private var audition = SpeechVoiceAudition()
    @State private var auditioningRoleID: UUID?
    /// 试听云端声音前需要先同意发送；同意后接着试听。
    @State private var pendingAudition: (() -> Void)?
    @State private var rememberForNewBooks = false
    private enum Scope { case current, consecutive, whole }
    private enum Action { case analyze, play, listVoices }

    init(request: SpeechListeningRequest, onFinish: @escaping (Bool) -> Void) {
        self.request = request
        self.onFinish = onFinish
        let saved = SpeechRoleStore.shared.configuration(for: request.bookID)
        _book = State(initialValue: saved)
        let requestedMode = saved.listeningMode ?? (saved.roles.isEmpty ? .single : .multiple)
        _requestedMode = State(initialValue: requestedMode)
        let mode: SpeechListeningMode = SpeechAccessPolicy.allowsMultiRole() ? requestedMode : .single
        let allowsCustom = SpeechAccessPolicy.allowsCustomThirdPartyTTS()
        _recognition = State(initialValue: saved.recognitionSource == .official ? .local : (saved.recognitionSource ?? .local))
        let selected = mode == .single ? saved.singleProfileID : saved.castProfileID
        let savedProfile = selected.flatMap { id in TTSProfileStore.shared.profiles.first { $0.id == id && $0.isEnabled } }
        let usableSavedID = savedProfile.flatMap { profile -> UUID? in
            if !profile.kind.isAvailableInBuild { return SpeechAccessPolicy.systemFallbackProfile(in: TTSProfileStore.shared.profiles).id }
            if profile.accessTier == .customThirdParty && !allowsCustom { return nil }
            return profile.id
        }
        let defaultID = TTSProviderProfile.defaultSystem.id
        #if DEBUG
        _profileID = State(initialValue: SpeechListeningQuickStart.usesOfflineSetup ? TTSProviderProfile.defaultSystem.id : (usableSavedID ?? defaultID))
        #else
        _profileID = State(initialValue: usableSavedID ?? defaultID)
        #endif
    }

    private var mode: SpeechListeningMode { allowsMultiple ? requestedMode : .single }
    private var profile: TTSProviderProfile? { profiles.profiles.first { $0.id == profileID && $0.isEnabled } }
    private var isSelectedProfileLockedCustom: Bool {
        profile?.accessTier == .customThirdParty && !allowsCustomThirdParty
    }
    private var isOfficialQuotaLimitedAndExhausted: Bool {
        guard profile?.isOfficial == true, !SpeechAccessPolicy.hasUnlimitedOfficialListening() else { return false }
        return officialQuota.isExhausted()
    }
    private var indices: [Int] {
        let selection: SpeechAnalysisScope
        switch scope {
        case .current: selection = .current
        case .consecutive: selection = .consecutive(count)
        case .whole: selection = .wholeBook
        }
        return selection.indices(in: request.source, startingAt: request.chapter)
    }

    /// 演员表先显示几个角色，其余可在同一页展开。
    private static let rosterPreviewLimit = 3
    /// 头像宽 + 左右间距：行间分隔线从名字处开始。
    private static let rowDividerInset: CGFloat = 62

    // 听书设置页（演员表样式）：模式卡片 · 演员表 · 语音服务 · 底部固定的开始按钮。
    var body: some View {
        CompatibleNavigationRoot {
            setupScroll
            .background(InkPaper.groupedCanvas.ignoresSafeArea())
            .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
            .navigationTitle("听书")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { finish(start: false) }
                        .foregroundStyle(InkPaper.secondaryText)
                        .disabled(editing != nil)
                        .accessibilityIdentifier("listening.close")
                }
            }
            .task(id: "\(profileID)-\(reload)") { await loadVoices() }
            .onChange(of: mode) { _ in
                cancelAnalysis()
                audition.stop()
                editing = nil
                draft = nil
                showingRecognition = false
                let saved = SpeechRoleStore.shared.configuration(for: request.bookID)
                let id = mode == .single ? saved.singleProfileID : saved.castProfileID
                if let id, let savedProfile = profiles.profiles.first(where: { $0.id == id && $0.isEnabled }) {
                    profileID = savedProfile.kind.isAvailableInBuild ? id : SpeechAccessPolicy.systemFallbackProfile(in: profiles.profiles).id
                } else if mode == .multiple, saved.singleProfileID == nil { profileID = TTSProviderProfile.defaultSystem.id }
                reload += 1
            }
            .onReceive(SpeechRoleStore.shared.changes) { id in
                if id == request.bookID { book = SpeechRoleStore.shared.configuration(for: id) }
            }
            .sheet(item: $consent, onDismiss: {
                let action = afterConsent
                let queuedAudition = pendingAudition
                afterConsent = nil
                pendingAudition = nil
                if consentGranted {
                    if let action { perform(action) } else { queuedAudition?() }
                }
                consentGranted = false
            }) { p in CloudTTSConsentView(profile: p) { consentGranted = true } }
        }
        .interactiveDismissDisabled(editing != nil)
        .onReceive(PremiumGate.observedAccess(for: .multiRoleListening)) { allowsMultiple = $0 }
        .onReceive(PremiumGate.observedAccess(for: .customThirdPartyTTS)) { allowsCustomThirdParty = $0 }
        .premiumPaywallSheet(feature: $paywallFeature) { unlocked in
            switch unlocked {
            case .multiRoleListening:
                requestedMode = .multiple
            case .customThirdPartyTTS:
                allowsCustomThirdParty = true
                reload += 1
            default:
                break
            }
        }
        .onDisappear {
            if !isFinishing { cancelAnalysis(); audition.stop() }
        }
    }

    // Explicit close and play must finish the same presentation exactly once.
    // Leave the analysis view in place during dismissal instead of rebuilding
    // its roster. Interactive dismissal is cleaned up by onDisappear above.
    private func finish(start: Bool) {
        guard !isFinishing else { return }
        isFinishing = true
        analysis?.cancel()
        audition.stop()
        onFinish(start)
        dismiss()
    }

    private var setupScroll: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    modeCards.disabled(editing != nil)
                    content
                    if editing == nil, analysis == nil {
                        Toggle("以后打开新书时沿用此朗读设置", isOn: $rememberForNewBooks)
                            .appFont(size: 14)
                            .padding(.top, AppSpacing.standard)
                            .accessibilityIdentifier("listening.rememberForNewBooks")
                    }
                    if let note = message ?? audition.error {
                        Text(note)
                            .appFont(size: 13)
                            .foregroundStyle(InkPaper.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, AppSpacing.compact)
                            .padding(.horizontal, AppSpacing.xSmall)
                    }
                }
                .padding(.horizontal, AppSpacing.standard)
                .padding(.bottom, AppSpacing.extraLarge)
            }
            .onChange(of: editing?.id) { id in
                if let id { scroll.scrollTo(id, anchor: .top) }
            }
        }
    }

    @ViewBuilder private var content: some View {
        if let draft {
            draftContent(draft)
        } else if analysis != nil {
            analysisContent
        } else if mode == .single {
            synthesisContent
        } else if showingRecognition {
            recognitionContent
        } else {
            rosterContent
            synthesisContent.disabled(editing != nil)
        }
    }

    // MARK: - 模式

    private var modeCards: some View {
        HStack(alignment: .top, spacing: AppSpacing.compact) {
            modeCard(.single, title: "单人朗读", detail: "一个声音读到底")
            modeCard(.multiple, title: "多人朗读", detail: "旁白和角色各用一个声音")
        }
        // 两张卡等高：按较高的那张撑开，不再写死最小高度留出大片空白。
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, AppSpacing.compact)
        .disabled(analysis != nil)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("listening.mode")
    }

    private func modeCard(_ value: SpeechListeningMode, title: String, detail: String) -> some View {
        let selected = mode == value
        let requiresPro = value == .multiple && !allowsMultiple
        let shape = RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
        return Button {
            guard !selected else { return }
            AppHaptics.selection()
            if requiresPro {
                Task {
                    do {
                        try await PremiumGate.current?.requireResolved(.multiRoleListening)
                        requestedMode = value
                    } catch is CancellationError {}
                    catch let required as PremiumRequiredError { paywallFeature = required.feature }
                    catch { message = error.localizedDescription }
                }
            } else {
                requestedMode = value
            }
        } label: {
            VStack(alignment: .leading, spacing: AppSpacing.xSmall) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title)
                        .appFont(size: 16, weight: .semibold)
                        .foregroundStyle(InkPaper.primaryText)
                    Spacer(minLength: AppSpacing.xSmall)
                    // 选中只用墨色（勾 + 描边），强调色留给「添加角色」，页面上不再同时出现几种颜色。
                    if requiresPro {
                        PremiumFeatureBadge()
                    } else {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .appFont(size: 17, weight: .regular)
                            .foregroundStyle(selected ? InkPaper.primaryText : InkPaper.tertiaryText)
                    }
                }
                Text(detail)
                    .appFont(size: 12)
                    .foregroundStyle(InkPaper.secondaryText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, AppSpacing.compact)
            .padding(.vertical, AppSpacing.compact)
            .background(shape.fill(selected ? InkPaper.cardSurface : InkPaper.cardSurface.opacity(0.55)))
            .overlay(shape.strokeBorder(selected ? InkPaper.primaryText : InkPaper.separator, lineWidth: selected ? 1.2 : 0.5))
            .contentShape(shape)
        }
        .buttonStyle(AppPressableButtonStyle())
        .accessibilityElement(children: .ignore)
        // UI 测试按「单人朗读 / 多人朗读」找这两个选项，标签只放标题，说明放 hint。
        .accessibilityLabel(title)
        .accessibilityHint(detail)
        .accessibilityValue(requiresPro ? String(localized: "需要 Pro") : "")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: - 演员表

    private var roster: [SpeechRole] {
        book.roles.reversed().filter { $0.manuallyConfigured == true } + book.roles.filter { $0.manuallyConfigured != true }
    }

    /// 每个角色已分到的对白句数（演员表副标题）。
    private var lineCounts: [UUID: Int] {
        book.annotations.reduce(into: [:]) { counts, annotation in counts[annotation.roleID, default: 0] += 1 }
    }

    @ViewBuilder private var rosterContent: some View {
        let roles = roster
        let counts = lineCounts
        let canExpand = roles.count > Self.rosterPreviewLimit
        let expanded = canExpand && showingAllRoles
        let visibleRoles = expanded ? roles.filter { role in
            roleSearch.isEmpty || role.attributionNames.contains { $0.localizedCaseInsensitiveContains(roleSearch) }
        } : Array(roles.prefix(Self.rosterPreviewLimit))
        sectionHeader("本书演员表 · \(roles.count + 1) 位") {
            Button { beginEditing(SpeechRole(name: "", profileID: profileID)) } label: {
                Label("添加角色", systemImage: "plus")
                    .appFont(size: 14, weight: .semibold)
                    .foregroundStyle(XiangseStyle.readerAccent)
                    .frame(minHeight: AppControlMetrics.minimumTouchTarget)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(editing != nil)
            .accessibilityIdentifier("listening.addRole")
        }
        card {
            if let editing, editing.original == nil {
                inlineRoleEditor(editing)
                    .id(editing.id)
                rowDivider(inset: 0)
            }
            roleEntry(book.narrator, counts: counts)
            if expanded {
                rowDivider()
                allRolesButton(count: roles.count)
                TextField("角色名或别名", text: $roleSearch)
                    .appFont(size: 15)
                    .textFieldStyle(.roundedBorder)
                    .focused($roleSearchFocused)
                    .disabled(editing != nil)
                    .padding(.horizontal, AppSpacing.standard)
                    .padding(.bottom, AppSpacing.small)
                    .accessibilityIdentifier("listening.roles.search")
                if visibleRoles.isEmpty {
                    Text("没有匹配的角色")
                        .appFont(size: 14)
                        .foregroundStyle(InkPaper.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(AppSpacing.standard)
                }
            }
            ForEach(visibleRoles) { role in
                rowDivider(inset: Self.rowDividerInset)
                roleEntry(role, counts: counts)
            }
            if canExpand && !expanded {
                rowDivider()
                allRolesButton(count: roles.count)
            }
        }
        aiRecognitionEntry.disabled(editing != nil)
    }

    private func allRolesButton(count: Int) -> some View {
        Button {
            showingAllRoles.toggle()
            if !showingAllRoles { roleSearch = "" }
        } label: {
            HStack {
                if showingAllRoles { Text("收起角色列表") } else { Text("查看全部角色（\(count)）") }
                Spacer()
                Image(systemName: showingAllRoles ? "chevron.up" : "chevron.down")
                    .appFont(size: 12, weight: .semibold)
                    .foregroundStyle(InkPaper.tertiaryText)
                    .accessibilityHidden(true)
            }
            .appFont(size: 15)
            .foregroundStyle(InkPaper.primaryText)
            .frame(minHeight: 48)
            .padding(.horizontal, AppSpacing.standard)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(editing != nil)
        .accessibilityIdentifier("listening.roles.all")
    }

    private func beginEditing(_ role: SpeechRole, original: SpeechRole? = nil) {
        roleSearchFocused = false
        audition.stop()
        editing = RoleEdit(role: role, original: original)
    }

    @ViewBuilder private func roleEntry(_ role: SpeechRole, counts: [UUID: Int]) -> some View {
        roleRow(role, counts: counts)
            .id(role.id)
        if let editing, editing.id == role.id {
            rowDivider(inset: 0)
            inlineRoleEditor(editing)
        }
    }

    private func inlineRoleEditor(_ edit: RoleEdit) -> some View {
        SpeechRoleEditor(
            role: edit.role,
            isNarrator: edit.id == book.narrator.id,
            fallback: profile,
            sample: book.annotations.first { $0.roleID == edit.id }?.text,
            onInlineClose: { editing = nil }
        ) { updated in
            try SpeechRoleStore.shared.saveRole(updated, replacing: edit.original, for: request.bookID)
        }
    }

    private func editable(_ role: SpeechRole) -> SpeechRole {
        guard let profile, let resolved = role.profile(in: profiles.profiles, fallback: profile) else { return role }
        var copy = role
        copy.profileID = resolved.id
        copy.voice = resolved.voice
        return copy
    }

    /// 一行一个角色：头像 · 名字与副标题 · 音色胶囊（点整行编辑），右侧试听。
    private func roleRow(_ role: SpeechRole, counts: [UUID: Int]) -> some View {
        HStack(spacing: AppSpacing.xSmall) {
            Button { beginEditing(editable(role), original: role) } label: {
                HStack(spacing: AppSpacing.compact) {
                    roleAvatar(role)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(role.name)
                            .appFont(size: 16, weight: .semibold)
                            .foregroundStyle(InkPaper.primaryText)
                            .lineLimit(1)
                        Text(roleDetail(role, counts: counts))
                            .appFont(size: 12)
                            .foregroundStyle(InkPaper.tertiaryText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: AppSpacing.small)
                    HStack(spacing: AppSpacing.xSmall) {
                        Text(voiceName(for: role))
                            .lineLimit(1)
                        Image(systemName: editing?.id == role.id ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .accessibilityHidden(true)
                    }
                    .appFont(size: 13)
                    .foregroundStyle(InkPaper.secondaryText)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(InkPaper.primaryText.opacity(0.06)))
                }
                .frame(minHeight: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(editing != nil)
            .accessibilityHint("在演员表中编辑角色和配音")
            .accessibilityIdentifier("listening.role.\(role.name)")
            auditionButton(role).disabled(editing != nil)
        }
        .padding(.leading, AppSpacing.compact)
        .padding(.trailing, AppSpacing.xSmall)
    }

    private func roleAvatar(_ role: SpeechRole, narratorID: UUID? = nil) -> some View {
        let isNarrator = role.id == (narratorID ?? book.narrator.id)
        let initial = role.name.trimmingCharacters(in: .whitespacesAndNewlines).first.map(String.init) ?? "?"
        return Text(initial)
            .appFont(size: 15, weight: .bold)
            .foregroundStyle(isNarrator ? InkPaper.groupedCanvas : SpeechRolePalette.avatarText)
            .frame(width: 38, height: 38)
            .background(Circle().fill(isNarrator ? InkPaper.primaryText : roleTint(role)))
            .accessibilityHidden(true)
    }

    private func roleTint(_ role: SpeechRole) -> Color {
        if let index = book.roles.firstIndex(where: { $0.id == role.id }) { return SpeechRolePalette.color(at: index) }
        return SpeechRolePalette.color(for: role.id)
    }

    private func roleDetail(_ role: SpeechRole, counts: [UUID: Int]) -> String {
        if role.id == book.narrator.id { return String(localized: "全书叙述") }
        var parts: [String] = []
        if let aliases = role.aliases, !aliases.isEmpty { parts.append(aliases.prefix(2).joined(separator: "、")) }
        if let count = counts[role.id], count > 0 { parts.append(String(localized: "\(count) 句")) }
        return parts.isEmpty ? String(localized: "还没有分到对白") : parts.joined(separator: " · ")
    }

    private func voiceName(for role: SpeechRole) -> String {
        let selected = editable(role)
        let system = profiles.profiles.first(where: { $0.id == selected.profileID })?.kind == .system
        let nativeVoice = system ? SystemSpeechVoiceCatalog.current?.resolve(selected.voice)?.name : nil
        return voices.first { $0.id == selected.voice }?.name ?? nativeVoice
            ?? (selected.voice.isEmpty ? String(localized: "默认声音") : selected.voice)
    }

    // MARK: - 试听

    private func auditionProfile(for role: SpeechRole) -> TTSProviderProfile? {
        let selected = editable(role)
        guard var target = profiles.profiles.first(where: { $0.id == selected.profileID && $0.isEnabled }) else { return nil }
        target.voice = selected.voice
        return target
    }

    private func auditionButton(_ role: SpeechRole) -> some View {
        let playing = audition.active && auditioningRoleID == role.id
        return Button { toggleAudition(role) } label: {
            Image(systemName: playing ? "stop.fill" : "play.fill")
                .appFont(size: 11, weight: .bold)
                .foregroundStyle(InkPaper.primaryText)
                .frame(width: 32, height: 32)
                .overlay(Circle().strokeBorder(InkPaper.separator, lineWidth: 1))
                .frame(width: AppControlMetrics.minimumTouchTarget, height: AppControlMetrics.minimumTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(auditionProfile(for: role) == nil)
        .accessibilityLabel(playing ? "停止试听" : "试听\(role.name)的声音")
        .accessibilityIdentifier("listening.audition.\(role.name)")
    }

    private func toggleAudition(_ role: SpeechRole) {
        if audition.active && auditioningRoleID == role.id {
            audition.stop()
            auditioningRoleID = nil
            return
        }
        guard let target = auditionProfile(for: role) else { return }
        switch SpeechAccessPolicy.decision(for: target, quota: officialQuota) {
        case .allowed:
            break
        case .requiresPremium(let feature):
            paywallFeature = feature
            return
        case .officialQuotaExhausted(let resetsAt):
            message = OfficialListeningQuotaExhaustedError(
                dailyLimitSeconds: officialQuota.dailyLimitSeconds,
                resetsAt: resetsAt
            ).localizedDescription
            return
        }
        guard target.isCredentialConfigurationComplete else { message = "请先配置所选语音服务。"; return }
        message = nil
        let sample = book.annotations.first { $0.roleID == role.id }?.text
            ?? String(localized: "你好，我是\(role.name)。这是我的声音。")
        let start = {
            auditioningRoleID = role.id
            audition.start(profile: target, text: sample)
        }
        if CloudTTSConsentStore.shared.isGranted(for: target) {
            start()
        } else {
            pendingAudition = start
            consent = target
        }
    }

    // MARK: - AI 识别

    private var aiRecognitionEntry: some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
        return Button { showingRecognition = true; message = nil } label: {
            HStack(spacing: AppSpacing.compact) {
                Image(systemName: "sparkles")
                    .appFont(size: 15, weight: .semibold)
                    .foregroundStyle(InkPaper.secondaryText)
                    .frame(width: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text("AI 识别角色")
                        .appFont(size: 15, weight: .semibold)
                        .foregroundStyle(InkPaper.primaryText)
                    Text(analyzedSummary)
                        .appFont(size: 12)
                        .foregroundStyle(InkPaper.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: AppSpacing.small)
                Image(systemName: "chevron.right")
                    .appFont(size: 13, weight: .semibold)
                    .foregroundStyle(InkPaper.tertiaryText)
            }
            .padding(.horizontal, AppSpacing.compact)
            .frame(minHeight: 58)
            .background(shape.strokeBorder(InkPaper.tertiaryText.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
            .contentShape(shape)
        }
        .buttonStyle(AppPressableButtonStyle())
        .padding(.top, AppSpacing.compact)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("AI 识别角色")
        .accessibilityValue(analyzedSummary)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("listening.ai")
    }

    private var recognitionTitle: String {
        switch recognition {
        case .official: return String(localized: "官方 AI")
        case .local: return String(localized: "本地识别")
        case .custom: return String(localized: "自定义大模型")
        }
    }

    private var scopeTitle: String {
        switch scope {
        case .current: return String(localized: "本章")
        case .consecutive: return String(localized: "连续几章")
        case .whole: return String(localized: "整本书")
        }
    }

    private var analyzedSummary: String {
        let count = book.analyzedChapters?.count ?? 0
        return count > 0 ? String(localized: "已分析 \(count) 章，可以继续识别") : String(localized: "自动找出对白的说话人并分配声音")
    }

    @ViewBuilder private var recognitionContent: some View {
        sectionHeader("AI 识别角色")
        card {
            menuRow("识别方式", value: recognitionTitle, identifier: "listening.recognizer") {
                Picker("识别方式", selection: $recognition) {
                    Text("本地识别").tag(SpeechBookRecognition.local)
                    Text("自定义大模型").tag(SpeechBookRecognition.custom)
                }
            }
            if recognition == .custom {
                rowDivider()
                NavigationLink { SpeechRoleAISettingsView(customOnly: true) } label: { linkLabel("配置角色分析接口") }
                    .buttonStyle(.plain)
            }
            rowDivider()
            menuRow("分析范围", value: scopeTitle, identifier: "listening.scope") {
                Picker("分析范围", selection: $scope) {
                    Text("本章").tag(Scope.current)
                    Text("连续几章").tag(Scope.consecutive)
                    Text("整本书").tag(Scope.whole)
                }
            }
            if scope == .consecutive {
                let remaining = max(1, request.source.chapterList.filter { $0.index >= request.chapter }.count)
                rowDivider()
                Stepper(value: $count, in: 1...remaining) {
                    Text("从本章起连续 \(min(count, remaining)) 章")
                        .appFont(size: 15)
                        .foregroundStyle(InkPaper.primaryText)
                }
                .accessibilityIdentifier("listening.count")
                .frame(minHeight: 48)
                .padding(.horizontal, AppSpacing.standard)
            }
        }
        if recognition != .local {
            noteText("将所选 \(indices.count) 章正文发送给\(recognition == .official ? "小米 MiMo" : customRecipient)进行角色分析。")
        }
        Button { showingRecognition = false } label: {
            Label("返回演员表", systemImage: "chevron.left")
                .appFont(size: 14, weight: .medium)
                .foregroundStyle(InkPaper.secondaryText)
                .frame(minHeight: AppControlMetrics.minimumTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, AppSpacing.small)
        .padding(.horizontal, AppSpacing.xSmall)
    }

    @ViewBuilder private var analysisContent: some View {
        sectionHeader("正在识别角色")
        card {
            HStack(spacing: AppSpacing.compact) {
                ProgressView()
                Text(status)
                    .appFont(size: 15)
                    .foregroundStyle(InkPaper.primaryText)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .padding(.horizontal, AppSpacing.standard)
            rowDivider()
            actionRow("取消分析", role: .cancel) { cancelAnalysis() }
        }
    }

    @ViewBuilder private func draftContent(_ draft: SpeechBookCastDraft) -> some View {
        sectionHeader("配音表 · \(draft.chapterCount) 章")
        if draft.lines.isEmpty && recognition != .local {
            noteText("所选章节没有待确认的对白。", bottom: true)
        }
        if draft.incompleteBatches > 0 {
            noteText("AI 有 \(draft.incompleteBatches) 批结果不完整。未识别的对白会按旁白朗读，也可在文稿里逐句修改。", bottom: true)
        }
        card {
            castRow(draft.configuration.narrator, draft)
            ForEach(draft.configuration.roles) { role in
                rowDivider(inset: Self.rowDividerInset)
                castRow(role, draft)
            }
        }
        if !draft.lines.isEmpty {
            sectionHeader("待确认对白 · \(draft.lines.count) 条")
            card {
                NavigationLink {
                    SpeechCastReviewList(draft: Binding(get: { self.draft ?? draft }, set: { self.draft = $0 }))
                } label: { linkLabel("核对或修改说话人") }
                .buttonStyle(.plain)
                .accessibilityIdentifier("listening.review")
            }
        }
        HStack(spacing: AppSpacing.compact) {
            secondaryButton("确认应用", identifier: "listening.apply") {
                do {
                    try draft.confirm(in: .shared)
                    self.draft = nil
                    showingRecognition = false
                } catch { message = error.localizedDescription }
            }
            secondaryButton("取消此次分析", identifier: "listening.discard") {
                self.draft = nil
                showingRecognition = false
            }
        }
        .padding(.top, AppSpacing.standard)
    }

    // MARK: - 朗读声音

    @ViewBuilder private var synthesisContent: some View {
        sectionHeader(mode == .single ? "朗读声音" : "配音服务")
        card {
            menuRow("语音服务", value: profile?.name ?? String(localized: "请选择"), identifier: "listening.engine") {
                Picker("语音引擎", selection: $profileID) {
                    ForEach(profiles.profiles.filter { $0.isEnabled && $0.kind.isAvailableInBuild }) { item in
                        let locked = item.accessTier == .customThirdParty && !allowsCustomThirdParty
                        Text(locked ? "\(item.name)（Pro）" : item.name).tag(item.id)
                    }
                }
            }
            if isSelectedProfileLockedCustom {
                rowDivider()
                Button {
                    Task {
                        do {
                            try await SpeechAccessPolicy.requireResolvedCustomThirdPartyTTS()
                            allowsCustomThirdParty = true
                            reload += 1
                        } catch is CancellationError {}
                        catch let required as PremiumRequiredError { paywallFeature = required.feature }
                        catch { message = error.localizedDescription }
                    }
                } label: {
                    HStack(spacing: AppSpacing.small) {
                        Text("非 Pro 版本仅支持 iOS 系统语音及已配置的自定义语音")
                            .appFont(size: 13)
                            .foregroundStyle(InkPaper.secondaryText)
                            .multilineTextAlignment(.leading)
                        Spacer()
                        PremiumFeatureBadge()
                    }
                    .frame(minHeight: 48)
                    .padding(.horizontal, AppSpacing.standard)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("listening.customTTS.pro")
            } else if profile?.isOfficial == true, !SpeechAccessPolicy.hasUnlimitedOfficialListening() {
                rowDivider()
                HStack(spacing: AppSpacing.small) {
                    Text(officialQuota.remainingSummaryText())
                        .appFont(size: 13)
                        .foregroundStyle(isOfficialQuotaLimitedAndExhausted ? .orange : InkPaper.secondaryText)
                    Spacer()
                    if PremiumGate.current?.isEnforced == true {
                        Button("升级 Pro 不限时长") {
                            paywallFeature = .customThirdPartyTTS
                        }
                        .appFont(size: 13, weight: .semibold)
                        .foregroundStyle(XiangseStyle.readerAccent)
                    }
                }
                .frame(minHeight: 44)
                .padding(.horizontal, AppSpacing.standard)
                .accessibilityIdentifier("listening.official.quota")
            }
            if mode == .single, !isSelectedProfileLockedCustom {
                if profile?.kind == .system {
                    rowDivider()
                    pickerRow("声音") {
                        SystemSpeechVoicePicker(identifier: $voice, reload: reload) { available in
                            guard !isFinishing, profile?.kind == .system, mode == .single else { return }
                            catalogReady = available
                            if !available { message = "暂时无法读取系统声音，请在系统设置中检查已下载的声音后重试。" }
                        }
                        .accessibilityIdentifier("listening.voice")
                    }
                } else if !voices.isEmpty {
                    rowDivider()
                    menuRow("声音", value: voices.first { $0.id == voice }?.name ?? (voice.isEmpty ? String(localized: "默认声音") : voice),
                            identifier: "listening.voice") {
                        Picker("声音", selection: $voice) {
                            if !voices.contains(where: { $0.id == voice }) { Text(voice.isEmpty ? "默认声音" : voice).tag(voice) }
                            ForEach(voices) { Text($0.name).tag($0.id) }
                        }
                    }
                } else if profile?.isOfficial == false {
                    rowDivider()
                    HStack(spacing: AppSpacing.compact) {
                        Text("音色 ID")
                            .appFont(size: 15)
                            .foregroundStyle(InkPaper.primaryText)
                        TextField("可使用服务默认值", text: $voice)
                            .appFont(size: 15)
                            .multilineTextAlignment(.trailing)
                            .textInputAutocapitalization(.never)
                    }
                    .frame(minHeight: 48)
                    .padding(.horizontal, AppSpacing.standard)
                }
            }
            if !isSelectedProfileLockedCustom && !catalogReady && profile?.isOfficial == true {
                rowDivider()
                if message == nil {
                    HStack(spacing: AppSpacing.small) {
                        ProgressView()
                        Text("读取声音目录")
                            .appFont(size: 15)
                            .foregroundStyle(InkPaper.secondaryText)
                    }
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .padding(.horizontal, AppSpacing.standard)
                } else {
                    actionRow("重新读取声音目录") { reload += 1 }
                }
            }
            if profile?.kind == .system, !catalogReady, message != nil {
                rowDivider()
                actionRow("重新读取系统声音") { reload += 1 }
            }
            if let profile, !isSelectedProfileLockedCustom, !profile.isOfficial && profile.kind != .system, !catalogReady {
                rowDivider()
                actionRow("读取可用音色") { perform(.listVoices) }
            }
            rowDivider()
            NavigationLink { TTSConfigSettingsView() } label: { linkLabel("听书与语音服务设置") }
                .buttonStyle(.plain)
        }
    }

    @ViewBuilder private func castRow(_ role: SpeechRole, _ preview: SpeechBookCastDraft) -> some View {
        let selected = preview.voice(for: role)
        HStack(spacing: AppSpacing.compact) {
            roleAvatar(role, narratorID: preview.configuration.narrator.id)
            Text(role.name)
                .appFont(size: 15, weight: .semibold)
                .foregroundStyle(InkPaper.primaryText)
                .lineLimit(1)
            Spacer(minLength: AppSpacing.small)
            if preview.canCast(role), !voices.isEmpty {
                Picker(role.name, selection: Binding(get: { self.draft?.voice(for: roleInDraft(role)) ?? selected },
                    set: { self.draft?.setVoice($0, for: role.id) })) {
                    if !voices.contains(where: { $0.id == selected }) { Text(selected.isEmpty ? "默认声音" : selected).tag(selected) }
                    ForEach(voices) { Text($0.name).tag($0.id) }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .tint(InkPaper.secondaryText)
            } else if preview.canCast(role), !preview.profile.isOfficial && voices.isEmpty {
                TextField("音色 ID", text: Binding(get: { selected }, set: { self.draft?.setVoice($0, for: role.id) }))
                    .appFont(size: 14)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
            } else {
                Text(voices.first { $0.id == selected }?.name ?? (selected.isEmpty ? "默认声音" : selected))
                    .appFont(size: 13)
                    .foregroundStyle(InkPaper.secondaryText)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, AppSpacing.compact)
        .frame(minHeight: 54)
    }

    // MARK: - 底部按钮

    @ViewBuilder private var bottomBar: some View {
        if editing != nil {
            EmptyView()
        } else if draft != nil {
            bottomBarContainer {
                primaryButton("确认并朗读", detail: profile?.name, identifier: "listening.confirm", disabled: false) { perform(.play) }
            }
        } else if analysis != nil {
            EmptyView()
        } else if mode == .multiple, showingRecognition {
            bottomBarContainer {
                primaryButton(recognition == .local ? "分析并分配音色" : "同意并分析所选章节", detail: nil,
                              identifier: "listening.analyze", disabled: indices.isEmpty || profile == nil) { perform(.analyze) }
            }
        } else {
            bottomBarContainer {
                primaryButton("开始朗读", detail: profile?.name, identifier: "listening.play",
                              disabled: profile == nil || (profile?.isOfficial == true && !catalogReady)) { perform(.play) }
            }
        }
    }

    private func roleInDraft(_ old: SpeechRole) -> SpeechRole {
        if draft?.configuration.narrator.id == old.id { return draft?.configuration.narrator ?? old }
        return draft?.configuration.roles.first { $0.id == old.id } ?? old
    }
    private var customRecipient: String { SpeechRoleAISettings.load().url?.host ?? "自定义服务" }

    @MainActor private func loadVoices() async {
        guard let profile, !isFinishing, !Task.isCancelled else { return }
        message = nil
        catalogReady = false
        voices = []
        if profile.accessTier == .customThirdParty && !allowsCustomThirdParty { return }
        let last = mode == .single && book.singleProfileID == profile.id ? book.singleVoice : nil
        voice = last ?? profile.voice
        // The single-voice system picker already owns its localized catalog.
        // Multi-role analysis still needs the full provider metadata.
        if profile.kind == .system && mode == .single { return }
        do {
            let list: [TTSVoice]
            if profile.isOfficial {
                let config = try await OfficialReaderSpeechGateway.shared.configuration(refresh: reload > 0)
                guard !isFinishing, !Task.isCancelled, self.profileID == profile.id else { return }
                guard config.catalog.officialServiceEnabled else { throw OfficialReaderSpeechError.unavailable }
                list = config.catalog.voices.map { TTSVoice(id: $0.id, name: $0.id, language: $0.language, gender: $0.gender, description: $0.castingHint) }
                try Task.checkCancellation()
                voice = (try? config.voiceID(for: voice)) ?? config.catalog.defaultVoice
            } else {
                guard CloudTTSConsentStore.shared.isGranted(for: profile) else { return }
                list = try await TTSProviderFactory.makeProvider(for: profile).voices()
                if profile.kind == .system && list.isEmpty {
                    throw TTSServiceError.synthesisFailed("暂时无法读取系统声音，请在系统设置中检查已下载的声音后重试。")
                }
            }
            try Task.checkCancellation()
            guard !isFinishing, self.profileID == profile.id else { return }
            voices = list
            catalogReady = true
        } catch { if !isFinishing, !Task.isCancelled, self.profileID == profile.id { message = error.localizedDescription } }
    }

    @MainActor private func perform(_ action: Action) {
        guard !isFinishing, var selected = profile else { return }
        if mode == .multiple, !SpeechAccessPolicy.allowsMultiRole() {
            paywallFeature = .multiRoleListening
            return
        }
        switch SpeechAccessPolicy.decision(for: selected, quota: officialQuota) {
        case .allowed:
            break
        case .requiresPremium(let feature):
            paywallFeature = feature
            return
        case .officialQuotaExhausted(let resetsAt):
            message = OfficialListeningQuotaExhaustedError(
                dailyLimitSeconds: officialQuota.dailyLimitSeconds,
                resetsAt: resetsAt
            ).localizedDescription
            return
        }
        if action != .analyze {
            guard selected.isCredentialConfigurationComplete else { message = "请先配置所选语音服务。"; return }
            guard CloudTTSConsentStore.shared.isGranted(for: selected) else {
                afterConsent = action
                consent = selected
                return
            }
        }
        message = nil
        if action == .listVoices {
            reload += 1
            return
        }
        if action == .play {
            do {
                if mode == .single {
                    selected.voice = voice
                    try SpeechRoleStore.shared.selectSingleVoice(selected, for: request.bookID)
                } else if let draft {
                    try draft.confirm(in: .shared)
                } else {
                    try SpeechRoleStore.shared.selectCastProfile(selected, for: request.bookID)
                }
                profiles.selectProfile(selected)
                if rememberForNewBooks {
                    let defaults = SpeechListeningQuickStart.Defaults(mode: mode, profileID: selected.id, voice: selected.voice)
                    if let data = try? JSONEncoder().encode(defaults) {
                        UserDefaults.standard.set(data, forKey: SpeechListeningQuickStart.defaultsKey)
                    }
                }
                finish(start: true)
            } catch { message = error.localizedDescription }
            return
        }
        var settings = SpeechRoleAISettings.load()
        settings.useOfficialGateway = recognition == .official
        guard recognition != .custom || settings.url != nil else { message = "请先配置角色分析接口。"; return }
        settings.consentFingerprint = settings.fingerprint
        let allowedRecipient = settings.fingerprint
        let targets = indices
        let method = recognition
        let base = selected
        status = "正在读取章节…"
        analysis = Task { @MainActor in
            do {
                if !catalogReady { await loadVoices() }
                try Task.checkCancellation()
                var narrator = base
                if base.isOfficial { narrator.voice = voice }
                let result = try await SpeechBookCasting.analyze(bookID: request.bookID, source: request.source, indices: targets,
                    recognition: method, profile: narrator, voices: voices, settings: settings, store: .shared, authorize: {
                        if method == .custom {
                            var current = SpeechRoleAISettings.load()
                            current.useOfficialGateway = false
                            guard current.fingerprint == allowedRecipient else { throw SpeechRoleAIError.consentRequired }
                        }
                    }, progress: { done, total, title in
                        if !Task.isCancelled { status = "\(done)/\(total) · \(title)" }
                    })
                try Task.checkCancellation()
                draft = result
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
            if !Task.isCancelled { analysis = nil }
        }
    }

    private func cancelAnalysis() { analysis?.cancel(); analysis = nil }
}
