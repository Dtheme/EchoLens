import AppKit
import Observation
import SwiftUI

/// Owns the always-on-top, click-through caption overlay panel(s).
@MainActor
final class OverlayController {
    static let shared = OverlayController()

    private let state = AppState.shared
    private let danmakuStore = DanmakuStore()
    private let monitorStore = OverlayEventMonitorStore()
    private let dragResize = OverlayDragResizeHandler()

    private var subtitlePanel: OverlayPanel?
    private var danmakuPanel: OverlayPanel?
    private var subtitleDragPanel: OverlayPanel?
    private var subtitleToolbarPanel: OverlayPanel?
    private var subtitleContentFrame: CGRect?
    private var subtitleToolbarTask: Task<Void, Never>?
    private var pendingSubtitleToolbarVisibility: Bool?
    private var danmakuToolbarPanel: OverlayPanel?
    private var danmakuToolbarHideTask: Task<Void, Never>?
    private var subtitleShouldBeVisible = false
    private var preExpansionFrame: NSRect?
    private var lastSubtitleRevision: Int?
    private var lastOverlayFrame: String?
    private var lastMode: DisplayMode?
    private var lastScreenID: UInt32?
    private var lastSelectedScreenID: UInt32?
    private var isInstalled = false

    private init() {}

    deinit {
        monitorStore.removeAll()
    }

    /// Create panels and start observing AppState (displayMode, isLayoutEditing, screen, appearance).
    func install() {
        guard !isInstalled else { return }
        isInstalled = true

        setupSubtitlePanel()
        setupDanmakuPanel()
        setupHoverToolbars()
        installMonitors()
        observeState()
        syncPanels()
    }

    func setSubtitlePinned(_ pinned: Bool) {
        guard state.subtitlePinned != pinned else { return }
        if pinned {
            if state.isLayoutEditing || dragResize.isActive {
                dragResize.cancel()
                persistCurrentSubtitleFrame()
            }
            state.isLayoutEditing = false
            state.subtitleInteractive = false
            state.optionHoverUnlocked = false
            restorePreExpansionFrameIfNeeded()
        }
        state.subtitlePinned = pinned
        syncPanels()
        evaluateSubtitleHover()
    }

    /// Toggle layout-edit mode (panel accepts mouse to drag/resize; saves frame on exit).
    func toggleLayoutEditing() {
        if state.isLayoutEditing {
            dragResize.cancel()
            persistCurrentSubtitleFrame()
            state.isLayoutEditing = false
        } else {
            guard !state.subtitlePinned else { return }
            if dragResize.isActive {
                dragResize.cancel()
                persistCurrentSubtitleFrame()
            }
            state.subtitleInteractive = false
            state.optionHoverUnlocked = false
            restorePreExpansionFrameIfNeeded()
            if state.displayMode != .subtitleBar {
                state.displayMode = .subtitleBar
            }
            state.isLayoutEditing = true
        }
        syncPanels()
    }

    /// Toggle interactive scroll/history mode on the subtitle bar (⌥⌘P).
    func toggleInteractive() {
        if state.subtitleInteractive {
            state.subtitleInteractive = false
            evaluateOptionHover()
        } else {
            if state.isLayoutEditing || dragResize.isActive {
                dragResize.cancel()
                persistCurrentSubtitleFrame()
                state.isLayoutEditing = false
            }
            if state.displayMode != .subtitleBar {
                state.displayMode = .subtitleBar
            }
            state.optionHoverUnlocked = false
            state.subtitleInteractive = true
        }
        syncPanels()
    }

    // MARK: - Panel Setup

