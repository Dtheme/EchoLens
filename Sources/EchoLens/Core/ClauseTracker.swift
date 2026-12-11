import Foundation

/// Tracks an active volatile recognition segment and splits out **committed clauses**
/// (via punctuation boundaries or prefix stability across consecutive updates) so
/// simultaneous translation can translate long utterances incrementally without waiting
/// for `isFinal`.
struct ClauseTracker: Sendable {
    struct Update: Equatable, Sendable {
        /// Clauses that are newly committed on this update, each paired with its stable index (0, 1, 2, ...).
        let newlyCommitted: [(index: Int, text: String)]
        /// All committed clauses so far, in order.
        let committed: [String]
        /// Remaining uncommitted trailing text (trimmed).
        let tail: String
        /// True when the recognizer revised an earlier already-committed prefix (caller should drop old cache).
        let didReset: Bool

        static func == (lhs: Update, rhs: Update) -> Bool {
            lhs.committed == rhs.committed
                && lhs.tail == rhs.tail
                && lhs.didReset == rhs.didReset
                && lhs.newlyCommitted.count == rhs.newlyCommitted.count
                && zip(lhs.newlyCommitted, rhs.newlyCommitted).allSatisfy { $0.index == $1.index && $0.text == $1.text }
        }
    }

    let segmentID: UUID
    let language: SpeechLanguage

    private var committed: [String] = []
    private var lastRemainder: String = ""
    private var stableCandidate: (text: String, since: ContinuousClock.Instant)?
    private static let stabilityInterval: Duration = .milliseconds(120)

    init(segmentID: UUID, language: SpeechLanguage) {
        self.segmentID = segmentID
        self.language = language
    }

    /// Feed the latest volatile text for this segment.
    mutating func update(with fullText: String, at now: ContinuousClock.Instant = .now) -> Update {
        let normalized = Self.normalizeWhitespace(fullText)
        var didReset = false

        var cursor = normalized.startIndex
        if !committed.isEmpty {
            for clause in committed {
                guard let next = Self.consumePrefix(clause, from: normalized, startingAt: cursor),
                      Self.remainsClauseBoundary(in: normalized, endingAt: next, language: language) else {
                    didReset = true
                    break
                }
                cursor = next
            }
            if didReset {
                committed.removeAll()
                resetStability()
                cursor = normalized.startIndex
            }
        }

        var remainder = String(normalized[cursor...]).trimmingCharacters(in: .whitespacesAndNewlines)
        var newlyCommitted: [(index: Int, text: String)] = []

        // Rule A: Punctuation boundaries
        let punctuated = Self.extractPunctuatedClauses(from: remainder, language: language)
        if !punctuated.clauses.isEmpty {
            for clause in punctuated.clauses {
                let idx = committed.count
                committed.append(clause)
                newlyCommitted.append((index: idx, text: clause))
            }
            remainder = punctuated.remainder
            resetStability()
            lastRemainder = remainder
            return Update(
                newlyCommitted: newlyCommitted,
                committed: committed,
                tail: remainder,
                didReset: didReset
            )
        }

        // Rule B: Stable-prefix fallback for long punctuation-free monologues
        if let committedPrefix = evaluateStablePrefix(for: remainder, at: now) {
            let idx = committed.count
            committed.append(committedPrefix.clause)
            newlyCommitted.append((index: idx, text: committedPrefix.clause))
            remainder = committedPrefix.remainder
            resetStability()
        }
        lastRemainder = remainder

        return Update(
            newlyCommitted: newlyCommitted,
            committed: committed,
            tail: remainder,
            didReset: didReset
        )
    }

