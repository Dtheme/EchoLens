import CoreMedia
import Foundation
import NaturalLanguage
import os
import Speech

/// Pure language detection, candidate scoring, and dual-track arbitration for
/// automatic bilingual speech recognition across any `BilingualPair` (defaulting to `zh⇄en`).
enum LanguageArbiter {
    /// One recognition update produced by one of the active `SpeechTranscriber` tracks.
    struct Candidate: Sendable {
        let language: SpeechLanguage
        let text: String
        /// Length-weighted mean `transcriptionConfidence` in `0...1`, or `nil` when absent (volatile updates).
        let confidence: Double?
        let isFinal: Bool
        let range: CMTimeRange
        let receivedAt: TimeInterval
    }

    /// Cleans obvious ASR artifacts (degenerate repetition loops like `"I, I, I, I, I, I"`,
    /// unseparated CJK/Kana/Hangul loops like `"ああああああ"` / `"네네네네네네"`,
    /// stray extra spaces around CJK punctuation). Returns `""` if pure degenerate noise.
    static func sanitizeASRText(_ text: String, language _: SpeechLanguage) -> String {
        let normalized = collapseWhitespace(text)
        guard !normalized.isEmpty else { return "" }

        let punctCleaned = cleanCJKPunctuationSpacing(normalized)
        guard !punctCleaned.isEmpty else { return "" }

        // 1. Neutralize unseparated CJK / Kana / Hangul character & bigram loops
        //    (e.g. "啊啊啊啊啊", "是的是的是的是的是的", "ああああああ", "ですですですですです", "네네네네네네")
        //    while preserving valid Japanese sokuon/chōonpu grammar ("知らなかった", "コーヒー").
        let unseparatedCollapsed = collapseUnseparatedEastAsianLoops(in: punctCleaned)
        guard !unseparatedCollapsed.isEmpty else { return "" }

        // 2. Neutralize whitespace/punctuation-separated repetition loops (e.g. "I, I, I, I, I, I,").
        let tokenCollapsed = collapseSeparatedRepetitionLoops(in: unseparatedCollapsed)
        guard !tokenCollapsed.isEmpty else { return "" }

        return cleanCJKPunctuationSpacing(collapseWhitespace(tokenCollapsed))
    }

    /// Lightweight CJK / ASCII-Latin scalar counts used by fixed-language mismatch detection.
    static func scriptCounts(for text: String) -> (cjk: Int, latin: Int) {
        var cjk = 0
        var latin = 0
        for scalar in text.unicodeScalars {
            if isCJKIdeograph(scalar) {
                cjk += 1
            } else if isASCIILatin(scalar) {
                latin += 1
            }
        }
        return (cjk, latin)
    }

    struct AnalyzedCandidate: Sendable {
        let candidate: Candidate
        let score: Double
        let isPredominantlyLatin: Bool
        let detectedLanguage: SpeechLanguage
        let scriptCounts: (cjk: Int, latin: Int)
        let profile: MultilingualScriptAnalyzer.Profile
        let isMeaningful: Bool
    }

    private typealias NLResult = (chinese: Double, english: Double, dominant: NLLanguage?)

    /// Returns `true` when `text` is predominantly Latin script (used to keep `zh-CN` Latin blobs from stealing Latin tracks).
    static func isPredominantlyLatin(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let profile = MultilingualScriptAnalyzer.analyze(trimmed)
        if profile.cjkAndKanaCount == 0 && profile.hangul == 0 && profile.latinLetters > 0 {
            return true
        }
        let stats = analyzeText(trimmed)
        var cachedNL: NLResult?
        return isPredominantlyLatin(trimmed, stats: stats, nl: &cachedNL)
    }

    private static func isPredominantlyLatin(_ trimmed: String, stats: TextStats, nl: inout NLResult?) -> Bool {
        if stats.cjkCount == 0 && stats.latinCount > 0 {
            return true
        }
        if stats.latinCount >= 8 && stats.cjkCount <= 1 {
            return true
        }
        return detectChineseEnglishTextLanguage(trimmed, stats: stats, nl: &nl, fallback: .chinese) == .english
    }

    private struct TextStats {
        let cjkCount: Int
        let latinCount: Int
        let digitCount: Int
        let englishWordCount: Int
        let multiLetterWordCount: Int

        var effectiveUnits: Double {
            Double(cjkCount) * 2.5 + Double(latinCount)
        }

        var hasMeaningfulContent: Bool {
            cjkCount >= 2 || latinCount >= 3
        }
    }

    // MARK: - Confidence extraction

    /// Computes the non-whitespace character-weighted mean `transcriptionConfidence`
    /// across `AttributedString` runs, or `nil` if the SDK populated no confidence values.
    static func extractMeanConfidence(from attributed: AttributedString) -> Double? {
        var weightedSum = 0.0
        var totalWeight = 0

        for run in attributed.runs {
            guard let rawConfidence = run.transcriptionConfidence, rawConfidence.isFinite else {
                continue
            }
            let weight = attributed[run.range].characters.reduce(into: 0) { count, ch in
                if !ch.isWhitespace { count += 1 }
            }
            guard weight > 0 else { continue }
            let clamped = min(max(rawConfidence, 0.0), 1.0)
            weightedSum += clamped * Double(weight)
            totalWeight += weight
        }

        guard totalWeight > 0 else { return nil }
        return weightedSum / Double(totalWeight)
    }

    // A final result's overall range can include the silence after the last spoken word.
    static func spokenRange(in attributed: AttributedString) -> CMTimeRange? {
        var spokenRange: CMTimeRange?
        for run in attributed.runs {
            guard let range = run.audioTimeRange,
                  range.start.isNumeric, range.duration.isNumeric, range.duration > .zero else { continue }
            spokenRange = spokenRange.map { $0.union(range) } ?? range
        }
        return spokenRange
    }

    static func audioSeconds(_ range: CMTimeRange?) -> Range<Double>? {
        guard let range else { return nil }
        let start = range.start.seconds
        let end = range.end.seconds
        guard start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
        return start..<end
    }

    // MARK: - Text language detection

    /// Detects whether `text` is primarily `.chinese` or `.english`, handling
    /// Chinese-English code-switching and single-model cross-lingual ASR output.
    static func detectTextLanguage(_ text: String, fallback: SpeechLanguage) -> SpeechLanguage {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }

