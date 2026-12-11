import CoreMedia
import Foundation
import Speech
import Testing
@testable import EchoLens

@MainActor
struct SpeechTests {
    @Test func ambiguousLatinDraftDoesNotHideChineseOrAValidShortGreeting() async {
        let arbiter = DualTrackArbiter()
        var events: [TranscriptEvent] = []
        let onEvent: @MainActor @Sendable (TranscriptEvent) -> Void = { events.append($0) }
        let firstUtterance = range(from: 0, to: 1.12)
        let nextUtterance = range(from: 3, to: 4)
        let lastUtterance = range(from: 6, to: 7)
        let updates: [(String, SpeechLanguage, CMTimeRange, Bool)] = [
            ("Ch", .english, firstUtterance, false),
            ("窗", .chinese, firstUtterance, false),
            ("窗边。", .chinese, firstUtterance, true),
            ("Hi", .english, nextUtterance, false),
            ("Hi.", .english, nextUtterance, true),
            ("TV", .english, lastUtterance, false),
            ("TV", .english, lastUtterance, true),
        ]
        for (index, (text, language, audioRange, isFinal)) in updates.enumerated() {
            await arbiter.process(LanguageArbiter.Candidate(
                language: language, text: text, confidence: nil, isFinal: isFinal,
                range: audioRange, receivedAt: Double(index)
            ), onEvent: onEvent)
        }

        #expect(events.map(\.text) == ["窗", "窗边。", "Hi", "Hi.", "TV"])
        #expect(events.map(\.isFinal) == [false, true, false, true, true])
    }

    @Test func delayedCrossTrackFinalUsesSpokenRangeAndKeepsTheNextUtterance() async {
        let arbiter = DualTrackArbiter()
        var finals: [String] = []
        let onEvent: @MainActor @Sendable (TranscriptEvent) -> Void = { event in
            if event.isFinal { finals.append(event.text) }
        }

        func candidate(
            _ text: String,
            track: SpeechLanguage,
            range: CMTimeRange,
            spoken: CMTimeRange?,
            receivedAt: TimeInterval
        ) -> LanguageArbiter.Candidate {
            var attributed = AttributedString(text)
            attributed.audioTimeRange = spoken
            return LanguageArbiter.Candidate(
                language: track,
                text: text,
                confidence: nil,
                isFinal: true,
                range: LanguageArbiter.spokenRange(in: attributed) ?? range,
                receivedAt: receivedAt
            )
        }

        let sentence = "The blue notebook is next to the window."
        await arbiter.process(candidate(
            sentence, track: .english, range: range(from: 0, to: 2.28),
            spoken: range(from: 0, to: 2.22), receivedAt: 3.14
        ), onEvent: onEvent)
        await arbiter.process(candidate(
            "Th bluenow bok is next to the window", track: .chinese, range: range(from: 0, to: 5.1),
            spoken: range(from: 0, to: 2.28), receivedAt: 6.04
        ), onEvent: onEvent)
        await arbiter.process(candidate(
            "请把笔记本放在这里。", track: .chinese, range: range(from: 5.1, to: 7.05),
            spoken: nil, receivedAt: 8.0
        ), onEvent: onEvent)

        #expect(finals == [sentence, "请把笔记本放在这里。"])
    }

    @Test func sanitizeASRTextCollapsesRepetitionLoopsAndCleansCJKPunctuationSpacing() {
        #expect(LanguageArbiter.sanitizeASRText("啊啊啊啊啊啊", language: .chinese) == "")
        #expect(LanguageArbiter.sanitizeASRText("是的是的是的是的是的", language: .chinese) == "")
        #expect(LanguageArbiter.sanitizeASRText("今天天气真好啊啊啊啊啊我们走吧", language: .chinese) == "今天天气真好啊啊我们走吧")

        #expect(LanguageArbiter.sanitizeASRText("I, I, I, I, I, I", language: .english) == "")
        #expect(LanguageArbiter.sanitizeASRText("Well, I, I, I, I, I think so.", language: .english) == "Well, I, I think so.")

        #expect(LanguageArbiter.sanitizeASRText("你好 ，  世界 ！  「 测试 」", language: .chinese) == "你好，世界！「测试」")
    }

