import AVFoundation
import Foundation
import os

enum ReadinessAudioProbe {
    private struct Measurement {
        var peak: Float = 0
        var frames: UInt64 = 0
        var levelSamples = 0
    }

    static func seesSignal(from source: AudioSource, deviceUID: String?, bundleID: String?) async throws -> Bool {
        let worker = Task.detached(priority: .userInitiated) {
            let measurement = OSAllocatedUnfairLock(initialState: Measurement())
            let observeLevel = { (level: Float) in
                measurement.withLock {
                    $0.peak = max($0.peak, level)
                    $0.levelSamples += 1
                }
            }
            let observeBuffer = { (buffer: AVAudioPCMBuffer) in
                measurement.withLock { $0.frames += UInt64(buffer.frameLength) }
            }
            let microphone = source == .microphone ? MicCapture() : nil
            let systemAudio = source == .system ? SystemAudioTap() : nil
            defer {
                microphone?.stop()
                systemAudio?.stop()
            }

            try Task.checkCancellation()
            if let microphone {
                microphone.onBuffer = observeBuffer
                microphone.onLevel = observeLevel
                try microphone.start(voiceProcessing: false, deviceUID: deviceUID)
            }
            if let systemAudio {
                systemAudio.onBuffer = observeBuffer
                systemAudio.onLevel = observeLevel
                try systemAudio.start(muteOutput: false, bundleID: bundleID)
            }
            let threshold: Float = source == .microphone ? 0.16 : 0.035
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(150))
                let summary = measurement.withLock { $0 }
                if summary.frames > 0 && summary.peak > threshold {
                    EchoLog.audio.info(
                        "Readiness probe (source=\(source.rawValue, privacy: .public), frames=\(summary.frames, privacy: .public), levelSamples=\(summary.levelSamples, privacy: .public), peak=\(summary.peak, privacy: .public))"
                    )
                    return true
                }
            }
            let summary = measurement.withLock { $0 }
            EchoLog.audio.info(
                "Readiness probe (source=\(source.rawValue, privacy: .public), frames=\(summary.frames, privacy: .public), levelSamples=\(summary.levelSamples, privacy: .public), peak=\(summary.peak, privacy: .public))"
            )
            return summary.frames > 0 && summary.peak > threshold
        }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: {
            worker.cancel()
        }
    }
}
