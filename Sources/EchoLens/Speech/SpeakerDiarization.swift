import Accelerate
import AVFoundation
import FluidAudio
import os

final class SpeakerDiarization: Sendable {
    enum Status: Sendable {
        case ready, finished, unavailable
    }

    typealias Update = @MainActor @Sendable (AudioSource, [SpeakerTimeline.Turn], Double, Double) -> Void
    typealias StatusUpdate = @MainActor @Sendable (Status) -> Void

    private struct Packet: Sendable {
        let source: AudioSource
        let sampleRate: Double
        let start: Double
        let usesFloat: Bool
        var floats: [Float] = []
        var integers: [Int16] = []

        var frameCount: Int { floats.count + integers.count }
        var end: Double { start + Double(frameCount) / sampleRate }
    }

    private struct SourceInput: Sendable {
        var closed = false
        var pending: Packet?
        var clockNanos: UInt64 = 0
    }

    private let micInput = OSAllocatedUnfairLock(initialState: SourceInput())
    private let systemInput = OSAllocatedUnfairLock(initialState: SourceInput())
    private static let modelDownload = OSAllocatedUnfairLock<Task<Void, Error>?>(initialState: nil)
    private static let cachedModel = OSAllocatedUnfairLock<LSEENDModel?>(uncheckedState: nil)
    private let continuation: AsyncStream<Packet>.Continuation
    private let worker: Task<Void, Never>

    init(
        overlap: OverlapSeparation? = nil,
        tracksSpeakerTurns: Bool = true,
        onUpdate: @escaping Update,
        onStatus: @escaping StatusUpdate
    ) {
        // Keep a generous buffer while preserving bounded memory if the diarizer stalls.
        let (stream, continuation) = AsyncStream.makeStream(
            of: Packet.self, bufferingPolicy: .bufferingNewest(64)
        )
        self.continuation = continuation
        let micLock = micInput
        let sysLock = systemInput
        worker = Task.detached(priority: .utility) {
            defer {
                micLock.withLock {
                    $0.closed = true
                    $0.pending = nil
                }
                sysLock.withLock {
                    $0.closed = true
                    $0.pending = nil
                }
                continuation.finish()
            }
            do {
                try await Self.analyze(
                    stream,
                    overlap: overlap,
                    tracksSpeakerTurns: tracksSpeakerTurns,
                    onUpdate: onUpdate,
                    onStatus: onStatus
                )
                if !Task.isCancelled { await onStatus(.finished) }
            } catch {
                if !Task.isCancelled {
                    EchoLog.speech.error("Speaker model unavailable: \(error.localizedDescription, privacy: .private)")
                    await onStatus(.unavailable)
                }
            }
        }
    }

    deinit { cancel() }

    private func input(for source: AudioSource) -> OSAllocatedUnfairLock<SourceInput> {
        source == .microphone ? micInput : systemInput
    }

    func audioEnd(for source: AudioSource) -> Double {
        let nanos = input(for: source).withLock { $0.clockNanos }
        return Double(nanos) / 1_000_000_000
    }