    @Test func detectTextLanguageHandlesCodeSwitching() {
        #expect(LanguageArbiter.detectTextLanguage("Okay sounds good", fallback: .chinese) == .english)
        #expect(LanguageArbiter.detectTextLanguage("I visited 北京 last summer and loved it", fallback: .chinese) == .english)
        #expect(LanguageArbiter.detectTextLanguage("我们用 Python 和 CoreML 做本地推理", fallback: .english) == .chinese)
        #expect(LanguageArbiter.detectTextLanguage("这个 API 的 latency 太高了", fallback: .english) == .chinese)
        #expect(LanguageArbiter.detectTextLanguage("嗯", fallback: .english) == .chinese)
    }

    @Test func arbiterFastFlipsAcrossScriptsAndSuppressesPrematureCrossScriptFinal() async {
        let arbiter = DualTrackArbiter()
        var events: [TranscriptEvent] = []
        let onEvent: @MainActor @Sendable (TranscriptEvent) -> Void = { events.append($0) }

        // 1. Cross-script fast-flip: zh-CN producing pure Latin immediately flips to en-US.
        await arbiter.process(LanguageArbiter.Candidate(
            language: .chinese, text: "Okay sounds", confidence: nil, isFinal: false,
            range: range(from: 0, to: 1.0), receivedAt: 1.0
        ), onEvent: onEvent)
        await arbiter.process(LanguageArbiter.Candidate(
            language: .english, text: "Okay sounds good", confidence: nil, isFinal: false,
            range: range(from: 0, to: 1.2), receivedAt: 1.1
        ), onEvent: onEvent)
        #expect(events.last?.language == .english)
        #expect(events.last?.text == "Okay sounds good")

        await arbiter.process(LanguageArbiter.Candidate(
            language: .english, text: "Okay sounds good.", confidence: 0.9, isFinal: true,
            range: range(from: 0, to: 1.3), receivedAt: 1.3
        ), onEvent: onEvent)

        // 2. Cross-script fast-flip: en-US phonetic guess immediately flips to zh-CN once >=4 CJK chars appear.
        await arbiter.process(LanguageArbiter.Candidate(
            language: .english, text: "knee how ma", confidence: nil, isFinal: false,
            range: range(from: 2.0, to: 2.8), receivedAt: 2.8
        ), onEvent: onEvent)
        await arbiter.process(LanguageArbiter.Candidate(
            language: .chinese, text: "你好吗现在", confidence: nil, isFinal: false,
            range: range(from: 2.0, to: 3.0), receivedAt: 2.9
        ), onEvent: onEvent)
        #expect(events.last?.language == .chinese)
        #expect(events.last?.text == "你好吗现在")

        await arbiter.process(LanguageArbiter.Candidate(
            language: .chinese, text: "你好吗现在。", confidence: 0.9, isFinal: true,
            range: range(from: 2.0, to: 3.1), receivedAt: 3.1
        ), onEvent: onEvent)

        // 3. Premature cross-script final suppression: wrong-script short final must not split active Chinese utterance.
        let beforeSuppressionCount = events.count
        await arbiter.process(LanguageArbiter.Candidate(
            language: .chinese, text: "今天天气真不错我们一起去", confidence: 0.92, isFinal: false,
            range: range(from: 4.0, to: 5.5), receivedAt: 5.5
        ), onEvent: onEvent)
        await arbiter.process(LanguageArbiter.Candidate(
            language: .english, text: "Jin", confidence: 0.25, isFinal: true,
            range: range(from: 4.0, to: 4.5), receivedAt: 5.6
        ), onEvent: onEvent)
        #expect(events.dropFirst(beforeSuppressionCount).filter(\.isFinal).isEmpty)

        await arbiter.process(LanguageArbiter.Candidate(
            language: .chinese, text: "今天天气真不错，我们一起去散步。", confidence: 0.94, isFinal: true,
            range: range(from: 4.0, to: 6.2), receivedAt: 6.2
        ), onEvent: onEvent)
        let finals = events.dropFirst(beforeSuppressionCount).filter(\.isFinal)
        #expect(finals.map(\.text) == ["今天天气真不错，我们一起去散步。"])
        #expect(finals.map(\.language) == [.chinese])
    }

    private func range(from start: Double, to end: Double) -> CMTimeRange {
        CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 1000),
                    end: CMTime(seconds: end, preferredTimescale: 1000))
    }
}
