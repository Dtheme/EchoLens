import AudioToolbox
import CoreAudio
import Foundation

/// Watches the default output/input devices and classifies the output route + mute state.
///
/// Classification hints:
/// - `BuiltIn`: `'hdpn'` data source, connected jack with headphone name hint, or explicit headphone name → headphones; else speakers.
/// - `Bluetooth`/`BluetoothLE`: speaker keywords (`speaker`, `jbl`, `marshall`, `sonos`, `音箱`, …) unless also naming headphone/buds/ear/耳机 → speakers; else headphones.
/// - `USB`: expanded headphone/DAC keywords unless explicit speaker keyword without headphone/headset/耳机 → headphones; else speakers.
/// - HDMI/DisplayPort/AirPlay/Thunderbolt/Aggregate/Virtual → speakers.
/// `inputIsBluetoothHFP` is true when the default input device is a Bluetooth device (low-quality HFP mic).
@MainActor
final class AudioRouteMonitor {
    private(set) var currentRoute: OutputRoute = .unknown
    private(set) var outputIsMuted = false
    private(set) var inputIsBluetoothHFP = false

    /// Called on the main actor whenever the route (or HFP state) changes.
    var onChange: ((OutputRoute, Bool) -> Void)?
    /// Called on the main actor whenever system default output mute/volume-0 state changes.
    var onMuteChange: ((Bool) -> Void)?

    private var isMonitoring = false
    private var generation: UInt64 = 0
    private nonisolated let listenerStore = ListenerStore()

    private struct Snapshot: Sendable {
        var route: OutputRoute?
        var isMuted: Bool?
        var isBluetoothInput: Bool?
    }

    private nonisolated static let builtInJackHeadphoneHints = ["headphone", "耳机", "外置耳机", "earphone"]
    private nonisolated static let builtInExplicitHeadphoneKeywords = ["headphone", "外置耳机", "耳机"]
    private nonisolated static let builtInSpeakerExclusions = ["speaker", "扬声器"]

    private nonisolated static let bluetoothSpeakerKeywords = [
        "speaker", "soundbar", "soundlink", "homepod", "jbl", "marshall", "sonos",
        "bose sound", "srs-", "megaboom", "wonderboom", "boombox", "pill",
        "charge ", "flip ", "xtreme", "pulse ", "motion ", "roam ", "move ",
        "音箱", "音响", "喇叭", "小爱", "天猫精灵", "小度"
    ]
    private nonisolated static let bluetoothHeadphoneOverrides = ["headphone", "headset", "buds", "ear", "耳机"]

    private nonisolated static let usbHeadphoneKeywords = [
        "headphone", "headset", "earphone", "earpods", "earbud", "airpods", "buds",
        "beats", "usb-c to 3.5", "3.5mm", "dongle", "dac", "wh-1000", "wf-1000",
        "quietcomfort", "bose qc", "sennheiser", "jabra", "plantronics", "poly ",
        "shokz", "hyperx", "steelseries", "arctis", "kraken", "blackshark", "astro ",
        "耳机", "耳麦", "耳塞", "头戴"
    ]
    private nonisolated static let usbSpeakerKeywords = ["speaker", "soundbar", "音箱", "音响"]
    private nonisolated static let usbHeadphoneOverrideKeywords = ["headphone", "headset", "耳机"]

    init() {}

    func start() {
        guard !isMonitoring else { return }
        isMonitoring = true
        generation &+= 1
        let generation = generation
        listenerStore.queue.async { [weak self] in
            guard let self else { return }
            self.listenerStore.generation = generation
            self.installSystemListeners(generation: generation)
            self.handleHardwareChange(generation: generation)
        }
    }

    func stop() {
        guard isMonitoring else { return }
        isMonitoring = false
        listenerStore.queue.async { [listenerStore] in
            listenerStore.generation = nil
            listenerStore.removeAll()
        }
    }