        let stats = analyzeText(trimmed)
        var cachedNL: NLResult?
        return detectChineseEnglishTextLanguage(trimmed, stats: stats, nl: &cachedNL, fallback: fallback)
    }

    /// Detects which endpoint of `pair` best matches `text`, using script classification,
    /// orthographic/function-word micro-signals, and 2-class constrained `NLLanguageRecognizer`.
    static func detectTextLanguage(
        _ text: String,
        in pair: BilingualPair,
        fallback: SpeechLanguage? = nil
    ) -> SpeechLanguage {
        let resolvedFallback = fallback.flatMap { pair.contains($0) ? $0 : nil } ?? pair.primary
        if pair.isDefaultChineseEnglish {
            return detectTextLanguage(text, fallback: resolvedFallback)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return resolvedFallback }
        let profile = MultilingualScriptAnalyzer.analyze(trimmed)
        var cachedNL: MultilingualScriptAnalyzer.ConstrainedNLResult?
        return detectPairLanguage(trimmed, profile: profile, pair: pair, nl: &cachedNL, fallback: resolvedFallback)
    }

    private static func detectChineseEnglishTextLanguage(
        _ trimmed: String,
        stats: TextStats,
        nl: inout NLResult?,
        fallback: SpeechLanguage
    ) -> SpeechLanguage {
        // 1. Pure Latin output (e.g. zh-CN transcriber outputting pure English like "Okay sounds good").
        if stats.cjkCount == 0 && stats.latinCount >= 4
            && (stats.multiLetterWordCount >= 1 || stats.englishWordCount >= 2) {
            return .english
        }

        // 2. Heavy Latin dominance with only an embedded Chinese proper noun/place
        //    (e.g. "I visited 北京 last summer and loved it").
        if stats.latinCount >= 14 && stats.englishWordCount >= 4 && stats.cjkCount <= 3 {
            return .english
        }

        // 3. Chinese and Chinese-matrix code-switching (1 CJK ideograph carries ~2-3x the
        //    information density of 1 Latin letter).
        if stats.cjkCount >= 2 {
            if stats.cjkCount * 2 >= stats.latinCount {
                return .chinese
            }
            if stats.cjkCount >= 3 && stats.englishWordCount <= 3 {
                return .chinese
            }
            if stats.cjkCount >= 5 && stats.cjkCount > stats.englishWordCount {
                return .chinese
            }
        }

        // 4. Short single-character Chinese utterances with no Latin (e.g. "嗯", "好").
        if stats.cjkCount >= 1 && stats.latinCount == 0 {
            return .chinese
        }

        // 5. Tie-breaker via NaturalLanguage for ambiguous or borderline inputs.
        let scores: NLResult
        if let existing = nl {
            scores = existing
        } else {
            let computed = naturalLanguageScores(for: trimmed)
            nl = computed
            scores = computed
        }
        if scores.chinese >= 0.45 && scores.chinese > scores.english {
            return .chinese
        }
        if scores.english >= 0.45 && scores.english > scores.chinese && stats.multiLetterWordCount >= 1 {
            return .english
        }
        if let dominant = scores.dominant {
            if (dominant == .simplifiedChinese || dominant == .traditionalChinese) && scores.chinese >= 0.35 {
                return .chinese
            }
            if dominant == .english && scores.english >= 0.35 && stats.multiLetterWordCount >= 1 {
                return .english
            }
        }

        return fallback
    }

    private static func detectPairLanguage(
        _ trimmed: String,
        profile: MultilingualScriptAnalyzer.Profile,
        pair: BilingualPair,
        nl: inout MultilingualScriptAnalyzer.ConstrainedNLResult?,
        fallback: SpeechLanguage
    ) -> SpeechLanguage {
        func resolveConstrainedNL() -> MultilingualScriptAnalyzer.ConstrainedNLResult {
            if let existing = nl { return existing }
            let computed = MultilingualScriptAnalyzer.constrainedLanguageScores(for: trimmed, pair: pair)
            nl = computed
            return computed
        }

        // Regime 1: Chinese ⇄ Japanese (Hanzi vs Kanji + Hiragana/Katakana)
        if pair.primary.isChinese && pair.secondary.isJapanese {
            if profile.kanaCount >= 1 {
                return pair.secondary
            }
            if profile.hanIdeographs >= 1 {
                let isSimplifiedChinese = !pair.primary.translationLanguage.maximalIdentifier.contains("Hant")
                if isSimplifiedChinese {
                    if profile.japaneseDistinctiveKanji > profile.simplifiedChineseDistinctiveHan {
                        return pair.secondary
                    }
                    if profile.simplifiedChineseDistinctiveHan > profile.japaneseDistinctiveKanji {
                        return pair.primary
                    }
                }
                // Short 1–2 character shared Han words (e.g. "安全", "安心") are valid in both languages;
                // defer to the active track's fallback unless >= 3 chars give NL real lexical context.
                if profile.hanIdeographs <= 2 {
                    return fallback
                }
                let scores = resolveConstrainedNL()
                if scores.secondaryScore >= scores.primaryScore + 0.08 {
                    return pair.secondary
                }
                if scores.primaryScore >= scores.secondaryScore + 0.08 {
                    return pair.primary
                }
            }
            return fallback
        }

        // Regime 2: Chinese ⇄ Korean (Hanzi vs Hangul)
        if pair.primary.isChinese && pair.secondary.isKorean {
            if profile.hangul >= 1 && profile.hangul >= profile.hanIdeographs {
                return pair.secondary
            }
            if profile.hanIdeographs >= 1 && profile.hangul == 0 {
                return pair.primary
            }
            let scores = resolveConstrainedNL()
            return scores.dominant ?? fallback
        }

        // Regime 3: Japanese ⇄ Korean
        if (pair.primary.isJapanese && pair.secondary.isKorean)
            || (pair.primary.isKorean && pair.secondary.isJapanese) {
            let jaLang = pair.primary.isJapanese ? pair.primary : pair.secondary
            let koLang = pair.primary.isKorean ? pair.primary : pair.secondary
            if profile.hangul > profile.cjkAndKanaCount { return koLang }
            if profile.cjkAndKanaCount > profile.hangul { return jaLang }
            return resolveConstrainedNL().dominant ?? fallback
        }

        // Regime 4: East-Asian (zh / ja / ko) ⇄ Latin (en / fr / de / es)
        let primaryIsEastAsian = usesEastAsianScript(pair.primary)
        let secondaryIsEastAsian = usesEastAsianScript(pair.secondary)
        if primaryIsEastAsian != secondaryIsEastAsian {
            let eastLang = primaryIsEastAsian ? pair.primary : pair.secondary
            let latinLang = primaryIsEastAsian ? pair.secondary : pair.primary
            let eastUnits = nativeScriptUnits(for: eastLang, in: profile)

            if eastUnits == 0 && profile.latinLetters >= 3
                && (profile.multiLetterWordCount >= 1 || profile.wordCount >= 2) {
                return latinLang
            }
            if profile.latinLetters >= 14 && profile.wordCount >= 4 && eastUnits <= 2 {
                return latinLang
            }
            if eastUnits >= 2 {
                if eastUnits * 3 >= profile.latinLetters { return eastLang }
                if profile.wordCount <= 3 { return eastLang }
                if eastUnits > profile.wordCount { return eastLang }
            }
            if eastUnits >= 1 && profile.latinLetters == 0 {
                return eastLang
            }

            let scores = resolveConstrainedNL()
            let eastScore = scores.score(for: eastLang, in: pair)
            let latinScore = scores.score(for: latinLang, in: pair)
            if eastScore >= latinScore + 0.10 { return eastLang }
            if latinScore >= eastScore + 0.10 && profile.multiLetterWordCount >= 1 { return latinLang }
            return fallback
        }

        // Regime 5: Shared-Latin (en ⇄ fr / de / es, or fr ⇄ de / es, etc.)
        let scores = resolveConstrainedNL()
        let primaryEvidence = scores.primaryScore
            + 0.12 * Double(profile.functionWordHits(for: pair.primary))
            + 0.16 * Double(profile.diacriticHits(for: pair.primary))
        let secondaryEvidence = scores.secondaryScore
            + 0.12 * Double(profile.functionWordHits(for: pair.secondary))
            + 0.16 * Double(profile.diacriticHits(for: pair.secondary))

        if abs(primaryEvidence - secondaryEvidence) < 0.08 {
            return fallback
        }
        return primaryEvidence > secondaryEvidence ? pair.primary : pair.secondary
    }

    // MARK: - Candidate scoring

    /// Precomputes score, script counts, and language classification once per candidate.
    static func analyze(
        _ candidate: Candidate,
        pair: BilingualPair = .chineseEnglish,
        isAlreadySanitized: Bool = false
    ) -> AnalyzedCandidate {
        let trimmed = isAlreadySanitized
            ? candidate.text
            : sanitizeASRText(candidate.text, language: candidate.language)
        let emptyProfile = MultilingualScriptAnalyzer.Profile()
        guard !trimmed.isEmpty else {
            return AnalyzedCandidate(
                candidate: candidate,
                score: 0.0,
                isPredominantlyLatin: false,
                detectedLanguage: candidate.language,
                scriptCounts: (0, 0),
                profile: emptyProfile,
                isMeaningful: false
            )
        }

        let profile = MultilingualScriptAnalyzer.analyze(trimmed)

        // Preserve exact battle-tested scoring path for default zh⇄en.
        if pair.isDefaultChineseEnglish {
            let stats = analyzeText(trimmed)
            let counts = (stats.cjkCount, stats.latinCount)
            if stats.cjkCount == 0 && stats.latinCount == 0 && stats.digitCount == 0 {
                return AnalyzedCandidate(
                    candidate: candidate,
                    score: 0.02,
                    isPredominantlyLatin: false,
                    detectedLanguage: candidate.language,
                    scriptCounts: counts,
                    profile: profile,
                    isMeaningful: false
                )
            }

            var cachedNL: NLResult?
            let detected = detectChineseEnglishTextLanguage(
                trimmed, stats: stats, nl: &cachedNL, fallback: candidate.language
            )
            let predLatin: Bool
            if stats.cjkCount == 0 && stats.latinCount > 0 {
                predLatin = true
            } else if stats.latinCount >= 8 && stats.cjkCount <= 1 {
                predLatin = true
            } else if candidate.language == .chinese {
                predLatin = (detected == .english)
            } else {
                predLatin = detectChineseEnglishTextLanguage(
                    trimmed, stats: stats, nl: &cachedNL, fallback: .chinese
                ) == .english
            }

            let computedScore = computeChineseEnglishScore(
                trimmed: trimmed,
                candidate: candidate,
                stats: stats,
                detected: detected,
                nl: &cachedNL
            )
            return AnalyzedCandidate(
                candidate: candidate,
                score: computedScore,
                isPredominantlyLatin: predLatin,
                detectedLanguage: detected,
                scriptCounts: counts,
                profile: profile,
                isMeaningful: stats.hasMeaningfulContent
            )
        }

        let counts = (profile.hanIdeographs, profile.latinLetters)
        if profile.totalLetters == 0 && profile.digits == 0 {
            return AnalyzedCandidate(
                candidate: candidate,
                score: 0.02,
                isPredominantlyLatin: false,
                detectedLanguage: candidate.language,
                scriptCounts: counts,
                profile: profile,
                isMeaningful: false
            )
        }

        var constrainedNL: MultilingualScriptAnalyzer.ConstrainedNLResult?
        let detected = detectPairLanguage(
            trimmed, profile: profile, pair: pair, nl: &constrainedNL, fallback: candidate.language
        )
        let eastUnits = profile.cjkAndKanaCount + profile.hangul
        let predLatin = (eastUnits == 0 && profile.latinLetters > 0)
            || (profile.latinLetters >= 8 && eastUnits <= 1)

        let computedScore = computeMultilingualScore(
            trimmed: trimmed,
            candidate: candidate,
            pair: pair,
            profile: profile,
            detected: detected,
            nl: &constrainedNL
        )
        return AnalyzedCandidate(
            candidate: candidate,
            score: computedScore,
            isPredominantlyLatin: predLatin,
            detectedLanguage: detected,
            scriptCounts: counts,
            profile: profile,
            isMeaningful: profile.hasMeaningfulContent
        )
    }

    /// Scores a recognition candidate combining SDK confidence (when available),
    /// script-to-transcriber alignment, constrained NaturalLanguage plausibility, and content richness.
    static func score(_ candidate: Candidate, pair: BilingualPair = .chineseEnglish) -> Double {
        analyze(candidate, pair: pair).score
    }

    fileprivate static func usesEastAsianScript(_ language: SpeechLanguage) -> Bool {
        language.isChinese || language.isJapanese || language.isKorean
    }

    fileprivate static func nativeScriptUnits(
        for language: SpeechLanguage,
        in profile: MultilingualScriptAnalyzer.Profile
    ) -> Int {
        if language.isChinese { return profile.hanIdeographs }
        if language.isJapanese { return profile.cjkAndKanaCount }
        if language.isKorean { return profile.hangul }
        return profile.latinLetters
    }

    private static func resolveNL(_ trimmed: String, cache: inout NLResult?) -> NLResult {
        if let existing = cache {
            return existing
        }
        let computed = naturalLanguageScores(for: trimmed)
        cache = computed
        return computed
    }

    private static func resolveConstrainedNL(
        _ trimmed: String,
        pair: BilingualPair,
        cache: inout MultilingualScriptAnalyzer.ConstrainedNLResult?
    ) -> MultilingualScriptAnalyzer.ConstrainedNLResult {
        if let existing = cache { return existing }
        let computed = MultilingualScriptAnalyzer.constrainedLanguageScores(for: trimmed, pair: pair)
        cache = computed
        return computed
    }

    private static func computeChineseEnglishScore(
        trimmed: String,
        candidate: Candidate,
        stats: TextStats,
        detected: SpeechLanguage,
        nl: inout NLResult?
    ) -> Double {
        let confidenceTerm: Double
        let alignmentTerm: Double
        let richnessTerm: Double

        if candidate.language.isChinese {
            if stats.cjkCount > 0 && detected == .chinese {
                confidenceTerm = candidate.confidence.map { 0.55 * min(max($0, 0.0), 1.0) } ?? 0.24
                let cjkPresence = min(1.0, Double(stats.cjkCount) / 3.0)
                let nlSupport = max(resolveNL(trimmed, cache: &nl).chinese, stats.cjkCount >= 3 ? 0.6 : 0.0)
                alignmentTerm = 0.28 * cjkPresence + 0.10 * nlSupport
                richnessTerm = 0.20 * min(1.0, stats.effectiveUnits / 20.0)
            } else if stats.cjkCount > 0 {
                confidenceTerm = candidate.confidence.map { 0.35 * min(max($0, 0.0), 1.0) } ?? 0.16
                alignmentTerm = -0.10
                richnessTerm = 0.05 * min(1.0, stats.effectiveUnits / 20.0)
            } else {
                confidenceTerm = candidate.confidence.map { 0.30 * min(max($0, 0.0), 1.0) } ?? 0.15
                if stats.latinCount >= 8 && resolveNL(trimmed, cache: &nl).english < 0.40 {
                    alignmentTerm = -0.24
                } else {
                    alignmentTerm = -0.15
                }
                richnessTerm = 0.04 * min(1.0, stats.effectiveUnits / 20.0)
            }
        } else if candidate.language.isEnglish {
            confidenceTerm = candidate.confidence.map { 0.55 * min(max($0, 0.0), 1.0) } ?? 0.24
            richnessTerm = 0.20 * min(1.0, stats.effectiveUnits / 20.0)
            if stats.cjkCount == 0 && stats.latinCount > 0 {
                let englishScore = resolveNL(trimmed, cache: &nl).english
                if stats.latinCount <= 8 {
                    alignmentTerm = 0.16 + 0.14 * englishScore
                } else if stats.latinCount <= 14 {
                    alignmentTerm = 0.12 + 0.18 * englishScore
                } else if englishScore < 0.40 {
                    alignmentTerm = -0.05 + 0.15 * englishScore
                } else {
                    alignmentTerm = 0.12 + 0.22 * englishScore
                }
            } else if stats.cjkCount > 0 && detected == .english {
                alignmentTerm = 0.10 + 0.16 * resolveNL(trimmed, cache: &nl).english
            } else {
                alignmentTerm = 0.0
            }
        } else {
            confidenceTerm = candidate.confidence.map { 0.55 * min(max($0, 0.0), 1.0) } ?? 0.24
            alignmentTerm = 0.0
            richnessTerm = 0.20 * min(1.0, Double(trimmed.count) / 20.0)
        }

        let tinyPenalty = stats.hasMeaningfulContent ? 0.0 : -0.18
        return max(0.0, confidenceTerm + alignmentTerm + richnessTerm + tinyPenalty)
    }

    private static func computeMultilingualScore(
        trimmed: String,
        candidate: Candidate,
        pair: BilingualPair,
        profile: MultilingualScriptAnalyzer.Profile,
        detected: SpeechLanguage,
        nl: inout MultilingualScriptAnalyzer.ConstrainedNLResult?
    ) -> Double {
        let clampedConf = candidate.confidence.map { min(max($0, 0.0), 1.0) }
        let tinyPenalty = profile.hasMeaningfulContent ? 0.0 : -0.18

        // 1. Chinese ⇄ Japanese (Hanzi vs Kanji + Kana)
        if pair.primary.isChinese && pair.secondary.isJapanese {
            let nlScores = resolveConstrainedNL(trimmed, pair: pair, cache: &nl)
            let isSimplifiedChinese = !pair.primary.translationLanguage.maximalIdentifier.contains("Hant")

            if candidate.language.isJapanese {
                if profile.kanaCount >= 1 {
                    let confidenceTerm = clampedConf.map { 0.55 * $0 } ?? 0.26
                    // Full +0.42 alignment boost for Kana; damped only when SDK reports very low confidence (< 0.42).
                    let confScale = clampedConf.map { $0 < 0.42 ? max(0.25, $0 / 0.42) : 1.0 } ?? 1.0
                    let nlJa = nlScores.score(for: pair.secondary, in: pair)
                    let alignmentTerm = 0.42 * confScale + 0.10 * max(nlJa, profile.kanaCount >= 2 ? 0.75 : 0.45)
                    let richnessTerm = 0.20 * min(1.0, profile.effectiveUnits / 20.0)
                    return max(0.0, confidenceTerm + alignmentTerm + richnessTerm + tinyPenalty)
                } else if profile.hanIdeographs > 0 {
                    let confidenceTerm = clampedConf.map { 0.58 * $0 } ?? 0.24
                    let nlJa = nlScores.score(for: pair.secondary, in: pair)
                    let isNeutralShortSharedHan = profile.hanIdeographs <= 2
                        && profile.japaneseDistinctiveKanji == 0
                        && profile.simplifiedChineseDistinctiveHan == 0
                    let alignmentTerm: Double
                    if isNeutralShortSharedHan {
                        alignmentTerm = 0.18 + 0.05 * nlJa
                    } else {
                        let kanjiCue = isSimplifiedChinese
                            ? (min(0.14, 0.08 * Double(profile.japaneseDistinctiveKanji))
                                - min(0.14, 0.08 * Double(profile.simplifiedChineseDistinctiveHan)))
                            : 0.0
                        alignmentTerm = 0.14 + 0.20 * nlJa + kanjiCue
                    }
                    let richnessTerm = 0.20 * min(1.0, profile.effectiveUnits / 20.0)
                    return max(0.0, confidenceTerm + alignmentTerm + richnessTerm + tinyPenalty)
                } else {
                    let confidenceTerm = clampedConf.map { 0.30 * $0 } ?? 0.15
                    return max(0.0, confidenceTerm - 0.10 + tinyPenalty)
                }
            } else {
                // Chinese track in zh ⇄ ja
                if profile.hanIdeographs > 0 {
                    let confidenceTerm = clampedConf.map { 0.58 * $0 } ?? 0.24
                    let nlZh = nlScores.score(for: pair.primary, in: pair)
                    let hallucinationPenalty = (clampedConf != nil && clampedConf! < 0.40) ? -0.16 : 0.0
                    let isNeutralShortSharedHan = profile.hanIdeographs <= 2
                        && profile.japaneseDistinctiveKanji == 0
                        && profile.simplifiedChineseDistinctiveHan == 0
                    let alignmentTerm: Double
                    if isNeutralShortSharedHan {
                        alignmentTerm = 0.18 + 0.05 * nlZh + hallucinationPenalty
                    } else {
                        let hanCue = isSimplifiedChinese
                            ? (min(0.16, 0.055 * Double(profile.simplifiedChineseDistinctiveHan))
                                - min(0.14, 0.08 * Double(profile.japaneseDistinctiveKanji)))
                            : 0.0
                        alignmentTerm = 0.14 + 0.20 * nlZh + hanCue + hallucinationPenalty
                    }
                    let richnessTerm = 0.20 * min(1.0, profile.effectiveUnits / 20.0)
                    return max(0.0, confidenceTerm + alignmentTerm + richnessTerm + tinyPenalty)
                } else {
                    let confidenceTerm = clampedConf.map { 0.30 * $0 } ?? 0.15
                    return max(0.0, confidenceTerm - 0.14 + tinyPenalty)
                }
            }
        }

        // 2. Shared-Latin pairs (en ⇄ fr / de / es, etc.)
        if !usesEastAsianScript(pair.primary) && !usesEastAsianScript(pair.secondary) {
            let nlScores = resolveConstrainedNL(trimmed, pair: pair, cache: &nl)
            let confidenceTerm = clampedConf.map { 0.58 * $0 } ?? 0.25
            let otherLang = pair.counterpart(of: candidate.language)
            let ownNL = nlScores.score(for: candidate.language, in: pair)
            let otherNL = nlScores.score(for: otherLang, in: pair)
            let ownFunc = profile.functionWordHits(for: candidate.language)
            let ownDiac = profile.diacriticHits(for: candidate.language)
            let otherFunc = profile.functionWordHits(for: otherLang)
            let otherDiac = profile.diacriticHits(for: otherLang)

            let alignmentTerm: Double
            if profile.wordCount <= 1 && ownDiac == 0 && ownFunc == 0 && otherDiac == 0 && otherFunc == 0 {
                // Single-word cognate ("Information", "Moment"): keep scores neutral so 0.09 hysteresis holds steady.
                alignmentTerm = 0.14 + 0.06 * ownNL
            } else if !detected.matchesTranslationLanguage(candidate.language)
                        && (otherNL > ownNL + 0.20 || otherDiac > ownDiac) {
                alignmentTerm = -0.16
            } else {
                let cueBonus = min(0.15, 0.048 * Double(ownFunc) + 0.06 * Double(ownDiac))
                alignmentTerm = 0.10 + 0.22 * ownNL + cueBonus
            }

            let richnessTerm = 0.20 * min(1.0, Double(profile.latinLetters) / 28.0)
            return max(0.0, confidenceTerm + alignmentTerm + richnessTerm + tinyPenalty)
        }

        // 3. Cross-Script pairs (zh/en ⇄ ko, en ⇄ ja, zh ⇄ fr/de/es, ja ⇄ ko)
        let nlScores = resolveConstrainedNL(trimmed, pair: pair, cache: &nl)
        let ownIsEastAsian = usesEastAsianScript(candidate.language)
        let ownNativeUnits = nativeScriptUnits(for: candidate.language, in: profile)

        if ownIsEastAsian {
            if ownNativeUnits > 0 && detected.matchesTranslationLanguage(candidate.language) {
                let confidenceTerm = clampedConf.map { 0.55 * $0 } ?? 0.25
                let scriptPresence = min(1.0, Double(ownNativeUnits) / 2.5)
                let nlOwn = max(
                    nlScores.score(for: candidate.language, in: pair),
                    ownNativeUnits >= 2 ? 0.70 : 0.35
                )
                let kanaOrHangulBonus = (candidate.language.isKorean && profile.hangul >= 1)
                    || (candidate.language.isJapanese && profile.kanaCount >= 1) ? 0.06 : 0.0
                let alignmentTerm = 0.30 * scriptPresence + 0.10 * nlOwn + kanaOrHangulBonus
                let richnessTerm = 0.20 * min(1.0, profile.effectiveUnits / 20.0)
                return max(0.0, confidenceTerm + alignmentTerm + richnessTerm + tinyPenalty)
            } else if ownNativeUnits > 0 {
                let confidenceTerm = clampedConf.map { 0.35 * $0 } ?? 0.16
                let richnessTerm = 0.05 * min(1.0, profile.effectiveUnits / 20.0)
                return max(0.0, confidenceTerm - 0.10 + richnessTerm + tinyPenalty)
            } else {
                // East-Asian track outputting pure Latin / non-native script: discount strongly.
                let confidenceTerm = clampedConf.map { 0.30 * $0 } ?? 0.15
                let richnessTerm = 0.04 * min(1.0, profile.effectiveUnits / 20.0)
                return max(0.0, confidenceTerm - 0.16 + richnessTerm + tinyPenalty)
            }
        } else {
            // Latin track (en / fr / de / es) paired against an East-Asian track
            let confidenceTerm = clampedConf.map { 0.55 * $0 } ?? 0.24
            let richnessTerm = 0.20 * min(1.0, profile.effectiveUnits / 20.0)
            let eastUnits = profile.cjkAndKanaCount + profile.hangul
            let nlOwn = nlScores.score(for: candidate.language, in: pair)
            let cueBonus = min(
                0.08,
                0.04 * Double(profile.functionWordHits(for: candidate.language) + profile.diacriticHits(for: candidate.language))
            )
            let alignmentTerm: Double
            if eastUnits == 0 && profile.latinLetters > 0 {
                if profile.latinLetters <= 8 {
                    alignmentTerm = 0.16 + 0.14 * nlOwn + cueBonus
                } else {
                    alignmentTerm = 0.12 + 0.20 * nlOwn + cueBonus
                }
            } else if detected.matchesTranslationLanguage(candidate.language) {
                alignmentTerm = 0.10 + 0.16 * nlOwn + cueBonus
            } else {
                alignmentTerm = -0.05
            }
            return max(0.0, confidenceTerm + alignmentTerm + richnessTerm + tinyPenalty)
        }
    }

    // MARK: - ASR sanitization helpers

    private static let cjkNoLeadingSpacePunct: Set<Character> = [
        "，", "。", "？", "！", "；", "：", "、", "」", "』", "）", "】", "》"
    ]
    private static let cjkNoTrailingSpacePunct: Set<Character> = [
        "，", "。", "？", "！", "；", "：", "、", "「", "『", "（", "【", "《"
    ]

    private static func collapseWhitespace(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var lastWasSpace = false
        for ch in text {
            if ch.isWhitespace || ch.isNewline {
                if !out.isEmpty && !lastWasSpace {
                    out.append(" ")
                    lastWasSpace = true
                }
            } else {
                out.append(ch)
                lastWasSpace = false
            }
        }
        if out.last == " " { out.removeLast() }
        return out
    }

    private static func cleanCJKPunctuationSpacing(_ text: String) -> String {
        let chars = Array(text)
        guard !chars.isEmpty else { return "" }
        var out = ""
        out.reserveCapacity(chars.count)

        for i in chars.indices {
            let ch = chars[i]
            if ch == " " {
                let prev: Character? = out.last
                let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil
                if let next, cjkNoLeadingSpacePunct.contains(next) {
                    continue
                }
                if let prev, cjkNoTrailingSpacePunct.contains(prev),
                   let next, isUnspacedCJKOrKanaCharacter(next)
                    || cjkNoLeadingSpacePunct.contains(next)
                    || cjkNoTrailingSpacePunct.contains(next) {
                    continue
                }
            }
            out.append(ch)
        }
        return out
    }

    private static func isUnspacedCJKOrKanaCharacter(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { scalar in
            let v = scalar.value
            return MultilingualScriptAnalyzer.isHanIdeograph(v)
                || MultilingualScriptAnalyzer.isHiragana(v)
                || MultilingualScriptAnalyzer.isKatakana(v)
        }
    }

    private static func isEastAsianLoopCandidate(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { scalar in
            let v = scalar.value
            return MultilingualScriptAnalyzer.isHanIdeograph(v)
                || MultilingualScriptAnalyzer.isHiragana(v)
                || MultilingualScriptAnalyzer.isKatakana(v)
                || MultilingualScriptAnalyzer.isHangul(v)
        }
    }

    private static func isJapaneseSingleCollapseMark(_ ch: Character) -> Bool {
        ch == "っ" || ch == "ッ" || ch == "ー"
    }

    private static func collapseUnseparatedEastAsianLoops(in text: String) -> String {
        let totalUnits = utteranceWeight(for: text)
        guard totalUnits > 0 else { return text }

        let chars = Array(text)
        var out: [Character] = []
        out.reserveCapacity(chars.count)
        var i = 0

        while i < chars.count {
            guard isEastAsianLoopCandidate(chars[i]) else {
                out.append(chars[i])
                i += 1
                continue
            }

            var runEnd = i + 1
            while runEnd < chars.count && isEastAsianLoopCandidate(chars[runEnd]) {
                runEnd += 1
            }

            let runLen = runEnd - i
            guard runLen >= 5 else {
                out.append(contentsOf: chars[i..<runEnd])
                i = runEnd
                continue
            }

            // Scan inside this contiguous East-Asian run for 1-char or 2-char repetitions >= 5.
            var j = i
            while j < runEnd {
                // 1-char repeat (threshold >= 5 protects valid Japanese grammar like "暖かかった")
                var k1 = j + 1
                while k1 < runEnd && chars[k1] == chars[j] {
                    k1 += 1
                }
                let count1 = k1 - j
                if count1 >= 5 {
                    if Double(count1) / Double(totalUnits) >= 0.80 {
                        return ""
                    }
                    out.append(chars[j])
                    if !isJapaneseSingleCollapseMark(chars[j]) {
                        out.append(chars[j])
                    }
                    j = k1
                    continue
                }

                // 2-char repeat (e.g. "是的是的是的是的是的", "ですですですですです")
                if j + 1 < runEnd && chars[j] != chars[j + 1] {
                    let c0 = chars[j]
                    let c1 = chars[j + 1]
                    var k2 = j + 2
                    while k2 + 1 < runEnd && chars[k2] == c0 && chars[k2 + 1] == c1 {
                        k2 += 2
                    }
                    let pairs = (k2 - j) / 2
                    if pairs >= 5 {
                        if Double(pairs * 2) / Double(totalUnits) >= 0.80 {
                            return ""
                        }
                        out.append(c0)
                        out.append(c1)
                        out.append(c0)
                        out.append(c1)
                        j = k2
                        continue
                    }
                }

                out.append(chars[j])
                j += 1
            }
            i = runEnd
        }

        return String(out)
    }

    private static func collapseSeparatedRepetitionLoops(in text: String) -> String {
        struct TokenPiece {
            let raw: String
            let key: String
            let trailingGap: String
            let weight: Int
            let isShortUnit: Bool
            let isSingleSubUnit: Bool
        }

        let chars = Array(text)
        var idx = 0
        var leadingPrefix = ""
        while idx < chars.count && !isTokenChar(at: idx, in: chars) {
            leadingPrefix.append(chars[idx])
            idx += 1
        }
        guard idx < chars.count else { return text }

        var pieces: [TokenPiece] = []
        while idx < chars.count {
            var token = ""
            while idx < chars.count && isTokenChar(at: idx, in: chars) {
                token.append(chars[idx])
                idx += 1
            }
            var gap = ""
            while idx < chars.count && !isTokenChar(at: idx, in: chars) {
                gap.append(chars[idx])
                idx += 1
            }

            let profile = MultilingualScriptAnalyzer.analyze(token)
            let eastCount = profile.cjkAndKanaCount + profile.hangul
            let latinCount = profile.latinLetters
            let hasLetters = eastCount > 0 || latinCount > 0
            let weight = eastCount > 0 ? eastCount : 1
            let isShort = hasLetters && (
                (eastCount == 0 && latinCount > 0) || (eastCount >= 1 && eastCount <= 2 && latinCount == 0)
            )
            let isSingle = hasLetters && (
                (eastCount == 0 && latinCount > 0) || (eastCount == 1 && latinCount == 0)
            )
            pieces.append(TokenPiece(
                raw: token,
                key: token.lowercased(),
                trailingGap: gap,
                weight: weight,
                isShortUnit: isShort,
                isSingleSubUnit: isSingle
            ))
        }

        guard pieces.count >= 5 else { return text }
        let totalWeight = max(pieces.reduce(0) { $0 + $1.weight }, 1)

        var rebuilt = leadingPrefix
        var i = 0
        while i < pieces.count {
            let p = pieces[i]
            // 1-token consecutive repeat >= 5
            if p.isShortUnit {
                var j = i + 1
                while j < pieces.count && pieces[j].key == p.key {
                    j += 1
                }
                let runCount = j - i
                if runCount >= 5 {
                    let runWeight = runCount * p.weight
                    if Double(runWeight) / Double(totalWeight) >= 0.80 {
                        return ""
                    }
                    rebuilt += p.raw + p.trailingGap + pieces[i + 1].raw
                    if j < pieces.count {
                        rebuilt += pieces[j - 1].trailingGap
                    } else {
                        rebuilt += trailingTerminalPunctuation(from: pieces[j - 1].trailingGap)
                    }
                    i = j
                    continue
                }
            }

            // 2-token consecutive repeat >= 5 (e.g. "you know, you know, ...")
            if i + 1 < pieces.count && p.isSingleSubUnit && pieces[i + 1].isSingleSubUnit && p.key != pieces[i + 1].key {
                let k0 = p.key
                let k1 = pieces[i + 1].key
                var j = i + 2
                while j + 1 < pieces.count && pieces[j].key == k0 && pieces[j + 1].key == k1 {
                    j += 2
                }
                let pairCount = (j - i) / 2
                if pairCount >= 5 {
                    let runWeight = pairCount * (p.weight + pieces[i + 1].weight)
                    if Double(runWeight) / Double(totalWeight) >= 0.80 {
                        return ""
                    }
                    rebuilt += pieces[i].raw + pieces[i].trailingGap
                        + pieces[i + 1].raw + pieces[i + 1].trailingGap
                        + pieces[i + 2].raw + pieces[i + 2].trailingGap
                        + pieces[i + 3].raw
                    if j < pieces.count {
                        rebuilt += pieces[j - 1].trailingGap
                    } else {
                        rebuilt += trailingTerminalPunctuation(from: pieces[j - 1].trailingGap)
                    }
                    i = j
                    continue
                }
            }

            rebuilt += p.raw + p.trailingGap
            i += 1
        }

        return rebuilt
    }

    private static func trailingTerminalPunctuation(from gap: String) -> String {
        let terminal: Set<Character> = [".", "?", "!", "。", "？", "！"]
        return String(gap.filter { terminal.contains($0) })
    }

    private static func isTokenChar(at index: Int, in chars: [Character]) -> Bool {
        let ch = chars[index]
        if ch.isLetter || ch.isNumber {
            return true
        }
        if (ch == "'" || ch == "’" || ch == "-"),
           index > 0, index + 1 < chars.count {
            let prev = chars[index - 1]
            let next = chars[index + 1]
            return (prev.isLetter || prev.isNumber) && (next.isLetter || next.isNumber)
        }
        return false
    }

    private static func utteranceWeight(for text: String) -> Int {
        let chars = Array(text)
        var idx = 0
        var total = 0
        while idx < chars.count {
            if isTokenChar(at: idx, in: chars) {
                var token = ""
                while idx < chars.count && isTokenChar(at: idx, in: chars) {
                    token.append(chars[idx])
                    idx += 1
                }
                let profile = MultilingualScriptAnalyzer.analyze(token)
                let eastCount = profile.cjkAndKanaCount + profile.hangul
                total += eastCount > 0 ? eastCount : 1
            } else {
                idx += 1
            }
        }
        return total
    }

    // MARK: - Text analysis helpers

    private static func analyzeText(_ text: String) -> TextStats {
        var cjkCount = 0
        var latinCount = 0
        var digitCount = 0
        var englishWordCount = 0
        var multiLetterWordCount = 0
        var currentWordLetters = 0

        func flushWord() {
            if currentWordLetters >= 1 { englishWordCount += 1 }
            if currentWordLetters >= 2 { multiLetterWordCount += 1 }
            currentWordLetters = 0
        }

        for scalar in text.unicodeScalars {
            if isCJKIdeograph(scalar) {
                flushWord()
                cjkCount += 1
            } else if isASCIILatin(scalar) {
                latinCount += 1
                currentWordLetters += 1
            } else if scalar.value == 0x27 || scalar.value == 0x2019 {
                // Keep contractions like "let's" as one word without adding letter count.
                continue
            } else {
                flushWord()
                if CharacterSet.decimalDigits.contains(scalar) {
                    digitCount += 1
                }
            }
        }
        flushWord()

        return TextStats(
            cjkCount: cjkCount,
            latinCount: latinCount,
            digitCount: digitCount,
            englishWordCount: englishWordCount,
            multiLetterWordCount: multiLetterWordCount
        )
    }

    private static func isCJKIdeograph(_ scalar: Unicode.Scalar) -> Bool {
        MultilingualScriptAnalyzer.isHanIdeograph(scalar.value)
    }

    private static func isASCIILatin(_ scalar: Unicode.Scalar) -> Bool {
        MultilingualScriptAnalyzer.isASCIILatin(scalar.value)
    }

    private static func naturalLanguageScores(
        for text: String
    ) -> (chinese: Double, english: Double, dominant: NLLanguage?) {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 5)
        let chinese = (hypotheses[.simplifiedChinese] ?? 0.0) + (hypotheses[.traditionalChinese] ?? 0.0)
        let english = hypotheses[.english] ?? 0.0
        return (chinese, english, recognizer.dominantLanguage)
    }
}