    func append(_ buffer: AVAudioPCMBuffer, from source: AudioSource) {
        let rate = buffer.format.sampleRate
        let count = Int(buffer.frameLength)
        guard rate.isFinite, rate >= 1, count > 0 else { return }
        guard buffer.floatChannelData?[0] != nil || buffer.int16ChannelData?[0] != nil else { return }
        let stride = buffer.stride
        let usesFloat = buffer.floatChannelData?[0] != nil
        let duration = UInt64((Double(count) / rate * 1_000_000_000).rounded())

        input(for: source).withLockUnchecked { input in
            guard !input.closed else { return }
            let float = buffer.floatChannelData?[0]
            let int16 = buffer.int16ChannelData?[0]
            let nanos = input.clockNanos
            input.clockNanos &+= duration
            let start = Double(nanos) / 1_000_000_000

            var packet = input.pending
                ?? Packet(source: source, sampleRate: rate, start: start, usesFloat: usesFloat)
            input.pending = nil
            if packet.sampleRate != rate || packet.usesFloat != usesFloat || abs(packet.end - start) > 0.000_001 {
                if packet.frameCount > 0 {
                    continuation.yield(packet)
                }
                packet = Packet(source: source, sampleRate: rate, start: start, usesFloat: usesFloat)
            }
            let batchFrames = Int(rate * 0.5)
            if let float, stride == 1 {
                if packet.floats.isEmpty { packet.floats.reserveCapacity(max(batchFrames, count)) }
                packet.floats.append(contentsOf: UnsafeBufferPointer(start: float, count: count))
            } else if let float {
                if packet.floats.isEmpty { packet.floats.reserveCapacity(max(batchFrames, count)) }
                for index in 0..<count { packet.floats.append(float[index * stride]) }
            } else if let int16, stride == 1 {
                if packet.integers.isEmpty { packet.integers.reserveCapacity(max(batchFrames, count)) }
                packet.integers.append(contentsOf: UnsafeBufferPointer(start: int16, count: count))
            } else if let int16 {
                if packet.integers.isEmpty { packet.integers.reserveCapacity(max(batchFrames, count)) }
                for index in 0..<count { packet.integers.append(int16[index * stride]) }
            }
            if packet.frameCount >= batchFrames {
                continuation.yield(packet)
            } else {
                input.pending = packet
            }
        }
    }

    func finish() {
        closeInput(flush: true)
    }

    func cancel() {
        worker.cancel()
        closeInput(flush: false)
    }

    private func closeInput(flush: Bool) {
        for source in AudioSource.allCases {
            input(for: source).withLock { input in
                guard !input.closed else { return }
                input.closed = true
                if flush, let packet = input.pending, packet.frameCount > 0 {
                    continuation.yield(packet)
                }
                input.pending = nil
            }
        }
        continuation.finish()
    }

    private final class StreamResampler {
        let sourceRate: Double
        let targetRate: Double
        private let inputFormat: AVAudioFormat
        private let outputFormat: AVAudioFormat
        private let converter: AVAudioConverter
        private var inputBuffer: AVAudioPCMBuffer?
        private var outputBuffer: AVAudioPCMBuffer?

        init?(sourceRate: Double, targetRate: Double) {
            guard sourceRate > 0, targetRate > 0, abs(sourceRate - targetRate) >= 1.0,
                  let inputFormat = AVAudioFormat(standardFormatWithSampleRate: sourceRate, channels: 1),
                  let outputFormat = AVAudioFormat(standardFormatWithSampleRate: targetRate, channels: 1),
                  let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
                return nil
            }
            converter.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
            self.sourceRate = sourceRate
            self.targetRate = targetRate
            self.inputFormat = inputFormat
            self.outputFormat = outputFormat
            self.converter = converter
        }

