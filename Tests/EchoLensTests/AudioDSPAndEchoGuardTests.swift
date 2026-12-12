import Accelerate
import AVFoundation
import CoreAudio
import Foundation
import os
import Testing
@testable import EchoLens

struct AudioDSPAndEchoGuardTests {
    // MARK: - AudioPreprocessor

    @Test func preprocessorSanitizesNonFiniteSamplesAndPreventsFilterPoisoning() {
        var direct: [Float] = [.nan, 0.25, .infinity, -0.5, -.infinity, 0.125]
        let didScrub = direct.withUnsafeMutableBufferPointer { ptr in
            AudioPreprocessor.sanitizeNonFinite(samples: ptr.baseAddress!, frameCount: ptr.count)
        }
        #expect(didScrub)
        #expect(direct == [0, 0.25, 0, -0.5, 0, 0.125])

        let cleanAgain = direct.withUnsafeMutableBufferPointer { ptr in
            AudioPreprocessor.sanitizeNonFinite(samples: ptr.baseAddress!, frameCount: ptr.count)
        }
        #expect(!cleanAgain)

        // A single NaN or Inf at index 0 must never poison subsequent samples or filter state.
        for badSample in [Float.nan, .infinity, -.infinity] {
            let preprocessor = AudioPreprocessor()
            var samples = makeSineArray(amplitude: 0.14, frequency: 1000, sampleRate: 48_000, frameCount: 1024)
            samples[0] = badSample
            samples.withUnsafeMutableBufferPointer { ptr in
                preprocessor.process(samples: ptr.baseAddress!, frameCount: ptr.count, sampleRate: 48_000)
            }
            #expect(samples.allSatisfy { $0.isFinite })

            var tailRMS: Float = 0
            samples.withUnsafeBufferPointer { ptr in
                vDSP_rmsqv(ptr.baseAddress!.advanced(by: 512), 1, &tailRMS, 512)
            }
            #expect(tailRMS > 0.05)

            // Follow-up clean buffer must remain finite and well-behaved (filter state not poisoned).
            var next = makeSineArray(amplitude: 0.14, frequency: 1000, sampleRate: 48_000, frameCount: 1024)
            next.withUnsafeMutableBufferPointer { ptr in
                preprocessor.process(samples: ptr.baseAddress!, frameCount: ptr.count, sampleRate: 48_000)
            }
            #expect(next.allSatisfy { $0.isFinite })
        }

        // Even with HPF disabled, Stage 2 scrubs non-finite samples in-place.
        let noHPF = AudioPreprocessor(highPassCutoffHz: 0)
        var raw = makeSineArray(amplitude: 0.10, frequency: 1000, sampleRate: 48_000, frameCount: 512)
        raw[0] = .nan
        raw.withUnsafeMutableBufferPointer { ptr in
            noHPF.process(samples: ptr.baseAddress!, frameCount: ptr.count, sampleRate: 48_000)
        }
        #expect(raw.allSatisfy { $0.isFinite })
    }

