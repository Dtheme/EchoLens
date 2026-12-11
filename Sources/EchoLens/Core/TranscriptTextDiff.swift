enum TranscriptTextDiff {
    struct Run: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case unchanged, removed, inserted }

        let kind: Kind
        let text: String
    }

    private struct Match {
        let original: Int
        let revised: Int
        let count: Int
    }

    static func runs(from original: String, to revised: String) -> [Run] {
        let original = tokens(in: original)
        let revised = tokens(in: revised)
        let sharedLength = min(original.count, revised.count)
        var prefix = 0
        while prefix < sharedLength, original[prefix].utf8.elementsEqual(revised[prefix].utf8) {
            prefix += 1
        }
        var suffix = 0
        while suffix < sharedLength - prefix,
              original[original.count - suffix - 1].utf8.elementsEqual(revised[revised.count - suffix - 1].utf8) {
            suffix += 1
        }

        let originalMiddle = original[prefix..<(original.count - suffix)]
        let revisedMiddle = revised[prefix..<(revised.count - suffix)]
        let matches = middleMatches(originalMiddle, revisedMiddle) ?? anchorMatches(originalMiddle, revisedMiddle)
        var runs: [Run] = []
        func append(_ kind: Run.Kind, _ text: ArraySlice<Substring>) {
            guard !text.isEmpty else { return }
            if runs.last?.kind == kind, let previous = runs.popLast() {
                runs.append(Run(kind: kind, text: previous.text + text.joined()))
            } else {
                runs.append(Run(kind: kind, text: text.joined()))
            }
        }

        append(.unchanged, original[..<prefix])
        var originalStart = prefix
        var revisedStart = prefix
        for match in matches {
            let originalMatch = prefix + match.original
            let revisedMatch = prefix + match.revised
            append(.removed, original[originalStart..<originalMatch])
            append(.inserted, revised[revisedStart..<revisedMatch])
            originalStart = originalMatch + match.count
            revisedStart = revisedMatch + match.count
            append(.unchanged, original[originalMatch..<originalStart])
        }
        append(.removed, original[originalStart..<originalMiddle.endIndex])
        append(.inserted, revised[revisedStart..<revisedMiddle.endIndex])
        append(.unchanged, original[originalMiddle.endIndex...])
        return runs
    }

    private static func tokens(in text: String) -> [Substring] {
        var tokens: [Substring] = []
        var index = text.startIndex
        while index < text.endIndex {
            let start = index
            text.formIndex(after: &index)
            if text[start].isCased {
                while index < text.endIndex, text[index].isCased { text.formIndex(after: &index) }
            }
            tokens.append(text[start..<index])
        }
        return tokens
    }

    private static func middleMatches(_ original: ArraySlice<Substring>, _ revised: ArraySlice<Substring>) -> [Match]? {
        guard !original.isEmpty, !revised.isEmpty else { return [] }
        let editLimit = min(192, original.count + revised.count)
        guard abs(original.count - revised.count) <= editLimit else { return nil }

        // Bound Myers' edit search before falling back to whole sentences and lines.
        let center = editLimit + 1
        var frontier = Array(repeating: 0, count: 2 * editLimit + 3)
        var trace: [[Int]] = []
        var scanBudget = 32_768 + 16 * max(original.count, revised.count)

        for edits in 0...editLimit {
            for diagonal in stride(from: -edits, through: edits, by: 2) {
                let prior = previousDiagonal(diagonal, edits: edits, frontier: frontier, center: center)
                var left = frontier[center + prior] + (prior < diagonal ? 1 : 0)
                var right = left - diagonal
                while left < original.count, right < revised.count,
                      original[original.startIndex + left].utf8.elementsEqual(revised[revised.startIndex + right].utf8) {
                    left += 1
                    right += 1
                    scanBudget -= 1
                    if scanBudget == 0 { return nil }
                }
                if left == original.count, right == revised.count {
                    return traceMatches(trace, center: center, originalEnd: left, revisedEnd: right)
                }
                frontier[center + diagonal] = left
            }
            trace.append(frontier)
        }
        return nil
    }

    private static func previousDiagonal(_ diagonal: Int, edits: Int, frontier: [Int], center: Int) -> Int {
        if diagonal == -edits || (diagonal != edits && frontier[center + diagonal - 1] < frontier[center + diagonal + 1]) {
            return diagonal + 1
        }
        return diagonal - 1
    }

    private static func traceMatches(_ trace: [[Int]], center: Int, originalEnd: Int, revisedEnd: Int) -> [Match] {
        var matches: [Match] = []
        var original = originalEnd
        var revised = revisedEnd
        for (index, frontier) in trace.enumerated().reversed() {
            let diagonal = original - revised
            let prior = previousDiagonal(diagonal, edits: index + 1, frontier: frontier, center: center)
            let previousOriginal = frontier[center + prior]
            let previousRevised = previousOriginal - prior
            let inserted = prior > diagonal
            let matchOriginal = previousOriginal + (inserted ? 0 : 1)
            let matchRevised = previousRevised + (inserted ? 1 : 0)
            let count = original - matchOriginal
            if count > 0 {
                matches.append(Match(original: matchOriginal, revised: matchRevised, count: count))
            }
            original = previousOriginal
            revised = previousRevised
        }
        return matches.reversed()
    }

    private static func anchorMatches(_ original: ArraySlice<Substring>, _ revised: ArraySlice<Substring>) -> [Match] {
        var originalAnchors: [[UInt8]: Range<Int>] = [:]
        var repeatedAnchors: Set<[UInt8]> = []
        for range in anchorRanges(original) {
            let text = Array(original[range].joined().utf8)
            if originalAnchors.updateValue(range, forKey: text) != nil { repeatedAnchors.insert(text) }
        }

        var matches: [Match] = []
        var originalEnd = original.startIndex
        for range in anchorRanges(revised) {
            let text = Array(revised[range].joined().utf8)
            guard !repeatedAnchors.contains(text), let source = originalAnchors[text], source.lowerBound >= originalEnd else {
                continue
            }
            let left = source.lowerBound - original.startIndex
            let right = range.lowerBound - revised.startIndex
            if let last = matches.last, last.original + last.count == left, last.revised + last.count == right {
                matches[matches.count - 1] = Match(original: last.original, revised: last.revised, count: last.count + range.count)
            } else {
                guard matches.count < 128 else { break }
                matches.append(Match(original: left, revised: right, count: range.count))
            }
            originalEnd = source.upperBound
        }
        return matches
    }

    private static func anchorRanges(_ text: ArraySlice<Substring>) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        var start = text.startIndex
        var index = start
        while index < text.endIndex {
            let token = text[index]
            index += 1
            let endsSentence = ["。", "！", "？", "!", "?"].contains(token) ||
                (token == "." && (index == text.endIndex || text[index].first?.isWhitespace == true))
            if token.first?.isNewline == true || endsSentence || index == text.endIndex {
                while index < text.endIndex, text[index].first?.isWhitespace == true { index += 1 }
                if index - start >= 2 { ranges.append(start..<index) }
                if ranges.count == 4096 { break }
                start = index
            }
        }
        return ranges
    }
}
