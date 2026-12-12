import AppKit
import Carbon
import SwiftUI

@MainActor
final class QuickTranslationController: NSObject, NSWindowDelegate {
    static let shared = QuickTranslationController()

    var openSettings: ((SettingsSection) -> Void)?

    private static let preferredWidth: CGFloat = 620
    private static let collapsedHeight: CGFloat = 56
    private static let maximumHeight: CGFloat = 404
    private let model = QuickTranslationModel()
    private var measuredHeight = collapsedHeight
    private lazy var panel: QuickTranslationPanel = {
        let panel = QuickTranslationPanel(size: NSSize(width: Self.preferredWidth, height: Self.collapsedHeight))
        let content = NSHostingView(rootView: QuickTranslationView(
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
            },
            onWindowMoved: { [weak self] window in self?.rememberPosition(of: window) }
        ))
        content.sizingOptions = []
        panel.contentView = content
        panel.delegate = self
        panel.onEscape = { [weak self] in self?.dismiss() }
        panel.onConfirm = { [weak self] in self?.confirm() }
        panel.onTranslate = { [weak self] in self?.model.retranslate() }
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

    private override init() {}

    func toggle() {
        if panel.isVisible { dismiss() }
        else { show() }
    }

    func show() {
        let isOpening = !panel.isVisible
        model.prepareToShow()
        if isOpening {
            let position = QuickTranslationWindowPosition.load()
            let pointerScreen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
            let savedScreen = position.flatMap { position in NSScreen.screens.first { $0.displayID == position.displayID } }
            let screen = pointerScreen ?? savedScreen ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                let width = min(Self.preferredWidth, visible.width - 40)
                let desired = model.hasDraft ? measuredHeight : Self.collapsedHeight
                let height = min(desired, visible.height - 40)
                let topInset = min(visible.height / 4, visible.height - height - 16)
                let size = CGSize(width: width, height: height)
                let origin: CGPoint
                if let position {
                    origin = position.origin(visibleFrame: visible, windowSize: size)
                } else {
                    origin = CGPoint(x: visible.midX - width / 2, y: visible.maxY - topInset - height)
                }
                panel.setFrame(NSRect(origin: origin, size: size), display: true)
            } else {
                panel.center()
            }
        }
        panel.orderFrontRegardless()
        panel.makeKey()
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

    func windowDidResignKey(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, panel.isVisible, !panel.isKeyWindow else { return }
            dismiss()
        }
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
        let available = visible.map { max($0.height - 24, 44) } ?? Self.maximumHeight
        let height = min(measuredHeight, available)
        var top = frame.maxY
        if let visible { top = min(max(top, visible.minY + height + 12), visible.maxY - 12) }
        guard abs(frame.height - height) >= 1 || abs(frame.maxY - top) >= 1 else { return }
        frame.origin.y = top - height
        frame.size.height = height
        panel.setFrame(frame, display: true)
    }
}

private final class QuickTranslationPanel: NSPanel {
    var onEscape: (() -> Void)?
    var onConfirm: (() -> Void)?
    var onTranslate: (() -> Void)?
    var onCopy: (() -> Void)?
    var onDeleteImage: (() -> Bool)?
    var onUndoClear: (() -> Bool)?
    var onPasteWithoutEditor: (() -> Bool)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "Echo快译"
        setAccessibilityLabel("Echo快译")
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

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, (firstResponder as? NSTextInputClient)?.hasMarkedText() != true {
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            switch (Int(event.keyCode), modifiers) {
            case (kVK_Escape, []):
                onEscape?()
                return
            case (kVK_Return, []), (kVK_ANSI_KeypadEnter, []):
                if !event.isARepeat { onConfirm?() }
                return
            case (kVK_Return, .shift), (kVK_ANSI_KeypadEnter, .shift):
                if let editor = firstResponder as? NSTextView, editor.isEditable {
                    editor.insertNewline(nil)
                    return
                }
            case (kVK_Return, .command), (kVK_ANSI_KeypadEnter, .command):
                onTranslate?()
                return
            case (kVK_ANSI_C, [.command, .shift]):
                onCopy?()
                return
            case (kVK_Delete, []), (kVK_ForwardDelete, []):
                if onDeleteImage?() == true { return }
            case (kVK_ANSI_Z, .command):
                if onUndoClear?() == true { return }
            case (kVK_ANSI_V, .command):
                if onPasteWithoutEditor?() == true { return }
            default:
                break
            }
        }
        super.sendEvent(event)
    }
}
