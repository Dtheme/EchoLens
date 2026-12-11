import Accelerate
import AVFoundation
import Foundation
import os

/// Suppresses speaker→microphone echo in "外放" (speaker) mode.
///
/// `feedReference` is called with system-audio buffers (audio thread A);
/// `processMic` is called with mic buffers (audio thread B) and returns the buffer to
/// send to speech recognition — either unchanged, or smoothly attenuated (15 ms ramp to silence)
/// when the mic content is judged to be echo of the reference. Must be thread-safe and real-time
/// friendly (no allocations / locks held long in the hot path; use os_unfair_lock or atomics).
///
/// Algorithm sketch: keep a short ring of reference envelope (RMS per ~10 ms) for the last ~500 ms;
/// estimate echo coupling gain adaptively while only the reference is active; gate the mic when
/// mic RMS ≲ predicted echo level × (1 + margin), where margin shrinks as `sensitivity` grows.
/// Double-talk: if mic RMS clearly exceeds predicted echo (local speech), pass through.
/// Use a hangover (~250 ms) to avoid chopping word tails, and a 15 ms linear ramp on transitions
/// to eliminate step clicks that trigger ASR hallucinations.
final class EchoGuard: @unchecked Sendable {
    /// When false, `processMic` passes everything through.
    var enabled: Bool {
        get { lock.withLock { state.enabled } }
        set {
            let callback: ((Bool) -> Void)? = lock.withLock {
                state.enabled = newValue
                if !newValue {
                    state.currentGain = 1.0
                    if state.isGated {
                        state.isGated = false
                        state.hangoverRemaining = 0
                        return state.onGateChange
                    }
                }
                return nil
            }
            callback?(false)
        }
    }

    /// 0...1 aggressiveness.
    var sensitivity: Float {
        get { lock.withLock { state.sensitivity } }
        set { lock.withLock { state.sensitivity = newValue } }
    }

    /// Reports gate state changes (true = currently suppressing), any thread.
    var onGateChange: ((Bool) -> Void)? {
        get { lock.withLock { state.onGateChange } }
        set { lock.withLock { state.onGateChange = newValue } }
    }

    // MARK: Private State

    private let lock = OSAllocatedUnfairLock()
    private let poolLock = OSAllocatedUnfairLock()
    private var state = State()
    private let monoPool = MonoBufferPool(slotCount: 16)

    private struct State {
        static let ringCapacity = 50 // 50 × ~10 ms = 500 ms
        static let hangoverSeconds: Float = 0.250
        static let rampSeconds: Float = 0.015
        static let referenceStaleNanos: UInt64 = 600_000_000
        static let refActiveThreshold: Float = 0.006
        static let micNoiseFloor: Float = 0.001

        var enabled = false
        var sensitivity: Float = 0.6
        var onGateChange: ((Bool) -> Void)?

        var refRing = [Float](repeating: 0, count: ringCapacity)
        var refCursor = 0
        var lastRefNanos: UInt64 = 0
        var refBinFrames = 0
        var partialFrames = 0
        var partialEnergy: Float = 0

        var couplingGain: Float = 0.35
        var warmupElapsed: Float = 0
        var hangoverRemaining: Float = 0
        var lastEchoThreshold: Float = 0
        var isGated = false
        var currentGain: Float = 1.0

        mutating func pushReferenceRMS(_ rms: Float, frames: Int) {
            let power = rms.isFinite ? rms * rms : 0
            partialEnergy += power * Float(frames)
            partialFrames += frames
            guard partialFrames == refBinFrames else { return }
            refRing[refCursor] = sqrtf(partialEnergy / Float(refBinFrames))
            refCursor = (refCursor + 1) % Self.ringCapacity
            partialFrames = 0
            partialEnergy = 0
        }

        mutating func clearReference() {
            for i in 0..<Self.ringCapacity {
                refRing[i] = 0
            }
            refCursor = 0
            partialFrames = 0
            partialEnergy = 0
            lastRefNanos = 0
        }

        mutating func resetDSP() {
            clearReference()
            couplingGain = 0.35
            warmupElapsed = 0
            hangoverRemaining = 0
            lastEchoThreshold = 0
            currentGain = 1.0
        }

        func recentReferencePeak(nowNanos: UInt64) -> Float {
            guard lastRefNanos != 0, nowNanos &- lastRefNanos <= Self.referenceStaleNanos else {
                return 0
            }
            var peak = partialFrames > 0 ? sqrtf(partialEnergy / Float(partialFrames)) : 0
            // Recent 250 ms (bins 0..<25) keep full weight; 250..500 ms decay linearly to 0.35.
            for age in 0..<Self.ringCapacity {
                let idx = (refCursor - 1 - age + Self.ringCapacity) % Self.ringCapacity
                let weight: Float = age < 25 ? 1.0 : (1.0 - 0.65 * Float(age - 24) / 25.0)
                let weighted = refRing[idx] * weight
                if weighted > peak {
                    peak = weighted
                }
            }
            return peak
        }
    }