    /// Stitch consecutive translated clauses, adding the tail once every committed clause is available.
    static func stitch(clauses: [Int: String], count: Int, tail: String?, targetLanguage: SpeechLanguage) -> String {
        var parts: [String] = []
        let safeCount = max(0, count)
        parts.reserveCapacity(safeCount + 1)
        for i in 0..<safeCount {
            guard let text = clauses[i]?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { break }
            parts.append(text)
        }
        if parts.count == safeCount,
           let tailText = tail?.trimmingCharacters(in: .whitespacesAndNewlines), !tailText.isEmpty {
            parts.append(tailText)
        }
        guard !parts.isEmpty else { return "" }

        var output = ""
        for rawPart in parts {
            let part = collapseSpaces(rawPart)
            guard !part.isEmpty else { continue }
            if output.isEmpty {
                output = part
                continue
            }
            if !targetLanguage.usesUnspacedWords {
                while output.last?.isWhitespace == true {
                    output.removeLast()
                }
                let trimmedPart = String(part.drop(while: { $0.isWhitespace }))
                guard !trimmedPart.isEmpty else { continue }
                if let first = trimmedPart.first, englishNoLeadingSpacePunctuation.contains(first) {
                    output += trimmedPart
                } else {
                    output += " " + trimmedPart
                }
            } else {
                if let last = output.last, let first = part.first,
                   isASCIIAlphanumeric(last) && isASCIIAlphanumeric(first) {
                    output += " " + part
                } else {
                    output += part
                }
            }
        }
        return output
    }

    // MARK: - Private state helpers

    private mutating func resetStability() {
        lastRemainder = ""
        stableCandidate = nil
    }

