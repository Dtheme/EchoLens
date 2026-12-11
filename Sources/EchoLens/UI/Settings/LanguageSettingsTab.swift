import SwiftUI

struct LanguageSettingsTab: View {
    @Environment(AppState.self) private var state
    @State private var catalog = LanguageCapabilities.Catalog()
    @State private var targets: [LanguageSelection: [SpeechLanguage]] = [:]
    @State private var loadedDirectionKey: [String]?
    @State private var packSource = SpeechLanguage.chinese
    @State private var packTarget = SpeechLanguage.english

    private struct Direction: Hashable {
        let source: SpeechLanguage
        let target: SpeechLanguage
    }

    private static let extraChineseEuropeanPresets: [BilingualPair] = [
        .chineseFrench, .chineseGerman, .chineseSpanish
    ]

    private var directionKey: [String] {
        [state.translationEngine.rawValue, state.liveLanguageScope.rawValue]
            + AudioSource.allCases.map { state.languageSelection(for: $0).rawValue }
            + AudioSource.allCases.map { state.targetLanguageSelection(for: $0).rawValue }
    }

    private var packDirections: [Direction] {
        let liveSelections: [(LanguageSelection, LanguageSelection)] = state.liveLanguageScope == .shared
            ? [(state.sharedSourceLanguage, state.sharedTargetLanguage)]
            : AudioSource.allCases.map { (state.languageSelection(for: $0), state.targetLanguageSelection(for: $0)) }
        let selections = liveSelections + [(state.quickSourceLanguage, state.quickTargetLanguage)]
        var seen = Set<Direction>()
        return selections.flatMap { sourceSelection, targetSelection in
            sourceSelection.requiredAssets.compactMap { language in
                let target = targetSelection.concrete ?? sourceSelection.counterpart(for: language)
                guard !language.matchesTranslationLanguage(target) else { return nil }
                let direction = Direction(source: language, target: target)
                return seen.insert(direction).inserted ? direction : nil
            }
        }
    }

    private var hasDoubaoIncompatibleActiveDirection: Bool {
        guard state.translationEngine.usesLiveAudio else { return false }
        if state.liveLanguageScope == .shared {
            return !LanguageCapabilities.doubaoSupports(
                source: state.sharedSourceLanguage,
                target: state.sharedTargetLanguage
            )
        }
        let enabled = AudioSource.allCases.filter(state.isEnabled)
        let checked = enabled.isEmpty ? AudioSource.allCases : enabled
        return checked.contains { source in
            !LanguageCapabilities.doubaoSupports(
                source: state.languageSelection(for: source),
                target: state.targetLanguageSelection(for: source)
            )
        }
    }

    var body: some View {
        @Bindable var bindableState = state
        SettingsPane {
            SettingsGroup("实时翻译方向") {
                VStack(alignment: .leading, spacing: 12) {
                    LabeledContent("适用范围") {
                        EchoSegmentedPicker(
                            "语言适用范围", selection: applyingLanguageChanges($bindableState.liveLanguageScope),
                            options: LiveLanguageScope.allCases
                        ) { $0 == .shared ? "所有音源" : "按音源" }
                        .controlSize(.small)
                    }

                    if state.liveLanguageScope == .shared {
                        directionEditor(
                            reading: $bindableState.sharedSourceLanguage,
                            writing: $bindableState.sharedTargetLanguage
                        )
                    } else {
                        directionEditor(
                            title: AudioSource.microphone.displayName,
                            reading: $bindableState.micLanguage,
                            writing: $bindableState.micTargetLanguage
                        )

                        directionEditor(
                            title: AudioSource.system.displayName,
                            reading: $bindableState.systemLanguage,
                            writing: $bindableState.systemTargetLanguage
                        )

                        if canSwapDirections {
                            Button("互换两路翻译方向") {
                                applyLanguageChange { state.swapLanguages() }
                            }
                            .controlSize(.small)
                        }
                    }

                    if hasDoubaoIncompatibleActiveDirection {
                        doubaoEngineSwitchCallout
                    }
                }
            }

            SettingsGroup("Apple 离线语言包") {
                ForEach(packDirections, id: \.self) { direction in
                    TranslationDownloadButton(from: direction.source, to: direction.target)
                }
                DisclosureGroup("下载其他语言包") {
                    LabeledContent("原语言") {
                        EchoMenuPicker(
                            "离线包原语言",
                            selection: $packSource,
                            options: LanguageCapabilities.prioritized(catalog.translation),
                            optionTitle: \.menuDisplayName
                        )
                        .help(packSource.menuDisplayName)
                    }
                    LabeledContent("译文语言") {
                        EchoMenuPicker(
                            "离线包译文语言",
                            selection: $packTarget,
                            options: LanguageCapabilities.prioritized(catalog.translation),
                            optionTitle: \.menuDisplayName
                        )
                        .help(packTarget.menuDisplayName)
                    }
                    if !packSource.matchesTranslationLanguage(packTarget) {
                        TranslationDownloadButton(from: packSource, to: packTarget)
                    }
                }
            }
        }
        .task(id: directionKey) { await loadLanguageOptions() }
    }

