import AppKit
import SwiftUI

struct MenuBarOutline: NSViewRepresentable {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let isTranslating: Bool

    func makeNSView(context: Context) -> Attachment {
        Attachment()
    }

    func updateNSView(_ view: Attachment, context: Context) {
        view.tintOpacity = isTranslating && !reduceTransparency ? 0.42 : 0.66
    }

    static func dismantleNSView(_ view: Attachment, coordinator: Void) {
        view.detach()
    }

    final class Attachment: NSView {
        private weak var popup: NSWindow?
        private var outline: OutlinePanel?
        private var layoutPending = false

        var tintOpacity: CGFloat = 0.66 {
            didSet { outline?.ink.tintOpacity = tintOpacity }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard let window, String(describing: type(of: window)).contains("MenuBarExtraWindow") else { return }
            popup = window

            let center = NotificationCenter.default
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResizeNotification,
                         NSWindow.didChangeOcclusionStateNotification] {
                center.addObserver(self, selector: #selector(popupChanged(_:)), name: name, object: window)
            }
            center.addObserver(self, selector: #selector(popupWillClose(_:)), name: NSWindow.willCloseNotification, object: window)
            scheduleLayout()
        }

        func detach() {
            NotificationCenter.default.removeObserver(self)
            removeOutline()
            popup = nil
        }

        @objc private func popupChanged(_ notification: Notification) {
            scheduleLayout()
        }

        @objc private func popupWillClose(_ notification: Notification) {
            removeOutline()
        }

        private func scheduleLayout() {
            guard !layoutPending else { return }
            layoutPending = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.layoutPending = false
                self.layoutOutline()
            }
        }

        private func layoutOutline() {
            guard let popup, popup.isVisible else {
                removeOutline()
                return
            }

            let outline = outline ?? OutlinePanel(frame: popup.frame)
            outline.appearance = popup.effectiveAppearance
            outline.ink.tintOpacity = tintOpacity
            if outline.frame != popup.frame { outline.setFrame(popup.frame, display: true) }
            if outline.parent !== popup { popup.addChildWindow(outline, ordered: .above) }
            self.outline = outline
        }

        private func removeOutline() {
            guard let outline else { return }
            outline.parent?.removeChildWindow(outline)
            outline.orderOut(nil)
            self.outline = nil
        }
    }
}

// The system draws its rim above the content, so the tint needs to sit above the popover.
private final class OutlinePanel: NSPanel {
    let ink = OutlineInk()

    init(frame: CGRect) {
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        contentView = ink
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class OutlineInk: NSView {
    var tintOpacity: CGFloat = 0.66 {
        didSet { if tintOpacity != oldValue { needsDisplay = true } }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let pixel = 1 / (window?.backingScaleFactor ?? 2)
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: pixel / 2, dy: pixel / 2), xRadius: 15, yRadius: 15)
        path.lineWidth = pixel * 1.4
        NSColor(EchoPanelPalette.rimTint).withAlphaComponent(tintOpacity).setStroke()
        path.stroke()
    }
}
