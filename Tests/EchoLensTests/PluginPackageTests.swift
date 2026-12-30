import AppKit
import CryptoKit
import Foundation
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct PluginPackageTests {
    private let suite = "EchoLens.Packages.\(UUID())"
    private let root = URL.temporaryDirectory.appending(path: "EchoLens-Packages-\(UUID())")
    private var directory: URL { root.appending(path: "Installed") }
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private var files: FileManager { .default }

    private func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
        try? files.removeItem(at: root)
    }

    private func registry() -> QuickActionPlugins {
        QuickActionPlugins(defaults: defaults, installed: [], directory: directory)
    }

    static func bytes(manifest: Data, executable: Data) -> Data {
        var data = Data([0x45, 0x4c, 0x50, 0x4b, 0, 0, 0, 1])
        for size in [manifest.count, executable.count] {
            for shift in [24, 16, 8, 0] { data.append(UInt8(truncatingIfNeeded: size >> shift)) }
        }
        data.append(manifest)
        data.append(executable)
        data.append(contentsOf: Array(SHA256.hash(data: data)))
        return data
    }

    private func sample(_ name: String = "primary", version: String = "1.0") throws -> URL {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let field = PluginSetting(key: "flag", type: .toggle, name: "Flag", defaultValue: "false")
        let command = PluginCommand(keyword: name, name: name, localizedNames: nil, example: "Echo")
        let manifest = PluginManifest(protocolVersion: 1, id: "org.example." + name, name: name, localizedNames: nil,
                                      version: version, commands: [command], settings: [.init(name: "Options", fields: [field])])
        let program = try Data(contentsOf: URL(filePath: "/bin/cat"))
        let url = root.appending(path: "测试 \(name)-\(version).elpk")
        try Self.bytes(manifest: JSONEncoder().encode(manifest), executable: program).write(to: url)
        return url
    }

    @Test func preservesDownloadMetadataAndInstallsIndependentlyOfOriginal() async throws {
        defer { cleanUp() }
        let url = try sample()
        let quarantine = "com.apple.quarantine"
        let value = Array("0081;67748580;EchoLensTest;00000000-0000-0000-0000-000000000001".utf8)
        try #require(setxattr(url.path, quarantine, value, value.count, 0, 0) == 0)
        let plugins = registry()
        let review = await PluginImportSession(folders: [url], plugins: plugins)
        await review.check()
        try #require(review.selection == [url] && !review.needsTrust && !review.hasErrors)
        #expect(!files.fileExists(atPath: directory.path))
        #expect(plugins.installed.isEmpty)
        await review.apply(trustingUpdates: false)
        let plugin = try #require(plugins.installed.first)
        try files.removeItem(at: url)
        let restored = try #require(registry().installed.first?.external)
        #expect(!restored.enabled && restored.id == plugin.id)
        let installed = try restored.checkedExecutable(in: directory)
        var result = [UInt8](repeating: 0, count: value.count)
        #expect(getxattr(installed.path, quarantine, &result, result.count, 0, 0) == value.count)
        #expect(result == value)
        #expect(try files.contentsOfDirectory(atPath: directory.path) == [restored.token.uuidString])
    }

    @Test func rejectsMalformedTruncatedOversizedAndUnknownPackages() async throws {
        defer { cleanUp() }
        let url = try sample()
        let good = try Data(contentsOf: url)
        var corrupted = good
        corrupted[31] ^= 1
        var declared = good
        declared.replaceSubrange(12..<16, with: [255, 255, 255, 255])
        let tooLong = Self.bytes(manifest: Data(repeating: 32, count: 16_385), executable: Data([1]))
        for bytes in [Data(), Data("PK".utf8), Data(good.dropFirst(1)), good.prefix(15), good.dropLast(),
                      good + Data([0]), corrupted, declared, tooLong] {
            try Data(bytes).write(to: url)
            await #expect(throws: PluginError.package) { _ = try await ExternalPlugin.inspect(url) }
        }
        var future = good
        future[7] = 2
        try future.write(to: url)
        await #expect(throws: PluginError.packageVersion) { _ = try await ExternalPlugin.inspect(url) }
        try Self.bytes(manifest: Data("{}".utf8), executable: Data([1])).write(to: url)
        await #expect(throws: PluginError.manifest) { _ = try await ExternalPlugin.inspect(url) }
        let end = 16 + Int(good[10]) * 256 + Int(good[11])
        try Self.bytes(manifest: Data(good[16..<end]), executable: Data("#!/bin/sh\n".utf8)).write(to: url)
        await #expect(throws: PluginError.binary) { _ = try await ExternalPlugin.inspect(url) }
        #expect(registry().installed.isEmpty)
    }

    @Test func linksAndNonFilesAreRejectedAndStagingIsRemovedOnFailure() async throws {
        defer { cleanUp() }
        let file = try sample()
        let link = root.appending(path: "link.elpk")
        try files.createSymbolicLink(at: link, withDestinationURL: file)
        await #expect(throws: PluginError.package) { _ = try await ExternalPlugin.inspect(link) }
        let pipe = root.appending(path: "pipe.elpk")
        try #require(mkfifo(pipe.path, 0o600) == 0)
        await #expect(throws: PluginError.package) { _ = try await ExternalPlugin.inspect(pipe) }
        var temporary: URL?
        do {
            try PluginPackage.withFolder(for: file) { folder in
                temporary = folder
                #expect(try Set(files.contentsOfDirectory(atPath: folder.path)) == ["plugin.json", "plugin"])
                throw CancellationError()
            }
        } catch is CancellationError {}
        let staged = try #require(temporary)
        #expect(!files.fileExists(atPath: staged.path))
    }

    @Test func updateRequiresTrustAndRejectsFilesChangedSinceReview() async throws {
        defer { cleanUp() }
        let plugins = registry()
        let first = try sample()
        try await plugins.install(from: first)
        let old = try #require(plugins.installed.first)
        plugins.setValue("true", key: "flag", for: old)
        plugins.setEnabled(true, for: old)
        let next = try sample(version: "1.1")
        let replacement = try sample(version: "2.0")
        let plan = try await plugins.prepareImport(from: next)
        #expect(plan.requiresTrust && plan.result == .updated)
        await #expect(throws: CancellationError.self) { _ = try await plugins.install(plan, trustingUpdate: false) }
        try Data(contentsOf: replacement).write(to: next, options: .atomic)
        await #expect(throws: PluginError.changed) { _ = try await plugins.install(plan, trustingUpdate: true) }
        #expect(try files.contentsOfDirectory(atPath: directory.path).count == 1)
        #expect(registry().installed.first?.external?.manifest.version == "1.0")
        let review = await PluginImportSession(folders: [next], plugins: plugins)
        await review.check()
        await review.apply(trustingUpdates: true)
        let current = try #require(registry().installed.first)
        #expect(current.external?.manifest.version == "2.0" && current.external?.enabled == true)
        #expect(current.values["flag"] == "true" && current.id == old.id)
        #expect(try await plugins.prepareImport(from: next).result == .unchanged)
        await #expect(throws: PluginError.olderVersion) { _ = try await plugins.prepareImport(from: first) }
    }

    @Test func queuesOnlyLocalPackagesOnceAndNeverChangesAnActiveSelection() throws {
        defer { cleanUp() }
        let state = AppState(defaults: defaults, plugins: [], pluginDirectory: directory)
        let first = try sample(), second = try sample("other")
        let upper = root.appending(path: "示例.ELPK")
        let remote = try #require(URL(string: "https://example.org/untrusted.elpk"))
        let nonlocal = try #require(URL(string: "file://not-local/package.elpk"))
        state.enqueuePluginFiles([first, first, remote, nonlocal, root, root.appending(path: "plugin.zip"), upper])
        #expect(state.takePluginFiles() == [first, upper])
        state.enqueuePluginFiles([first, second, second])
        #expect(state.takePluginFiles(excluding: [first]).isEmpty)
        #expect(state.takePluginFiles() == [second])
        #expect(state.pendingPluginImports.isEmpty && state.quickActionPlugins.installed.isEmpty)
    }

    // The command-line Swift Testing runner ends its async main loop when an open panel closes.
    @Test(arguments: Bundle.main.bundleURL.pathExtension == "app" ? [false, true] : [false])
    func pendingFilesPresentOneReviewAtATimeAcrossPluginDetails(detachedPicker: Bool) async throws {
        defer { cleanUp() }
        _ = NSApplication.shared
        let state = AppState(defaults: defaults, plugins: [], pluginDirectory: directory)
        let first = try sample(), second = try sample("other")
        if !detachedPicker { state.enqueuePluginFiles([first]) }
        let window = pluginSettingsWindow(state: state, defaults: defaults)
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.orderOut(nil)
            window.contentView = nil
        }

        func waitFor(_ condition: () -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            try #require(condition())
        }
        if detachedPicker {
            try await Task.sleep(for: .milliseconds(180))
            window.contentView?.layoutSubtreeIfNeeded()
            try clickPluginReviewButton(in: window, at: NSPoint(x: 762, y: 623))
            try await waitFor { window.attachedSheet is NSOpenPanel && window.attachedSheet?.isVisible == true }
            let panel = try #require(window.attachedSheet as? NSOpenPanel)
            #expect(panel.canChooseFiles && panel.canChooseDirectories && panel.allowsMultipleSelection)
            #expect(panel.allowedContentTypes.contains(PluginPackage.type))
            // Opening a document from Finder can remove the panel without calling cancel.
            window.endSheet(panel, returnCode: .cancel)
            try await waitFor { panel.sheetParent == nil && !panel.isVisible }
            state.enqueuePluginFiles([first])
        }
        for (index, name) in ["primary", "other"].enumerated() {
            try await waitFor { state.pendingPluginImports.isEmpty && (window.attachedSheet?.frame.height ?? 0) >= 210 }
            let sheet = try #require(window.attachedSheet)
            try await Task.sleep(for: .milliseconds(180))
            if index == 0 {
                state.enqueuePluginFiles([first, second])
                try await waitFor { state.pendingPluginImports == [second.standardizedFileURL] }
                #expect(window.attachedSheet === sheet && !files.fileExists(atPath: directory.path))
            }
            try #require(state.quickActionPlugins.installed.count == index)
            try clickPluginReviewButton(in: sheet)
            try await waitFor { state.pluginSettingsID == "external.org.example." + name && window.attachedSheet !== sheet }
        }
        #expect(state.quickActionPlugins.installed.count == 2 && state.quickActionPlugins.activeCommands.isEmpty)
        #expect(window.attachedSheet == nil && state.pendingPluginImports.isEmpty)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_SKILL_FIXTURES"] != nil))
    func agentBuiltPackagesImportDisabledAndMatchTheV1Contract() async throws {
        defer { cleanUp() }
        let source = URL(filePath: try #require(ProcessInfo.processInfo.environment["ECHOLENS_SKILL_FIXTURES"]))
        let languages = ["swift", "go", "rust"]
        let trusted = ProcessInfo.processInfo.environment["ECHOLENS_SKILL_PROGRAMS"]?.split(separator: ",").map(String.init)
        let packages = languages.map { source.appending(path: "\($0).elpk") }
        let plugins = registry()
        let session = await PluginImportSession(folders: packages, plugins: plugins)
        await session.check()
        try #require(session.selection.count == 3 && !session.hasErrors && !session.needsTrust)
        await session.apply(trustingUpdates: false)
        #expect(session.successful.count == 3)
        let restored = registry()
        #expect(restored.activeCommands.isEmpty && restored.installed.count == 3)
        for lang in languages {
            let id = "external.local.echolens.measure-" + lang
            let item = try #require(restored.installed.first { $0.id == id })
            #expect(item.values == ["includeBytes": "true"])
            #expect(!restored.isEnabled(item))
            let record = try #require(item.external)
            let command = try #require(record.manifest.commands.first)
            #expect(command.keyword == "measure-" + lang)
            _ = try record.checkedExecutable(in: directory)
            guard let trusted else { continue }
            try #require(trusted.contains(record.digest))
            restored.setEnabled(true, for: item)
            defer { restored.setEnabled(false, for: item) }
            let batch = try await PluginProcess.run(record, in: directory, command: command, query: "A🌍",
                                                    settings: item.values)
            #expect(batch.results.map(\.title) == ["2", "5"])
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_PACKAGE_FIXTURES"] != nil))
    func publishedPackagesMatchFolderInstallationAndSurviveRemovingDownload() async throws {
        defer { cleanUp() }
        let env = ProcessInfo.processInfo.environment
        let source = URL(filePath: try #require(env["ECHOLENS_PACKAGE_FIXTURES"]))
        let folders = URL(filePath: try #require(env["ECHOLENS_DEMO_PLUGINS"]))
        let names = ["SwiftTime", "GoBrowser", "RustTools"]
        let plugins = registry()
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        let urls = try names.map { name in
            let dest = root.appending(path: name + ".elpk")
            try files.copyItem(at: source.appending(path: name + ".elpk"), to: dest)
            return dest
        }
        let bad = root.appending(path: "broken.elpk")
        try Data("invalid".utf8).write(to: bad)
        let session = await PluginImportSession(folders: urls + [bad], plugins: plugins)
        await session.check()
        try #require(session.hasErrors && session.selection.count == 3)
        await session.apply(trustingUpdates: false)
        #expect(session.successful.count == 3 && plugins.activeCommands.isEmpty)
        for url in urls { try files.removeItem(at: url) }
        let restarted = registry()
        for name in names {
            let plan = try await restarted.prepareImport(from: folders.appending(path: name))
            #expect(plan.result == .unchanged && plan.manifest.version == "1.1.3")
        }
        #expect(restarted.installed.count == 3)
    }
}