    private func setupSubtitlePanel() {
        let screen = targetScreen()
        let frame = resolvedSubtitleFrame(for: screen)
        let panel = OverlayPanel(contentRect: frame)
        panel.acceptsMouseMovedEvents = true

        let rootView = SubtitleBarView(
            onRequestPanelShow: { [weak self] in
                self?.subtitleShouldBeVisible = true
                self?.applySubtitleVisibility()
            },
            onRequestPanelHide: { [weak self] in
                self?.subtitleShouldBeVisible = false
                self?.applySubtitleVisibility()
            },
            onHoverFrameChange: { [weak self] frame in
                self?.updateSubtitleContentFrame(frame)
            },
            onDragChanged: { [weak self] in self?.dragSubtitle(to: $0) },
            onDragEnded: { [weak self] in self?.endSubtitleDrag() },
            onResizeStart: { [weak self] in
                guard let self, self.state.isLayoutEditing else { return }
                self.dragResize.beginResize(panel: self.subtitlePanel)
            },
            onResizeChanged: { [weak self] loc, heightOnly in
                guard let self else { return }
                self.dragResize.updateResize(
                    to: loc,
                    panel: self.subtitlePanel,
                    screen: self.subtitlePanel?.screen ?? self.targetScreen(),
                    heightOnly: heightOnly
                )
            },
            onResizeEnded: { [weak self] in
                guard let self else { return }
                self.dragResize.endResize { self.persistCurrentSubtitleFrame() }
            }
        )
        .environment(state)

        let hosting = OverlayHostingView(rootView: rootView)
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting
        subtitlePanel = panel
    }

    private func setupDanmakuPanel() {
        let screen = targetScreen()
        let frame = screen?.frame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let panel = OverlayPanel(contentRect: frame)

        danmakuStore.updateLayout(
            screenWidth: frame.width,
            topMenuBarInset: OverlayLayoutMath.menuBarInset(for: screen)
        )

        danmakuStore.onHasBulletsChanged = { [weak self] _ in
            guard let self else { return }
            self.syncDanmakuVisibility()
            self.syncInputMonitoring()
        }

        let rootView = DanmakuHostRootView(store: danmakuStore)
            .environment(state)

        let hosting = OverlayHostingView(rootView: rootView)
        hosting.sizingOptions = []
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentView = hosting
        danmakuPanel = panel
    }

    private func setupHoverToolbars() {
        let handle = SubtitleDragHandle(
            onDragChanged: { [weak self] in self?.dragSubtitle(to: $0) },
            onDragEnded: { [weak self] in self?.endSubtitleDrag() }
        )
        subtitleDragPanel = makeHoverPanel(size: SubtitleDragHandle.size, content: handle)

        let subtitleToolbar = SubtitleHoverToolbar(
            state: state,
            onLayoutEdit: { [weak self] in self?.toggleLayoutEditing() },
            onOpenHistory: { [weak self] in self?.toggleInteractive() }
        )
        subtitleToolbarPanel = makeHoverPanel(size: SubtitleHoverToolbar.size, content: subtitleToolbar)

        let danmakuToolbar = DanmakuHoverToolbar(
            store: danmakuStore,
            onTogglePin: { [weak self] in
                guard let self, let id = self.danmakuStore.hoveredID else { return }
                self.danmakuStore.togglePin(for: id)
            },
            onCopy: { [weak self] in
                guard let store = self?.danmakuStore,
                      let bullet = store.bullets.first(where: { $0.id == store.hoveredID }) else { return }
                let translation = bullet.translation?.trimmingCharacters(in: .whitespacesAndNewlines)
                let text = translation.flatMap { $0.isEmpty ? nil : $0 } ?? bullet.original
                if !QuickTranslationClipboard.copyGeneratedText(text) { NSSound.beep() }
            },
            onSwitchToSubtitle: { [weak self] in self?.state.displayMode = .subtitleBar }
        )
        danmakuToolbarPanel = makeHoverPanel(size: DanmakuHoverToolbar.size, content: danmakuToolbar)
    }

    private func makeHoverPanel<Content: View>(size: CGSize, content: Content) -> OverlayPanel {
        let panel = OverlayPanel(contentRect: NSRect(origin: .zero, size: size))
        panel.ignoresMouseEvents = false
        panel.acceptsMouseMovedEvents = true
        panel.level = NSWindow.Level(rawValue: panel.level.rawValue + 1)
        let hosting = OverlayHostingView(rootView: content)
        hosting.sizingOptions = []
        panel.contentView = hosting
        return panel
    }

    // MARK: - Observation & Monitors

