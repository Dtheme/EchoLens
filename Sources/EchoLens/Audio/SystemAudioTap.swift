import Accelerate
import AVFoundation
import CoreAudio
import Foundation
import os

/// Captures global or application-scoped system audio output
/// using a Core Audio process tap (`CATapDescription` + `AudioHardwareCreateProcessTap`)
/// attached to a private aggregate device.
///
/// - Excludes this app's own process from the tap.
/// - Delivers **mono Float32** buffers (downmixed + optional HPF/AGC) via `onBuffer`, audio thread.
/// - `onLevel` reports smoothed 0...1 level, audio thread.
/// - First `start()` triggers the macOS "System Audio Recording" permission prompt.
/// - Must clean up tap + aggregate device on `stop()` and on deinit.
final class SystemAudioTap: @unchecked Sendable {
    enum ScopeError: LocalizedError {
        case waitingForApplication
        case unattributedWebKitAudio

        var errorDescription: String? {
            switch self {
            case .waitingForApplication: "正在等待所选 App 播放声音。"
            case .unattributedWebKitAudio: "检测到共享 WebKit 音频，暂时无法确认是否来自 Safari。"
            }
        }
    }

    static func requireScopedProcessIDs(for bundleID: String) throws -> Set<AudioObjectID> {
        let processIDs = try CoreAudioUtil.audioProcessIDs(for: bundleID)
        if !processIDs.isEmpty { return processIDs }
        if bundleID == "com.apple.Safari",
           !CoreAudioUtil.activeOutputAudioApps(matchingBundleID: "com.apple.WebKit").isEmpty {
            throw ScopeError.unattributedWebKitAudio
        }
        throw ScopeError.waitingForApplication
    }

    var onBuffer: ((AVAudioPCMBuffer) -> Void)? {
        get { callbackLock.withLock { _onBuffer } }
        set { callbackLock.withLock { _onBuffer = newValue } }
    }

    var onLevel: ((Float) -> Void)? {
        get { callbackLock.withLock { _onLevel } }
        set { callbackLock.withLock { _onLevel = newValue } }
    }

    var onError: ((String) -> Void)? {
        get { callbackLock.withLock { _onError } }
        set { callbackLock.withLock { _onError = newValue } }
    }

    /// Fires with a non-nil message when other apps output audio while the tap receives pure digital zeros;
    /// fires with `nil` once audio resumes. Any thread.
    var onSilenceWarning: ((String?) -> Void)? {
        get { callbackLock.withLock { _onSilenceWarning } }
        set { callbackLock.withLock { _onSilenceWarning = newValue } }
    }

