import Testing
@testable import EchoLens

struct OverlapSeparationTests {
    @Test func requiresThreeConsecutiveFramesWithExactlyTwoStableSlots() throws {
        var gate = OverlapRegionGate()
        let frames = [
            frame(0, [2, 4]), frame(1, [4, 2]), frame(2, [2]),
            frame(3, [2, 4]), frame(4, [4, 2]), frame(5, [2, 4]),
            frame(6, [2, 4, 8]), frame(7, [2, 4, 8]),
            frame(8, [2, 4]), frame(9, [4, 2]), frame(10, [2, 7]),
            frame(11, [2, 7, 8])
        ]
        let regions = gate.observe(frames, through: 1.2).regions
        let region = try #require(regions.first)
        #expect(regions.count == 1)
        #expect(region.slots == [2, 4])
        #expect(abs(region.overlap.lowerBound - 0.3) < 0.0001)
        #expect(abs(region.overlap.upperBound - 0.6) < 0.0001)
        #expect(abs(region.context.upperBound - 0.6) < 0.0001)
        #expect(region.context.lowerBound < region.overlap.lowerBound)
    }

    @Test func capsLongOverlapsAndKeepsTheNextRegionContiguous() throws {
        var gate = OverlapRegionGate()
        let frames = (0..<75).map { frame($0, [2, 4]) }
        let regions = gate.observe(frames, through: 7.5).regions
        let first = try #require(regions.first)
        let trailing = gate.finish(through: 7.5)
        let remainder = try #require(trailing)
        #expect(regions.count == 1)
        #expect(first.context.upperBound - first.context.lowerBound <= 6)
        #expect(abs(first.overlap.upperBound - remainder.overlap.lowerBound) < 0.0001)
        #expect(abs(remainder.overlap.upperBound - 7.5) < 0.0001)
    }

    @Test func sustainedHighProcessLoadOrHeatPausesUntilThreeCalmSamples() {
        var budget = OverlapCPUBudget()
        budget.record(fractionOfOneCore: 0.72, thermallyLimited: false)
        #expect(!budget.paused)

        budget.record(fractionOfOneCore: 0.78, thermallyLimited: false)
        #expect(!budget.paused)
        budget.record(fractionOfOneCore: 0.71, thermallyLimited: false)
        budget.record(fractionOfOneCore: 0.91, thermallyLimited: false)
        #expect(!budget.paused)
        budget.record(fractionOfOneCore: 0.79, thermallyLimited: false)
        #expect(budget.paused)
        budget.record(fractionOfOneCore: 0.52, thermallyLimited: false)
        budget.record(fractionOfOneCore: 0.55, thermallyLimited: false)
        #expect(budget.paused)
        budget.record(fractionOfOneCore: 0.62, thermallyLimited: false)
        for _ in 0..<2 { budget.record(fractionOfOneCore: 0.57, thermallyLimited: false) }
        #expect(budget.paused)
        budget.record(fractionOfOneCore: 0.57, thermallyLimited: false)
        #expect(!budget.paused)

        budget.record(fractionOfOneCore: 0.0, thermallyLimited: true)
        #expect(budget.paused)
    }

    @Test func pacingCompensatesForCpuBurstWithinBounds() {
        let delay = OverlapCPUBudget.pacingDelay(cpuSeconds: 0.5, wallSeconds: 0.36)
        #expect(abs(delay - 0.533) < 0.001)
        #expect(OverlapCPUBudget.pacingDelay(cpuSeconds: 0.1, wallSeconds: 0.5) == 0)
        #expect(OverlapCPUBudget.pacingDelay(cpuSeconds: 0.22, wallSeconds: 0.36) == 0.1)
        #expect(OverlapCPUBudget.pacingDelay(cpuSeconds: 1.2, wallSeconds: 0.36) == 0.8)
    }

    @Test func resamplingKeepsTheOriginalTimelineAtCommonDeviceRates() throws {
        let sampleCount = 24_042
        let impulseAt = 6_010
        var samples = Array(repeating: Float.zero, count: sampleCount)
        samples[impulseAt] = 1
        for rate in [8_000.0, 44_100.0, 48_000.0, 96_000.0] {
            let output = try #require(OverlapSeparation.resample(samples, from: rate))
            let peak = try #require(output.indices.max { abs(output[$0]) < abs(output[$1]) })
            #expect(output.count == Int((Double(sampleCount) * 16_000 / rate).rounded()))
            #expect(abs(peak - Int((Double(impulseAt) * 16_000 / rate).rounded())) <= 1)
        }
    }

    @Test func resamplingArbitraryOddBufferSizesProducesExactTargetFrameCounts() throws {
        let oddSizes = [1_001, 2_345, 4_097, 15_999, 44_101, 48_003]
        for rate in [44_100.0, 48_000.0] {
            for size in oddSizes {
                var samples = [Float](repeating: 0, count: size)
                let impulse = size / 2
                samples[impulse] = 1
                let output = try #require(OverlapSeparation.resample(samples, from: rate))
                let expectedCount = Int((Double(size) * 16_000 / rate).rounded())
                #expect(output.count == expectedCount)
                #expect(output.allSatisfy { $0.isFinite })
                let peak = try #require(output.indices.max { abs(output[$0]) < abs(output[$1]) })
                #expect(abs(peak - Int((Double(impulse) * 16_000 / rate).rounded())) <= 2)
            }
        }
    }

