import AVFoundation
import Foundation
import os
import Synchronization

struct OverlapActivity: Sendable {
    let start: Double
    let end: Double
    let slots: [Int]
}

struct OverlapRegionGate: Sendable {
    struct Region: Equatable, Sendable {
        let slots: [Int]
        let overlap: Range<Double>
        let context: Range<Double>
    }

    struct Update {
        var regions: [Region] = []
        var crowded: [Range<Double>] = []
    }

    private struct Run {
        let slots: [Int]
        let start: Double
        let contextStart: Double
        var end: Double
        var count: Int
    }

    private static let grace = 0.25
    private static let maxOverlap = 5.4
    private var run: Run?
    private var crowd: Range<Double>?
    private var crowdFrames = 0
    private var analyzedThrough = 0.0
    private var contextFloor = 0.0

    mutating func observe(_ frames: [OverlapActivity], through: Double) -> Update {
        guard through.isFinite, through >= analyzedThrough else { return Update() }
        var completed = Update()
        for frame in frames {
            guard frame.start.isFinite, frame.end.isFinite, frame.start >= 0,
                  frame.end > analyzedThrough, frame.end > frame.start, frame.end <= through + 0.001
            else { continue }

            if frame.start > analyzedThrough + 0.002 {
                if let region = close(at: analyzedThrough) { completed.regions.append(region) }
                if let range = closeCrowd() { completed.crowded.append(range) }
                contextFloor = frame.start
            }
            let start = max(analyzedThrough, frame.start)
            analyzedThrough = frame.end
            let isCrowded = frame.slots.count >= 3 && Set(frame.slots).count >= 3
            if isCrowded {
                let range = (crowd?.lowerBound ?? start)..<frame.end
                crowd = range
                crowdFrames += 1
                if range.upperBound - range.lowerBound >= 6, let finished = closeCrowd() {
                    completed.crowded.append(finished)
                    crowd = frame.end..<frame.end
                    crowdFrames = 3
                }
            } else if let range = closeCrowd() {
                completed.crowded.append(range)
            }
            let isPair = frame.slots.count == 2 && frame.slots[0] != frame.slots[1]
            if isPair {
                let pair = frame.slots.sorted()
                if run?.slots != pair || start - (run?.end ?? 0) > Self.grace {
                    if let region = close(at: start) {
                        completed.regions.append(region)
                        contextFloor = start
                    }
                    run = Run(slots: pair, start: start, contextStart: max(contextFloor, start - 0.25),
                              end: start, count: 0)
                }
                run?.end = frame.end
                if (run?.count ?? 0) < 3 { run?.count += 1 }
                if let active = run, active.end - active.start >= Self.maxOverlap,
                   let region = close(at: active.end) {
                    completed.regions.append(region)
                    run = Run(slots: pair, start: active.end, contextStart: active.end, end: active.end, count: 3)
                }
            } else if isCrowded {
                if let region = close(at: start) { completed.regions.append(region) }
                contextFloor = frame.end
            } else if let active = run, active.count < 3 || frame.end - active.end >= Self.grace {
                if let region = close(at: frame.end) { completed.regions.append(region) }
            }
        }
        if let active = run, through - active.end >= Self.grace,
           let region = close(at: through) {
            completed.regions.append(region)
        }
        analyzedThrough = max(analyzedThrough, through)
        return completed
    }

    mutating func finish(through: Double) -> Region? {
        close(at: through)
    }

    mutating func closeCrowd() -> Range<Double>? {
        defer { crowd = nil; crowdFrames = 0 }
        guard crowdFrames >= 3, let crowd, !crowd.isEmpty else { return nil }
        return crowd
    }

    private mutating func close(at limit: Double) -> Region? {
        defer { run = nil }
        guard let run, run.count >= 3, run.end > run.start else { return nil }
        let end = min(max(run.end, limit), run.end + 0.35, run.contextStart + 6)
        return Region(slots: run.slots, overlap: run.start..<run.end, context: run.contextStart..<end)
    }
}

