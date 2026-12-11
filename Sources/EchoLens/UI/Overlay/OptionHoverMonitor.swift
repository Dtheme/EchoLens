import AppKit

/// Non-isolated storage for NSEvent and NotificationCenter observers so `deinit` can clean up safely.
final class OverlayEventMonitorStore {
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private var screenObserver: NSObjectProtocol?
    private var onInputEvent: (@MainActor () -> Void)?
    private var tracksFlags = false
    private var tracksMouseMove = false
    private var throttlesMouseMove = true
    private var lastMouseMoveTimestamp: TimeInterval = 0
    private let mouseMoveThrottleInterval: TimeInterval = 0.030

    deinit {
        removeAll()
    }

    func install(
        onScreenChange: @escaping @MainActor () -> Void,
        onInputEvent: @escaping @MainActor () -> Void
    ) {
        self.onInputEvent = onInputEvent
        if screenObserver == nil {
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { _ in
                Task { @MainActor in
                    onScreenChange()
                }
            }
        }
    }

    func updateMonitoring(tracksFlags: Bool, tracksMouseMove: Bool, throttlesMouseMove: Bool = true) {
        self.throttlesMouseMove = throttlesMouseMove
        var mask: NSEvent.EventTypeMask = []
        if tracksFlags { mask.insert(.flagsChanged) }
        if tracksMouseMove { mask.insert(.mouseMoved) }

        let hasMonitors = globalMonitor != nil && localMonitor != nil
        let wantsMonitors = !mask.isEmpty
        if self.tracksFlags == tracksFlags,
           self.tracksMouseMove == tracksMouseMove,
           hasMonitors == wantsMonitors {
            return
        }

        self.tracksFlags = tracksFlags
        self.tracksMouseMove = tracksMouseMove
        if !tracksMouseMove {
            lastMouseMoveTimestamp = 0
        }

        removeInputMonitors()
        guard wantsMonitors, let onInputEvent else { return }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            guard self?.shouldHandle(event) == true else { return }
            MainActor.assumeIsolated {
                onInputEvent()
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            guard self?.shouldHandle(event) == true else { return event }
            MainActor.assumeIsolated {
                onInputEvent()
            }
            return event
        }
    }

    private func shouldHandle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .flagsChanged:
            return tracksFlags
        case .mouseMoved:
            guard tracksMouseMove else { return false }
            guard throttlesMouseMove else { return true }
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastMouseMoveTimestamp >= mouseMoveThrottleInterval else { return false }
            lastMouseMoveTimestamp = now
            return true
        default:
            return false
        }
    }

    private func removeInputMonitors() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    func removeAll() {
        removeInputMonitors()
        tracksFlags = false
        tracksMouseMove = false
        lastMouseMoveTimestamp = 0
        onInputEvent = nil
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
    }
}
