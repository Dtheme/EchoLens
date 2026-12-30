import Foundation

// MARK: - Shared domain types (CONTRACT — do not change without coordinating)

/// Which audio stream a caption came from.
enum AudioSource: String, CaseIterable, Codable, Identifiable, Sendable {
    case microphone
    case system

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .microphone: return L10n.tr("麦克风")
        case .system: return L10n.tr("系统音频")
        }
    }

    var defaultSpeakerName: String { displayName }

    var symbolName: String {
        switch self {
        case .microphone: return "mic.fill"
        case .system: return "speaker.wave.2.fill"
        }
    }
}

/// A BCP 47 locale supplied by the system's speech or translation catalog.
struct SpeechLanguage: RawRepresentable, Hashable, Codable, Identifiable, Sendable {
    static let chinese = Self(rawValue: "zh-CN")!
    static let english = Self(rawValue: "en-US")!
    static let japanese = Self(rawValue: "ja-JP")!
    static let korean = Self(rawValue: "ko-KR")!
    static let french = Self(rawValue: "fr-FR")!
    static let german = Self(rawValue: "de-DE")!
    static let spanish = Self(rawValue: "es-ES")!
    static let automaticPair: [Self] = [.chinese, .english]
    static let tier1LiveLanguages: [Self] = [.chinese, .english, .japanese, .korean, .french, .german, .spanish]
    let rawValue: String

    init?(rawValue: String) {
        let identifier = rawValue.replacingOccurrences(of: "_", with: "-")
        let subtags = identifier.split(separator: "-", omittingEmptySubsequences: false)
        guard let first = subtags.first, (2...3).contains(first.count),
              first.allSatisfy({ $0.isASCII && $0.isLetter }), first.lowercased() != "und",
              subtags.allSatisfy({ (1...8).contains($0.count) && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }) else {
            return nil
        }
        self.rawValue = Locale(identifier: identifier).identifier(.bcp47)
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let identifier = try container.decode(String.self)
        guard let language = Self(rawValue: identifier) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid language identifier")
        }
        self = language
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var id: String { rawValue }

    /// Locale used for speech recognition.
    var locale: Locale { Locale(identifier: rawValue) }

    /// Language used for translation (Apple Translation framework).
    var translationLanguage: Locale.Language {
        if isChinese {
            return Locale.Language(identifier: locale.language.maximalIdentifier.contains("Hant") ? "zh-Hant" : "zh-Hans")
        }
        return Locale.Language(identifier: locale.language.minimalIdentifier)
    }

    var displayName: String {
        switch self {
        case .chinese: return L10n.tr("中文")
        case .english: return L10n.tr("英语")
        case .japanese: return L10n.tr("日语")
        case .korean: return L10n.tr("韩语")
        case .french: return L10n.tr("法语")
        case .german: return L10n.tr("德语")
        case .spanish: return L10n.tr("西班牙语")
        default: return Locale.current.localizedString(forIdentifier: rawValue) ?? rawValue
        }
    }

    var shortName: String {
        if self == .chinese { return L10n.tr("中") }
        if self != .english, let region = locale.region?.identifier, rawValue.hasSuffix("-\(region)") {
            return "\(languageCode.uppercased())-\(region)"
        }
        if isChinese { return translationLanguage.maximalIdentifier.contains("Hant") ? L10n.tr("繁") : L10n.tr("中") }
        return languageCode.uppercased()
    }

    var languageCode: String { locale.language.languageCode?.identifier ?? rawValue }
    var isChinese: Bool { languageCode == "zh" }
    var isEnglish: Bool { languageCode == "en" }
    var isJapanese: Bool { languageCode == "ja" }
    var isKorean: Bool { languageCode == "ko" }
    var usesUnspacedWords: Bool { ["zh", "ja", "th", "km", "lo", "my"].contains(languageCode) }

    /// Single-character / ultra-short badge symbol used in compact bilingual capsules (e.g. "中⇄日", "英⇄韩").
    var compactSymbol: String {
        if isChinese { return translationLanguage.maximalIdentifier.contains("Hant") ? L10n.tr("繁") : L10n.tr("中") }
        switch languageCode {
        case "en": return L10n.tr("英")
        case "ja": return L10n.tr("日")
        case "ko": return L10n.tr("韩")
        case "fr": return L10n.tr("法")
        case "de": return L10n.tr("德")
        case "es": return L10n.tr("西")
        default: return shortName
        }
    }