struct OverlapCPUBudget: Sendable {
    private(set) var paused = false
    private var calmSamples = 0
    private var busySamples = 0

    mutating func record(fractionOfOneCore cpu: Double, thermallyLimited: Bool) {
        busySamples = cpu >= 0.78 ? min(busySamples + 1, 2) : 0
        if thermallyLimited || busySamples == 2 {
            paused = true
            calmSamples = 0
        } else if paused {
            calmSamples = cpu <= 0.58 ? calmSamples + 1 : 0
            if calmSamples >= 3 {
                paused = false
                calmSamples = 0
            }
        }
    }

    static func pacingDelay(cpuSeconds: Double, wallSeconds: Double) -> Double {
        let extra = cpuSeconds / 0.56 - wallSeconds
        return extra > 0 ? min(0.8, max(0.1, extra)) : 0
    }
}

/// Receives PCM from the speaker worker. Inference and resampling never run on that worker or on capture callbacks.
final class OverlapSeparation: Sendable {
    enum Status: Equatable, Sendable {
        case ready, loading, paused, unavailable
    }

    struct CoverageGap: Equatable, Sendable {
        enum Reason: Equatable, Sendable {
            case cpuPressure, queueOverflow, audioDiscontinuity, modelFailure, threeOrMoreSpeakers, sessionEnded
        }

        let id = UUID()
        let source: AudioSource
        let range: Range<Double>
        let reason: Reason
        var isExact = true
    }

    struct CoverageBuffer: Sendable {
        private(set) var gaps: [CoverageGap] = []

        mutating func append(_ gap: CoverageGap) {
            guard gap.range.lowerBound >= 0, gap.range.upperBound.isFinite, !gap.range.isEmpty else { return }
            let sameReason = { (item: CoverageGap) in item.source == gap.source && item.reason == gap.reason }
            let target = gaps.lastIndex {
                sameReason($0) && $0.range.lowerBound <= gap.range.upperBound + 0.001
                    && gap.range.lowerBound <= $0.range.upperBound + 0.001
            }
            let fallback = gaps.count >= 64 ? gaps.lastIndex(where: sameReason) : nil
            if let index = target ?? fallback {
                let previous = gaps[index]
                gaps[index] = CoverageGap(source: gap.source,
                                          range: min(previous.range.lowerBound, gap.range.lowerBound)..<max(previous.range.upperBound, gap.range.upperBound),
                                          reason: gap.reason, isExact: previous.isExact && gap.isExact && target != nil)
            } else {
                gaps.append(gap)
            }
        }

        mutating func drain() -> [CoverageGap] {
            defer { gaps.removeAll(keepingCapacity: true) }
            return gaps.sorted { $0.range.lowerBound < $1.range.lowerBound }
        }

        mutating func popFirst() -> CoverageGap? {
            guard let first = gaps.indices.min(by: { gaps[$0].range.lowerBound < gaps[$1].range.lowerBound }) else {
                return nil
            }
            return gaps.remove(at: first)
        }
    }

    private final class CoverageChannel: Sendable {
        private struct State {
            var buffer = CoverageBuffer()
            var delivering: CoverageGap?
            var closed = false
        }

        private let state = OSAllocatedUnfairLock(initialState: State())
        private let signal: AsyncStream<Void>.Continuation

        init(signal: AsyncStream<Void>.Continuation) { self.signal = signal }

        func report(_ gaps: [CoverageGap]) {
            guard !gaps.isEmpty else { return }
            state.withLock { state in
                guard !state.closed else { return }
                for gap in gaps { state.buffer.append(gap) }
            }
            signal.yield(())
        }

        func deliver(to callback: @Sendable (CoverageGap) async -> Void) async {
            while let gap = takeNext() {
                await callback(gap)
                state.withLock { $0.delivering = nil }
            }
        }

