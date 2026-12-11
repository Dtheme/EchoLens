import Testing
@testable import EchoLens

struct FinalTranslationTimingTests {
    @Test func completedPrefetchSeparatesRequestTimeFromVisibleWait() {
        let start = ContinuousClock.now
        let timing = FinalTranslationTiming(
            model: "deepseek-v4-pro", recognitionFinalAt: start + .seconds(1),
            requestStartedAt: start, requestCompletedAt: start + .milliseconds(640),
            publishedAt: start + .milliseconds(1_003)
        )
        #expect(timing.requestMs == 640)
        #expect(timing.recognitionToPublishedMs == 3)
        #expect(timing.prefetchLeadMs == 1_000)
    }

    @Test func standardRequestDoesNotReportPrefetch() {
        let start = ContinuousClock.now
        let timing = FinalTranslationTiming(
            model: "apple", recognitionFinalAt: start,
            requestStartedAt: start + .milliseconds(7), requestCompletedAt: start + .milliseconds(52),
            publishedAt: start + .milliseconds(54)
        )
        #expect(timing.requestMs == 45)
        #expect(timing.recognitionToPublishedMs == 54)
        #expect(timing.prefetchLeadMs == nil)
    }
}
