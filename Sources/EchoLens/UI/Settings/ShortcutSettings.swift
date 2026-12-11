import AppKit
import Carbon
import SwiftUI

struct ShortcutSettings: View {
    private typealias Action = HotkeyManager.Action

    @MainActor
    private struct Draft {
        let action: Action
        var shortcut: QuickTranslationShortcut?
        var restoresDefault = false
        var heldModifiers = ""
        var issue: String?

        var display: String? {
            if !heldModifiers.isEmpty { return heldModifiers }
            return shortcut?.display
        }
    }

    @State private var hotkeys = HotkeyManager.shared
    @State private var draft: Draft?
    @State private var savedIssues: [Action: String] = [:]
    @State private var recorderToken: UUID?
    @State private var localMonitor: Any?
    @State private var editorAnchor: ShortcutEditorFocus.Anchor?
    @State private var usesColumns = false

    var body: some View {
        SettingsGroup("快捷键") {
            let layout = usesColumns
                ? AnyLayout(HStackLayout(alignment: .top, spacing: 22))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            layout {
                shortcutGroup("实时翻译", actions: [
                    .startStopTranslation, .adjustSubtitleLayout, .cycleDisplayMode, .toggleSubtitleHistory
                ])
                shortcutGroup("翻译工具", actions: [
                    .quickTranslation, .regionQuickTranslation, .documentTranslation, .translationHistory
                ])
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Bool.self, of: { $0.size.width >= 530 }) { usesColumns = $0 }
        }
        .onDisappear { finishEditing(save: true) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification),
                   perform: finishWhenWindowLosesFocus)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification),
                   perform: finishWhenWindowLosesFocus)
    }

    private func shortcutGroup(_ title: String, actions: [Action]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 3)

            ForEach(actions, content: row)
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func row(for action: Action) -> some View {
        let editing = draft?.action == action
        let issue = editing ? draft?.issue : savedIssues[action] ?? hotkeys.registrationIssue(for: action)
        let keyText = (editing ? draft?.display : nil) ?? hotkeys.shortcut(for: action).display

        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .top, spacing: 10) {
                Text(action.title)
                    .font(.system(size: 13))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 34, alignment: .leading)

                Spacer(minLength: 0)

                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 6) {
                        if !editing && action == .quickTranslation {
                            Button(hotkeys.quickTranslationEnabled ? "停用" : "启用") {
                                savedIssues[action] = hotkeys.setQuickTranslationEnabled(!hotkeys.quickTranslationEnabled)
                            }
                            .buttonStyle(EchoButtonStyle(.quiet))
                            .accessibilityLabel(hotkeys.quickTranslationEnabled ? "停用 Echo快译快捷键" : "启用 Echo快译快捷键")
                        }

                        Button { startEditing(action) } label: {
                            Text(keyText)
                                .monospaced()
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(minWidth: 68)
                        }
                        .buttonStyle(EchoButtonStyle(editing ? .selected : .filled))
                        .accessibilityLabel("编辑\(action.title)快捷键")
                        .accessibilityValue(keyText)
                        .accessibilityHint("输入一个或两个修饰键和一个普通键，离开输入框时保存。")
                    }
                    .frame(minHeight: 34)

                    if editing {
                        HStack(spacing: 6) {
                            Button("取消") { finishEditing(save: false) }
                                .buttonStyle(EchoButtonStyle(.quiet))
                            Button("恢复默认") {
                                preview(action.defaultShortcut, restoringDefault: true)
                                editorAnchor?.focus()
                            }
                            .buttonStyle(EchoButtonStyle(.quiet))
                        }
                    }
                }
                .controlSize(.small)
                .background {
                    ShortcutEditorFocus(editing: editing) { anchor in
                        beginRecording(action, in: anchor)
                    } onBlur: { anchor in
                        if editorAnchor === anchor { finishEditing(save: true) }
                    }
                }
            }

            if let issue {
                Text(issue)
                    .font(.caption)
                    .foregroundStyle(Color(nsColor: .systemRed))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(action.detail)
    }

    private func startEditing(_ action: Action) {
        if draft?.action == action {
            editorAnchor?.focus()
            return
        }
        finishEditing(save: true)
        savedIssues[action] = nil
        draft = Draft(action: action)
    }

    private func beginRecording(_ action: Action, in anchor: ShortcutEditorFocus.Anchor) {
        guard draft?.action == action, localMonitor == nil else { return }
        editorAnchor = anchor
        recorderToken = hotkeys.beginShortcutRecording(when: { [weak anchor] in
            guard let anchor, let window = anchor.window else { return false }
            return NSApp.isActive && NSApp.keyWindow === window && window.firstResponder === anchor
        }, record: { preview($0) })

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown]) { [weak anchor] event in
            let handled = MainActor.assumeIsolated {
                guard let anchor, let window = anchor.window else { return false }
                if event.type == .leftMouseDown {
                    if !anchor.contains(event) { finishEditing(save: true) }
                    return false
                }
                guard (event.window ?? NSApp.keyWindow ?? NSApp.mainWindow) === window,
                      window.firstResponder === anchor else { return false }
                return handleKey(event)
            }
            return handled ? nil : event
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let shortcut = QuickTranslationShortcut(event: event)
        if event.type == .flagsChanged {
            draft?.heldModifiers = shortcut.modifierSymbols
            return false
        }
        if shortcut.keyCode == kVK_Tab && shortcut.modifiers & ~UInt32(shiftKey) == 0 {
            finishEditing(save: true)
            return false
        }
        if event.isARepeat { return true }
        if shortcut.modifiers == 0 && shortcut.keyCode == kVK_Escape {
            finishEditing(save: false)
        } else if shortcut.modifiers == 0 && shortcut.keyCode == kVK_Return {
            finishEditing(save: true)
        } else {
            preview(shortcut)
        }
        return true
    }

    private func preview(_ shortcut: QuickTranslationShortcut, restoringDefault: Bool = false) {
        guard var draft else { return }
        draft.heldModifiers = ""
        draft.restoresDefault = restoringDefault
        draft.shortcut = shortcut
        draft.issue = (restoringDefault ? nil : shortcut.recordingValidationIssue)
            ?? hotkeys.validationIssue(for: draft.action, shortcut: shortcut)
        self.draft = draft
    }

    private func finishWhenWindowLosesFocus(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === editorAnchor?.window else { return }
        finishEditing(save: true)
    }

    private func finishEditing(save: Bool) {
        guard let draft else { return }
        self.draft = nil
        if let recorderToken { hotkeys.endShortcutRecording(recorderToken) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        recorderToken = nil
        localMonitor = nil
        editorAnchor = nil

        guard save, let shortcut = draft.shortcut else { return }
        savedIssues[draft.action] = draft.issue ?? (draft.restoresDefault
            ? hotkeys.restoreDefaultShortcut(for: draft.action)
            : hotkeys.changeShortcut(for: draft.action, to: shortcut))
    }
}

