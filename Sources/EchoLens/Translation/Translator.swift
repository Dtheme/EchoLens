import Foundation

/// A previous utterance given to context-aware (LLM) translators.
struct TranslationContextLine: Sendable, Equatable {
    let speaker: String
    let original: String
    let translation: String?
}

enum TranslatorError: LocalizedError {
    case missingAPIKey(String)
    case languageNotInstalled(String)
    case unsupportedLanguagePair(String)
    case temporarilyUnavailable(String)
    case networkFailure(String, isTemporary: Bool)
    case http(Int, String)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .missingAPIKey(let engine): return L10n.tr("请在「设置 › 翻译」中填写 %@ 的 API Key。", engine)
        case .languageNotInstalled(let pair):
            return L10n.tr("请在「设置 › 语言」查看 %@ 离线语言包。\n未下载请点「下载」，下载中请等待。", pair)
        case .unsupportedLanguagePair(let pair): return L10n.tr("Apple 翻译不支持 %@，请更换翻译方向。", pair)
        case .temporarilyUnavailable(let message): return message
        case .networkFailure(let message, let isTemporary):
            return isTemporary ? message : L10n.tr("翻译服务返回异常：%@", message)
        case .http(let code, let msg): return L10n.tr("翻译服务错误 %@：%@", String(code), msg)
        case .badResponse(let msg): return L10n.tr("翻译服务返回异常：%@", msg)
        }
    }
}

/// Per-request hints passed to translators (ignored by simple offline engines like Apple Translation).
struct TranslationOptions: Sendable, Equatable {
    struct RecognitionHint: Sendable, Equatable {
        let earlier: String
        let final: String

        static func compare(earlier: String, final: String) -> Self? {
            func words(_ input: String) -> [String] {
                input.split(whereSeparator: \.isWhitespace).map {
                    $0.trimmingCharacters(in: .punctuationCharacters)
                }
            }
            let previous = words(earlier)
            let current = words(final)
            guard previous.count == current.count else { return nil }
            let differences = zip(previous, current).filter { $0.0 != $0.1 }
            guard differences.count == 1, let (earlier, final) = differences.first,
                  earlier.utf8.count >= 4, earlier.utf8.count == final.utf8.count,
                  earlier.utf8.allSatisfy({ (97...122).contains($0) }),
                  final.utf8.allSatisfy({ (97...122).contains($0) }),
                  !protectedWords.contains(earlier), !protectedWords.contains(final),
                  zip(earlier.utf8, final.utf8).filter({ $0.0 != $0.1 }).count == 1 else { return nil }
            return Self(earlier: earlier, final: final)
        }

        private static let protectedWords: Set<String> = [
            "zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten",
            "eleven", "twelve", "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen",
            "nineteen", "twenty", "thirty", "forty", "fifty", "sixty", "seventy", "eighty", "ninety",
            "hundred", "thousand", "million", "billion", "percent", "half", "quarter", "dozen",
            "first", "second", "third", "fourth", "fifth", "sixth", "seventh", "eighth", "ninth", "tenth",
            "eleventh", "twelfth", "thirteenth", "fourteenth", "fifteenth", "sixteenth", "seventeenth",
            "eighteenth", "nineteenth", "twentieth", "thirtieth", "fortieth", "fiftieth", "sixtieth",
            "seventieth", "eightieth", "ninetieth", "hundredth", "thousandth", "millionth", "billionth",
            "none", "never", "neither", "cannot", "only", "solely", "except", "must",
            "before", "after", "then", "until", "without", "unless", "once", "twice", "thrice",
        ]
    }

    /// True for mid-sentence volatile clause/tail previews (faster timeout, shorter budget, no retry).
    var isPreview: Bool = false
    /// Speaker label of the current utterance (helps LLM resolve pronouns & continue fragments).
    var speaker: String? = nil
    /// Optional user-defined domain context / terminology glossary.
    var glossary: String? = nil
    /// Optional model ID override (e.g. `deepseek-flash` for live preview while final uses `deepseek-v4-pro`).
    var modelOverride: String? = nil
    var recognitionHint: RecognitionHint? = nil
    var isWrittenText = false
    var preserveParagraphs = false
    /// The batch codec will validate IDs and recover missing segments individually.
    var isStructuredBatch = false
    /// A single missing document segment, with its neighbors supplied as context only.
    var isBatchFallback = false

    static let `default` = TranslationOptions()
}

/// CONTRACT — all translation engines implement this.
protocol Translator: AnyObject, Sendable {
    /// Short label stored with each caption, e.g. "apple", "deepseek".
    var engineID: String { get }
    /// Translate one utterance. `context` = a few preceding utterances (oldest first) that
    /// LLM engines may use for coherence; Apple's engine ignores it.
    func translate(_ text: String, from: SpeechLanguage, to: SpeechLanguage,
                   context: [TranslationContextLine]) async throws -> String

    /// Extended translation variant accepting `TranslationOptions`.
    func translate(_ text: String, from: SpeechLanguage, to: SpeechLanguage,
                   context: [TranslationContextLine],
                   options: TranslationOptions) async throws -> String

    /// Streaming translation variant. Calls `onPartial` with accumulated progress, then returns
    /// the final cleaned translation.
    func translateStream(_ text: String, from: SpeechLanguage, to: SpeechLanguage,
                         context: [TranslationContextLine],
                         onPartial: @escaping @Sendable (String) -> Void) async throws -> String

    /// Extended streaming translation variant accepting `TranslationOptions`.
    func translateStream(_ text: String, from: SpeechLanguage, to: SpeechLanguage,
                         context: [TranslationContextLine],
                         options: TranslationOptions,
                         onPartial: @escaping @Sendable (String) -> Void) async throws -> String
}

extension Translator {
    func translate(_ text: String, from: SpeechLanguage, to: SpeechLanguage,
                   context: [TranslationContextLine],
                   options: TranslationOptions) async throws -> String {
        try await translate(text, from: from, to: to, context: context)
    }

    func translateStream(_ text: String, from: SpeechLanguage, to: SpeechLanguage,
                         context: [TranslationContextLine],
                         onPartial: @escaping @Sendable (String) -> Void) async throws -> String {
        try await translateStream(text, from: from, to: to, context: context, options: .default, onPartial: onPartial)
    }

    func translateStream(_ text: String, from: SpeechLanguage, to: SpeechLanguage,
                         context: [TranslationContextLine],
                         options: TranslationOptions,
                         onPartial: @escaping @Sendable (String) -> Void) async throws -> String {
        let out = try await translate(text, from: from, to: to, context: context, options: options)
        try Task.checkCancellation()
        if !out.isEmpty { onPartial(out) }
        return out
    }
}