    /// Periodic report of active output app display names (e.g. `["Google Chrome"]`) and tap format summary.
    var onDiagnosticsUpdate: (([String], String) -> Void)? {
        get { callbackLock.withLock { _onDiagnosticsUpdate } }
        set { callbackLock.withLock { _onDiagnosticsUpdate = newValue } }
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

    private struct DiagnosticsState {
        var startNanos: UInt64 = 0
        var lastNonZeroAudioNanos: UInt64 = 0
        var silenceWithActiveAppSinceNanos: UInt64 = 0
        var silenceWarningActive = false
        var formatSummary = "未启动"
    }

    private let lifecycleLock = NSLock()
    private let callbackLock = OSAllocatedUnfairLock()
    private let diagnosticsLock = OSAllocatedUnfairLock(initialState: DiagnosticsState())

    private var _onBuffer: ((AVAudioPCMBuffer) -> Void)?
    private var _onLevel: ((Float) -> Void)?
    private var _onError: ((String) -> Void)?
    private var _onSilenceWarning: ((String?) -> Void)?
    private var _onDiagnosticsUpdate: (([String], String) -> Void)?
    private var _autoGainEnabled = true
    private var _isRunning = false
    private var _isMutingOutput = false
    private var ioActive = false
    private var activeGeneration: UInt64 = 0
    private var pendingRebindWorkItem: DispatchWorkItem?

    private let ioQueue = DispatchQueue(label: "com.echolens.audio.systemtap.io", qos: .userInteractive)
    private let controlQueue = DispatchQueue(label: "com.echolens.audio.systemtap.control")

    private var tapID = CoreAudioUtil.unknownObject
    private var aggregateDeviceID = CoreAudioUtil.unknownObject
    private var ioProcID: AudioDeviceIOProcID?
    private var ioDeviceStarted = false
    private var tapFormat: AVAudioFormat?
    private var tapBufferStartIndex = 0
    private var tapBufferCount = 1
    private var boundOutputDeviceID = CoreAudioUtil.unknownObject
    private var boundOutputSampleRate: Double = 0
    private var boundAggregateSampleRate: Double = 0
    private var selectedBundleID: String?
    private var boundProcessIDs: Set<AudioObjectID> = []
    private var startGeneration: UInt64 = 0
    private var canRecoverSilenceAfterRebind = false

    // Audio-thread-only DSP & zero-fill tracking (accessed serially on `ioQueue` while IOProc is active).
    private let monoPool = MonoBufferPool(slotCount: 16)
    private let levelMeter = AudioLevelMeter()
    private let preprocessor = AudioPreprocessor()
    private var ioWasAutoGainEnabled = true
    private var ioWasSilent = true
    private var ioLastNonZeroSyncNanos: UInt64 = 0

    // Core Audio listeners and periodic diagnostics timer on `controlQueue`.
    private var defaultOutputListenerBlock: AudioObjectPropertyListenerBlock?
    private var outputAliveListenerBlock: AudioObjectPropertyListenerBlock?
    private var outputSampleRateListenerBlock: AudioObjectPropertyListenerBlock?
    private var aggregateSampleRateListenerBlock: AudioObjectPropertyListenerBlock?
    private var observedOutputDeviceID = CoreAudioUtil.unknownObject
    private var observedAggregateDeviceID = CoreAudioUtil.unknownObject
    private var diagnosticsTimer: DispatchSourceTimer?

    init() {}

    deinit {
        stop()
    }

    private(set) var isMutingOutput: Bool {
        get { callbackLock.withLock { _isMutingOutput } }
        set { callbackLock.withLock { _isMutingOutput = newValue } }
    }

    func start(muteOutput: Bool = false, bundleID: String? = nil) throws {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        if isRunning {
            guard isMutingOutput != muteOutput || selectedBundleID != bundleID else { return }
            let oldMute = isMutingOutput
            EchoLog.audio.info(
                "SystemAudioTap restarting to switch muteOutput (\(oldMute, privacy: .public) -> \(muteOutput, privacy: .public))"
            )
            stopLocked(preserveMuteState: false)
        }
        selectedBundleID = bundleID
        isMutingOutput = muteOutput
        try startLocked()
    }

    func stop() {
        lifecycleLock.lock()
        defer { lifecycleLock.unlock() }
        stopLocked(preserveMuteState: false)
        selectedBundleID = nil
    }

    // MARK: Testable Mono Extraction Helper

    /// Extracts mono Float32 samples from the tap's slice of an aggregate `AudioBufferList`
    /// starting at `startIndex` (handling combo devices whose input buffers precede the tap).
    internal static func extractTapMono(
        from rawBuffers: [AudioBuffer],
        startIndex: Int,
        format: AVAudioFormat,
        into destination: AVAudioPCMBuffer
    ) -> Bool {
        extractTapMonoCollection(from: rawBuffers, startIndex: startIndex, format: format, into: destination)
    }

    private static func extractTapMonoCollection<Buffers: RandomAccessCollection>(
        from rawBuffers: Buffers,
        startIndex: Int,
        format: AVAudioFormat,
        into destination: AVAudioPCMBuffer
    ) -> Bool where Buffers.Element == AudioBuffer, Buffers.Index == Int {
        guard startIndex >= 0, startIndex < rawBuffers.count else { return false }
        let firstBuffer = rawBuffers[startIndex]
        guard let firstData = firstBuffer.mData, firstBuffer.mDataByteSize > 0 else { return false }
        guard let dst = destination.floatChannelData?[0] else { return false }

        let firstChannels = Int(firstBuffer.mNumberChannels)
        let formatChannels = max(1, Int(format.channelCount))
        let isNonInterleavedMultiBuffer = firstChannels <= 1
            && !format.isInterleaved
            && formatChannels >= 2
            && startIndex + formatChannels <= rawBuffers.count

        switch format.commonFormat {
        case .pcmFormatFloat32:
            let bytesPerSample = MemoryLayout<Float>.size
            if isNonInterleavedMultiBuffer {
                var minByteSize = firstBuffer.mDataByteSize
                for ch in 0..<formatChannels {
                    let buf = rawBuffers[startIndex + ch]
                    guard buf.mData != nil, buf.mDataByteSize > 0 else { return false }
                    if buf.mDataByteSize < minByteSize {
                        minByteSize = buf.mDataByteSize
                    }
                }
                let frameCount = Int(minByteSize) / bytesPerSample
                guard frameCount > 0, Int(destination.frameCapacity) >= frameCount else { return false }
                destination.frameLength = AVAudioFrameCount(frameCount)

                if formatChannels == 2,
                   let src0 = rawBuffers[startIndex].mData?.assumingMemoryBound(to: Float.self),
                   let src1 = rawBuffers[startIndex + 1].mData?.assumingMemoryBound(to: Float.self)
                {
                    AudioDownmixer.downmixStereoFloat32(
                        left: src0,
                        right: src1,
                        stride: 1,
                        into: dst,
                        frameCount: frameCount
                    )
                    return true
                }

                guard let src0 = rawBuffers[startIndex].mData?.assumingMemoryBound(to: Float.self) else {
                    return false
                }
                let n = vDSP_Length(frameCount)
                var invN: Float = 1.0 / Float(formatChannels)
                vDSP_vsmul(src0, 1, &invN, dst, 1, n)
                for ch in 1..<formatChannels {
                    guard let srcCh = rawBuffers[startIndex + ch].mData?.assumingMemoryBound(to: Float.self) else {
                        return false
                    }
                    vDSP_vsma(srcCh, 1, &invN, dst, 1, dst, 1, n)
                }
                return true
            }

            let chCount = max(1, firstChannels)
            let frameCount = Int(firstBuffer.mDataByteSize) / (bytesPerSample * chCount)
            guard frameCount > 0, Int(destination.frameCapacity) >= frameCount else { return false }
            destination.frameLength = AVAudioFrameCount(frameCount)
            let src = firstData.assumingMemoryBound(to: Float.self)

            if chCount == 1 {
                memcpy(dst, src, frameCount * bytesPerSample)
                return true
            }
            if chCount == 2 {
                AudioDownmixer.downmixStereoFloat32(
                    left: src,
                    right: src.advanced(by: 1),
                    stride: 2,
                    into: dst,
                    frameCount: frameCount
                )
                return true
            }
            let s = vDSP_Stride(chCount)
            let n = vDSP_Length(frameCount)
            var invN: Float = 1.0 / Float(chCount)
            vDSP_vsmul(src, s, &invN, dst, 1, n)
            for ch in 1..<chCount {
                vDSP_vsma(src.advanced(by: ch), s, &invN, dst, 1, dst, 1, n)
            }
            return true

        case .pcmFormatInt16:
            let bytesPerSample = MemoryLayout<Int16>.size
            let scale: Float = 1.0 / 32768.0
            if isNonInterleavedMultiBuffer {
                var minByteSize = firstBuffer.mDataByteSize
                for ch in 0..<formatChannels {
                    let buf = rawBuffers[startIndex + ch]
                    guard buf.mData != nil, buf.mDataByteSize > 0 else { return false }
                    if buf.mDataByteSize < minByteSize {
                        minByteSize = buf.mDataByteSize
                    }
                }
                let frameCount = Int(minByteSize) / bytesPerSample
                guard frameCount > 0, Int(destination.frameCapacity) >= frameCount else { return false }
                destination.frameLength = AVAudioFrameCount(frameCount)
                let inv = scale / Float(formatChannels)
                for i in 0..<frameCount {
                    var sum: Float = 0
                    for ch in 0..<formatChannels {
                        let ptr = rawBuffers[startIndex + ch].mData!.assumingMemoryBound(to: Int16.self)
                        sum += Float(ptr[i])
                    }
                    dst[i] = sum * inv
                }
                return true
            }

            let chCount = max(1, firstChannels)
            let frameCount = Int(firstBuffer.mDataByteSize) / (bytesPerSample * chCount)
            guard frameCount > 0, Int(destination.frameCapacity) >= frameCount else { return false }
            destination.frameLength = AVAudioFrameCount(frameCount)
            let src = firstData.assumingMemoryBound(to: Int16.self)
            let inv = scale / Float(chCount)
            for i in 0..<frameCount {
                var sum: Float = 0
                let base = i * chCount
                for ch in 0..<chCount {
                    sum += Float(src[base + ch])
                }
                dst[i] = sum * inv
            }
            return true

        case .pcmFormatInt32:
            let bytesPerSample = MemoryLayout<Int32>.size
            let scale: Float = 1.0 / 2_147_483_648.0
            if isNonInterleavedMultiBuffer {
                var minByteSize = firstBuffer.mDataByteSize
                for ch in 0..<formatChannels {
                    let buf = rawBuffers[startIndex + ch]
                    guard buf.mData != nil, buf.mDataByteSize > 0 else { return false }
                    if buf.mDataByteSize < minByteSize {
                        minByteSize = buf.mDataByteSize
                    }
                }
                let frameCount = Int(minByteSize) / bytesPerSample
                guard frameCount > 0, Int(destination.frameCapacity) >= frameCount else { return false }
                destination.frameLength = AVAudioFrameCount(frameCount)
                let inv = scale / Float(formatChannels)
                for i in 0..<frameCount {
                    var sum: Float = 0
                    for ch in 0..<formatChannels {
                        let ptr = rawBuffers[startIndex + ch].mData!.assumingMemoryBound(to: Int32.self)
                        sum += Float(ptr[i])
                    }
                    dst[i] = sum * inv
                }
                return true
            }

            let chCount = max(1, firstChannels)
            let frameCount = Int(firstBuffer.mDataByteSize) / (bytesPerSample * chCount)
            guard frameCount > 0, Int(destination.frameCapacity) >= frameCount else { return false }
            destination.frameLength = AVAudioFrameCount(frameCount)
            let src = firstData.assumingMemoryBound(to: Int32.self)
            let inv = scale / Float(chCount)
            for i in 0..<frameCount {
                var sum: Float = 0
                let base = i * chCount
                for ch in 0..<chCount {
                    sum += Float(src[base + ch])
                }
                dst[i] = sum * inv
            }
            return true

        default:
            return false
        }
    }

    // MARK: Lifecycle Internals (requires `lifecycleLock`)

    private func startLocked() throws {
        startGeneration &+= 1
        let gen = startGeneration
        let staleRebind = callbackLock.withLock { () -> DispatchWorkItem? in
            let work = pendingRebindWorkItem
            pendingRebindWorkItem = nil
            return work
        }
        staleRebind?.cancel()

        do {
            // 1. Exclude this process from the global tap.
            let pid = ProcessInfo.processInfo.processIdentifier
            let ownProcessObjectID = (try? CoreAudioUtil.translatePIDToProcessObject(pid))
                ?? CoreAudioUtil.unknownObject
            let excludedProcesses: [AudioObjectID]
            if ownProcessObjectID != CoreAudioUtil.unknownObject {
                excludedProcesses = [ownProcessObjectID]
            } else {
                EchoLog.audio.info(
                    "SystemAudioTap: own PID \(pid, privacy: .public) has no AudioObjectID yet; excluding via bundleIDs"
                )
                excludedProcesses = []
            }

            let tapUUID = UUID()
            let tapDescription: CATapDescription
            if let selectedBundleID {
                let processIDs = try Self.requireScopedProcessIDs(for: selectedBundleID)
                boundProcessIDs = processIDs
                tapDescription = CATapDescription(stereoMixdownOfProcesses: processIDs.sorted())
            } else {
                tapDescription = CATapDescription(stereoGlobalTapButExcludeProcesses: excludedProcesses)
            }
            tapDescription.name = "EchoLens System Audio Tap"
            tapDescription.uuid = tapUUID
            tapDescription.isPrivate = true
            tapDescription.isMixdown = true
            tapDescription.isExclusive = selectedBundleID == nil
            tapDescription.isMono = false
            tapDescription.muteBehavior = isMutingOutput ? .mutedWhenTapped : .unmuted
            if selectedBundleID == nil && excludedProcesses.isEmpty {
                tapDescription.bundleIDs = [Bundle.main.bundleIdentifier ?? "com.echolens.app"]
            }

            var createdTapID = CoreAudioUtil.unknownObject
            let tapStatus = AudioHardwareCreateProcessTap(tapDescription, &createdTapID)
            guard tapStatus == noErr, createdTapID != CoreAudioUtil.unknownObject else {
                throw CoreAudioUtil.makeError(
                    status: tapStatus,
                    operation: "AudioHardwareCreateProcessTap",
                    message: "无法创建系统音频 Tap（请确认已在“系统设置 › 隐私与安全性 › 录屏与系统录音”中授权）"
                )
            }
            self.tapID = createdTapID

            // 2. Read the tap's audio format and UID.
            var asbd = try CoreAudioUtil.getProperty(
                createdTapID,
                selector: kAudioTapPropertyFormat,
                initialValue: AudioStreamBasicDescription()
            )
            guard asbd.mSampleRate > 0,
                  asbd.mChannelsPerFrame > 0,
                  let tapPropertyFormat = CoreAudioUtil.makeAVAudioFormat(from: &asbd)
            else {
                throw CoreAudioUtil.makeError(
                    status: kAudioFormatUnsupportedDataFormatError,
                    operation: "kAudioTapPropertyFormat",
                    message: "系统音频 Tap 返回了无效的音频格式"
                )
            }

            let tapUIDString = (try? CoreAudioUtil.getCFStringProperty(
                createdTapID,
                selector: kAudioTapPropertyUID
            )) ?? tapUUID.uuidString

            // 3. Resolve current default output device to clock the private aggregate device.
            let outputDeviceID = CoreAudioUtil.defaultOutputDeviceID()
            guard outputDeviceID != CoreAudioUtil.unknownObject,
                  !CoreAudioUtil.isPrivateAggregateDevice(outputDeviceID)
            else {
                throw CoreAudioUtil.makeError(
                    status: kAudioHardwareBadDeviceError,
                    operation: "kAudioHardwarePropertyDefaultOutputDevice",
                    message: "找不到可用的默认输出设备"
                )
            }
            let outputUID = try CoreAudioUtil.deviceUID(outputDeviceID)
            let outputName = CoreAudioUtil.deviceName(outputDeviceID)
            self.boundOutputDeviceID = outputDeviceID

            // 4. Create private aggregate device combining the output clock and process tap.
            let aggregateUID = CoreAudioUtil.privateAggregateDeviceUIDPrefix + UUID().uuidString
            let aggregateDescription: [String: Any] = [
                kAudioAggregateDeviceNameKey: "EchoLens-SystemTap",
                kAudioAggregateDeviceUIDKey: aggregateUID,
                kAudioAggregateDeviceMainSubDeviceKey: outputUID,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                kAudioAggregateDeviceTapAutoStartKey: true,
                kAudioAggregateDeviceSubDeviceListKey: [
                    [kAudioSubDeviceUIDKey: outputUID]
                ],
                kAudioAggregateDeviceTapListKey: [
                    [
                        kAudioSubTapDriftCompensationKey: true,
                        kAudioSubTapUIDKey: tapUIDString
                    ]
                ]
            ]

            var createdAggregateID = CoreAudioUtil.unknownObject
            let aggStatus = AudioHardwareCreateAggregateDevice(
                aggregateDescription as CFDictionary,
                &createdAggregateID
            )
            guard aggStatus == noErr, createdAggregateID != CoreAudioUtil.unknownObject else {
                throw CoreAudioUtil.makeError(
                    status: aggStatus,
                    operation: "AudioHardwareCreateAggregateDevice",
                    message: "无法创建系统音频私有聚合设备"
                )
            }
            self.aggregateDeviceID = createdAggregateID

            // 5. Inspect aggregate input stream layout (subdevice inputs come first, tap stream(s) last).
            let streamInfo = CoreAudioUtil.aggregateInputStreamInfo(createdAggregateID)
            let layout = Self.resolveTapStreamLayout(
                streamInfo: streamInfo,
                fallbackFormat: tapPropertyFormat
            )
            self.tapBufferStartIndex = layout.startIndex
            self.tapBufferCount = layout.bufferCount
            self.tapFormat = layout.format

            self.boundOutputSampleRate = CoreAudioUtil.deviceNominalSampleRate(outputDeviceID)
                ?? layout.format.sampleRate
            self.boundAggregateSampleRate = CoreAudioUtil.deviceNominalSampleRate(createdAggregateID)
                ?? layout.format.sampleRate

            let formatSummary = Self.makeFormatSummary(
                format: layout.format,
                startIndex: layout.startIndex,
                totalBuffers: max(1, streamInfo.count)
            )
            let nowNanos = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            diagnosticsLock.withLock { state in
                state.startNanos = nowNanos
                state.lastNonZeroAudioNanos = 0
                state.silenceWithActiveAppSinceNanos = 0
                state.silenceWarningActive = false
                state.formatSummary = formatSummary
            }

            // 6. Preallocate mono output buffer pool and reset DSP state before starting IO.
            monoPool.prepare(sampleRate: layout.format.sampleRate, initialCapacity: 4096)
            levelMeter.reset()
            preprocessor.reset()
            ioWasAutoGainEnabled = autoGainEnabled
            ioWasSilent = true
            ioLastNonZeroSyncNanos = 0

            callbackLock.withLock {
                ioActive = true
                activeGeneration = gen
            }

            // 7. Create IOProc on dedicated serial queue and start the aggregate device.
            let startIdx = layout.startIndex
            let resolvedTapFormat = layout.format
            var createdProcID: AudioDeviceIOProcID?
            let procStatus = AudioDeviceCreateIOProcIDWithBlock(
                &createdProcID,
                createdAggregateID,
                ioQueue
            ) { [weak self] _, inInputData, _, _, _ in
                self?.handleIO(inInputData, expectedFormat: resolvedTapFormat, startIndex: startIdx, generation: gen)
            }
            guard procStatus == noErr, let validProcID = createdProcID else {
                throw CoreAudioUtil.makeError(
                    status: procStatus,
                    operation: "AudioDeviceCreateIOProcIDWithBlock",
                    message: "注册系统音频采集回调失败"
                )
            }
            self.ioProcID = validProcID

            let startStatus = AudioDeviceStart(createdAggregateID, validProcID)
            guard startStatus == noErr else {
                throw CoreAudioUtil.makeError(
                    status: startStatus,
                    operation: "AudioDeviceStart",
                    message: "启动系统音频采集失败"
                )
            }
            self.ioDeviceStarted = true
            self.isRunning = true

            installDeviceListenersLocked(outputDeviceID: outputDeviceID, aggregateDeviceID: createdAggregateID)
            startDiagnosticsTimerLocked(expectedGeneration: gen)

            EchoLog.audio.info(
                "SystemAudioTap started (output=\(outputName, privacy: .public), outputID=\(outputDeviceID, privacy: .public), rate=\(Int(resolvedTapFormat.sampleRate.rounded()), privacy: .public) Hz, ch=\(resolvedTapFormat.channelCount, privacy: .public), interleaved=\(resolvedTapFormat.isInterleaved, privacy: .public), tapBuf=\(startIdx, privacy: .public)/\(max(1, streamInfo.count), privacy: .public), tapBufCount=\(layout.bufferCount, privacy: .public), muteOutput=\(self.isMutingOutput, privacy: .public))"
            )
        } catch {
            if !(error is ScopeError) {
                EchoLog.audio.error("SystemAudioTap start failed: \(error.localizedDescription, privacy: .public)")
            }
            stopLocked(preserveMuteState: false)
            throw error
        }
    }

    private func stopLocked(preserveMuteState: Bool = false) {
        startGeneration &+= 1
        if !preserveMuteState { canRecoverSilenceAfterRebind = false }
        let staleRebind = callbackLock.withLock { () -> DispatchWorkItem? in
            ioActive = false
            _isRunning = false
            activeGeneration = 0
            if !preserveMuteState {
                _isMutingOutput = false
            }
            let work = pendingRebindWorkItem
            pendingRebindWorkItem = nil
            return work
        }
        staleRebind?.cancel()
        diagnosticsTimer?.cancel()
        diagnosticsTimer = nil

        removeDeviceListenersLocked()

        let currentAggregateID = aggregateDeviceID
        let currentProcID = ioProcID
        let currentTapID = tapID

        if currentAggregateID != CoreAudioUtil.unknownObject {
            if ioDeviceStarted, let proc = currentProcID {
                let stopStatus = AudioDeviceStop(currentAggregateID, proc)
                if stopStatus != noErr {
                    EchoLog.audio.warning(
                        "AudioDeviceStop warning: \(CoreAudioUtil.formatOSStatus(stopStatus), privacy: .public)"
                    )
                }
            }
            if let proc = currentProcID {
                let destroyProcStatus = AudioDeviceDestroyIOProcID(currentAggregateID, proc)
                if destroyProcStatus != noErr {
                    EchoLog.audio.warning(
                        "AudioDeviceDestroyIOProcID warning: \(CoreAudioUtil.formatOSStatus(destroyProcStatus), privacy: .public)"
                    )
                }
            }
            let destroyAggStatus = AudioHardwareDestroyAggregateDevice(currentAggregateID)
            if destroyAggStatus != noErr {
                EchoLog.audio.warning(
                    "AudioHardwareDestroyAggregateDevice warning: \(CoreAudioUtil.formatOSStatus(destroyAggStatus), privacy: .public)"
                )
            }
        }

        if currentTapID != CoreAudioUtil.unknownObject {
            let destroyTapStatus = AudioHardwareDestroyProcessTap(currentTapID)
            if destroyTapStatus != noErr {
                EchoLog.audio.warning(
                    "AudioHardwareDestroyProcessTap warning: \(CoreAudioUtil.formatOSStatus(destroyTapStatus), privacy: .public)"
                )
            }
        }

        ioDeviceStarted = false
        ioProcID = nil
        aggregateDeviceID = CoreAudioUtil.unknownObject
        tapID = CoreAudioUtil.unknownObject
        tapFormat = nil
        tapBufferStartIndex = 0
        tapBufferCount = 1
        boundOutputDeviceID = CoreAudioUtil.unknownObject
        boundOutputSampleRate = 0
        boundAggregateSampleRate = 0
        boundProcessIDs = []

        // Safe to clear after AudioDeviceDestroyIOProcID has drained any in-flight ioQueue block.
        monoPool.clear()
        levelMeter.reset()
        preprocessor.reset()
        ioWasAutoGainEnabled = true
        ioWasSilent = true
        ioLastNonZeroSyncNanos = 0

        let shouldClearWarning = diagnosticsLock.withLock { state -> Bool in
            let wasActive = state.silenceWarningActive
            state.startNanos = 0
            state.lastNonZeroAudioNanos = 0
            state.silenceWithActiveAppSinceNanos = 0
            state.silenceWarningActive = false
            state.formatSummary = "未启动"
            return wasActive
        }
        if shouldClearWarning {
            let warnCB = callbackLock.withLock { _onSilenceWarning }
            warnCB?(nil)
        }
    }

    private static func resolveTapStreamLayout(
        streamInfo: [(bufferIndex: Int, channelCount: Int, format: AVAudioFormat?)],
        fallbackFormat: AVAudioFormat
    ) -> (startIndex: Int, bufferCount: Int, format: AVAudioFormat) {
        guard let last = streamInfo.last else {
            let bufCount = fallbackFormat.isInterleaved ? 1 : max(1, Int(fallbackFormat.channelCount))
            return (0, bufCount, fallbackFormat)
        }

        if streamInfo.count >= 2 {
            let prev = streamInfo[streamInfo.count - 2]
            let streamSaysNonInterleaved = last.format.map { !$0.isInterleaved } ?? !fallbackFormat.isInterleaved
            if last.channelCount == 1,
               prev.channelCount == 1,
               streamSaysNonInterleaved,
               fallbackFormat.channelCount == 2
            {
                let resolvedFormat: AVAudioFormat
                if let fmt = last.format, fmt.sampleRate > 0, fmt.channelCount == 2, !fmt.isInterleaved {
                    resolvedFormat = fmt
                } else if let fmt = last.format, fmt.sampleRate > 0,
                          let nonInterleavedStereo = AVAudioFormat(
                              commonFormat: fmt.commonFormat,
                              sampleRate: fmt.sampleRate,
                              channels: 2,
                              interleaved: false
                          )
                {
                    resolvedFormat = nonInterleavedStereo
                } else {
                    resolvedFormat = fallbackFormat
                }
                return (streamInfo.count - 2, 2, resolvedFormat)
            }
        }

        let resolvedFormat: AVAudioFormat
        if let fmt = last.format, fmt.sampleRate > 0, fmt.channelCount > 0 {
            resolvedFormat = fmt
        } else {
            resolvedFormat = fallbackFormat
        }
        return (streamInfo.count - 1, 1, resolvedFormat)
    }

    private static func makeFormatSummary(
        format: AVAudioFormat,
        startIndex: Int,
        totalBuffers: Int
    ) -> String {
        let rate = Int(format.sampleRate.rounded())
        let ch = format.channelCount
        let layoutNote = format.isInterleaved ? "" : " non-interleaved"
        if totalBuffers > 1 {
            return "\(rate) Hz · \(ch)ch\(layoutNote) · buf[\(startIndex)]/\(totalBuffers)"
        }
        return "\(rate) Hz · \(ch)ch\(layoutNote)"
    }

    // MARK: IO Callback (`ioQueue`)

    private func handleIO(
        _ inInputData: UnsafePointer<AudioBufferList>,
        expectedFormat: AVAudioFormat,
        startIndex: Int,
        generation: UInt64
    ) {
        let (active, autoGain, bufferCallback, levelCallback) = callbackLock.withLock {
            (ioActive && activeGeneration == generation, _autoGainEnabled, _onBuffer, _onLevel)
        }
        guard active else { return }

        let rawList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inInputData))
        guard startIndex >= 0, startIndex < rawList.count else { return }
        let firstTapBuffer = rawList[startIndex]
        guard firstTapBuffer.mData != nil, firstTapBuffer.mDataByteSize > 0 else { return }