    var menuDisplayName: String {
        guard Self.tier1LiveLanguages.contains(self),
              let native = locale.localizedString(forLanguageCode: languageCode),
              native.localizedCaseInsensitiveCompare(displayName) != .orderedSame else { return displayName }
        return "\(native) (\(displayName))"
    }

    var englishName: String {
        Locale(identifier: "en-US").localizedString(forIdentifier: rawValue) ?? rawValue
    }

    func matchesTranslationLanguage(_ other: Self) -> Bool {
        guard languageCode == other.languageCode else { return false }
        return !isChinese || translationLanguage.maximalIdentifier == other.translationLanguage.maximalIdentifier
    }

    /// Automatic target remains Chinese ↔ English; other explicit sources default to English.
    var counterpart: Self { isEnglish ? .chinese : .english }
}

/// An unordered automatic recognition/translation language pair (canonicalized so `A⇄B == B⇄A`).
struct BilingualPair: Hashable, Codable, Identifiable, Sendable {
    static let chineseEnglish = Self(uncheckedPrimary: .chinese, secondary: .english)
    static let chineseJapanese = Self(uncheckedPrimary: .chinese, secondary: .japanese)
    static let englishJapanese = Self(uncheckedPrimary: .english, secondary: .japanese)
    static let chineseKorean = Self(uncheckedPrimary: .chinese, secondary: .korean)
    static let englishKorean = Self(uncheckedPrimary: .english, secondary: .korean)
    static let chineseFrench = Self(uncheckedPrimary: .chinese, secondary: .french)
    static let englishFrench = Self(uncheckedPrimary: .english, secondary: .french)
    static let chineseGerman = Self(uncheckedPrimary: .chinese, secondary: .german)
    static let englishGerman = Self(uncheckedPrimary: .english, secondary: .german)
    static let chineseSpanish = Self(uncheckedPrimary: .chinese, secondary: .spanish)
    static let englishSpanish = Self(uncheckedPrimary: .english, secondary: .spanish)

    static let commonPresets: [Self] = [
        .chineseEnglish, .chineseJapanese, .englishJapanese,
        .chineseKorean, .englishKorean, .englishFrench, .englishGerman, .englishSpanish
    ]

    let primary: SpeechLanguage
    let secondary: SpeechLanguage

    fileprivate init(uncheckedPrimary: SpeechLanguage, secondary: SpeechLanguage) {
        self.primary = uncheckedPrimary
        self.secondary = secondary
    }

    init?(primary first: SpeechLanguage, secondary second: SpeechLanguage) {
        guard !first.matchesTranslationLanguage(second) else { return nil }
        let ordered = Self.canonicalize(first, second)
        self.primary = ordered.0
        self.secondary = ordered.1
    }

    var id: String { "\(primary.rawValue)+\(secondary.rawValue)" }
    var languages: [SpeechLanguage] { [primary, secondary] }

    var isDefaultChineseEnglish: Bool {
        primary.isChinese && !primary.translationLanguage.maximalIdentifier.contains("Hant") && secondary.isEnglish
    }

    var displayName: String {
        return L10n.tr("自动 (%@⇄%@)", primary.compactSymbol, secondary.compactSymbol)
    }

    var shortName: String {
        if isDefaultChineseEnglish { return L10n.tr("自动") }
        return "\(primary.compactSymbol)⇄\(secondary.compactSymbol)"
    }

    var compactPairTitle: String {
        "\(primary.compactSymbol) ⇄ \(secondary.compactSymbol)"
    }

    func contains(_ language: SpeechLanguage) -> Bool {
        language.matchesTranslationLanguage(primary) || language.matchesTranslationLanguage(secondary)
    }

    func counterpart(of language: SpeechLanguage) -> SpeechLanguage {
        if language.matchesTranslationLanguage(primary) { return secondary }
        if language.matchesTranslationLanguage(secondary) { return primary }
        return language.counterpart
    }

