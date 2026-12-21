import Foundation
import NaturalLanguage

enum QuickTextTranslation {
    static let maximumCharacters = 3_000
    private static let maximumBytes = 24_000
    private static let apple = AppleTranslator()

    struct Request: Equatable, Sendable {
        let text: String
        let source: SpeechLanguage
        let target: SpeechLanguage
    }

    struct Result: Equatable, Sendable {
        let text: String
        let source: SpeechLanguage
        let target: SpeechLanguage
        let engine: TranslationEngine
        var isSavedPhrase = false

        var providerLabel: String { isSavedPhrase ? L10n.tr("常用译法") : engine.displayName }

        func request(for original: String) -> Request {
            Request(text: original.trimmingCharacters(in: .whitespacesAndNewlines), source: source, target: target)
        }
    }

    enum ConfigurationDestination: Equatable, Sendable {
        case languagePacks, cloud
    }

    struct ProviderFailure: LocalizedError, Equatable {
        let message: String
        var destination: ConfigurationDestination? = nil
        var canRetry = false

        var errorDescription: String? { message }
    }

    enum ValidationError: LocalizedError, Equatable {
        case emptyText, inputTooLong, undetectedLanguage, unsupportedLanguage, unavailableDetectedLanguage
        case sameLanguage, emptyTranslation

        var errorDescription: String? {
            switch self {
            case .emptyText: L10n.tr("请输入或粘贴要翻译的文字。")
            case .inputTooLong: L10n.tr("文本过长。每次最多翻译 %@ 个字符，请分段提交。", String(QuickTextTranslation.maximumCharacters))
            case .undetectedLanguage: L10n.tr("无法判断原文语言，请手动选择。")
            case .unsupportedLanguage: L10n.tr("原文不在当前互译语种内，请切换语种或手动选择原文语言。")
            case .unavailableDetectedLanguage: L10n.tr("当前引擎不支持识别到的语言，请手动选择原文语言或切换引擎。")
            case .sameLanguage: L10n.tr("原文与译文语言相同，请切换翻译方向。")
            case .emptyTranslation: L10n.tr("翻译服务未返回译文，请重试。")
            }
        }
    }

    static func provider(for configured: TranslationEngine) -> TranslationEngine {
        configured.usesLiveAudio ? .apple : configured
    }

    static func configurationDestination(for error: any Error) -> ConfigurationDestination? {
        providerFailure(for: error)?.destination
    }

    static func providerFailure(for error: any Error) -> ProviderFailure? {
        if let failure = error as? ProviderFailure { return failure }
        if case ValidationError.emptyTranslation = error {
            return ProviderFailure(message: error.localizedDescription, canRetry: true)
        }
        guard let error = error as? TranslatorError else { return nil }
        switch error {
        case .missingAPIKey:
            return ProviderFailure(message: error.localizedDescription, destination: .cloud)
        case .languageNotInstalled:
            return ProviderFailure(message: error.localizedDescription, destination: .languagePacks)
        case .temporarilyUnavailable(let message), .networkFailure(let message, isTemporary: true):
            return ProviderFailure(message: message, canRetry: true)
        case .http(let status, _):
            switch status {
            case 401, 403:
                return ProviderFailure(message: L10n.tr("翻译服务拒绝访问，请检查 API Key 或模型权限。"), destination: .cloud)
            case 402:
                return ProviderFailure(message: L10n.tr("翻译服务额度不足，请检查账户或切换引擎。"), destination: .cloud)
            case 300...399, 400, 404, 405, 415, 422:
                return ProviderFailure(message: L10n.tr("请检查翻译接口地址和模型。"), destination: .cloud)
            case 413:
                return ProviderFailure(message: L10n.tr("内容超过服务限制，请分段翻译。"))
            case 408:
                return ProviderFailure(message: L10n.tr("翻译请求超时，请重试。"), canRetry: true)
            case 429:
                return ProviderFailure(message: L10n.tr("翻译请求过于频繁，请稍后重试。"), canRetry: true)
            case 500, 502, 503, 504:
                return ProviderFailure(message: L10n.tr("翻译服务暂时不可用，请稍后重试。"), canRetry: true)
            default:
                return ProviderFailure(message: L10n.tr("翻译请求失败（HTTP %@），请检查接口设置或切换翻译引擎。", String(status)))
            }
        case .badResponse, .unsupportedLanguagePair, .networkFailure:
            return nil
        }
    }

    static func exceedsLimit(_ input: String) -> Bool {
        // A character can span many UTF-8 bytes. Bound work before walking grapheme clusters.
        input.utf8.count > maximumBytes || input.count > maximumCharacters
    }

    static func request(_ input: String, from source: LanguageSelection, to target: LanguageSelection,
                        availableSources: [SpeechLanguage]? = nil) throws -> Request {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ValidationError.emptyText }
        guard !exceedsLimit(text) else {
            throw ValidationError.inputTooLong
        }

