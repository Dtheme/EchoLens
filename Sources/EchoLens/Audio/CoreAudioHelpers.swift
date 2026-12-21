import Accelerate
import AppKit
import AudioToolbox
import AVFoundation
import CoreAudio
import Foundation

// MARK: - Core Audio Property & Error Helpers

/// Shared Core Audio inspection, device translation, and diagnostic error helpers.
enum CoreAudioUtil {
    /// UID prefix used by EchoLens's private aggregate tap devices so device pickers
    /// and route monitors can reliably ignore them.
    static let privateAggregateDeviceUIDPrefix = "com.echolens.audiotap."

    static let systemObject = AudioObjectID(kAudioObjectSystemObject)
    static let unknownObject = AudioObjectID(kAudioObjectUnknown)

    /// FourCC for built-in wired headphone data source (`'hdpn'`).
    static let dataSourceHeadphones: UInt32 = 0x6864_706E

    private static let errorDomain = "com.echolens.audio"

    static func isPermissionError(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == errorDomain && error.code == Int(kAudioDevicePermissionsError)
    }

    /// Converts an `OSStatus` to a concise `NSError` with Chinese localizedDescription.
    static func makeError(status: OSStatus, operation: String, message: String) -> NSError {
        let codeStr = formatOSStatus(status)
        let fullMessage = "\(message)（\(operation)，\(codeStr)）"
        return NSError(
            domain: errorDomain,
            code: Int(status),
            userInfo: [NSLocalizedDescriptionKey: fullMessage]
        )
    }

    static func formatOSStatus(_ status: OSStatus) -> String {
        if let fourCC = fourCCString(UInt32(bitPattern: status)) {
            return "OSStatus: \(status) / '\(fourCC)'"
        }
        return "OSStatus: \(status)"
    }