    @Test func bufferedInputIsBoundedAndDiscardsAudioBeforeADiscontinuity() throws {
        var audio = OverlapSeparation.AudioBuffer()
        for block in 0..<100 {
            let continuous = audio.append(.init(start: Double(block) / 2, rate: 16_000,
                                                samples: Array(repeating: 0, count: 8_000)))
            #expect(continuous)
        }
        #expect(audio.blocks.count == 24)
        #expect(audio.blocks.first?.start == 38)
        #expect(audio.end == 50)
        #expect(audio.slices(in: 0..<38) == nil)

        let continuous = audio.append(.init(start: 51, rate: 16_000, samples: Array(repeating: 1, count: 8_000)))
        #expect(!continuous)
        #expect(audio.blocks.count == 1)
        let queued = try #require(audio.slices(in: 51.125..<51.25))
        #expect(queued.start == 51.125)
        #expect(queued.samples.first?.count == 2_000)

        var manySmallPackets = OverlapSeparation.AudioBuffer()
        for block in 0..<100 {
            _ = manySmallPackets.append(.init(start: Double(block) / 100, rate: 16_000,
                                               samples: Array(repeating: 0, count: 160)))
        }
        #expect(manySmallPackets.blocks.count == 32)
    }

    @Test func reportsSustainedCrowdsWithoutMarkingBriefPredictions() throws {
        var gate = OverlapRegionGate()
        let first = gate.observe([frame(0, [1, 2, 3]), frame(1, [1, 2]), frame(2, [1, 2, 3])], through: 0.3)
        #expect(first.crowded.isEmpty)

        let second = gate.observe([frame(3, [1, 2, 4]), frame(4, [1, 3, 4]), frame(5, [2])], through: 0.6)
        #expect(second.crowded == [0.2..<0.5])
        #expect(second.regions.isEmpty)
    }

    @Test func gapCoalescingPreservesSeparatedRangesAndReasons() {
        var buffer = OverlapSeparation.CoverageBuffer()
        buffer.append(.init(source: .system, range: 1..<2, reason: .queueOverflow))
        buffer.append(.init(source: .system, range: 2..<3, reason: .queueOverflow))
        buffer.append(.init(source: .system, range: 3..<4, reason: .audioDiscontinuity))
        buffer.append(.init(source: .system, range: 4..<5, reason: .queueOverflow))
        let gaps = buffer.drain()
        #expect(gaps.map(\.range) == [1..<3, 3..<4, 4..<5])
        #expect(gaps.map(\.reason) == [.queueOverflow, .audioDiscontinuity, .queueOverflow])
        #expect(gaps.map(\.isExact) == [true, true, true])
        #expect(buffer.gaps.isEmpty)

        for index in 0..<80 {
            buffer.append(.init(source: .system, range: Double(index * 2)..<Double(index * 2 + 1), reason: .cpuPressure))
        }
        #expect(buffer.gaps.count == 64)
        #expect(buffer.gaps.last?.isExact == false)
        #expect(buffer.gaps.last?.range.upperBound == 159)
    }

    @Test func avoidsASecondInferenceWhenTheFirstWindowAlreadyCoversTheTail() {
        let ranges = [0, 20_481, 40_960, 40_961, 61_440, 61_441]
        let counts = ranges.map { OverlapSeparation.inferenceWindowCount(sampleCount: $0, window: 40_960, hop: 20_480) }
        #expect(counts == [0, 1, 1, 2, 2, 3])
    }

    @Test func finishWaitsForTheLastGapCallback() async throws {
        let events = GapRecorder()
        let worker = OverlapSeparation(onCoverageGap: { gap in
            await events.append(gap)
        }, onSegment: { _ in })
        worker.observe(source: .system, frames: (0..<3).map { frame($0, [1, 2, 3]) }, through: 0.3)
        worker.finish()
        await worker.waitUntilFinished()

        let gaps = await events.gaps
        let gap = try #require(gaps.first)
        #expect(worker.isFinished)
        #expect(gaps.count == 1)
        #expect(gap.range == 0..<0.3)
        #expect(gap.reason == .threeOrMoreSpeakers)
    }

    @Test func cancelReturnsTheAlreadyConfirmedOverlapSynchronously() throws {
        let worker = OverlapSeparation(onSegment: { _ in })
        worker.observe(source: .system, frames: (0..<3).map { frame($0, [1, 2]) }, through: 0.3)
        let gaps = worker.cancel()

        let gap = try #require(gaps.first)
        #expect(gaps.count == 1)
        #expect(gap.range == 0..<0.3)
        #expect(gap.reason == .sessionEnded)
    }

    @Test func sourceResetKeepsTheExactUncapturedTimeRange() async throws {
        let events = GapRecorder()
        let worker = OverlapSeparation(onCoverageGap: { gap in
            await events.append(gap)
        }, onSegment: { _ in })
        let samples = Array(repeating: Float.zero, count: 8_000)
        worker.append(samples: samples, source: .system, start: 0, sampleRate: 16_000)
        worker.reset(source: .system)
        worker.append(samples: samples, source: .system, start: 1, sampleRate: 16_000)
        worker.finish()
        await worker.waitUntilFinished()

        let gaps = await events.gaps
        let gap = try #require(gaps.first)
        #expect(gaps.count == 1)
        #expect(gap.range == 0.5..<1)
        #expect(gap.reason == .audioDiscontinuity)
    }

    private actor GapRecorder {
        private(set) var gaps: [OverlapSeparation.CoverageGap] = []

        func append(_ gap: OverlapSeparation.CoverageGap) { gaps.append(gap) }
    }

    private func frame(_ index: Int, _ slots: [Int]) -> OverlapActivity {
        .init(start: Double(index) / 10, end: Double(index + 1) / 10, slots: slots)
    }
}