    private func installMonitors() {
        monitorStore.install(
            onScreenChange: { [weak self] in
                self?.handleScreenParametersChanged()
            },
            onInputEvent: { [weak self] in
                guard let self else { return }
                if self.state.displayMode == .danmaku {
                    self.evaluateDanmakuHover()
                } else if self.state.displayMode == .subtitleBar {
                    self.evaluateOptionHover()
                    self.evaluateSubtitleHover()
                }
            }
        )
    }

    private func handleScreenParametersChanged() {
        dragResize.cancel()
        hideSubtitleControls()
        hideDanmakuToolbar()
        preExpansionFrame = nil
        guard let screen = targetScreen() else { return }
        if let subtitlePanel {
            let targetFrame = resolvedSubtitleFrame(for: screen)
            if subtitlePanel.frame != targetFrame {
                subtitlePanel.setFrame(targetFrame, display: true)
            }
        }
        if let danmakuPanel {
            let screenFrame = screen.frame
            if danmakuPanel.frame != screenFrame {
                danmakuPanel.setFrame(screenFrame, display: true)
            }
            danmakuStore.updateLayout(
                screenWidth: screenFrame.width,
                topMenuBarInset: OverlayLayoutMath.menuBarInset(for: screen)
            )
        }
        syncPanels()
    }

    private func evaluateOptionHover() {
        guard let subtitlePanel else { return }
        let relevantModifiers = NSEvent.modifierFlags.intersection([.option, .command, .control, .shift])
        let hoverFrame = state.optionHoverUnlocked
            ? subtitlePanel.frame.insetBy(dx: -12, dy: -12)
            : subtitleContentScreenFrame()
        let matches = state.displayMode == .subtitleBar
            && !state.subtitlePinned
            && !state.isLayoutEditing
            && !dragResize.isActive
            && !state.subtitleInteractive
            && subtitlePanel.isVisible
            && relevantModifiers == .option
            && hoverFrame?.contains(NSEvent.mouseLocation) == true

        guard state.optionHoverUnlocked != matches else { return }
        state.optionHoverUnlocked = matches
        syncSubtitleInteractionAndExpansion(screen: subtitlePanel.screen ?? targetScreen())
        applySubtitleVisibility()
    }