// MARK: - Dual-track arbiter

/// Thread-safe arbiter reconciling two concurrent `SpeechTranscriber` tracks for any
/// `BilingualPair` into a single coherent stream of `TranscriptEvent`s.
final class DualTrackArbiter: @unchecked Sendable {
    private struct FinalizedRecord {
        let range: CMTimeRange
        let coveredTracks: Set<SpeechLanguage>
        let winnerLanguage: SpeechLanguage
        let finalizedAt: TimeInterval
    }

    private struct State {
        var currentSegmentID = UUID()
        var activeLanguage: SpeechLanguage?
        var candidates: [SpeechLanguage: LanguageArbiter.AnalyzedCandidate] = [:]
        var emittedCurrentSegment = false
        var finalizedRecords: [FinalizedRecord] = []
        var finalizedSegmentIDs: Set<UUID> = []
        var finalizedSegmentOrder: [UUID] = []
    }

    private static let siblingFinalOverrideMargin = 0.08
    private static let duplicateTimeWindow: TimeInterval = 0.8
    private static let maxHistoryCount = 64

    let pair: BilingualPair
    private let hysteresisMargin: Double
    private let lock = OSAllocatedUnfairLock(initialState: State())

    init(pair: BilingualPair = .chineseEnglish) {
        self.pair = pair
        if pair.isDefaultChineseEnglish {
            self.hysteresisMargin = 0.14
        } else if pair.primary.isChinese && pair.secondary.isJapanese {
            self.hysteresisMargin = 0.08
        } else if !LanguageArbiter.usesEastAsianScript(pair.primary)
                    && !LanguageArbiter.usesEastAsianScript(pair.secondary) {
            self.hysteresisMargin = 0.09
        } else {
            self.hysteresisMargin = 0.10
        }
    }

