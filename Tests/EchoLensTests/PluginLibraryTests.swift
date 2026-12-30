import AppKit
import Carbon
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct PluginLibraryTests {
    private let suite = "EchoLens.Library.\(UUID().uuidString)"

    private func addDisabledTool(to defaults: UserDefaults) throws {
        let names = ["json", "url", "case", "base"]
        let commands = names.map {
            PluginCommand(keyword: $0, name: "Convert " + $0, localizedNames: nil, example: "hello")
        }
        let manifest = PluginManifest(protocolVersion: 1, id: "com.example.plugin", name: "My toolkit",
                                      localizedNames: ["zh-Hans": "工具集"], version: "1.0", icon: "code",
                                      commands: commands)
        let record = ExternalPlugin(manifest: manifest, token: UUID(), digest: "fixture")
        defaults.set(try JSONEncoder().encode([record]), forKey: "externalQuickActionPlugins.v1")
    }

    @Test func disabledPluginsCanBeFoundByCommandWithoutBeingInvoked() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try addDisabledTool(to: defaults)
        let plugins = QuickActionPlugins(defaults: defaults)
        let plugin = try #require(plugins.installed.first { $0.external != nil })
        #expect(plugin.matchesLibraryQuery("/BASE"))
        #expect(plugin.matchesLibraryQuery("toolkit"))
        #expect(plugin.matchesLibraryQuery(plugin.title))
        #expect(plugin.matchesLibraryQuery("Convert url"))
        #expect(plugin.matchingCommands("/base").map(\.keyword) == ["base"])
        #expect(plugin.matchingCommands("").map(\.keyword) == ["json", "url", "case", "base"])
        #expect(!plugin.matchesLibraryQuery("hello"))
        #expect(plugins.activeCommands.isEmpty)
        #expect(!plugins.isEnabled(plugin))
    }

    @Test func navigateAndChangeSettingsInTheNativeLibrary() async throws {
        _ = NSApplication.shared
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try addDisabledTool(to: defaults)
        let state = AppState(defaults: defaults)
        let plugins = state.quickActionPlugins
        let calculator = try #require(plugins.installed.first { $0.id == "calculator" })
        let hotkeys = HotkeyManager(defaults: defaults, activatesHotKeys: false)
        let host = NSHostingView(rootView: SettingsView(selection: .constant(.plugins))
            .environment(state).environment(hotkeys)
            .frame(width: 812, height: 664))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 812, height: 664),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.isExcludedFromWindowsMenu = true
        window.alphaValue = 0
        window.setFrameOrigin(CGPoint(x: -30000, y: -30000))
        window.orderFront(nil)
        defer {
            window.makeFirstResponder(nil)
            window.orderOut(nil)
            window.contentView = nil
        }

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
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 1,
                    clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
                ))
                window.sendEvent(event)
            }
            try await settle()
        }

        func press(_ character: String, keyCode: Int, modifiers: NSEvent.ModifierFlags = .command) async throws {
            let key = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, characters: character, charactersIgnoringModifiers: character,
                isARepeat: false, keyCode: UInt16(keyCode)
            ))
            if modifiers.contains(.command) {
                try #require(window.performKeyEquivalent(with: key))
            } else {
                window.sendEvent(key)
            }
            try await settle()
        }
        try await settle()
        // At the default window size the card and its switch are separate hit targets.
        try await click(346, 138)
        try #require(state.pluginSettingsID == nil && !plugins.isEnabled(calculator))
        try await click(225, 157)
        try #require(state.pluginSettingsID == calculator.id)
        try await click(747, 284)
        try #require(plugins.installed.first?.values["inText"] == "false")
        try await click(629, 32)
        try #require(plugins.installed.first?.values["inText"] == "true")
        #expect(!plugins.isEnabled(calculator))
        try await press("[", keyCode: kVK_ANSI_LeftBracket)
        try #require(state.pluginSettingsID == nil)
        try await click(346, 138)
        try #require(plugins.isEnabled(calculator))

        try await press("f", keyCode: kVK_ANSI_F)
        let editor = try #require(window.firstResponder as? NSTextView)
        // Keep macOS language services independent of the keyboard navigation exercise.
        editor.enabledTextCheckingTypes = 0
        editor.insertText(" /BASE ", replacementRange: editor.selectedRange())
        try await settle()
        try await press("\r", keyCode: kVK_Return, modifiers: [])
        try #require(state.pluginSettingsID == "external.com.example.plugin")
        #expect(plugins.activeCommands.isEmpty)
        try await press("[", keyCode: kVK_ANSI_LeftBracket)
        try await press("f", keyCode: kVK_ANSI_F)
        let restored = try #require(window.firstResponder as? NSTextView)
        #expect(restored.string == " /BASE ")
        try await press("\u{1b}", keyCode: kVK_Escape, modifiers: [])
        try #require((window.firstResponder as? NSTextView)?.string == "")
        try await press("\r", keyCode: kVK_Return, modifiers: [])
        #expect(state.pluginSettingsID == nil && plugins.activeCommands.isEmpty)
    }
}
