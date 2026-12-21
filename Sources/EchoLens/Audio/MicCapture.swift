import Accelerate
import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation
import os

/// Captures the microphone with AVAudioEngine.
///
/// - Delivers **mono Float32** buffers (native sample rate) via `onBuffer`, called on an audio thread.
/// - `onLevel` reports a smoothed 0...1 level (~20 Hz is enough), audio thread.
/// - `voiceProcessing == true` enables Apple's voice processing (AEC / noise suppression) — used in speaker mode.
/// - `deviceUID == nil` → system default input. Must handle device changes / configuration-change notifications
///   by restarting the engine internally when possible.
final class MicCapture: @unchecked Sendable {
    var onBuffer: ((AVAudioPCMBuffer) -> Void)? {
        get { callbackLock.withLock { _onBuffer } }
        set { callbackLock.withLock { _onBuffer = newValue } }
    }

    var onLevel: ((Float) -> Void)? {
        get { callbackLock.withLock { _onLevel } }
        set { callbackLock.withLock { _onLevel = newValue } }
    }

    /// Reports non-fatal runtime issues (e.g. engine stopped unexpectedly), any thread.
    var onError: ((String) -> Void)? {
        get { callbackLock.withLock { _onError } }
        set { callbackLock.withLock { _onError = newValue } }
    }

    /// Enable 80 Hz high-pass filter + gentle speech AGC before delivering `onBuffer`.
    var autoGainEnabled: Bool {
        get { callbackLock.withLock { _autoGainEnabled } }
        set { callbackLock.withLock { _autoGainEnabled = newValue } }
    }

    private(set) var isRunning: Bool {
        get { callbackLock.withLock { _isRunning } }
        set { callbackLock.withLock { _isRunning = newValue } }
    }

    // MARK: Private State

    private let lifecycleLock = NSLock()
    private let callbackLock = OSAllocatedUnfairLock()
    private let dspLock = OSAllocatedUnfairLock()

    private var _onBuffer: ((AVAudioPCMBuffer) -> Void)?
    private var _onLevel: ((Float) -> Void)?
    private var _onError: ((String) -> Void)?
    private var _autoGainEnabled = true
    private var _isRunning = false
    private var activeGeneration: UInt64 = 0

    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    private var currentVoiceProcessing = false
    private var currentDeviceUID: String?
    private var startGeneration: UInt64 = 0

    private let restartQueue = DispatchQueue(label: "com.echolens.audio.mic.restart")
    private var pendingRestartWorkItem: DispatchWorkItem?

    private let monoPool = MonoBufferPool(slotCount: 16)
    private let levelMeter = AudioLevelMeter()
    private let preprocessor = AudioPreprocessor()
    private var wasAutoGainEnabled = true

    init() {}

    deinit {
        stop()
    }

    func start(voiceProcessing: Bool, deviceUID: String?) throws {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }

