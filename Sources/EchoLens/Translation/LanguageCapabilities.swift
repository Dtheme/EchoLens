import Foundation
import os
import Speech
import Translation

enum LanguageCapabilities {
    private struct PairKey: Hashable, Sendable {
        let from: SpeechLanguage
        let to: SpeechLanguage
    }

    private final class StatusCache: @unchecked Sendable {
        private let entries = OSAllocatedUnfairLock<[PairKey: AppleTranslator.PairStatus]>(initialState: [:])
        private let observer: NSObjectProtocol

        init() {
            observer = NotificationCenter.default.addObserver(
                forName: .echoLensTranslationStatusChanged,
                object: nil,
                queue: nil
            ) { [entries] _ in
                entries.withLock { $0.removeAll() }
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(observer)
        }

        func status(for key: PairKey) -> AppleTranslator.PairStatus? {
            entries.withLock { $0[key] }
        }

        func store(_ status: AppleTranslator.PairStatus, for key: PairKey) {
            entries.withLock { $0[key] = status }
        }

        func invalidate() {
            entries.withLock { $0.removeAll() }
        }
    }

    private static let statusCache = StatusCache()

    static func appleStatus(from source: SpeechLanguage, to target: SpeechLanguage) async -> AppleTranslator.PairStatus {
        let key = PairKey(from: source, to: target)
        if let cached = statusCache.status(for: key) {
            return cached
        }
        let status = await AppleTranslator.status(from: source, to: target)
        statusCache.store(status, for: key)
        return status
    }

    static func invalidateAppleStatusCache() {
        statusCache.invalidate()
    }

    struct Catalog: Sendable {
        var speech: [SpeechLanguage] = SpeechLanguage.tier1LiveLanguages
        var translation: [SpeechLanguage] = SpeechLanguage.tier1LiveLanguages
    }

    static func catalog() async -> Catalog {
        async let speech = speechLanguages()
        async let translation = translationLanguages()
        return await Catalog(speech: speech, translation: translation)
    }

    static func speechLanguages() async -> [SpeechLanguage] {
        let locales = await SpeechTranscriber.supportedLocales
        return prioritized(locales.compactMap { SpeechLanguage(rawValue: $0.identifier(.bcp47)) })
    }

    static func translationLanguages() async -> [SpeechLanguage] {
        let languages = await LanguageAvailability().supportedLanguages
        return prioritized(languages.compactMap { entry in
            if entry.languageCode?.identifier == "zh" {
                return entry.maximalIdentifier.contains("Hant") ? SpeechLanguage(rawValue: "zh-Hant") : .chinese
            }
            if entry.minimalIdentifier == SpeechLanguage.english.translationLanguage.minimalIdentifier { return .english }
            let code = entry.languageCode?.identifier ?? entry.minimalIdentifier
            if let tier1 = SpeechLanguage.tier1LiveLanguages.first(where: { !$0.isChinese && $0.languageCode == code }) {
                return tier1
            }
            return SpeechLanguage(rawValue: entry.minimalIdentifier)
        })
    }

    static func sorted(_ languages: [SpeechLanguage]) -> [SpeechLanguage] {
        Array(Set(languages)).sorted { lhs, rhs in
            let comparison = lhs.displayName.localizedStandardCompare(rhs.displayName)
            return comparison == .orderedSame ? lhs.rawValue < rhs.rawValue : comparison == .orderedAscending
        }
    }

    /// Orders Tier-1 live languages at the top in canonical order, followed by remaining locales sorted alphabetically.
    static func prioritized(_ languages: [SpeechLanguage]) -> [SpeechLanguage] {
        let unique = Set(languages)
        var result: [SpeechLanguage] = []
        result.reserveCapacity(unique.count)
        var included = Set<SpeechLanguage>()

        for tier1 in SpeechLanguage.tier1LiveLanguages where unique.contains(tier1) {
            result.append(tier1)
            included.insert(tier1)
        }
        let remainder = sorted(Array(unique.subtracting(included)))
        result.append(contentsOf: remainder)
        return result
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
        return prioritized(SpeechLanguage.tier1LiveLanguages + catalog.speech)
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
        if engine.usesLiveAudio { return [] }
        let sourceLanguages = source.requiredAssets
        let baseCandidates = engine == .apple
            ? prioritized(catalog.translation)
            : prioritized(catalog.translation + catalog.speech)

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
                candidates = prioritized(SpeechLanguage.automaticPair + baseCandidates)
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
                group.addTask {
                    let translatedSources = sourceLanguages.filter { !$0.matchesTranslationLanguage(target) }
                    guard !translatedSources.isEmpty else { return nil }
                    for from in translatedSources {
                        guard await supports(from, target: target, for: engine) else { return nil }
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
