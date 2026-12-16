import AppKit
import Carbon
import CoreGraphics
import os
import ScreenCaptureKit
import SwiftUI

@MainActor
final class RegionCaptureController: NSObject, NSWindowDelegate {
    static let shared = RegionCaptureController()

    var openSettings: ((SettingsSection) -> Void)?

    private static let cardWidth = AnchoredRegionTranslationView.cardWidth
    private static let initialCardHeight: CGFloat = 132
    private static let maximumCardHeight: CGFloat = 496
    private static let minimumWindowDimension: CGFloat = 48

    private let model = AnchoredRegionTranslationModel()
    private var snapshotTask: Task<Void, Never>?
    private var captureGeneration = 0
    private var viewfinderPanels: [RegionViewfinderPanel] = []
    private var viewfinderSession: RegionViewfinderSession?
    private var localEventMonitor: Any?

    private var measuredCardHeight: CGFloat = initialCardHeight
    private var activeSelectionRect: CGRect?
    private var activeVisibleFrame: CGRect?
    private var userDidMoveCard = false
    private var frameBeforePreview: CGRect?
    private var restoringCard = false
    private var permissionTask: Task<Void, Never>?

    private lazy var cardPanel: AnchoredRegionTranslationPanel = {
        let panel = AnchoredRegionTranslationPanel(
            size: NSSize(width: Self.cardWidth, height: Self.initialCardHeight)
        )
        let rootView = AnchoredRegionTranslationView(
            model: model,
            onClose: { [weak self] in
                self?.dismissCard()
            },
            onRecapture: { [weak self] in
                self?.startCapture()
            },
            onConfirmCopyAndClose: { [weak self] in
                self?.confirmCopyAndDismiss()
            },
            onOpenSettings: { [weak self] in
                self?.openRelevantSettings()
            },
            onOpenScreenSettings: { [weak self] in self?.openScreenCaptureSettings() },
            onCheckScreenAccess: { [weak self] in self?.checkScreenAccess() },
            onHeightChange: { [weak self] height in
                self?.resizeCard(to: height)
            },
            onWindowMoved: { [weak self] _ in
                self?.userDidMoveCard = true
            },
            onTogglePreview: { [weak self] in self?.togglePreview() },
            onSelectRow: { [weak self] row in self?.focusResult(row) }
        )
        let hosting = OverlayHostingView(rootView: rootView)
        hosting.sizingOptions = []
        panel.contentView = hosting
        panel.delegate = self
        panel.onEscape = { [weak self] in
            guard let self else { return }
            self.model.cancelPendingCopy()
            if self.model.previewSize != nil { self.togglePreview() }
            else if self.model.isEditingTranslation { self.model.translationDraft = nil }
            else if self.model.isSourceDrawerExpanded { self.model.toggleSourceDrawer() }
            else { self.dismissCard() }
        }
        panel.onConfirm = { [weak self] in self?.confirmCopyAndDismiss() }
        panel.onTranslateNow = { [weak self] in
            guard let self, self.model.previewSize == nil else { return }
            if self.model.isEditingTranslation { self.model.finishTranslationEdit() }
            else { self.model.translateEditedTextNow() }
        }
        panel.onToggleSourceDrawer = { [weak self] in
            guard let self else { return }
            if self.model.previewSize != nil { self.togglePreview() }
            self.model.toggleSourceDrawer()
        }
        panel.onCopyTranslation = { [weak self] in _ = self?.model.copyTranslation() }
        panel.onCopySelection = { [weak self] in self?.model.copySelection() }
        panel.onSelect = { [weak self] row in
            guard self?.model.isEditingTranslation != true else { return }
            self?.model.select(row)
            self?.focusResult(row)
        }
        panel.onCompare = { [weak self] pressed in self?.model.comparingOriginal = pressed }
        panel.onTogglePreview = { [weak self] in self?.togglePreview() }
        return panel
    }()

    private override init() {
        super.init()
    }

    var isViewfinderActive: Bool {
        snapshotTask != nil || !viewfinderPanels.isEmpty
    }

    func toggleCapture() {
        if isViewfinderActive {
            cancelViewfinder()
        } else {
            startCapture()
        }
    }

    nonisolated static func validWindowID(from windowNumber: Int) -> CGWindowID? {
        guard windowNumber > 0 else { return nil }
        return CGWindowID(exactly: windowNumber)
    }