    @Test func preprocessorAttenuatesDCOffsetHoldsSilenceBoostsQuietSpeechAndLimitsPeaks() {
        // 1. DC offset attenuation
        let dcFilter = AudioPreprocessor()
        var dcBlock = [Float](repeating: 0.5, count: 1024)
        for _ in 0..<48 {
            dcBlock = [Float](repeating: 0.5, count: 1024)
            dcBlock.withUnsafeMutableBufferPointer { ptr in
                dcFilter.process(samples: ptr.baseAddress!, frameCount: ptr.count, sampleRate: 48_000)
            }
        }
        var dcTailRMS: Float = 0
        dcBlock.withUnsafeBufferPointer { ptr in
            vDSP_rmsqv(ptr.baseAddress!, 1, &dcTailRMS, vDSP_Length(ptr.count))
        }
        #expect(dcTailRMS < 0.01)

        // 2. Quiet silence unity-gain hold (noise floor is never amplified)
        let silenceProcessor = AudioPreprocessor()
        let inputSilence = makeSineArray(amplitude: 0.0005, frequency: 1000, sampleRate: 48_000, frameCount: 1024)
        var processedSilence = inputSilence
        for _ in 0..<50 {
            processedSilence = inputSilence
            processedSilence.withUnsafeMutableBufferPointer { ptr in
                silenceProcessor.process(samples: ptr.baseAddress!, frameCount: ptr.count, sampleRate: 48_000)
            }
        }
        var silenceRMS: Float = 0
        processedSilence.withUnsafeBufferPointer { ptr in
            vDSP_rmsqv(ptr.baseAddress!, 1, &silenceRMS, vDSP_Length(ptr.count))
        }
        #expect(silenceRMS < 0.0006)

        // 3a. Very quiet speech (amplitude 0.02 => RMS ~0.01414) hits maxGainLinear (6.3x => RMS ~0.089)
        let agcMaxGainProcessor = AudioPreprocessor()
        let veryQuietSpeech = makeSineArray(amplitude: 0.02, frequency: 1000, sampleRate: 48_000, frameCount: 1024)
        var maxBoosted = veryQuietSpeech
        for _ in 0..<100 {
            maxBoosted = veryQuietSpeech
            maxBoosted.withUnsafeMutableBufferPointer { ptr in
                agcMaxGainProcessor.process(samples: ptr.baseAddress!, frameCount: ptr.count, sampleRate: 48_000)
            }
        }
        var maxBoostedRMS: Float = 0
        maxBoosted.withUnsafeBufferPointer { ptr in
            vDSP_rmsqv(ptr.baseAddress!, 1, &maxBoostedRMS, vDSP_Length(ptr.count))
        }
        #expect(maxBoostedRMS > 0.085 && maxBoostedRMS < 0.092)

        // 3b. Quiet speech (amplitude 0.04 => RMS ~0.0283) converges cleanly to targetRMS (0.14)
        let agcTargetProcessor = AudioPreprocessor()
        let quietSpeech = makeSineArray(amplitude: 0.04, frequency: 1000, sampleRate: 48_000, frameCount: 1024)
        var boosted = quietSpeech
        for _ in 0..<120 {
            boosted = quietSpeech
            boosted.withUnsafeMutableBufferPointer { ptr in
                agcTargetProcessor.process(samples: ptr.baseAddress!, frameCount: ptr.count, sampleRate: 48_000)
            }
        }
        var boostedRMS: Float = 0
        boosted.withUnsafeBufferPointer { ptr in
            vDSP_rmsqv(ptr.baseAddress!, 1, &boostedRMS, vDSP_Length(ptr.count))
        }
        #expect(boostedRMS > 0.13 && boostedRMS < 0.15)

        // 4. Loud signal C1 soft limiting (peak < 0.98)
        let limiterProcessor = AudioPreprocessor()
        var loud = makeSineArray(amplitude: 2.0, frequency: 1000, sampleRate: 48_000, frameCount: 1024)
        loud.withUnsafeMutableBufferPointer { ptr in
            limiterProcessor.process(samples: ptr.baseAddress!, frameCount: ptr.count, sampleRate: 48_000)
        }
        var peak: Float = 0
        loud.withUnsafeBufferPointer { ptr in
            vDSP_maxmgv(ptr.baseAddress!, 1, &peak, vDSP_Length(ptr.count))
        }
        #expect(peak < 0.98)
        #expect(peak > 0.85)
    }

    // MARK: - EchoGuard

    @Test(arguments: [120, 480, 1_024])
    func echoReferenceRetentionUsesAudioDuration(callbackFrames: Int) throws {
        let sampleRate = 48_000.0
        let ref = try makeMonoBuffer(rms: 0.14, sampleRate: sampleRate, frameCount: callbackFrames)
        let silence = try makeMonoBuffer(rms: 0, sampleRate: sampleRate, frameCount: callbackFrames)
        let echo = try makeMonoBuffer(rms: 0.035, sampleRate: sampleRate, frameCount: 1_024)
        for (silentFrames, shouldGate) in [(0, true), (9_600, true), (26_400, false)] {
            let guarder = EchoGuard()
            guarder.enabled = true
            guarder.feedReference(ref)
            var remaining = silentFrames
            while remaining > 0 {
                let frames = min(remaining, callbackFrames)
                silence.frameLength = AVAudioFrameCount(frames)
                guarder.feedReference(silence)
                remaining -= frames
            }
            let output = guarder.processMic(echo)
            let tail = try #require(output.floatChannelData?[0])
            var tailRMS: Float = 0
            vDSP_rmsqv(tail.advanced(by: 720), 1, &tailRMS, 304)
            #expect(shouldGate ? tailRMS == 0 : tailRMS > 0.03)
        }
    }

