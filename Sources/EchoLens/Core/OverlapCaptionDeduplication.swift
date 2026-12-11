import Foundation

enum OverlapCaptionDeduplication {
    struct Line: Sendable {
        let text: String
        let language: SpeechLanguage
        let audioRange: Range<Double>
    }

    private struct Word {
        let key: String
        let range: Range<String.Index>
    }

    private static let clausePunctuation: Set<Character> = [
        ".", "。", "?", "？", "!", "！", ",", "，", ";", "；", ":", "：", "\n", "\r"
    ]
    private static let closingQuotes: Set<Character> = ["\"", "'", "’", "”", ")", "）", "」", "』", "]"]
    private static let englishJoiners: Set<String> = ["and", "but", "or", "then", "while", "however", "also", "so"]
    private static let optionalWords: Set<String> = ["a", "an", "the", "um", "uh"]
    private static let weekdays: Set<String> = [
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday"
    ]

    static func newText(for candidate: Line, comparedTo existing: [Line]) -> String? {
        let text = candidate.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard valid(candidate.audioRange), text.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        let nearby = existing.filter {
            near($0.audioRange, candidate.audioRange) && $0.language.languageCode == candidate.language.languageCode
        }.sorted { $0.audioRange.lowerBound < $1.audioRange.lowerBound }
        guard !nearby.isEmpty else { return text }
        let candidateKey = words(in: text[...]).map(\.key)

        var known = Set<[String]>()
        var previous: (words: [String], end: Double)?
        for line in nearby {
            let full = words(in: line.text[...]).map(\.key)
            if full == candidateKey { return nil }
            if !full.isEmpty {
                known.insert(full)
                if let previous, (-0.08...0.4).contains(line.audioRange.lowerBound - previous.end) {
                    let joined = previous.words + full
                    if joined == candidateKey { return nil }
                    known.insert(joined)
                }
                previous = (full, line.audioRange.upperBound)
            }
            for clause in clauses(in: line.text) {
                let key = words(in: clause).map(\.key)
                if !key.isEmpty { known.insert(key) }
            }
        }
        guard !known.isEmpty else { return text }
        let equivalent = candidate.language.isEnglish ? Set(known.compactMap(equivalenceKey)) : []
        if let key = equivalenceKey(candidateKey), equivalent.contains(key) { return nil }

        var changed = false
        var removed = Set<[String]>()
        let recovered = clauses(in: text).compactMap { clause -> String? in
            let terms = words(in: clause)
            let key = terms.map(\.key)
            guard !key.isEmpty else { return nil }
            let matched = known.contains(key) || equivalenceKey(key).map(equivalent.contains) == true
            if matched, removed.insert(key).inserted {
                changed = true
                return nil
            }
            if candidate.language.isEnglish, let trimmed = independentRemainder(in: clause, words: terms, known: known) {
                changed = true
                return trimmed
            }
            return clause.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if !changed { return text }
        guard !recovered.isEmpty else { return nil }
        return recovered.joined(separator: candidate.language.usesUnspacedWords ? "" : " ")
    }

    private static func equivalenceKey(_ words: [String]) -> [String]? {
        let meaningful = words.enumerated().compactMap { index, word -> String? in
            if optionalWords.contains(word) { return nil }
            if word == "on", index + 1 < words.count, weekdays.contains(words[index + 1]) { return nil }
            return word
        }
        return meaningful.count >= 5 ? meaningful : nil
    }

    private static func valid(_ range: Range<Double>) -> Bool {
        range.lowerBound.isFinite && range.upperBound.isFinite && !range.isEmpty
    }

    private static func near(_ lhs: Range<Double>, _ rhs: Range<Double>) -> Bool {
        guard valid(lhs), valid(rhs) else { return false }
        let overlap = min(lhs.upperBound, rhs.upperBound) - max(lhs.lowerBound, rhs.lowerBound)
        let shorter = min(lhs.upperBound - lhs.lowerBound, rhs.upperBound - rhs.lowerBound)
        if overlap >= min(0.18, shorter * 0.4) { return true }
        return overlap >= -0.06 && abs(lhs.lowerBound - rhs.lowerBound) <= 0.3 && abs(lhs.upperBound - rhs.upperBound) <= 0.5
    }

    private static func clauses(in text: String) -> [Substring] {
        var clauses: [Substring] = []
        var start = text.startIndex
        var afterBoundary = false
        for index in text.indices {
            let character = text[index]
            let boundary = character.isNewline || clausePunctuation.contains(character)
            if afterBoundary, !boundary, !closingQuotes.contains(character) {
                clauses.append(text[start..<index])
                start = index
                afterBoundary = false
            }
            guard boundary else { continue }
            if (character == "." || character == ","), index > text.startIndex,
               text.index(after: index) < text.endIndex,
               text[text.index(before: index)].isNumber, text[text.index(after: index)].isNumber { continue }
            afterBoundary = true
        }
        if start < text.endIndex { clauses.append(text[start...]) }
        return clauses
    }

    private static func words(in text: Substring) -> [Word] {
        var terms: [Word] = []
        var start: String.Index?
        func word(start: String.Index, end: String.Index) -> Word {
            let range = start..<end
            let key = text[range].folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
                .replacingOccurrences(of: "’", with: "'")
            return Word(key: key, range: range)
        }
        for index in text.indices {
            let character = text[index]
            let next = text.index(after: index)
            let apostrophe = (character == "'" || character == "’") && start != nil && next < text.endIndex && text[next].isLetter
            let decimal = (character == "." || character == ",") && index > text.startIndex && next < text.endIndex &&
                text[text.index(before: index)].isNumber && text[next].isNumber
            if character.isLetter || character.isNumber || apostrophe || decimal {
                if start == nil { start = index }
            } else if let beginning = start {
                terms.append(word(start: beginning, end: index))
                start = nil
            }
        }
        if let start { terms.append(word(start: start, end: text.endIndex)) }
        return terms
    }

    private static func independentRemainder(in clause: Substring, words: [Word], known: Set<[String]>) -> String? {
        guard words.count >= 6 else { return nil }
        let keys = words.map(\.key)
        var first = 0
        var last = words.count

        for boundary in 3...words.count - 3 where englishJoiners.contains(keys[boundary]) {
            if known.contains(Array(keys[..<boundary])) { first = boundary }
        }
        if first + 3 <= keys.count - 4 {
            for boundary in first + 3...keys.count - 4 where englishJoiners.contains(keys[boundary]) {
                if known.contains(Array(keys[(boundary + 1)...])) {
                    last = boundary
                    break
                }
            }
        }
        guard first > 0 || last < words.count else { return nil }
        let start = first == 0 ? clause.startIndex : words[first].range.lowerBound
        let end = last == words.count ? clause.endIndex : words[last].range.lowerBound
        return clause[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