    func startCapture() {
        if isViewfinderActive {
            cancelViewfinder()
        }
        if cardPanel.isVisible, model.result != nil {
            model.cancelPendingCopy()
            restoringCard = true
            cardPanel.orderOut(nil)
        } else {
            dismissCard()
        }

        guard Permissions.requestScreenCapture() else {
            presentCaptureIssue(.permissionRequired)
            return
        }

        let windowCandidates = Self.snapshotOnScreenWindows()
        let screenDescriptors = Self.currentScreenDescriptors()
        guard !screenDescriptors.isEmpty else {
            presentCaptureIssue(.captureFailed)
            return
        }

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let ownBundleID = Bundle.main.bundleIdentifier
        let ownWindowIDs = Set(
            NSApp.windows.compactMap { window in
                Self.validWindowID(from: window.windowNumber)
            }
        )

        captureGeneration &+= 1
        let generation = captureGeneration

        snapshotTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.captureGeneration == generation { self.snapshotTask = nil }
            }
            do {
                let shareable = try await SCShareableContent.excludingDesktopWindows(
                    false,
                    onScreenWindowsOnly: true
                )
                guard !Task.isCancelled, self.captureGeneration == generation else { return }

                let excludedWindows = shareable.windows.filter { window in
                    if ownWindowIDs.contains(window.windowID) { return true }
                    if let app = window.owningApplication {
                        if app.processID == ownPID { return true }
                        if let ownBundleID, app.bundleIdentifier == ownBundleID { return true }
                    }
                    return false
                }

                var snapshots: [RegionDisplaySnapshot] = []
                snapshots.reserveCapacity(screenDescriptors.count)

                for descriptor in screenDescriptors {
                    guard let scDisplay = shareable.displays.first(where: { $0.displayID == descriptor.displayID }),
                          scDisplay.width > 0,
                          scDisplay.height > 0,
                          descriptor.scale.isFinite,
                          descriptor.scale > 0 else {
                        continue
                    }
                    let filter = SCContentFilter(display: scDisplay, excludingWindows: excludedWindows)
                    let config = SCStreamConfiguration()
                    config.width = max(1, Int((CGFloat(scDisplay.width) * descriptor.scale).rounded()))
                    config.height = max(1, Int((CGFloat(scDisplay.height) * descriptor.scale).rounded()))
                    config.showsCursor = false
                    config.capturesAudio = false

                    let cgImage = try await SCScreenshotManager.captureImage(
                        contentFilter: filter,
                        configuration: config
                    )
                    guard !Task.isCancelled, self.captureGeneration == generation else { return }

                    snapshots.append(
                        RegionDisplaySnapshot(
                            displayID: descriptor.displayID,
                            screenFrame: descriptor.frame,
                            visibleFrame: descriptor.visibleFrame,
                            backingScaleFactor: descriptor.scale,
                            cgImage: cgImage
                        )
                    )
                }

                guard !snapshots.isEmpty else {
                    self.presentCaptureIssue(.captureFailed)
                    return
                }
                self.presentViewfinder(snapshots: snapshots, windowCandidates: windowCandidates)
            } catch {
                guard !Task.isCancelled, self.captureGeneration == generation else { return }
                guard let mode = Self.captureFailureMode(for: error) else {
                    self.cancelViewfinder()
                    return
                }
                EchoLog.translation.error("Region snapshot failed: \(error.localizedDescription, privacy: .public)")
                self.presentCaptureIssue(mode)
            }
        }
    }

    static func captureFailureMode(for error: Error) -> AnchoredRegionTranslationModel.Mode? {
        if error is CancellationError { return nil }
        switch (error as? SCStreamError)?.code {
        case .userDeclined: return .permissionRequired
        case .userStopped: return nil
        default: return .captureFailed
        }
    }

    // MARK: - Viewfinder Lifecycle

    private func presentViewfinder(
        snapshots: [RegionDisplaySnapshot],
        windowCandidates: [RegionWindowCandidate]
    ) {
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let pointer = NSEvent.mouseLocation
        let session = RegionViewfinderSession(
            windowCandidates: windowCandidates,
            initialCursorLocation: pointer,
            initialModifiers: NSEvent.modifierFlags,
            isDarkAppearance: isDark
        )
        session.onCancel = { [weak self] in
            self?.cancelViewfinder()
        }
        session.onCompleteSelection = { [weak self] selectionRect in
            self?.completeCapture(selectionRect: selectionRect, snapshots: snapshots)
        }
        viewfinderSession = session

        var panels: [RegionViewfinderPanel] = []
        var pointerPanel: RegionViewfinderPanel?
        for snapshot in snapshots {
            let panel = RegionViewfinderPanel(snapshot: snapshot, session: session)
            if snapshot.screenFrame.contains(pointer) {
                pointerPanel = panel
            }
            panels.append(panel)
        }
        viewfinderPanels = panels

        installViewfinderEventMonitors(for: session)

        for panel in panels {
            panel.orderFrontRegardless()
        }
        (pointerPanel ?? panels.first)?.makeKey()
        RegionViewfinderView.reticleCursor.set()
    }

    private func installViewfinderEventMonitors(for session: RegionViewfinderSession) {
        removeViewfinderEventMonitors()

        localEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .keyUp, .flagsChanged, .rightMouseDown]
        ) { [weak session] event in
            guard let session else { return event }
            let consumed = MainActor.assumeIsolated { () -> Bool in
                switch event.type {
                case .keyDown:
                    return session.handleKeyDown(keyCode: event.keyCode)
                case .keyUp:
                    return session.handleKeyUp(keyCode: event.keyCode)
                case .flagsChanged:
                    session.updateModifierFlags(event.modifierFlags)
                    return false
                case .rightMouseDown:
                    session.cancel()
                    return true
                default:
                    return false
                }
            }
            return consumed ? nil : event
        }
    }

    private func removeViewfinderEventMonitors() {
        if let localEventMonitor {
            NSEvent.removeMonitor(localEventMonitor)
            self.localEventMonitor = nil
        }
    }

    func cancelViewfinder() {
        captureGeneration &+= 1
        snapshotTask?.cancel()
        snapshotTask = nil
        removeViewfinderEventMonitors()
        viewfinderSession = nil

        let panels = viewfinderPanels
        viewfinderPanels.removeAll()
        for panel in panels {
            panel.ignoresMouseEvents = true
            panel.orderOut(nil)
        }
        if !panels.isEmpty {
            DispatchQueue.main.async {
                for panel in panels {
                    panel.contentView = nil
                }
            }
        }
        NSCursor.arrow.set()
        if restoringCard {
            restoringCard = false
            cardPanel.orderFrontRegardless()
            cardPanel.makeKey()
        }
    }

    private func completeCapture(selectionRect: CGRect, snapshots: [RegionDisplaySnapshot]) {
        guard let (croppedImage, scale, visibleFrame) = Self.cropSelection(
            selectionRect,
            from: snapshots
        ) else {
            cancelViewfinder()
            return
        }

        restoringCard = false
        cancelViewfinder()
        frameBeforePreview = nil
        activeSelectionRect = selectionRect
        activeVisibleFrame = visibleFrame
        userDidMoveCard = false
        model.cardLimit = Self.limit(in: visibleFrame)
        model.beginCaptureSession(croppedImage: croppedImage, scale: scale)
        measuredCardHeight = AnchoredRegionTranslationView.Layout(model: model).height
        showAnchoredCard(around: selectionRect, in: visibleFrame)
    }

    // MARK: - Multi-Monitor Crop & Stitching

    private static func cropSelection(
        _ selectionRect: CGRect,
        from snapshots: [RegionDisplaySnapshot]
    ) -> (image: CGImage, scale: CGFloat, visibleFrame: CGRect)? {
        let selection = selectionRect.standardized
        let intersecting = snapshots.filter {
            let overlap = $0.screenFrame.intersection(selection)
            return !overlap.isNull && !overlap.isEmpty && overlap.width >= 1 && overlap.height >= 1
        }
        guard !intersecting.isEmpty else { return nil }

        let dominant = intersecting.max { lhs, rhs in
            let lArea = lhs.screenFrame.intersection(selection).width * lhs.screenFrame.intersection(selection).height
            let rArea = rhs.screenFrame.intersection(selection).width * rhs.screenFrame.intersection(selection).height
            return lArea < rArea
        } ?? intersecting[0]

        if intersecting.count == 1 {
            guard let cropped = RegionScreenGeometry.cropImage(
                dominant.cgImage,
                selectionRect: selection,
                screenFrame: dominant.screenFrame,
                backingScaleFactor: dominant.backingScaleFactor
            ) else {
                return nil
            }
            return (cropped, dominant.backingScaleFactor, dominant.visibleFrame)
        }

        // Seamless cross-display composite when user drags across two monitors.
        let compositeScale = intersecting.map(\.backingScaleFactor).max() ?? dominant.backingScaleFactor
        let pixelWidth = max(1, Int((selection.width * compositeScale).rounded()))
        let pixelHeight = max(1, Int((selection.height * compositeScale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high

        for snapshot in intersecting {
            let partGlobal = selection.intersection(snapshot.screenFrame)
            guard !partGlobal.isNull, !partGlobal.isEmpty,
                  let partImage = RegionScreenGeometry.cropImage(
                      snapshot.cgImage,
                      selectionRect: partGlobal,
                      screenFrame: snapshot.screenFrame,
                      backingScaleFactor: snapshot.backingScaleFactor
                  ) else {
                continue
            }
            let destRect = CGRect(
                x: (partGlobal.minX - selection.minX) * compositeScale,
                y: (partGlobal.minY - selection.minY) * compositeScale,
                width: partGlobal.width * compositeScale,
                height: partGlobal.height * compositeScale
            )
            context.draw(partImage, in: destRect)
        }

        guard let composite = context.makeImage() else { return nil }
        return (composite, compositeScale, dominant.visibleFrame)
    }

    // MARK: - Anchored Floating Card Lifecycle

    private static func limit(in visible: CGRect) -> CGSize {
        CGSize(width: min(cardWidth, max(320, visible.width - 24)),
               height: min(maximumCardHeight, max(240, visible.height - 24)))
    }

    private func presentCaptureIssue(_ mode: AnchoredRegionTranslationModel.Mode) {
        permissionTask?.cancel()
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let syntheticAnchor = CGRect(x: pointer.x - 16, y: pointer.y - 16, width: 32, height: 32)

        restoringCard = false
        frameBeforePreview = nil
        model.cardLimit = Self.limit(in: visible)
        if mode == .permissionRequired {
            model.cardLimit.width = min(model.cardLimit.width, AnchoredRegionTranslationView.permissionWidth)
        }
        activeSelectionRect = syntheticAnchor
        activeVisibleFrame = visible
        userDidMoveCard = false
        if model.mode != mode {
            measuredCardHeight = mode == .permissionRequired ? 188 : 154
        }

        model.presentCaptureIssue(mode)
        showAnchoredCard(around: syntheticAnchor, in: visible)
        if mode == .permissionRequired { watchScreenAccess() }
    }

    func showScreenCaptureGuide() {
        guard !isViewfinderActive, !cardPanel.isVisible else { return }
        presentCaptureIssue(.permissionRequired)
    }

    func openScreenCaptureSettings() {
        let granted = Permissions.screenCaptureGranted
        if !granted { showScreenCaptureGuide() }
        if cardPanel.isVisible, model.mode == .permissionRequired {
            model.screenAccess = granted ? .granted : .waiting
            if !granted { watchScreenAccess() }
        }
        Permissions.openPrivacySettings(.screenCapture)
    }

    private func checkScreenAccess() {
        if model.screenAccess == .granted {
            startCapture()
        } else {
            model.updateScreenAccess(granted: Permissions.screenCaptureGranted, explicit: true)
        }
    }

    // Keep the guide live only while the user is granting access. Never prompt or capture on a timer.
    private func watchScreenAccess() {
        permissionTask?.cancel()
        permissionTask = Task { [weak self] in
            var placed = false
            for attempt in 0 ..< 90 {
                try? await Task.sleep(for: .milliseconds(attempt < 3 ? 350 : 1400))
                guard !Task.isCancelled, let self, self.cardPanel.isVisible,
                      self.model.mode == .permissionRequired, self.model.screenAccess != .granted else { return }
                let front = NSWorkspace.shared.frontmostApplication
                if let front, front.bundleIdentifier == "com.apple.systempreferences" {
                    if self.model.screenAccess == .needed { self.model.screenAccess = .waiting }
                    if !placed, !self.userDidMoveCard {
                        placed = self.placeGuide(beside: front.processIdentifier)
                    }
                } else if !self.cardPanel.isKeyWindow { continue }
                self.model.updateScreenAccess(granted: Permissions.screenCaptureGranted)
            }
        }
    }

    private func placeGuide(beside pid: pid_t) -> Bool {
        for window in Self.snapshotOnScreenWindows(ownedBy: pid) where window.frame.width > 400 {
            let settings = window.frame
            guard let visible = NSScreen.screens.first(where: {
                $0.frame.contains(CGPoint(x: settings.midX, y: settings.midY))
            })?.visibleFrame else { continue }
            let frame = RegionPopoverPlacement.permissionGuide(size: cardPanel.frame.size, beside: settings, in: visible)
            activeSelectionRect = nil
            activeVisibleFrame = visible
            cardPanel.setFrame(frame, display: true)
            return true
        }
        return false
    }

    private func showAnchoredCard(around selectionRect: CGRect, in visibleFrame: CGRect) {
        let size = CGSize(
            width: model.cardLimit.width,
            height: min(measuredCardHeight, max(100, visibleFrame.height - 24))
        )
        let placed = RegionPopoverPlacement.place(
            cardSize: size,
            around: selectionRect,
            in: visibleFrame
        )
        cardPanel.setFrame(placed, display: true)
        cardPanel.orderFrontRegardless()
        cardPanel.makeKey()
    }

    private func resizeCard(to contentHeight: CGFloat) {
        guard contentHeight.isFinite, contentHeight > 0 else { return }
        let clampedHeight = min(ceil(contentHeight), Self.maximumCardHeight)
        measuredCardHeight = clampedHeight
        guard cardPanel.isVisible, model.previewSize == nil else { return }

        let visible = cardPanel.screen?.visibleFrame ?? activeVisibleFrame
        let availableHeight = visible.map { max(96, $0.height - 24) } ?? Self.maximumCardHeight
        let targetHeight = min(clampedHeight, availableHeight)

        var frame = cardPanel.frame
        var top = frame.maxY
        if !userDidMoveCard, let selection = activeSelectionRect, frame.minY >= selection.maxY {
            top = frame.minY + targetHeight
        }
        if let visible {
            top = min(max(top, visible.minY + targetHeight + 12), visible.maxY - 12)
        }
        guard abs(frame.height - targetHeight) >= 0.5 || abs(frame.maxY - top) >= 0.5 else { return }
        frame.origin.y = top - targetHeight
        frame.size.height = targetHeight
        cardPanel.setFrame(frame, display: true)
    }

    private func confirmCopyAndDismiss() {
        if model.mode == .permissionRequired {
            if model.screenAccess == .needed { openScreenCaptureSettings() } else { checkScreenAccess() }
            return
        }
        guard !model.isTranslating, !model.isRecognizingOCR else { return }
        if model.result != nil {
            model.copySelection { [weak self] in self?.dismissCard() }
        } else if model.selectedRow == .text, !model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            model.translateEditedTextNow()
        }
    }

    private func focusResult(_ row: AnchoredRegionTranslationModel.Row) {
        guard let text = cardPanel.firstResponder as? NSTextView else { return }
        let isResult = (text as? AnchoredRegionTextView.SourceTextView)?.onSelect != nil
        if row == .image || !isResult {
            if isResult { text.setSelectedRange(NSRange(location: 0, length: 0)) }
            cardPanel.makeFirstResponder(nil)
        }
    }

    private func togglePreview() {
        model.cancelPendingCopy()
        if let frame = frameBeforePreview {
            frameBeforePreview = nil
            model.previewSize = nil
            model.updateZoom()
            cardPanel.setFrame(frame, display: true)
            resizeCard(to: measuredCardHeight)
            return
        }
        guard let visible = cardPanel.screen?.visibleFrame ?? activeVisibleFrame,
              model.thumbnail != nil, !model.isEditingTranslation else { return }
        cardPanel.makeFirstResponder(nil)
        frameBeforePreview = cardPanel.frame
        let expanded = visible.insetBy(dx: visible.width * 0.10, dy: visible.height * 0.10).integral
        model.previewSize = expanded.size
        model.updateZoom()
        cardPanel.setFrame(expanded, display: true)
    }

    private func openRelevantSettings() {
        guard let openSettings else { return }
        let destination = model.configurationDestination
        dismissCard()
        if destination == .cloud {
            AppState.shared.openQuickTranslationCloudSetup()
        }
        openSettings(destination == .languagePacks ? .language : .translation)
    }

    func dismissCard() {
        guard cardPanel.isVisible else { return }
        permissionTask?.cancel()
        permissionTask = nil
        frameBeforePreview = nil
        model.didDismiss()
        cardPanel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        model.cancelPendingCopy()
        model.comparingOriginal = false
        Task { @MainActor [weak self] in
            guard let self,
                  self.cardPanel.isVisible,
                  !self.cardPanel.isKeyWindow,
                  self.model.mode != .permissionRequired,
                  !self.model.isEditingTranslation,
                  !self.model.isPinned else {
                return
            }
            self.dismissCard()
        }
    }

    // MARK: - Screen & Window Metadata Helpers

    private struct ScreenDescriptor {
        let displayID: CGDirectDisplayID
        let frame: CGRect
        let visibleFrame: CGRect
        let scale: CGFloat
    }

    private static func currentScreenDescriptors() -> [ScreenDescriptor] {
        NSScreen.screens.compactMap { screen in
            guard let displayID = screen.displayID else { return nil }
            return ScreenDescriptor(
                displayID: displayID,
                frame: screen.frame,
                visibleFrame: screen.visibleFrame,
                scale: max(screen.backingScaleFactor, 1.0)
            )
        }
    }

    private static func snapshotOnScreenWindows(ownedBy pid: pid_t? = nil) -> [RegionWindowCandidate] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        let primaryHeight = NSScreen.screens.first?.frame.maxY ?? NSScreen.main?.frame.height ?? 900
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var candidates: [RegionWindowCandidate] = []

        for entry in rawList {
            guard let layer = (entry[kCGWindowLayer as String] as? NSNumber)?.intValue, layer == 0 else { continue }
            guard let rawPID = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int64Value,
                  let ownerPID = pid_t(exactly: rawPID),
                  ownerPID != ownPID else { continue }
            if let pid, pid != ownerPID { continue }
            if let alpha = (entry[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha <= 0.02 { continue }
            guard let rawWindowNumber = (entry[kCGWindowNumber as String] as? NSNumber)?.int64Value,
                  rawWindowNumber > 0,
                  let windowID = CGWindowID(exactly: rawWindowNumber) else { continue }
            guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let quartzRect = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }

            let appKitRect = RegionScreenGeometry.appKitRect(
                fromQuartzRect: quartzRect,
                primaryScreenHeight: primaryHeight
            )
            guard appKitRect.width >= minimumWindowDimension,
                  appKitRect.height >= minimumWindowDimension else {
                continue
            }

            let ownerName = (entry[kCGWindowOwnerName as String] as? String) ?? ""
            let title = (entry[kCGWindowName as String] as? String) ?? ""
            candidates.append(
                RegionWindowCandidate(
                    windowID: windowID,
                    ownerName: ownerName,
                    title: title,
                    frame: appKitRect
                )
            )
        }

        return candidates
    }
}

// MARK: - Borderless Floating Anchored Translation Panel

final class AnchoredRegionTranslationPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onConfirm: (() -> Void)?
    var onTranslateNow: (() -> Void)?
    var onToggleSourceDrawer: (() -> Void)?
    var onCopyTranslation: (() -> Void)?
    var onCopySelection: (() -> Void)?
    var onSelect: ((AnchoredRegionTranslationModel.Row) -> Void)?
    var onCompare: ((Bool) -> Void)?
    var onTogglePreview: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(size: NSSize) {
        super.init(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        title = "区域截屏快译"
        setAccessibilityLabel("区域截屏快译")
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovable = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), handleShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged { onCompare?(event.modifierFlags.contains(.option)) }
        if handleShortcut(event) { return }
        super.sendEvent(event)
    }

    func handleShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, (firstResponder as? NSTextInputClient)?.hasMarkedText() != true else {
            return false
        }
        let editor = firstResponder as? NSTextView
        let editing = editor?.isEditable == true &&
            (editor as? AnchoredRegionTextView.SourceTextView)?.usesResultShortcuts != true
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let action: (() -> Void)?
        switch (Int(event.keyCode), modifiers) {
        case (kVK_Escape, []): action = onEscape
        case (kVK_ANSI_E, .command): action = onToggleSourceDrawer
        case (kVK_Return, .command), (kVK_ANSI_KeypadEnter, .command): action = onTranslateNow
        case (kVK_ANSI_C, [.command, .shift]): action = onCopyTranslation
        case (kVK_Return, .shift), (kVK_ANSI_KeypadEnter, .shift):
            guard editor?.isEditable == true else { return false }
            action = { editor?.insertNewline(nil) }
        case (kVK_ANSI_C, .command):
            guard !editing, (editor?.selectedRange().length ?? 0) == 0 else { return false }
            action = onCopySelection
        case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []):
            guard !editing else { return false }
            action = onConfirm
        case (kVK_UpArrow, []), (kVK_DownArrow, []):
            guard !editing, let onSelect else { return false }
            action = { onSelect(Int(event.keyCode) == kVK_UpArrow ? .image : .text) }
        case (kVK_Space, []):
            guard editor?.isEditable != true else { return false }
            action = onTogglePreview
        default: return false
        }
        guard let action else { return false }
        if !event.isARepeat { action() }
        return true
    }
}