    private static func canonicalize(_ a: SpeechLanguage, _ b: SpeechLanguage) -> (SpeechLanguage, SpeechLanguage) {
        let normA = normalizeEndpoint(a)
        let normB = normalizeEndpoint(b)
        let rankA = rank(normA)
        let rankB = rank(normB)
        if rankA != rankB {
            return rankA < rankB ? (normA, normB) : (normB, normA)
        }
        return normA.rawValue <= normB.rawValue ? (normA, normB) : (normB, normA)
    }

    private static func normalizeEndpoint(_ lang: SpeechLanguage) -> SpeechLanguage {
        if lang.isChinese && !lang.translationLanguage.maximalIdentifier.contains("Hant") { return .chinese }
        if lang.isEnglish { return .english }
        switch lang.languageCode {
        case "ja": return .japanese
        case "ko": return .korean
        case "fr": return .french
        case "de": return .german
        case "es": return .spanish
        default: return lang
        }
    }

    private static func rank(_ lang: SpeechLanguage) -> Int {
        if lang == .chinese { return 0 }
        if lang.isChinese { return 1 }
        if lang.isEnglish { return 2 }
        switch lang.languageCode {
        case "ja": return 3
        case "ko": return 4
        case "fr": return 5
        case "de": return 6
        case "es": return 7
        default: return 8
        }
    }
}

/// Per-source language picker choice (fixed language or automatic bilingual pair detection).
/// Raw values for `.auto` (`"auto"`), `.chinese`, and `.english` preserve full UserDefaults & JSON compatibility.
struct LanguageSelection: RawRepresentable, Hashable, Codable, Identifiable, Sendable {
    static let auto = Self.bilingual(.chineseEnglish)
    static let chinese = Self(language: .chinese)
    static let english = Self(language: .english)
    static let japanese = Self(language: .japanese)
    static let korean = Self(language: .korean)
    static let french = Self(language: .french)
    static let german = Self(language: .german)
    static let spanish = Self(language: .spanish)

    let concrete: SpeechLanguage?
    let bilingualPair: BilingualPair?

    init(language: SpeechLanguage) {
        concrete = language
        bilingualPair = nil
    }

    static func bilingual(_ pair: BilingualPair) -> Self {
        Self(bilingualPair: pair)
    }

    private init(bilingualPair: BilingualPair) {
        concrete = nil
        self.bilingualPair = bilingualPair
    }

    init?(rawValue: String) {
        if rawValue == "auto" {
            concrete = nil
            bilingualPair = .chineseEnglish
        } else if rawValue.hasPrefix("auto:") {
            let payload = rawValue.dropFirst(5)
            let parts = payload.split(separator: "+", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  let first = SpeechLanguage(rawValue: String(parts[0])),
                  let second = SpeechLanguage(rawValue: String(parts[1])),
                  let pair = BilingualPair(primary: first, secondary: second) else {
                return nil
            }
            concrete = nil
            bilingualPair = pair
        } else {
            guard let language = SpeechLanguage(rawValue: rawValue) else { return nil }
            concrete = language
            bilingualPair = nil
        }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let identifier = try container.decode(String.self)
        guard let selection = Self(rawValue: identifier) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid language selection")
        }
        self = selection
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    var id: String { rawValue }
    var isAutomatic: Bool { concrete == nil }
    var rawValue: String {
        if let concrete { return concrete.rawValue }
        if let pair = bilingualPair, !pair.isDefaultChineseEnglish {
            return "auto:\(pair.primary.rawValue)+\(pair.secondary.rawValue)"
        }
        return "auto"
    }
    var requiredAssets: [SpeechLanguage] {
        if let concrete { return [concrete] }
        return bilingualPair?.languages ?? SpeechLanguage.automaticPair
    }
    var displayName: String {
        if let concrete { return concrete.displayName }
        return bilingualPair?.displayName ?? BilingualPair.chineseEnglish.displayName
    }
    var shortName: String {
        if let concrete { return concrete.shortName }
        return bilingualPair?.shortName ?? L10n.tr("自动")
    }
    func counterpart(for recognized: SpeechLanguage) -> SpeechLanguage {
        if let pair = bilingualPair { return pair.counterpart(of: recognized) }
        return recognized.counterpart
    }
}

enum SubtitleDefaults {
    static let fontSize: Double = 24
    static let backgroundOpacity: Double = 0.5
}

/// Visual theme preset for the subtitle bar overlay.
enum SubtitleTheme: String, CaseIterable, Codable, Identifiable, Sendable {
    case darkGlass, lightGlass, highContrast, cinematic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .darkGlass: return L10n.tr("深色玻璃")
        case .lightGlass: return L10n.tr("浅色玻璃")
        case .highContrast: return L10n.tr("高对比纯黑")
        case .cinematic: return L10n.tr("电影纯字幕")
        }
    }
}

