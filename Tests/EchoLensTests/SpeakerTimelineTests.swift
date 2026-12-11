import Testing
@testable import EchoLens

struct SpeakerTimelineTests {
    @Test func attributionToleratesSilenceAndAdjacentEdgeSpill() {
        var timeline = SpeakerTimeline()
        timeline.append([
            .init(slot: 0, start: 0, end: 0.19),
            .init(slot: 1, start: 0.50, end: 1.48),
            .init(slot: 2, start: 1.91, end: 2.08)
        ], through: 2.08)

        #expect(timeline.speaker(in: 0..<2.08) == 1)
        #expect(timeline.speaker(in: 0..<0.42) == nil)
    }

    @Test func significantSeparateAndOverlappingSpeakersBothStayUnassigned() {
        var timeline = SpeakerTimeline()
        timeline.append([
            .init(slot: 0, start: 0.10, end: 1.05),
            .init(slot: 1, start: 1.05, end: 1.90),
            .init(slot: 0, start: 2.20, end: 4.20),
            .init(slot: 1, start: 2.80, end: 3.55)
        ], through: 4.30)

        #expect(timeline.speaker(in: 0..<2) == nil)
        #expect(timeline.speaker(in: 0.10..<1) == 0)
        #expect(timeline.speaker(in: 1.07..<2) == 1)
        #expect(timeline.speaker(in: 2.15..<4.3) == nil)
    }

    @Test func aShortNoiseCanBeIgnoredAndUnvoicedRangesStayUnassigned() {
        var timeline = SpeakerTimeline()
        timeline.append([
            .init(slot: 0, start: 0.4, end: 1.3),
            .init(slot: 1, start: 0.7, end: 0.81),
            .init(slot: 1, start: 2.9, end: 3.2)
        ], through: 5.0)

        #expect(timeline.speaker(in: 0.2..<1.5) == 0)
        #expect(timeline.speaker(in: 1.5..<2.6) == nil)
        #expect(timeline.speaker(in: 2.0..<4.5) == nil)
    }

    @Test func onlyFinalStableAudioCanAssignExceptForASmallStopTail() {
        var timeline = SpeakerTimeline()
        timeline.append([.init(slot: 0, start: 0, end: 1)], through: 0.5)
        #expect(timeline.speaker(in: 0.06..<0.84) == nil)
        timeline.append([.init(slot: 0, start: 0.40, end: 1.05)], through: 1)
        #expect(timeline.speaker(in: 0.06..<0.84) == 0)
        #expect(timeline.speaker(in: 0.06..<1.18) == nil)
        #expect(timeline.speaker(in: 0.06..<1.18, allowTrailing: true) == 0)
        #expect(timeline.speaker(in: 0.06..<1.28, allowTrailing: true) == nil)
        #expect(timeline.speaker(in: 0.66..<1.14, allowTrailing: true) == nil)
    }

    @Test func incrementalDataCannotRewriteFinalizedAudioOrInflateSameSlotCoverage() {
        var timeline = SpeakerTimeline()
        timeline.append([
            .init(slot: 0, start: 1.05, end: 1.21),
            .init(slot: 0, start: 1, end: 1.15),
            .init(slot: 1, start: 1.50, end: 2.15)
        ], through: 2.15)
        timeline.append([.init(slot: 2, start: 0.01, end: 2.15)], through: 2.15)
        timeline.append([.init(slot: 2, start: 0.01, end: 2.15)], through: 2.50)
        timeline.append([], through: 2.0)

        #expect(timeline.analyzedThrough == 2.50)
        #expect(timeline.speaker(in: 0.9..<1.4) == nil)
        #expect(timeline.speaker(in: 1.48..<2.2) == 1)
    }

    @Test func retentionDropsOldQueriesButKeepsIntervalsThatCrossTheCutoff() {
        var timeline = SpeakerTimeline()
        timeline.append([
            .init(slot: 0, start: 0.2, end: 1.1),
            .init(slot: 1, start: 9.6, end: 11.5)
        ], through: 11.5)
        #expect(timeline.speaker(in: 0.2..<1.1) == 0)
        timeline.append([.init(slot: 2, start: 58, end: 60)], through: 60)

        #expect(timeline.speaker(in: 0.2..<1.1) == nil)
        #expect(timeline.speaker(in: 9.9..<11.5) == nil)
        #expect(timeline.speaker(in: 10.0..<11.3) == 1)
        #expect(timeline.speaker(in: 58.4..<59.8) == 2)
        #expect(timeline.speaker(in: 19..<20) == nil)
    }

    @Test func aRestartAfterDroppedAudioRejectsAttributionAcrossTheGap() {
        var timeline = SpeakerTimeline()
        timeline.append([.init(slot: 0, start: 0.1, end: 1.1)], through: 1.2)
        timeline.append([.init(slot: 10, start: 1.8, end: 3)], streamStart: 1.8, through: 3)

        #expect(timeline.speaker(in: 1.1..<3) == nil)
        #expect(timeline.speaker(in: 1.8..<3) == 10)
    }
}