        if isRunning {
            if currentVoiceProcessing == voiceProcessing && currentDeviceUID == deviceUID {
                return
            }
            stopLocked()
        }
        try startLocked(voiceProcessing: voiceProcessing, deviceUID: deviceUID)
    }

    func stop() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        stopLocked()
    }

    /// Available input devices (uid, name) for the settings picker.
    static func inputDevices() -> [(uid: String, name: String)] {
        let defaultID = CoreAudioUtil.defaultInputDeviceID()
        var entries: [(isDefault: Bool, uid: String, name: String)] = []

        for id in CoreAudioUtil.allDeviceIDs() {
            guard CoreAudioUtil.deviceIsAlive(id),
                  !CoreAudioUtil.isPrivateAggregateDevice(id),
                  CoreAudioUtil.deviceInputChannelCount(id) > 0,
                  let uid = try? CoreAudioUtil.deviceUID(id),
                  !uid.isEmpty
            else {
                continue
            }
            let name = CoreAudioUtil.deviceName(id)
            entries.append((isDefault: id == defaultID, uid: uid, name: name))
        }

        entries.sort { lhs, rhs in
            if lhs.isDefault != rhs.isDefault {
                return lhs.isDefault
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }

        return entries.map { (uid: $0.uid, name: $0.name) }
    }

    /// UID of the built-in microphone, if available (for one-click HFP fallback).
    static func builtInInputDeviceUID() -> String? {
        let candidates: [(uid: String, name: String)] = CoreAudioUtil.allDeviceIDs().compactMap { id in
            guard CoreAudioUtil.deviceIsAlive(id),
                  !CoreAudioUtil.isPrivateAggregateDevice(id),
                  CoreAudioUtil.deviceInputChannelCount(id) > 0,
                  CoreAudioUtil.deviceTransportType(id) == kAudioDeviceTransportTypeBuiltIn,
                  let uid = try? CoreAudioUtil.deviceUID(id),
                  !uid.isEmpty
            else {
                return nil
            }
            return (uid: uid, name: CoreAudioUtil.deviceName(id))
        }
        return candidates.first(where: {
            $0.uid == "BuiltInMicrophoneDevice"
                || $0.name.localizedCaseInsensitiveContains("mic")
                || $0.name.contains("麦克风")
        })?.uid ?? candidates.first?.uid
    }

    // MARK: Lifecycle Internals (requires `lifecycleLock`)

    private func startLocked(voiceProcessing: Bool, deviceUID: String?) throws {
        let status = Permissions.microphoneStatus
        guard status == .authorized else { throw AudioSourceIssue.microphoneAccess(status) }
        startGeneration &+= 1
        let gen = startGeneration
        pendingRestartWorkItem?.cancel()
        pendingRestartWorkItem = nil

        // Always create a fresh AVAudioEngine per start to avoid stale VoiceProcessingIO state.
        let newEngine = AVAudioEngine()
        let inputNode = newEngine.inputNode

        var tapInstalled = false

        do {
            // Enable Voice Processing BEFORE setting CurrentDevice or reading format,
            // because setVoiceProcessingEnabled swaps the underlying AUHAL for VoiceProcessingIO.
            if voiceProcessing {
                try inputNode.setVoiceProcessingEnabled(true)
                inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(
                    enableAdvancedDucking: false,
                    duckingLevel: .min
                )
            }

            if let uid = deviceUID, !uid.isEmpty {
                let deviceID = try CoreAudioUtil.translateUIDToDevice(uid)
                guard deviceID != CoreAudioUtil.unknownObject,
                      CoreAudioUtil.deviceIsAlive(deviceID)
                else {
                    throw CoreAudioUtil.makeError(
                        status: kAudioHardwareBadDeviceError,
                        operation: "kAudioHardwarePropertyTranslateUIDToDevice",
                        message: L10n.tr("找不到指定的麦克风设备")
                    )
                }
                guard CoreAudioUtil.deviceInputChannelCount(deviceID) > 0 else {
                    throw CoreAudioUtil.makeError(
                        status: kAudioHardwareBadDeviceError,
                        operation: "kAudioDevicePropertyStreamConfiguration",
                        message: L10n.tr("所选音频设备没有输入声道")
                    )
                }
                guard let audioUnit = inputNode.audioUnit else {
                    throw CoreAudioUtil.makeError(
                        status: kAudioUnitErr_Uninitialized,
                        operation: "AVAudioInputNode.audioUnit",
                        message: L10n.tr("无法访问麦克风 AudioUnit")
                    )
                }
                // On VoiceProcessingIO, Global element 0 is output (AEC reference) and element 1 is input;
                // on plain AUHAL, element 0 is the input unit's device.
                let element: AudioUnitElement = voiceProcessing ? 1 : 0
                var targetDeviceID = deviceID
                let status = AudioUnitSetProperty(
                    audioUnit,
                    kAudioOutputUnitProperty_CurrentDevice,
                    kAudioUnitScope_Global,
                    element,
                    &targetDeviceID,
                    UInt32(MemoryLayout<AudioObjectID>.size)
                )
                guard status == noErr else {
                    throw CoreAudioUtil.makeError(
                        status: status,
                        operation: "AudioUnitSetProperty(kAudioOutputUnitProperty_CurrentDevice)",
                        message: L10n.tr("切换麦克风设备失败")
                    )
                }
            }

            let inputFormat = inputNode.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
                throw CoreAudioUtil.makeError(
                    status: kAudioFormatUnsupportedDataFormatError,
                    operation: "AVAudioInputNode.outputFormat",
                    message: L10n.tr("麦克风输入格式无效（无可用输入声道）")
                )
            }

            dspLock.withLock {
                levelMeter.reset()
                preprocessor.maxGainLinear = voiceProcessing ? 2.5 : 5.0
                preprocessor.reset()
                wasAutoGainEnabled = autoGainEnabled
                monoPool.prepare(sampleRate: inputFormat.sampleRate, initialCapacity: 4800)
            }

            callbackLock.withLock {
                activeGeneration = gen
            }

            inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, _ in
                self?.handleTapBuffer(buffer, generation: gen, voiceProcessing: voiceProcessing)
            }
            tapInstalled = true

            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: newEngine,
                queue: nil
            ) { [weak self, restartQueue] _ in
                // AVAudioEngine can post synchronously while its lifecycle lock is held.
                restartQueue.async { [weak self] in
                    self?.scheduleConfigChangeRestart(expectedGeneration: gen)
                }
            }

            newEngine.prepare()
            try newEngine.start()

            self.engine = newEngine
            self.currentVoiceProcessing = voiceProcessing
            self.currentDeviceUID = deviceUID
            self.isRunning = true

            let deviceDesc = deviceUID ?? "default"
            EchoLog.audio.info(
                "MicCapture started (vp=\(voiceProcessing, privacy: .public), device=\(deviceDesc, privacy: .public), rate=\(Int(inputFormat.sampleRate.rounded()), privacy: .public) Hz, ch=\(inputFormat.channelCount, privacy: .public), maxGain=\(voiceProcessing ? 2.5 : 5.0, privacy: .public))"
            )
        } catch {
            EchoLog.audio.error("MicCapture start failed: \(error.localizedDescription, privacy: .public)")
            if let observer = configObserver {
                NotificationCenter.default.removeObserver(observer)
                configObserver = nil
            }
            if tapInstalled {
                inputNode.removeTap(onBus: 0)
            }
            newEngine.stop()
            callbackLock.withLock {
                activeGeneration = 0
                _isRunning = false
            }
            dspLock.withLock {
                monoPool.clear()
                levelMeter.reset()
                preprocessor.reset()
                wasAutoGainEnabled = true
            }
            throw error
        }
    }

    private func stopLocked() {
        startGeneration &+= 1
        pendingRestartWorkItem?.cancel()
        pendingRestartWorkItem = nil

        if let observer = configObserver {
            NotificationCenter.default.removeObserver(observer)
            configObserver = nil
        }

        callbackLock.withLock {
            activeGeneration = 0
            _isRunning = false
        }

        if let currentEngine = engine {
            currentEngine.inputNode.removeTap(onBus: 0)
            currentEngine.stop()
            engine = nil
        }

        dspLock.withLock {
            monoPool.clear()
            levelMeter.reset()
            preprocessor.reset()
            wasAutoGainEnabled = true
        }
        EchoLog.audio.info("MicCapture stopped")
    }

    // MARK: Tap Processing (audio thread)

    private func handleTapBuffer(_ buffer: AVAudioPCMBuffer, generation: UInt64, voiceProcessing: Bool) {
        let (isCurrent, autoGain, bufferCallback, levelCallback) = callbackLock.withLock {
            (_isRunning && activeGeneration == generation, _autoGainEnabled, _onBuffer, _onLevel)
        }
        guard isCurrent, buffer.frameLength > 0 else { return }

        let format = buffer.format
        let isAlreadyMonoFloat = format.channelCount == 1
            && format.commonFormat == .pcmFormatFloat32
            && !format.isInterleaved

        let outBuffer: AVAudioPCMBuffer
        let level: Float?

        if isAlreadyMonoFloat {
            let initialRMS = AudioDownmixer.computeRMS(of: buffer)
            if autoGain || !initialRMS.isFinite {
                let result: (AVAudioPCMBuffer?, Float?) = dspLock.withLock {
                    guard let monoBuffer = monoPool.nextBuffer(
                        frameCount: buffer.frameLength,
                        sampleRate: format.sampleRate
                    ),
                    AudioDownmixer.writeMonoFloat32(from: buffer, into: monoBuffer, firstChannelOnly: true),
                    let samples = monoBuffer.floatChannelData?[0] else {
                        return (nil, nil)
                    }
                    let count = Int(monoBuffer.frameLength)
                    var cleanRMS = initialRMS
                    if !cleanRMS.isFinite {
                        AudioPreprocessor.sanitizeNonFinite(samples: samples, frameCount: count)
                        vDSP_rmsqv(samples, 1, &cleanRMS, vDSP_Length(count))
                        if !cleanRMS.isFinite {
                            cleanRMS = 0
                        }
                    }
                    let lvl = levelMeter.process(
                        rms: cleanRMS,
                        frameCount: count,
                        sampleRate: format.sampleRate
                    )
                    if autoGain {
                        if !wasAutoGainEnabled {
                            preprocessor.reset()
                        }
                        preprocessor.process(
                            samples: samples,
                            frameCount: count,
                            sampleRate: format.sampleRate
                        )
                    } else if wasAutoGainEnabled {
                        preprocessor.reset()
                    }
                    wasAutoGainEnabled = autoGain
                    return (monoBuffer, lvl)
                }
                guard let copied = result.0 else { return }
                outBuffer = copied
                level = result.1
            } else {
                outBuffer = buffer
                level = dspLock.withLock {
                    let lvl = levelMeter.process(
                        rms: initialRMS,
                        frameCount: Int(buffer.frameLength),
                        sampleRate: format.sampleRate
                    )
                    if wasAutoGainEnabled {
                        preprocessor.reset()
                    }
                    wasAutoGainEnabled = false
                    return lvl
                }
            }
        } else {
            // For VPIO (which can expose 9 channels on Apple Silicon) or >2ch interfaces,
            // extract channel 0; for non-VPIO stereo devices, average L+R.
            let firstChannelOnly = voiceProcessing || format.channelCount > 2
            let result: (AVAudioPCMBuffer?, Float?) = dspLock.withLock {
                guard let monoBuffer = monoPool.nextBuffer(
                    frameCount: buffer.frameLength,
                    sampleRate: format.sampleRate
                ) else {
                    return (nil, nil)
                }
                guard AudioDownmixer.writeMonoFloat32(
                    from: buffer,
                    into: monoBuffer,
                    firstChannelOnly: firstChannelOnly
                ), let samples = monoBuffer.floatChannelData?[0] else {
                    return (nil, nil)
                }
                let count = Int(monoBuffer.frameLength)
                var rms: Float = 0
                vDSP_rmsqv(samples, 1, &rms, vDSP_Length(count))
                if !rms.isFinite {
                    AudioPreprocessor.sanitizeNonFinite(samples: samples, frameCount: count)
                    vDSP_rmsqv(samples, 1, &rms, vDSP_Length(count))
                    if !rms.isFinite {
                        rms = 0
                    }
                }
                let lvl = levelMeter.process(
                    rms: rms,
                    frameCount: count,
                    sampleRate: format.sampleRate
                )
                if autoGain {
                    if !wasAutoGainEnabled {
                        preprocessor.reset()
                    }
                    preprocessor.process(
                        samples: samples,
                        frameCount: count,
                        sampleRate: format.sampleRate
                    )
                } else if wasAutoGainEnabled {
                    preprocessor.reset()
                }
                wasAutoGainEnabled = autoGain
                return (monoBuffer, lvl)
            }
            guard let converted = result.0 else { return }
            outBuffer = converted
            level = result.1
        }

        if let level {
            levelCallback?(level)
        }
        bufferCallback?(outBuffer)
    }

    // MARK: Configuration Change Recovery

    private func scheduleConfigChangeRestart(expectedGeneration: UInt64) {
        lifecycleLock.lock()
        guard isRunning, startGeneration == expectedGeneration else {
            lifecycleLock.unlock()
            return
        }
        pendingRestartWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.restartAfterConfigChange(expectedGeneration: expectedGeneration)
        }
        pendingRestartWorkItem = work
        lifecycleLock.unlock()

        restartQueue.asyncAfter(deadline: .now() + .milliseconds(180), execute: work)
    }

    private func restartAfterConfigChange(expectedGeneration: UInt64) {
        lifecycleLock.lock()
        guard isRunning, startGeneration == expectedGeneration else {
            lifecycleLock.unlock()
            return
        }
        let vp = currentVoiceProcessing
        let uid = currentDeviceUID
        let deviceDesc = uid ?? "default"
        EchoLog.audio.info(
            "AVAudioEngineConfigurationChange detected; restarting MicCapture (vp=\(vp, privacy: .public), device=\(deviceDesc, privacy: .public))"
        )
        stopLocked()
        do {
            try startLocked(voiceProcessing: vp, deviceUID: uid)
            lifecycleLock.unlock()
        } catch {
            lifecycleLock.unlock()
            let errorCallback = callbackLock.withLock { _onError }
            errorCallback?(L10n.tr("麦克风重启失败：%@", error.localizedDescription))
        }
    }
}