    private func siblingLanguage(for trackLanguage: SpeechLanguage) -> SpeechLanguage {
        pair.counterpart(of: trackLanguage)
    }

    /// Enqueues results in arbitration order and waits for delivery to the main actor.
    func process(
        _ candidate: LanguageArbiter.Candidate,
        onEvent: (@MainActor @Sendable (TranscriptEvent) -> Void)?
    ) async {
        let sanitized = LanguageArbiter.sanitizeASRText(candidate.text, language: candidate.language)
        let cleaned = LanguageArbiter.Candidate(
            language: candidate.language,
            text: sanitized,
            confidence: candidate.confidence,
            isFinal: candidate.isFinal,
            range: candidate.range,
            receivedAt: candidate.receivedAt
        )
        let analyzed = LanguageArbiter.analyze(cleaned, pair: pair, isAlreadySanitized: true)

        await withCheckedContinuation { continuation in
            lock.withLock { state in
                let event: TranscriptEvent?
                if sanitized.isEmpty {
                    event = handleEmpty(cleaned, state: &state)
                } else if cleaned.isFinal {
                    event = handleFinal(analyzed, state: &state)
                } else {
                    event = handleVolatile(analyzed, state: &state)
                }

                guard let event, let onEvent else {
                    continuation.resume()
                    return
                }
                DispatchQueue.main.async {
                    onEvent(event)
                    continuation.resume()
                }
            }
        }
    }

