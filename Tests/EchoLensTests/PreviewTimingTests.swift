import Foundation
import Testing
@testable import EchoLens

struct PreviewTimingTests {
    @Test func waitsForTheLatestTextInARecognitionBurst() {
        let start = ContinuousClock.now
        var timing = PreviewTiming()
        timing.offer("The blue notebook is", at: start)
        timing.offer("The blue notebook is by the window", at: start + .milliseconds(3))

        #expect(timing.take(at: start + .milliseconds(120), spacing: .seconds(1)) == nil)
        #expect(timing.take(at: start + .milliseconds(123), spacing: .seconds(1)) == "The blue notebook is by the window")
    }

    @Test func trailingUpdateBecomesEligibleWithoutAnotherRecognitionEvent() {
        let start = ContinuousClock.now
        var timing = PreviewTiming()
        timing.offer("请保留原订单", at: start)
        _ = timing.take(at: start + .milliseconds(120), spacing: .seconds(1))
        timing.offer("请保留原订单，不要重开", at: start + .milliseconds(300))

        #expect(timing.deadline(spacing: .seconds(1)) == start + .milliseconds(1120))
        #expect(timing.take(at: start + .milliseconds(1120), spacing: .seconds(1)) == "请保留原订单，不要重开")
    }

    @Test func continuousRecognitionCannotPostponeThePreviewPastItsSpacing() {
        let start = ContinuousClock.now
        let spacing = Duration.milliseconds(550)
        var timing = PreviewTiming()
        for step in 0...10 {
            timing.offer("draft \(step)", at: start + .milliseconds(step * 50))
        }
        #expect(timing.take(at: start + .milliseconds(549), spacing: spacing) == nil)
        #expect(timing.take(at: start + .milliseconds(550), spacing: spacing) == "draft 10")
        timing.offer("draft 11", at: start + .milliseconds(600))
        #expect(timing.deadline(spacing: spacing) == start + .milliseconds(1100))
    }

    @Test func duplicateRecognitionUpdatesDoNotExtendTheWaitOrResend() {
        let start = ContinuousClock.now
        var timing = PreviewTiming()
        timing.offer("Keep the original order", at: start)
        timing.offer("Keep the original order", at: start + .milliseconds(90))
        #expect(timing.take(at: start + .milliseconds(120), spacing: .seconds(1)) == "Keep the original order")

        timing.offer("Keep the original order", at: start + .seconds(2))
        #expect(timing.deadline(spacing: .seconds(1)) == nil)
    }

    @Test func englishWordRevisionsInvalidateTheDraft() {
        #expect(PreviewTiming.covers("You can stay later", prefix: "You can stay", language: .english))
        #expect(!PreviewTiming.covers("You can't stay", prefix: "You can", language: .english))
        #expect(!PreviewTiming.covers("Please restart the workshop", prefix: "Please restart the work", language: .english))
    }

    @Test func numericRevisionsInvalidateTheDraftInEitherLanguage() {
        #expect(!PreviewTiming.covers("延迟是 3.5 毫秒", prefix: "延迟是 3", language: .chinese))
        #expect(!PreviewTiming.covers("The rate is 3%", prefix: "The rate is 3", language: .english))
        #expect(PreviewTiming.covers("The rate is 3. Check it.", prefix: "The rate is 3", language: .english))
        #expect(!PreviewTiming.covers("改到10:30", prefix: "改到10", language: .chinese))
    }

    @Test func wordExtensionsInvalidatePreviewsAcrossLocalesAndMixedScripts() {
        #expect(!PreviewTiming.covers("Vous arriverez demain", prefix: "Vous arrive", language: .french))
        #expect(!PreviewTiming.covers("Use the workshop", prefix: "Use the work", language: SpeechLanguage(rawValue: "en-GB")!))
        #expect(!PreviewTiming.covers("请打开 GitHub", prefix: "请打开 Git", language: .chinese))
        #expect(PreviewTiming.covers("请打开 Git 仓库", prefix: "请打开 Git", language: .chinese))
        #expect(PreviewTiming.covers("東京駅", prefix: "東京", language: .japanese))
    }

    @Test func reusesAPreviewWhenTheCommittedClauseKeepsTheSameWords() {
        #expect(PreviewTiming.matchesCommittedClause("Keep the old key", preview: "Keep the old key"))
        #expect(PreviewTiming.matchesCommittedClause("The train leaves at 7.", preview: "The train leaves at 7"))
        #expect(PreviewTiming.matchesCommittedClause("今天不用给客户打电话。", preview: "今天不用给客户打电话"))
    }

    @Test func aChangedMeaningOrPunctuationRequiresItsOwnPreview() {
        #expect(!PreviewTiming.matchesCommittedClause("The train leaves at 7?", preview: "The train leaves at 7"))
        #expect(!PreviewTiming.matchesCommittedClause("Keep the old key...", preview: "Keep the old key"))
        #expect(!PreviewTiming.matchesCommittedClause("Keep the old key...", preview: "Keep the old key.."))
        #expect(!PreviewTiming.matchesCommittedClause("Keep the old key,", preview: "Keep the old key"))
        #expect(!PreviewTiming.matchesCommittedClause("The rate is 3.5.", preview: "The rate is 3"))
        #expect(!PreviewTiming.matchesCommittedClause("别给客户打电话。", preview: "给客户打电话"))
    }

    @Test func aCancelledRequestCanBeRelaunchedIfRecognitionReturnsToTheSameText() {
        let start = ContinuousClock.now
        let original = "Keep the original order"
        var timing = PreviewTiming()
        timing.offer(original, at: start)
        _ = timing.take(at: start + .milliseconds(120), spacing: .seconds(1))
        timing.invalidateStartedText()
        timing.offer("Cancel the original order", at: start + .milliseconds(300))
        timing.offer(original, at: start + .milliseconds(400))

        #expect(timing.deadline(spacing: .seconds(1)) == start + .milliseconds(1120))
        #expect(timing.take(at: start + .milliseconds(1120), spacing: .seconds(1)) == original)
    }

    @Test func aNewStreamDoesNotReplaceAReadableDraftWithOneWord() {
        let draft = "No need to call the client today."
        #expect(!PreviewTiming.canRevealPartial("No", over: draft))
        #expect(PreviewTiming.canRevealPartial("No need to call the client", over: draft))
        #expect(PreviewTiming.canRevealPartial("No", over: nil))
    }

    @Test func openConditionsWaitForACommittedClauseBeforeCloudPreview() {
        #expect(PreviewTiming.startsCondition("如果下雨就把比", language: .chinese))
        #expect(PreviewTiming.startsCondition("只要测试失败，就", language: .chinese))
        #expect(PreviewTiming.startsCondition("If the light turns red", language: .english))
        #expect(PreviewTiming.startsCondition("Unless the order arrives", language: .english))
        #expect(!PreviewTiming.startsCondition("今天不用给客户打电话", language: .chinese))
        #expect(!PreviewTiming.startsCondition("The server is unavailable", language: .english))
    }
}