        let bitsPerChannel = expectedFormat.streamDescription.pointee.mBitsPerChannel
        let bytesPerSample = max(1, Int((bitsPerChannel > 0 ? bitsPerChannel : 32) / 8))
        let bufChannels = max(1, Int(firstTapBuffer.mNumberChannels))
        let frameCount = Int(firstTapBuffer.mDataByteSize) / (bytesPerSample * bufChannels)
        guard frameCount > 0 else { return }

        guard let monoBuffer = monoPool.nextBuffer(
            frameCount: AVAudioFrameCount(frameCount),
            sampleRate: expectedFormat.sampleRate
        ) else {
            return
        }

        guard Self.extractTapMonoCollection(
            from: rawList,
            startIndex: startIndex,
            format: expectedFormat,
            into: monoBuffer
        ), let monoSamples = monoBuffer.floatChannelData?[0] else {
            return
        }

        let actualFrames = Int(monoBuffer.frameLength)
        guard actualFrames > 0 else { return }

        // Measure raw pre-AGC RMS so UI meters and zero-fill detection stay faithful.
        var rawRMS: Float = 0
        vDSP_rmsqv(monoSamples, 1, &rawRMS, vDSP_Length(actualFrames))
        if !rawRMS.isFinite {
            AudioPreprocessor.sanitizeNonFinite(samples: monoSamples, frameCount: actualFrames)
            vDSP_rmsqv(monoSamples, 1, &rawRMS, vDSP_Length(actualFrames))
            if !rawRMS.isFinite {
                rawRMS = 0
            }
        }