    // MARK: - Internal arbitration logic

    private func handleEmpty(_ candidate: LanguageArbiter.Candidate, state: inout State) -> TranscriptEvent? {
        state.candidates.removeValue(forKey: candidate.language)

        guard candidate.isFinal else { return nil }

        // If the active track finalized with empty text while its sibling has valid active text,
        // promote the sibling instead of dropping the utterance.
        let rivalLanguage = siblingLanguage(for: candidate.language)
        if state.activeLanguage == candidate.language,
           let sibling = state.candidates[rivalLanguage],
           !sibling.candidate.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            state.activeLanguage = sibling.candidate.language
            guard !state.finalizedSegmentIDs.contains(state.currentSegmentID) else { return nil }
            state.emittedCurrentSegment = true
            return TranscriptEvent(
                segmentID: state.currentSegmentID,
                text: sibling.candidate.text,
                isFinal: false,
                language: sibling.detectedLanguage,
                audioRange: LanguageArbiter.audioSeconds(sibling.candidate.range)
            )
        }

        // Only emit an empty final if we already emitted volatile text for this segmentID.
        if state.emittedCurrentSegment && (state.activeLanguage == nil || state.activeLanguage == candidate.language) {
            let segmentID = state.currentSegmentID
            let lang = state.activeLanguage ?? candidate.language
            closeCurrentSegment(
                range: candidate.range,
                tracks: [candidate.language],
                winnerLanguage: lang,
                finalizedAt: candidate.receivedAt,
                state: &state
            )
            return TranscriptEvent(segmentID: segmentID, text: "", isFinal: true, language: lang)
        }

