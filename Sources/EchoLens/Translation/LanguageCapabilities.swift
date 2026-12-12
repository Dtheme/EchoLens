import Foundation
import os
import Speech
import Translation

enum LanguageCapabilities {
    private struct PairKey: Hashable, Sendable {
        let from: SpeechLanguage
        let to: SpeechLanguage
    }

    /// Each device probe is shared by all callers, even if one view cancels its request.
    final class ProbeCache<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
        private struct State {
            var generation = 0
            var tasks: [Key: Task<Value, Never>] = [:]
        }

        private let state = OSAllocatedUnfairLock(initialState: State())
        private var observers: [NSObjectProtocol] = []

        init(invalidateOn notifications: [Notification.Name] = []) {
            observers = notifications.map { name in
                NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                    self?.invalidate()
                }
            }
        }

        deinit {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
        }

        func invalidate() {
            state.withLock {
                $0.generation &+= 1
                $0.tasks.removeAll()
            }
        }

        func value(for key: Key, cacheIf: (Value) -> Bool = { _ in true },
                   load: @escaping @Sendable () async -> Value) async -> Value {
            while true {
                let (task, generation) = state.withLock { state in
                    if let task = state.tasks[key] { return (task, state.generation) }
                    let task = Task { await load() }
                    state.tasks[key] = task
                    return (task, state.generation)
                }
                let result = await task.value
                let keep = cacheIf(result)
                let current = state.withLock { state in
                    guard generation == state.generation else { return false }
                    if !keep, state.tasks[key] == task { state.tasks[key] = nil }
                    return true
                }
                // A language pack may have changed while this probe was suspended.
                if current || Task.isCancelled { return result }
            }
        }
    }

    private static let statusCache = ProbeCache<PairKey, AppleTranslator.PairStatus>(
        invalidateOn: [.echoLensTranslationStatusChanged]
    )
    private static let catalogCache = ProbeCache<Locale, Catalog>(
        invalidateOn: [.echoLensTranslationStatusChanged, NSLocale.currentLocaleDidChangeNotification]
    )

    static func appleStatus(from source: SpeechLanguage, to target: SpeechLanguage) async -> AppleTranslator.PairStatus {
        await statusCache.value(for: PairKey(from: source, to: target)) {
            await AppleTranslator.status(from: source, to: target)
        }
    }

    static func invalidateAppleStatusCache() {
        statusCache.invalidate()
        catalogCache.invalidate()
    }

    struct Catalog: Sendable {
        let speech: [SpeechLanguage]
        let translation: [SpeechLanguage]
        let sortedLanguages: [SpeechLanguage]
        fileprivate let liveSources: [SpeechLanguage]
        fileprivate let cloudTargets: [SpeechLanguage]

        private static let fallback = Catalog(speech: SpeechLanguage.tier1LiveLanguages,
                                              translation: SpeechLanguage.tier1LiveLanguages)
        init() { self = Self.fallback }

        var isComplete: Bool { !speech.isEmpty && !translation.isEmpty }

        init(speech: [SpeechLanguage], translation: [SpeechLanguage]) {
            // Sort the union once. Filtering it preserves the order in every picker.
            let spoken = Set(speech)
            let translated = Set(translation)
            let combined = spoken.union(translated)
            sortedLanguages = LanguageCapabilities.sorted(combined)
            let tier1 = SpeechLanguage.tier1LiveLanguages
            let remainder = sortedLanguages.filter { !tier1.contains($0) }
            let prioritized = tier1.filter(combined.contains) + remainder
            self.speech = prioritized.filter(spoken.contains)
            self.translation = prioritized.filter(translated.contains)
            liveSources = tier1 + remainder.filter(spoken.contains)
            cloudTargets = prioritized
        }
    }

    static func catalog() async -> Catalog {
        await catalogCache.value(for: .current, cacheIf: \.isComplete) {
            async let speech = speechLanguages()
            async let translation = translationLanguages()
            return await Catalog(speech: speech, translation: translation)
        }
    }

    private static func speechLanguages() async -> [SpeechLanguage] {
        let locales = await SpeechTranscriber.supportedLocales
        return locales.compactMap { SpeechLanguage(rawValue: $0.identifier(.bcp47)) }
    }

    private static func translationLanguages() async -> [SpeechLanguage] {
        let languages = await LanguageAvailability().supportedLanguages
        let english = SpeechLanguage.english.translationLanguage.minimalIdentifier
        let tier1 = SpeechLanguage.tier1LiveLanguages.filter { !$0.isChinese }
        return languages.compactMap { entry in
            let code = entry.languageCode?.identifier ?? entry.minimalIdentifier
            if code == "zh" {
                return entry.maximalIdentifier.contains("Hant") ? SpeechLanguage(rawValue: "zh-Hant") : .chinese
            }
            if entry.minimalIdentifier == english { return .english }
            return tier1.first { $0.languageCode == code } ?? SpeechLanguage(rawValue: entry.minimalIdentifier)
        }
    }

    private static func sorted(_ languages: Set<SpeechLanguage>) -> [SpeechLanguage] {
        languages.map { (language: $0, name: $0.displayName) }.sorted { lhs, rhs in
            let comparison = lhs.name.localizedStandardCompare(rhs.name)
            return comparison == .orderedSame
                ? lhs.language.rawValue < rhs.language.rawValue
                : comparison == .orderedAscending
        }.map(\.language)
    }

    /// Returns `true` strictly when `source` and `target` stay within bidirectional or directed Chinese ⇄ English (`zh ⇄ en`).
    static func doubaoSupports(source: LanguageSelection, target: LanguageSelection) -> Bool {
        let assets = source.requiredAssets
        guard !assets.isEmpty else { return false }
        return assets.allSatisfy { language in
            guard SpeechLanguage.automaticPair.contains(language) else { return false }
            let resolvedTarget = target.concrete ?? source.counterpart(for: language)
            return resolvedTarget == language.counterpart
        }
    }

    /// Picks the best configured non-Doubao cloud text engine when ready, or `.apple` otherwise.
    @MainActor
    static func preferredMultilingualEngine(
        in state: AppState,
        keyProvider: (TranslationEngine, String) -> String? = KeychainStore.apiKey(for:baseURL:)
    ) -> TranslationEngine {
        var candidates: [TranslationEngine] = []
        for engine in [state.quickTranslationEngine, state.preferredCloudTranslationEngine, .openAI, .deepseek, .kimi, .custom]
            where engine.isCloud && !engine.usesLiveAudio && !candidates.contains(engine) {
            candidates.append(engine)
        }
        for candidate in candidates {
            let config = state.cloudConfig(for: candidate)
            if config.isReady(for: candidate, apiKey: keyProvider(candidate, config.baseURL)) {
                return candidate
            }
        }
        return .apple
    }

    static func sources(for engine: TranslationEngine, catalog: Catalog) -> [SpeechLanguage] {
        if engine.usesLiveAudio {
            return SpeechLanguage.automaticPair
        }
        return catalog.liveSources
    }

    static func supports(_ source: SpeechLanguage, target: SpeechLanguage, for engine: TranslationEngine) async -> Bool {
        if source.matchesTranslationLanguage(target) { return false }
        if engine.usesLiveAudio {
            return SpeechLanguage.automaticPair.contains(source) && source.counterpart == target
        }
        guard engine == .apple else { return true }
        switch await appleStatus(from: source, to: target) {
        case .installed, .downloadable: return true
        case .unsupported: return false
        }
    }

    static func targets(
        for source: LanguageSelection,
        engine: TranslationEngine,
        catalog: Catalog,
        allowsMultilingualDetection: Bool = false
    ) async -> [SpeechLanguage] {
        if engine.usesLiveAudio || Task.isCancelled { return [] }
        let sourceLanguages = source.requiredAssets
        let baseCandidates = engine == .apple ? catalog.translation : catalog.cloudTargets

        if source == .auto, allowsMultilingualDetection {
            return baseCandidates
        }

        // In live speech mode (!allowsMultilingualDetection), non-zh/en fixed sources (ja/ko/fr/de/es)
        // and custom bilingual pairs translate to 中文 / English (plus bidirectional A ⇄ B via `.auto`).
        let candidates: [SpeechLanguage]
        if !allowsMultilingualDetection {
            let involvesForeignOnlyDirection: Bool
            if let concrete = source.concrete {
                involvesForeignOnlyDirection = !concrete.isChinese && !concrete.isEnglish
            } else if let pair = source.bilingualPair {
                involvesForeignOnlyDirection = !pair.isDefaultChineseEnglish
            } else {
                involvesForeignOnlyDirection = false
            }
            if involvesForeignOnlyDirection {
                let anchorTargets = SpeechLanguage.automaticPair.filter { anchor in
                    engine != .apple || baseCandidates.contains(where: { $0.matchesTranslationLanguage(anchor) })
                }
                candidates = anchorTargets.isEmpty ? SpeechLanguage.automaticPair : anchorTargets
            } else {
                let anchors = SpeechLanguage.automaticPair
                candidates = anchors + baseCandidates.filter { !anchors.contains($0) }
            }
        } else {
            candidates = baseCandidates
        }

        guard engine == .apple else {
            return candidates.filter { target in
                sourceLanguages.contains { !$0.matchesTranslationLanguage(target) }
            }
        }

        let supportedSet = await withTaskGroup(of: SpeechLanguage?.self) { group in
            for target in candidates {
                _ = group.addTaskUnlessCancelled {
                    let translatedSources = sourceLanguages.filter { !$0.matchesTranslationLanguage(target) }
                    guard !translatedSources.isEmpty else { return nil }
                    for from in translatedSources {
                        guard !Task.isCancelled, await supports(from, target: target, for: engine) else { return nil }
                    }
                    return target
                }
            }
            var supported = Set<SpeechLanguage>()
            for await target in group {
                if let target { supported.insert(target) }
            }
            return supported
        }
        return candidates.filter { supportedSet.contains($0) }
    }
}
