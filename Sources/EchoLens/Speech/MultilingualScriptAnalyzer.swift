import Foundation
import NaturalLanguage

/// Zero-allocation single-pass Unicode script classifier, orthographic micro-signal extractor,
/// and 2-class constrained `NLLanguageRecognizer` scorer for multilingual dual-track ASR arbitration.
enum MultilingualScriptAnalyzer {
    /// Complete script and lexical micro-signal profile produced in one $O(N)$ scalar scan.
    struct Profile: Equatable, Sendable {
        var hanIdeographs: Int = 0
        var hiragana: Int = 0
        var katakana: Int = 0
        var hangul: Int = 0
        var latinLetters: Int = 0
        var asciiLatinLetters: Int = 0
        var digits: Int = 0
        var europeanDiacritics: Int = 0

        // Orthographic & language-specific micro-signals
        var frenchDiacritics: Int = 0
        var germanDiacritics: Int = 0
        var spanishDiacritics: Int = 0
        var frenchElisions: Int = 0
        var germanSharpS: Int = 0
        var spanishInvertedPunctuation: Int = 0

        var englishFunctionWords: Int = 0
        var frenchFunctionWords: Int = 0
        var germanFunctionWords: Int = 0
        var spanishFunctionWords: Int = 0

        var simplifiedChineseDistinctiveHan: Int = 0
        var japaneseDistinctiveKanji: Int = 0

        var wordCount: Int = 0
        var multiLetterWordCount: Int = 0

        var kanaCount: Int { hiragana + katakana }
        var cjkAndKanaCount: Int { hanIdeographs + hiragana + katakana }
        var totalLetters: Int { hanIdeographs + hiragana + katakana + hangul + latinLetters }

        /// Information-density normalized character units (1 CJK/Kana/Hangul unit ≈ 2.5 Latin letters).
        var effectiveUnits: Double {
            Double(hanIdeographs + hiragana + katakana + hangul) * 2.5 + Double(latinLetters)
        }

        /// Whether the utterance contains enough content to lock an active track.
        var hasMeaningfulContent: Bool {
            (hanIdeographs + hiragana + katakana + hangul) >= 2 || latinLetters >= 3
        }

        func functionWordHits(for language: SpeechLanguage) -> Int {
            switch language.languageCode {
            case "en": return englishFunctionWords
            case "fr": return frenchFunctionWords + frenchElisions
            case "de": return germanFunctionWords
            case "es": return spanishFunctionWords
            default: return 0
            }
        }

        func diacriticHits(for language: SpeechLanguage) -> Int {
            switch language.languageCode {
            case "fr": return frenchDiacritics
            case "de": return germanDiacritics + germanSharpS
            case "es": return spanishDiacritics + spanishInvertedPunctuation
            default: return 0
            }
        }
    }

    /// Two-class `NLLanguageRecognizer` result strictly constrained to the active `BilingualPair`.
    struct ConstrainedNLResult: Equatable, Sendable {
        let primaryScore: Double
        let secondaryScore: Double
        let dominant: SpeechLanguage?

        func score(for language: SpeechLanguage, in pair: BilingualPair) -> Double {
            if language.matchesTranslationLanguage(pair.primary) { return primaryScore }
            if language.matchesTranslationLanguage(pair.secondary) { return secondaryScore }
            return 0.0
        }
    }

