import Foundation
import Testing
@testable import EchoLens

struct OverlapCaptionDeduplicationTests {
    @Test func exactDuplicatesOnlyMatchNearbySpeechInTheSameLanguage() {
        let existing = line("We're ready to start.", in: 4.0..<5.2)
        let duplicate = line("WE’RE ready to start!", in: 4.06..<5.32)
        #expect(remaining(duplicate, after: [existing]) == nil)
        #expect(remaining(line("We're ready to start.", in: 7.0..<8.2), after: [existing]) == "We're ready to start.")
        let otherLanguage = SpeechLanguage(rawValue: "fr-FR")!
        #expect(remaining(line(duplicate.text, in: duplicate.audioRange, language: otherLanguage), after: [existing]) == duplicate.text)
    }

    @Test func mixedLinesKeepNewClausesInSourceOrder() {
        let existing = line("The budget is approved. Please send the folder.", in: 1..<5)
        let candidate = line("The budget is approved. The vendor replied. Please send the folder. The deadline moved.", in: 1.2..<5.5)
        #expect(remaining(candidate, after: [existing]) == "The vendor replied. The deadline moved.")
        let chinese = line("收到。那我明天发。", in: 1..<2, language: .chinese)
        #expect(remaining(chinese, after: [line("收到！", in: 0.9..<1.4, language: .chinese)]) == "那我明天发。")
    }

    @Test func anUnpunctuatedUtteranceCanKeepAnIndependentNewClause() {
        let original = line("We have an update.", in: 1..<2)
        let mixed = line("We have an update and I'll email the signed copy.", in: 1..<4)
        #expect(remaining(mixed, after: [original]) == "and I'll email the signed copy.")

        let trailing = line("Please review the date.", in: 2..<4)
        let leading = line("The receipt is ready but please review the date.", in: 1..<4)
        #expect(remaining(leading, after: [trailing]) == "The receipt is ready")
    }

    @Test func matchingDoesNotRemoveChangedMeaningOrNearbyRepeatedReplies() {
        let negative = line("We don't need the final report.", in: 1..<3)
        #expect(remaining(negative, after: [line("We need the final report.", in: 1..<3)]) == negative.text)

        let reply = line("Yes.", in: 2.12..<2.22)
        #expect(remaining(reply, after: [line("Yes.", in: 1.9..<2.0)]) == reply.text)
        #expect(remaining(reply, after: [line("YES", in: 2.1..<2.22)]) == nil)

        let longerReply = line("Yes. Yes. The date still works.", in: 2.12..<3.3)
        #expect(remaining(longerReply, after: [reply]) == "Yes. The date still works.")

        let notice = line("The amount is 3.15.", in: 2..<3)
        #expect(remaining(notice, after: [line("The amount is 3,15.", in: 2..<3)]) == notice.text)
    }

    @Test func anAcceptedLaneOrALatePrimarySubtitleCanSuppressALaterDuplicate() throws {
        let laneA = line("The new deadline is Friday.", in: 8..<10)
        let laneB = line("The new deadline is Friday. I can call the courier.", in: 8.1..<10.4)
        let fresh = try #require(remaining(laneB, after: [laneA]))
        #expect(fresh == "I can call the courier.")
        let pending = line(fresh, in: laneB.audioRange)
        let latePrimary = line("I can call the courier.", in: 9..<10.4)
        #expect(remaining(pending, after: [laneA, latePrimary]) == nil)
    }

    @Test func fillerWordsDoNotCreateASecondSubtitleButMeaningChangesSurvive() {
        let original = line("We can ship the build on Tuesday.", in: 4..<6)
        #expect(remaining(line("Um, we can ship the build Tuesday.", in: 4..<6), after: [original]) == nil)
        #expect(remaining(line("We can't ship the build Tuesday.", in: 4..<6), after: [original]) != nil)
        #expect(remaining(line("We can ship two builds Tuesday.", in: 4..<6), after: [original]) != nil)
    }

    @Test func oneRecoveredLineCanDuplicateTwoConsecutivePrimaryLines() {
        let first = line("Finish the account review.", in: 1..<2)
        let second = line("Send the updated sign-off.", in: 2.12..<3.4)
        let merged = line("Finish the account review, send the updated sign-off.", in: 1..<3.4)
        #expect(remaining(merged, after: [second, first]) == nil)
    }

    private func line(_ text: String, in range: Range<Double>, language: SpeechLanguage = .english) -> OverlapCaptionDeduplication.Line {
        .init(text: text, language: language, audioRange: range)
    }

    private func remaining(_ line: OverlapCaptionDeduplication.Line, after existing: [OverlapCaptionDeduplication.Line]) -> String? {
        OverlapCaptionDeduplication.newText(for: line, comparedTo: existing)
    }
}
