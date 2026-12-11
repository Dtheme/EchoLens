import Foundation
import Testing
@testable import EchoLens

struct ClauseTrackerTests {
    private let start = ContinuousClock.now

    @Test func fallbackWaitsForASeparatedObservation() {
        var tracker = ClauseTracker(segmentID: UUID(), language: .english)
        _ = tracker.update(with: "We should review the detailed project timeline before the next meeting", at: start)
        let candidate = tracker.update(
            with: "We should review the detailed project timeline before our next meeting",
            at: start + .milliseconds(10)
        )
        let burst = tracker.update(
            with: "We should review the detailed project timeline before our next discussion",
            at: start + .milliseconds(15)
        )
        let separated = tracker.update(
            with: "We should review the detailed project timeline before our next deadline",
            at: start + .milliseconds(150)
        )

        #expect(candidate.committed.isEmpty)
        #expect(burst.committed.isEmpty)
        #expect(separated.committed == ["We should review the detailed project timeline before"])
        #expect(separated.tail == "our next deadline")
    }

    @Test func revisedFallbackHasToStabilizeAgain() {
        var tracker = ClauseTracker(segmentID: UUID(), language: .english)
        _ = tracker.update(with: "We should review the detailed project timeline before the next meeting", at: start)
        _ = tracker.update(
            with: "We should review the detailed project timeline before our next meeting",
            at: start + .milliseconds(10)
        )
        _ = tracker.update(
            with: "We should review the approved project calendar after the next meeting",
            at: start + .milliseconds(140)
        )
        _ = tracker.update(
            with: "We should review the approved project calendar after our next meeting",
            at: start + .milliseconds(150)
        )
        let revisedBurst = tracker.update(
            with: "We should review the approved project calendar after our next discussion",
            at: start + .milliseconds(155)
        )
        let confirmed = tracker.update(
            with: "We should review the approved project calendar after our next deadline",
            at: start + .milliseconds(290)
        )

        #expect(revisedBurst.committed.isEmpty)
        #expect(confirmed.committed == ["We should review the approved project calendar after"])
    }

    @Test func punctuationTakesPriorityOverFallback() {
        var tracker = ClauseTracker(segmentID: UUID(), language: .english)
        _ = tracker.update(with: "We should review the detailed project timeline before the next meeting", at: start)
        _ = tracker.update(
            with: "We should review the detailed project timeline before our next meeting",
            at: start + .milliseconds(10)
        )
        let punctuated = tracker.update(
            with: "We should review the detailed project timeline before our next meeting, then discuss budgets",
            at: start + .milliseconds(150)
        )

        #expect(punctuated.committed == ["We should review the detailed project timeline before our next meeting,"])
        #expect(punctuated.tail == "then discuss budgets")
    }

    @Test func fallbackResetsWhenACommittedWordIsRevisedIntoALongerWord() {
        var tracker = ClauseTracker(segmentID: UUID(), language: .english)
        _ = tracker.update(with: "We have been discussing why the team works best around noon", at: start)
        _ = tracker.update(
            with: "We have been discussing why the team works more when rested",
            at: start + .milliseconds(10)
        )
        let committed = tracker.update(
            with: "We have been discussing why the team works best tomorrow",
            at: start + .milliseconds(150)
        )
        let revision = tracker.update(
            with: "We have been discussing why the team workshop starts around noon",
            at: start + .milliseconds(160)
        )

        #expect(committed.committed == ["We have been discussing why the team works"])
        #expect(revision.didReset)
        #expect(revision.committed.isEmpty)
        #expect(revision.tail == "We have been discussing why the team workshop starts around noon")
    }

    @Test(arguments: [
        (
            "We have been discussing why the team can help on Friday",
            "We have been discussing why the team can cover the evening shift",
            "We have been discussing why the team can start around noon",
            "We have been discussing why the team can",
            "We have been discussing why the team can't start around noon"
        ),
        (
            "We have been discussing rules for a part of the handbook",
            "We have been discussing rules for a part we forgot to update",
            "We have been discussing rules for a part that needs an update",
            "We have been discussing rules for a part",
            "We have been discussing rules for a part-time employee"
        )
    ])
    func fallbackResetsWhenACommittedWordBecomesAContractionOrCompound(
        initial: String, candidate: String, confirmation: String, prefix: String, revised: String
    ) {
        var tracker = ClauseTracker(segmentID: UUID(), language: .english)
        _ = tracker.update(with: initial, at: start)
        _ = tracker.update(with: candidate, at: start + .milliseconds(10))
        let committed = tracker.update(with: confirmation, at: start + .milliseconds(150))
        let revision = tracker.update(with: revised, at: start + .milliseconds(160))

        #expect(committed.committed == [prefix])
        #expect(revision.didReset)
        #expect(revision.committed.isEmpty)
        #expect(revision.tail == revised)
    }

    @Test(arguments: [
        ("The result was 9.", "The result was 9.30 on the second test"),
        ("We served 1,", "We served 1,000 visitors"),
        ("We meet at 9:", "We meet at 9:30 in the morning")
    ])
    func punctuationResetsWhenTheSeparatorBecomesPartOfANumber(initial: String, revised: String) {
        var tracker = ClauseTracker(segmentID: UUID(), language: .english)
        let committed = tracker.update(with: initial, at: start)
        let revision = tracker.update(with: revised, at: start + .milliseconds(10))

        #expect(committed.committed == [initial])
        #expect(revision.didReset)
        #expect(revision.committed.isEmpty)
        #expect(revision.tail == revised)
    }

    @Test func stitchHidesOutOfOrderTranslationAndTailUntilPrecedingClausesArrive() {
        let laterOnly = ClauseTracker.stitch(
            clauses: [1: "Second."], count: 2, tail: "Tail.", targetLanguage: .english
        )
        let middleMissing = ClauseTracker.stitch(
            clauses: [0: "First.", 1: " \n ", 2: "Third."], count: 3, tail: "Tail.", targetLanguage: .english
        )
        let complete = ClauseTracker.stitch(
            clauses: [2: "Third.", 0: "First.", 1: "Second."], count: 3, tail: "Tail.", targetLanguage: .english
        )

        #expect(laterOnly.isEmpty)
        #expect(middleMissing == "First.")
        #expect(complete == "First. Second. Third. Tail.")
    }

    @Test func stitchAllowsATailWithoutCommittedClauses() {
        let preview = ClauseTracker.stitch(clauses: [:], count: 0, tail: " 预览 ", targetLanguage: .chinese)
        #expect(preview == "预览")
    }
}