        let resolvedSource: SpeechLanguage
        if let concrete = source.concrete {
            resolvedSource = concrete
        } else {
            let detected = try detectLanguage(
                in: text, pair: source.bilingualPair ?? .chineseEnglish, allowsOtherLanguages: target != .auto
            )
            if let availableSources, !availableSources.isEmpty {
                // Short-text and script-based fallbacks must also resolve to a supported locale.
                guard let match = availableSources.first(where: { $0 == detected })
                        ?? availableSources.first(where: { $0.matchesTranslationLanguage(detected) }) else {
                    throw ValidationError.unavailableDetectedLanguage
                }
                resolvedSource = match
            } else {
                resolvedSource = detected
            }
        }
        let resolvedTarget = target.concrete ?? source.counterpart(for: resolvedSource)
        guard !resolvedSource.matchesTranslationLanguage(resolvedTarget) else { throw ValidationError.sameLanguage }
        return Request(text: text, source: resolvedSource, target: resolvedTarget)
    }

    static func resolveRequest(_ input: String, from source: LanguageSelection, to target: LanguageSelection,
                               engine: TranslationEngine) async throws -> Request {
        guard source.isAutomatic, target != .auto else { return try request(input, from: source, to: target) }
        try Task.checkCancellation()
        let catalog = await LanguageCapabilities.catalog()
        try Task.checkCancellation()
        let available = provider(for: engine) == .apple ? catalog.translation : catalog.translation + catalog.speech
        return try request(input, from: source, to: target, availableSources: available)
    }

    @MainActor
    static func translate(
        _ text: String,
        from source: LanguageSelection,
        to target: LanguageSelection,
        state: AppState? = nil,
        engine configuredEngine: TranslationEngine? = nil,
        useGlossary: Bool = true,
        useSavedPhrases: Bool = false,
        onPartial: (@Sendable (String) -> Void)? = nil
    ) async throws -> Result {
        try Task.checkCancellation()
        let state = state ?? .shared
        let engine = configuredEngine.map(provider(for:)) ?? state.quickTranslationEngine
        let request = try await resolveRequest(text, from: source, to: target, engine: engine)
        return try await translate(request, state: state, engine: engine, useGlossary: useGlossary,
                                   useSavedPhrases: useSavedPhrases, onPartial: onPartial)
    }

    @MainActor
    static func translate(
        _ request: Request, state: AppState, engine: TranslationEngine, useGlossary: Bool = true,
        useSavedPhrases: Bool, preserveParagraphs: Bool = false,
        onPartial: (@Sendable (String) -> Void)? = nil
    ) async throws -> Result {
        try Task.checkCancellation()
        // Never substitute saved phrases during a connection test or archive retranslation.
        if useSavedPhrases, let local = state.quickPhrasebook.lookup(request, engine: engine) {
            return local
        }
        let translator: any Translator
        if engine == .apple {
            translator = apple
        } else {
            let config = state.cloudConfig(for: engine)
            try validateCloudEndpoint(config.baseURL)
            guard let key = KeychainStore.apiKey(for: engine, baseURL: config.baseURL)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                throw TranslatorError.missingAPIKey(engine.displayName)
            }
            translator = CloudTranslator(engine: engine, config: config, apiKey: key)
        }

        let options = TranslationOptions(glossary: useGlossary ? state.translationGlossary : "",
                                         isWrittenText: true, preserveParagraphs: preserveParagraphs)
        let translation: String
        do {
            if engine.isCloud, let onPartial {
                translation = try await translator.translateStream(
                    request.text, from: request.source, to: request.target, context: [],
                    options: options, onPartial: onPartial
                )
            } else {
                translation = try await translator.translate(
                    request.text, from: request.source, to: request.target, context: [], options: options
                )
            }
        } catch {
            try Task.checkCancellation()
            if let failure = providerFailure(for: error) { throw failure }
            throw error
        }
        try Task.checkCancellation()
        guard !translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError.emptyTranslation
        }
        return Result(text: translation, source: request.source, target: request.target, engine: engine)
    }

    static func validateCloudEndpoint(_ baseURL: String) throws {
        guard (try? CloudTranslator.endpointURL(baseURL: baseURL, path: "chat/completions")) != nil else {
            throw ProviderFailure(message: L10n.tr("翻译接口地址无效，请检查 Base URL。"), destination: .cloud)
        }
    }

    private static func speechLanguage(from nlLanguage: NLLanguage) -> SpeechLanguage? {
        switch nlLanguage {
        case .simplifiedChinese: return .chinese
        case .traditionalChinese: return SpeechLanguage(rawValue: "zh-Hant")
        case .english: return .english
        case .japanese: return .japanese
        case .korean: return .korean
        case .french: return .french
        case .german: return .german
        case .spanish: return .spanish
        default: return SpeechLanguage(rawValue: nlLanguage.rawValue)
        }
    }

    // Use only for direction detection. URLs and code can outweigh a whole sentence
    // in a small capture, but the translator still needs the unmodified source.
    private static let nonProse = try? NSRegularExpression(
        pattern: [
            #"```[\s\S]*?```"#,
            #"`[^`\r\n]+`"#,
            #"(?:https?://|www\.)[a-z0-9._~:/?#@!$&'()*+,;=%\[\]-]+"#,
            #"(?<![a-z0-9_.+%-])[a-z0-9_.+%-]+@[a-z0-9.-]+\.[a-z]{2,}"#
        ].joined(separator: "|"),
        options: .caseInsensitive
    )
    private static let nonProseMarkers = CharacterSet(charactersIn: ":@`.")
    private static let quotationMarkers = CharacterSet(charactersIn: "「『“\"")
    private static let quotations = try? NSRegularExpression(
        pattern: #"「[^「」\r\n]+」|『[^『』\r\n]+』|“[^“”\r\n]+”|"[^"\r\n]+""#
    )

    private static func detectionSample(_ input: String) -> String {
        var sample = input.folding(options: .widthInsensitive, locale: nil)
        if sample.contains("・") {
            // The speech script analyzer counts the Japanese middle dot as a katakana scalar.
            sample = sample.replacingOccurrences(of: "・", with: " ")
        }
        if sample.rangeOfCharacter(from: nonProseMarkers) != nil, let nonProse {
            sample = nonProse.stringByReplacingMatches(
                in: sample, range: NSRange(sample.startIndex..., in: sample), withTemplate: " "
            )
        }
        if sample.rangeOfCharacter(from: quotationMarkers) != nil, let quotations {
            let frame = quotations.stringByReplacingMatches(
                in: sample, range: NSRange(sample.startIndex..., in: sample), withTemplate: " "
            )
            let profile = MultilingualScriptAnalyzer.analyze(frame)
            // A quoted Japanese example should not reverse a Chinese sentence. Keep
            // the quote when it is the only text or the surrounding Han is ambiguous.
            if profile.kanaCount == 0, profile.hangul == 0,
               profile.hanIdeographs >= 3, profile.simplifiedChineseDistinctiveHan > 0 {
                return frame
            }
        }
        return sample
    }

    private static func detectLanguage(
        in input: String, pair: BilingualPair, allowsOtherLanguages: Bool
    ) throws -> SpeechLanguage {
        let text = detectionSample(input)
        guard text.contains(where: \.isLetter) else { throw ValidationError.undetectedLanguage }
        let profile = MultilingualScriptAnalyzer.analyze(text)
        let defaultPair = pair.isDefaultChineseEnglish
        // Avoid running two recognizers on "Hi", "OK", etc. An unconstrained guess on
        // one or two letters is particularly unreliable when a fixed target is selected.
        if defaultPair, profile.latinLetters < (allowsOtherLanguages ? 3 : 12),
           text.utf8.allSatisfy({ $0 < 128 }) {
            return .english
        }
        if profile.latinLetters == 0, profile.hangul == 0, profile.kanaCount > 0 {
            guard allowsOtherLanguages || pair.contains(.japanese) else { throw ValidationError.unsupportedLanguage }
            return .japanese
        }
        if profile.hangul > 0, profile.latinLetters == 0, profile.cjkAndKanaCount == 0 {
            guard allowsOtherLanguages || pair.contains(.korean) else { throw ValidationError.unsupportedLanguage }
            return .korean
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let leading = recognizer.languageHypotheses(withMaximum: 1).first
        if !defaultPair {
            // Han-only samples can legitimately be either Chinese or Japanese.
            // One shared ideograph should not mask an otherwise Korean sentence.
            if let leading, let candidate = speechLanguage(from: leading.key), !pair.contains(candidate) {
                let sharesHanWithPair = profile.hanIdeographs > 0 && profile.kanaCount == 0 && profile.hangul == 0
                    && (candidate.isChinese || candidate.isJapanese)
                    && pair.languages.contains { $0.isChinese || $0.isJapanese }
                if !sharesHanWithPair, leading.value >= 0.92,
                   profile.totalLetters >= 10 || profile.hangul >= 2 || profile.kanaCount >= 2 || profile.totalLetters == 0 {
                    guard allowsOtherLanguages else { throw ValidationError.unsupportedLanguage }
                    return candidate
                }
            }
            guard profile.totalLetters > 0 else { throw ValidationError.undetectedLanguage }
            return LanguageArbiter.detectTextLanguage(text, in: pair)
        }
        if allowsOtherLanguages, let leading, leading.value >= 0.5,
           !(1...2).contains(profile.latinLetters) || profile.hanIdeographs > 0 {
            switch leading.key {
            case .simplifiedChinese: return .chinese
            case .english: return .english
            default:
                if let source = SpeechLanguage(rawValue: leading.key.rawValue) { return source }
            }
        }
        if let leading,
           leading.value >= 0.94,
           leading.key != .english, leading.key != .simplifiedChinese, leading.key != .traditionalChinese,
           profile.totalLetters >= 12 || leading.key == .japanese || leading.key == .korean {
            throw ValidationError.unsupportedLanguage
        }

        guard profile.hanIdeographs > 0 || profile.latinLetters > 0 else { throw ValidationError.undetectedLanguage }
        return LanguageArbiter.detectTextLanguage(text, fallback: profile.hanIdeographs > 0 ? .chinese : .english)
    }
}
