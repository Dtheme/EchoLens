import AppKit
import Carbon
import SwiftUI

@MainActor
final class QuickTranslationController {
    static let shared = QuickTranslationController()

    var openSettings: ((SettingsSection) -> Void)?

    private static let preferredWidth: CGFloat = 620
    private static let collapsedHeight: CGFloat = 56
    private static let maximumHeight: CGFloat = 404
    private let model = QuickTranslationModel()
    private var measuredHeight = collapsedHeight
    private lazy var panel: QuickTranslationPanel = {
        let panel = QuickTranslationPanel(size: NSSize(width: Self.preferredWidth, height: Self.collapsedHeight))
        let content = OverlayHostingView(rootView: QuickTranslationView(
            model: model,
            onClose: { [weak self] in self?.dismiss() },
            onOpenSettings: { [weak self] in
                guard let self, let openSettings, let destination = model.configurationDestination else { return }
                dismiss()
                if destination == .cloud { AppState.shared.openQuickTranslationCloudSetup() }
                openSettings(destination == .languagePacks ? .language : .translation)
            },
            onHeightChange: { [weak self] height in
                self?.resize(to: height)
            }
        ))
        content.sizingOptions = []
        panel.contentView = content
        panel.onMove = { [weak self] window in self?.rememberPosition(of: window) }
        panel.onOutsideInteraction = { [weak self] in self?.dismiss() }
        panel.onEscape = { [weak self] in self?.dismiss() }
        panel.onConfirm = { [weak self] in self?.confirm() }
        panel.onTranslate = { [weak self] in self?.model.retranslate() }
        panel.onSelectResult = { [weak self] in self?.model.selectResult() ?? false }
        panel.onCopy = { [weak self] in _ = self?.model.copyResult() }
        panel.onDeleteImage = { [weak self] in
            guard let self, model.image != nil else { return false }
            model.clear()
            return true
        }
        panel.onUndoClear = { [weak self] in self?.model.undoClear() ?? false }
        panel.onPasteWithoutEditor = { [weak self] in
            guard let self, model.image != nil else { return false }
            model.didPasteClipboard()
            return true
        }
        return panel
    }()

    private init() {}

    func toggle() {
        if !NSApp.isHidden, panel.isVisible, panel.isKeyWindow, panel.isOnActiveSpace,
           panel.occlusionState.contains(.visible),
           NSScreen.invocationScreen?.visibleFrame.contains(panel.frame) == true {
            dismiss()
        } else {
            show()
        }
    }

    func show() {
        let screen = NSScreen.invocationScreen
        if dismissMenuBarPopover() {
            DispatchQueue.main.async { self.present(on: screen) }
        } else {
            present(on: screen)
        }
    }

    private func present(on screen: NSScreen?) {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        let isOpening = !panel.isVisible
        model.prepareToShow()
        if !isOpening && !panel.isOnActiveSpace { panel.orderOut(nil) }
        if let visible = screen?.visibleFrame, !visible.isEmpty {
            let position = QuickTranslationWindowPosition.load()
            let desired = !isOpening || model.hasDraft ? measuredHeight : Self.collapsedHeight
            let size = CGSize(width: min(Self.preferredWidth, max(1, visible.width - 40)),
                              height: min(desired, max(1, visible.height - 40)))
            let topInset = min(visible.height / 4, visible.height - size.height - 16)
            let origin = position?.origin(visibleFrame: visible, windowSize: size)
                ?? CGPoint(x: visible.midX - size.width / 2, y: visible.maxY - topInset - size.height)
            let frame = CGRect(origin: origin, size: size)
            if frame != panel.frame { panel.setFrame(frame, display: true) }
        } else if isOpening {
            panel.center()
        }
        panel.present()
        if isOpening {
            Task { @MainActor [weak self] in
                guard let self, panel.isVisible else { return }
                model.loadClipboardIfEmpty()
            }
        }
    }