/// Font design choice for overlay subtitles.
enum SubtitleFontStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case standard, rounded, serif

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .rounded: return L10n.tr("圆体")
        case .standard: return L10n.tr("系统字体")
        case .serif: return L10n.tr("衬线")
        }
    }
}

/// Horizontal text alignment inside the subtitle bar.
enum SubtitleAlignment: String, CaseIterable, Codable, Identifiable, Sendable {
    case leading, center

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .leading: return L10n.tr("左对齐")
        case .center: return L10n.tr("居中")
        }
    }
}

/// Vertical order of original vs translated text in the subtitle bar.
enum SubtitleTextOrder: String, CaseIterable, Codable, Identifiable, Sendable {
    case originalAbove, translationAbove

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .originalAbove: return L10n.tr("原文在上")
        case .translationAbove: return L10n.tr("译文在上")
        }
    }
}

/// Accent colors for audio source labels and identified speakers.
enum SpeakerColorPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case blue, cyan, indigo, purple, amber, emerald, coral, pink

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .blue: return L10n.tr("宝石蓝")
        case .cyan: return L10n.tr("青蓝")
        case .indigo: return L10n.tr("靛蓝")
        case .purple: return L10n.tr("紫罗兰")
        case .amber: return L10n.tr("琥珀金")
        case .emerald: return L10n.tr("翡翠绿")
        case .coral: return L10n.tr("珊瑚橙")
        case .pink: return L10n.tr("绯红粉")
        }
    }
}

/// User preference for how the audio route should be treated.
enum RouteMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case auto, headphones, speakers
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .auto: return L10n.tr("自动")
        case .headphones: return L10n.tr("耳机")
        case .speakers: return L10n.tr("外放")
        }
    }
}

/// Physical output route detected from Core Audio.
enum OutputRoute: Equatable, Sendable {
    case headphones(name: String)   // wired / AirPods / Bluetooth headset
    case speakers(name: String)     // built-in speakers, external speakers, HDMI/DisplayPort
    case unknown

    var isHeadphones: Bool { if case .headphones = self { return true } else { return false } }

    var deviceName: String {
        switch self {
        case .headphones(let n), .speakers(let n): return n
        case .unknown: return L10n.tr("未知设备")
        }
    }
}

/// Route actually used for processing decisions (after applying RouteMode).
enum EffectiveRoute: String, Sendable {
    case headphones, speakers
    var displayName: String { self == .headphones ? L10n.tr("耳机") : L10n.tr("外放") }
    var symbolName: String { self == .headphones ? "headphones" : "hifispeaker.fill" }
}

/// How captions are rendered on screen.
enum DisplayMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case subtitleBar, danmaku, off
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .subtitleBar: return L10n.tr("字幕条")
        case .danmaku: return L10n.tr("弹幕")
        case .off: return L10n.tr("已关闭")
        }
    }
    var symbolName: String {
        switch self {
        case .subtitleBar: return "captions.bubble"
        case .danmaku: return "text.bubble"
        case .off: return "eye.slash"
        }
    }
}

enum TranslationEngineChoice: CaseIterable, Hashable, Identifiable, Sendable {
    case apple, customAI

    var id: Self { self }

    var displayName: String {
        switch self {
        case .apple: return L10n.tr("Apple 本地翻译")
        case .customAI: return L10n.tr("自定义AI翻译")
        }
    }
}

