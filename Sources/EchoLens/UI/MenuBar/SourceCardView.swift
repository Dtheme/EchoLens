import AppKit
import SwiftUI

struct SourceCardView: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var resolvedAppName: String?

    let source: AudioSource

    private static let primaryBilingualPresets: [(pair: BilingualPair, title: String)] = [
        (.chineseEnglish, "自动 (中 ⇄ 英)"),
        (.chineseJapanese, "自动 (中 ⇄ 日)"),
        (.englishJapanese, "自动 (英 ⇄ 日)"),
        (.chineseKorean, "自动 (中 ⇄ 韩)"),
        (.englishKorean, "自动 (英 ⇄ 韩)"),
    ]

    private static let moreBilingualPresets: [(pair: BilingualPair, title: String)] = [
        (.englishFrench, "英 ⇄ 法"),
        (.englishGerman, "英 ⇄ 德"),
        (.englishSpanish, "英 ⇄ 西"),
        (.chineseFrench, "中 ⇄ 法"),
        (.chineseGerman, "中 ⇄ 德"),
        (.chineseSpanish, "中 ⇄ 西"),
    ]

    private static let directedToChinese: [(language: SpeechLanguage, title: String)] = [
        (.english, "English → 中文"),
        (.japanese, "日本語 → 中文"),
        (.korean, "한국어 → 中文"),
        (.french, "Français → 中文"),
        (.german, "Deutsch → 中文"),
        (.spanish, "Español → 中文"),
    ]

    private static let directedToEnglish: [(language: SpeechLanguage, title: String)] = [
        (.chinese, "中文 → English"),
        (.japanese, "日本語 → English"),
        (.korean, "한국어 → English"),
        (.french, "Français → English"),
        (.german, "Deutsch → English"),
        (.spanish, "Español → English"),
    ]

    private var isEnabled: Bool {
        state.isEnabled(source)
    }

    private var isMeterLive: Bool {
        !state.isCapturePaused && !state.isStopping
            && state.audioSourceIssues[source] == nil
            && !state.audioSourcesRecovering.contains(source)
    }

    private var speakerName: String? {
        let name = state.speakerName(for: source)
        return name == source.defaultSpeakerName ? nil : name
    }

    private var systemAudioScope: String? {
        guard source == .system, let bundleID = state.systemAudioAppBundleID else { return nil }
        return resolvedAppName ?? bundleID
    }

    private var currentSourceSelection: LanguageSelection {
        state.languageSelection(for: source)
    }

    private var currentTargetSelection: LanguageSelection {
        state.targetLanguageSelection(for: source)
    }

    private var requiresEngineSwitchFromDoubao: Bool {
        state.translationEngine.usesLiveAudio
            && !LanguageCapabilities.doubaoSupports(source: currentSourceSelection, target: currentTargetSelection)
    }

    private var directionTitle: String {
        if let pair = currentSourceSelection.bilingualPair {
            if currentTargetSelection == .auto {
                return pair.compactPairTitle
            }
            if let explicitTarget = currentTargetSelection.concrete {
                return "\(pair.primary.compactSymbol)/\(pair.secondary.compactSymbol) → \(explicitTarget.compactSymbol)"
            }
        }
        if let concreteSource = currentSourceSelection.concrete {
            let resolvedTarget = currentTargetSelection.concrete ?? concreteSource.counterpart
            return "\(concreteSource.compactSymbol) → \(resolvedTarget.compactSymbol)"
        }
        return BilingualPair.chineseEnglish.compactPairTitle
    }

    private static func resolveAppName(for bundleID: String?) -> String? {
        guard let bundleID else { return nil }
        if let name = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName {
            return name
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return bundleID
        }
        return FileManager.default.displayName(atPath: url.path)
    }

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { state.isEnabled(source) },
            set: { newValue in
                if source == .microphone {
                    state.micEnabled = newValue
                } else {
                    state.systemEnabled = newValue
                }
                SessionController.shared.applySettingsChange()
            }
        )
    }

    private func applyDirection(source newSource: LanguageSelection, target newTarget: LanguageSelection) {
        let changed: Bool
        if state.liveLanguageScope == .shared {
            changed = state.sharedSourceLanguage != newSource || state.sharedTargetLanguage != newTarget
            if changed {
                state.sharedSourceLanguage = newSource
                state.sharedTargetLanguage = newTarget
            }
        } else if source == .microphone {
            changed = state.micLanguage != newSource || state.micTargetLanguage != newTarget
            if changed {
                state.micLanguage = newSource
                state.micTargetLanguage = newTarget
            }
        } else {
            changed = state.systemLanguage != newSource || state.systemTargetLanguage != newTarget
            if changed {
                state.systemLanguage = newSource
                state.systemTargetLanguage = newTarget
            }
        }
        if changed {
            SessionController.shared.applySettingsChange()
        }
    }

    private func switchToOnDeviceAndTextTranslation() {
        let fallback = LanguageCapabilities.preferredMultilingualEngine(in: state)
        state.cancelCloudSetup()
        state.translationEngine = fallback
        SessionController.shared.applyTranslationSettingsChange()
    }

    private func isBilingualSelected(_ pair: BilingualPair) -> Bool {
        currentSourceSelection == .bilingual(pair) && currentTargetSelection == .auto
    }

    private func isDirectedSelected(from sourceLang: SpeechLanguage, to targetLang: SpeechLanguage) -> Bool {
        guard currentSourceSelection.concrete == sourceLang else { return false }
        let resolvedTarget = state.targetLanguage(for: source, recognizedAs: sourceLang)
        return resolvedTarget.matchesTranslationLanguage(targetLang)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                Image(systemName: source.symbolName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(EchoPanelPalette.iconInk.opacity(isEnabled ? 1 : 0.68))
                    .frame(width: 14)
                    .accessibilityHidden(true)

                Text(source.displayName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isEnabled ? EchoPanelPalette.consoleTitle : EchoPanelPalette.consoleInk.opacity(0.68))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 4)

                Toggle("启用\(source.displayName)", isOn: enabledBinding)
                    .toggleStyle(EchoSwitchStyle.menuBar)
                    .fixedSize()
            }

            HStack(spacing: 6) {
                directionMenu
                    .disabled(!isEnabled)
                    .layoutPriority(1)

                Spacer(minLength: 0)

                if state.isRunning && isEnabled {
                    MicroLevelMeter(
                        level: source == .microphone ? state.micLevel : state.systemLevel,
                        isLive: isMeterLive,
                        tint: EchoPanelPalette.meterInk
                    )
                }
            }

            sourceDetails
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .animation(reduceMotion ? nil : PanelMotion.change, value: state.micGated)
        .animation(reduceMotion ? nil : PanelMotion.feedback, value: isEnabled)
        .onAppear {
            if source == .system {
                resolvedAppName = Self.resolveAppName(for: state.systemAudioAppBundleID)
            }
        }
        .onChange(of: state.systemAudioAppBundleID) { _, newValue in
            if source == .system {
                resolvedAppName = Self.resolveAppName(newValue)
            }
        }
    }

    private static func resolveAppName(_ bundleID: String?) -> String? {
        resolveAppName(for: bundleID)
    }

    @ViewBuilder
    private var sourceDetails: some View {
        let app = systemAudioScope
        let speaker = speakerName
        let isSuppressingEcho = source == .microphone && state.micGated
        if app != nil || speaker != nil || isSuppressingEcho {
            VStack(alignment: .leading, spacing: 3) {
                if let app {
                    sourceDetail("仅采集 \(app)", symbol: "macwindow")
                }

                if let speaker {
                    sourceDetail(speaker, symbol: "person")
                        .accessibilityLabel("发言者 \(speaker)")
                }

                if isSuppressingEcho {
                    sourceDetail("回声抑制中", symbol: "waveform")
                }
            }
        }
    }

    private func sourceDetail(_ text: String, symbol: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 10))
                .frame(width: 14)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 11))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(EchoPanelPalette.consoleInk)
        .help(text)
    }

    private var directionMenu: some View {
        let tint = EchoPanelPalette.consoleInk.opacity(isEnabled ? 1 : 0.68)
        return InlineValueMenu(
            "\(source.displayName)翻译方向",
            selection: directionTitle,
            detail: currentSourceSelection.isAutomatic ? .inline("自动", tint: tint) : nil,
            tint: EchoPanelPalette.consoleTitle.opacity(isEnabled ? 1 : 0.6),
            leadingPadding: 0
        ) {
        if requiresEngineSwitchFromDoubao {
            Button {
                switchToOnDeviceAndTextTranslation()
            } label: {
                Label("切换兼容引擎", systemImage: "arrow.triangle.2.circlepath")
            }
            Divider()
        }

        Section("自动识别") {
            ForEach(Self.primaryBilingualPresets, id: \.pair) { item in
                menuOption(item.title, isSelected: isBilingualSelected(item.pair)) {
                    applyDirection(source: .bilingual(item.pair), target: .auto)
                }
            }

            Menu("更多…") {
                ForEach(Self.moreBilingualPresets, id: \.pair) { item in
                    menuOption(item.title, isSelected: isBilingualSelected(item.pair)) {
                        applyDirection(source: .bilingual(item.pair), target: .auto)
                    }
                }
            }
        }

        Section("译为中文") {
            ForEach(Self.directedToChinese, id: \.language) { item in
                menuOption(item.title, isSelected: isDirectedSelected(from: item.language, to: .chinese)) {
                    applyDirection(source: LanguageSelection(language: item.language), target: .chinese)
                }
            }
        }

        Section("译为 English") {
            ForEach(Self.directedToEnglish, id: \.language) { item in
                menuOption(item.title, isSelected: isDirectedSelected(from: item.language, to: .english)) {
                    applyDirection(source: LanguageSelection(language: item.language), target: .english)
                }
            }
        }
        }
        .help(
            requiresEngineSwitchFromDoubao
                ? "豆包同传仅支持中英，点击切换兼容引擎"
                : (currentSourceSelection.isAutomatic ? "自动识别\n\(directionTitle)" : directionTitle)
        )
    }

    @ViewBuilder
    private func menuOption(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if isSelected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