        private func takeNext() -> CoverageGap? {
            state.withLock {
                guard !$0.closed else { return nil }
                $0.delivering = $0.buffer.popFirst()
                return $0.delivering
            }
        }

        func takeOutstanding() -> [CoverageGap] {
            state.withLock {
                $0.closed = true
                let delivering = $0.delivering.map { [$0] } ?? []
                $0.delivering = nil
                return delivering + $0.buffer.drain()
            }
        }

        func finish() { signal.finish() }
    }

    struct Segment: Sendable {
        let source: AudioSource
        let slots: [Int]
        let overlap: Range<Double>
        let start: Double
        let lanes: [[Float]]

        var end: Double { start + Double(lanes.first?.count ?? 0) / Double(OverlapSeparationModel.sampleRate) }
    }

    struct AudioBuffer: Sendable {
        struct Block: Sendable {
            let start: Double
            let rate: Double
            let samples: [Float]

            var end: Double { start + Double(samples.count) / rate }
        }

        private(set) var blocks: [Block] = []
        var end: Double? { blocks.last?.end }
        var start: Double? { blocks.first?.start }

        @discardableResult
        mutating func append(_ block: Block) -> Bool {
            let continuous = blocks.last.map {
                $0.rate == block.rate && abs($0.end - block.start) <= 0.000_01
            } ?? true
            if !continuous { blocks.removeAll(keepingCapacity: true) }
            blocks.append(block)
            let cutoff = block.end - 12
            blocks.removeAll { $0.end <= cutoff }
            if blocks.count > 32 { blocks.removeFirst(blocks.count - 32) }
            return continuous
        }

        func slices(in range: Range<Double>) -> (start: Double, rate: Double, samples: [ArraySlice<Float>])? {
            guard let first = blocks.first else { return nil }
            let rate = first.rate
            var start: Double?
            let slices = blocks.compactMap { block -> ArraySlice<Float>? in
                guard block.end > range.lowerBound, block.start < range.upperBound else { return nil }
                let lower = max(0, Int(((range.lowerBound - block.start) * rate).rounded()))
                let upper = min(block.samples.count, Int(((range.upperBound - block.start) * rate).rounded()))
                guard lower < upper else { return nil }
                if start == nil { start = block.start + Double(lower) / rate }
                return block.samples[lower..<upper]
            }
            guard let start else { return nil }
            return (start, rate, slices)
        }
    }

    private struct SourceInput {
        var audio = AudioBuffer()
        var gate = OverlapRegionGate()
        var pending: [OverlapRegionGate.Region] = []
    }

    private struct Input {
        var closed = false
        var generations: [AudioSource: UInt64] = [:]
        var sources: [AudioSource: SourceInput] = [:]
        var lastAudioEnds: [AudioSource: Double] = [:]
        var jobs: [Job] = []
        var inFlight: Job?
    }

    private struct Job: Sendable {
        let id = UUID()
        let enqueuedAt = ContinuousClock.now
        let source: AudioSource
        let generation: UInt64
        let region: OverlapRegionGate.Region
        let start: Double
        let sampleRate: Double
        let samples: [ArraySlice<Float>]

        func gap(_ reason: CoverageGap.Reason) -> CoverageGap {
            CoverageGap(source: source, range: region.overlap, reason: reason)
        }
    }

    private final class Control: Sendable {
        private struct State {
            var stage = Status.ready
            var lastStatus = Status.ready
            var budget = OverlapCPUBudget()
            var wall = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            var cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
        }

        private let state = OSAllocatedUnfairLock(initialState: State())
        private let allowed = Atomic(true)
        private let finished = Atomic(false)
        private let status: AsyncStream<Status>.Continuation

        init(status: AsyncStream<Status>.Continuation) { self.status = status }
        var acceptsWork: Bool { allowed.load(ordering: .relaxed) }
        var isFinished: Bool { finished.load(ordering: .acquiring) }

        func complete() { finished.store(true, ordering: .releasing) }