    @Test func echoGuardGatesEchoWithSmooth15msRamp() throws {
        let echoGuard = EchoGuard()
        echoGuard.prepare(sampleRate: 48_000)
        echoGuard.sensitivity = 0.6
        let transitions = OSAllocatedUnfairLock(initialState: [Bool]())
        echoGuard.onGateChange = { gated in
            transitions.withLock { $0.append(gated) }
        }
        echoGuard.enabled = true

        // 0.14 RMS reference (~0.198 amplitude) and 0.035 RMS mic echo (~0.0495 amplitude).
        let refBuf = try makeMonoBuffer(rms: 0.14, sampleRate: 48_000, frameCount: 1024)
        let echoBuf = try makeMonoBuffer(rms: 0.035, sampleRate: 48_000, frameCount: 1024)

        echoGuard.feedReference(refBuf)
        let firstOut = echoGuard.processMic(echoBuf)
        let firstPtr = try #require(firstOut.floatChannelData?[0])
        let srcPtr = try #require(echoBuf.floatChannelData?[0])

        // 15 ms at 48 kHz = 720 samples: initial sample stays close to input (no step click), tail is 0.
        #expect(abs(firstPtr[0] - srcPtr[0]) < 0.005)
        var tailPeak: Float = 0
        vDSP_maxmgv(firstPtr.advanced(by: 720), 1, &tailPeak, vDSP_Length(1024 - 720))
        #expect(tailPeak == 0)

        for _ in 0..<8 {
            echoGuard.feedReference(refBuf)
            let out = echoGuard.processMic(echoBuf)
            #expect(AudioDownmixer.computeRMS(of: out) == 0)
        }
        #expect(transitions.withLock { $0 } == [true])
    }

    @Test func echoGuardSustainedDoubleTalkNeverRunawayGatesLocalSpeaker() throws {
        let echoGuard = EchoGuard()
        echoGuard.prepare(sampleRate: 48_000)
        echoGuard.sensitivity = 0.6
        let transitions = OSAllocatedUnfairLock(initialState: [Bool]())
        echoGuard.onGateChange = { gated in
            transitions.withLock { $0.append(gated) }
        }
        echoGuard.enabled = true

        let refBuf = try makeMonoBuffer(rms: 0.14, sampleRate: 48_000, frameCount: 1024)
        let echoBuf = try makeMonoBuffer(rms: 0.035, sampleRate: 48_000, frameCount: 1024)
        let doubleTalkBuf = try makeMonoBuffer(rms: 0.14, sampleRate: 48_000, frameCount: 1024)

        // First train with speaker echo, then sustain >200 buffers of double-talk (micRMS == refRMS == 0.14).
        for _ in 0..<15 {
            echoGuard.feedReference(refBuf)
            _ = echoGuard.processMic(echoBuf)
        }
        for i in 0..<240 {
            echoGuard.feedReference(refBuf)
            let out = echoGuard.processMic(doubleTalkBuf)
            let minRMS: Float = i == 0 ? 0.08 : 0.13
            #expect(AudioDownmixer.computeRMS(of: out) > minRMS)
        }
        #expect(transitions.withLock { $0.last } == false)

        // Fresh EchoGuard starting immediately in sustained double-talk (>200 buffers) never gates.
        let freshGuard = EchoGuard()
        freshGuard.prepare(sampleRate: 48_000)
        freshGuard.sensitivity = 0.6
        freshGuard.enabled = true
        for _ in 0..<240 {
            freshGuard.feedReference(refBuf)
            let out = freshGuard.processMic(doubleTalkBuf)
            #expect(AudioDownmixer.computeRMS(of: out) > 0.13)
        }
    }

