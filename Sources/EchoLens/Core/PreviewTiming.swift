import Foundation

/// Coalesces the latest recognition text across burst updates and request spacing.
struct PreviewTiming {
    private var offeredText: String?
    private var readyAt: ContinuousClock.Instant?
    private var burstBeganAt: ContinuousClock.Instant?
    private var lastStartedAt: ContinuousClock.Instant?
    private(set) var lastStartedText: String?

    mutating func offer(_ text: String, at now: ContinuousClock.Instant) {
        guard offeredText != text else { return }
        offeredText = text
        readyAt = now + .milliseconds(120)
        burstBeganAt = text == lastStartedText ? nil : (burstBeganAt ?? now)
    }

    func deadline(spacing: Duration) -> ContinuousClock.Instant? {
        guard let readyAt, offeredText != lastStartedText else { return nil }
        let due = burstBeganAt.map { min(readyAt, $0 + spacing) } ?? readyAt
        return max(due, lastStartedAt.map { $0 + spacing } ?? due)
    }

    mutating func take(at now: ContinuousClock.Instant, spacing: Duration) -> String? {
        guard let text = offeredText, let due = deadline(spacing: spacing), now >= due else { return nil }
        lastStartedText = text
        lastStartedAt = now
        burstBeganAt = nil
        return text
    }

    mutating func invalidateStartedText() {
        lastStartedText = nil
    }

    static func canRevealPartial(_ text: String, over current: String?) -> Bool {
        guard let current, current.count >= 8 else { return true }
        return text.count >= (current.count * 2) / 3
    }

    static func matchesCommittedClause(_ clause: String, preview: String) -> Bool {
        if clause == preview { return true }
        guard clause.last == "." || clause.last == "。", preview.last?.isPunctuation == false else { return false }
        return clause.dropLast() == preview[...]
    }

    static func startsCondition(_ text: String, language: SpeechLanguage) -> Bool {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if language.isChinese {
            return ["如果", "假如", "要是", "除非", "只要", "倘若"].contains { input.hasPrefix($0) }
        }
        if language.isEnglish {
            let lower = input.lowercased()
            return ["if ", "unless ", "only if ", "provided that ", "as long as "].contains { lower.hasPrefix($0) }
        }
        return false
    }

    static func covers(_ text: String, prefix: String, language: SpeechLanguage) -> Bool {
        guard text.hasPrefix(prefix) else { return false }
        let continuation = text.dropFirst(prefix.count)
        guard let last = prefix.last, let next = continuation.first else { return true }
        if last.isNumber {
            if next.isNumber || next == "%" || next == "％" { return false }
            if ".,:，．：".contains(next), continuation.dropFirst().first?.isNumber == true { return false }
        }
        guard last.isLetter || last.isNumber else { return true }
        if language.usesUnspacedWords, !(last.isASCII && next.isASCII) { return true }
        return !next.isLetter && !next.isNumber && next != "'" && next != "’" && next != "-"
    }
}
