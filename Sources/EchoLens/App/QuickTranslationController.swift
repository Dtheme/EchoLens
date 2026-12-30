import AppKit
import Carbon
import SwiftUI

@MainActor
final class QuickTranslationController {
    static let shared = QuickTranslationController(state: .shared, actions: QuickActionsModel())

    var openSettings: ((SettingsSection) -> Void)?
    var openWorkspace: ((String) -> Void)?
    var openBrowser: (URL) -> Bool = { NSWorkspace.shared.open($0) }

    private static let preferredWidth: CGFloat = 620
    private static let collapsedHeight: CGFloat = 56
    private static let maximumHeight: CGFloat = 404
    private let state: AppState
    private let model: QuickTranslationModel
    private let actions: QuickActionsModel
    private var clipboardTask: Task<Void, Never>?
    private var measuredHeight = collapsedHeight
    private lazy var panel: QuickTranslationPanel = {
        let panel = QuickTranslationPanel(size: NSSize(width: Self.preferredWidth, height: Self.collapsedHeight))
        let content = OverlayHostingView(rootView: QuickTranslationView(
            model: model,
            onClose: { [weak self] in self?.dismiss() },
            onOpenSettings: { [weak self] in
                guard let self, let openSettings else { return }
                if actions.isActive {
                    dismiss()
                    state.pluginSettingsID = state.quickActionPlugins.installed.first(where: \.usesSearchFolders)?.id
                    openSettings(.plugins)
                    return
                }
                guard let destination = model.configurationDestination else { return }
                dismiss()
                if destination == .cloud { state.openQuickTranslationCloudSetup() }
                openSettings(destination == .languagePacks ? .language : .translation)
            },
            onHeightChange: { [weak self] height in
                self?.resize(to: height)
            },
            actions: actions,
            onSearch: { [weak self] in self?.beginSearch(.button) },
            onReturn: { [weak self] in self?.returnToTranslation(original: $0) },
            onPerform: { [weak self] in self?.perform($0) }
        ))
        content.sizingOptions = []
        panel.contentView = content
        panel.onMove = { [weak self] window in self?.rememberPosition(of: window) }
        panel.onOutsideInteraction = { [weak self] in self?.dismiss() }
        panel.onEscape = { [weak self] in self?.dismiss() }
        panel.onConfirm = { [weak self] in self?.confirm() }
        panel.actions = actions
        panel.onSlash = { [weak self] untouched in
            guard let self, untouched || (model.input.isEmpty && model.image == nil) else { return false }
            beginSearch(.slash)
            return actions.isActive
        }
        panel.onEndSearch = { [weak self] in self?.returnToTranslation() }
        panel.onPerform = { [weak self] in self?.perform($0) }
        panel.onTranslate = { [weak self] in self?.model.retranslate() }
        panel.onSelectResult = { [weak self] in self?.model.selectResult() ?? false }
        panel.onCopy = { [weak self] in
            guard let self else { return }
            model.copyResult(model.selectedRow)
        }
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

    init(state: AppState, actions: QuickActionsModel) {
        self.state = state
        self.model = QuickTranslationModel(state: state)
        self.actions = actions
    }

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
        let startSearch = isOpening && state.quickTranslationStartMode == .search
        model.prepareToShow(allowRetry: !startSearch && !actions.isActive)
        if isOpening { panel.untouched = true }
        if startSearch { beginSearch(.preference) }
        if !isOpening && !panel.isOnActiveSpace { panel.orderOut(nil) }
        if let visible = screen?.visibleFrame, !visible.isEmpty {
            let position = QuickTranslationWindowPosition.load()
            let desired = !isOpening || model.hasDraft || actions.isActive ? measuredHeight : Self.collapsedHeight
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
        if isOpening && !startSearch && !actions.isActive {
            clipboardTask = Task { @MainActor [weak self] in
                guard let self, !Task.isCancelled, panel.isVisible, !actions.isActive else { return }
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
        if model.selectedRow == .translation, model.result == nil {
            model.translate()
        } else if model.copyResult(model.selectedRow) {
            dismiss()
        }
    }

    private func beginSearch(_ origin: QuickActionsModel.Origin) {
        guard !actions.isActive, panel.resignEditorForModeChange() else { return }
        clipboardTask?.cancel()
        model.stop()
        actions.begin(origin)
    }

    private func returnToTranslation(original: String? = nil) {
        guard panel.resignEditorForModeChange() else { return }
        actions.end()
        model.returnFromSearch(original: original)
    }

    private func perform(_ operation: QuickActionsModel.Operation) {
        guard let (action, token) = actions.confirm(operation) else { return }
        switch action {
        case .command(let command):
            switch command {
            case .shot:
                dismiss()
                RegionCaptureController.shared.startCapture()
            case .doc: showWindow(WindowID.documentTranslation, token: token)
            case .history: showWindow(WindowID.history, token: token)
            case .check: showWindow(WindowID.readiness, token: token)
            case .settings: showWindow(WindowID.settings, token: token)
            }
        case .plugin(let manifest):
            actions.completeCommand(manifest)
        case .browser(let link):
            complete(token, error: openBrowser(link.url) ? nil : L10n.tr("无法在默认浏览器中打开链接"))
        case .value(let value):
            let copied = QuickTranslationClipboard.copyGeneratedText(value.text)
            complete(token, error: copied ? nil : L10n.tr("未能写入剪贴板，请再试一次"))
        case .local(let item):
            let excluded = state.excludedSearchFolders
            Task { [weak self] in
                let allowed = await item.isAllowed(excluding: excluded)
                guard let self, actions.isCurrentExecution(token) else { return }
                guard allowed, actions.selectedID == item.id else {
                    complete(token, error: L10n.tr("无法打开该应用或文件"))
                    return
                }
                await perform(operation, on: item, token: token)
            }
        }
    }

    private func perform(_ operation: QuickActionsModel.Operation, on item: QuickLocalItem, token: Int) async {
        let failure = L10n.tr("无法打开该应用或文件")
        if item.isApplication {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = false
            do {
                let app = try await NSWorkspace.shared.openApplication(at: item.url, configuration: configuration)
                guard actions.finish(token: token) else { return }
                dismiss()
                if !app.isActive {
                    NSApp.yieldActivation(to: app)
                    app.activate()
                }
            } catch {
                complete(token, error: failure)
            }
            return
        }
        switch operation {
        case .activate:
            complete(token, error: NSWorkspace.shared.open(item.url) ? nil : failure)
        case .reveal:
            NSWorkspace.shared.activateFileViewerSelecting([item.url])
            complete(token)
        case .enqueue:
            showWindow(WindowID.documentTranslation, token: token, file: item.url)
        }
    }

    private func showWindow(_ id: String, token: Int, file: URL? = nil) {
        guard let openWorkspace else {
            complete(token, error: L10n.tr("该操作暂不可用"))
            return
        }
        if let file { state.pendingDocumentImports.append(file) }
        dismiss()
        openWorkspace(id)
    }

    private func complete(_ token: Int, error: String? = nil) {
        if actions.finish(token: token, error: error) { dismiss() }
    }

    private func dismiss() {
        guard panel.isVisible else { return }
        clipboardTask?.cancel()
        actions.end()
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
    var actions: QuickActionsModel?
    weak var sourceEditor: QuickTranslationInput.Editor?
    weak var searchEditor: QuickTranslationInput.Editor?
    private var suppressDeleteRepeat = false
    var untouched = true
    var onSlash: ((Bool) -> Bool)?
    var onEndSearch: (() -> Void)?
    var onPerform: ((QuickActionsModel.Operation) -> Void)?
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

    func resignEditorForModeChange() -> Bool {
        guard let editor = firstResponder as? NSTextView else { return true }
        return !editor.hasMarkedText() && makeFirstResponder(nil)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), handleShortcut(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        // The next keystroke can arrive before SwiftUI's deferred focus request in either direction.
        if event.type == .keyDown, let actions,
           firstResponder == nil || firstResponder === self || firstResponder === (actions.isActive ? sourceEditor : searchEditor) {
            contentView?.layoutSubtreeIfNeeded()
            if let editor = actions.isActive ? searchEditor : sourceEditor,
               editor.window === self, !editor.isHiddenOrHasHiddenAncestor {
                makeFirstResponder(editor)
            }
        }
        if event.type == .leftMouseDown {
            untouched = false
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
        if !event.isARepeat { suppressDeleteRepeat = false }
        if suppressDeleteRepeat, Int(event.keyCode) == kVK_Delete { return true }
        if let actions, actions.isActive {
            return handleSearchKey(event, modifiers, actions)
        }
        let initial = untouched
        untouched = false
        if modifiers.subtracting(.shift).isEmpty, event.characters == "/", !event.isARepeat,
           onSlash?(initial) == true { return true }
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
               (editor as? QuickTranslationInput.Editor)?.wrapsText == true || editor.string.contains(where: \.isNewline) {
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

    private func handleSearchKey(_ event: NSEvent, _ modifiers: NSEvent.ModifierFlags,
                                 _ actions: QuickActionsModel) -> Bool {
        switch (Int(event.keyCode), modifiers) {
        case (kVK_Escape, []):
            if !event.isARepeat { onEndSearch?() }
        case (kVK_Delete, []) where actions.query.isEmpty:
            if !event.isARepeat {
                suppressDeleteRepeat = true
                onEndSearch?()
            }
        case (kVK_UpArrow, []): actions.move(by: -1)
        case (kVK_DownArrow, []): actions.move(by: 1)
        case (kVK_Return, _), (kVK_ANSI_KeypadEnter, _):
            if !event.isARepeat {
                if modifiers.isEmpty { onPerform?(.activate) }
                if modifiers == .option { onPerform?(.enqueue) }
            }
        case (kVK_ANSI_R, .command):
            if !event.isARepeat { onPerform?(.reveal) }
        case (kVK_ANSI_C, [.command, .shift]): break
        case (kVK_ANSI_V, .command):
            if let editor = firstResponder as? QuickTranslationInput.Editor, editor.isSearch {
                editor.paste(nil)
            } else if let text = NSPasteboard.general.string(forType: .string) {
                actions.edit(actions.query + text.components(separatedBy: .newlines).joined(separator: " "), composing: false)
            }
        default: return false
        }
        return true
    }
}
