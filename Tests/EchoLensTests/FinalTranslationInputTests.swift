import Testing
@testable import EchoLens

struct FinalTranslationInputTests {
    @Test func aPauseInsideAnUnfinishedConditionDoesNotStartCloudWork() {
        #expect(!FinalPrefetchTiming.hasEnoughContext("如果第二次测试还是失败"))
        #expect(!FinalPrefetchTiming.hasEnoughContext("如果第二次测试还是失败，"))
        #expect(FinalPrefetchTiming.hasEnoughContext("如果第二次测试还是失败，请暂停发布"))
        #expect(FinalPrefetchTiming.hasEnoughContext("如果下雨就把比赛移到室内"))
    }

    @Test func detectsCommasInsertedInsideAlreadyRecognizedText() {
        #expect(FinalPrefetchTiming.insertsInteriorComma(
            in: "先把新地址发给王经理确认，以后再更新系统里的记录",
            after: "先把新地址发给王经理确认以后再更新系统里的记"
        ))
        #expect(FinalPrefetchTiming.insertsInteriorComma(
            in: "线上课程接受信用卡付款，现场报名可以用现金，也可以用银行卡",
            after: "线上课程接受信用卡付款，现场报名可以用现金也可以用银行"
        ))
        #expect(FinalPrefetchTiming.insertsInteriorComma(in: "发送确认函,请签收", after: "发送确认函请签收"))
    }

    @Test func establishedCommasAndNewTextBoundariesAreNotInteriorRevisions() {
        #expect(!FinalPrefetchTiming.insertsInteriorComma(in: "关掉电源，然后拔掉插头", after: "关掉电源，然后拔掉"))
        #expect(!FinalPrefetchTiming.insertsInteriorComma(in: "关掉电源,然后拔掉插头", after: "关掉电源，然后拔掉"))
        #expect(!FinalPrefetchTiming.insertsInteriorComma(in: "关掉电源，", after: "关掉电源"))
        #expect(!FinalPrefetchTiming.insertsInteriorComma(in: "关掉电源，然后拔掉插头", after: "关掉电源"))
        #expect(!FinalPrefetchTiming.insertsInteriorComma(in: "切断电源，然后拔掉插头", after: "关掉电源然后拔掉"))
        #expect(!FinalPrefetchTiming.insertsInteriorComma(in: "，关掉电源", after: "关掉电源"))
    }

    @Test func aStableDraftNeedsObservedAudioAndSustainedQuiet() {
        var timing = FinalPrefetchTiming()
        let start = ContinuousClock.now

        timing.observe(level: 0, at: start)
        #expect(!timing.canStart(unchangedSince: start, at: start + .seconds(1)))

        timing.observe(level: 0.7, at: start + .seconds(1))
        for elapsed in [1_100, 1_250, 1_400, 1_500] {
            timing.observe(level: 0.05, at: start + .milliseconds(elapsed))
        }
        #expect(!timing.canStart(unchangedSince: start, at: start + .milliseconds(1_500)))
        #expect(!timing.canStart(unchangedSince: start + .milliseconds(1_420), at: start + .milliseconds(1_600)))
        #expect(timing.canStart(unchangedSince: start, at: start + .milliseconds(1_600)))

        timing.observe(level: 0.5, at: start + .milliseconds(1_620))
        #expect(!timing.canStart(unchangedSince: start, at: start + .milliseconds(1_700)))
    }

    @Test func captureGapsDoNotCountAsQuiet() {
        var timing = FinalPrefetchTiming()
        let start = ContinuousClock.now
        timing.observe(level: 0.7, at: start)
        timing.observe(level: 0, at: start + .milliseconds(100))
        for elapsed in [500, 650, 800, 950, 1_100] {
            timing.observe(level: 0, at: start + .milliseconds(elapsed))
        }
        #expect(!timing.canStart(unchangedSince: start, at: start + .milliseconds(1_100)))
    }

    @Test func prefetchRequiresASentenceEndingFromRecognition() {
        #expect(FinalTranslationInput.isPrefetchCandidate("仓库还剩两块备用电池。"))
        #expect(FinalTranslationInput.isPrefetchCandidate("Which door should we use?"))
        #expect(!FinalTranslationInput.isPrefetchCandidate("Unless it rains,"))
        #expect(!FinalTranslationInput.isPrefetchCandidate("The price is 12.5"))
        #expect(!FinalTranslationInput.isPrefetchCandidate("The new address is..."))
        #expect(!FinalTranslationInput.isPrefetchCandidate("等一下……"))
    }

    @Test func prefetchCanOnlyBeAdoptedForAnIdenticalFinalRequest() {
        let earlier = TranslationContextLine(speaker: "A", original: "Use the rear entrance.", translation: nil)
        let translated = TranslationContextLine(speaker: "A", original: earlier.original, translation: "走后门。")
        let input = makeInput("Wait near the exit.", context: [earlier])

        #expect(input == makeInput("Wait near the exit.", context: [earlier]))
        #expect(input != makeInput("Wait near the exit?", context: [earlier]))
        #expect(input != makeInput("Wait near the exit.", context: [translated]))
        #expect(input != makeInput("Wait near the exit.", context: [earlier], options: .init(glossary: "exit → 出口")))
        #expect(input != makeInput("Wait near the exit.", context: [earlier], streaming: false))
    }

    private func makeInput(
        _ text: String, context: [TranslationContextLine],
        options: TranslationOptions = .default, streaming: Bool = true
    ) -> FinalTranslationInput {
        FinalTranslationInput(text: text, from: .english, to: .chinese,
                              context: context, options: options, streaming: streaming)
    }
}