    private func observeState() {
        withObservationTracking {
            let mode = state.displayMode
            if mode != .off {
                _ = state.overlayScreenID
                _ = state.showOriginalText
                _ = state.overlayFontSize
                _ = state.subtitleFontStyle
                _ = state.captions.revision
                if mode == .subtitleBar {
                    _ = state.isLayoutEditing
                    _ = state.subtitlePinned
                    _ = state.subtitleInteractive
                    _ = state.optionHoverUnlocked
                    _ = state.subtitleMaxVisible
                    _ = state.overlayFrame
                } else if mode == .danmaku {
                    _ = state.danmakuSpeed
                    _ = state.danmakuLanes
                }
            }
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncPanels()
                self.observeState()
            }
        }
    }

    private func syncPanels() {
        let screen = targetScreen()
        let currentScreenID = screen?.displayID
        let selectedScreenID = state.overlayScreenID
        let screenChanged = currentScreenID != lastScreenID || selectedScreenID != lastSelectedScreenID
        let modeChanged = (state.displayMode != lastMode)

        if screenChanged || modeChanged || screen == nil {
            hideDanmakuToolbar()
        }
        if screenChanged || modeChanged || state.isLayoutEditing || state.isSubtitleScrollInteractive {
            hideSubtitleControls()
        }

        if state.displayMode != .subtitleBar {
            if state.isLayoutEditing || dragResize.isActive {
                dragResize.cancel()
                persistCurrentSubtitleFrame()
                state.isLayoutEditing = false
            }
            if state.subtitleInteractive { state.subtitleInteractive = false }
            if state.optionHoverUnlocked { state.optionHoverUnlocked = false }
            restorePreExpansionFrameIfNeeded()
        }

        switch state.displayMode {
        case .subtitleBar:
            if danmakuPanel?.isVisible == true { danmakuPanel?.orderOut(nil) }
            if modeChanged {
                danmakuStore.reset()
            }

            let layoutReset = state.overlayFrame == nil && lastOverlayFrame != nil
            if let subtitlePanel, screenChanged || modeChanged || layoutReset {
                dragResize.cancel()
                if layoutReset { hideSubtitleControls() }
                preExpansionFrame = nil
                let targetFrame = resolvedSubtitleFrame(for: screen)
                if subtitlePanel.frame != targetFrame {
                    subtitlePanel.setFrame(targetFrame, display: true)
                }
            }

            if let subtitlePanel, !dragResize.isActive {
                let revision = state.captions.revision
                if revision != lastSubtitleRevision || modeChanged {
                    lastSubtitleRevision = revision
                    subtitleShouldBeVisible = !state.captions.items.isEmpty
                }
                if state.isLayoutEditing {
                    subtitleShouldBeVisible = true
                }
                syncSubtitleInteractionAndExpansion(screen: subtitlePanel.screen ?? screen)
            }
            applySubtitleVisibility()

        case .danmaku:
            if subtitlePanel?.isVisible == true { subtitlePanel?.orderOut(nil) }
            if modeChanged {
                danmakuStore.reset()
                danmakuStore.seedExisting(captions: state.captions.items)
            }
            if let danmakuPanel, let screen {
                if screenChanged || modeChanged || danmakuPanel.frame != screen.frame {
                    danmakuPanel.setFrame(screen.frame, display: true)
                    danmakuStore.updateLayout(
                        screenWidth: screen.frame.width,
                        topMenuBarInset: OverlayLayoutMath.menuBarInset(for: screen)
                    )
                }
                danmakuPanel.ignoresMouseEvents = true

                danmakuStore.sync(
                    captions: state.captions.items,
                    screenWidth: screen.frame.width,
                    speed: state.danmakuSpeed,
                    lanes: state.danmakuLanes,
                    showOriginal: state.showOriginalText,
                    fontSize: state.overlayFontSize,
                    fontStyle: state.subtitleFontStyle
                )
                if danmakuToolbarPanel?.isVisible == true, danmakuStore.hoveredID == nil {
                    hideDanmakuToolbar()
                }
                syncDanmakuVisibility()
            } else {
                if danmakuPanel?.isVisible == true { danmakuPanel?.orderOut(nil) }
            }

        case .off:
            if subtitlePanel?.isVisible == true { subtitlePanel?.orderOut(nil) }
            if danmakuPanel?.isVisible == true { danmakuPanel?.orderOut(nil) }
            if modeChanged {
                danmakuStore.reset()
            }
        }

        lastMode = state.displayMode
        lastScreenID = currentScreenID
        lastSelectedScreenID = selectedScreenID
        lastOverlayFrame = state.overlayFrame
        syncInputMonitoring()
    }

    private func syncInputMonitoring() {
        let tracksFlags: Bool
        let tracksMouseMove: Bool
        switch state.displayMode {
        case .subtitleBar:
            let isVisible = subtitlePanel?.isVisible == true
            tracksFlags = isVisible && !state.subtitlePinned && !state.isLayoutEditing && !state.subtitleInteractive
            tracksMouseMove = isVisible && !state.isLayoutEditing && !state.isSubtitleScrollInteractive
        case .danmaku:
            let hasActiveDanmaku = !danmakuStore.bullets.isEmpty || danmakuToolbarPanel?.isVisible == true
            tracksFlags = false
            tracksMouseMove = hasActiveDanmaku
        case .off:
            tracksFlags = false
            tracksMouseMove = false
        }
        monitorStore.updateMonitoring(
            tracksFlags: tracksFlags,
            tracksMouseMove: tracksMouseMove,
            throttlesMouseMove: !state.canDragSubtitleBar
        )
    }

    private func syncDanmakuVisibility() {
        guard let danmakuPanel else { return }
        let shouldOrderFront = state.displayMode == .danmaku
            && (!danmakuStore.bullets.isEmpty || danmakuToolbarPanel?.isVisible == true)
        if shouldOrderFront {
            if !danmakuPanel.isVisible {
                danmakuPanel.orderFrontRegardless()
            }
        } else if danmakuPanel.isVisible {
            danmakuPanel.orderOut(nil)
        }
    }

    // MARK: - Subtitle Drag & Hover

    private func dragSubtitle(to location: NSPoint) {
        guard state.canDragSubtitleBar else { return }
        if !dragResize.isActive {
            dragResize.beginDrag(panel: subtitlePanel)
            if !state.isLayoutEditing {
                cancelSubtitleToolbarTransition()
                subtitleToolbarPanel?.orderOut(nil)
                state.subtitleHoverActive = true
            }
        }
        let fixedScreen = state.overlayScreenID == nil ? nil : targetScreen()
        dragResize.updateDrag(to: location, panel: subtitlePanel, fixedScreen: fixedScreen)
        if !state.isLayoutEditing { positionSubtitleControls() }
    }

    private func endSubtitleDrag() {
        dragResize.endDrag { persistCurrentSubtitleFrame() }
        if !state.isLayoutEditing { evaluateSubtitleHover() }
    }

    private func updateSubtitleContentFrame(_ frame: CGRect?) {
        subtitleContentFrame = frame
        if frame == nil {
            hideSubtitleControls()
        } else if subtitleDragPanel?.isVisible == true || subtitleToolbarPanel?.isVisible == true {
            positionSubtitleControls()
            evaluateSubtitleHover()
        }
        syncInputMonitoring()
    }

    private func evaluateSubtitleHover() {
        guard !dragResize.isActive else { return }
        guard state.displayMode == .subtitleBar, subtitlePanel?.isVisible == true, subtitleContentFrame != nil,
              !state.isLayoutEditing, !state.isSubtitleScrollInteractive else {
            hideSubtitleControls()
            return
        }
        if !state.canDragSubtitleBar, subtitleDragPanel?.isVisible == true {
            subtitleDragPanel?.orderOut(nil)
        }
        let showing = subtitleToolbarPanel?.isVisible == true
        if mouseIsOverSubtitleControls(at: NSEvent.mouseLocation) {
            if state.canDragSubtitleBar, let handle = subtitleDragPanel, !handle.isVisible {
                positionSubtitleControls()
                handle.orderFrontRegardless()
            }
            if showing { cancelSubtitleToolbarTransition() }
            else { scheduleSubtitleToolbar(visible: true) }
        } else if showing || subtitleDragPanel?.isVisible == true {
            scheduleSubtitleToolbar(visible: false)
        } else {
            hideSubtitleControls()
        }
    }

    private func scheduleSubtitleToolbar(visible: Bool) {
        guard pendingSubtitleToolbarVisibility != visible else { return }
        cancelSubtitleToolbarTransition()
        pendingSubtitleToolbarVisibility = visible
        let delay: Duration = visible ? .milliseconds(220) : .milliseconds(280)
        subtitleToolbarTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled else { return }
            self.subtitleToolbarTask = nil
            self.pendingSubtitleToolbarVisibility = nil
            guard self.state.displayMode == .subtitleBar,
                  !self.dragResize.isActive,
                  !self.state.isLayoutEditing, !self.state.isSubtitleScrollInteractive else {
                self.hideSubtitleControls()
                return
            }
            if self.mouseIsOverSubtitleControls(at: NSEvent.mouseLocation) {
                if visible {
                    if !self.state.subtitleHoverActive { self.state.subtitleHoverActive = true }
                    self.positionSubtitleControls()
                    if self.subtitleToolbarPanel?.isVisible != true {
                        self.subtitleToolbarPanel?.orderFrontRegardless()
                    }
                }
            } else {
                self.hideSubtitleControls()
            }
        }
    }

    private func cancelSubtitleToolbarTransition() {
        subtitleToolbarTask?.cancel()
        subtitleToolbarTask = nil
        pendingSubtitleToolbarVisibility = nil
    }

    private func hideSubtitleControls() {
        cancelSubtitleToolbarTransition()
        if let handle = subtitleDragPanel, handle.isVisible {
            dragResize.endDrag { persistCurrentSubtitleFrame() }
            handle.orderOut(nil)
        }
        if subtitleToolbarPanel?.isVisible == true { subtitleToolbarPanel?.orderOut(nil) }
        if state.subtitleHoverActive { state.subtitleHoverActive = false }
    }

    private func subtitleContentScreenFrame() -> NSRect? {
        guard let panel = subtitlePanel, panel.isVisible, let content = subtitleContentFrame else { return nil }
        return NSRect(x: panel.frame.minX + content.minX, y: panel.frame.maxY - content.maxY,
                      width: content.width, height: content.height)
    }

    private func mouseIsOverSubtitleControls(at point: NSPoint) -> Bool {
        if let handle = subtitleDragPanel, handle.isVisible,
           handle.frame.insetBy(dx: -2, dy: -2).contains(point) { return true }
        if let toolbar = subtitleToolbarPanel, toolbar.isVisible,
           toolbar.frame.insetBy(dx: -2, dy: -2).contains(point) { return true }
        return subtitleContentScreenFrame()?.contains(point) == true
    }

    private func positionSubtitleControls() {
        guard let content = subtitleContentScreenFrame(), let handle = subtitleDragPanel,
              let toolbar = subtitleToolbarPanel, let screen = subtitlePanel?.screen ?? targetScreen() else { return }
        let frames = OverlayLayoutMath.subtitleControlFrames(
            for: content, inside: screen.visibleFrame, showsHandle: state.canDragSubtitleBar
        )
        if handle.frame != frames.handle { handle.setFrame(frames.handle, display: true) }
        if !dragResize.isActive, toolbar.frame != frames.toolbar { toolbar.setFrame(frames.toolbar, display: true) }
    }

    // MARK: - Danmaku Hover

    private func evaluateDanmakuHover() {
        guard let danmakuPanel, danmakuPanel.isVisible, !danmakuStore.bullets.isEmpty,
              let screen = danmakuPanel.screen, let toolbar = danmakuToolbarPanel else { return }
        let mouse = NSEvent.mouseLocation
        if mouseIsOverDanmakuControls(at: mouse) {
            cancelDanmakuToolbarHide()
            return
        }

        let frame = danmakuPanel.frame
        let point = CGPoint(x: mouse.x - frame.minX, y: frame.maxY - mouse.y)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if frame.contains(mouse), let bullet = danmakuStore.bullet(
            at: point, screenSize: frame.size, speed: state.danmakuSpeed,
            lanes: state.danmakuLanes, reduceMotion: reduceMotion
        ) {
            cancelDanmakuToolbarHide()
            danmakuStore.setHoveredBullet(bullet.id)
            guard let bulletFrame = hoveredDanmakuScreenFrame()?.intersection(screen.visibleFrame),
                  !bulletFrame.isEmpty else {
                hideDanmakuToolbar()
                return
            }
            let bounds = screen.visibleFrame.insetBy(dx: 6, dy: 6)
            let size = DanmakuHoverToolbar.size
            let gap: CGFloat = 3
            let above = bulletFrame.maxY + gap
            let y = above + size.height <= bounds.maxY ? above : bulletFrame.minY - size.height - gap
            toolbar.setFrame(NSRect(
                x: min(max(mouse.x - size.width / 2, bounds.minX), bounds.maxX - size.width),
                y: min(max(y, bounds.minY), bounds.maxY - size.height),
                width: size.width, height: size.height
            ), display: true)
            if toolbar.isVisible != true {
                toolbar.orderFrontRegardless()
            }
        } else if let id = danmakuStore.hoveredID, danmakuToolbarHideTask == nil {
            danmakuToolbarHideTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard let self, !Task.isCancelled else { return }
                self.danmakuToolbarHideTask = nil
                if self.danmakuStore.hoveredID == id && !self.mouseIsOverDanmakuControls(at: NSEvent.mouseLocation) {
                    self.hideDanmakuToolbar()
                }
            }
        }
    }

    private func hoveredDanmakuScreenFrame() -> NSRect? {
        guard let frame = danmakuPanel?.frame, let id = danmakuStore.hoveredID,
              let bullet = danmakuStore.bulletFrame(
                for: id, screenSize: frame.size, speed: state.danmakuSpeed,
                lanes: state.danmakuLanes,
                reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
              ) else { return nil }
        return NSRect(x: frame.minX + bullet.minX, y: frame.maxY - bullet.maxY,
                      width: bullet.width, height: bullet.height)
    }

    private func mouseIsOverDanmakuControls(at point: NSPoint) -> Bool {
        guard let toolbar = danmakuToolbarPanel, toolbar.isVisible else { return false }
        if toolbar.frame.insetBy(dx: -2, dy: -2).contains(point) { return true }
        guard danmakuPanel?.frame.contains(point) == true,
              let bullet = hoveredDanmakuScreenFrame() else { return false }
        return bullet.insetBy(dx: -2, dy: -2).contains(point)
    }

    private func cancelDanmakuToolbarHide() {
        danmakuToolbarHideTask?.cancel()
        danmakuToolbarHideTask = nil
    }

    private func hideDanmakuToolbar() {
        cancelDanmakuToolbarHide()
        if danmakuToolbarPanel?.isVisible == true {
            danmakuToolbarPanel?.orderOut(nil)
        }
        danmakuStore.setHoveredBullet(nil)
        syncDanmakuVisibility()
        syncInputMonitoring()
    }

    private func syncSubtitleInteractionAndExpansion(screen: NSScreen?) {
        guard let subtitlePanel, !dragResize.isActive else { return }

        if state.isSubtitleScrollInteractive && !state.isLayoutEditing && !state.subtitlePinned {
            let needsExpansion = state.captions.items.count > state.subtitleMaxVisible || subtitlePanel.frame.height < 160
            if preExpansionFrame == nil,
               needsExpansion,
               subtitlePanel.frame.height < 320 {
                preExpansionFrame = subtitlePanel.frame
                let expanded = OverlayLayoutMath.expandedSubtitleFrame(from: subtitlePanel.frame, inside: screen)
                if expanded != subtitlePanel.frame {
                    subtitlePanel.setFrame(expanded, display: true)
                }
            }
        } else {
            restorePreExpansionFrameIfNeeded()
        }
    }

    private func restorePreExpansionFrameIfNeeded() {
        guard let saved = preExpansionFrame, let subtitlePanel else {
            preExpansionFrame = nil
            return
        }
        preExpansionFrame = nil
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: saved.midX, y: saved.midY)) } ?? targetScreen()
        let target = screen.map { OverlayLayoutMath.clampedFrame(saved, inside: $0) } ?? saved
        if subtitlePanel.frame != target {
            subtitlePanel.setFrame(target, display: true)
        }
    }

    private func applySubtitleVisibility() {
        guard let subtitlePanel else { return }
        guard state.displayMode == .subtitleBar else {
            if subtitlePanel.isVisible { subtitlePanel.orderOut(nil) }
            syncInputMonitoring()
            return
        }
        let shouldOrderFront = state.keepsSubtitlePanelVisible
            || (subtitleShouldBeVisible && !state.captions.items.isEmpty)
        if shouldOrderFront {
            if !subtitlePanel.isVisible {
                subtitlePanel.orderFrontRegardless()
            }
        } else {
            hideSubtitleControls()
            if subtitlePanel.isVisible {
                subtitlePanel.orderOut(nil)
            }
            if state.optionHoverUnlocked {
                state.optionHoverUnlocked = false
            }
        }
        let acceptsMouse = subtitlePanel.isVisible && state.subtitleContentAcceptsMouse
        if subtitlePanel.ignoresMouseEvents == acceptsMouse {
            subtitlePanel.ignoresMouseEvents = !acceptsMouse
        }
        syncInputMonitoring()
    }

    private func targetScreen() -> NSScreen? {
        NSScreen.targetScreen(for: state.overlayScreenID)
    }

    private func resolvedSubtitleFrame(for screen: NSScreen?) -> NSRect {
        OverlayLayoutMath.resolvedSubtitleFrame(
            savedFrame: state.overlayFrame,
            screenID: state.overlayScreenID,
            targetScreen: screen
        )
    }

    private func persistCurrentSubtitleFrame() {
        guard let frame = subtitlePanel?.frame else { return }
        state.overlayFrame = NSStringFromRect(frame)
    }
}