        var blockingReason: CoverageGap.Reason? {
            state.withLock {
                if $0.stage == .unavailable { return .modelFailure }
                return $0.budget.paused ? .cpuPressure : nil
            }
        }

        func waitForWork(until deadline: ContinuousClock.Instant) async throws -> CoverageGap.Reason? {
            while true {
                sample()
                guard let reason = blockingReason else { return nil }
                guard reason == .cpuPressure, ContinuousClock.now < deadline else { return reason }
                try await Task.sleep(for: .milliseconds(250))
            }
        }

        func setStage(_ newStage: Status) {
            state.withLock {
                $0.stage = newStage
                publish(&$0)
            }
        }

        func sample() {
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            state.withLock { state in
                guard now >= state.wall, now - state.wall >= 1_000_000_000 else { return }
                let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
                let fraction = cpu >= state.cpu ? Double(cpu - state.cpu) / Double(now - state.wall) : 0
                let thermal = ProcessInfo.processInfo.thermalState
                state.budget.record(fractionOfOneCore: fraction, thermallyLimited: thermal == .serious || thermal == .critical)
                state.wall = now
                state.cpu = cpu
                publish(&state)
            }
        }

        private func publish(_ state: inout State) {
            let next = state.stage == .unavailable ? .unavailable : state.budget.paused ? .paused : state.stage
            allowed.store(next != .paused && next != .unavailable, ordering: .relaxed)
            if state.lastStatus != next {
                state.lastStatus = next
                status.yield(next)
            }
        }
    }

    private static let queueCapacity = 6
    private let input = OSAllocatedUnfairLock(initialState: Input())
    private let control: Control
    private let signal: AsyncStream<Void>.Continuation
    private let coverage: CoverageChannel
    private let worker: Task<Void, Never>
    private let statusWorker: Task<Void, Never>
    private let coverageWorker: Task<Void, Never>
    private let completion: Task<Void, Never>

    var acceptsWork: Bool { !worker.isCancelled && control.acceptsWork }
    var isFinished: Bool { control.isFinished }