    private mutating func evaluateStablePrefix(
        for remainder: String, at now: ContinuousClock.Instant
    ) -> (clause: String, remainder: String)? {
        let common = Self.snappedCommonPrefix(between: lastRemainder, and: remainder, language: language)
        guard !common.isEmpty else {
            stableCandidate = nil
            return nil
        }

        if let candidate = stableCandidate,
           Self.consumePrefix(candidate.text, from: common, startingAt: common.startIndex) != nil,
           let afterStable = Self.consumePrefix(candidate.text, from: remainder, startingAt: remainder.startIndex) {
            let tailAfterStable = String(remainder[afterStable...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.hasEnoughTrailingContext(tailAfterStable, language: language) {
                guard candidate.since.duration(to: now) >= Self.stabilityInterval else { return nil }
                return (clause: candidate.text, remainder: tailAfterStable)
            }
        }

        // Otherwise start tracking a new candidate prefix trimmed to leave trailing lookahead context.
        if let candidate = Self.trimmedPrefixLeavingLookahead(from: common, fullRemainder: remainder, language: language),
           Self.meetsStableThreshold(candidate, language: language) {
            stableCandidate = (text: candidate, since: now)
        } else {
            stableCandidate = nil
        }
        return nil
    }

    // MARK: - Rule A helpers

    private static let clauseBoundaryPunctuation: Set<Character> = [
        "，", "。", "？", "！", "；", "：",
        ",", ".", "?", "!", ";", ":"
    ]
    private static let spanishOpeningPunctuation: Set<Character> = ["¿", "¡"]
    private static let terminalPunctuation: Set<Character> = ["。", "？", "！", ".", "?", "!"]
    private static let englishAbbreviations: Set<String> = [
        "dr.", "mr.", "mrs.", "ms.", "prof.", "sr.", "jr.", "st.", "vs.", "etc.",
        "e.g.", "i.e.", "u.s.", "u.k.", "u.s.a.", "a.m.", "p.m.", "no.", "inc.", "ltd.", "co.", "fig.",
        "mme.", "mlle.", "z.b.", "d.h.", "u.a.", "bzw.", "sra.", "srta.", "dra.", "ud.", "uds.", "p.ej."
    ]
    private static let englishNoLeadingSpacePunctuation: Set<Character> = [
        ",", ".", "?", "!", ";", ":", ")", "]", "”", "’", "'", "%", "，", "。", "？", "！", "；", "：", "、"
    ]

    private static func isClauseBoundary(_ ch: Character, language: SpeechLanguage) -> Bool {
        if clauseBoundaryPunctuation.contains(ch) { return true }
        if ch == "、" && language.isJapanese { return true }
        return false
    }

    private static func extractPunctuatedClauses(
        from text: String,
        language: SpeechLanguage
    ) -> (clauses: [String], remainder: String) {
        var clauses: [String] = []
        var clauseStart = text.startIndex
        var idx = text.startIndex

        while idx < text.endIndex {
            let ch = text[idx]

            // Spanish inverted opening marks (¿ / ¡) begin a new question/exclamation clause;
            // commit any substantive preceding unpunctuated clause while keeping ¿ / ¡ attached to the new clause.
            if spanishOpeningPunctuation.contains(ch), idx > clauseStart {
                let preceding = String(text[clauseStart..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !preceding.isEmpty, meetsPunctuationMinimum(preceding, language: language, isTerminal: false) {
                    clauses.append(preceding)
                    clauseStart = idx
                }
                idx = text.index(after: idx)
                continue
            }

            guard isClauseBoundary(ch, language: language) else {
                idx = text.index(after: idx)
                continue
            }

            if shouldIgnoreBoundary(at: idx, in: text) {
                idx = text.index(after: idx)
                continue
            }

            // Consume any immediately following consecutive clause punctuation (e.g. "...", "?!", "！！")
            // while still checking the terminal character class of the run.
            var runEnd = text.index(after: idx)
            var isTerminal = terminalPunctuation.contains(ch)
            while runEnd < text.endIndex, isClauseBoundary(text[runEnd], language: language) {
                if terminalPunctuation.contains(text[runEnd]) {
                    isTerminal = true
                }
                runEnd = text.index(after: runEnd)
            }

            let candidate = String(text[clauseStart..<runEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            if meetsPunctuationMinimum(candidate, language: language, isTerminal: isTerminal) {
                clauses.append(candidate)
                clauseStart = runEnd
            }
            idx = runEnd
        }

        let remainder = String(text[clauseStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
        return (clauses, remainder)
    }

    private static func shouldIgnoreBoundary(at idx: String.Index, in text: String) -> Bool {
        let ch = text[idx]
        guard ch == "." || ch == "," || ch == ":" else { return false }

        let nextIdx = text.index(after: idx)
        let prevChar: Character? = idx > text.startIndex ? text[text.index(before: idx)] : nil
        let nextChar: Character? = nextIdx < text.endIndex ? text[nextIdx] : nil

        // Decimal numbers (3.14), grouped numbers (1,000), or times (10:30).
        if let p = prevChar, let n = nextChar, p.isASCII && p.isNumber, n.isASCII && n.isNumber {
            return true
        }

        guard ch == "." else { return false }

        // Dotted acronyms/abbreviations without trailing space before next letter (e.g. first dot of "e.g.", "U.S.").
        if let p = prevChar, let n = nextChar, p.isASCII && p.isLetter, n.isASCII && n.isLetter {
            return true
        }

        // Known abbreviations ending at this period (e.g. "Dr.", "Mr.", "e.g.", "i.e.", "U.S.").
        let token = trailingDotToken(endingAt: idx, in: text).lowercased()
        if englishAbbreviations.contains(token) {
            return true
        }

        return false
    }

    private static func remainsClauseBoundary(
        in text: String, endingAt end: String.Index, language: SpeechLanguage
    ) -> Bool {
        guard end < text.endIndex else { return true }
        let last = text.index(before: end)
        if shouldIgnoreBoundary(at: last, in: text) { return false }
        guard !language.usesUnspacedWords, text[last].isLetter || text[last].isNumber else { return true }
        let next = text[end]
        return !next.isLetter && !next.isNumber && next != "'" && next != "’" && next != "-"
    }

    private static func trailingDotToken(endingAt dotIdx: String.Index, in text: String) -> String {
        var start = dotIdx
        while start > text.startIndex {
            let prev = text.index(before: start)
            let c = text[prev]
            if c.isLetter || c == "." {
                start = prev
            } else {
                break
            }
        }
        return String(text[start...dotIdx])
    }

    private static func meetsPunctuationMinimum(
        _ clause: String,
        language: SpeechLanguage,
        isTerminal: Bool
    ) -> Bool {
        if language.usesUnspacedWords {
            let count = clause.filter { !$0.isWhitespace && !$0.isNewline && !$0.isPunctuation }.count
            return count >= 4
        } else if language.isKorean {
            // A Hangul syllable carries roughly one hanzi of meaning, so thresholds track the CJK rule above
            // (one slightly longer word, e.g. a 5-syllable greeting, is enough to stand alone before a comma).
            let letterCount = clause.filter { $0.isLetter || $0.isNumber }.count
            let eojeols = englishWordCount(clause)
            if isTerminal { return eojeols >= 2 || letterCount >= 4 }
            return letterCount >= 5 || (eojeols >= 2 && letterCount >= 4)
        } else {
            let nonWhitespaceCount = clause.filter { !$0.isWhitespace && !$0.isNewline }.count
            let words = englishWordCount(clause)
            if isTerminal && words >= 2 { return true }
            return words >= 3 || nonWhitespaceCount >= 12
        }
    }

    // MARK: - Rule B helpers

    private static func snappedCommonPrefix(
        between a: String,
        and b: String,
        language: SpeechLanguage
    ) -> String {
        var aIdx = a.startIndex
        var bIdx = b.startIndex
        while aIdx < a.endIndex, bIdx < b.endIndex, a[aIdx] == b[bIdx] {
            aIdx = a.index(after: aIdx)
            bIdx = b.index(after: bIdx)
        }
        guard bIdx > b.startIndex else { return "" }

        var endIdx = bIdx
        if !language.usesUnspacedWords {
            // Never split inside an English word: boundary must be end-of-string or followed by whitespace.
            if endIdx < b.endIndex && !b[endIdx].isWhitespace {
                while endIdx > b.startIndex {
                    let prev = b.index(before: endIdx)
                    if b[prev].isWhitespace {
                        endIdx = prev
                        break
                    }
                    endIdx = prev
                }
            }
        } else {
            // Prefer not cutting inside an ASCII alphanumeric token.
            if endIdx < b.endIndex, isASCIIAlphanumeric(b[endIdx]) {
                while endIdx > b.startIndex {
                    let prev = b.index(before: endIdx)
                    if isASCIIAlphanumeric(b[prev]) {
                        endIdx = prev
                    } else {
                        break
                    }
                }
            }
        }

        return String(b[..<endIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func trimmedPrefixLeavingLookahead(
        from common: String,
        fullRemainder: String,
        language: SpeechLanguage
    ) -> String? {
        guard !common.isEmpty else { return nil }
        var candidate = common
        while !candidate.isEmpty {
            if let afterCandidate = consumePrefix(candidate, from: fullRemainder, startingAt: fullRemainder.startIndex) {
                let tail = String(fullRemainder[afterCandidate...]).trimmingCharacters(in: .whitespacesAndNewlines)
                if hasEnoughTrailingContext(tail, language: language) {
                    return candidate
                }
            }
            guard let steppedBack = stepBackOneBoundary(candidate, language: language) else {
                return nil
            }
            candidate = steppedBack
        }
        return nil
    }

    private static func stepBackOneBoundary(_ s: String, language: SpeechLanguage) -> String? {
        guard !s.isEmpty else { return nil }
        if !language.usesUnspacedWords {
            var idx = s.endIndex
            while idx > s.startIndex {
                let prev = s.index(before: idx)
                if s[prev].isWhitespace {
                    let trimmed = String(s[..<prev]).trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                }
                idx = prev
            }
            return nil
        } else {
            var idx = s.index(before: s.endIndex)
            // If stepping back lands inside an ASCII token, step back past the whole ASCII token.
            while idx > s.startIndex && isASCIIAlphanumeric(s[idx]) {
                let prev = s.index(before: idx)
                if !isASCIIAlphanumeric(s[prev]) { break }
                idx = prev
            }
            let trimmed = String(s[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    private static func meetsStableThreshold(_ text: String, language: SpeechLanguage) -> Bool {
        if language.usesUnspacedWords {
            return text.filter { !$0.isWhitespace && !$0.isNewline }.count >= 14
        } else if language.isKorean {
            return englishWordCount(text) >= 5 || text.filter { $0.isLetter }.count >= 14
        } else {
            return englishWordCount(text) >= 8
        }
    }

    private static func hasEnoughTrailingContext(_ tail: String, language: SpeechLanguage) -> Bool {
        if language.usesUnspacedWords {
            let cjkCount = tail.filter { isCJKCharacter($0) }.count
            if cjkCount >= 2 { return true }
            return tail.filter { !$0.isWhitespace && !$0.isNewline }.count >= 2
        } else {
            return englishWordCount(tail) >= 2
        }
    }

    // MARK: - String & character utilities

    private static func normalizeWhitespace(_ text: String) -> String {
        collapseSpaces(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func collapseSpaces(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        var lastWasSpace = false
        for ch in text {
            if ch.isWhitespace || ch.isNewline {
                if !lastWasSpace && !result.isEmpty {
                    result.append(" ")
                    lastWasSpace = true
                }
            } else {
                result.append(ch)
                lastWasSpace = false
            }
        }
        if result.last == " " { result.removeLast() }
        return result
    }

    /// Matches `prefix` against `text` from `start`, tolerating minor whitespace differences
    /// except where collapsing/inserting a space would merge or split ASCII words.
    private static func consumePrefix(
        _ prefix: String,
        from text: String,
        startingAt start: String.Index
    ) -> String.Index? {
        var pIdx = prefix.startIndex
        var tIdx = start
        while tIdx < text.endIndex, text[tIdx].isWhitespace {
            tIdx = text.index(after: tIdx)
        }
        var lastMatched: Character?

        while pIdx < prefix.endIndex {
            let pChar = prefix[pIdx]
            if pChar.isWhitespace {
                while pIdx < prefix.endIndex, prefix[pIdx].isWhitespace {
                    pIdx = prefix.index(after: pIdx)
                }
                if tIdx < text.endIndex, text[tIdx].isWhitespace {
                    while tIdx < text.endIndex, text[tIdx].isWhitespace {
                        tIdx = text.index(after: tIdx)
                    }
                } else if let prev = lastMatched, tIdx < text.endIndex,
                          isASCIIAlphanumeric(prev) && isASCIIAlphanumeric(text[tIdx]) {
                    return nil
                }
                continue
            }

            if tIdx < text.endIndex, text[tIdx].isWhitespace {
                var lookahead = tIdx
                while lookahead < text.endIndex, text[lookahead].isWhitespace {
                    lookahead = text.index(after: lookahead)
                }
                if let prev = lastMatched, lookahead < text.endIndex,
                   isASCIIAlphanumeric(prev) && isASCIIAlphanumeric(text[lookahead]) {
                    return nil
                }
                tIdx = lookahead
            }

            guard tIdx < text.endIndex, text[tIdx] == pChar else {
                return nil
            }
            lastMatched = pChar
            pIdx = prefix.index(after: pIdx)
            tIdx = text.index(after: tIdx)
        }

        if let lastMatched, tIdx < text.endIndex,
           isASCIIAlphanumeric(lastMatched) && isASCIIAlphanumeric(text[tIdx]) {
            return nil
        }
        return tIdx
    }

    private static func englishWordCount(_ text: String) -> Int {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
            .filter { token in token.contains(where: { $0.isLetter || $0.isNumber }) }
            .count
    }

    private static func isASCIIAlphanumeric(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber)
    }

    private static func isCJKCharacter(_ ch: Character) -> Bool {
        ch.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0x20000...0x2A6DF, 0xF900...0xFAFF,
                 0x3040...0x309F, 0x30A0...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F:
                return true
            default:
                return false
            }
        }
    }
}