/// Translation engine choice. 豆包同传 accepts audio, while the other cloud options accept recognized text.
enum TranslationEngine: String, CaseIterable, Codable, Identifiable, Sendable {
    case apple, openAI, deepseek, kimi, doubao, custom
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .apple: return TranslationEngineChoice.apple.displayName
        case .openAI: return "OpenAI"
        case .deepseek: return "DeepSeek"
        case .kimi: return "Kimi"
        case .doubao: return L10n.tr("豆包同传")
        case .custom: return TranslationEngineChoice.customAI.displayName
        }
    }
    var isCloud: Bool { self != .apple }
    var usesLiveAudio: Bool { self == .doubao }
    var defaultBaseURL: String {
        switch self {
        case .apple: return ""
        case .openAI, .custom: return "https://api.openai.com/v1"
        case .deepseek: return "https://api.deepseek.com/v1"
        case .kimi: return "https://api.moonshot.cn/v1"
        case .doubao: return "wss://openspeech.bytedance.com/api/v4/ast/v2/translate"
        }
    }
    var defaultModel: String {
        switch self {
        case .apple: return ""
        case .openAI: return "gpt-6-luna"
        case .deepseek: return "deepseek-v4-pro"  // flagship DeepSeek-V4-Pro; "deepseek-flash" for V4.1-Flash fast tier
        case .kimi: return "kimi-k2.5"            // or click "获取模型列表" for kimi-k3 / latest
        case .doubao: return ""
        case .custom: return "gpt-4o-mini"
        }
    }
    /// Keychain account name for this engine's API key.
    var keychainAccount: String { "apikey.\(rawValue)" }
}

/// Cloud engine configuration (API key is NOT stored here; it lives in the Keychain).
struct CloudEngineConfig: Codable, Equatable, Sendable {
    var baseURL: String
    var model: String
}

struct CaptionSpeaker: Codable, Hashable, Sendable {
    let ordinal: Int

    private static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")

    var name: String {
        if (1...Self.letters.count).contains(ordinal) {
            return L10n.tr("发言者%@", "\(Self.letters[ordinal - 1])")
        }
        return L10n.tr("发言者%@", "\(ordinal)")
    }
}

/// A recognized utterance and its translation.
struct Caption: Identifiable, Equatable, Codable, Sendable {
    static let overlapSupplementLabel = L10n.tr("重叠补译")
    static let recognitionIncompleteLabel = L10n.tr("转写未确认")

    let id: UUID
    let source: AudioSource
    /// Label captured with this subtitle, typically the audio source name.
    var speaker: String
    var original: String
    var translation: String?
    /// Engine that produced `translation` (e.g. "apple", "deepseek").
    var translationEngine: String?
    var sourceLanguage: SpeechLanguage
    var targetLanguage: SpeechLanguage
    /// True once the recognizer has finalized the text.
    var isFinal: Bool
    let startedAt: Date
    var updatedAt: Date
    var speechUpdatedAt: Date? = nil
    var detectedSpeaker: CaptionSpeaker? = nil
    var overlapSupplement: Bool? = nil
    var recognitionIncomplete: Bool? = nil
    var isStarred: Bool? = nil
    var starNote: String? = nil
    var recordedOriginal: String? = nil
    var translationSourceBeforeEdit: String? = nil

    var displaySpeakerName: String { detectedSpeaker?.name ?? speaker }
    var isOverlapSupplement: Bool { overlapSupplement == true }
    var isRecognitionIncomplete: Bool { recognitionIncomplete == true }
    var starred: Bool { isStarred == true }
    var readableTranslation: String? {
        guard let translation = translation?.trimmingCharacters(in: .whitespacesAndNewlines),
              !translation.isEmpty else { return nil }
        return translation
    }
    var translationNeedsRefresh: Bool { translationSourceBeforeEdit != nil }

    /// Normalizes star storage so unstarred captions encode no star keys (keeps legacy JSON byte-identical).
    mutating func applyStar(_ starred: Bool, note: String?) {
        isStarred = starred ? true : nil
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        starNote = starred && trimmed?.isEmpty == false ? trimmed : nil
    }
}

/// Event emitted by a `TranscriptionPipeline`.
/// Volatile events with the same `segmentID` replace each other; a final event
/// closes that segment (subsequent events use a new segmentID).
struct TranscriptEvent: Sendable {
    let segmentID: UUID
    let text: String
    let isFinal: Bool
    let language: SpeechLanguage
    var audioRange: Range<Double>? = nil
}