    @Test func echoGuardHangoverHoldsAndAllowsDoubleTalkBreakthrough() throws {
        let echoGuard = EchoGuard()
        echoGuard.prepare(sampleRate: 48_000)
        echoGuard.sensitivity = 0.6
        let transitions = OSAllocatedUnfairLock(initialState: [Bool]())
        echoGuard.onGateChange = { gated in
            transitions.withLock { $0.append(gated) }
        }
        echoGuard.enabled = true

        let refBuf = try makeMonoBuffer(rms: 0.14, sampleRate: 48_000, frameCount: 1024)
        let silentRefBuf = try makeMonoBuffer(rms: 0.0, sampleRate: 48_000, frameCount: 1024)
        let echoBuf = try makeMonoBuffer(rms: 0.035, sampleRate: 48_000, frameCount: 1024)
        let quietMicBuf = try makeMonoBuffer(rms: 0.005, sampleRate: 48_000, frameCount: 1024)
        let localSpeechBuf = try makeMonoBuffer(rms: 0.14, sampleRate: 48_000, frameCount: 1024)

        // Enter gated state.
        for _ in 0..<10 {
            echoGuard.feedReference(refBuf)
            _ = echoGuard.processMic(echoBuf)
        }
        // Flush the 50-bin (~500 ms) reference ring with zeros so refPeak drops below threshold.
        for _ in 0..<26 {
            echoGuard.feedReference(silentRefBuf)
        }

        // Within the 250 ms hangover (5 * 21.3 ms ≈ 106.7 ms), quiet mic stays gated.
        for _ in 0..<5 {
            let out = echoGuard.processMic(quietMicBuf)
            #expect(AudioDownmixer.computeRMS(of: out) == 0)
        }
        #expect(transitions.withLock { $0.last } == true)

        // Local speech above breakthrough floor opens gate immediately during hangover.
        let breakthroughOut = echoGuard.processMic(localSpeechBuf)
        #expect(AudioDownmixer.computeRMS(of: breakthroughOut) > 0.02)
        #expect(transitions.withLock { $0.last } == false)

        // Re-gate and verify hangover expires naturally after >250 ms of quiet mic.
        for _ in 0..<10 {
            echoGuard.feedReference(refBuf)
            _ = echoGuard.processMic(echoBuf)
        }
        for _ in 0..<26 {
            echoGuard.feedReference(silentRefBuf)
        }
        for _ in 0..<13 {
            _ = echoGuard.processMic(quietMicBuf)
        }
        #expect(transitions.withLock { $0.last } == false)
    }

    @Test func echoGuardDisabledFastPassesAndResetsGateCallback() throws {
        let echoGuard = EchoGuard()
        echoGuard.prepare(sampleRate: 48_000)
        let transitions = OSAllocatedUnfairLock(initialState: [Bool]())
        echoGuard.onGateChange = { gated in
            transitions.withLock { $0.append(gated) }
        }
        echoGuard.enabled = true

        let refBuf = try makeMonoBuffer(rms: 0.14, sampleRate: 48_000, frameCount: 1024)
        let echoBuf = try makeMonoBuffer(rms: 0.035, sampleRate: 48_000, frameCount: 1024)
        for _ in 0..<5 {
            echoGuard.feedReference(refBuf)
            _ = echoGuard.processMic(echoBuf)
        }
        #expect(transitions.withLock { $0.last } == true)

        echoGuard.enabled = false
        #expect(transitions.withLock { $0.last } == false)

        let fastPassed = echoGuard.processMic(echoBuf)
        #expect(fastPassed === echoBuf)

        // Verify reset() also clears an active gate via onGateChange(false).
        echoGuard.enabled = true
        for _ in 0..<5 {
            echoGuard.feedReference(refBuf)
            _ = echoGuard.processMic(echoBuf)
        }
        #expect(transitions.withLock { $0.last } == true)
        echoGuard.reset()
        #expect(transitions.withLock { $0.last } == false)
    }

    // MARK: - AudioRouteMonitor.classifyOutputRoute