    init(
        onStatus: @escaping @Sendable (Status) async -> Void = { _ in },
        onCoverageGap: @escaping @Sendable (CoverageGap) async -> Void = { _ in },
        onSegment: @escaping @Sendable (Segment) async -> Void
    ) {
        let (jobs, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let (updates, status) = AsyncStream.makeStream(of: Status.self, bufferingPolicy: .bufferingNewest(4))
        let (gaps, gapSignal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let control = Control(status: status)
        let coverage = CoverageChannel(signal: gapSignal)
        self.control = control
        self.signal = signal
        self.coverage = coverage
        statusWorker = Task.detached(priority: .background) {
            for await update in updates { await onStatus(update) }
        }
        coverageWorker = Task.detached(priority: .background) {
            for await _ in gaps {
                try? await Task.sleep(for: .milliseconds(150))
                await coverage.deliver(to: onCoverageGap)
            }
            await coverage.deliver(to: onCoverageGap)
        }
        worker = Task.detached(priority: .background) { [input] in
            var idleUnloadTask: Task<Void, Never>?
            defer {
                idleUnloadTask?.cancel()
                status.finish()
                coverage.finish()
            }
            var model: OverlapSeparationModel?
            var pacer = WindowPacer()
            var lastActiveAt = ContinuousClock.now
            var iterator = jobs.makeAsyncIterator()
            while !Task.isCancelled, await iterator.next() != nil {
                idleUnloadTask?.cancel()
                idleUnloadTask = nil
                var processedJob = false
                while !Task.isCancelled, let job = Self.takeJob(input: input) {
                    processedJob = true
                    defer { _ = Self.release(job, input: input) }
                    let report = { (reason: CoverageGap.Reason) in
                        input.withLock {
                            guard $0.inFlight?.id == job.id else { return }
                            coverage.report([job.gap(reason)])
                            $0.inFlight = nil
                        }
                    }
                    do {
                        let cpuDeadline = job.enqueuedAt.advanced(by: .seconds(4))
                        if let reason = try await control.waitForWork(until: cpuDeadline) { report(reason); continue }
                        if model == nil {
                            control.setStage(.loading)
                            model = try await OverlapSeparationModel.load()
                            try Task.checkCancellation()
                            control.setStage(.ready)
                        }
                        guard let model, let samples = Self.resample(job.samples.flatMap { $0 }, from: job.sampleRate) else {
                            report(.audioDiscontinuity)
                            continue
                        }
                        let lanes = try await Self.separate(samples, model: model, pacer: &pacer) {
                            guard !Task.isCancelled, Self.isCurrent(job, input: input) else { return false }
                            return try await control.waitForWork(until: cpuDeadline) == nil
                        }
                        guard let lanes, !Task.isCancelled, control.acceptsWork, Self.isCurrent(job, input: input) else {
                            report(control.blockingReason ?? (Task.isCancelled ? .sessionEnded : .audioDiscontinuity))
                            continue
                        }
                        guard Self.release(job, input: input) else { continue }
                        await onSegment(Segment(source: job.source, slots: job.region.slots, overlap: job.region.overlap,
                                                start: job.start, lanes: lanes))
                    } catch {
                        if Task.isCancelled { report(.sessionEnded); break }
                        if model == nil {
                            control.setStage(.unavailable)
                            EchoLog.speech.error("Overlap separation unavailable: \(error.localizedDescription, privacy: .private)")
                        }
                        report(.modelFailure)
                    }
                }
                if processedJob {
                    lastActiveAt = .now
                } else if model != nil, ContinuousClock.now >= lastActiveAt.advanced(by: .seconds(90)) {
                    model = nil
                }
                if model != nil, !Task.isCancelled {
                    let delay = max(Duration.zero, ContinuousClock.now.duration(to: lastActiveAt.advanced(by: .seconds(90))))
                    idleUnloadTask = Task {
                        try? await Task.sleep(for: delay)
                        if !Task.isCancelled { signal.yield(()) }
                    }
                }
            }
        }
        completion = Task.detached(priority: .background) { [worker, statusWorker, coverageWorker] in
            await worker.value
            await statusWorker.value
            await coverageWorker.value
            control.complete()
        }
    }

    deinit { cancel() }

    func append(samples: [Float], source: AudioSource, start: Double, sampleRate: Double) {
        guard start.isFinite, start >= 0, sampleRate.isFinite, sampleRate > 0, !samples.isEmpty else { return }
        guard (4_000...96_000).contains(sampleRate), Double(samples.count) <= sampleRate * 2 else {
            let end = start + Double(samples.count) / sampleRate
            if end.isFinite { coverage.report([.init(source: source, range: start..<end, reason: .audioDiscontinuity)]) }
            return
        }
        control.sample()
        let reason = control.blockingReason
        input.withLock { input in
            guard !input.closed else { return }
            var update = InputUpdate()
            var stream = input.sources.removeValue(forKey: source) ?? SourceInput()
            if let last = input.lastAudioEnds[source], start - last > 0.000_01 {
                update.gaps.append(.init(source: source, range: last..<start, reason: .audioDiscontinuity))
            }
            let block = AudioBuffer.Block(start: start, rate: sampleRate, samples: samples)
            input.lastAudioEnds[source] = block.end
            if !stream.audio.append(block) {
                update.gaps += Self.unresolved(&stream, source: source, reason: .audioDiscontinuity)
                stream.gate = OverlapRegionGate()
                stream.pending.removeAll()
                input.generations[source, default: 0] &+= 1
            }
            Self.collect(from: &stream, source: source, into: &input, update: &update, blockingReason: reason)
            input.sources[source] = stream
            publish(update)
        }
    }

    func observe(source: AudioSource, frames: [OverlapActivity], through: Double) {
        let reason = control.blockingReason
        input.withLock { input in
            guard !input.closed else { return }
            var stream = input.sources.removeValue(forKey: source) ?? SourceInput()
            let observations = stream.gate.observe(frames, through: through)
            stream.pending.append(contentsOf: observations.regions)
            var update = InputUpdate(gaps: observations.crowded.map {
                CoverageGap(source: source, range: $0, reason: .threeOrMoreSpeakers)
            })
            Self.collect(from: &stream, source: source, into: &input, update: &update, blockingReason: reason)
            input.sources[source] = stream
            publish(update)
        }
    }

    func reset(source: AudioSource) {
        input.withLock { input in
            guard !input.closed else { return }
            input.generations[source, default: 0] &+= 1
            var gaps: [CoverageGap] = []
            if var stream = input.sources.removeValue(forKey: source) {
                gaps += Self.unresolved(&stream, source: source, reason: .audioDiscontinuity)
            }
            input.jobs.removeAll { job in
                guard job.source == source else { return false }
                gaps.append(job.gap(.audioDiscontinuity))
                return true
            }
            coverage.report(gaps)
        }
    }

    func finish() {
        let reason = control.blockingReason
        input.withLock { input in
            guard !input.closed else { return }
            input.closed = true
            var update = InputUpdate()
            let sources = input.sources
            input.sources.removeAll()
            for (source, var stream) in sources {
                if let region = stream.gate.finish(through: stream.audio.end ?? 0) {
                    stream.pending.append(region)
                }
                if let crowded = stream.gate.closeCrowd() {
                    update.gaps.append(.init(source: source, range: crowded, reason: .threeOrMoreSpeakers))
                }
                Self.collect(from: &stream, source: source, into: &input, update: &update,
                             blockingReason: reason, finishing: true)
            }
            publish(update)
        }
        signal.finish()
    }

    func waitUntilFinished() async {
        await completion.value
    }

    @discardableResult
    func cancel() -> [CoverageGap] {
        let gaps = input.withLock { input -> [CoverageGap] in
            input.closed = true
            var gaps = input.jobs.map { $0.gap(.sessionEnded) }
            if let active = input.inFlight { gaps.append(active.gap(.sessionEnded)) }
            for (source, var stream) in input.sources {
                gaps += Self.unresolved(&stream, source: source, reason: .sessionEnded)
            }
            input.inFlight = nil
            input.jobs.removeAll()
            input.sources.removeAll()
            return gaps
        }
        worker.cancel()
        signal.finish()
        return gaps + coverage.takeOutstanding()
    }

    private struct InputUpdate {
        var enqueued = false
        var gaps: [CoverageGap] = []
    }

    private func publish(_ update: InputUpdate) {
        coverage.report(update.gaps)
        if update.enqueued { signal.yield(()) }
    }

    private static func takeJob(input: OSAllocatedUnfairLock<Input>) -> Job? {
        input.withLock { input in
            guard !input.jobs.isEmpty else { return nil }
            let job = input.jobs.removeFirst()
            input.inFlight = job
            return job
        }
    }

    @discardableResult
    private static func release(_ job: Job, input: OSAllocatedUnfairLock<Input>) -> Bool {
        input.withLock {
            guard $0.inFlight?.id == job.id else { return false }
            $0.inFlight = nil
            return true
        }
    }

    private static func isCurrent(_ job: Job, input: OSAllocatedUnfairLock<Input>) -> Bool {
        input.withLock { $0.generations[job.source, default: 0] == job.generation && $0.inFlight?.id == job.id }
    }

    private static func unresolved(
        _ stream: inout SourceInput, source: AudioSource, reason: CoverageGap.Reason
    ) -> [CoverageGap] {
        var regions = stream.pending
        if let active = stream.gate.finish(through: stream.audio.end ?? 0) { regions.append(active) }
        var gaps = regions.map { CoverageGap(source: source, range: $0.overlap, reason: reason) }
        if let crowded = stream.gate.closeCrowd() {
            gaps.append(.init(source: source, range: crowded, reason: .threeOrMoreSpeakers))
        }
        return gaps
    }

    private static func collect(
        from stream: inout SourceInput, source: AudioSource, into input: inout Input, update: inout InputUpdate,
        blockingReason: CoverageGap.Reason?, finishing: Bool = false
    ) {
        let audio = stream.audio
        let generation = input.generations[source, default: 0]
        stream.pending.removeAll { region in
            if blockingReason == .modelFailure {
                update.gaps.append(.init(source: source, range: region.overlap, reason: .modelFailure))
                return true
            }
            let end = audio.end ?? 0
            if !finishing && region.context.upperBound > end + 0.000_1 { return false }
            let availableStart = max(region.overlap.lowerBound, audio.start ?? end)
            let availableEnd = min(region.overlap.upperBound, end)
            guard availableEnd - availableStart >= 0.000_1,
                  let pcm = audio.slices(in: region.context.lowerBound..<min(end, region.context.upperBound)) else {
                update.gaps.append(.init(source: source, range: region.overlap, reason: .audioDiscontinuity))
                return true
            }
            if availableStart - region.overlap.lowerBound >= 0.000_1 {
                update.gaps.append(.init(source: source, range: region.overlap.lowerBound..<availableStart, reason: .audioDiscontinuity))
            }
            if region.overlap.upperBound - availableEnd >= 0.000_1 {
                update.gaps.append(.init(source: source, range: availableEnd..<region.overlap.upperBound, reason: .audioDiscontinuity))
            }
            let clipped = OverlapRegionGate.Region(slots: region.slots, overlap: availableStart..<availableEnd,
                                                  context: region.context)
            let item = Job(source: source, generation: generation, region: clipped,
                           start: pcm.start, sampleRate: pcm.rate, samples: pcm.samples)
            if input.jobs.count < queueCapacity {
                input.jobs.append(item)
                update.enqueued = true
            } else {
                update.gaps.append(item.gap(blockingReason ?? .queueOverflow))
            }
            return true
        }
        if stream.pending.count > queueCapacity {
            let excess = stream.pending.count - queueCapacity
            update.gaps += stream.pending.suffix(excess).map {
                CoverageGap(source: source, range: $0.overlap, reason: .queueOverflow)
            }
            stream.pending.removeLast(excess)
        }
    }

    static func resample(_ samples: [Float], from sampleRate: Double) -> [Float]? {
        let rate = Double(OverlapSeparationModel.sampleRate)
        guard !samples.isEmpty, (4_000...96_000).contains(sampleRate) else { return nil }
        if sampleRate == rate { return samples }
        let count = Int((Double(samples.count) * rate / sampleRate).rounded())
        guard count > 0,
              let oldFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let newFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let converter = AVAudioConverter(from: oldFormat, to: newFormat),
              let source = AVAudioPCMBuffer(pcmFormat: oldFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = AVAudioPCMBuffer(pcmFormat: newFormat, frameCapacity: AVAudioFrameCount(count + 128)),
              let sourceData = source.floatChannelData?[0], let outputData = output.floatChannelData?[0]
        else { return nil }

        converter.primeMethod = .normal
        source.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { pointer in
            if let baseAddress = pointer.baseAddress { sourceData.update(from: baseAddress, count: pointer.count) }
        }

        var accumulated: [Float] = []
        accumulated.reserveCapacity(count + 128)
        var consumed = false
        while true {
            output.frameLength = output.frameCapacity
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, inputStatus in
                if consumed {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                consumed = true
                inputStatus.pointee = .haveData
                return source
            }
            guard status != .error else { return nil }
            let produced = Int(output.frameLength)
            if produced > 0 {
                accumulated.append(contentsOf: UnsafeBufferPointer(start: outputData, count: produced))
            }
            if status == .endOfStream || (consumed && produced == 0) || accumulated.count > count + 256 {
                break
            }
        }

        let available = accumulated.count
        guard available > 0, abs(available - count) <= 64 else { return nil }
        if available > count {
            accumulated.removeLast(available - count)
        } else if available < count {
            accumulated.append(contentsOf: repeatElement(0, count: count - available))
        }
        return accumulated
    }

    private static let window = OverlapSeparationModel.sampleCount
    private static let hop = window / 2
    private static let fade = (0..<hop).map { position -> Float in
        let sine = sin(Double(position) * .pi / Double(2 * (hop - 1)))
        return Float(sine * sine)
    }

    private struct WindowPacer {
        var next: ContinuousClock.Instant?

        func wait() async throws {
            if let next, ContinuousClock.now < next {
                try await Task.sleep(until: next, clock: .continuous)
            }
        }

        mutating func record(cpuSince cpu: UInt64, wallSince wall: UInt64) {
            let delay = OverlapCPUBudget.pacingDelay(
                cpuSeconds: Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID) - cpu) / 1_000_000_000,
                wallSeconds: Double(clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - wall) / 1_000_000_000
            )
            next = delay > 0 ? .now.advanced(by: .seconds(delay)) : nil
        }
    }

    static func inferenceWindowCount(sampleCount: Int, window: Int, hop: Int) -> Int {
        guard sampleCount > 0 else { return 0 }
        return 1 + (max(0, sampleCount - window) + hop - 1) / hop
    }

    private static func separate(
        _ samples: [Float], model: OverlapSeparationModel, pacer: inout WindowPacer, permitsWork: () async throws -> Bool
    ) async throws -> [[Float]]? {
        var output = [Array<Float>(), Array<Float>()]
        for lane in 0..<2 { output[lane].reserveCapacity(samples.count) }
        var previous: [[Float]]?
        let windows = inferenceWindowCount(sampleCount: samples.count, window: window, hop: hop)
        for index in 0..<windows {
            try await pacer.wait()
            guard try await permitsWork() else { return nil }
            let offset = index * hop
            let wall = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let cpu = clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)
            let observed = min(window, samples.count - offset)
            var input = Array(repeating: Float.zero, count: window)
            input.replaceSubrange(0..<observed, with: samples[offset..<(offset + observed)])
            var lanes = try model.separate(input, observedSamples: observed)
            let emitted = min(hop, observed)
            if let previous {
                align(&lanes, to: previous, count: emitted)
                for lane in 0..<2 {
                    for frame in 0..<emitted {
                        output[lane].append(previous[lane][hop + frame] * (1 - fade[frame]) + lanes[lane][frame] * fade[frame])
                    }
                }
            } else {
                for lane in 0..<2 { output[lane].append(contentsOf: lanes[lane].prefix(emitted)) }
            }
            if index == windows - 1 {
                for lane in 0..<2 { output[lane].append(contentsOf: lanes[lane][emitted..<observed]) }
            }
            previous = lanes
            pacer.record(cpuSince: cpu, wallSince: wall)
        }
        return try await permitsWork() ? output : nil
    }

    private static func align(_ lanes: inout [[Float]], to prior: [[Float]], count: Int) {
        func correlation(_ previous: Int, _ current: Int) -> Double {
            var product = 0.0
            var previousPower = 0.0
            var currentPower = 0.0
            for frame in 0..<count {
                let a = Double(prior[previous][hop + frame])
                let b = Double(lanes[current][frame])
                product += a * b
                previousPower += a * a
                currentPower += b * b
            }
            let scale = sqrt(previousPower * currentPower)
            return scale > 1e-8 ? product / scale : 0
        }
        let straight = [correlation(0, 0), correlation(1, 1)]
        let reverse = [correlation(0, 1), correlation(1, 0)]
        let swap = abs(reverse[0]) + abs(reverse[1]) >= abs(straight[0]) + abs(straight[1]) + 0.05
        if swap { lanes.swapAt(0, 1) }
        let selected = swap ? reverse : straight
        for lane in 0..<2 where selected[lane] < -0.15 {
            for frame in lanes[lane].indices { lanes[lane][frame] = -lanes[lane][frame] }
        }
    }
}