    func refresh() async {
        guard isMonitoring else { return }
        let generation = generation
        await withCheckedContinuation { continuation in
            listenerStore.queue.async { [weak self] in
                let snapshot = self?.readSnapshot(generation: generation)
                DispatchQueue.main.async { [weak self] in
                    if let snapshot { self?.apply(snapshot, generation: generation) }
                    continuation.resume()
                }
            }
        }
    }

    // MARK: Listener Management

    private nonisolated func installSystemListeners(generation: UInt64) {
        let outBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleHardwareChange(generation: generation)
        }
        var outAddr = CoreAudioUtil.makeAddress(selector: kAudioHardwarePropertyDefaultOutputDevice)
        if AudioObjectAddPropertyListenerBlock(
            CoreAudioUtil.systemObject,
            &outAddr,
            listenerStore.queue,
            outBlock
        ) == noErr {
            listenerStore.defaultOutputListener = outBlock
        }

        let inBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.handleHardwareChange(generation: generation)
        }
        var inAddr = CoreAudioUtil.makeAddress(selector: kAudioHardwarePropertyDefaultInputDevice)
        if AudioObjectAddPropertyListenerBlock(
            CoreAudioUtil.systemObject,
            &inAddr,
            listenerStore.queue,
            inBlock
        ) == noErr {
            listenerStore.defaultInputListener = inBlock
        }
    }

    private nonisolated func updateOutputDeviceListeners(for outputDeviceID: AudioObjectID, generation: UInt64) {
        if listenerStore.observedOutputDeviceID == outputDeviceID {
            return
        }
        listenerStore.removeOutputDeviceListeners()

        guard outputDeviceID != CoreAudioUtil.unknownObject,
              !CoreAudioUtil.isPrivateAggregateDevice(outputDeviceID)
        else {
            return
        }

        listenerStore.observedOutputDeviceID = outputDeviceID

        @discardableResult
        func registerOutputListener(
            selector: AudioObjectPropertySelector,
            element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
        ) -> Bool {
            guard CoreAudioUtil.hasProperty(
                outputDeviceID,
                selector: selector,
                scope: kAudioObjectPropertyScopeOutput,
                element: element
            ) else {
                return false
            }
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                self?.handleHardwareChange(generation: generation)
            }
            var addr = CoreAudioUtil.makeAddress(
                selector: selector,
                scope: kAudioObjectPropertyScopeOutput,
                element: element
            )
            let status = AudioObjectAddPropertyListenerBlock(
                outputDeviceID,
                &addr,
                listenerStore.queue,
                block
            )
            guard status == noErr else { return false }
            listenerStore.outputDeviceListeners.append(.init(address: addr, block: block))
            return true
        }

        // Route properties (built-in data source & jack connection)
        registerOutputListener(selector: kAudioDevicePropertyDataSource)
        registerOutputListener(selector: kAudioDevicePropertyJackIsConnected)

        // Mute property (main element 0, or channels 1 & 2 if element 0 isn't supported)
        if !registerOutputListener(selector: kAudioDevicePropertyMute, element: kAudioObjectPropertyElementMain) {
            registerOutputListener(selector: kAudioDevicePropertyMute, element: 1)
            registerOutputListener(selector: kAudioDevicePropertyMute, element: 2)
        }

        // Volume property (VirtualMainVolume main element 0, or VolumeScalar fallback)
        if !registerOutputListener(
            selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume,
            element: kAudioObjectPropertyElementMain
        ) {
            if !registerOutputListener(
                selector: kAudioDevicePropertyVolumeScalar,
                element: kAudioObjectPropertyElementMain
            ) {
                registerOutputListener(selector: kAudioDevicePropertyVolumeScalar, element: 1)
                registerOutputListener(selector: kAudioDevicePropertyVolumeScalar, element: 2)
            }
        }
    }

    private nonisolated func handleHardwareChange(generation: UInt64) {
        guard let snapshot = readSnapshot(generation: generation) else { return }
        DispatchQueue.main.async { [weak self] in self?.apply(snapshot, generation: generation) }
    }

    // MARK: Route Classification & Mute State

    private nonisolated func readSnapshot(generation: UInt64) -> Snapshot? {
        guard listenerStore.generation == generation else { return nil }
        let outputID = CoreAudioUtil.defaultOutputDeviceID()
        let inputID = CoreAudioUtil.defaultInputDeviceID()

        var snapshot = Snapshot()
        if outputID == CoreAudioUtil.unknownObject || !CoreAudioUtil.isPrivateAggregateDevice(outputID) {
            updateOutputDeviceListeners(for: outputID, generation: generation)
            snapshot.route = Self.classifyOutputRoute(deviceID: outputID)
            snapshot.isMuted = Self.isOutputMuted(deviceID: outputID)
        }
        if inputID == CoreAudioUtil.unknownObject || !CoreAudioUtil.isPrivateAggregateDevice(inputID) {
            snapshot.isBluetoothInput = Self.isBluetoothInput(deviceID: inputID)
        }
        return snapshot
    }

    private func apply(_ snapshot: Snapshot, generation: UInt64) {
        guard isMonitoring, self.generation == generation else { return }
        let newRoute = snapshot.route ?? currentRoute
        let newHFP = snapshot.isBluetoothInput ?? inputIsBluetoothHFP
        let newMuted = snapshot.isMuted ?? outputIsMuted
        let routeChanged = (newRoute != currentRoute) || (newHFP != inputIsBluetoothHFP)
        let muteChanged = (newMuted != outputIsMuted)

        currentRoute = newRoute
        inputIsBluetoothHFP = newHFP
        outputIsMuted = newMuted

        if muteChanged {
            onMuteChange?(newMuted)
        }

        if routeChanged {
            onChange?(newRoute, newHFP)
        }
    }

    nonisolated static func classifyOutputRoute(
        name: String,
        transport: UInt32,
        dataSource: UInt32? = nil,
        jackConnected: Bool? = nil
    ) -> OutputRoute {
        let lowered = name.lowercased()

        switch transport {
        case kAudioDeviceTransportTypeBluetooth,
             kAudioDeviceTransportTypeBluetoothLE:
            let hasSpeakerHint = bluetoothSpeakerKeywords.contains { lowered.contains($0) }
            let hasHeadphoneOverride = bluetoothHeadphoneOverrides.contains { lowered.contains($0) }
            if hasSpeakerHint && !hasHeadphoneOverride {
                return .speakers(name: name)
            }
            return .headphones(name: name)

        case kAudioDeviceTransportTypeBuiltIn:
            if dataSource == CoreAudioUtil.dataSourceHeadphones {
                return .headphones(name: name)
            }
            if jackConnected == true,
               builtInJackHeadphoneHints.contains(where: { lowered.contains($0) })
            {
                return .headphones(name: name)
            }
            if builtInExplicitHeadphoneKeywords.contains(where: { lowered.contains($0) }),
               !builtInSpeakerExclusions.contains(where: { lowered.contains($0) })
            {
                return .headphones(name: name)
            }
            return .speakers(name: name)

        case kAudioDeviceTransportTypeUSB:
            let hasSpeakerHint = usbSpeakerKeywords.contains { lowered.contains($0) }
            let hasHeadphoneOverride = usbHeadphoneOverrideKeywords.contains { lowered.contains($0) }
            if hasSpeakerHint && !hasHeadphoneOverride {
                return .speakers(name: name)
            }
            if usbHeadphoneKeywords.contains(where: { lowered.contains($0) }) {
                return .headphones(name: name)
            }
            return .speakers(name: name)

        case kAudioDeviceTransportTypeHDMI,
             kAudioDeviceTransportTypeDisplayPort,
             kAudioDeviceTransportTypeAirPlay,
             kAudioDeviceTransportTypeThunderbolt,
             kAudioDeviceTransportTypeAggregate,
             kAudioDeviceTransportTypeVirtual,
             0x6667_7270: // 'fgrp' (kAudioDeviceTransportTypeAutoAggregate)
            return .speakers(name: name)

        default:
            return .speakers(name: name)
        }
    }

    private nonisolated static func classifyOutputRoute(deviceID: AudioObjectID) -> OutputRoute {
        guard deviceID != CoreAudioUtil.unknownObject else {
            return .unknown
        }

        let name = CoreAudioUtil.deviceName(deviceID)
        let transport = CoreAudioUtil.deviceTransportType(deviceID)
        guard transport == kAudioDeviceTransportTypeBuiltIn else {
            return classifyOutputRoute(name: name, transport: transport)
        }
        let dataSource = CoreAudioUtil.deviceDataSource(deviceID, scope: kAudioObjectPropertyScopeOutput)
        let jackConnected = CoreAudioUtil.deviceJackIsConnected(deviceID, scope: kAudioObjectPropertyScopeOutput)
        return classifyOutputRoute(
            name: name,
            transport: transport,
            dataSource: dataSource,
            jackConnected: jackConnected
        )
    }

    private nonisolated static func isOutputMuted(deviceID: AudioObjectID) -> Bool {
        guard deviceID != CoreAudioUtil.unknownObject else { return false }
        if CoreAudioUtil.deviceOutputMuteFlag(deviceID) == true {
            return true
        }
        if let volume = CoreAudioUtil.deviceOutputVolume(deviceID), volume <= 0.001 {
            return true
        }
        return false
    }

    private nonisolated static func isBluetoothInput(deviceID: AudioObjectID) -> Bool {
        guard deviceID != CoreAudioUtil.unknownObject else { return false }
        let transport = CoreAudioUtil.deviceTransportType(deviceID)
        return transport == kAudioDeviceTransportTypeBluetooth
            || transport == kAudioDeviceTransportTypeBluetoothLE
    }
}

