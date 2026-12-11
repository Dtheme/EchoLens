import Accelerate
import Foundation

/// Real-time safe, zero-allocation mono Float32 speech preprocessor.
///
/// Stage 1: 1st-order DC-blocking / 80 Hz high-pass filter to attenuate rumble,
/// desk thumps, HVAC/fan hum, and movie sub-bass prior to ASR.
/// Stage 2: Noise-gated speech automatic gain control (fast attack, gentle release,
/// silence hold/drift toward unity) followed by a C1-smooth soft limiter above 0.85.
///
/// Not internally locked; expected to be driven from a single serial audio context
/// or protected externally.
final class AudioPreprocessor {
    var targetRMS: Float
    var maxGainLinear: Float
    var noiseFloorRMS: Float
    var highPassCutoffHz: Float

    private var prevX: Float = 0
    private var prevY: Float = 0
    private var currentGain: Float = 1.0

    init(
        targetRMS: Float = 0.14,
        maxGainLinear: Float = 6.3,
        noiseFloorRMS: Float = 0.0025,
        highPassCutoffHz: Float = 80.0
    ) {
        self.targetRMS = targetRMS
        self.maxGainLinear = maxGainLinear
        self.noiseFloorRMS = noiseFloorRMS
        self.highPassCutoffHz = highPassCutoffHz
    }

    func reset() {
        prevX = 0
        prevY = 0
        currentGain = 1.0
    }

    /// Replaces any non-finite (`NaN` / `±Inf`) samples with `0` in-place.
    /// Returns `true` if at least one non-finite sample was scrubbed.
    @discardableResult
    static func sanitizeNonFinite(samples: UnsafeMutablePointer<Float>, frameCount: Int) -> Bool {
        guard frameCount > 0 else { return false }
        var scrubbed = false
        for i in 0..<frameCount {
            if !samples[i].isFinite {
                samples[i] = 0
                scrubbed = true
            }
        }
        return scrubbed
    }

    /// Processes a mono Float32 buffer in-place without allocating.
    func process(samples: UnsafeMutablePointer<Float>, frameCount: Int, sampleRate: Double) {
        guard frameCount > 0, sampleRate > 0 else { return }

        // Stage 1: 1st-order DC-blocking / high-pass filter:
        // y[n] = alpha * (y[n-1] + x[n] - x[n-1]), alpha = 1 / (1 + 2*pi*fc/sr)
        if highPassCutoffHz > 0 {
            let alpha = Float(1.0 / (1.0 + (2.0 * Double.pi * Double(highPassCutoffHz)) / sampleRate))
            var xPrev = prevX.isFinite ? prevX : 0
            var yPrev = prevY.isFinite ? prevY : 0
            for i in 0..<frameCount {
                let rawX = samples[i]
                let x: Float = rawX.isFinite ? rawX : 0
                var y = alpha * (yPrev + x - xPrev)
                if !y.isFinite {
                    y = 0
                }
                samples[i] = y
                xPrev = x
                yPrev = y
            }
            prevX = xPrev.isFinite ? xPrev : 0
            prevY = (yPrev.isFinite && fabsf(yPrev) >= 1e-18) ? yPrev : 0
        }

        // Stage 2: Noise-gated Speech AGC + Soft Limiter
        var rms: Float = 0
        vDSP_rmsqv(samples, 1, &rms, vDSP_Length(frameCount))
        if !rms.isFinite {
            Self.sanitizeNonFinite(samples: samples, frameCount: frameCount)
            vDSP_rmsqv(samples, 1, &rms, vDSP_Length(frameCount))
            if !rms.isFinite {
                rms = 0
            }
        }

        let dt = Float(frameCount) / Float(sampleRate)
        let prevGain = currentGain.isFinite ? currentGain : 1.0
        let nextGain: Float

        if rms > noiseFloorRMS {
            let desiredGain = min(maxGainLinear, max(0.5, targetRMS / rms))
            // Fast attack (~80 ms) when lowering gain; gentle release (~450 ms) when raising gain.
            let tau: Float = desiredGain < prevGain ? 0.080 : 0.450
            let coeff = 1.0 - expf(-dt / tau)
            nextGain = prevGain + coeff * (desiredGain - prevGain)
        } else {
            // Gently drift gain toward 1.0 (~1.2 s) so room/background silence is never amplified.
            let tau: Float = 1.200
            let coeff = 1.0 - expf(-dt / tau)
            nextGain = prevGain + coeff * (1.0 - prevGain)
        }

        currentGain = nextGain.isFinite ? nextGain : 1.0

        // Apply smooth per-sample linear gain ramp from prevGain -> nextGain across the buffer.
        if fabsf(nextGain - prevGain) < 1e-6 {
            if fabsf(nextGain - 1.0) >= 1e-6 {
                var gain = nextGain
                vDSP_vsmul(samples, 1, &gain, samples, 1, vDSP_Length(frameCount))
            }
        } else {
            var step = (nextGain - prevGain) / Float(frameCount)
            var start = prevGain + step
            vDSP_vrampmul(samples, 1, &start, &step, samples, 1, vDSP_Length(frameCount))
        }

        // Soft limiter only if peak exceeds 0.85, keeping typical clean speech untouched.
        var peak: Float = 0
        vDSP_maxmgv(samples, 1, &peak, vDSP_Length(frameCount))
        if !peak.isFinite {
            Self.sanitizeNonFinite(samples: samples, frameCount: frameCount)
            vDSP_maxmgv(samples, 1, &peak, vDSP_Length(frameCount))
        }
        if peak > 0.85 {
            let knee: Float = 0.85
            let headroom: Float = 0.125 // C1-smooth knee mapping (0.85, +inf) -> (0.85, 0.975) < 0.98
            for i in 0..<frameCount {
                let x = samples[i]
                let absX = fabsf(x)
                if absX > knee {
                    let limited = knee + headroom * tanhf((absX - knee) / headroom)
                    samples[i] = x >= 0 ? limited : -limited
                }
            }
        }
    }
}