    init() {}

    func prepare(sampleRate: Double = 48_000) {
        poolLock.withLock {
            monoPool.prepare(sampleRate: sampleRate, initialCapacity: 4800)
        }
    }

    func feedReference(_ buffer: AVAudioPCMBuffer) {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return }
        let sampleRate = buffer.format.sampleRate
        guard sampleRate.isFinite, sampleRate > 0 else { return }
        let binFrames = max(1, Int((sampleRate * 0.010).rounded()))
        let firstFrame = max(0, frameCount - State.ringCapacity * binFrames)
        let nowNanos = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let history = lock.withLock { () -> (reset: Bool, pending: Int, timestamp: UInt64)? in
            guard state.enabled else { return nil }
            let reset = state.refBinFrames != binFrames || firstFrame > 0
                || nowNanos &- state.lastRefNanos > State.referenceStaleNanos
            return (reset, reset ? 0 : state.partialFrames, state.lastRefNanos)
        }
        guard let history else { return }

        // Carry the incomplete 10 ms bin across callbacks, including sub-10 ms device quanta.
        var levels = InlineArray<51, (rms: Float, frames: Int)>(repeating: (0, 0))
        let mono = buffer.format.channelCount == 1 ? buffer.floatChannelData?[0] : nil
        let stride = buffer.stride
        var offset = firstFrame
        var count = min(frameCount - firstFrame, binFrames - history.pending)
        var chunks = 0
        while offset < frameCount {
            var rms: Float = 0
            if let mono {
                vDSP_rmsqv(mono.advanced(by: offset * stride), stride, &rms, vDSP_Length(count))
            } else {
                rms = AudioDownmixer.computeRMS(of: buffer, from: offset, frameCount: count)
            }
            levels[chunks] = (rms, count)
            chunks += 1
            offset += count
            count = min(binFrames, frameCount - offset)
        }