/// Listener registration and hardware property reads share a serial queue.
private final class ListenerStore: @unchecked Sendable {
    let queue = DispatchQueue(label: "com.echolens.route", qos: .userInitiated)
    var generation: UInt64?
    struct DeviceListener {
        var address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }

    var defaultOutputListener: AudioObjectPropertyListenerBlock?
    var defaultInputListener: AudioObjectPropertyListenerBlock?
    var outputDeviceListeners: [DeviceListener] = []
    var observedOutputDeviceID = CoreAudioUtil.unknownObject

    deinit {
        removeAll()
    }

    func removeOutputDeviceListeners() {
        guard observedOutputDeviceID != CoreAudioUtil.unknownObject else {
            outputDeviceListeners.removeAll()
            return
        }
        for var listener in outputDeviceListeners {
            AudioObjectRemovePropertyListenerBlock(
                observedOutputDeviceID,
                &listener.address,
                queue,
                listener.block
            )
        }
        outputDeviceListeners.removeAll()
        observedOutputDeviceID = CoreAudioUtil.unknownObject
    }

    func removeAll() {
        if let block = defaultOutputListener {
            var addr = CoreAudioUtil.makeAddress(selector: kAudioHardwarePropertyDefaultOutputDevice)
            AudioObjectRemovePropertyListenerBlock(
                CoreAudioUtil.systemObject,
                &addr,
                queue,
                block
            )
            defaultOutputListener = nil
        }
        if let block = defaultInputListener {
            var addr = CoreAudioUtil.makeAddress(selector: kAudioHardwarePropertyDefaultInputDevice)
            AudioObjectRemovePropertyListenerBlock(
                CoreAudioUtil.systemObject,
                &addr,
                queue,
                block
            )
            defaultInputListener = nil
        }
        removeOutputDeviceListeners()
    }
}
