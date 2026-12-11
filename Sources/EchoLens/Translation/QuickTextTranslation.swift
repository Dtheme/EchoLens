import Foundation
import NaturalLanguage

enum QuickTextTranslation {
    static let maximumCharacters = 3_000
    private static let maximumBytes = 24_000
    private static let apple = AppleTranslator()
    private static let languageCatalog = Task { await LanguageCapabilities.catalog() }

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
    }

    enum ConfigurationDestination: Equatable, Sendable {
        case languagePacks, cloud
    }

    struct ProviderFailure: LocalizedError, Equatable {
        let message: String
        var destination: ConfigurationDestination? = nil

        var errorDescription: String? { message }
    }

    enum ValidationError: LocalizedError, Equatable {
        case emptyText, inputTooLong, undetectedLanguage, unsupportedLanguage, unavailableDetectedLanguage
        case sameLanguage, emptyTranslation

        var errorDescription: String? {
            switch self {
            case .emptyText: "请输入或粘贴要翻译的文字。"
            case .inputTooLong: "文本过长。每次最多翻译 \(QuickTextTranslation.maximumCharacters) 个字符，请分段提交。"
            case .undetectedLanguage: "无法判断原文语言，请手动选择。"
            case .unsupportedLanguage: "自动识别使用中英互译。其他语言可手动选择。"
            case .unavailableDetectedLanguage: "当前引擎不支持识别到的原文语言。"
            case .sameLanguage: "原文与译文语言相同，请切换翻译方向。"
            case .emptyTranslation: "翻译服务未返回译文，请重试。"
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
        guard let error = error as? TranslatorError else { return nil }
        switch error {
        case .missingAPIKey(let engine):
            return ProviderFailure(message: "\(engine) 缺少 API Key。", destination: .cloud)
        case .languageNotInstalled(let pair):
            return ProviderFailure(message: "请先下载 \(pair) 的离线语言包。", destination: .languagePacks)
        case .http(let status, _):
            switch status {
            case 401, 403:
                return ProviderFailure(message: "翻译服务拒绝访问，请检查 API Key 或模型权限。", destination: .cloud)
            case 402:
                return ProviderFailure(message: "翻译服务额度不足，请检查账户或切换引擎。", destination: .cloud)
            case 300...399, 400, 404, 405, 415, 422:
                return ProviderFailure(message: "请检查翻译接口地址和模型。", destination: .cloud)
            case 413:
                return ProviderFailure(message: "内容超过服务限制，请分段翻译。")
            case 429:
                return ProviderFailure(message: "翻译服务请求受限，请稍后重试。")
            case 500...599:
                return ProviderFailure(message: "翻译服务暂时不可用，请稍后重试。")
            default:
                return ProviderFailure(message: "翻译请求失败（HTTP \(status)）。")
            }
        case .badResponse:
            return nil
        }
    }

    static func request(_ input: String, from source: LanguageSelection, to target: LanguageSelection,
                        availableSources: [SpeechLanguage]? = nil) throws -> Request {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ValidationError.emptyText }
        guard text.utf8.count <= maximumBytes, text.count <= maximumCharacters else {
            throw ValidationError.inputTooLong
        }

        let resolvedSource: SpeechLanguage
        if let concrete = source.concrete {
            resolvedSource = concrete
        } else if let pair = source.bilingualPair, !pair.isDefaultChineseEnglish {
            resolvedSource = try detectBilingualPairLanguage(
                in: text,
                pair: pair,
                allowsOtherLanguages: target != .auto,
                availableSources: availableSources
            )
        } else {
            resolvedSource = try detectLanguage(
                in: text, allowsOtherLanguages: target != .auto, availableSources: availableSources
            )
        }
        let resolvedTarget = target.concrete ?? source.counterpart(for: resolvedSource)
        guard !resolvedSource.matchesTranslationLanguage(resolvedTarget) else { throw ValidationError.sameLanguage }
        return Request(text: text, source: resolvedSource, target: resolvedTarget)
    }

    static func resolveRequest(_ input: String, from source: LanguageSelection, to target: LanguageSelection,
                               engine: TranslationEngine) async throws -> Request {
        guard source.isAutomatic, target != .auto else { return try request(input, from: source, to: target) }
        let catalog = await languageCatalog.value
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
        useGlossary: Bool = true
    ) async throws -> Result {
        try Task.checkCancellation()
        let state = state ?? .shared
        let engine = configuredEngine.map(provider(for:)) ?? state.quickTranslationEngine
        let request = try await resolveRequest(text, from: source, to: target, engine: engine)
        let translator: any Translator
        if engine == .apple {
            translator = apple
        } else {
            let config = state.cloudConfig(for: engine)
            try validateCloudEndpoint(config.baseURL)
            guard let key = KeychainStore.apiKey(for: engine, baseURL: config.baseURL)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                throw ProviderFailure(message: "\(engine.displayName) 缺少 API Key。", destination: .cloud)
            }
            translator = CloudTranslator(engine: engine, config: config, apiKey: key)
        }

        let options = TranslationOptions(glossary: useGlossary ? state.translationGlossary : "", isWrittenText: true)
        let translation: String
        do {
            translation = try await translator.translate(
                request.text, from: request.source, to: request.target, context: [], options: options
            )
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
            throw ProviderFailure(message: "翻译接口地址无效，请检查 Base URL。", destination: .cloud)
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

    private static func detectBilingualPairLanguage(
        in text: String,
        pair: BilingualPair,
        allowsOtherLanguages: Bool,
        availableSources: [SpeechLanguage]?
    ) throws -> SpeechLanguage {
        let profile = MultilingualScriptAnalyzer.analyze(text)
        guard profile.totalLetters > 0 else { throw ValidationError.undetectedLanguage }

        // Check whether unconstrained NL strongly identifies a third language outside `pair`.
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        if let leading = recognizer.languageHypotheses(withMaximum: 1).first,
           let candidate = speechLanguage(from: leading.key),
           !pair.contains(candidate) {
            // Pure-Kanji text can look like Chinese to an unconstrained recognizer when `pair` is en ⇄ ja;
            // only treat as out-of-pair if neither endpoint uses Han ideographs!
            let sharesHanWithPair = profile.hanIdeographs > 0
                && (pair.primary.isChinese || pair.primary.isJapanese || pair.secondary.isChinese || pair.secondary.isJapanese)
            if !sharesHanWithPair && leading.value >= 0.92 && (profile.totalLetters >= 10 || profile.hangul >= 2 || profile.kanaCount >= 2) {
                if allowsOtherLanguages {
                    if let availableSources, !availableSources.isEmpty {
                        guard let match = availableSources.first(where: { $0 == candidate })
                                ?? availableSources.first(where: { $0.matchesTranslationLanguage(candidate) }) else {
                            throw ValidationError.unavailableDetectedLanguage
                        }
                        return match
                    }
                    return candidate
                }
                throw ValidationError.unsupportedLanguage
            }
        }

        let detected = LanguageArbiter.detectTextLanguage(text, in: pair)
        if let availableSources, !availableSources.isEmpty {
            if let match = availableSources.first(where: { $0 == detected })
                ?? availableSources.first(where: { $0.matchesTranslationLanguage(detected) }) {
                return match
            }
            if allowsOtherLanguages {
                throw ValidationError.unavailableDetectedLanguage
            }
        }
        return detected
    }

    private static func detectLanguage(in text: String, allowsOtherLanguages: Bool,
                                       availableSources: [SpeechLanguage]?) throws -> SpeechLanguage {
        let scripts = LanguageArbiter.scriptCounts(for: text)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let leading = recognizer.languageHypotheses(withMaximum: 1).first
        if allowsOtherLanguages, let leading, leading.value >= 0.5,
           !(1...2).contains(scripts.latin) || scripts.cjk > 0 {
            let source: SpeechLanguage?
            switch leading.key {
            case .simplifiedChinese: source = .chinese
            case .english: source = .english
            default: source = SpeechLanguage(rawValue: leading.key.rawValue)
            }
            if let source {
                guard let availableSources, !availableSources.isEmpty else { return source }
                guard let match = availableSources.first(where: { $0 == source })
                        ?? availableSources.first(where: { $0.matchesTranslationLanguage(source) }) else {
                    throw ValidationError.unavailableDetectedLanguage
                }
                return match
            }
        }
        if let leading,
           leading.value >= 0.94,
           leading.key != .english, leading.key != .simplifiedChinese, leading.key != .traditionalChinese,
           scripts.latin + scripts.cjk >= 12 || leading.key == .japanese || leading.key == .korean {
            throw ValidationError.unsupportedLanguage
        }

        guard scripts.cjk > 0 || scripts.latin > 0 else { throw ValidationError.undetectedLanguage }
        return LanguageArbiter.detectTextLanguage(text, fallback: scripts.cjk > 0 ? .chinese : .english)
    }
}
