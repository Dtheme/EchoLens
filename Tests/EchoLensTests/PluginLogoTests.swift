import AppKit
import SwiftUI
import Testing
import UniformTypeIdentifiers
@testable import EchoLens

@MainActor
struct PluginLogoTests {
    private let root = URL.temporaryDirectory.appending(path: "EchoLens-Logos-\(UUID())")
    private let suite = "EchoLens.Logos.\(UUID())"
    private var directory: URL { root.appending(path: "Plugins") }
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private var files: FileManager { .default }

    private func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
        try? files.removeItem(at: root)
    }

    static func source(in folder: URL, type: NSBitmapImageRep.FileType = .png) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let original = folder.appending(path: UUID().uuidString + (type == .png ? ".png" : ".jpg"))
        let context = try #require(CGContext(data: nil, width: 768, height: 384, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(NSColor.systemIndigo.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 768, height: 384))
        context.setFillColor(NSColor.white.cgColor)
        context.fillEllipse(in: CGRect(x: 288, y: 96, width: 192, height: 192))
        let rep = NSBitmapImageRep(cgImage: try #require(context.makeImage()))
        try #require(rep.representation(using: type, properties: [:])).write(to: original)
        return original
    }

    @Test func persistsOnlyThumbnailAndKeepsTheOriginalIndependent() async throws {
        defer { cleanUp() }
        let original = try Self.source(in: root, type: .jpeg)
        let state = AppState(defaults: defaults, pluginDirectory: directory)
        let plugins = state.quickActionPlugins
        let calculator = try #require(plugins.installed.first { $0.icon == .calculator })
        let revision = plugins.settingsRevision
        try await plugins.setLogo(from: original, for: calculator)
        let logo = try #require(plugins.installed.first { $0.id == calculator.id }?.logo)
        #expect(logo.image?.width == 256 && logo.image?.height == 128)
        #expect(logo.file.pathExtension == "png")
        #expect(try Data(contentsOf: logo.file).starts(with: [137, 80, 78, 71]))
        #expect(plugins.settingsRevision == revision)
        #expect(QuickTranslationModel(state: state).calculatorLogo === logo)
        let actions = QuickActionsModel(state: state)
        actions.begin(.slash)
        actions.edit("3+4", composing: false)
        let value = try #require(actions.selection)
        #expect(actions.logo(for: value) === logo)
        #expect(actions.logo(for: .command(.doc)) == nil)
        try files.removeItem(at: original)

        let restored = QuickActionPlugins(defaults: defaults, directory: directory)
        let current = try #require(restored.installed.first { $0.icon == .calculator })
        let saved = try #require(current.logo)
        await saved.loadIfNeeded()
        #expect(saved.image?.width == 256 && saved.file == logo.file)
        #expect(restored.installed.filter { $0.logo != nil }.count == 1)
        try await restored.setLogo(from: nil, for: current)
        #expect(!files.fileExists(atPath: saved.file.path))
        #expect(QuickActionPlugins(defaults: defaults, directory: directory).installed.allSatisfy { $0.logo == nil })
    }

    @Test func failedAndStaleReplacementsKeepTheLastGoodLogo() async throws {
        defer { cleanUp() }
        let source = try Self.source(in: root)
        let plugins = QuickActionPlugins(defaults: defaults, directory: directory)
        let old = try #require(plugins.installed.first)
        try await plugins.setLogo(from: source, for: old)
        let current = try #require(plugins.installed.first)
        let good = try #require(current.logo)
        await #expect(throws: PluginError.self) { try await plugins.setLogo(from: source, for: old) }
        let invalid = root.appending(path: "broken.png")
        try Data("not an image".utf8).write(to: invalid)
        await #expect(throws: CocoaError.self) { try await plugins.setLogo(from: invalid, for: current) }
        let large = try FileHandle(forWritingTo: invalid)
        try large.truncate(atOffset: 20 * 1024 * 1024 + 1)
        try large.close()
        await #expect(throws: CocoaError.self) { try await plugins.setLogo(from: invalid, for: current) }
        #expect(plugins.installed.first?.logo === good)
        #expect(try files.contentsOfDirectory(atPath: good.file.deletingLastPathComponent().path).count == 1)
        try await plugins.setLogo(from: source, for: current)
        #expect(!files.fileExists(atPath: good.file.path))
        let replacement = try #require(plugins.installed.first?.logo)
        try Data("damaged".utf8).write(to: replacement.file)
        let restored = QuickActionPlugins(defaults: defaults, directory: directory)
        let saved = try #require(restored.installed.first)
        await saved.logo?.loadIfNeeded()
        #expect(saved.logo?.image == nil)
        try await restored.setLogo(from: nil, for: saved)
        #expect(files.fileExists(atPath: source.path))
    }

    @Test(.enabled(if: Bundle.main.bundleURL.pathExtension == "app"))
    func logoButtonOffersOneImageAndCancelKeepsTheDefault() async throws {
        defer { cleanUp() }
        _ = NSApplication.shared
        let state = AppState(defaults: defaults, pluginDirectory: directory)
        let plugin = try #require(state.quickActionPlugins.installed.first { $0.usesSearchFolders })
        let window = pluginSettingsWindow(state: state, defaults: defaults)
        defer {
            (window.attachedSheet as? NSOpenPanel)?.cancel(nil)
            window.orderOut(nil)
            window.contentView = nil
        }
        state.pluginSettingsID = plugin.id
        try await Task.sleep(for: .milliseconds(200))
        window.contentView?.layoutSubtreeIfNeeded()
        try clickPluginReviewButton(in: window, at: NSPoint(x: 230, y: 562))
        let deadline = ContinuousClock.now + .seconds(4)
        while window.attachedSheet == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(30))
        }
        let panel = try #require(window.attachedSheet as? NSOpenPanel)
        #expect(panel.canChooseFiles && !panel.canChooseDirectories && !panel.allowsMultipleSelection)
        #expect(Set(panel.allowedContentTypes) == Set(PluginLogo.types))
        panel.cancel(nil)
        try await Task.sleep(for: .milliseconds(250))
        #expect(state.quickActionPlugins.installed.first { $0.id == plugin.id }?.logo == nil)
        #expect(!files.fileExists(atPath: directory.path))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_SETTINGS_SNAPSHOT"] != nil))
    func fileSearchAndCustomIconSnapshots() async throws {
        defer { cleanUp() }
        _ = NSApplication.shared
        let output = URL(filePath: try #require(ProcessInfo.processInfo.environment["ECHOLENS_SETTINGS_SNAPSHOT"]))
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        let state = AppState(defaults: defaults, pluginDirectory: directory)
        let hotkeys = HotkeyManager(defaults: defaults, activatesHotKeys: false)
        let plugins = state.quickActionPlugins
        let plugin = try #require(plugins.installed.first { $0.usesSearchFolders })
        #expect(plugin.fields.first?.displayHint == nil)
        let renderer = MenuBarPanelSnapshotTests()
        func render(_ name: String, width: CGFloat, appearance: NSAppearance.Name) async throws {
            try await renderer.renderSnapshot(
                SettingsView(selection: .constant(.plugins)).environment(state).environment(hotkeys)
                    .defaultAppStorage(defaults).frame(width: width, height: 680),
                width: width, appearanceName: appearance, to: output.appending(path: "\(name).png"))
        }
        state.searchFolders = [.desktop]
        state.pluginSettingsID = plugin.id
        try await render("files-default", width: 812, appearance: .darkAqua)
        #expect(state.chooseFullDiskAccess(openSettings: { true }))
        try await plugins.setLogo(from: Self.source(in: root), for: plugin)
        state.pluginSettingsID = plugin.id
        try await render("files-custom", width: 660, appearance: .aqua)
        state.pluginSettingsID = nil
        try await render("library-custom", width: 812, appearance: .darkAqua)
    }

    @Test func refusesLinkedLogoDirectory() async throws {
        defer { cleanUp() }
        let image = try Self.source(in: root)
        let other = root.appending(path: "Other")
        try files.createDirectory(at: other, withIntermediateDirectories: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: directory.appending(path: "Logos"), withDestinationURL: other)
        let plugins = QuickActionPlugins(defaults: defaults, directory: directory)
        let plugin = try #require(plugins.installed.first)
        await #expect(throws: (any Error).self) { try await plugins.setLogo(from: image, for: plugin) }
        #expect(try files.contentsOfDirectory(atPath: other.path).isEmpty)
        #expect(plugins.installed.first?.logo == nil)
    }
}
