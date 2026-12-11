import AVFoundation
import os
import Speech

enum OverlapTranscription {
    private struct CollectorState {
        var lines: [OverlapCaptionDeduplication.Line] = []
        var lostAudio = false
    }

    static func recognize(
        _ segment: OverlapSeparation.Segment, selection: LanguageSelection
    ) async -> (lines: [OverlapCaptionDeduplication.Line], needsReview: Bool) {
        guard segment.lanes.count == 2, !Task.isCancelled else { return ([], true) }
        let one: [OverlapCaptionDeduplication.Line]
        let two: [OverlapCaptionDeduplication.Line]
        if selection.concrete == nil {
            // Auto detection already runs two recognizers for each lane.
            one = await recognize(segment.lanes[0], segment: segment, selection: selection)
            two = Task.isCancelled ? [] : await recognize(segment.lanes[1], segment: segment, selection: selection)
        } else {
            async let first = recognize(segment.lanes[0], segment: segment, selection: selection)
            async let second = recognize(segment.lanes[1], segment: segment, selection: selection)
            (one, two) = await (first, second)
        }
        return ((one + two).sorted { $0.audioRange.lowerBound < $1.audioRange.lowerBound }, one.isEmpty || two.isEmpty)
    }

    private static func recognize(
        _ samples: [Float], segment: OverlapSeparation.Segment, selection: LanguageSelection
    ) async -> [OverlapCaptionDeduplication.Line] {
        let pipeline = TranscriptionPipeline(
            source: segment.source,
            selection: selection,
            analyzerOptions: .init(priority: .utility, modelRetention: .whileInUse),
            audioBufferLimit: nil
        )
        let collector = OSAllocatedUnfairLock(initialState: CollectorState())
        pipeline.onCoverageIssue = { _ in
            collector.withLock { $0.lostAudio = true }
        }
        pipeline.onEvent = { event in
            guard event.isFinal, let range = event.audioRange else { return }
            let start = segment.start + range.lowerBound
            let end = min(segment.end, segment.start + range.upperBound)
            let text = LanguageArbiter.sanitizeASRText(event.text, language: event.language)
            let overlap = min(end, segment.overlap.upperBound) - max(start, segment.overlap.lowerBound)
            guard start < end, overlap >= min(0.16, (end - start) * 0.4), !text.isEmpty else { return }
            let line = OverlapCaptionDeduplication.Line(text: text, language: event.language, audioRange: start..<end)
            collector.withLock { $0.lines.append(line) }
        }

        do {
            try await pipeline.start()
            try await feed(samples, to: pipeline)
            await pipeline.stop()
            let result = collector.withLock { $0 }
            return !result.lostAudio && pipeline.speakerTimingIsValid && !Task.isCancelled ? result.lines : []
        } catch {
            await pipeline.stop(discardPendingAudio: true)
            return []
        }
    }

    private static func feed(_ samples: [Float], to pipeline: TranscriptionPipeline) async throws {
        let frameCount = 1_600
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1) else { return }
        var chunkIndex = 0
        for start in stride(from: 0, to: samples.count, by: frameCount) {
            try Task.checkCancellation()
            let count = min(frameCount, samples.count - start)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
                  let output = buffer.floatChannelData?[0] else { continue }
            samples.withUnsafeBufferPointer { input in
                if let baseAddress = input.baseAddress {
                    output.update(from: baseAddress.advanced(by: start), count: count)
                }
            }
            buffer.frameLength = AVAudioFrameCount(count)
            pipeline.append(buffer)
            chunkIndex += 1
            if chunkIndex.isMultiple(of: 4) {
                await Task.yield()
            }
        }
    }
}
