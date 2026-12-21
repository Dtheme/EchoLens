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
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        let sections = ShortcutSection.results(for: query, hotkeys: hotkeys)
        VStack(spacing: 12) {
            searchField.settingsColumn()
            ScrollViewReader { proxy in
                SettingsPane {
                    if sections.isEmpty {
                        Text(L10n.tr("无匹配的快捷键"))
                            .foregroundStyle(EchoPanelPalette.detailInk)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 48)
                    } else {
                        ForEach(sections, content: sectionView)
                    }
                }
                .onChange(of: query) { _, _ in
                    if let first = sections.first { proxy.scrollTo(first.id, anchor: .top) }
                }
            }
        }
        .onChange(of: searchFocused) { _, focused in
            if focused {
                finishEditing(save: true)
                beginSearching()
            } else if draft == nil {
                stopRecording()
            }
        }
        .onDisappear { finishEditing(save: true) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification),
                   perform: finishWhenWindowLosesFocus)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification),
                   perform: finishWhenWindowLosesFocus)
    }

    private func sectionView(_ section: ShortcutSection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(section.title)
                .font(.system(size: 14, weight: .semibold))
                .padding(.leading, 3)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(section.actions) { action in
                    if action != section.actions.first { separator }
                    row(for: action).padding(.vertical, 4)
                }
                ForEach(section.commands) { command in
                    if !section.actions.isEmpty || command.id != section.commands.first?.id { separator }
                    HStack(spacing: 6) {
                        Text(command.title)
                        Spacer(minLength: 6)
                        if command.hold {
                            Text(L10n.tr("按住")).font(.caption).foregroundStyle(EchoPanelPalette.detailInk)
                        }
                        Text(command.keys.joined(separator: "  /  "))
                            .fontWeight(.medium)
                            .tracking(0.6)
                            .foregroundStyle(EchoPanelPalette.consoleInk)
                            .fixedSize()
                    }
                    .font(.system(size: 13))
                    .frame(minHeight: 39)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 3)
            .background(EchoPanelPalette.module, in: .rect(cornerRadius: PanelMetrics.groupRadius))
        }
    }

    private var separator: some View {
        Rectangle().fill(EchoPanelPalette.hairline).frame(height: 1)
    }

    private var searchField: some View {
        let shape = RoundedRectangle(cornerRadius: 9)
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(EchoPanelPalette.iconInk)
                .accessibilityHidden(true)
            TextField(L10n.tr("搜索功能或快捷键"), text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onKeyPress(.escape) {
                    if query.isEmpty { searchFocused = false } else { query = "" }
                    return .handled
                }
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(EchoPanelPalette.detailInk)
                        .frame(width: 22, height: 28)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("清除搜索"))
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 7)
        .frame(height: 36)
        .background(EchoPanelPalette.controlFill, in: shape)
        .overlay { shape.strokeBorder(searchFocused ? EchoPanelPalette.liveDot : .clear) }
        .contentShape(shape)
        .onTapGesture { searchFocused = true }
    }

    private func beginSearching() {
        guard let window = NSApp.keyWindow else { return }
        let focused = { @MainActor [weak window] in
            guard let window, NSApp.keyWindow === window, window.firstResponder is NSTextView else { return false }
            return searchFocused && draft == nil
        }
        recorderToken = hotkeys.beginShortcutRecording(when: focused) { query = $0.display }
        // Window commands and inactive global shortcuts arrive as ordinary key events.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            let handled = MainActor.assumeIsolated {
                guard focused(), (event.window ?? NSApp.keyWindow) === window,
                      let editor = window?.firstResponder as? NSTextView, !editor.hasMarkedText() else { return false }
                let shortcut = QuickTranslationShortcut(event: event)
                let key = Int(shortcut.keyCode)
                if shortcut.modifiers == 0 {
                    guard query.isEmpty, [kVK_UpArrow, kVK_DownArrow, kVK_LeftArrow, kVK_RightArrow,
                                          kVK_Return, kVK_Space, kVK_Delete, kVK_ForwardDelete].contains(key) else { return false }
                } else if shortcut.modifiers == cmdKey {
                    if [kVK_ANSI_V, kVK_ANSI_Z, kVK_ANSI_Q].contains(key) { return false }
                    if key == kVK_ANSI_C && editor.selectedRange().length > 0 { return false }
                }
                let label = switch key {
                case kVK_Return: shortcut.modifiers == 0 ? "↩" : "\(shortcut.modifierSymbols) ↩"
                case kVK_Delete: shortcut.modifiers == 0 ? "⌫" : "\(shortcut.modifierSymbols) ⌫"
                case kVK_ForwardDelete: shortcut.modifiers == 0 ? "⌦" : "\(shortcut.modifierSymbols) ⌦"
                default: shortcut.display
                }
                guard Action.allCases.contains(where: { hotkeys.shortcut(for: $0) == shortcut })
                        || (key != kVK_Tab && ShortcutSection.commandKeys.contains(label)) else { return false }
                query = label
                return true
            }
            return handled ? nil : event
        }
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
                    .accessibilityHint(action.detail)

                Spacer(minLength: 0)

                VStack(alignment: .trailing, spacing: 3) {
                    HStack(spacing: 6) {
                        if !editing && action == .quickTranslation {
                            Button(hotkeys.quickTranslationEnabled ? L10n.tr("停用") : L10n.tr("启用")) {
                                savedIssues[action] = hotkeys.setQuickTranslationEnabled(!hotkeys.quickTranslationEnabled)
                            }
                            .buttonStyle(EchoButtonStyle(.quiet))
                            .fixedSize()
                            .accessibilityLabel(hotkeys.quickTranslationEnabled ? L10n.tr("停用 Echo 快译快捷键") : L10n.tr("启用 Echo 快译快捷键"))
                        }

                        Button { startEditing(action) } label: {
                            Text(keyText)
                                .font(.system(size: 13, weight: .medium))
                                .tracking(0.6)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(minWidth: 80, minHeight: 26)
                        }
                        .buttonStyle(EchoButtonStyle(editing ? .selected : .filled))
                        .accessibilityLabel(L10n.tr("编辑%@快捷键", action.title))
                        .accessibilityValue(keyText)
                        .accessibilityHint(L10n.tr("输入一个或两个修饰键和一个普通键，离开输入框时保存。"))
                    }
                    .frame(minHeight: 34)

                    if editing {
                        HStack(spacing: 6) {
                            Button(L10n.tr("取消")) { finishEditing(save: false) }
                                .buttonStyle(EchoButtonStyle(.quiet))
                            Button(L10n.tr("恢复默认")) {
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
    }

    private func startEditing(_ action: Action) {
        if draft?.action == action {
            editorAnchor?.focus()
            return
        }
        finishEditing(save: true)
        searchFocused = false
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

    private func stopRecording() {
        if let recorderToken { hotkeys.endShortcutRecording(recorderToken) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        recorderToken = nil
        localMonitor = nil
    }

    private func finishEditing(save: Bool) {
        stopRecording()
        guard let draft else { return }
        self.draft = nil
        editorAnchor = nil

        guard save, let shortcut = draft.shortcut else { return }
        savedIssues[draft.action] = draft.issue ?? (draft.restoresDefault
            ? hotkeys.restoreDefaultShortcut(for: draft.action)
            : hotkeys.changeShortcut(for: draft.action, to: shortcut))
        if savedIssues[draft.action] == nil,
           !ShortcutSection.results(for: query, hotkeys: hotkeys).contains(where: { $0.actions.contains(draft.action) }) {
            query = shortcut.display
        }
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
            return bounds.intersection(visibleRect).contains(convert(event.locationInWindow, from: nil))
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
