import AppKit
import Carbon
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct QuickPanelAppearanceTests {
    @Test func defaultsPreserveTheOldIconPreferenceAndOtherWindows() throws {
        let suite = "EchoLens.QuickAppearance.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "showQuickTranslationIcon")
        let state = AppState(defaults: defaults, plugins: [.calculator])
        #expect(!state.showQuickTranslationIcon)
        #expect(state.quickPanelAppearance == QuickPanelAppearance())
        state.subtitleTextColorRGB = 0x6554AD
        state.overlayFontSize = 28
        state.quickPanelAppearance.select(.ocean)
        state.quickPanelAppearance.current.opacity = 0.68
        state.quickPanelAppearance.current.cornerRadius = 22
        state.quickPanelAppearance.current.fontSize = 21
        state.quickPanelAppearance.current.borderWidth = 1.5
        state.quickPanelAppearance.setColor(\.accent, to: 0xF2C86F, dark: false)
        let custom = state.quickPanelAppearance.current.colors(dark: false)
        #expect(custom.background == 0x142843 && custom.accent == 0xF2C86F)
        state.quickPanelAppearance.select(.sand)
        let restored = AppState(defaults: defaults, plugins: [.calculator])
        #expect(restored.quickPanelAppearance == state.quickPanelAppearance)
        #expect(restored.quickPanelAppearance.theme == .sand)
        restored.quickPanelAppearance.select(.automatic)
        #expect(restored.quickPanelAppearance.current == QuickPanelAppearance.Values())
        restored.quickPanelAppearance.select(.custom)
        #expect(restored.quickPanelAppearance.current.colors(dark: true) == custom)
        #expect(restored.quickPanelAppearance.current.opacity == 0.68)
        #expect(restored.quickPanelAppearance.current.fontSize == 21)
        #expect(restored.quickPanelAppearance.current.borderWidth == 1.5)
        #expect(!restored.showQuickTranslationIcon)
        restored.quickPanelAppearance = QuickPanelAppearance()
        let reset = AppState(defaults: defaults, plugins: [.calculator])
        #expect(reset.quickPanelAppearance == QuickPanelAppearance())
        #expect(reset.subtitleTextColorRGB == 0x6554AD && reset.overlayFontSize == 28)
    }

    @Test func invalidPreferencesCannotBreakThePanel() throws {
        #expect(QuickPanelAppearance.load(Data("invalid".utf8)) == QuickPanelAppearance())
        var input = QuickPanelAppearance()
        input.current = .init(palette: .init(background: -1, text: 0, accent: 0xFF000000))
        let result = QuickPanelAppearance.load(try JSONEncoder().encode(input))
        #expect(result.theme == .automatic && result.custom == nil)
        input.current = .init(opacity: -1, cornerRadius: 600, fontSize: 0, borderWidth: 20)
        let values = QuickPanelAppearance.load(try JSONEncoder().encode(input)).current
        #expect(values.opacity == QuickPanelAppearance.opacityRange.lowerBound)
        #expect(values.cornerRadius == QuickPanelAppearance.radiusRange.upperBound)
        #expect(values.fontSize == QuickPanelAppearance.fontRange.lowerBound)
        #expect(values.borderWidth == QuickPanelAppearance.borderRange.upperBound)
        var style = QuickPanelAppearance()
        style.select(.custom)
        #expect(style.current.colors(dark: true) == QuickPanelTheme.automatic.preset.colors(dark: true))
        let copy = style
        style.setColor(\.accent, to: -1, dark: true)
        #expect(style == copy)
        style.select(.automatic)
        style.setColor(\.text, to: style.current.colors(dark: true).text, dark: true)
        #expect(style.theme == .automatic)
        style.current.cornerRadius = 18
        #expect(style.theme == .custom && style.current.palette == nil)
        #expect(style.current.colors(dark: true) != style.current.colors(dark: false))
    }

    @Test func colorWellsAndVisibility() {
        for dark in [false, true] {
            for theme in QuickPanelTheme.allCases {
                let palette = theme.preset.colors(dark: dark)
                #expect(palette.legible(increased: false) == palette)
                for sample in [palette.accent, palette.background, palette.text, 0, 0xFFFFFF] {
                    #expect(QuickPanelColors.rgb(QuickPanelColors.color(sample)) == sample)
                }
            }
        }
        let unreadable = QuickPanelColors(background: 0xFFFFFF, text: 0xFFFFFF, accent: 0xFEFEFE)
        let adjusted = unreadable.legible(increased: false)
        #expect(adjusted.text == 0 && adjusted.accent == 0 && unreadable.text == 0xFFFFFF)
        for gray in 0...255 {
            let background = gray * 0x010101
            let saved = QuickPanelColors(background: background, text: background, accent: background)
            let resolved = saved.legible(increased: false)
            #expect(resolved.background == background)
            #expect(resolved.contrast(with: resolved.text) >= 4.5)
            #expect(resolved.contrast(with: resolved.accent) >= 3)
        }
    }

    @Test func changingTheStyleKeepsTheDraftSelectionAndArrowNavigation() async throws {
        _ = NSApplication.shared
        let suite = "EchoLens.QuickEditor.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults, plugins: [.calculator])
        let draft = QuickTranslationModel(state: state)
        let actions = QuickActionsModel(state: state)
        draft.input = "128+72"
        let host = OverlayHostingView(rootView: QuickTranslationView(model: draft, onClose: {}, actions: actions))
        host.sizingOptions = []
        let panel = QuickTranslationPanel(size: NSSize(width: 620, height: 208))
        panel.contentView = host
        panel.onSelectResult = { true }
        defer { actions.end(); panel.contentView = nil }
        func editor(in view: NSView) -> QuickTranslationInput.Editor? {
            if let editor = view as? QuickTranslationInput.Editor, !editor.isHiddenOrHasHiddenAncestor { return editor }
            return view.subviews.lazy.compactMap { editor(in: $0) }.first
        }
        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            host.layoutSubtreeIfNeeded()
        }
        try await settle()
        let source = try #require(editor(in: host))
        try #require(panel.makeFirstResponder(source))
        let selected = NSRange(location: 1, length: 2)
        source.setSelectedRange(selected)
        #expect(source.font?.pointSize == 17)
        state.quickPanelAppearance.select(.ocean)
        state.quickPanelAppearance.current = .init(palette: QuickPanelTheme.ocean.preset.palette, cornerRadius: 26,
                                                   fontSize: 22, borderWidth: 3)
        try await settle()
        #expect(panel.firstResponder === source && editor(in: host) === source)
        #expect(source.selectedRange() == selected)
        #expect(source.font?.pointSize == 22)
        #expect(source.enclosingScrollView?.frame.height ?? 0 >= QuickTranslationInput.lineHeight(for: 22))
        #expect(source.string == "128+72" && draft.input == source.string)
        #expect(source.textColor.map { QuickPanelColors.rgb(Color(nsColor: $0)) } == 0xE9F3FF)
        #expect(QuickPanelColors.rgb(Color(nsColor: source.insertionPointColor)) == 0x89D6FF)

        let arrow = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_DownArrow)
        ))
        #expect(!source.wrapsText && panel.handleShortcut(arrow))
        draft.input = String(repeating: "我在旧车站等你", count: 20)
        try await settle()
        source.setSelectedRange(selected)
        #expect(source.wrapsText && !panel.handleShortcut(arrow))

        try #require(panel.resignEditorForModeChange())
        draft.stop()
        actions.begin(.slash)
        actions.edit("128+72", composing: false)
        try await settle()
        let search = try #require(editor(in: host))
        try #require(panel.makeFirstResponder(search))
        #expect(search.isSearch && search.font?.pointSize == 22)
        #expect(search.textContainer?.size.height ?? 0 >= QuickTranslationInput.lineHeight(for: 22))
        state.quickPanelAppearance.current.fontSize = 13
        try await settle()
        #expect(search.font?.pointSize == 13)
        #expect(search.string == "128+72" && actions.selection?.title == "200")
        try #require(panel.resignEditorForModeChange())
        actions.end()
        draft.returnFromSearch()
        try await settle()
        #expect(editor(in: host) === source && source.font?.pointSize == 13)
        #expect(source.selectedRange() == selected)
    }

    @Test func nativeAppearanceControlsAreIndependentFromSubtitles() async throws {
        _ = NSApplication.shared
        let suite = "EchoLens.QuickControls.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults, plugins: [.calculator])
        let initialSubtitleOpacity = state.overlayOpacity
        let host = NSHostingView(rootView: SettingsView(selection: .constant(.appearance))
            .environment(state).frame(height: 664))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 812, height: 664),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.isExcludedFromWindowsMenu = true
        window.alphaValue = 0
        window.setFrameOrigin(CGPoint(x: -30000, y: -30000))
        window.orderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        func settle() async throws {
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(65))
            host.layoutSubtreeIfNeeded()
        }
        func click(_ x: CGFloat, _ y: CGFloat) async throws {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: 664 - y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
                ))
                window.sendEvent(event)
                if type == .leftMouseDown { try await Task.sleep(for: .milliseconds(30)) }
            }
            try await settle()
        }
        try await settle()
        try await click(349, 347)
        #expect(state.quickPanelAppearance.theme == .ocean)
        try await click(570, 477)
        #expect(state.quickPanelAppearance.current.opacity < 0.75)
        try await click(480, 514)
        #expect(state.quickPanelAppearance.current.cornerRadius < 6)
        try await click(685, 551)
        #expect(state.quickPanelAppearance.current.borderWidth >= 2.5)
        try await click(689, 589)
        #expect(state.quickPanelAppearance.current.fontSize == 22)
        try await click(745, 628)
        #expect(!state.showQuickTranslationIcon)

        func wells(_ view: NSView) -> [NSColorWell] {
            if let well = view as? NSColorWell, !view.isHiddenOrHasHiddenAncestor { return [well] }
            return view.subviews.flatMap(wells)
        }
        let colors = wells(host).filter { $0.convert($0.bounds, to: host).midY < 540 }
        try #require(colors.count == 3)
        let ordered = colors.sorted { $0.convert($0.bounds, to: host).midX < $1.convert($1.bounds, to: host).midX }
        let expected = QuickPanelColors(background: 0x221133, text: 0xFFEEDD, accent: 0xFFCC00)
        for (well, rgb) in zip(ordered, [expected.background, expected.text, expected.accent]) {
            well.color = NSColor(QuickPanelColors.color(rgb))
            try #require(well.sendAction(well.action, to: well.target))
            try await settle()
        }
        #expect(state.quickPanelAppearance.theme == .custom)
        #expect(state.quickPanelAppearance.custom?.palette == expected)
        let restored = AppState(defaults: defaults, plugins: [.calculator])
        #expect(restored.quickPanelAppearance == state.quickPanelAppearance && !restored.showQuickTranslationIcon)
        let chosen = state.quickPanelAppearance.current
        try await click(249, 347)
        #expect(state.quickPanelAppearance.current == QuickPanelAppearance.Values())
        try await click(722, 347)
        #expect(state.quickPanelAppearance.current == chosen)
        try await click(768, 90)
        #expect(state.quickPanelAppearance == QuickPanelAppearance())
        #expect(!state.showQuickTranslationIcon && state.overlayOpacity == initialSubtitleOpacity)

        func settingsScroll(in view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap { settingsScroll(in: $0) }.first
        }
        // At the default width long translations switch the segmented control to a menu.
        window.setContentSize(NSSize(width: 1100, height: 664))
        try await settle()
        let rightEdge = host.bounds.maxX
        let scroll = try #require(settingsScroll(in: host))
        let document = try #require(scroll.documentView)
        scroll.contentView.scroll(to: CGPoint(x: 0, y: document.bounds.height - scroll.contentSize.height))
        scroll.reflectScrolledClipView(scroll.contentView)
        try await settle()
        let initialOffset = scroll.documentVisibleRect.origin.y
        let oldMode = state.displayMode
        let oldSpeed = state.danmakuSpeed
        let oldLanes = state.danmakuLanes
        try await click(rightEdge - 47, 82)
        #expect(scroll.documentVisibleRect.origin.y == initialOffset)
        try await click(rightEdge - 304, 366)
        #expect(state.danmakuSpeed < oldSpeed)
        try await click(rightEdge - 67, 410)
        #expect(state.danmakuLanes == oldLanes + 1)
        #expect(state.displayMode == oldMode && state.overlayOpacity == initialSubtitleOpacity)
        #expect(state.quickPanelAppearance == QuickPanelAppearance())
        #expect(scroll.documentVisibleRect.origin.y == initialOffset)
    }

    @Test func appearanceSnapshotsWhenEnabled() async throws {
        guard let directory = ProcessInfo.processInfo.environment["ECHOLENS_APPEARANCE_SNAPSHOT"] else { return }
        _ = NSApplication.shared
        let root = URL(filePath: directory, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let suite = "EchoLens.QuickPreview.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults, plugins: [.calculator])
        let renderer = MenuBarPanelSnapshotTests()
        func settings(_ width: CGFloat, _ height: CGFloat, _ name: String, _ mode: NSAppearance.Name) async throws {
            try await renderer.renderSnapshot(
                SettingsView(selection: .constant(.appearance)).environment(state).frame(width: width, height: height),
                width: width, appearanceName: mode, to: root.appending(path: "\(name).png")
            )
        }
        try await settings(812, 664, "settings-dark", .darkAqua)
        try await settings(660, 740, "settings-narrow", .aqua)
        state.showQuickTranslationIcon = false
        try await settings(1108, 1320, "settings-combined", .darkAqua)
        state.showQuickTranslationIcon = true
        for group in SubtitleAppearanceGroup.allCases {
            try await renderer.renderSnapshot(
                SettingsPane { SubtitleAppearanceSection(group: group) }
                    .environment(state)
                    .toggleStyle(EchoSwitchStyle())
                    .buttonStyle(EchoButtonStyle())
                    .frame(width: 648, height: 594)
                    .echoWorkspaceStyle(),
                width: 648, appearanceName: .darkAqua,
                to: root.appending(path: "captions-\(group.rawValue).png")
            )
        }
        state.quickPanelAppearance.select(.ocean)
        try await settings(812, 664, "settings-ocean", .darkAqua)
        state.showQuickTranslationIcon = false
        state.quickPanelAppearance.select(.iris)
        try await settings(1160, 720, "settings-wide", .aqua)

        let cases: [(QuickPanelTheme, QuickPanelExample)] = [
            (.automatic, .translation), (.ocean, .translation), (.sand, .search),
            (.forest, .calculation), (.iris, .translation)
        ]
        for (theme, example) in cases {
            try await renderer.renderSnapshot(
                QuickPanelPreview(appearance: theme.preset, showsIcon: theme != .sand, example: example)
                    .frame(width: 556),
                width: 556, appearanceName: .darkAqua, to: root.appending(path: "demo-\(theme.rawValue).png")
            )
        }
        let extremes = QuickPanelAppearance.Values(opacity: 0.30, cornerRadius: 0, fontSize: 22, borderWidth: 3)
        try await renderer.renderSnapshot(
            QuickPanelPreview(appearance: extremes, showsIcon: true, example: .search).frame(width: 406),
            width: 406, appearanceName: .darkAqua, to: root.appending(path: "extremes.png")
        )

        let draft = QuickTranslationModel(state: state, translate: { _, _, _, engine in
            .init(text: "日落时见。", source: .english, target: .chinese, engine: engine)
        })
        let actions = QuickActionsModel(state: state)
        let panel = QuickTranslationView(model: draft, onClose: {}, actions: actions)
        defer { actions.end(); draft.stop() }
        state.showQuickTranslationIcon = true
        state.quickPanelAppearance.select(.ocean)
        draft.didPaste("See you at sunset.")
        let deadline = ContinuousClock.now + .seconds(3)
        while draft.result == nil, .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(draft.result?.text == "日落时见。")
        try await renderer.renderSnapshot(panel, width: 620, appearanceName: .aqua,
                                          to: root.appending(path: "panel-ocean.png"))
        state.quickPanelAppearance.select(.forest)
        draft.didPaste("(128 + 72) × 0.85")
        try #require(draft.inlinePreview?.value?.text == "170")
        try await renderer.renderSnapshot(panel, width: 620, appearanceName: .aqua,
                                          to: root.appending(path: "panel-forest.png"))
        state.showQuickTranslationIcon = false
        state.quickPanelAppearance.select(.sand)
        actions.begin(.slash)
        actions.edit("hist", composing: false)
        try await renderer.renderSnapshot(panel, width: 620, appearanceName: .darkAqua,
                                          to: root.appending(path: "panel-sand.png"))
        state.quickPanelAppearance.current = extremes
        try await renderer.renderSnapshot(panel, width: 360, appearanceName: .darkAqua,
                                          to: root.appending(path: "panel-narrow.png"))
    }
}
