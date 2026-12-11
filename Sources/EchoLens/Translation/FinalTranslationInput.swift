import Foundation

struct FinalTranslationInput: Equatable, Sendable {
    let text: String
    let from: SpeechLanguage
    let to: SpeechLanguage
    let context: [TranslationContextLine]
    let options: TranslationOptions
    let streaming: Bool

    static func isPrefetchCandidate(_ text: String) -> Bool {
        guard let last = text.last, "。.!?！？".contains(last), !text.hasSuffix("...") else { return false }
        return text.dropLast().contains { $0.isLetter || $0.isNumber }
    }

    func translate(with translator: Translator, onPartial: @escaping @Sendable (String) -> Void) async throws -> String {
        if streaming {
            return try await translator.translateStream(text, from: from, to: to, context: context,
                                                        options: options, onPartial: onPartial)
        }
        return try await translator.translate(text, from: from, to: to, context: context, options: options)
    }
}

struct FinalPrefetchTiming {
    private var heardAudio = false
    private var quietSince: ContinuousClock.Instant?
    private var lastSampleAt: ContinuousClock.Instant?

    static func hasEnoughContext(_ text: String) -> Bool {
        guard PreviewTiming.startsCondition(text, language: .chinese) else { return true }
        return ["，", ",", "就", "则", "那么", "否则", "才"].contains { marker in
            guard let boundary = text.range(of: marker)?.upperBound else { return false }
            return text[boundary...].filter(\.isLetter).prefix(2).count == 2
        }
    }

    static func insertsInteriorComma(in text: String, after previous: String) -> Bool {
        guard text.contains("，") || text.contains(",") else { return false }

        func splitCommas(_ draft: String) -> (characters: [Character], commas: Set<Int>) {
            var characters: [Character] = []
            var commas: Set<Int> = []
            for character in draft {
                if character == "，" || character == "," {
                    commas.insert(characters.count)
                } else {
                    characters.append(character)
                }
            }
            return (characters, commas)
        }

        let earlier = splitCommas(previous)
        let current = splitCommas(text)
        guard current.characters.starts(with: earlier.characters) else { return false }
        return current.commas.contains { offset in
            offset > 0 && offset < earlier.characters.count && !earlier.commas.contains(offset)
        }
    }

    mutating func observe(level: Float, at now: ContinuousClock.Instant) {
        if let lastSampleAt, lastSampleAt.duration(to: now) > .milliseconds(200) {
            heardAudio = false
            quietSince = nil
        }
        lastSampleAt = now
        if level >= 0.24 {
            heardAudio = true
            quietSince = nil
        } else if heardAudio && quietSince == nil {
            quietSince = now
        }
    }

    func canStart(unchangedSince: ContinuousClock.Instant, at now: ContinuousClock.Instant) -> Bool {
        guard let quietSince, let lastSampleAt, lastSampleAt.duration(to: now) <= .milliseconds(200) else { return false }
        return quietSince.duration(to: now) >= .milliseconds(420)
            && unchangedSince.duration(to: now) >= .milliseconds(250)
    }
}