    private var doubaoEngineSwitchCallout: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "info.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(EchoPanelPalette.liveDot)
                .accessibilityHidden(true)

            Text("豆包同传仅支持中英互译")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 8)

            Button("切换引擎") {
                switchToMultilingualEngine()
            }
            .buttonStyle(EchoButtonStyle())
            .controlSize(.small)
            .fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8))
    }

    private func switchToMultilingualEngine() {
        let fallback = LanguageCapabilities.preferredMultilingualEngine(in: state)
        state.cancelCloudSetup()
        state.translationEngine = fallback
        SessionController.shared.applyTranslationSettingsChange()
    }

    private var canSwapDirections: Bool {
        state.micLanguage != state.systemLanguage || state.micTargetLanguage != state.systemTargetLanguage
    }

    private var additionalSpeechLanguages: [SpeechLanguage] {
        let tier1Codes = Set(SpeechLanguage.tier1LiveLanguages.map(\.rawValue))
        return catalog.speech.filter { !tier1Codes.contains($0.rawValue) }
    }

    private func sourceSelectionTitle(_ selection: LanguageSelection) -> String {
        if let pair = selection.bilingualPair {
            return pair.displayName
        }
        if let concrete = selection.concrete {
            return concrete.menuDisplayName
        }
        return selection.displayName
    }

    private func targetSelectionTitle(_ option: LanguageSelection, for source: LanguageSelection) -> String {
        guard option == .auto else {
            return option.concrete?.menuDisplayName ?? option.displayName
        }
        if let pair = source.bilingualPair {
            return "自动互译（\(pair.compactPairTitle)）"
        }
        if let concrete = source.concrete {
            return "自动（\(concrete.counterpart.displayName)）"
        }
        return "自动互译"
    }

    private func permittedTargetLanguages(for source: LanguageSelection, engine: TranslationEngine) -> [SpeechLanguage] {
        if engine.usesLiveAudio {
            if let concrete = source.concrete, SpeechLanguage.automaticPair.contains(concrete) {
                return [concrete.counterpart]
            }
            return SpeechLanguage.automaticPair.filter { anchor in
                source.concrete?.matchesTranslationLanguage(anchor) != true
            }
        }
        if loadedDirectionKey == directionKey, let loaded = targets[source] {
            return loaded
        }
        return SpeechLanguage.automaticPair.filter { anchor in
            source.requiredAssets.contains { !$0.matchesTranslationLanguage(anchor) }
        }
    }

    private func directionEditor(
        title: String? = nil,
        reading: Binding<LanguageSelection>,
        writing: Binding<LanguageSelection>
    ) -> some View {
        let engine = state.translationEngine
        let source = reading.wrappedValue
        let target = writing.wrappedValue
        let permittedTargets = permittedTargetLanguages(for: source, engine: engine)
        let supportedSources = LanguageCapabilities.sources(for: engine, catalog: catalog)

        let sourceField = VStack(alignment: .leading, spacing: 5) {
            Text("原语言").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            sourcePickerMenu(
                label: title.map { "\($0)原语言" } ?? "实时原语言",
                reading: reading,
                writing: writing
            )
            .help(sourceSelectionTitle(source))
        }

        let targetField = VStack(alignment: .leading, spacing: 5) {
            Text("译文语言").font(.caption.weight(.medium)).foregroundStyle(.secondary)
            EchoMenuPicker(
                title.map { "\($0)译文语言" } ?? "实时译文语言",
                selection: applyingLanguageChanges(writing),
                options: [.auto] + permittedTargets.map(LanguageSelection.init(language:))
            ) { option in
                targetSelectionTitle(option, for: source)
            }
            .help(targetSelectionTitle(target, for: source))
        }

        return VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
            }
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom, spacing: 12) {
                    sourceField
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Image(systemName: "arrow.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(height: 27)
                        .accessibilityHidden(true)

                    targetField
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: 10) {
                    sourceField
                    targetField
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if !engine.usesLiveAudio,
               loadedDirectionKey == directionKey,
               let issue = directionIssue(
                   source: source,
                   target: target,
                   supportedSources: supportedSources,
                   supportedTargets: permittedTargets
               ) {
                Text(issue)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(EchoPanelPalette.channel, in: .rect(cornerRadius: PanelMetrics.tileRadius))
    }

    private func sourcePickerMenu(
        label: String,
        reading: Binding<LanguageSelection>,
        writing: Binding<LanguageSelection>
    ) -> some View {
        let current = reading.wrappedValue
        return EchoMenu(label, selection: sourceSelectionTitle(current)) {
            Section("自动识别") {
                ForEach(BilingualPair.commonPresets) { pair in
                    let option = LanguageSelection.bilingual(pair)
                    menuButton(pair.displayName, isSelected: current == option) {
                        selectBilingualPair(pair, reading: reading, writing: writing)
                    }
                }

                Menu("更多组合…") {
                    ForEach(Self.extraChineseEuropeanPresets) { pair in
                        let option = LanguageSelection.bilingual(pair)
                        menuButton(pair.displayName, isSelected: current == option) {
                            selectBilingualPair(pair, reading: reading, writing: writing)
                        }
                    }

                    Divider()

                    ForEach(SpeechLanguage.tier1LiveLanguages) { first in
                        Menu("\(first.menuDisplayName) ⇄ …") {
                            ForEach(SpeechLanguage.tier1LiveLanguages.filter { !$0.matchesTranslationLanguage(first) }) { second in
                                if let customPair = BilingualPair(primary: first, secondary: second) {
                                    let option = LanguageSelection.bilingual(customPair)
                                    menuButton(customPair.displayName, isSelected: current == option) {
                                        selectBilingualPair(customPair, reading: reading, writing: writing)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Section("单一指定语言") {
                ForEach(SpeechLanguage.tier1LiveLanguages) { lang in
                    let option = LanguageSelection(language: lang)
                    menuButton(lang.menuDisplayName, isSelected: current == option) {
                        selectConcreteLanguage(lang, reading: reading, writing: writing)
                    }
                }
            }

            if !additionalSpeechLanguages.isEmpty {
                Section("其他系统语音语言") {
                    ForEach(additionalSpeechLanguages) { lang in
                        let option = LanguageSelection(language: lang)
                        menuButton(lang.displayName, isSelected: current == option) {
                            selectConcreteLanguage(lang, reading: reading, writing: writing)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func menuButton(_ title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if isSelected {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func selectBilingualPair(
        _ pair: BilingualPair,
        reading: Binding<LanguageSelection>,
        writing: Binding<LanguageSelection>
    ) {
        let next = LanguageSelection.bilingual(pair)
        applyLanguageChange {
            reading.wrappedValue = next
            if let explicitTarget = writing.wrappedValue.concrete, pair.contains(explicitTarget) {
                writing.wrappedValue = .auto
            }
        }
    }

    private func selectConcreteLanguage(
        _ language: SpeechLanguage,
        reading: Binding<LanguageSelection>,
        writing: Binding<LanguageSelection>
    ) {
        let next = LanguageSelection(language: language)
        applyLanguageChange {
            reading.wrappedValue = next
            if let explicitTarget = writing.wrappedValue.concrete,
               explicitTarget.matchesTranslationLanguage(language) {
                writing.wrappedValue = .auto
            }
        }
    }

    private func directionIssue(
        source: LanguageSelection,
        target: LanguageSelection,
        supportedSources: [SpeechLanguage],
        supportedTargets: [SpeechLanguage]
    ) -> String? {
        let missingSpeechAssets = source.requiredAssets.filter { asset in
            !supportedSources.contains(where: { $0.matchesTranslationLanguage(asset) || $0 == asset })
        }
        if !missingSpeechAssets.isEmpty, source.concrete != nil {
            return "当前设备暂不支持此原语言的端侧识别，请重新选择。"
        }
        if let translation = target.concrete,
           !supportedTargets.contains(where: { $0.matchesTranslationLanguage(translation) }) {
            return "当前引擎不支持此翻译方向，请重新选择译文语言。"
        }
        if let original = source.concrete {
            if supportedTargets.isEmpty {
                return "当前引擎没有此原语言的翻译方向。请更换原语言或切换至 AI 翻译引擎。"
            }
            if target == .auto,
               !supportedTargets.contains(where: { $0.matchesTranslationLanguage(original.counterpart) }) {
                return "此原语言没有可用的自动目标，请手动选择译文语言。"
            }
        }
        return nil
    }

    private func loadLanguageOptions() async {
        let key = directionKey
        let engine = state.translationEngine
        let sources = Set(AudioSource.allCases.map(state.languageSelection(for:)))
        let available = await LanguageCapabilities.catalog()
        var current: [LanguageSelection: [SpeechLanguage]] = [:]
        for source in sources {
            guard !Task.isCancelled else { return }
            current[source] = await LanguageCapabilities.targets(for: source, engine: engine, catalog: available)
        }
        guard !Task.isCancelled, directionKey == key else { return }
        catalog = available
        targets = current
        loadedDirectionKey = key
    }

    private func applyingLanguageChanges<Value: Equatable>(_ binding: Binding<Value>) -> Binding<Value> {
        Binding(get: { binding.wrappedValue }, set: { value in
            guard binding.wrappedValue != value else { return }
            applyLanguageChange { binding.wrappedValue = value }
        })
    }

    private func applyLanguageChange(_ change: () -> Void) {
        let origins = AudioSource.allCases.map(state.languageSelection(for:))
        let destinations = AudioSource.allCases.map(state.targetLanguageSelection(for:))
        change()
        if origins != AudioSource.allCases.map(state.languageSelection(for:))
            || destinations != AudioSource.allCases.map(state.targetLanguageSelection(for:)) {
            SessionController.shared.applySettingsChange()
        }
    }
}
