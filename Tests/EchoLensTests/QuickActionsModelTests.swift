import AppKit
import Carbon
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct QuickActionsModelTests {
    @Test func modeChangeWaitsForTheSourceEditorToReleaseFocus() throws {
        final class Editor: NSTextView {
            var canFinish = false
            override func resignFirstResponder() -> Bool { canFinish && super.resignFirstResponder() }
        }
        _ = NSApplication.shared
        let panel = QuickTranslationPanel(size: NSSize(width: 620, height: 56))
        let editor = Editor()
        editor.string = "Keep this draft"
        panel.contentView = editor
        defer {
            editor.canFinish = true
            panel.makeFirstResponder(nil)
            panel.contentView = nil
        }
        try #require(panel.makeFirstResponder(editor))
        #expect(!panel.resignEditorForModeChange())
        #expect(panel.firstResponder === editor && editor.string == "Keep this draft")
        editor.canFinish = true
        #expect(panel.resignEditorForModeChange())
        #expect(panel.firstResponder !== editor)
    }

    @Test func firstLaunchAndUnknownPreferencesKeepTranslationAsDefault() throws {
        let suite = "EchoLens.Actions.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        #expect(state.quickTranslationStartMode == .translation)
        state.quickTranslationStartMode = .search
        #expect(AppState(defaults: defaults).quickTranslationStartMode == .search)
        defaults.set("unknown", forKey: "quickTranslationStartMode")
        #expect(AppState(defaults: defaults).quickTranslationStartMode == .translation)
    }

    @Test func localInputRunsOnlyWhenNeededAndDoesNotFallThroughToOtherActions() throws {
        let model = testModel { _, _ in Issue.record("Unexpected index query") }
        model.begin(.slash)
        #expect(model.results.count == 5)
        model.move(by: -1)
        #expect(model.selection == .command(.settings))
        model.move(by: 1)
        #expect(model.selection == .command(.shot))
        model.edit("s", composing: false)
        model.move(by: 1)
        #expect(model.selection == .command(.settings))
        model.edit("wen", composing: true)
        #expect(model.isComposing && !model.isSearching)
        #expect(model.confirm(.activate) == nil)
        model.edit("(128+72)*0.85", composing: false)
        #expect(model.selection == .value(QuickValue(text: "170", icon: .calculator, description: "170")))
        #expect(model.confirm(.enqueue) == nil)
        #expect(model.confirm(.reveal) == nil)
        let operation = try #require(model.confirm(.activate))
        #expect(model.confirm(.activate) == nil)
        #expect(!model.finish(token: operation.token, error: "copy failed"))
        #expect(model.feedback == "copy failed")
        let selected = try #require(model.selectedID)
        #expect(model.select(selected))
        #expect(model.feedback == "copy failed")
        let retry = try #require(model.confirm(.activate))
        #expect(model.feedback == nil)
        #expect(model.finish(token: retry.token))
        for text in ["1/0", "12+"] {
            model.edit(text, composing: false)
            #expect(model.results.isEmpty && model.feedback != nil && !model.showOriginal)
            #expect(model.confirm(.activate) == nil)
        }
        model.end()
        #expect(!model.isActive && model.query.isEmpty && model.results.isEmpty)
    }

    @Test func oversizedQueriesKeepInputWithoutStartingLookups() {
        let model = testModel { _, _ in Issue.record("Unexpected index query") }
        model.begin(.slash)
        defer { model.end() }
        for text in [String(repeating: "文", count: 8_001),
                     "ab" + String(repeating: "\u{301}", count: 8_000)] {
            model.edit(text, composing: true)
            #expect(!model.isSearching && model.feedback == nil)
            model.edit(text, composing: false)
            #expect(model.query == text)
            #expect(!model.isSearching && model.feedback != nil && !model.showOriginal)
            #expect(model.results.isEmpty && model.confirm(.activate) == nil)
        }
        model.edit("1+2", composing: false)
        #expect(model.feedback == nil && model.selection?.title == "3")
    }

    @Test func asynchronousUpdatesRespectTheQueryAndManualSelection() async throws {
        var callbacks: [String: TestSearchProvider.Update] = [:]
        let model = testModel { text, update in callbacks[text] = update }
        model.begin(.preference)
        defer { model.end() }
        model.edit("old", composing: false)
        try await waitFor { callbacks["old"] != nil }
        model.edit("计划", composing: false)
        try await waitFor { callbacks["计划"] != nil }
        let update = try #require(callbacks["计划"])
        callbacks["old"]?([], false, true)
        #expect(model.isSearching && !model.searchFailed)
        let file = item("/test/计划书.pdf")
        update([file], true, false)
        try await waitFor { model.selection == .local(file) }
        #expect(model.select(file.url.path))
        let apps = (0..<6).map { item("/test/计划\($0).app", app: true) }
        update(apps + [file], false, false)
        try await waitFor { !model.isSearching }
        #expect(model.selection == .local(file))
        #expect(model.selectedIndex == 6)
        model.move(by: 1)
        #expect(model.selectedIndex == 0)
        model.move(by: -1)
        #expect(model.selection == .local(file))
        #expect(!model.select("/test/no-longer-listed.pdf"))
        let request = try #require(model.confirm(.enqueue))
        model.end()
        model.begin(.button)
        let next = try #require(model.confirm(.activate))
        #expect(!model.finish(token: request.token))
        #expect(model.isExecuting)
        #expect(model.finish(token: next.token))
        update([file], false, false)
        #expect(model.selection == .command(.shot))
    }

    @Test func keyboardSelectionWrapsAndTracksAnItemWhenLargeBatchesChange() async throws {
        var publish: TestSearchProvider.Update?
        let model = testModel { _, update in publish = update }
        model.begin(.button)
        defer { model.end() }
        model.edit("quote", composing: false)
        try await waitFor { publish != nil }
        let benchmark = ProcessInfo.processInfo.environment["ECHOLENS_BENCHMARK"] == "1"
        let count = benchmark ? 3_000 : 100
        let files = (0..<count).map { item("/test/\($0)/quote.pdf") }
        publish?(files, true, false)
        try await waitFor { model.results.count == count }
        model.move(by: -1)
        let last = try #require(model.selection)
        #expect(model.selectedIndex == count - 1)
        if benchmark {
            var times: [Duration] = []
            for _ in 0..<9 {
                times.append(ContinuousClock().measure {
                    for _ in 0..<20 {
                        model.move(by: -1)
                        model.move(by: 1)
                    }
                })
            }
            print("Quick actions, 40 key moves across \(count) items, median \(times.sorted()[4])")
        }
        #expect(model.selection == last)
        publish?(Array(files.suffix(count - 1)), false, false)
        try await waitFor { !model.isSearching }
        #expect(model.selectedIndex == count - 2 && model.selection == last)
        model.move(by: 1)
        #expect(model.selectedIndex == 0)
    }

    @Test func changingResultsNeverExecuteTheReplacementOrOverwriteTheDraft() async throws {
        var send: TestSearchProvider.Update?
        let model = testModel { _, update in send = update }
        model.begin(.slash)
        defer { model.end() }
        model.edit("quote", composing: false)
        try await waitFor { send != nil }
        let first = item("/test/quote.pdf")
        let second = item("/test/quote.xlsx")
        send?([first, second], true, false)
        try await waitFor { model.results.count == 2 }
        model.select(first.url.path)
        send?([second], false, false)
        try await waitFor { !model.isSearching }
        #expect(model.selection == nil)
        #expect(model.confirm(.activate) == nil)
        model.move(by: 1)
        #expect(model.selection == .local(second))
        #expect(model.confirm(.enqueue) == nil)
        #expect(model.confirm(.reveal) != nil)
        model.edit("?", composing: false)
        #expect(model.showOriginal && model.original == "/?")
        model.end()
        model.begin(.button)
        model.edit("?", composing: false)
        #expect(model.original == "?")
    }

    @Test func changingFolderAccessInvalidatesAnInFlightConfirmation() async throws {
        let name = "EchoLens.Open.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let file = item("/test/quote.pdf")
        let source = TestSearchProvider { _, update in update([file], false, false) }
        let state = AppState(defaults: defaults, plugins: [source.plugin("files", folders: true)])
        state.searchFolders = [.desktop]
        let model = QuickActionsModel(state: state)
        model.begin(.button)
        defer { model.end() }
        model.edit("quote", composing: false)
        try await waitFor { !model.isSearching }
        let action = try #require(model.confirm(.enqueue))
        state.searchFolders.remove(.desktop)
        #expect(!model.finish(token: action.token))
        #expect(!model.isExecuting && model.isSearching && model.selection == nil)
    }

    @Test func unavailableIndexKeepsLocalCommandsAndArithmeticUsable() async throws {
        let model = testModel { _, update in update([], false, true) }
        model.begin(.preference)
        defer { model.end() }
        model.edit("doc", composing: false)
        try await waitFor { model.searchFailed }
        #expect(model.confirm(.activate)?.action == .command(.doc))
        model.edit("1+2", composing: false)
        #expect(!model.searchFailed && model.selection == .value(QuickValue(text: "3", icon: .calculator, description: "3")))
        model.edit("nosuchfile", composing: false)
        try await waitFor { model.searchFailed }
        #expect(!model.isSearching && model.confirm(.activate) == nil)
    }

    @Test func panelRoutesOnlySearchKeysAndLeavesTheOldTranslationAlone() throws {
        _ = NSApplication.shared
        let panel = QuickTranslationPanel(size: NSSize(width: 620, height: 260))
        let actions = QuickActionsModel()
        panel.actions = actions
        panel.onSlash = { untouched in
            guard untouched else { return false }
            actions.begin(.slash)
            return true
        }
        panel.onEndSearch = { actions.end() }
        var triggered: [QuickAction] = []
        panel.onPerform = { op in
            if let execution = actions.confirm(op) {
                triggered.append(execution.action)
                _ = actions.finish(token: execution.token)
            }
        }
        panel.onConfirm = { Issue.record("Unexpected translation") }
        panel.onTranslate = { Issue.record("Unexpected retranslation") }
        panel.onCopy = { Issue.record("Unexpected copy") }
        panel.onDeleteImage = { Issue.record("Unexpected deletion"); return true }
        func press(_ key: Int, flags: NSEvent.ModifierFlags = [], repeating: Bool = false) throws -> Bool {
            let text = key == kVK_ANSI_Slash ? "/" : ""
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: repeating, keyCode: UInt16(key)))
            return panel.handleShortcut(event)
        }
        #expect(try press(kVK_ANSI_Slash))
        #expect(actions.isActive)
        actions.edit("s", composing: false)
        #expect(try press(kVK_DownArrow))
        #expect(try press(kVK_Return))
        #expect(try press(kVK_Return, repeating: true))
        #expect(try press(kVK_Return, flags: .command))
        #expect(try press(kVK_ANSI_C, flags: [.command, .shift]))
        #expect(try !press(kVK_Delete))
        actions.edit("12/4", composing: false)
        #expect(try press(kVK_ANSI_KeypadEnter, flags: .numericPad))
        actions.edit("12+", composing: false)
        #expect(try press(kVK_Return))
        #expect(triggered == [.command(.settings), .value(QuickValue(text: "3", icon: .calculator, description: "3"))])
        #expect(try press(kVK_Escape))
        #expect(!actions.isActive)
        #expect(try !press(kVK_ANSI_Slash))
        actions.begin(.button)
        #expect(try press(kVK_Delete))
        #expect(!actions.isActive)
        #expect(try press(kVK_Delete, repeating: true))
        #expect(try press(kVK_Delete, repeating: true))
    }

    @Test func consecutivePanelEventsUseTheSearchEditorWithoutWaitingForFocus() throws {
        _ = NSApplication.shared
        let panel = QuickTranslationPanel(size: NSSize(width: 620, height: 272))
        let actions = QuickActionsModel()
        let draft = QuickTranslationModel()
        draft.input = "original"
        let host = OverlayHostingView(rootView: QuickTranslationView(model: draft, onClose: {}, actions: actions))
        host.sizingOptions = []
        panel.contentView = host
        panel.actions = actions
        defer { actions.end(); panel.contentView = nil }
        host.layoutSubtreeIfNeeded()
        panel.onSlash = { _ in
            panel.makeFirstResponder(nil)
            actions.begin(.slash)
            return true
        }
        defer { panel.onSlash = nil }
        var triggered: QuickAction?
        panel.onPerform = { operation in triggered = actions.confirm(operation)?.action }
        func send(_ key: Int, _ text: String) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(key)))
            panel.sendEvent(event)
        }
        try send(kVK_ANSI_Slash, "/")
        try send(kVK_ANSI_S, "s")
        try send(kVK_DownArrow, "\u{f701}")
        try send(kVK_Return, "\r")
        #expect(draft.input == "original")
        #expect(actions.query == "s")
        #expect(triggered == .command(.settings))
        panel.onEndSearch = {
            guard panel.resignEditorForModeChange() else { return }
            actions.end()
            draft.returnFromSearch()
        }
        defer { panel.onEndSearch = nil; draft.stop() }
        try send(kVK_Escape, "\u{1b}")
        try send(kVK_ANSI_X, "x")
        #expect(!actions.isActive)
        #expect(draft.input == "originalx")
    }

    @Test func sourceEditorImportAndUndoKeepExternalTextOutOfCommands() throws {
        _ = NSApplication.shared
        let draft = QuickTranslationModel(retention: .clear, translate: { _, _, _, engine in
            .init(text: "fixture", source: .chinese, target: .english, engine: engine)
        })
        let panel = QuickTranslationPanel(size: NSSize(width: 620, height: 150))
        let host = OverlayHostingView(rootView: QuickTranslationView(model: draft, onClose: {}))
        host.sizingOptions = []
        panel.contentView = host
        let board = NSPasteboard.withUniqueName()
        defer {
            board.releaseGlobally()
            panel.makeFirstResponder(nil)
            panel.contentView = nil
            draft.stop()
        }
        host.layoutSubtreeIfNeeded()
        let source = try #require(panel.sourceEditor)
        try #require(panel.makeFirstResponder(source))
        try #require(board.setString("谷歌", forType: .string))
        try #require(source.readSelection(from: board, type: .string))
        #expect(draft.input == "谷歌" && !draft.canStartBrowserCommand("谷歌搜索"))
        let undo = try #require(source.undoManager)
        source.breakUndoCoalescing()
        undo.removeAllActions()
        source.insertText("打开", replacementRange: NSRange(location: 0, length: source.string.utf16.count))
        #expect(draft.input == "打开" && draft.canStartBrowserCommand("打开链接"))
        source.breakUndoCoalescing()
        try #require(undo.canUndo)
        undo.undo()
        #expect(draft.input == "谷歌" && !draft.canStartBrowserCommand("谷歌搜索"))
        source.selectAll(nil)
        source.deleteBackward(nil)
        try #require(draft.input.isEmpty && undo.canUndo)
        draft.didHide()
        draft.prepareToShow()
        host.layoutSubtreeIfNeeded()
        #expect(!undo.canUndo && !undo.canRedo)
    }

    @Test func markedTextKeepsControlOfArrowsEscapeAndReturn() throws {
        _ = NSApplication.shared
        let panel = QuickTranslationPanel(size: NSSize(width: 620, height: 272))
        let actions = QuickActionsModel()
        panel.actions = actions
        actions.begin(.slash)
        let host = OverlayHostingView(rootView: QuickTranslationView(model: QuickTranslationModel(), onClose: {}, actions: actions))
        host.sizingOptions = []
        panel.contentView = host
        defer { actions.end(); panel.contentView = nil }
        host.layoutSubtreeIfNeeded()
        let editor = try #require(panel.searchEditor)
        try #require(panel.makeFirstResponder(editor))
        editor.setMarkedText("wen", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: 0, length: 0))
        #expect(actions.isComposing && actions.selection == nil)
        for key in [kVK_UpArrow, kVK_DownArrow, kVK_Return, kVK_ANSI_KeypadEnter, kVK_Escape] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(key)))
            #expect(!panel.handleShortcut(event))
        }
        editor.insertText("文档", replacementRange: editor.markedRange())
        #expect(!actions.isComposing && actions.selection == .command(.doc))
    }

    @Test func iconPreferencePersistsAndReclaimsSpaceInBothModes() async throws {
        _ = NSApplication.shared
        let suite = "EchoLens.PanelIcon.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults, plugins: [.calculator])
        let model = QuickTranslationModel(state: state)
        let actions = QuickActionsModel(state: state)
        let panel = QuickTranslationPanel(size: NSSize(width: 620, height: 272))
        let view = QuickTranslationView(model: model, onClose: {}, actions: actions)
        let host = OverlayHostingView(rootView: view)
        host.sizingOptions = []
        panel.contentView = host
        defer { actions.end(); panel.contentView = nil }
        func editor(in view: NSView) -> QuickTranslationInput.Editor? {
            if let editor = view as? QuickTranslationInput.Editor, !editor.isHiddenOrHasHiddenAncestor { return editor }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        host.layoutSubtreeIfNeeded()
        try #require(model.showsPanelIcon)
        let source = try #require(editor(in: host))
        let initialWidth = try #require(source.enclosingScrollView?.frame.width)
        state.showQuickTranslationIcon = false
        try await waitFor("source expands without icon") {
            host.layoutSubtreeIfNeeded()
            return (source.enclosingScrollView?.frame.width ?? 0) > initialWidth + 30
        }
        #expect(!AppState(defaults: defaults).showQuickTranslationIcon)
        if let directory = ProcessInfo.processInfo.environment["ECHOLENS_QUICK_ACTION_SNAPSHOT"] {
            try await MenuBarPanelSnapshotTests().renderSnapshot(
                view, width: 620, appearanceName: .darkAqua,
                to: URL(filePath: directory).appending(path: "input-no-icon.png"))
        }
        actions.begin(.slash)
        actions.edit("12+3", composing: false)
        try await waitFor { host.layoutSubtreeIfNeeded(); return editor(in: host)?.isSearch == true }
        let search = try #require(editor(in: host))
        let expandedWidth = try #require(search.enclosingScrollView?.frame.width)
        state.showQuickTranslationIcon = true
        try await waitFor("search contracts with icon") {
            host.layoutSubtreeIfNeeded()
            return (search.enclosingScrollView?.frame.width ?? expandedWidth) < expandedWidth - 30
        }
        #expect(search.string == "12+3" && actions.selection?.title == "15")
        #expect(AppState(defaults: defaults).showQuickTranslationIcon)
    }

    @Test func draftAndQueryUseIndependentEditors() async throws {
        _ = NSApplication.shared
        let draft = QuickTranslationModel(retention: .threeMinutes, translate: { _, _, _, _ in
            Issue.record("Editing search triggered translation")
            throw CancellationError()
        })
        draft.input = "original"
        let actions = testModel { _, update in update([], false, false) }
        let panel = QuickTranslationPanel(size: NSSize(width: 620, height: 272))
        let host = OverlayHostingView(rootView: QuickTranslationView(model: draft, onClose: {}, actions: actions))
        host.sizingOptions = []
        panel.contentView = host
        defer { panel.contentView = nil }
        func editor(in view: NSView) -> QuickTranslationInput.Editor? {
            if let editor = view as? QuickTranslationInput.Editor, !editor.isHiddenOrHasHiddenAncestor { return editor }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        host.layoutSubtreeIfNeeded()
        let source = try #require(editor(in: host))
        source.setSelectedRange(NSRange(location: 1, length: 3))
        actions.begin(.button)
        try await waitFor { host.layoutSubtreeIfNeeded(); return editor(in: host)?.isSearch == true }
        let search = try #require(editor(in: host))
        search.insertText("1+2", replacementRange: NSRange(location: 0, length: 0))
        #expect(actions.selection == .value(QuickValue(text: "3", icon: .calculator, description: "3")))
        #expect(draft.input == "original")
        actions.end()
        draft.returnFromSearch()
        try await waitFor { host.layoutSubtreeIfNeeded(); return editor(in: host) === source }
        #expect(source.string == "original")
        #expect(source.selectedRange() == NSRange(location: 1, length: 3))
    }

    @Test func livePanelAndApplicationWhenEnabled() async throws {
        guard ProcessInfo.processInfo.environment["ECHOLENS_PANEL_PROBE"] == "1" else { return }
        _ = NSApplication.shared
        let suite = "EchoLens.Panel.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let testFiles = ProcessInfo.processInfo.environment["ECHOLENS_SPOTLIGHT_PROBE"] == "1"
        let project = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let missing = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let files = LocalSearchPlugin(.files, roots: [testFiles ? project : missing])
        let apps = LocalSearchPlugin(.applications, roots: [URL(filePath: "/System/Applications")])
        let state = AppState(defaults: defaults, plugins: [
            .calculator, .init(id: "files", title: "", subtitle: "", icon: .system("folder"), usesSearchFolders: true, provider: .search(files)),
            .init(id: "apps", title: "", subtitle: "", icon: .system("folder"), provider: .search(apps))
        ])
        state.quickTranslationAutoImport = false
        state.quickTranslationStartMode = .search
        state.searchFolders = [.desktop]
        let actions = QuickActionsModel(state: state)
        let controller = QuickTranslationController(state: state, actions: actions)
        var opened: [String] = []
        controller.openWorkspace = { opened.append($0) }
        controller.show()
        let panel = try #require(NSApp.windows.compactMap { $0 as? QuickTranslationPanel }.first { $0.actions === actions })
        defer { panel.onOutsideInteraction?(); state.quickActionPlugins.stop() }

        func query(_ text: String) async throws {
            try await waitFor("editor mounted for \(text)") {
                panel.contentView?.layoutSubtreeIfNeeded()
                return panel.isVisible && actions.isActive && panel.searchEditor?.window === panel
            }
            try await waitFor("focus for \(text)") { panel.firstResponder === panel.searchEditor }
            let editor = try #require(panel.searchEditor)
            #expect(editor.string.isEmpty)
            editor.insertText(text, replacementRange: editor.selectedRange())
            try await waitFor("results for \(text)") { actions.query == text && !actions.isSearching }
        }
        try await query("settings")
        panel.onPerform?(.activate)
        #expect(opened == [WindowID.settings] && !panel.isVisible)
        if testFiles {
            controller.show()
            try await query("readme")
            let readme = project.appending(path: "README.md")
            try #require(actions.select(readme.path))
            panel.onPerform?(.enqueue)
            actions.edit("settings", composing: false)
            try #require(panel.isVisible && state.takePendingDocumentImports().isEmpty)
            actions.edit("readme", composing: false)
            try await waitFor { !actions.isSearching }
            try #require(actions.select(readme.path))
            panel.onPerform?(.enqueue)
            try await waitFor("File validation and enqueue") { !panel.isVisible }
            #expect(opened == [WindowID.settings, WindowID.documentTranslation])
            #expect(state.takePendingDocumentImports() == [readme])
            #expect(!panel.isVisible)
        }

        let calculator = URL(filePath: "/System/Applications/Calculator.app")
        let appID = try #require(Bundle(url: calculator)?.bundleIdentifier)
        func running() -> NSRunningApplication? {
            NSRunningApplication.runningApplications(withBundleIdentifier: appID).first
        }
        let previous = NSWorkspace.shared.frontmostApplication
        let existing = running()
        var launched: NSRunningApplication?
        defer {
            if existing == nil { (launched ?? running())?.terminate() }
            previous?.activate()
        }
        for pass in 1...2 {
            controller.show()
            try await query("calculator")
            try #require(actions.selection?.id == calculator.path)
            panel.onPerform?(.activate)
            try await waitFor("Panel dismisses on pass \(pass)") { !panel.isVisible }
            try await waitFor("Calculator launches on pass \(pass)") { running() != nil }
            let current = try #require(running())
            try await waitFor("Calculator finishes launching") { current.isFinishedLaunching }
            if previous?.bundleIdentifier == "com.apple.loginwindow" {
                print("Locked session: skipped foreground assertion on pass \(pass).")
            } else {
                try await waitFor("Calculator takes focus on pass \(pass)") { current.isActive }
            }
            if let launched { #expect(current.processIdentifier == launched.processIdentifier) }
            launched = current
        }
    }

    @Test func panelSnapshotsWhenEnabled() async throws {
        guard let dir = ProcessInfo.processInfo.environment["ECHOLENS_QUICK_ACTION_SNAPSHOT"] else { return }
        _ = NSApplication.shared
        let output = URL(filePath: dir, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let files = [item("/Downloads/季度预算.pdf"), item("/Documents/Finance/季度预算.pdf"),
                     item("/Documents/年度预算.xlsx"), item("/Documents/会议预算说明.docx")]
        let actions = testModel { _, update in update(files, false, false) }
        let draft = QuickTranslationModel(translate: { _, _, _, engine in
            .init(text: "合计 128 × 2", source: .english, target: .chinese, engine: engine)
        })
        let view = QuickTranslationView(model: draft, onClose: {}, actions: actions)
        let renderer = MenuBarPanelSnapshotTests()
        actions.begin(.slash)
        defer { actions.end() }
        for (term, label) in [("", "commands"), ("预算", "files"), ("(128+72)*0.85", "calc")] {
            actions.edit(term, composing: false)
            try await waitFor { !actions.isSearching }
            for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                try await renderer.renderSnapshot(view, width: 620, appearanceName: appearance,
                    to: output.appending(path: "\(label)-\(suffix).png"))
            }
        }
        actions.edit("预算", composing: false)
        try await waitFor { !actions.isSearching }
        try await renderer.renderSnapshot(view, width: 360, appearanceName: .aqua,
                                          to: output.appending(path: "narrow.png"))
        actions.end()
        for (text, name) in [("(128+72)*0.85", "inline"), ("Total: 128 × 2", "mixed")] {
            draft.didPaste(text)
            if name == "mixed" { try await waitFor { draft.result != nil } }
            for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
                try await renderer.renderSnapshot(view, width: 620, appearanceName: appearance,
                    to: output.appending(path: "\(name)-\(suffix).png"))
            }
        }
        #expect(draft.selectResult())
        try await renderer.renderSnapshot(view, width: 360, appearanceName: .aqua,
                                          to: output.appending(path: "mixed-narrow.png"))
    }

    private func testModel(_ lookup: @escaping TestSearchProvider.Lookup) -> QuickActionsModel {
        let provider = TestSearchProvider(lookup)
        let name = "EchoLens.Search.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        return QuickActionsModel(state: AppState(defaults: defaults, plugins: [.calculator, provider.plugin("test")]))
    }

    private func item(_ path: String, app: Bool = false) -> QuickLocalItem {
        let url = URL(filePath: path)
        return .init(url: url, name: url.lastPathComponent, isApplication: app, modified: nil)
    }

    private func waitFor(_ reason: String = "state update", _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(6)
        while !condition(), .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(condition(), "\(reason)")
    }
}