    func setDraftRetention(_ retention: QuickTranslationDraftRetention) {
        model.setDraftRetention(retention)
    }

    private func rememberPosition(of window: NSWindow) {
        guard window.isVisible, let screen = window.screen, let displayID = screen.displayID else { return }
        QuickTranslationWindowPosition(windowFrame: window.frame, visibleFrame: screen.visibleFrame, displayID: displayID)?.save()
    }

    private func confirm() {
        if model.result == nil {
            model.translate()
        } else if model.copyResult() {
            dismiss()
        }
    }

    private func dismiss() {
        guard panel.isVisible else { return }
        model.didHide()
        panel.orderOut(nil)
    }

    private func resize(to contentHeight: CGFloat) {
        guard contentHeight.isFinite, contentHeight > 0 else { return }
        measuredHeight = min(ceil(contentHeight), Self.maximumHeight)
        guard panel.isVisible else { return }
        var frame = panel.frame
        let visible = panel.screen?.visibleFrame
        let available = visible?.height ?? Self.maximumHeight
        let height = min(measuredHeight, available)
        var top = frame.maxY
        if let visible { top = min(max(top, visible.minY + height), visible.maxY) }
        guard abs(frame.height - height) >= 1 || abs(frame.maxY - top) >= 1 else { return }
        frame.origin.y = top - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
    }
}

@MainActor
struct TranslationWindowDrag {
    private let pointer: CGPoint
    private let topLeft: CGPoint

    init(window: NSWindow, event: NSEvent) {
        pointer = window.convertPoint(toScreen: event.locationInWindow)
        topLeft = CGPoint(x: window.frame.minX, y: window.frame.maxY)
    }

    func passedThreshold(in window: NSWindow, event: NSEvent) -> Bool {
        let point = window.convertPoint(toScreen: event.locationInWindow)
        return hypot(point.x - pointer.x, point.y - pointer.y) >= 3
    }

    func move(_ window: NSWindow, event: NSEvent) {
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let size = window.frame.size
        var x = topLeft.x + point.x - pointer.x
        var y = topLeft.y + point.y - pointer.y - size.height
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? window.screen ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            x = max(visible.minX, min(x, visible.maxX - size.width))
            y = max(visible.minY, min(y, visible.maxY - size.height))
        }
        let origin = CGPoint(x: x, y: y)
        if origin != window.frame.origin { window.setFrameOrigin(origin) }
    }
}

class TranslationPanel: NSPanel {
    var onOutsideInteraction: (() -> Void)?
    var onEscape: (() -> Void)?
    var onConfirm: (() -> Void)?
    private var localClick: Any?
    private var globalClick: Any?
    private var ignoreClicksThrough: TimeInterval = -.infinity

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(size: NSSize, title: String) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.title = title
        setAccessibilityLabel(title)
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

    // Menus and text input can temporarily take key status from a nonactivating panel.
    func present() {
        ignoreClicksThrough = ProcessInfo.processInfo.systemUptime
        orderFrontRegardless()
        makeKey()
        guard localClick == nil else { return }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localClick = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            self?.handleClick(event)
            return event
        }
        globalClick = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] event in
            self?.handleClick(event)
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(applicationActivated), name: NSWorkspace.didActivateApplicationNotification, object: nil
        )
    }

    override func orderOut(_ sender: Any?) {
        if let localClick { NSEvent.removeMonitor(localClick) }
        if let globalClick { NSEvent.removeMonitor(globalClick) }
        localClick = nil
        globalClick = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self, name: NSWorkspace.didActivateApplicationNotification, object: nil)
        super.orderOut(sender)
    }

    func showDirectionMenu(_ menu: NSMenu, at point: NSPoint) {
        // A menu can consume a click outside our frame before the monitor delivers its copy.
        ignoreClicksThrough = .infinity
        defer { ignoreClicksThrough = ProcessInfo.processInfo.systemUptime }
        menu.popUp(positioning: nil, at: point, in: nil)
    }

    func handleClick(_ event: NSEvent) {
        guard event.timestamp > ignoreClicksThrough else { return }
        if let window = event.window {
            guard window !== self, window.parent !== self, window.level != .popUpMenu else { return }
        } else if frame.contains(event.locationInWindow) {
            return
        }
        onOutsideInteraction?()
    }

    @objc private func applicationActivated(_ notification: Notification) {
        // Keep Command-Tab dismissal without treating a menu returning focus as an app switch.
        guard NSEvent.modifierFlags.contains(.command),
              let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.activationPolicy == .regular, app != .current else { return }
        onOutsideInteraction?()
    }
}