    @Test func classifiesOutputRoutesAcrossBuiltInBluetoothUSBAndDisplayTransports() {
        // Built-in 'hdpn' vs speakers
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "MacBook Pro Speakers",
                transport: kAudioDeviceTransportTypeBuiltIn,
                dataSource: CoreAudioUtil.dataSourceHeadphones
            ) == .headphones(name: "MacBook Pro Speakers")
        )
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "MacBook Pro Speakers",
                transport: kAudioDeviceTransportTypeBuiltIn,
                dataSource: nil,
                jackConnected: false
            ) == .speakers(name: "MacBook Pro Speakers")
        )
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "External Headphones",
                transport: kAudioDeviceTransportTypeBuiltIn,
                dataSource: nil,
                jackConnected: true
            ) == .headphones(name: "External Headphones")
        )

        // Bluetooth AirPods vs JBL/Marshall/HomePod speakers vs headset override
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "AirPods Pro",
                transport: kAudioDeviceTransportTypeBluetooth
            ) == .headphones(name: "AirPods Pro")
        )
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "JBL Flip 6",
                transport: kAudioDeviceTransportTypeBluetooth
            ) == .speakers(name: "JBL Flip 6")
        )
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "Marshall Stanmore II",
                transport: kAudioDeviceTransportTypeBluetoothLE
            ) == .speakers(name: "Marshall Stanmore II")
        )
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "HomePod mini",
                transport: kAudioDeviceTransportTypeBluetooth
            ) == .speakers(name: "HomePod mini")
        )
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "JBL Quantum Headset",
                transport: kAudioDeviceTransportTypeBluetooth
            ) == .headphones(name: "JBL Quantum Headset")
        )

        // USB DAC / headset vs USB soundbar
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "USB-C DAC",
                transport: kAudioDeviceTransportTypeUSB
            ) == .headphones(name: "USB-C DAC")
        )
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "HyperX Cloud Headset",
                transport: kAudioDeviceTransportTypeUSB
            ) == .headphones(name: "HyperX Cloud Headset")
        )
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "Logitech USB Soundbar",
                transport: kAudioDeviceTransportTypeUSB
            ) == .speakers(name: "Logitech USB Soundbar")
        )

        // HDMI / DisplayPort / AirPlay
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "LG UltraFine",
                transport: kAudioDeviceTransportTypeHDMI
            ) == .speakers(name: "LG UltraFine")
        )
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "Studio Display",
                transport: kAudioDeviceTransportTypeDisplayPort
            ) == .speakers(name: "Studio Display")
        )
        #expect(
            AudioRouteMonitor.classifyOutputRoute(
                name: "Living Room TV",
                transport: kAudioDeviceTransportTypeAirPlay
            ) == .speakers(name: "Living Room TV")
        )
    }

    // MARK: - SystemAudioTap.extractTapMono

    @Test func integerStereoWithOppositePhaseRetainsSpeechInBothCapturePaths() throws {
        let mono = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let output = try #require(AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 8))
        let samples = try #require(output.floatChannelData?[0])
        for common: AVAudioCommonFormat in [.pcmFormatInt16, .pcmFormatInt32] {
            for interleaved in [true, false] {
                let format = try #require(AVAudioFormat(
                    commonFormat: common, sampleRate: 48_000, channels: 2, interleaved: interleaved
                ))
                let source = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8))
                source.frameLength = 8
                for frame in 0..<8 {
                    let i = frame * source.stride
                    let sign = frame.isMultiple(of: 2) ? 1 : -1
                    if let data = source.int16ChannelData {
                        data[0][i] = Int16(sign * 16_384)
                        data[1][i] = -data[0][i]
                    } else if let data = source.int32ChannelData {
                        data[0][i] = Int32(sign * 1_073_741_824)
                        data[1][i] = -data[0][i]
                    }
                }
                let raw = Array(UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList))
                #expect(SystemAudioTap.extractTapMono(from: raw, startIndex: 0, format: format, into: output))
                #expect(samples[0] == 0.5 && samples[7] == -0.5)
                #expect(AudioDownmixer.writeMonoFloat32(from: source, into: output))
                #expect(samples[0] == 0.5 && samples[7] == -0.5)
            }
        }
    }

    @Test func extractTapMonoHandlesInterleavedNonInterleavedInt16Int32AndBounds() throws {
        let monoFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let destination = try #require(AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: 16))
        let dst = try #require(destination.floatChannelData?[0])

        // 1. Interleaved stereo Float32
        let interleavedFloatFormat = try #require(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)
        )
        var interleavedFloats: [Float] = [0.4, 0.2, -0.6, 0.2, 0.8, 0.4, -0.2, -0.6]
        let interleavedOK = interleavedFloats.withUnsafeMutableBytes { raw in
            let ab = AudioBuffer(
                mNumberChannels: 2,
                mDataByteSize: UInt32(raw.count),
                mData: raw.baseAddress
            )
            return SystemAudioTap.extractTapMono(
                from: [ab],
                startIndex: 0,
                format: interleavedFloatFormat,
                into: destination
            )
        }
        #expect(interleavedOK)
        #expect(destination.frameLength == 4)
        #expect(abs(dst[0] - 0.3) < 0.0001)
        #expect(abs(dst[1] - (-0.2)) < 0.0001)
        #expect(abs(dst[2] - 0.6) < 0.0001)
        #expect(abs(dst[3] - (-0.4)) < 0.0001)

        // 2. Non-interleaved multi-buffer stereo Float32 with startIndex = 1 (combo device offset)
        let nonInterleavedFloatFormat = try #require(
            AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)
        )
        var ignoredMic: [Float] = [9.0, 9.0, 9.0, 9.0]
        var leftFloats: [Float] = [0.5, -0.3, 0.2, 0.8]
        var rightFloats: [Float] = [0.1, 0.7, 0.4, -0.2]
        let nonInterleavedOK = ignoredMic.withUnsafeMutableBytes { micRaw in
            leftFloats.withUnsafeMutableBytes { leftRaw in
                rightFloats.withUnsafeMutableBytes { rightRaw in
                    let buffers = [
                        AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(micRaw.count), mData: micRaw.baseAddress),
                        AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(leftRaw.count), mData: leftRaw.baseAddress),
                        AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(rightRaw.count), mData: rightRaw.baseAddress)
                    ]
                    return SystemAudioTap.extractTapMono(
                        from: buffers,
                        startIndex: 1,
                        format: nonInterleavedFloatFormat,
                        into: destination
                    )
                }
            }
        }
        #expect(nonInterleavedOK)
        #expect(destination.frameLength == 4)
        #expect(abs(dst[0] - 0.3) < 0.0001)
        #expect(abs(dst[1] - 0.2) < 0.0001)
        #expect(abs(dst[2] - 0.3) < 0.0001)
        #expect(abs(dst[3] - 0.3) < 0.0001)

        // 3. Int16 interleaved stereo downmix accuracy
        let int16Format = try #require(
            AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true)
        )
        var int16Samples: [Int16] = [16_384, 0, -16_384, -16_384]
        let int16OK = int16Samples.withUnsafeMutableBytes { raw in
            let ab = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            return SystemAudioTap.extractTapMono(from: [ab], startIndex: 0, format: int16Format, into: destination)
        }
        #expect(int16OK)
        #expect(destination.frameLength == 2)
        #expect(abs(dst[0] - 0.25) < 0.0002)
        #expect(abs(dst[1] - (-0.5)) < 0.0002)

        // 4. Int32 interleaved stereo downmix accuracy
        let int32Format = try #require(
            AVAudioFormat(commonFormat: .pcmFormatInt32, sampleRate: 48_000, channels: 2, interleaved: true)
        )
        var int32Samples: [Int32] = [1_073_741_824, 0, -1_073_741_824, -1_073_741_824]
        let int32OK = int32Samples.withUnsafeMutableBytes { raw in
            let ab = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            return SystemAudioTap.extractTapMono(from: [ab], startIndex: 0, format: int32Format, into: destination)
        }
        #expect(int32OK)
        #expect(destination.frameLength == 2)
        #expect(abs(dst[0] - 0.25) < 0.0001)
        #expect(abs(dst[1] - (-0.5)) < 0.0001)

        // 5. Empty / out-of-bounds buffer safety
        #expect(!SystemAudioTap.extractTapMono(from: [], startIndex: 0, format: interleavedFloatFormat, into: destination))
        let emptyBuf = AudioBuffer(mNumberChannels: 2, mDataByteSize: 0, mData: nil)
        #expect(!SystemAudioTap.extractTapMono(from: [emptyBuf], startIndex: -1, format: interleavedFloatFormat, into: destination))
        #expect(!SystemAudioTap.extractTapMono(from: [emptyBuf], startIndex: 1, format: interleavedFloatFormat, into: destination))
        #expect(!SystemAudioTap.extractTapMono(from: [emptyBuf], startIndex: 0, format: interleavedFloatFormat, into: destination))

        let tinyDest = try #require(AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: 1))
        let overflowRejected = interleavedFloats.withUnsafeMutableBytes { raw in
            let ab = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(raw.count), mData: raw.baseAddress)
            return SystemAudioTap.extractTapMono(from: [ab], startIndex: 0, format: interleavedFloatFormat, into: tinyDest)
        }
        #expect(!overflowRejected)
    }

    // MARK: - Helpers

    private func makeSineArray(
        amplitude: Float,
        frequency: Double,
        sampleRate: Double,
        frameCount: Int
    ) -> [Float] {
        (0..<frameCount).map { i in
            amplitude * Float(sin(2.0 * Double.pi * frequency * Double(i) / sampleRate))
        }
    }

    private func makeMonoBuffer(rms: Float, sampleRate: Double, frameCount: Int) throws -> AVAudioPCMBuffer {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)))
        buffer.frameLength = AVAudioFrameCount(frameCount)
        let data = try #require(buffer.floatChannelData?[0])
        let amplitude = rms * sqrtf(2.0)
        for i in 0..<frameCount {
            data[i] = amplitude * Float(sin(2.0 * Double.pi * 1000.0 * Double(i) / sampleRate))
        }
        return buffer
    }
}
