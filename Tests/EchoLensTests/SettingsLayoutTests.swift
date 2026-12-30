import AppKit
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct SettingsLayoutTests {
    @Test func settingsSnapshotsWhenEnabled() async throws {
        guard let path = ProcessInfo.processInfo.environment["ECHOLENS_SETTINGS_SNAPSHOT"] else { return }
        _ = NSApplication.shared
        let suite = "EchoLens.SettingsPreview.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let output = URL(filePath: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let state = AppState(defaults: defaults)
        let hotkeys = HotkeyManager(defaults: defaults, activatesHotKeys: false)
        let renderer = MenuBarPanelSnapshotTests()

        func render(_ section: SettingsSection, _ name: String, width: CGFloat, height: CGFloat,
                    appearance: NSAppearance.Name = .darkAqua) async throws {
            try await renderer.renderSnapshot(
                SettingsView(selection: .constant(section)).environment(state).environment(hotkeys)
                    .defaultAppStorage(defaults).frame(width: width, height: height),
                width: width, appearanceName: appearance, to: output.appending(path: "\(name).png")
            )
        }

        state.translationEngine = .apple
        state.liveLanguageScope = .shared
        for section in SettingsSection.allCases where section != .appearance {
            try await render(section, "\(section.id)-dark", width: 812, height: 664)
            try await render(section, "\(section.id)-narrow", width: 660, height: 740, appearance: .aqua)
        }
        try await render(.general, "general-full", width: 980, height: 1080)
        try await render(.audio, "audio-full", width: 980, height: 1330)
        state.liveLanguageScope = .bySource
        try await render(.language, "language-sources", width: 660, height: 1050)
        let engine = TranslationEngine.custom
        let cachedKey = KeychainStore.get(engine.keychainAccount, lookup: { _ in (errSecItemNotFound, nil) })
        guard cachedKey == nil else { return }
        state.translationEngine = engine
        try await render(.translation, "translation-cloud", width: 812, height: 1190)
        try await render(.translation, "translation-cloud-narrow", width: 660, height: 1340, appearance: .aqua)
    }
}
