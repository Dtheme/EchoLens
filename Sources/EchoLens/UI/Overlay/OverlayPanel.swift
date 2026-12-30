import AppKit
import SwiftUI

/// Non-activating, borderless, click-through overlay panel.
final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }
}

/// Custom NSHostingView that accepts first mouse events so layout drag/resize and interactive
/// history controls work immediately without activating the app.
final class OverlayHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct DanmakuHostRootView: View {
    @Environment(AppState.self) private var state
    let store: DanmakuStore

    var body: some View {
        DanmakuView(store: store)
            .environment(state)
    }
}

enum OverlayLayoutMath {
    static func menuBarInset(for screen: NSScreen?) -> CGFloat {
        guard let screen else { return 36 }
        return max(28, screen.frame.maxY - screen.visibleFrame.maxY)
    }

    static func resolvedSubtitleFrame(
        savedFrame: String?,
        screenID: UInt32?,
        targetScreen: NSScreen?
    ) -> NSRect {
        if let savedFrame {
            let rect = NSRectFromString(savedFrame)
            if rect.minX.isFinite, rect.maxX.isFinite, rect.minY.isFinite, rect.maxY.isFinite,
               !rect.isEmpty, rect.width >= 280, rect.height >= 104 {
                if let targetID = screenID, let targetScreen {
                    if targetScreen.frame.intersects(rect) && targetScreen.displayID == targetID {
                        return clampedFrame(rect, inside: targetScreen)
                    }
                } else if let matchedScreen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: rect.midX, y: rect.midY)) }) {
                    return clampedFrame(rect, inside: matchedScreen)
                }
            }
        }
        return defaultSubtitleFrame(for: targetScreen)
    }

    static func defaultSubtitleFrame(for screen: NSScreen?) -> NSRect {
        guard let screen else {
            return NSRect(x: 240, y: 80, width: 800, height: 220)
        }
        let sf = screen.frame
        let vf = screen.visibleFrame
        let width = min(sf.width * 0.60, 1100.0)
        let height: CGFloat = 220.0
        let x = vf.midX - width / 2.0
        let y = max(vf.minY + 12, sf.minY + sf.height * 0.08)
        return clampedFrame(NSRect(x: x, y: y, width: width, height: height), inside: screen)
    }

    /// Expands the subtitle bar upward (keeping `minY` anchored) for comfortable history scrolling.
    static func expandedSubtitleFrame(from frame: NSRect, inside screen: NSScreen?) -> NSRect {
        let targetHeight = min(340.0, (screen?.frame.height ?? 900.0) * 0.45)
        guard frame.height < targetHeight else { return frame }
        var next = NSRect(x: frame.minX, y: frame.minY, width: frame.width, height: targetHeight)
        if let screen {
            next = clampedFrame(next, inside: screen)
        }
        return next
    }

    static func clampedFrame(_ rect: NSRect, inside screen: NSScreen) -> NSRect {
        clampedFrame(rect, inside: screen.frame)
    }

    @MainActor
    static func subtitleControlFrames(
        for content: NSRect, inside visibleFrame: NSRect, showsHandle: Bool
    ) -> (handle: NSRect, toolbar: NSRect) {
        let bounds = visibleFrame.insetBy(dx: 6, dy: 6)
        let grip = SubtitleDragHandle.size
        let handle = NSRect(
            x: min(max(content.minX, bounds.minX), bounds.maxX - grip.width),
            y: min(max(content.maxY - 5, bounds.minY), bounds.maxY - grip.height),
            width: grip.width, height: grip.height
        )

        let size = SubtitleHoverToolbar.size
        let leftLimit = showsHandle ? handle.maxX + 4 : bounds.minX
        let x = min(max(content.maxX - size.width, leftLimit), bounds.maxX - size.width)
        let below = content.minY - size.height
        let overlapsHandle = showsHandle && x < leftLimit
        let above = overlapsHandle ? handle.maxY + 4 : max(content.maxY, bounds.minY)
        let useBelow = below >= bounds.minY && (overlapsHandle || above + size.height > bounds.maxY)
        let toolbar = NSRect(
            x: x, y: useBelow ? below : min(above, bounds.maxY - size.height),
            width: size.width, height: size.height
        )
        return (handle, toolbar)
    }

    static func resizedSubtitleFrame(
        from frame: NSRect,
        delta: CGSize,
        heightOnly: Bool = false,
        inside screenFrame: NSRect? = nil
    ) -> NSRect {
        let maxHeight = (screenFrame?.height ?? 900) * 0.50
        var height = min(max(104, frame.height - delta.height), maxHeight)
        if heightOnly {
            if let screenFrame {
                height = min(height, max(104, frame.maxY - screenFrame.minY - 8))
            }
            return NSRect(x: frame.minX, y: frame.maxY - height, width: frame.width, height: height)
        }

        let maxWidth = (screenFrame?.width ?? 1440) * 0.92
        let width = min(max(360, frame.width + delta.width), maxWidth)
        let resized = NSRect(x: frame.minX, y: frame.maxY - height, width: width, height: height)
        return screenFrame.map { clampedFrame(resized, inside: $0) } ?? resized
    }

    private static func clampedFrame(_ rect: NSRect, inside sf: NSRect) -> NSRect {
        let w = min(max(360, rect.width), sf.width * 0.94)
        let h = min(max(104, rect.height), sf.height * 0.55)
        let x = min(max(sf.minX + 8, rect.origin.x), sf.maxX - w - 8)
        let y = min(max(sf.minY + 8, rect.origin.y), sf.maxY - h - 8)
        return NSRect(x: x, y: y, width: w, height: h)
    }
}