        return nil
    }

    private func handleVolatile(_ analyzed: LanguageArbiter.AnalyzedCandidate, state: inout State) -> TranscriptEvent? {
        let candidate = analyzed.candidate
        // Ignore stale trailing volatile results wholly covered by a recently finalized range.
        if isCoveredTrailingVolatile(candidate, records: state.finalizedRecords) {
            return nil
        }

        // Ignore cumulative unfinalized East-Asian Latin blobs whose time range still begins inside
        // previously finalized Latin speech (prevents zh-CN from hijacking continuous English/European video).
        if isStaleCrossScriptVolatile(analyzed, state: state) {
            state.candidates.removeValue(forKey: candidate.language)
            return nil
        }

        // An incomplete Latin consonant onset can be a false start from the other track.
        let byteCount = candidate.text.utf8.count
        if !state.emittedCurrentSegment, byteCount <= 2,
           analyzed.profile.asciiLatinLetters == byteCount,
           !candidate.text.contains(where: "AEIOUYaeiouy".contains) {
            return nil
        }

        state.candidates[candidate.language] = analyzed

        let activeCandidates = state.candidates.values.filter {
            !$0.candidate.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !activeCandidates.isEmpty else { return nil }

        let meaningfulExists = activeCandidates.contains { $0.isMeaningful }

        // If multiple candidates exist and none is meaningful yet, wait for stronger signal.
        if !meaningfulExists && activeCandidates.count > 1 {
            return nil
        }

        let winner: LanguageArbiter.AnalyzedCandidate
        if let currentActive = state.activeLanguage,
           let activeCand = state.candidates[currentActive],
           !activeCand.candidate.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let rivalLang = siblingLanguage(for: currentActive)
            if let rivalCand = state.candidates[rivalLang],
               !rivalCand.candidate.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               shouldFlip(from: activeCand, to: rivalCand) {
                winner = rivalCand
                state.activeLanguage = rivalCand.candidate.language
            } else {
                // Active track held; only re-emit if the incoming update belongs to the active track.
                guard candidate.language == currentActive else { return nil }
                winner = activeCand
            }
        } else {
            // No locked language yet: pick highest-scoring candidate (tie-break to incoming).
            guard let best = pickBestCandidate(from: activeCandidates, incoming: analyzed) else {
                return nil
            }
            winner = best
            if winner.isMeaningful {
                state.activeLanguage = winner.candidate.language
            }
        }

        guard !state.finalizedSegmentIDs.contains(state.currentSegmentID) else { return nil }
        state.emittedCurrentSegment = true
        return TranscriptEvent(
            segmentID: state.currentSegmentID,
            text: winner.candidate.text,
            isFinal: false,
            language: winner.detectedLanguage,
            audioRange: LanguageArbiter.audioSeconds(winner.candidate.range)
        )
    }

    private func handleFinal(_ analyzed: LanguageArbiter.AnalyzedCandidate, state: inout State) -> TranscriptEvent? {
        let candidate = analyzed.candidate
        if isDuplicateFinal(candidate, records: state.finalizedRecords) {
            state.candidates.removeValue(forKey: candidate.language)
            return nil
        }

        let siblingLang = siblingLanguage(for: candidate.language)
        let sibling = state.candidates[siblingLang].flatMap { cand -> LanguageArbiter.AnalyzedCandidate? in
            let trimmed = cand.candidate.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !isCoveredTrailingVolatile(cand.candidate, records: state.finalizedRecords) else {
                return nil
            }
            return cand
        }

        var winner = analyzed
        var coveredTracks: Set<SpeechLanguage> = [candidate.language]
        var coveredRange = candidate.range

        if let sibling {
            let candScore = analyzed.score
            let sibScore = sibling.score
            // If this final overlaps an already-finalized sibling segment while the sibling track
            // is actively beating it on the trailing audio, drop this lagging final.
            if overlapsPriorSiblingFinal(candidate, records: state.finalizedRecords),
               sibScore > candScore {
                state.candidates.removeValue(forKey: candidate.language)
                return nil
            }
            // If a losing wrong-language track finalizes mid-utterance while a higher-scoring
            // native sibling is still streaming, suppress the premature finalization so
            // the active sibling isn't split mid-sentence and dropped as a duplicate later.
            if sibScore - candScore >= Self.siblingFinalOverrideMargin,
               isPrematureLosingFinal(analyzed, activeSibling: sibling) {
                state.activeLanguage = sibling.candidate.language
                state.candidates.removeValue(forKey: candidate.language)
                return nil
            }
            if sibling.isMeaningful,
               sibScore - candScore >= Self.siblingFinalOverrideMargin {
                winner = sibling
                coveredTracks.insert(sibling.candidate.language)
                coveredRange = mergedRange(candidate.range, sibling.candidate.range)
            }
        } else if LanguageArbiter.usesEastAsianScript(candidate.language),
                  !LanguageArbiter.usesEastAsianScript(siblingLang),
                  analyzed.isPredominantlyLatin,
                  isStaleCrossScriptFinal(candidate, latinTrack: siblingLang, records: state.finalizedRecords) {
            state.candidates.removeValue(forKey: candidate.language)
            return nil
        }

        let segmentID = state.currentSegmentID
        guard !state.finalizedSegmentIDs.contains(segmentID) else { return nil }

        let finalLang = winner.detectedLanguage
        closeCurrentSegment(
            range: coveredRange,
            tracks: coveredTracks,
            winnerLanguage: finalLang,
            finalizedAt: candidate.receivedAt,
            state: &state
        )

        return TranscriptEvent(
            segmentID: segmentID,
            text: winner.candidate.text,
            isFinal: true,
            language: finalLang,
            audioRange: LanguageArbiter.audioSeconds(winner.candidate.range)
        )
    }

    private func closeCurrentSegment(
        range: CMTimeRange,
        tracks: Set<SpeechLanguage>,
        winnerLanguage: SpeechLanguage,
        finalizedAt: TimeInterval,
        state: inout State
    ) {
        let finishedID = state.currentSegmentID
        state.finalizedSegmentIDs.insert(finishedID)
        state.finalizedSegmentOrder.append(finishedID)
        if state.finalizedSegmentOrder.count > Self.maxHistoryCount {
            let evicted = state.finalizedSegmentOrder.removeFirst()
            state.finalizedSegmentIDs.remove(evicted)
        }

        state.finalizedRecords.append(
            FinalizedRecord(
                range: range,
                coveredTracks: tracks,
                winnerLanguage: winnerLanguage,
                finalizedAt: finalizedAt
            )
        )
        if state.finalizedRecords.count > Self.maxHistoryCount {
            state.finalizedRecords.removeFirst()
        }

        state.candidates.removeAll()
        state.activeLanguage = nil
        state.emittedCurrentSegment = false
        state.currentSegmentID = UUID()
    }

    private func shouldFlip(
        from active: LanguageArbiter.AnalyzedCandidate,
        to rival: LanguageArbiter.AnalyzedCandidate
    ) -> Bool {
        let activeLang = active.candidate.language
        let rivalLang = rival.candidate.language
        let activeIsEastAsian = LanguageArbiter.usesEastAsianScript(activeLang)
        let rivalIsEastAsian = LanguageArbiter.usesEastAsianScript(rivalLang)

        // 1. East-Asian ⇄ Latin cross-script safeguards & fast switches
        if !activeIsEastAsian && rivalIsEastAsian && rival.isPredominantlyLatin {
            // Never allow an East-Asian track outputting Latin text to steal focus from an active Latin track.
            return false
        }
        if activeIsEastAsian && !rivalIsEastAsian && active.isPredominantlyLatin {
            if rival.profile.latinLetters >= 3 {
                return true
            }
        }

        let activeScore = active.score
        let rivalScore = rival.score

        // 2. Chinese ⇄ Japanese: immediate fast-flip on Hiragana/Katakana appearance!
        if activeLang.isChinese && rivalLang.isJapanese {
            if rival.profile.kanaCount >= 1,
               rivalScore > activeScore {
                let protectedChineseSentence = active.profile.simplifiedChineseDistinctiveHan >= 3
                    && active.profile.effectiveUnits >= rival.profile.effectiveUnits * 1.6
                    && (rival.candidate.confidence ?? 0.5) < 0.65
                if !protectedChineseSentence {
                    return true
                }
            }
        }

        // 3. Exclusive Hangul fast-flip (zh ⇄ ko & en ⇄ ko)
        if !activeLang.isKorean && rivalLang.isKorean {
            if rival.profile.hangul >= 2,
               rival.detectedLanguage.isKorean,
               rivalScore > activeScore {
                return true
            }
        }
        if activeLang.isKorean && rivalLang.isChinese {
            if rival.profile.hanIdeographs >= 2,
               rival.detectedLanguage.isChinese,
               rivalScore > activeScore {
                return true
            }
        }

        // 4. Latin -> East-Asian fast-flip once clear native characters beat phonetic Latin guesses
        if !activeIsEastAsian && rivalIsEastAsian {
            let rivalNative = LanguageArbiter.nativeScriptUnits(for: rivalLang, in: rival.profile)
            let threshold = rivalLang.isJapanese ? (rival.profile.kanaCount >= 1 ? 2 : 3) : (rivalLang.isKorean ? 2 : 4)
            if rivalNative >= threshold,
               rival.detectedLanguage.matchesTranslationLanguage(rivalLang),
               rivalScore > activeScore {
                return true
            }
        }

        if rivalScore - activeScore >= hysteresisMargin {
            return true
        }
        return false
    }

    private func pickBestCandidate(
        from candidates: [LanguageArbiter.AnalyzedCandidate],
        incoming: LanguageArbiter.AnalyzedCandidate
    ) -> LanguageArbiter.AnalyzedCandidate? {
        candidates.max { lhs, rhs in
            let lScore = lhs.score
            let rScore = rhs.score
            if abs(lScore - rScore) > 1e-6 {
                return lScore < rScore
            }
            return rhs.candidate.language == incoming.candidate.language
                && lhs.candidate.language != incoming.candidate.language
        }
    }

    private func isDuplicateFinal(
        _ candidate: LanguageArbiter.Candidate,
        records: [FinalizedRecord]
    ) -> Bool {
        let siblingLang = siblingLanguage(for: candidate.language)
        let relevant = records.filter {
            $0.coveredTracks.contains(candidate.language)
                || $0.coveredTracks.contains(siblingLang)
        }
        guard !relevant.isEmpty else { return false }

        if hasUsableDuration(candidate.range) {
            let coverage = rangeCoverage(of: candidate.range, by: relevant.filter { hasUsableDuration($0.range) })
            if coverage.coveredRatio >= 0.45 && coverage.uncoveredTailSeconds < 0.65 {
                return true
            }
            for record in relevant where hasUsableDuration(record.range) {
                let inter = candidate.range.intersection(record.range)
                guard inter.isValid, !inter.isEmpty else { continue }
                let overlap = inter.duration.seconds
                let ratioOfCand = overlap / candidate.range.duration.seconds
                let ratioOfRec = overlap / record.range.duration.seconds
                if ratioOfCand >= 0.55 || (ratioOfRec >= 0.65 && candidate.range.end.seconds <= record.range.end.seconds + 0.5) {
                    return true
                }
            }
            if relevant.contains(where: { hasUsableDuration($0.range) }) {
                return false
            }
        }

        return relevant.contains {
            abs(candidate.receivedAt - $0.finalizedAt) <= Self.duplicateTimeWindow
        }
    }

    private func overlapsPriorSiblingFinal(
        _ candidate: LanguageArbiter.Candidate,
        records: [FinalizedRecord]
    ) -> Bool {
        guard hasUsableDuration(candidate.range) else { return false }
        let siblingLang = siblingLanguage(for: candidate.language)
        let siblingRecords = records.filter {
            $0.coveredTracks.contains(siblingLang) && hasUsableDuration($0.range)
        }
        guard !siblingRecords.isEmpty else { return false }
        let coverage = rangeCoverage(of: candidate.range, by: siblingRecords)
        return coverage.coveredRatio >= 0.35
    }

    private func isStaleCrossScriptVolatile(
        _ analyzed: LanguageArbiter.AnalyzedCandidate,
        state: State
    ) -> Bool {
        let candidate = analyzed.candidate
        let siblingLang = siblingLanguage(for: candidate.language)
        guard LanguageArbiter.usesEastAsianScript(candidate.language),
              !LanguageArbiter.usesEastAsianScript(siblingLang),
              analyzed.isPredominantlyLatin else {
            return false
        }

        let latinRecords = state.finalizedRecords.filter {
            $0.winnerLanguage == siblingLang || $0.coveredTracks.contains(siblingLang)
        }
        guard !latinRecords.isEmpty else { return false }

        if hasUsableDuration(candidate.range) {
            let usableLatin = latinRecords.filter { hasUsableDuration($0.range) }
            guard !usableLatin.isEmpty else { return false }
            let candStart = candidate.range.start.seconds
            for rec in usableLatin {
                if candStart < rec.range.end.seconds - 0.15 {
                    let inter = candidate.range.intersection(rec.range)
                    if inter.isValid && !inter.isEmpty && inter.duration.seconds > 0.15 {
                        return true
                    }
                }
            }
            let coverage = rangeCoverage(of: candidate.range, by: usableLatin)
            return coverage.coveredRatio >= 0.30
        }

        if state.activeLanguage == nil && state.candidates[siblingLang] == nil,
           let lastLatin = latinRecords.last,
           candidate.receivedAt >= lastLatin.finalizedAt,
           candidate.receivedAt - lastLatin.finalizedAt <= 0.5 {
            return true
        }
        return false
    }

    private func isPrematureLosingFinal(
        _ analyzed: LanguageArbiter.AnalyzedCandidate,
        activeSibling sibling: LanguageArbiter.AnalyzedCandidate
    ) -> Bool {
        let candLang = analyzed.candidate.language
        let sibLang = sibling.candidate.language
        let candEast = LanguageArbiter.usesEastAsianScript(candLang)
        let sibEast = LanguageArbiter.usesEastAsianScript(sibLang)

        // Latin track finalizing prematurely while native East-Asian sibling is streaming
        if !candEast && sibEast {
            let sibNative = LanguageArbiter.nativeScriptUnits(for: sibLang, in: sibling.profile)
            return sibLang.isKorean ? sibNative >= 2 : (sibLang.isJapanese ? (sibling.profile.kanaCount >= 1 || sibNative >= 3) : sibNative >= 3)
        }
        // East-Asian track finalizing pure Latin prematurely while Latin sibling is streaming
        if candEast && !sibEast {
            return analyzed.isPredominantlyLatin
        }
        // Chinese ⇄ Japanese cross-track premature final suppression
        if candLang.isChinese && sibLang.isJapanese {
            return sibling.profile.kanaCount >= 2
        }
        if candLang.isJapanese && sibLang.isChinese {
            return sibling.profile.simplifiedChineseDistinctiveHan >= 2 && sibling.profile.hanIdeographs >= 4
        }
        // Chinese ⇄ Korean cross-track premature final suppression
        if candLang.isChinese && sibLang.isKorean {
            return sibling.profile.hangul >= 2
        }
        if candLang.isKorean && sibLang.isChinese {
            return sibling.profile.hanIdeographs >= 3
        }
        // Shared-Latin premature final suppression when active native sibling has substantially longer speech
        if !candEast && !sibEast {
            return (sibling.score - analyzed.score >= 0.14)
                && (sibling.profile.latinLetters >= analyzed.profile.latinLetters + 6)
        }
        return false
    }

    private func isStaleCrossScriptFinal(
        _ candidate: LanguageArbiter.Candidate,
        latinTrack: SpeechLanguage,
        records: [FinalizedRecord]
    ) -> Bool {
        guard hasUsableDuration(candidate.range) else { return false }
        let usableLatin = records.filter {
            ($0.winnerLanguage == latinTrack || $0.coveredTracks.contains(latinTrack))
                && hasUsableDuration($0.range)
        }
        guard !usableLatin.isEmpty else { return false }
        let coverage = rangeCoverage(of: candidate.range, by: usableLatin)
        return coverage.coveredRatio >= 0.55
    }

    private func isCoveredTrailingVolatile(
        _ candidate: LanguageArbiter.Candidate,
        records: [FinalizedRecord]
    ) -> Bool {
        guard hasUsableDuration(candidate.range) else { return false }
        let usable = records.filter { hasUsableDuration($0.range) }
        guard !usable.isEmpty else { return false }
        let coverage = rangeCoverage(of: candidate.range, by: usable)
        return coverage.coveredRatio >= 0.70 && coverage.uncoveredTailSeconds < 0.25
    }

    private func rangeCoverage(
        of target: CMTimeRange,
        by records: [FinalizedRecord]
    ) -> (coveredRatio: Double, uncoveredTailSeconds: Double) {
        let tStart = target.start.seconds
        let tEnd = target.end.seconds
        let tDuration = max(tEnd - tStart, 0.001)

        var intervals: [(start: Double, end: Double)] = []
        var maxEndCovered = tStart

        for rec in records {
            let rStart = max(rec.range.start.seconds, tStart)
            let rEnd = min(rec.range.end.seconds, tEnd)
            if rEnd > rStart {
                intervals.append((rStart, rEnd))
                maxEndCovered = max(maxEndCovered, rec.range.end.seconds)
            }
        }

        guard !intervals.isEmpty else {
            return (0.0, tDuration)
        }

        intervals.sort { $0.start < $1.start }
        var covered = 0.0
        var curStart = intervals[0].start
        var curEnd = intervals[0].end
        for item in intervals.dropFirst() {
            if item.start <= curEnd {
                curEnd = max(curEnd, item.end)
            } else {
                covered += curEnd - curStart
                curStart = item.start
                curEnd = item.end
            }
        }
        covered += curEnd - curStart

        let uncoveredTail = max(0.0, tEnd - maxEndCovered)
        return (min(1.0, covered / tDuration), uncoveredTail)
    }

    private func hasUsableDuration(_ range: CMTimeRange) -> Bool {
        range.isValid && !range.isIndefinite && !range.isEmpty && range.duration.seconds > 0.05
    }

    private func mergedRange(_ a: CMTimeRange, _ b: CMTimeRange) -> CMTimeRange {
        guard hasUsableDuration(a) else { return b }
        guard hasUsableDuration(b) else { return a }
        return a.union(b)
    }
}
