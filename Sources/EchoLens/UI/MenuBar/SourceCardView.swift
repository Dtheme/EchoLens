import AppKit
import SwiftUI

struct SourceCardView: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var resolvedAppName: String?

    let source: AudioSource

    private static let primaryBilingualPresets: [BilingualPair] = [
        .chineseEnglish, .chineseJapanese, .englishJapanese, .chineseKorean, .englishKorean
    ]

    private static let moreBilingualPresets: [BilingualPair] = [
        .englishFrench, .englishGerman, .englishSpanish, .chineseFrench, .chineseGerman, .chineseSpanish
    ]

    private var isEnabled: Bool {
        state.isEnabled(source)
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
                    .foregroundStyle(isEnabled ? EchoPanelPalette.consoleTitle : EchoPanelPalette.consoleInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: 4)

                Toggle(L10n.tr("启用%@", source.displayName), isOn: enabledBinding)
                    .toggleStyle(EchoSwitchStyle.menuBar)
                    .fixedSize()
            }

            HStack(spacing: 6) {
                directionMenu
                    .disabled(!isEnabled)
                    .layoutPriority(1)

                Spacer(minLength: 0)

                if state.isRunning && isEnabled {
                    MicroLevelMeter(source: source)
                }
            }

            sourceDetails
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .animation(reduceMotion ? nil : PanelMotion.feedback, value: isEnabled)
        .onAppear {
            if source == .system {
                resolvedAppName = Self.resolveAppName(for: state.systemAudioAppBundleID)
            }
        }
        .onChange(of: state.systemAudioAppBundleID) { _, newValue in
            if source == .system {
                resolvedAppName = Self.resolveAppName(for: newValue)
            }
        }
    }

    @ViewBuilder
    private var sourceDetails: some View {
        let app = systemAudioScope
        let speaker = speakerName
        if app != nil || speaker != nil {
            VStack(alignment: .leading, spacing: 3) {
                if let app {
                    sourceDetail(L10n.tr("仅采集 %@", app), symbol: "macwindow")
                }

                if let speaker {
                    sourceDetail(speaker, symbol: "person")
                        .accessibilityLabel(L10n.tr("发言者 %@", speaker))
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
        let tint = EchoPanelPalette.consoleInk
        return InlineValueMenu(
            L10n.tr("%@翻译方向", source.displayName),
            selection: directionTitle,
            detail: currentSourceSelection.isAutomatic ? .inline(L10n.tr("自动"), tint: tint) : nil,
            tint: EchoPanelPalette.consoleTitle,
            leadingPadding: 0
        ) {
            if requiresEngineSwitchFromDoubao {
                Button {
                    switchToOnDeviceAndTextTranslation()
                } label: {
                    Label(L10n.tr("切换兼容引擎"), systemImage: "arrow.triangle.2.circlepath")
                }
                Divider()
            }

            Section(L10n.tr("自动识别")) {
                ForEach(Self.primaryBilingualPresets) { pair in
                    menuOption(pair.displayName, isSelected: isBilingualSelected(pair)) {
                        applyDirection(source: .bilingual(pair), target: .auto)
                    }
                }

                Menu(L10n.tr("更多…")) {
                    ForEach(Self.moreBilingualPresets) { pair in
                        menuOption(pair.compactPairTitle, isSelected: isBilingualSelected(pair)) {
                            applyDirection(source: .bilingual(pair), target: .auto)
                        }
                    }
                }
            }

            ForEach([SpeechLanguage.chinese, .english]) { target in
                Section(L10n.tr("译为%@", target.displayName)) {
                    ForEach(SpeechLanguage.tier1LiveLanguages.filter { $0 != target }) { language in
                        let title = "\(language.displayName) → \(target.displayName)"
                        menuOption(title, isSelected: isDirectedSelected(from: language, to: target)) {
                            applyDirection(source: LanguageSelection(language: language), target: LanguageSelection(language: target))
                        }
                    }
                }
            }
        }
        .help(
            requiresEngineSwitchFromDoubao
                ? L10n.tr("豆包同传仅支持中英，点击切换兼容引擎")
                : (currentSourceSelection.isAutomatic ? L10n.tr("自动识别\n%@", directionTitle) : directionTitle)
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