        if let level = levelMeter.process(
            rms: rawRMS,
            frameCount: actualFrames,
            sampleRate: expectedFormat.sampleRate
        ) {
            levelCallback?(level)
        }

        if rawRMS > 1e-5 {
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let shouldSync = ioWasSilent
                || ioLastNonZeroSyncNanos == 0
                || (now &- ioLastNonZeroSyncNanos >= 200_000_000)
            ioWasSilent = false
            if shouldSync {
                ioLastNonZeroSyncNanos = now
                let shouldClearWarning = diagnosticsLock.withLock { state -> Bool in
                    state.lastNonZeroAudioNanos = now
                    state.silenceWithActiveAppSinceNanos = 0
                    if state.silenceWarningActive {
                        state.silenceWarningActive = false
                        return true
                    }
                    return false
                }
                if shouldClearWarning {
                    controlQueue.async { [weak self] in
                        guard let self else { return }
                        let isCurrent = self.callbackLock.withLock {
                            self._isRunning && self.activeGeneration == generation
                        }
                        guard isCurrent else { return }
                        EchoLog.audio.info("SystemAudioTap audio resumed; clearing silence warning")
                        self.onSilenceWarning?(nil)
                    }
                }
            }
        } else {
            ioWasSilent = true
        }

        if autoGain {
            if !ioWasAutoGainEnabled {
                preprocessor.reset()
            }
            preprocessor.process(
                samples: monoSamples,
                frameCount: actualFrames,
                sampleRate: expectedFormat.sampleRate
            )
        } else if ioWasAutoGainEnabled {
            preprocessor.reset()
        }
        ioWasAutoGainEnabled = autoGain