    /// Classifies `text` in a single $O(N)$ pass over `unicodeScalars` with zero heap allocations.
    static func analyze(_ text: String) -> Profile {
        var profile = Profile()
        var currentPacked: UInt64 = 0
        var currentWordLen = 0
        var currentWordOverflow = false
        var lastWordByte: UInt8 = 0

        @inline(__always)
        func flushWord() {
            guard currentWordLen > 0 else { return }
            profile.wordCount += 1
            if currentWordLen >= 2 {
                profile.multiLetterWordCount += 1
            }
            if !currentWordOverflow && currentPacked != 0 {
                if englishWords.contains(currentPacked) {
                    profile.englishFunctionWords += 1
                }
                if frenchWords.contains(currentPacked) {
                    profile.frenchFunctionWords += 1
                }
                if germanWords.contains(currentPacked) {
                    profile.germanFunctionWords += 1
                }
                if spanishWords.contains(currentPacked) {
                    profile.spanishFunctionWords += 1
                }
            }
            currentPacked = 0
            currentWordLen = 0
            currentWordOverflow = false
            lastWordByte = 0
        }

        let scalars = text.unicodeScalars
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let v = scalar.value
            let nextIndex = scalars.index(after: index)

            if isHanIdeograph(v) {
                flushWord()
                profile.hanIdeographs += 1
                if isSimplifiedChineseDistinctiveHan(v) {
                    profile.simplifiedChineseDistinctiveHan += 1
                } else if isJapaneseDistinctiveKanji(v) {
                    profile.japaneseDistinctiveKanji += 1
                }
            } else if isHiragana(v) {
                flushWord()
                profile.hiragana += 1
            } else if isKatakana(v) {
                flushWord()
                profile.katakana += 1
            } else if isHangul(v) {
                flushWord()
                profile.hangul += 1
            } else if isASCIILatin(v) {
                let lower = UInt8(v | 0x20)
                profile.latinLetters += 1
                profile.asciiLatinLetters += 1
                if currentWordLen < 8 && !currentWordOverflow {
                    currentPacked = (currentPacked << 8) | UInt64(lower)
                    lastWordByte = lower
                } else {
                    currentWordOverflow = true
                    currentPacked = 0
                }
                currentWordLen += 1
            } else if isExtendedLatinLetter(v) {
                let lower = lowercaseExtendedLatin(v)
                profile.latinLetters += 1
                recordDiacritic(lower, into: &profile)
                if currentWordLen < 8 && !currentWordOverflow && lower <= 0xFF {
                    let b = UInt8(lower)
                    currentPacked = (currentPacked << 8) | UInt64(b)
                    lastWordByte = b
                } else {
                    currentWordOverflow = true
                    currentPacked = 0
                }
                currentWordLen += 1
            } else if isCombiningDiacritic(v), currentWordLen > 0 {
                if let folded = foldCombiningDiacritic(base: lastWordByte, mark: v) {
                    recordDiacritic(UInt32(folded), into: &profile)
                    if !currentWordOverflow {
                        currentPacked = (currentPacked & ~0xFF) | UInt64(folded)
                        lastWordByte = folded
                    }
                }
            } else if v == 0x27 || v == 0x2019 {
                // Distinguish French proclitic elisions (c'est, l'équipe, d'accord, qu'il)
                // from English enclitic contractions (let's, don't, we'll).
                let hasFollowingLetter: Bool
                if nextIndex < scalars.endIndex {
                    let nextVal = scalars[nextIndex].value
                    hasFollowingLetter = isASCIILatin(nextVal) || isExtendedLatinLetter(nextVal)
                } else {
                    hasFollowingLetter = false
                }
                if hasFollowingLetter && isFrenchElisionPrefix(packed: currentPacked, length: currentWordLen) {
                    profile.frenchElisions += 1
                    flushWord()
                } else if !hasFollowingLetter || currentWordLen == 0 {
                    flushWord()
                }
            } else if v == 0x00BF || v == 0x00A1 {
                flushWord()
                profile.europeanDiacritics += 1
                profile.spanishDiacritics += 1
                profile.spanishInvertedPunctuation += 1
            } else {
                flushWord()
                if (v >= 0x30 && v <= 0x39) || (v >= 0xFF10 && v <= 0xFF19) {
                    profile.digits += 1
                }
            }

            index = nextIndex
        }
        flushWord()
        return profile
    }

    /// Maps a `SpeechLanguage` to its corresponding `NLLanguage` identifier.
    static func nlLanguage(for language: SpeechLanguage) -> NLLanguage? {
        if language.isChinese {
            return language.translationLanguage.maximalIdentifier.contains("Hant")
                ? .traditionalChinese
                : .simplifiedChinese
        }
        switch language.languageCode {
        case "en": return .english
        case "ja": return .japanese
        case "ko": return .korean
        case "fr": return .french
        case "de": return .german
        case "es": return .spanish
        default:
            let candidate = NLLanguage(rawValue: language.languageCode)
            return candidate == .undetermined ? nil : candidate
        }
    }

    /// Evaluates `NLLanguageRecognizer` strictly constrained to `[pair.primary, pair.secondary]`,
    /// eliminating 50+ irrelevant language hypotheses for sharp 2–4 word disambiguation.
    static func constrainedLanguageScores(for text: String, pair: BilingualPair) -> ConstrainedNLResult {
        guard let nlPrimary = nlLanguage(for: pair.primary),
              let nlSecondary = nlLanguage(for: pair.secondary),
              nlPrimary != nlSecondary else {
            return ConstrainedNLResult(primaryScore: 0.0, secondaryScore: 0.0, dominant: nil)
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [nlPrimary, nlSecondary]
        recognizer.processString(text)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
        let pScore = hypotheses[nlPrimary] ?? 0.0
        let sScore = hypotheses[nlSecondary] ?? 0.0

        let dominant: SpeechLanguage?
        if pScore > sScore && pScore > 0.0 {
            dominant = pair.primary
        } else if sScore > pScore && sScore > 0.0 {
            dominant = pair.secondary
        } else if recognizer.dominantLanguage == nlPrimary {
            dominant = pair.primary
        } else if recognizer.dominantLanguage == nlSecondary {
            dominant = pair.secondary
        } else {
            dominant = nil
        }

        return ConstrainedNLResult(
            primaryScore: pScore,
            secondaryScore: sScore,
            dominant: dominant
        )
    }

    // MARK: - Scalar Classification Helpers

    @inline(__always)
    static func isHanIdeograph(_ v: UInt32) -> Bool {
        (v >= 0x4E00 && v <= 0x9FFF)
            || (v >= 0x3400 && v <= 0x4DBF)
            || (v >= 0xF900 && v <= 0xFAFF)
            || (v >= 0x20000 && v <= 0x2A6DF)
    }

    @inline(__always)
    static func isHiragana(_ v: UInt32) -> Bool {
        v >= 0x3040 && v <= 0x309F
    }

    @inline(__always)
    static func isKatakana(_ v: UInt32) -> Bool {
        (v >= 0x30A0 && v <= 0x30FF)
            || (v >= 0x31F0 && v <= 0x31FF)
            || (v >= 0xFF66 && v <= 0xFF9F)
    }

    @inline(__always)
    static func isHangul(_ v: UInt32) -> Bool {
        (v >= 0xAC00 && v <= 0xD7A3)
            || (v >= 0x1100 && v <= 0x11FF)
            || (v >= 0x3130 && v <= 0x318F)
    }

    @inline(__always)
    static func isASCIILatin(_ v: UInt32) -> Bool {
        (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A)
    }

    @inline(__always)
    static func isExtendedLatinLetter(_ v: UInt32) -> Bool {
        (v >= 0x00C0 && v <= 0x00D6)
            || (v >= 0x00D8 && v <= 0x00F6)
            || (v >= 0x00F8 && v <= 0x024F)
            || (v >= 0x1E00 && v <= 0x1EFF)
    }

    @inline(__always)
    private static func isCombiningDiacritic(_ v: UInt32) -> Bool {
        v >= 0x0300 && v <= 0x036F
    }

    @inline(__always)
    private static func lowercaseExtendedLatin(_ v: UInt32) -> UInt32 {
        if (v >= 0x00C0 && v <= 0x00D6) || (v >= 0x00D8 && v <= 0x00DE) {
            return v + 0x20
        }
        switch v {
        case 0x0152: return 0x0153 // Œ -> œ
        case 0x0178: return 0x00FF // Ÿ -> ÿ
        case 0x1E9E: return 0x00DF // ẞ -> ß
        default: return v
        }
    }

    @inline(__always)
    private static func recordDiacritic(_ lower: UInt32, into profile: inout Profile) {
        switch lower {
        case 0x00E9: // é (French & Spanish)
            profile.europeanDiacritics += 1
            profile.frenchDiacritics += 1
            profile.spanishDiacritics += 1
        case 0x00E8, 0x00EA, 0x00EB, 0x00E7, 0x00E0, 0x00F9, 0x0153,
             0x00E2, 0x00EE, 0x00F4, 0x00FB, 0x00EF: // è, ê, ë, ç, à, ù, œ, â, î, ô, û, ï
            profile.europeanDiacritics += 1
            profile.frenchDiacritics += 1
        case 0x00E4, 0x00F6: // ä, ö
            profile.europeanDiacritics += 1
            profile.germanDiacritics += 1
        case 0x00FC: // ü (German primary, occasional Spanish diéresis)
            profile.europeanDiacritics += 1
            profile.germanDiacritics += 1
        case 0x00DF: // ß
            profile.europeanDiacritics += 1
            profile.germanDiacritics += 1
            profile.germanSharpS += 1
        case 0x00F1, 0x00E1, 0x00ED, 0x00F3, 0x00FA: // ñ, á, í, ó, ú
            profile.europeanDiacritics += 1
            profile.spanishDiacritics += 1
        default:
            break
        }
    }

    @inline(__always)
    private static func foldCombiningDiacritic(base: UInt8, mark: UInt32) -> UInt8? {
        switch (base, mark) {
        case (0x61, 0x0300): return 0xE0 // à
        case (0x61, 0x0301): return 0xE1 // á
        case (0x61, 0x0302): return 0xE2 // â
        case (0x61, 0x0308): return 0xE4 // ä
        case (0x63, 0x0327): return 0xE7 // ç
        case (0x65, 0x0300): return 0xE8 // è
        case (0x65, 0x0301): return 0xE9 // é
        case (0x65, 0x0302): return 0xEA // ê
        case (0x65, 0x0308): return 0xEB // ë
        case (0x69, 0x0301): return 0xED // í
        case (0x69, 0x0302): return 0xEE // î
        case (0x69, 0x0308): return 0xEF // ï
        case (0x6E, 0x0303): return 0xF1 // ñ
        case (0x6F, 0x0301): return 0xF3 // ó
        case (0x6F, 0x0302): return 0xF4 // ô
        case (0x6F, 0x0308): return 0xF6 // ö
        case (0x75, 0x0300): return 0xF9 // ù
        case (0x75, 0x0301): return 0xFA // ú
        case (0x75, 0x0302): return 0xFB // û
        case (0x75, 0x0308): return 0xFC // ü
        default: return nil
        }
    }

    @inline(__always)
    private static func isFrenchElisionPrefix(packed: UInt64, length: Int) -> Bool {
        if length == 1 {
            switch packed {
            case 0x63, 0x64, 0x6A, 0x6C, 0x6D, 0x6E, 0x73, 0x74: // c, d, j, l, m, n, s, t
                return true
            default:
                return false
            }
        }
        return length == 2 && packed == 0x7175 // qu
    }

    // MARK: - Packed Function-Word Tables (allocated once at static init)

    private static func packLatin1(_ word: String) -> UInt64 {
        var acc: UInt64 = 0
        for scalar in word.unicodeScalars {
            acc = (acc << 8) | UInt64(scalar.value & 0xFF)
        }
        return acc
    }

    private static let englishWords: Set<UInt64> = Set([
        "the", "and", "for", "with", "that", "this", "have", "from", "will", "are",
        "not", "you", "our", "can", "should", "would", "could", "about", "into", "their",
        "there", "please", "let", "what", "when"
    ].map(packLatin1))

    private static let frenchWords: Set<UInt64> = Set([
        "le", "la", "les", "des", "est", "pour", "dans", "avec", "pas", "vous",
        "nous", "une", "sur", "mais", "sont", "cette", "aux", "chez", "donc", "très",
        "tout", "bien", "aussi", "comme"
    ].map(packLatin1))

    private static let germanWords: Set<UInt64> = Set([
        "der", "die", "das", "und", "nicht", "ist", "mit", "wir", "sie", "für",
        "auf", "ein", "eine", "auch", "dem", "den", "von", "ich", "sind", "haben",
        "wird", "noch", "aber", "oder", "über", "nach", "müssen", "können"
    ].map(packLatin1))

    private static let spanishWords: Set<UInt64> = Set([
        "el", "la", "los", "las", "que", "por", "con", "para", "una", "está",
        "pero", "del", "como", "más", "esto", "esta", "este", "muy", "nos", "hay",
        "todo", "bien", "también", "cuando", "donde", "sobre", "están", "vamos"
    ].map(packLatin1))

    // MARK: - Simplified Chinese vs Japanese Shinjitai / Kokuji Micro-Signals

    @inline(__always)
    private static func isSimplifiedChineseDistinctiveHan(_ v: UInt32) -> Bool {
        simplifiedDistinctiveHan.contains(v)
    }

    @inline(__always)
    private static func isJapaneseDistinctiveKanji(_ v: UInt32) -> Bool {
        japaneseDistinctiveHan.contains(v)
    }

    private static let simplifiedDistinctiveHan: Set<UInt32> = Set(
        "我们你您他她它的了吗呢吧这那哪谁什么怎样没很把被给让跟但却就还要说看听觉认识议东发现实经济导关系变卖读买闻话语译岁专业产进运动车门问间队际险随难需页预领题飞饭馆验"
            .unicodeScalars.map(\.value)
    )

    private static let japaneseDistinctiveHan: Set<UInt32> = Set(
        "込働畑峠辻枠匂戻払沢渋遅辺図団伝転広応価仮仏労営増徳黒発駅週議現実経済導関係変売読買聞話語訳様歳東車門問間電"
            .unicodeScalars.map(\.value)
    )
}