        func resample(_ samples: [Float]) -> [Float]? {
            guard !samples.isEmpty else { return [] }
            let frameCount = AVAudioFrameCount(samples.count)
            let inBuffer: AVAudioPCMBuffer
            if let existing = inputBuffer, existing.frameCapacity >= frameCount {
                inBuffer = existing
            } else {
                guard let allocated = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: frameCount) else {
                    return nil
                }
                inputBuffer = allocated
                inBuffer = allocated
            }
            inBuffer.frameLength = frameCount
            guard let inPtr = inBuffer.floatChannelData?[0] else { return nil }
            samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    inPtr.update(from: base, count: samples.count)
                }
            }

            let outCapacity = max(
                AVAudioFrameCount(ceil(Double(samples.count) * targetRate / sourceRate)) + 64,
                64
            )
            let outBuffer: AVAudioPCMBuffer
            if let existing = outputBuffer, existing.frameCapacity >= outCapacity {
                existing.frameLength = existing.frameCapacity
                outBuffer = existing
            } else {
                guard let allocated = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: outCapacity) else {
                    return nil
                }
                outputBuffer = allocated
                outBuffer = allocated
            }

            var provided = false
            var error: NSError?
            let status = converter.convert(to: outBuffer, error: &error) { _, inputStatus in
                if provided {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                inputStatus.pointee = .haveData
                return inBuffer
            }
            guard status != .error else { return nil }
            let outCount = Int(outBuffer.frameLength)
            guard outCount > 0, let outPtr = outBuffer.floatChannelData?[0] else { return [] }
            return Array(UnsafeBufferPointer(start: outPtr, count: outCount))
        }

        func drain() -> [Float] {
            guard let outBuffer = outputBuffer ?? AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 256) else {
                return []
            }
            outputBuffer = outBuffer
            outBuffer.frameLength = outBuffer.frameCapacity
            var error: NSError?
            let status = converter.convert(to: outBuffer, error: &error) { _, inputStatus in
                inputStatus.pointee = .endOfStream
                return nil
            }
            guard status != .error, outBuffer.frameLength > 0, let outPtr = outBuffer.floatChannelData?[0] else {
                return []
            }
            return Array(UnsafeBufferPointer(start: outPtr, count: Int(outBuffer.frameLength)))
        }
    }

    private struct Stream {
        let diarizer: LSEENDDiarizer
        let start: Double
        let slotBase: Int
        var end: Double
        var resampler: StreamResampler?

        func publish(
            _ update: DiarizerTimelineUpdate?,
            source: AudioSource,
            overlap: OverlapSeparation?,
            tracksSpeakerTurns: Bool,
            onUpdate: Update
        ) async {
            guard tracksSpeakerTurns || overlap != nil,
                  let chunk = update?.chunkResult,
                  let speakerCount = diarizer.numSpeakers,
                  let frameRate = diarizer.modelFrameHz,
                  speakerCount > 0,
                  frameRate > 0 else { return }
            let frames = chunk.finalizedPredictions.count / speakerCount
            let through = min(end, start + Double(chunk.startFrame + frames) / frameRate)
            var turns: [SpeakerTimeline.Turn] = []
            var activity: [OverlapActivity] = []
            if tracksSpeakerTurns {
                turns.reserveCapacity(frames)
            }
            if overlap != nil {
                activity.reserveCapacity(frames)
            }
            for frame in 0..<frames {
                let frameStart = start + Double(chunk.startFrame + frame) / frameRate
                let frameEnd = min(through, frameStart + 1 / frameRate)
                guard frameEnd > frameStart else { break }
                var active: [Int] = []
                for slot in 0..<speakerCount {
                    let probability = chunk.finalizedPredictions[frame * speakerCount + slot]
                    let index = slotBase + slot
                    if tracksSpeakerTurns, probability >= 0.6 {
                        turns.append(.init(slot: index, start: frameStart, end: frameEnd))
                    }
                    if overlap != nil, probability >= 0.5 { active.append(index) }
                }
                if overlap != nil { activity.append(.init(start: frameStart, end: frameEnd, slots: active)) }
            }
            overlap?.observe(source: source, frames: activity, through: through)
            if tracksSpeakerTurns {
                await onUpdate(source, turns, start, through)
            }
        }
    }

    private static func analyze(
        _ packets: AsyncStream<Packet>,
        overlap: OverlapSeparation?,
        tracksSpeakerTurns: Bool,
        onUpdate: Update,
        onStatus: StatusUpdate
    ) async throws {
        let model = try await loadModel()
        try Task.checkCancellation()
        var config = DiarizerTimelineConfig.default(numSpeakers: 10, frameDurationSeconds: 0.1)
        config.storeSegments = false
        config.maxStoredFrames = 50
        var streams: [AudioSource: Stream] = [:]
        await onStatus(.ready)
        for await packet in packets {
            try Task.checkCancellation()
            let previous = streams[packet.source]
            var stream: Stream
            if let previous, abs(previous.end - packet.start) < 0.000_001 {
                stream = previous
            } else {
                // A dropped chunk breaks the model's clock and speech continuity.
                if previous != nil { overlap?.reset(source: packet.source) }
                let diarizer = try LSEENDDiarizer(model: model, timelineConfig: config)
                let slotBase = previous.map { $0.slotBase + ($0.diarizer.numSpeakers ?? 10) } ?? 0
                stream = Stream(diarizer: diarizer, start: packet.start, slotBase: slotBase, end: packet.start)
            }
            stream.end = packet.end
            let samples: [Float]
            if packet.usesFloat {
                samples = packet.floats
            } else {
                let count = packet.integers.count
                samples = [Float](unsafeUninitializedCapacity: count) { dst, initializedCount in
                    if count > 0, let dstBase = dst.baseAddress {
                        packet.integers.withUnsafeBufferPointer { src in
                            if let srcBase = src.baseAddress {
                                vDSP_vflt16(srcBase, 1, dstBase, 1, vDSP_Length(count))
                                var scale: Float = 1.0 / 32768.0
                                vDSP_vsmul(dstBase, 1, &scale, dstBase, 1, vDSP_Length(count))
                            }
                        }
                    }
                    initializedCount = count
                }
            }
            overlap?.append(samples: samples, source: packet.source, start: packet.start, sampleRate: packet.sampleRate)

            let update: DiarizerTimelineUpdate?
            if let targetRate = stream.diarizer.targetSampleRate,
               abs(packet.sampleRate - Double(targetRate)) >= 1.0 {
                if stream.resampler?.sourceRate != packet.sampleRate {
                    stream.resampler = StreamResampler(sourceRate: packet.sampleRate, targetRate: Double(targetRate))
                }
                if let resampler = stream.resampler, let resampled = resampler.resample(samples) {
                    update = try stream.diarizer.process(samples: resampled, sourceSampleRate: nil)
                } else {
                    update = try stream.diarizer.process(samples: samples, sourceSampleRate: packet.sampleRate)
                }
            } else {
                update = try stream.diarizer.process(samples: samples, sourceSampleRate: nil)
            }
            streams[packet.source] = stream
            await stream.publish(
                update,
                source: packet.source,
                overlap: overlap,
                tracksSpeakerTurns: tracksSpeakerTurns,
                onUpdate: onUpdate
            )
        }
        for (source, stream) in streams {
            try Task.checkCancellation()
            if let drained = stream.resampler?.drain(), !drained.isEmpty {
                try stream.diarizer.addAudio(drained, sourceSampleRate: nil)
            }
            let tail = try stream.diarizer.finalizeSession()
            await stream.publish(
                tail,
                source: source,
                overlap: overlap,
                tracksSpeakerTurns: tracksSpeakerTurns,
                onUpdate: onUpdate
            )
        }
        overlap?.finish()
    }

    private static func loadModel() async throws -> LSEENDModel {
        if let cached = cachedModel.withLockUnchecked({ $0 }) {
            return cached
        }

        let variant = LSEENDVariant.dihard3
        let repo = variant.repo
        let file = variant.fileName(forStep: .step100ms)
        let path = repo.subPath.map { "\($0)/\(file)" } ?? file
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let directory = support.appending(path: "EchoLens/SpeakerModels/\(repo.folderName)", directoryHint: .isDirectory)
        let modelURL = directory.appending(path: path, directoryHint: .isDirectory)
        if FileManager.default.fileExists(atPath: modelURL.path),
           let model = try? LSEENDModel(modelURL: modelURL, computeUnits: .cpuOnly) {
            return cachedModel.withLockUnchecked { cached in
                if let existing = cached { return existing }
                cached = model
                return model
            }
        }

        // The download outlives a short session and resumes any partial files from a previous launch.
        let task = modelDownload.withLock { pending in
            if let pending { return pending }
            let task = Task.detached(priority: .utility) {
                defer { modelDownload.withLock { $0 = nil } }
                try await ModelHub.download(repo, subdirectory: path, to: directory)
            }
            pending = task
            return task
        }
        try await task.value
        try Task.checkCancellation()
        let model = try LSEENDModel(modelURL: modelURL, computeUnits: .cpuOnly)
        return cachedModel.withLockUnchecked { cached in
            if let existing = cached { return existing }
            cached = model
            return model
        }
    }
}