        lock.withLock { [levels, chunks] in
            guard state.enabled, state.lastRefNanos == history.timestamp else { return }
            if history.reset { state.clearReference() }
            state.refBinFrames = binFrames
            for i in 0..<chunks {
                state.pushReferenceRMS(levels[i].rms, frames: levels[i].frames)
            }
            state.lastRefNanos = nowNanos
        }
    }

    func processMic(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return buffer }

        // Single lock check before doing DSP work if disabled.
        let disabledCheck: (enabled: Bool, callback: ((Bool) -> Void)?) = lock.withLock {
            guard state.enabled else {
                state.currentGain = 1.0
                if state.isGated {
                    state.isGated = false
                    state.hangoverRemaining = 0
                    return (false, state.onGateChange)
                }
                return (false, nil)
            }
            return (true, nil)
        }
        guard disabledCheck.enabled else {
            disabledCheck.callback?(false)
            return buffer
        }

        let rawMicRMS = AudioDownmixer.computeRMS(of: buffer)
        let micRMS = rawMicRMS.isFinite ? rawMicRMS : 0
        let sampleRate = max(buffer.format.sampleRate, 1.0)
        let dt = Float(frameCount) / Float(sampleRate)
        let maxDeltaPerSample = 1.0 / max(1.0, Float(sampleRate) * State.rampSeconds)
        let decision: (
            fastPass: Bool,
            gated: Bool,
            startGain: Float,
            targetGain: Float,
            callback: ((Bool) -> Void)?
        ) = lock.withLock {
            guard state.enabled else {
                state.currentGain = 1.0
                if state.isGated {
                    state.isGated = false
                    state.hangoverRemaining = 0
                    return (true, false, 1.0, 1.0, state.onGateChange)
                }
                return (true, false, 1.0, 1.0, nil)
            }

            let s = min(1.0, max(0.0, state.sensitivity))
            let refPeak = state.recentReferencePeak(nowNanos: clock_gettime_nsec_np(CLOCK_UPTIME_RAW))
            let shouldGate: Bool

            if refPeak > State.refActiveThreshold {
                let instantRatio = micRMS / refPeak
                let warmup = state.warmupElapsed < 0.30
                if instantRatio <= min(0.85, state.couplingGain * 1.2) || (warmup && instantRatio <= 0.85) {
                    let alpha: Float = warmup ? 0.20 : 0.08
                    state.couplingGain = min(0.75, max(0.02, state.couplingGain + alpha * (instantRatio - state.couplingGain)))
                } else if instantRatio <= min(0.85, state.couplingGain * 1.35) {
                    // Slow upward adaptation if speaker volume increases while user is quiet.
                    state.couplingGain = min(0.75, max(0.02, state.couplingGain + 0.015 * (instantRatio - state.couplingGain)))
                }
                state.warmupElapsed += dt

                let effectiveCoupling = max(state.couplingGain, 0.05 + 0.12 * s)
                let predictedEcho = refPeak * effectiveCoupling
                // At s=0: 0.90x; s=0.6: 1.86x; s=1.0: 2.50x. Higher sensitivity gates more aggressively.
                let gateMultiplier: Float = 0.90 + 1.60 * s
                let gateThreshold = predictedEcho * gateMultiplier

                if micRMS <= max(gateThreshold, State.micNoiseFloor) {
                    shouldGate = true
                    state.hangoverRemaining = State.hangoverSeconds
                    state.lastEchoThreshold = max(gateThreshold, 0.008)
                } else {
                    // Double-talk breakthrough: local speaker exceeds predicted echo -> pass through immediately.
                    shouldGate = false
                    state.hangoverRemaining = 0
                }
            } else if state.hangoverRemaining > 0 {
                let breakthroughFloor = max(state.lastEchoThreshold, 0.018)
                if micRMS > breakthroughFloor {
                    shouldGate = false
                    state.hangoverRemaining = 0
                } else {
                    shouldGate = true
                    state.hangoverRemaining = max(0, state.hangoverRemaining - dt)
                }
            } else {
                shouldGate = false
            }

            let changed = shouldGate != state.isGated
            state.isGated = shouldGate

            let targetGain: Float = shouldGate ? 0.0 : 1.0
            let startGain = state.currentGain
            let fastPass = startGain == 1.0 && targetGain == 1.0

            let maxTotalDelta = maxDeltaPerSample * Float(frameCount)
            if abs(targetGain - startGain) <= maxTotalDelta {
                state.currentGain = targetGain
            } else if targetGain > startGain {
                state.currentGain = min(1.0, startGain + maxTotalDelta)
            } else {
                state.currentGain = max(0.0, startGain - maxTotalDelta)
            }

            return (fastPass, shouldGate, startGain, targetGain, changed ? state.onGateChange : nil)
        }

        if let callback = decision.callback {
            callback(decision.gated)
        }

        if decision.fastPass {
            return buffer
        }

        guard let outBuffer = poolLock.withLock({
            monoPool.nextBuffer(frameCount: buffer.frameLength, sampleRate: sampleRate)
        }), let dst = outBuffer.floatChannelData?[0] else {
            return buffer
        }

        let startGain = decision.startGain
        let targetGain = decision.targetGain

        if startGain == 0.0 && targetGain == 0.0 {
            memset(dst, 0, frameCount * MemoryLayout<Float>.size)
            return outBuffer
        }

        let isMonoFloat = buffer.format.channelCount == 1
            && buffer.format.commonFormat == .pcmFormatFloat32
            && !buffer.format.isInterleaved

        if isMonoFloat, let src = buffer.floatChannelData?[0] {
            let srcStride = buffer.stride
            if targetGain < startGain {
                for i in 0..<frameCount {
                    let g = max(targetGain, startGain - Float(i + 1) * maxDeltaPerSample)
                    dst[i] = src[i * srcStride] * g
                }
            } else if targetGain > startGain {
                for i in 0..<frameCount {
                    let g = min(targetGain, startGain + Float(i + 1) * maxDeltaPerSample)
                    dst[i] = src[i * srcStride] * g
                }
            } else {
                var gain = targetGain
                vDSP_vsmul(src, vDSP_Stride(srcStride), &gain, dst, 1, vDSP_Length(frameCount))
            }
            return outBuffer
        }

        guard AudioDownmixer.writeMonoFloat32(from: buffer, into: outBuffer, firstChannelOnly: false) else {
            memset(dst, 0, frameCount * MemoryLayout<Float>.size)
            return outBuffer
        }
        if targetGain < startGain {
            for i in 0..<frameCount {
                let g = max(targetGain, startGain - Float(i + 1) * maxDeltaPerSample)
                dst[i] *= g
            }
        } else if targetGain > startGain {
            for i in 0..<frameCount {
                let g = min(targetGain, startGain + Float(i + 1) * maxDeltaPerSample)
                dst[i] *= g
            }
        } else {
            var gain = targetGain
            vDSP_vsmul(dst, 1, &gain, dst, 1, vDSP_Length(frameCount))
        }
        return outBuffer
    }

    func reset() {
        let callback: ((Bool) -> Void)? = lock.withLock {
            state.resetDSP()
            if state.isGated {
                state.isGated = false
                return state.onGateChange
            }
            return nil
        }
        callback?(false)
    }
}