        bufferCallback?(monoBuffer)
    }

    // MARK: Periodic Diagnostics & Silent Zero-Fill Detection (`controlQueue`)

    private func startDiagnosticsTimerLocked(expectedGeneration: UInt64) {
        diagnosticsTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: controlQueue)
        timer.schedule(deadline: .now() + .seconds(2), repeating: .seconds(2), leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in
            self?.evaluateDiagnostics(expectedGeneration: expectedGeneration)
        }
        diagnosticsTimer = timer
        timer.resume()

        controlQueue.async { [weak self] in
            self?.evaluateDiagnostics(expectedGeneration: expectedGeneration)
        }
    }

    private func evaluateDiagnostics(expectedGeneration: UInt64) {
        let isValid = callbackLock.withLock {
            _isRunning && activeGeneration == expectedGeneration
        }
        guard isValid else { return }

        guard lifecycleLock.try() else { return }
        guard startGeneration == expectedGeneration else {
            lifecycleLock.unlock()
            return
        }
        let scope = selectedBundleID
        if let scope,
           let processIDs = try? CoreAudioUtil.audioProcessIDs(for: scope),
           !processIDs.isEmpty,
           processIDs != boundProcessIDs
        {
            let activeOutputIDs = (try? CoreAudioUtil.audioProcessIDs(for: scope, runningOutputOnly: true)) ?? []
            if !activeOutputIDs.isSubset(of: boundProcessIDs)
                || (!boundProcessIDs.isEmpty && processIDs.isDisjoint(with: boundProcessIDs))
            {
                restartAndUnlock()
                return
            }
        }
        lifecycleLock.unlock()

        let apps = CoreAudioUtil.activeOutputAudioApps(matchingBundleID: scope)
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let silenceThresholdNanos: UInt64 = 4_000_000_000

        let outcome = diagnosticsLock.withLock { state -> (summary: String, warningTransition: String??) in
            let summary = state.formatSummary
            if apps.isEmpty {
                state.silenceWithActiveAppSinceNanos = 0
                if state.silenceWarningActive {
                    state.silenceWarningActive = false
                    return (summary, .some(nil))
                }
                return (summary, nil)
            }

            if state.lastNonZeroAudioNanos != 0 && (now &- state.lastNonZeroAudioNanos) < 1_000_000_000 {
                state.silenceWithActiveAppSinceNanos = 0
                if state.silenceWarningActive {
                    state.silenceWarningActive = false
                    return (summary, .some(nil))
                }
                return (summary, nil)
            }

            let lastAudioOrStart = max(state.startNanos, state.lastNonZeroAudioNanos)
            if state.silenceWithActiveAppSinceNanos == 0 {
                if state.lastNonZeroAudioNanos == 0 && (now &- state.startNanos) <= 2_500_000_000 {
                    state.silenceWithActiveAppSinceNanos = state.startNanos
                } else {
                    state.silenceWithActiveAppSinceNanos = now
                }
            }

            let silentSinceAudio = now &- lastAudioOrStart
            let silentWithApp = now &- state.silenceWithActiveAppSinceNanos
            if silentSinceAudio >= silenceThresholdNanos,
               silentWithApp >= silenceThresholdNanos,
               !state.silenceWarningActive
            {
                state.silenceWarningActive = true
                let msg = "检测到 \(apps.joined(separator: "、")) 正在播放，但系统音频为静音 — 请在「系统设置 › 隐私与安全性 › 录屏与系统录音」确认允许 EchoLens（若已勾选请取消重勾并重启）"
                return (summary, .some(msg))
            }
            return (summary, nil)
        }

        let (stillCurrent, diagCallback, warnCallback) = callbackLock.withLock {
            (_isRunning && activeGeneration == expectedGeneration, _onDiagnosticsUpdate, _onSilenceWarning)
        }
        guard stillCurrent else { return }

        diagCallback?(apps, outcome.summary)
        if let transition = outcome.warningTransition {
            if let warningMessage = transition {
                if recoverSilenceAfterRebind(expectedGeneration: expectedGeneration) { return }
                EchoLog.audio.warning(
                    "SystemAudioTap silence warning triggered (activeApps=\(apps.joined(separator: ", "), privacy: .public), format=\(outcome.summary, privacy: .public))"
                )
                warnCallback?(warningMessage)
            } else {
                EchoLog.audio.info("SystemAudioTap silence warning cleared")
                warnCallback?(nil)
            }
        }
    }

    // MARK: Output Device & Sample Rate Change Handling

    private func installDeviceListenersLocked(outputDeviceID: AudioObjectID, aggregateDeviceID: AudioObjectID) {
        var defaultOutAddress = CoreAudioUtil.makeAddress(selector: kAudioHardwarePropertyDefaultOutputDevice)
        let defaultOutBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.scheduleOutputCheck()
        }
        if AudioObjectAddPropertyListenerBlock(
            CoreAudioUtil.systemObject,
            &defaultOutAddress,
            controlQueue,
            defaultOutBlock
        ) == noErr {
            defaultOutputListenerBlock = defaultOutBlock
        }

        if outputDeviceID != CoreAudioUtil.unknownObject {
            observedOutputDeviceID = outputDeviceID

            var aliveAddress = CoreAudioUtil.makeAddress(selector: kAudioDevicePropertyDeviceIsAlive)
            let aliveBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.scheduleOutputCheck()
            }
            if AudioObjectAddPropertyListenerBlock(
                outputDeviceID,
                &aliveAddress,
                controlQueue,
                aliveBlock
            ) == noErr {
                outputAliveListenerBlock = aliveBlock
            }

            var outRateAddress = CoreAudioUtil.makeAddress(selector: kAudioDevicePropertyNominalSampleRate)
            let outRateBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.scheduleOutputCheck()
            }
            if AudioObjectAddPropertyListenerBlock(
                outputDeviceID,
                &outRateAddress,
                controlQueue,
                outRateBlock
            ) == noErr {
                outputSampleRateListenerBlock = outRateBlock
            }
        }

        if aggregateDeviceID != CoreAudioUtil.unknownObject {
            observedAggregateDeviceID = aggregateDeviceID

            var aggRateAddress = CoreAudioUtil.makeAddress(selector: kAudioDevicePropertyNominalSampleRate)
            let aggRateBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.scheduleOutputCheck()
            }
            if AudioObjectAddPropertyListenerBlock(
                aggregateDeviceID,
                &aggRateAddress,
                controlQueue,
                aggRateBlock
            ) == noErr {
                aggregateSampleRateListenerBlock = aggRateBlock
            }
        }
    }

    private func removeDeviceListenersLocked() {
        if let block = defaultOutputListenerBlock {
            var addr = CoreAudioUtil.makeAddress(selector: kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(CoreAudioUtil.systemObject, &addr, controlQueue, block)
            defaultOutputListenerBlock = nil
        }
        if observedOutputDeviceID != CoreAudioUtil.unknownObject {
            if let block = outputAliveListenerBlock {
                var addr = CoreAudioUtil.makeAddress(selector: kAudioDevicePropertyDeviceIsAlive)
                AudioObjectRemovePropertyListenerBlock(observedOutputDeviceID, &addr, controlQueue, block)
                outputAliveListenerBlock = nil
            }
            if let block = outputSampleRateListenerBlock {
                var addr = CoreAudioUtil.makeAddress(selector: kAudioDevicePropertyNominalSampleRate)
                AudioObjectRemovePropertyListenerBlock(observedOutputDeviceID, &addr, controlQueue, block)
                outputSampleRateListenerBlock = nil
            }
            observedOutputDeviceID = CoreAudioUtil.unknownObject
        }
        if observedAggregateDeviceID != CoreAudioUtil.unknownObject {
            if let block = aggregateSampleRateListenerBlock {
                var addr = CoreAudioUtil.makeAddress(selector: kAudioDevicePropertyNominalSampleRate)
                AudioObjectRemovePropertyListenerBlock(observedAggregateDeviceID, &addr, controlQueue, block)
                aggregateSampleRateListenerBlock = nil
            }
            observedAggregateDeviceID = CoreAudioUtil.unknownObject
        }
    }

    private func scheduleOutputCheck() {
        let (previousWork, workToSchedule): (DispatchWorkItem?, DispatchWorkItem?) = callbackLock.withLock {
            guard _isRunning, activeGeneration != 0 else { return (nil, nil) }
            let gen = activeGeneration
            let previous = pendingRebindWorkItem
            let work = DispatchWorkItem { [weak self] in
                self?.rebindIfNeeded(expectedGeneration: gen)
            }
            pendingRebindWorkItem = work
            return (previous, work)
        }
        previousWork?.cancel()
        guard let workToSchedule else { return }

        // Coalesce device and sample-rate notifications while the route settles.
        controlQueue.asyncAfter(deadline: .now() + .milliseconds(600), execute: workToSchedule)
    }

    private func rebindIfNeeded(expectedGeneration: UInt64) {
        let isValid = callbackLock.withLock {
            _isRunning && activeGeneration == expectedGeneration
        }
        guard isValid else { return }

        guard lifecycleLock.try() else { return }
        guard isRunning, startGeneration == expectedGeneration else {
            lifecycleLock.unlock()
            return
        }

        let currentDefault = CoreAudioUtil.defaultOutputDeviceID()
        let boundAlive = CoreAudioUtil.deviceIsAlive(boundOutputDeviceID)
        let aggAlive = CoreAudioUtil.deviceIsAlive(aggregateDeviceID)
        let outputChanged = currentDefault != CoreAudioUtil.unknownObject
            && !CoreAudioUtil.isPrivateAggregateDevice(currentDefault)
            && currentDefault != boundOutputDeviceID

        let currentOutputRate = CoreAudioUtil.deviceNominalSampleRate(boundOutputDeviceID)
        let currentAggRate = CoreAudioUtil.deviceNominalSampleRate(aggregateDeviceID)
        let sampleRateChanged =
            (currentOutputRate != nil && boundOutputSampleRate > 0 && abs(currentOutputRate! - boundOutputSampleRate) > 1.0)
            || (currentAggRate != nil && boundAggregateSampleRate > 0 && abs(currentAggRate! - boundAggregateSampleRate) > 1.0)

        guard outputChanged || !boundAlive || !aggAlive || sampleRateChanged else {
            lifecycleLock.unlock()
            return
        }

        let oldOut = boundOutputDeviceID
        let muteState = isMutingOutput
        EchoLog.audio.info(
            "SystemAudioTap rebinding aggregate device (oldOut=\(oldOut, privacy: .public), alive=\(boundAlive, privacy: .public), newOut=\(currentDefault, privacy: .public), aggAlive=\(aggAlive, privacy: .public), rateChanged=\(sampleRateChanged, privacy: .public), muteOutput=\(muteState, privacy: .public))"
        )
        canRecoverSilenceAfterRebind = true
        restartAndUnlock()
    }

    private func recoverSilenceAfterRebind(expectedGeneration: UInt64) -> Bool {
        guard lifecycleLock.try() else { return false }
        guard isRunning, startGeneration == expectedGeneration, canRecoverSilenceAfterRebind else {
            lifecycleLock.unlock()
            return false
        }
        canRecoverSilenceAfterRebind = false
        EchoLog.audio.info("SystemAudioTap restarting after persistent silence on the new route")
        restartAndUnlock()
        return true
    }

    private func restartAndUnlock() {
        stopLocked(preserveMuteState: true)
        do {
            try startLocked()
            lifecycleLock.unlock()
        } catch {
            lifecycleLock.unlock()
            let errorCallback = callbackLock.withLock { _onError }
            if error is ScopeError {
                errorCallback?(error.localizedDescription)
            } else {
                errorCallback?("系统音频采集恢复失败：\(error.localizedDescription)")
            }
        }
    }
}