private struct ShortcutEditorFocus: NSViewRepresentable {
    let editing: Bool
    let onFocus: (Anchor) -> Void
    let onBlur: (Anchor) -> Void

    func makeNSView(context: Context) -> Anchor { Anchor() }

    func updateNSView(_ view: Anchor, context: Context) {
        view.onBlur = onBlur
        guard editing != view.editing else { return }
        view.editing = editing
        if editing {
            Task { @MainActor [weak view] in
                guard let view, view.editing, view.focus() else { return }
                onFocus(view)
            }
        } else if view.window?.firstResponder === view {
            view.window?.makeFirstResponder(nil)
        }
    }

    final class Anchor: NSView {
        var editing = false
        var onBlur: ((Anchor) -> Void)?

        override var acceptsFirstResponder: Bool { editing }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        @discardableResult
        func focus() -> Bool {
            guard editing, let window else { return false }
            window.makeKey()
            return window.makeFirstResponder(self)
        }

        func contains(_ event: NSEvent) -> Bool {
            guard let window, event.window === window else { return false }
            return visibleRect.contains(convert(event.locationInWindow, from: nil))
        }

        override func resignFirstResponder() -> Bool {
            // Let the inline buttons decide how to leave the edit after the click completes.
            if let event = NSApp.currentEvent,
               event.type == .leftMouseDown || event.type == .leftMouseUp,
               contains(event) { return true }
            Task { @MainActor [weak self] in
                guard let self, editing, window?.firstResponder !== self else { return }
                onBlur?(self)
            }
            return true
        }
    }
}