/// Screen-coordinate drag and resize session state to eliminate SwiftUI feedback jitter.
@MainActor
final class OverlayDragResizeHandler {
    private var dragStartMouse: NSPoint?
    private var dragStartFrame: NSRect?
    private var resizeStartMouse: NSPoint?
    private var resizeStartFrame: NSRect?

    var isActive: Bool {
        dragStartMouse != nil || resizeStartMouse != nil
    }

    func beginDrag(panel: NSPanel?) {
        guard !isActive, let panel else { return }
        dragStartMouse = NSEvent.mouseLocation
        dragStartFrame = panel.frame
    }

    func updateDrag(to mouseLocation: NSPoint, panel: NSPanel?, fixedScreen: NSScreen?) {
        guard let startMouse = dragStartMouse,
              let startFrame = dragStartFrame,
              let panel else { return }
        var next = startFrame
        next.origin.x += mouseLocation.x - startMouse.x
        next.origin.y += mouseLocation.y - startMouse.y
        if let screen = fixedScreen ?? NSScreen.screens.first(where: { $0.frame.contains(mouseLocation) }) ?? panel.screen {
            next = OverlayLayoutMath.clampedFrame(next, inside: screen)
        }
        panel.setFrame(next, display: true)
    }

    func endDrag(persist: () -> Void) {
        guard dragStartFrame != nil else { return }
        dragStartMouse = nil
        dragStartFrame = nil
        persist()
    }

    func beginResize(panel: NSPanel?) {
        guard !isActive, let panel else { return }
        resizeStartMouse = NSEvent.mouseLocation
        resizeStartFrame = panel.frame
    }

    func updateResize(to mouseLocation: NSPoint, panel: NSPanel?, screen: NSScreen?, heightOnly: Bool = false) {
        guard let startMouse = resizeStartMouse,
              let startFrame = resizeStartFrame,
              let panel else { return }
        let delta = CGSize(width: mouseLocation.x - startMouse.x, height: mouseLocation.y - startMouse.y)
        let next = OverlayLayoutMath.resizedSubtitleFrame(
            from: startFrame,
            delta: delta,
            heightOnly: heightOnly,
            inside: screen?.frame
        )
        panel.setFrame(next, display: true)
    }

    func endResize(persist: () -> Void) {
        guard resizeStartFrame != nil else { return }
        resizeStartMouse = nil
        resizeStartFrame = nil
        persist()
    }

    func cancel() {
        dragStartMouse = nil
        dragStartFrame = nil
        resizeStartMouse = nil
        resizeStartFrame = nil
    }
}