final class QuickTranslationPanel: TranslationPanel {
    var onMove: ((NSWindow) -> Void)?
    var onTranslate: (() -> Void)?
    var onSelectResult: (() -> Bool)?
    var onCopy: (() -> Void)?
    var onDeleteImage: (() -> Bool)?
    var onUndoClear: (() -> Bool)?
    var onPasteWithoutEditor: (() -> Bool)?

    init(size: NSSize) {
        super.init(size: size, title: L10n.tr("Echo快译"))
        collectionBehavior.insert(.canJoinAllApplications)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), handleShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            let moved = trackWindowDrag(from: event) { dequeue in
                nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture,
                          inMode: .eventTracking, dequeue: dequeue)
            }
            if moved { return }
        }
        if handleShortcut(event) { return }
        super.sendEvent(event)
    }

    func trackWindowDrag(from down: NSEvent, next: (_ dequeue: Bool) -> NSEvent?) -> Bool {
        guard down.clickCount <= 1, down.modifierFlags.intersection([.shift, .option, .control]).isEmpty else { return false }
        let drag = TranslationWindowDrag(window: self, event: down)
        // Leave mouseUp queued for the original text view or button when this is just a click.
        while next(false)?.type == .leftMouseDragged, let event = next(true) {
            guard drag.passedThreshold(in: self, event: event) else { continue }
            NSCursor.closedHand.push()
            defer { NSCursor.pop() }
            drag.move(self, event: event)
            while let event = next(true), event.type == .leftMouseDragged {
                drag.move(self, event: event)
            }
            onMove?(self)
            return true
        }
        return false
    }

    func handleShortcut(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, (firstResponder as? NSTextInputClient)?.hasMarkedText() != true else {
            return false
        }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let action: (() -> Void)?
        switch (Int(event.keyCode), modifiers) {
        case (kVK_Escape, []): action = onEscape
        case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []): action = onConfirm
        case (kVK_Return, .shift), (kVK_ANSI_KeypadEnter, .shift):
            guard let editor = firstResponder as? NSTextView, editor.isEditable else { return false }
            editor.insertNewline(nil)
            return true
        case (kVK_Return, .command), (kVK_ANSI_KeypadEnter, .command): action = onTranslate
        case (kVK_UpArrow, []), (kVK_DownArrow, []):
            if let editor = firstResponder as? NSTextView, editor.isEditable,
               editor.frame.height > QuickTranslationInput.minimumHeight || editor.string.contains(where: \.isNewline) {
                let edge = Int(event.keyCode) == kVK_UpArrow ? 0 : editor.string.utf16.count
                guard editor.selectedRange() == NSRange(location: edge, length: 0) else { return false }
            }
            return event.isARepeat || onSelectResult?() == true
        case (kVK_ANSI_C, [.command, .shift]): action = onCopy
        case (kVK_Delete, []), (kVK_ForwardDelete, []): return onDeleteImage?() == true
        case (kVK_ANSI_Z, .command): return onUndoClear?() == true
        case (kVK_ANSI_V, .command):
            if let editor = firstResponder as? NSTextView, editor.isEditable {
                editor.paste(nil)
                return true
            }
            return onPasteWithoutEditor?() == true
        default: return false
        }
        guard let action else { return false }
        if !event.isARepeat { action() }
        return true
    }
}