    static func fourCCString(_ code: UInt32) -> String? {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        guard bytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) else { return nil }
        return String(bytes: bytes, encoding: .ascii)
    }

    static func makeAddress(
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func hasProperty(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> Bool {
        guard objectID != unknownObject else { return false }
        var address = makeAddress(selector: selector, scope: scope, element: element)
        return AudioObjectHasProperty(objectID, &address)
    }

    static func getProperty<T>(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        initialValue: T
    ) throws -> T {
        var value = initialValue
        var size = UInt32(MemoryLayout<T>.size)
        var address = makeAddress(selector: selector, scope: scope, element: element)
        let status = withUnsafeMutablePointer(to: &value) { ptr in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr else {
            throw makeError(
                status: status,
                operation: "AudioObjectGetPropertyData(\(fourCCString(selector) ?? String(selector)))",
                message: L10n.tr("读取 Core Audio 属性失败")
            )
        }
        return value
    }

    static func getPropertyArray<T>(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) throws -> [T] {
        var address = makeAddress(selector: selector, scope: scope, element: element)
        var byteSize: UInt32 = 0
        let sizeStatus = AudioObjectGetPropertyDataSize(objectID, &address, 0, nil, &byteSize)
        guard sizeStatus == noErr else {
            throw makeError(
                status: sizeStatus,
                operation: "AudioObjectGetPropertyDataSize(\(fourCCString(selector) ?? String(selector)))",
                message: L10n.tr("读取 Core Audio 属性大小失败")
            )
        }
        let stride = MemoryLayout<T>.stride
        guard byteSize > 0, stride > 0 else { return [] }
        let count = Int(byteSize) / stride
        guard count > 0 else { return [] }

        let rawBuffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(byteSize),
            alignment: MemoryLayout<T>.alignment
        )
        defer { rawBuffer.deallocate() }

        var actualSize = byteSize
        let dataStatus = AudioObjectGetPropertyData(objectID, &address, 0, nil, &actualSize, rawBuffer)
        guard dataStatus == noErr else {
            throw makeError(
                status: dataStatus,
                operation: "AudioObjectGetPropertyData(\(fourCCString(selector) ?? String(selector)))",
                message: L10n.tr("读取 Core Audio 数组属性失败")
            )
        }
        let actualCount = Int(actualSize) / stride
        let typed = rawBuffer.bindMemory(to: T.self, capacity: actualCount)
        return Array(UnsafeBufferPointer(start: typed, count: actualCount))
    }

    static func getCFStringProperty(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) throws -> String {
        var address = makeAddress(selector: selector, scope: scope, element: element)
        var unmanagedString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &unmanagedString) { ptr in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfString = unmanagedString?.takeRetainedValue() else {
            throw makeError(
                status: status,
                operation: "AudioObjectGetPropertyData(\(fourCCString(selector) ?? String(selector)))",
                message: L10n.tr("读取 Core Audio 字符串属性失败")
            )
        }
        return cfString as String
    }

    static func getCFDictionaryProperty(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) throws -> [String: Any] {
        var address = makeAddress(selector: selector, scope: scope, element: element)
        var unmanagedDict: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        let status = withUnsafeMutablePointer(to: &unmanagedDict) { ptr in
            AudioObjectGetPropertyData(objectID, &address, 0, nil, &size, ptr)
        }
        guard status == noErr, let cfDict = unmanagedDict?.takeRetainedValue() else {
            throw makeError(
                status: status,
                operation: "AudioObjectGetPropertyData(\(fourCCString(selector) ?? String(selector)))",
                message: L10n.tr("读取 Core Audio 字典属性失败")
            )
        }
        return (cfDict as NSDictionary) as? [String: Any] ?? [:]
    }

    static func defaultOutputDeviceID() -> AudioObjectID {
        (try? getProperty(
            systemObject,
            selector: kAudioHardwarePropertyDefaultOutputDevice,
            initialValue: unknownObject
        )) ?? unknownObject
    }

    static func defaultInputDeviceID() -> AudioObjectID {
        (try? getProperty(
            systemObject,
            selector: kAudioHardwarePropertyDefaultInputDevice,
            initialValue: unknownObject
        )) ?? unknownObject
    }

    static func allDeviceIDs() -> [AudioObjectID] {
        (try? getPropertyArray(systemObject, selector: kAudioHardwarePropertyDevices)) ?? []
    }

    static func translateUIDToDevice(_ uid: String) throws -> AudioObjectID {
        var address = makeAddress(selector: kAudioHardwarePropertyTranslateUIDToDevice)
        let cfUID = uid as CFString
        var unmanagedUID = Unmanaged.passUnretained(cfUID)
        var deviceID = unknownObject
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let qualifierSize = UInt32(MemoryLayout<Unmanaged<CFString>>.size)
        let status = withExtendedLifetime(cfUID) {
            withUnsafePointer(to: &unmanagedUID) { qualPtr in
                AudioObjectGetPropertyData(
                    systemObject,
                    &address,
                    qualifierSize,
                    qualPtr,
                    &dataSize,
                    &deviceID
                )
            }
        }
        guard status == noErr else {
            throw makeError(
                status: status,
                operation: "kAudioHardwarePropertyTranslateUIDToDevice",
                message: L10n.tr("无法解析音频设备 UID")
            )
        }
        return deviceID
    }

    static func translatePIDToProcessObject(_ pid: pid_t) throws -> AudioObjectID {
        var address = makeAddress(selector: kAudioHardwarePropertyTranslatePIDToProcessObject)
        var targetPID = pid
        var processObjectID = unknownObject
        var dataSize = UInt32(MemoryLayout<AudioObjectID>.size)
        let qualifierSize = UInt32(MemoryLayout<pid_t>.size)
        let status = withUnsafePointer(to: &targetPID) { qualPtr in
            AudioObjectGetPropertyData(
                systemObject,
                &address,
                qualifierSize,
                qualPtr,
                &dataSize,
                &processObjectID
            )
        }
        guard status == noErr else {
            throw makeError(
                status: status,
                operation: "kAudioHardwarePropertyTranslatePIDToProcessObject",
                message: L10n.tr("无法获取当前进程的 Core Audio 对象")
            )
        }
        return processObjectID
    }

    static func deviceUID(_ deviceID: AudioObjectID) throws -> String {
        try getCFStringProperty(deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    static func deviceName(_ deviceID: AudioObjectID) -> String {
        (try? getCFStringProperty(deviceID, selector: kAudioObjectPropertyName)) ?? L10n.tr("未知设备")
    }

    static func deviceTransportType(_ deviceID: AudioObjectID) -> UInt32 {
        (try? getProperty(
            deviceID,
            selector: kAudioDevicePropertyTransportType,
            initialValue: kAudioDeviceTransportTypeUnknown
        )) ?? kAudioDeviceTransportTypeUnknown
    }

    static func deviceDataSource(_ deviceID: AudioObjectID, scope: AudioObjectPropertyScope) -> UInt32? {
        guard hasProperty(deviceID, selector: kAudioDevicePropertyDataSource, scope: scope) else {
            return nil
        }
        return (try? getPropertyArray(
            deviceID,
            selector: kAudioDevicePropertyDataSource,
            scope: scope
        ))?.first
    }

    static func getOptionalProperty<T>(
        _ objectID: AudioObjectID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain,
        initialValue: T
    ) -> T? {
        guard hasProperty(objectID, selector: selector, scope: scope, element: element) else {
            return nil
        }
        return try? getProperty(
            objectID,
            selector: selector,
            scope: scope,
            element: element,
            initialValue: initialValue
        )
    }

    static func deviceJackIsConnected(
        _ deviceID: AudioObjectID,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput
    ) -> Bool? {
        getOptionalProperty(
            deviceID,
            selector: kAudioDevicePropertyJackIsConnected,
            scope: scope,
            initialValue: UInt32(0)
        ).map { $0 != 0 }
    }

    /// Reads the hardware/driver mute state for an output device.
    /// Checks main element (0) first; if absent, checks channels 1 and 2 and returns true only if all existing channels are muted.
    static func deviceOutputMuteFlag(_ deviceID: AudioObjectID) -> Bool? {
        guard deviceID != unknownObject else { return nil }
        if let mainMute: UInt32 = getOptionalProperty(
            deviceID,
            selector: kAudioDevicePropertyMute,
            scope: kAudioObjectPropertyScopeOutput,
            initialValue: 0
        ) {
            return mainMute != 0
        }

        let channelMutes: [UInt32] = [1, 2].compactMap { element in
            getOptionalProperty(
                deviceID,
                selector: kAudioDevicePropertyMute,
                scope: kAudioObjectPropertyScopeOutput,
                element: element,
                initialValue: 0
            )
        }
        guard !channelMutes.isEmpty else { return nil }
        return channelMutes.allSatisfy { $0 != 0 }
    }

    /// Reads the scalar output volume (0.0...1.0) for an output device if software volume control is supported.
    /// Checks `VirtualMainVolume` (main), then `VolumeScalar` (main), then max of channels 1 and 2.
    static func deviceOutputVolume(_ deviceID: AudioObjectID) -> Float? {
        guard deviceID != unknownObject else { return nil }
        if let mainVolume: Float32 = getOptionalProperty(
            deviceID,
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            scope: kAudioObjectPropertyScopeOutput,
            initialValue: 0
        ) {
            return mainVolume
        }

        if let scalarVolume: Float32 = getOptionalProperty(
            deviceID,
            selector: kAudioDevicePropertyVolumeScalar,
            scope: kAudioObjectPropertyScopeOutput,
            initialValue: 0
        ) {
            return scalarVolume
        }

        let channelVolumes: [Float32] = [1, 2].compactMap { element in
            getOptionalProperty(
                deviceID,
                selector: kAudioDevicePropertyVolumeScalar,
                scope: kAudioObjectPropertyScopeOutput,
                element: element,
                initialValue: 0
            )
        }
        return channelVolumes.max()
    }

    static func deviceIsAlive(_ deviceID: AudioObjectID) -> Bool {
        guard deviceID != unknownObject else { return false }
        let alive: UInt32 = (try? getProperty(
            deviceID,
            selector: kAudioDevicePropertyDeviceIsAlive,
            initialValue: 1
        )) ?? 1
        return alive != 0
    }

    static func deviceIsHidden(_ deviceID: AudioObjectID) -> Bool {
        guard hasProperty(deviceID, selector: kAudioDevicePropertyIsHidden) else { return false }
        let hidden: UInt32 = (try? getProperty(
            deviceID,
            selector: kAudioDevicePropertyIsHidden,
            initialValue: 0
        )) ?? 0
        return hidden != 0
    }

    /// Returns true if the device is EchoLens's tap aggregate device or any private/hidden aggregate device.
    static func isPrivateAggregateDevice(_ deviceID: AudioObjectID) -> Bool {
        guard deviceID != unknownObject else { return false }
        if let uid = try? deviceUID(deviceID), uid.hasPrefix(privateAggregateDeviceUIDPrefix) {
            return true
        }
        if deviceIsHidden(deviceID) {
            return true
        }
        let classID: AudioClassID = (try? getProperty(
            deviceID,
            selector: kAudioObjectPropertyClass,
            initialValue: 0
        )) ?? 0
        let transport = deviceTransportType(deviceID)
        let isAggregate = classID == kAudioAggregateDeviceClassID
            || transport == kAudioDeviceTransportTypeAggregate
            || transport == 0x6667_7270 // 'fgrp' (kAudioDeviceTransportTypeAutoAggregate)
        if isAggregate,
           hasProperty(deviceID, selector: kAudioAggregateDevicePropertyComposition),
           let composition = try? getCFDictionaryProperty(
               deviceID,
               selector: kAudioAggregateDevicePropertyComposition
           ),
           let isPrivate = (composition[kAudioAggregateDeviceIsPrivateKey] as? NSNumber)?.boolValue,
           isPrivate
        {
            return true
        }
        return false
    }

    static func deviceInputChannelCount(_ deviceID: AudioObjectID) -> Int {
        guard deviceID != unknownObject else { return 0 }
        var address = makeAddress(
            selector: kAudioDevicePropertyStreamConfiguration,
            scope: kAudioObjectPropertyScopeInput
        )
        var byteSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &byteSize) == noErr,
              byteSize >= UInt32(MemoryLayout<AudioBufferList>.size)
        else {
            return 0
        }
        let rawBuffer = UnsafeMutableRawPointer.allocate(
            byteCount: Int(byteSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawBuffer.deallocate() }
        var actualSize = byteSize
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &actualSize, rawBuffer) == noErr else {
            return 0
        }
        let bufferList = rawBuffer.assumingMemoryBound(to: AudioBufferList.self)
        return UnsafeMutableAudioBufferListPointer(bufferList).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    static func makeAVAudioFormat(from asbd: inout AudioStreamBasicDescription) -> AVAudioFormat? {
        if let format = AVAudioFormat(streamDescription: &asbd) {
            return format
        }
        guard asbd.mChannelsPerFrame > 0,
              let layout = AVAudioChannelLayout(
                  layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | asbd.mChannelsPerFrame
              )
        else {
            return nil
        }
        return AVAudioFormat(streamDescription: &asbd, channelLayout: layout)
    }

    static func deviceNominalSampleRate(_ deviceID: AudioObjectID) -> Double? {
        guard deviceID != unknownObject else { return nil }
        return getOptionalProperty(
            deviceID,
            selector: kAudioDevicePropertyNominalSampleRate,
            initialValue: Float64(0)
        ).flatMap { $0 > 0 ? $0 : nil }
    }

    /// Inspects an audio device's input buffer configuration and associated stream formats.
    static func aggregateInputStreamInfo(
        _ deviceID: AudioObjectID
    ) -> [(bufferIndex: Int, channelCount: Int, format: AVAudioFormat?)] {
        guard deviceID != unknownObject else { return [] }

        var configAddr = makeAddress(
            selector: kAudioDevicePropertyStreamConfiguration,
            scope: kAudioObjectPropertyScopeInput
        )
        var byteSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &configAddr, 0, nil, &byteSize) == noErr,
              byteSize >= UInt32(MemoryLayout<AudioBufferList>.size)
        else {
            return []
        }

        let rawConfig = UnsafeMutableRawPointer.allocate(
            byteCount: Int(byteSize),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { rawConfig.deallocate() }

        var actualSize = byteSize
        guard AudioObjectGetPropertyData(deviceID, &configAddr, 0, nil, &actualSize, rawConfig) == noErr else {
            return []
        }

        let bufferList = rawConfig.assumingMemoryBound(to: AudioBufferList.self)
        let bufferChannelCounts = UnsafeMutableAudioBufferListPointer(bufferList).map { Int($0.mNumberChannels) }
        guard !bufferChannelCounts.isEmpty else { return [] }

        let streamIDs: [AudioObjectID] = (try? getPropertyArray(
            deviceID,
            selector: kAudioDevicePropertyStreams,
            scope: kAudioObjectPropertyScopeInput
        )) ?? []

        struct StreamDetail {
            let isNonInterleaved: Bool
            let channelsPerFrame: Int
            let format: AVAudioFormat?
        }

        let streamDetails: [StreamDetail] = streamIDs.map { streamID in
            var asbd = getOptionalProperty(
                streamID,
                selector: kAudioStreamPropertyVirtualFormat,
                initialValue: AudioStreamBasicDescription()
            )
            if asbd == nil || (asbd?.mSampleRate ?? 0) <= 0 {
                asbd = getOptionalProperty(
                    streamID,
                    selector: kAudioStreamPropertyPhysicalFormat,
                    initialValue: AudioStreamBasicDescription()
                )
            }
            guard var validASBD = asbd, validASBD.mSampleRate > 0, validASBD.mChannelsPerFrame > 0 else {
                return StreamDetail(isNonInterleaved: false, channelsPerFrame: 0, format: nil)
            }
            let isNonInterleaved = (validASBD.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
            let channels = Int(validASBD.mChannelsPerFrame)
            let format = makeAVAudioFormat(from: &validASBD)
            return StreamDetail(isNonInterleaved: isNonInterleaved, channelsPerFrame: channels, format: format)
        }

        var result: [(bufferIndex: Int, channelCount: Int, format: AVAudioFormat?)] = []
        result.reserveCapacity(bufferChannelCounts.count)

        var bufIdx = 0
        for (streamIdx, stream) in streamDetails.enumerated() {
            guard bufIdx < bufferChannelCounts.count else { break }
            let remainingStreams = streamDetails.count - streamIdx
            let remainingBuffers = bufferChannelCounts.count - bufIdx
            if stream.isNonInterleaved,
               stream.channelsPerFrame > 1,
               remainingBuffers - stream.channelsPerFrame >= remainingStreams - 1,
               (bufIdx..<(bufIdx + stream.channelsPerFrame)).allSatisfy({ bufferChannelCounts[$0] == 1 })
            {
                for _ in 0..<stream.channelsPerFrame {
                    result.append((bufferIndex: bufIdx, channelCount: bufferChannelCounts[bufIdx], format: stream.format))
                    bufIdx += 1
                }
            } else {
                result.append((bufferIndex: bufIdx, channelCount: bufferChannelCounts[bufIdx], format: stream.format))
                bufIdx += 1
            }
        }

        while bufIdx < bufferChannelCounts.count {
            result.append((bufferIndex: bufIdx, channelCount: bufferChannelCounts[bufIdx], format: nil))
            bufIdx += 1
        }

        return result
    }

    /// Returns deduplicated, sorted display names of apps currently outputting audio via Core Audio.
    static func activeOutputAudioApps(excludingBundleID: String = "com.echolens.app", matchingBundleID: String? = nil) -> [String] {
        let processIDs: [AudioObjectID] = (try? getPropertyArray(
            systemObject,
            selector: kAudioHardwarePropertyProcessObjectList
        )) ?? []
        guard !processIDs.isEmpty else { return [] }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleID = Bundle.main.bundleIdentifier
        var names = Set<String>()

        for procID in processIDs {
            let isRunningOutput: UInt32 = (try? getProperty(
                procID,
                selector: kAudioProcessPropertyIsRunningOutput,
                initialValue: 0
            )) ?? 0
            guard isRunningOutput != 0 else { continue }

            let pid: pid_t = (try? getProperty(
                procID,
                selector: kAudioProcessPropertyPID,
                initialValue: 0
            )) ?? 0

            let rawBundleID = (try? getCFStringProperty(
                procID,
                selector: kAudioProcessPropertyBundleID
            ))?.trimmingCharacters(in: .whitespacesAndNewlines)
            let bundleID = (rawBundleID?.isEmpty == false) ? rawBundleID : nil

            if let matchingBundleID,
               !matchesAudioProcess(bundleID ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
                                    applicationBundleID: matchingBundleID) { continue }

            if let bundleID, !excludingBundleID.isEmpty, bundleID == excludingBundleID {
                continue
            }
            if pid > 0, pid == ownPID,
               excludingBundleID == "com.echolens.app" || excludingBundleID == ownBundleID
            {
                continue
            }

            if let displayName = displayNameForAudioProcess(bundleID: bundleID, pid: pid),
               !displayName.isEmpty
            {
                names.insert(displayName)
            }
        }

        return names.sorted()
    }

    static func matchesAudioProcess(_ bundleID: String?, applicationBundleID: String) -> Bool {
        guard let bundleID, !applicationBundleID.isEmpty else { return false }
        let lower = bundleID.lowercased()
        let appLower = applicationBundleID.lowercased()
        if lower == appLower || lower.hasPrefix(appLower + ".") {
            return true
        }
        if appLower == "us.zoom.xos", lower.hasPrefix("us.zoom.") {
            return true
        }
        return false
    }

    static func audioProcessIDs(for applicationBundleID: String, runningOutputOnly: Bool = false) throws -> Set<AudioObjectID> {
        let processIDs: [AudioObjectID] = try getPropertyArray(systemObject, selector: kAudioHardwarePropertyProcessObjectList)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleID = Bundle.main.bundleIdentifier ?? "com.echolens.app"
        return Set(processIDs.filter { processID in
            if runningOutputOnly {
                let isRunningOutput: UInt32 = (try? getProperty(
                    processID,
                    selector: kAudioProcessPropertyIsRunningOutput,
                    initialValue: 0
                )) ?? 0
                guard isRunningOutput != 0 else { return false }
            }
            let pid: pid_t = (try? getProperty(processID, selector: kAudioProcessPropertyPID, initialValue: 0)) ?? 0
            guard pid > 0, pid != ownPID else { return false }
            let audioBundleID = (try? getCFStringProperty(processID, selector: kAudioProcessPropertyBundleID))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let bundleID = audioBundleID?.isEmpty == false ? audioBundleID : NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            return !matchesAudioProcess(bundleID, applicationBundleID: ownBundleID)
                && matchesAudioProcess(bundleID, applicationBundleID: applicationBundleID)
        })
    }

    private static func displayNameForAudioProcess(bundleID: String?, pid: pid_t) -> String? {
        if let bid = bundleID {
            if bid == "com.google.Chrome" || bid == "com.google.Chrome.helper" || bid.hasPrefix("com.google.Chrome.") {
                return "Google Chrome"
            }
            if bid == "com.apple.Safari" || bid.hasPrefix("com.apple.Safari.") {
                return "Safari"
            }
            if matchesAudioProcess(bid, applicationBundleID: "com.apple.WebKit") {
                return "WebKit"
            }
            if bid == "company.thebrowser.Browser" || bid.hasPrefix("company.thebrowser.") {
                return "Arc"
            }
            if bid == "org.mozilla.firefox" || bid.hasPrefix("org.mozilla.firefox.") {
                return "Firefox"
            }
            if bid == "com.microsoft.edgemac" || bid.hasPrefix("com.microsoft.edgemac.") {
                return "Microsoft Edge"
            }
            if bid == "us.zoom.xos" || bid.hasPrefix("us.zoom.") {
                return "Zoom"
            }
            if bid == "com.tencent.meeting" || bid.hasPrefix("com.tencent.meeting.") {
                return L10n.tr("腾讯会议")
            }
            if bid == "com.tencent.xinWeChat" || bid.hasPrefix("com.tencent.xinWeChat.") {
                return L10n.tr("微信")
            }
            if bid == "com.electron.lark" || bid.hasPrefix("com.electron.lark.")
                || bid == "com.bytedance.lark" || bid.hasPrefix("com.bytedance.lark.")
            {
                return L10n.tr("飞书")
            }
            if bid == "com.spotify.client" || bid.hasPrefix("com.spotify.client.") {
                return "Spotify"
            }
            if bid == "com.apple.Music" {
                return L10n.tr("音乐")
            }
        }

        if pid > 0,
           let localized = NSRunningApplication(processIdentifier: pid)?.localizedName?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !localized.isEmpty
        {
            return localized
        }

        if let bid = bundleID, !bid.isEmpty {
            let stripped: String
            if bid.lowercased().hasSuffix(".helper") {
                stripped = String(bid.dropLast(".helper".count))
            } else {
                stripped = bid
            }
            if let last = stripped.split(separator: ".").last, !last.isEmpty {
                return String(last)
            }
            return stripped
        }

        return nil
    }
}

// MARK: - Real-Time Audio DSP Utilities

/// Computes smoothed 0...1 audio levels from mono Float32 PCM samples using dBFS mapping (-60...0 dB).
/// Not internally locked; expected to be driven from a single serial audio callback context.
final class AudioLevelMeter {
    private var smoothedLevel: Float = 0
    private var lastReportNanos: UInt64 = 0

    /// Minimum interval between emitted level callbacks (~33 Hz so downstream 20 Hz UI throttling never skips beats).
    private let minReportIntervalNanos: UInt64 = 30_000_000
    private let attackTau: Float = 0.020
    private let releaseTau: Float = 0.160

    func reset() {
        smoothedLevel = 0
        lastReportNanos = 0
    }

    /// Updates the smoother with the latest samples and returns a throttled 0...1 level when due.
    func process(samples: UnsafePointer<Float>, frameCount: Int, sampleRate: Double) -> Float? {
        guard frameCount > 0 else { return nil }
        var rms: Float = 0
        vDSP_rmsqv(samples, 1, &rms, vDSP_Length(frameCount))
        return process(rms: rms, frameCount: frameCount, sampleRate: sampleRate)
    }

    /// Updates the smoother from a precomputed RMS value and returns a throttled 0...1 level when due.
    func process(rms: Float, frameCount: Int, sampleRate: Double) -> Float? {
        guard frameCount > 0 else { return nil }

        let db: Float = rms > 1e-6 ? 20.0 * log10f(rms) : -120.0
        let normalized = min(1.0, max(0.0, (db + 60.0) / 60.0))

        let dt = Float(frameCount) / Float(max(sampleRate, 1.0))
        let tau = normalized > smoothedLevel ? attackTau : releaseTau
        let alpha = 1.0 - expf(-dt / tau)
        smoothedLevel += alpha * (normalized - smoothedLevel)

        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        if lastReportNanos == 0 || now &- lastReportNanos >= minReportIntervalNanos {
            lastReportNanos = now
            return smoothedLevel
        }
        return nil
    }
}

/// Preallocated ring pool of mono Float32 `AVAudioPCMBuffer` instances to avoid allocations on audio threads.
final class MonoBufferPool {
    private let slotCount: Int
    private var format: AVAudioFormat?
    private var slots: [AVAudioPCMBuffer] = []
    private var cursor = 0

    init(slotCount: Int = 16) {
        self.slotCount = max(2, slotCount)
    }

    func prepare(sampleRate: Double, initialCapacity: AVAudioFrameCount = 4096) {
        guard sampleRate > 0,
              let monoFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)
        else {
            slots.removeAll()
            format = nil
            return
        }
        if let existing = format, existing.sampleRate == sampleRate, slots.count == slotCount,
           slots.allSatisfy({ $0.frameCapacity >= initialCapacity })
        {
            cursor = 0
            return
        }
        format = monoFormat
        slots = (0..<slotCount).compactMap { _ in
            AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: initialCapacity)
        }
        cursor = 0
    }

    func clear() {
        slots.removeAll()
        format = nil
        cursor = 0
    }

    func nextBuffer(frameCount: AVAudioFrameCount, sampleRate: Double) -> AVAudioPCMBuffer? {
        guard frameCount > 0, sampleRate > 0 else { return nil }
        if format?.sampleRate != sampleRate || slots.count != slotCount {
            prepare(sampleRate: sampleRate, initialCapacity: max(4096, frameCount))
        }
        guard !slots.isEmpty, let monoFormat = format else { return nil }

        let idx = cursor
        cursor = (cursor + 1) % slots.count

        if slots[idx].frameCapacity < frameCount {
            let grownCapacity = max(frameCount, slots[idx].frameCapacity * 2)
            guard let grown = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: grownCapacity) else {
                return nil
            }
            slots[idx] = grown
        }
        slots[idx].frameLength = frameCount
        return slots[idx]
    }
}

/// Converts/downmixes PCM buffers into preallocated mono Float32 buffers without allocations.
enum AudioDownmixer {
    /// Phase-safe stereo Float32 downmix into a mono Float32 buffer.
    /// When `L` and `R` are nearly phase-inverted (`L_rms > 0.001` and `mix_rms < L_rms * 0.12`),
    /// preserves `L` directly so inverted-phase stereo tracks (including quiet consonants) do not cancel to silence.
    static func downmixStereoFloat32(
        left: UnsafePointer<Float>,
        right: UnsafePointer<Float>,
        stride: Int,
        into dst: UnsafeMutablePointer<Float>,
        frameCount: Int
    ) {
        guard frameCount > 0 else { return }
        let s = vDSP_Stride(stride)
        let n = vDSP_Length(frameCount)
        var half: Float = 0.5
        vDSP_vasm(left, s, right, s, &half, dst, 1, n)

        var leftRMS: Float = 0
        var mixRMS: Float = 0
        vDSP_rmsqv(left, s, &leftRMS, n)
        vDSP_rmsqv(dst, 1, &mixRMS, n)
        if leftRMS > 0.001 && mixRMS < leftRMS * 0.12 {
            if stride == 1 {
                memcpy(dst, left, frameCount * MemoryLayout<Float>.size)
            } else {
                var one: Float = 1.0
                vDSP_vsmul(left, s, &one, dst, 1, n)
            }
        }
    }

    /// Share one integer PCM mixer between the microphone and the process tap.
    /// Compare energies during conversion to apply the same phase fallback as
    /// Float32, without allocating temporary channels on the audio thread.
    static func downmixInteger<Sample: FixedWidthInteger & SignedInteger>(
        channels: Int, stride: Int, frameCount: Int, into dst: UnsafeMutablePointer<Float>,
        channel: (Int) -> UnsafePointer<Sample>
    ) {
        let scale = -1 / Float(Sample.min)
        let left = channel(0)
        if channels == 2 {
            let right = channel(1)
            var leftEnergy: Float = 0
            var mixEnergy: Float = 0
            for i in 0..<frameCount {
                let l = Float(left[i * stride]) * scale
                let r = Float(right[i * stride]) * scale
                let mix = (l + r) * 0.5
                leftEnergy += l * l
                mixEnergy += mix * mix
                dst[i] = mix
            }
            if leftEnergy > Float(frameCount) * 0.001 * 0.001, mixEnergy < leftEnergy * 0.12 * 0.12 {
                for i in 0..<frameCount { dst[i] = Float(left[i * stride]) * scale }
            }
            return
        }

        let gain = scale / Float(channels)
        for i in 0..<frameCount { dst[i] = Float(left[i * stride]) * gain }
        for ch in 1..<channels {
            let src = channel(ch)
            for i in 0..<frameCount { dst[i] += Float(src[i * stride]) * gain }
        }
    }

    /// Downmixes `source` into `destination` (which must be mono Float32 with `frameLength == source.frameLength`).
    /// When `firstChannelOnly` is true and `source` has multiple channels, channel 0 is extracted directly
    /// (preferred for multi-channel VPIO mic streams). Otherwise channels are averaged (phase-safe for stereo).
    static func writeMonoFloat32(
        from source: AVAudioPCMBuffer,
        into destination: AVAudioPCMBuffer,
        firstChannelOnly: Bool = false
    ) -> Bool {
        let frameCount = Int(source.frameLength)
        guard frameCount > 0,
              destination.frameCapacity >= source.frameLength,
              let dst = destination.floatChannelData?[0]
        else {
            return false
        }
        destination.frameLength = source.frameLength

        let channels = Int(source.format.channelCount)
        guard channels > 0 else { return false }

        switch source.format.commonFormat {
        case .pcmFormatFloat32:
            guard let srcChannels = source.floatChannelData else { return false }
            let stride = source.stride
            let n = vDSP_Length(frameCount)
            if channels == 1 || firstChannelOnly {
                if stride == 1 {
                    memcpy(dst, srcChannels[0], frameCount * MemoryLayout<Float>.size)
                } else {
                    var one: Float = 1.0
                    vDSP_vsmul(srcChannels[0], vDSP_Stride(stride), &one, dst, 1, n)
                }
            } else if channels == 2 {
                downmixStereoFloat32(
                    left: srcChannels[0],
                    right: srcChannels[1],
                    stride: stride,
                    into: dst,
                    frameCount: frameCount
                )
            } else {
                let s = vDSP_Stride(stride)
                var invN: Float = 1.0 / Float(channels)
                vDSP_vsmul(srcChannels[0], s, &invN, dst, 1, n)
                for ch in 1..<channels {
                    vDSP_vsma(srcChannels[ch], s, &invN, dst, 1, dst, 1, n)
                }
            }
            return true

        case .pcmFormatInt16:
            guard let srcChannels = source.int16ChannelData else { return false }
            downmixInteger(channels: firstChannelOnly ? 1 : channels, stride: source.stride,
                           frameCount: frameCount, into: dst) { UnsafePointer(srcChannels[$0]) }
            return true

        case .pcmFormatInt32:
            guard let srcChannels = source.int32ChannelData else { return false }
            downmixInteger(channels: firstChannelOnly ? 1 : channels, stride: source.stride,
                           frameCount: frameCount, into: dst) { UnsafePointer(srcChannels[$0]) }
            return true

        default:
            return false
        }
    }

    /// Computes RMS of a buffer regardless of channel layout without allocating.
    static func computeRMS(
        of buffer: AVAudioPCMBuffer,
        from startFrame: Int = 0,
        frameCount requestedCount: Int? = nil
    ) -> Float {
        let length = Int(buffer.frameLength)
        guard startFrame >= 0, startFrame < length else { return 0 }
        let frameCount = min(requestedCount ?? length, length - startFrame)
        guard frameCount > 0 else { return 0 }
        let channels = Int(buffer.format.channelCount)
        guard channels > 0 else { return 0 }

        if buffer.format.commonFormat == .pcmFormatFloat32, let data = buffer.floatChannelData {
            let stride = vDSP_Stride(buffer.stride)
            var sumSq: Float = 0
            for ch in 0..<channels {
                var chRms: Float = 0
                vDSP_rmsqv(data[ch].advanced(by: startFrame * stride), stride, &chRms, vDSP_Length(frameCount))
                if channels == 1 { return chRms }
                sumSq += chRms * chRms
            }
            return sqrtf(sumSq / Float(channels))
        }

        if buffer.format.commonFormat == .pcmFormatInt16, let data = buffer.int16ChannelData {
            let stride = buffer.stride
            var sumSq: Double = 0
            let norm = 1.0 / 32768.0
            for i in 0..<frameCount {
                let offset = (startFrame + i) * stride
                for ch in 0..<channels {
                    let s = Double(data[ch][offset]) * norm
                    sumSq += s * s
                }
            }
            return Float(sqrt(sumSq / Double(frameCount * channels)))
        }

        if buffer.format.commonFormat == .pcmFormatInt32, let data = buffer.int32ChannelData {
            let stride = buffer.stride
            var sumSq: Double = 0
            let norm = 1.0 / 2_147_483_648.0
            for i in 0..<frameCount {
                let offset = (startFrame + i) * stride
                for ch in 0..<channels {
                    let s = Double(data[ch][offset]) * norm
                    sumSq += s * s
                }
            }
            return Float(sqrt(sumSq / Double(frameCount * channels)))
        }

        return 0
    }
}
