import AppKit
import Foundation
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct PluginUpgradeTests {
    private let suite = "EchoLens.Upgrade.\(UUID())"
    private let root = URL.temporaryDirectory.appending(path: "EchoLens-Upgrade-\(UUID())")
    private var directory: URL { root.appending(path: "Installed") }
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    private func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func registry() -> QuickActionPlugins {
        QuickActionPlugins(defaults: defaults, installed: [], directory: directory)
    }

    private func fixture(_ version: String, id: String = "com.example.tool", keyword: String = "convert",
                         fields: [PluginSetting] = [], binary: String = "/bin/cat") throws -> URL {
        let folder = root.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let command = PluginCommand(keyword: keyword, name: "Tool", localizedNames: nil, example: "Echo")
        let manifest = PluginManifest(protocolVersion: 1, id: id, name: "Tool", localizedNames: nil,
                                      version: version, commands: [command],
                                      settings: fields.isEmpty ? nil : [.init(name: "Display", fields: fields)])
        try JSONEncoder().encode(manifest).write(to: folder.appending(path: "plugin.json"))
        try FileManager.default.copyItem(at: URL(filePath: binary), to: folder.appending(path: "plugin"))
        return folder
    }

    @Test func localLogoSurvivesUpgradeButNotRemovalOrReimport() async throws {
        defer { cleanUp() }
        let plugins = registry()
        let source = try PluginLogoTests.source(in: root)
        let first = try fixture("1.0")
        try await plugins.install(from: first)
        let original = try #require(plugins.installed.first)
        try await plugins.setLogo(from: source, for: original)
        let logo = try #require(plugins.installed.first?.logo)
        let next = try fixture("1.1", keyword: "next", binary: "/bin/echo")
        try await plugins.install(from: next)
        let updated = try #require(plugins.installed.first)
        #expect(updated.logo === logo)
        #expect(updated.external?.token != original.external?.token)
        #expect(registry().installed.first?.logo?.file == logo.file)
        #expect(!plugins.isEnabled(updated))
        let state = AppState(defaults: defaults, plugins: [], pluginDirectory: directory)
        let actions = QuickActionsModel(state: state)
        let command = try #require(updated.external?.manifest.commands.first)
        #expect(actions.logo(for: .plugin(command))?.file == logo.file)
        try plugins.remove(updated)
        #expect(!FileManager.default.fileExists(atPath: logo.file.path))
        #expect(FileManager.default.fileExists(atPath: source.path))
        try await plugins.install(from: first)
        #expect(plugins.installed.first?.logo == nil)
    }

    private func toggle(_ key: String, _ value: Bool) -> PluginSetting {
        .init(key: key, type: .toggle, name: key, defaultValue: String(value))
    }

    private func choice(_ key: String, _ options: [String]) -> PluginSetting {
        .init(key: key, type: .choice, name: key, defaultValue: options[0],
              options: options.map { .init(value: $0, name: $0) })
    }

    private var files: [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()) ?? []
    }

    @Test func newerVersionKeepsOrderEffectiveValuesAndDisabledState() async throws {
        defer { cleanUp() }
        let plugins = registry()
        let before = [toggle("active", false), toggle("fixed", true), toggle("gone", true),
                      choice("zone", ["utc", "local"]), choice("mode", ["a", "b"])]
        try await plugins.install(from: fixture("1.9", fields: before))
        try await plugins.install(from: fixture("1.0", id: "com.example.other", keyword: "other"))
        let original = plugins.installed[0]
        plugins.setValue("true", key: "active", for: original)
        plugins.setValue("local", key: "zone", for: original)
        plugins.setValue("b", key: "mode", for: original)
        plugins.setValue("false", key: "gone", for: original)
        let after = [choice("zone", ["asia", "local"]), toggle("fixed", false), toggle("active", false),
                     choice("mode", ["a", "c"]), toggle("added", true)]
        let newer = try fixture("1.10.0", keyword: "format", fields: after, binary: "/bin/echo")
        let review = await PluginImportSession(folders: [newer], plugins: plugins)
        await review.check()
        #expect(review.items.first?.plan?.incompatibleSettings == ["gone", "mode"])
        try await snapshot(review, "changes")
        await review.apply(trustingUpdates: false)
        let updated = try #require(plugins.installed.first)
        #expect(plugins.installed.map(\.id) == [original.id, "external.com.example.other"])
        #expect(!plugins.isEnabled(updated) && plugins.activeCommands.isEmpty)
        #expect(updated.external?.manifest.version == "1.10.0")
        #expect(updated.external?.digest != original.external?.digest)
        #expect(updated.values == ["active": "true", "fixed": "true", "zone": "local", "mode": "a", "added": "true"])
        #expect(registry().installed.first?.values == updated.values)
        #expect(files.count == 2)
    }

    @Test func trustIsConfirmedAndOnlyTheNewCopyCanChangeSettings() async throws {
        defer { cleanUp() }
        let plugins = registry()
        let fields = [toggle("enabled", true)]
        try await plugins.install(from: fixture("1.1.0", fields: fields))
        let old = plugins.installed[0]
        plugins.setEnabled(true, for: old)
        let enabled = try #require(plugins.installed[0].external)
        let originalFiles = files
        let update = try fixture("1.1.2", keyword: "rename", fields: fields, binary: "/bin/echo")
        var prompts = 0
        do {
            try await plugins.install(from: update) { current, _ in
                prompts += 1
                #expect(current == enabled)
                return false
            }
            Issue.record("A declined update must not be applied")
        } catch is CancellationError {}
        #expect(files == originalFiles && registry().activeCommands == enabled.manifest.commands)
        let revision = plugins.settingsRevision
        let result = try await plugins.install(from: update) { current, new in
            prompts += 1
            #expect(current.enabled && new.manifest.version == "1.1.2")
            plugins.setValue("false", key: "enabled", for: old)
            return true
        }
        let upgraded = try #require(plugins.installed.first)
        #expect(prompts == 2 && result.id == old.id && result.result == .updated)
        #expect(plugins.isEnabled(upgraded) && plugins.settingsRevision > revision)
        #expect(plugins.activeCommands.map(\.keyword) == ["rename"])
        #expect(upgraded.values["enabled"] == "false" && registry().installed.first?.values == upgraded.values)
        #expect(defaults.object(forKey: old.settingsKey) == nil && files.count == 1)
        #expect(!FileManager.default.fileExists(atPath: enabled.executable(in: directory).path))
        plugins.setEnabled(false, for: old)
        plugins.resetSettings(for: old)
        try plugins.remove(old)
        #expect(plugins.isEnabled(upgraded) && plugins.installed[0].values["enabled"] == "false")
        #expect(registry().activeCommands == plugins.activeCommands)
    }

    @Test func rejectsDowngradeCommandCollisionInvalidBinaryAndModifiedSameVersion() async throws {
        defer { cleanUp() }
        let plugins = registry()
        try await plugins.install(from: fixture("1.10"))
        try await plugins.install(from: fixture("4.1", id: "com.example.other", keyword: "taken"))
        let original = plugins.installed.compactMap(\.external)
        let oldFiles = files
        let bad = try fixture("2.0")
        try Data("invalid".utf8).write(to: bad.appending(path: "plugin"))
        await #expect(throws: PluginError.binary) { try await plugins.install(from: bad) }
        await #expect(throws: PluginError.conflict) {
            try await plugins.install(from: fixture("1.11", keyword: "taken"))
        }
        await #expect(throws: PluginError.conflict) {
            try await plugins.install(from: fixture("1.11", id: "com.example.new"))
        }
        await #expect(throws: PluginError.olderVersion) { try await plugins.install(from: fixture("1.9.999")) }
        await #expect(throws: PluginError.versionInUse) {
            try await plugins.install(from: fixture("1.10.0", binary: "/bin/echo"))
        }
        #expect(plugins.installed.compactMap(\.external) == original)
        #expect(registry().installed.compactMap(\.external) == original && files == oldFiles)
        for old in original { _ = try old.checkedExecutable(in: directory) }
    }

    @Test func changesDuringApprovalDiscardOnlyTheStagedCopy() async throws {
        defer { cleanUp() }
        let plugins = registry()
        try await plugins.install(from: fixture("1.0"))
        let old = plugins.installed[0]
        plugins.setEnabled(true, for: old)
        let staged = try fixture("2.0")
        let oldFiles = files
        await #expect(throws: PluginError.changed) {
            try await plugins.install(from: staged) { _, _ in
                plugins.setEnabled(false, for: old)
                return true
            }
        }
        #expect(!plugins.isEnabled(old) && files == oldFiles)
        plugins.setEnabled(true, for: old)
        await #expect(throws: PluginError.changed) {
            try await plugins.install(from: staged) { _, _ in
                try? FileManager.default.removeItem(at: staged.appending(path: "plugin"))
                try? FileManager.default.copyItem(at: URL(filePath: "/bin/echo"), to: staged.appending(path: "plugin"))
                return true
            }
        }
        #expect(plugins.isEnabled(old) && files == oldFiles)
        #expect(registry().installed.first?.external?.manifest.version == "1.0")
    }

    @Test func oldFieldsDoNotLeakIntoNewTypesAndIdenticalCopyCanRepairDamage() async throws {
        defer { cleanUp() }
        let plugins = registry()
        try await plugins.install(from: fixture("1.0", fields: [toggle("flag", false)]))
        let old = plugins.installed[0]
        plugins.setValue("true", key: "flag", for: old)
        let update = try fixture("1.0.1", fields: [choice("flag", ["custom", "true", "false"])])
        #expect(try await plugins.prepareImport(from: update).incompatibleSettings == ["flag"])
        try await plugins.install(from: update)
        let current = plugins.installed[0]
        #expect(current.values["flag"] == "custom")
        plugins.setValue("false", key: "flag", for: current)
        let record = try #require(current.external)
        try record.deleteCopy(in: directory)
        let repair = try await plugins.install(from: update)
        #expect(repair.result == .updated && files.count == 1)
        let recovered = try #require(registry().installed.first)
        #expect(recovered.values["flag"] == "false")
        _ = try recovered.external?.checkedExecutable(in: directory)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_DEMO_PLUGINS"] != nil))
    func bundledUpdatesPreserveEveryOptionAndInvalidatePreviousResults() async throws {
        defer { cleanUp() }
        let env = ProcessInfo.processInfo.environment
        let current = URL(filePath: try #require(env["ECHOLENS_DEMO_PLUGINS"]))
        let first = AppState(defaults: defaults, plugins: [], pluginDirectory: directory)
        let plugins = first.quickActionPlugins
        let options = [
            ("GoBrowser", ["autoHTTPS": "false", "language": "zh-CN", "exact": "true"]),
            ("RustTools", ["jsonFirst": "compact", "fields": "false", "uppercase": "false"]),
            ("SwiftTime", ["zone": "UTC", "iso": "false", "unit": "ms"])
        ]
        for (name, values) in options {
            let folder: URL
            if let previous = env["ECHOLENS_PREVIOUS_PLUGINS"] {
                folder = URL(filePath: previous).appending(path: name)
            } else {
                folder = root.appending(path: name)
                try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: current.appending(path: name), to: folder)
                let json = folder.appending(path: "plugin.json")
                var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: json)) as? [String: Any])
                object["version"] = "0.0"
                try JSONSerialization.data(withJSONObject: object).write(to: json)
            }
            try await plugins.install(from: folder)
            let plugin = try #require(plugins.installed.last)
            for (key, value) in values { plugins.setValue(value, key: key, for: plugin) }
            plugins.setEnabled(true, for: plugin)
        }
        let old = plugins.installed
        let actions = QuickActionsModel(state: first)
        actions.begin(.button)
        defer { actions.end() }
        actions.edit("/base 255", composing: false)
        try await settle(actions)
        try #require(actions.selection?.title == "0xff")
        let packages = env["ECHOLENS_PACKAGE_FIXTURES"].map { URL(filePath: $0) }
        func updateSource(_ name: String) -> URL {
            packages?.appending(path: name + ".elpk") ?? current.appending(path: name)
        }
        let sources = packages == nil ? [current] : options.map { updateSource($0.0) }
        let importReview = await PluginImportSession(folders: sources, plugins: plugins)
        await importReview.check()
        #expect(importReview.needsTrust && importReview.selection.count == 3)
        try await snapshot(importReview, "updates")
        var confirmed = 0
        for (name, _) in options.reversed() {
            let result = try await plugins.install(from: updateSource(name)) { old, next in
                confirmed += 1
                #expect(old.manifest.id == next.manifest.id)
                #expect(next.previous == old && next.requiresTrust)
                #expect(next.result == .updated)
                return true
            }
            #expect(result.result == .updated)
        }
        #expect(confirmed == 3 && files.count == 3)
        #expect(actions.confirm(.activate) == nil)
        try await settle(actions)
        #expect(actions.selection?.title == "0xff")
        let reopened = AppState(defaults: defaults, plugins: [], pluginDirectory: directory)
        let installed = reopened.quickActionPlugins.installed
        #expect(installed.map(\.id) == old.map(\.id))
        #expect(installed.map(\.values) == options.map(\.1))
        #expect(installed.allSatisfy { $0.external?.enabled == true })
        #expect(old.allSatisfy { defaults.object(forKey: $0.settingsKey) == nil })
        let fresh = QuickActionsModel(state: reopened)
        fresh.begin(.button)
        defer { fresh.end() }
        fresh.edit("/ts 2023-11-14 22:13:20", composing: false)
        try await settle(fresh)
        #expect(fresh.selection?.title == "1700000000000" && !fresh.results.contains { $0.title.hasSuffix("Z") })
        fresh.edit(#"/json {"answer":42}"#, composing: false)
        try await settle(fresh)
        #expect(fresh.selection?.title == #"{"answer":42}"# && fresh.results.count == 2)
        fresh.edit("/google C++", composing: false)
        try await settle(fresh)
        guard case .browser(let link) = fresh.selection else { throw PluginError.output }
        #expect(link.url.absoluteString == "https://www.google.com/search?hl=zh-CN&q=%22C%2B%2B%22")
        fresh.edit("/open example.org", composing: false)
        try await settle(fresh)
        #expect(fresh.selection == nil && fresh.feedback != nil)
    }

    private func settle(_ model: QuickActionsModel) async throws {
        let timeout = ContinuousClock.now + .seconds(4)
        while model.isSearching && ContinuousClock.now < timeout { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!model.isSearching)
    }

    @Test func reviewDoesNotWriteAndConflictingSelectionsCanBeSwapped() async throws {
        defer { cleanUp() }
        let plugins = registry()
        let one = try fixture("1.0")
        let two = try fixture("2.0", id: "com.example.alternative")
        let unsupported = root.appending(path: "Archive.zip")
        let review = await PluginImportSession(folders: [one, two, unsupported, one], plugins: plugins)
        await review.check()
        try #require(review.phase == .review && review.items.count == 3)
        #expect(review.selection == [one] && review.conflicts(review.items[1]))
        #expect(review.items.last?.error != nil && files.isEmpty && registry().installed.isEmpty)
        review.select(review.items[1], true)
        #expect(review.selection == [one])
        review.select(review.items[0], false)
        review.select(review.items[1], true)
        #expect(review.selection == [two] && review.conflicts(review.items[0]))
        try await snapshot(review, "conflict")
        await review.apply(trustingUpdates: false)
        #expect(review.phase == .finished && review.successful.count == 1 && review.hasErrors)
        #expect(!review.conflicts(review.items[0]) && review.items[0].installedID == nil)
        #expect(files.count == 1 && registry().installed.first?.id == "external.com.example.alternative")
        #expect(plugins.activeCommands.isEmpty)
        try await snapshot(review, "results")
    }

    @Test func sourceChangeDuringReviewDoesNotAffectSiblingsOrTrust() async throws {
        defer { cleanUp() }
        let plugins = registry()
        let original = try fixture("1.0")
        try await plugins.install(from: original)
        let tool = plugins.installed[0]
        plugins.setEnabled(true, for: tool)
        let newer = try fixture("1.1", binary: "/bin/echo")
        let other = try fixture("2.0", id: "com.example.second", keyword: "other")
        let review = await PluginImportSession(folders: [newer, other], plugins: plugins)
        await review.check()
        #expect(review.needsTrust && review.containsNew && review.selection.count == 2)
        await review.apply(trustingUpdates: false)
        #expect(plugins.installed.count == 1 && review.phase == .review)
        let manifest = newer.appending(path: "plugin.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String: Any])
        object["version"] = "1.2"
        try JSONSerialization.data(withJSONObject: object).write(to: manifest)
        await review.apply(trustingUpdates: true)
        #expect(review.successful.count == 1 && review.hasErrors)
        #expect(plugins.installed[0].external?.manifest.version == "1.0" && plugins.isEnabled(tool))
        #expect(files.count == 2 && registry().installed.count == 2)
    }

    @Test func collectionReviewUsesOneLevelAndRequiresRealPackages() async throws {
        defer { cleanUp() }
        let plugins = registry()
        let first = try fixture("1.0", id: "com.example.one")
        let second = try fixture("1.0", id: "com.example.two", keyword: "second")
        let other = try fixture("1.0", id: "com.example.three", keyword: "third")
        let wrapped = root.appending(path: "Collection")
        try FileManager.default.createDirectory(at: wrapped, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: first, to: wrapped.appending(path: "First"))
        try FileManager.default.moveItem(at: second, to: wrapped.appending(path: "Second"))
        let review = await PluginImportSession(folders: [wrapped], plugins: plugins)
        await review.check()
        #expect(review.selection.count == 2 && !review.hasErrors && files.isEmpty)
        try FileManager.default.createSymbolicLink(at: wrapped.appending(path: "Other"), withDestinationURL: other)
        let rejected = await PluginImportSession(folders: [wrapped], plugins: plugins)
        await rejected.check()
        #expect(rejected.selection.isEmpty && rejected.hasErrors)
        await review.apply(trustingUpdates: false)
        #expect(registry().installed.map(\.id) == ["external.com.example.one", "external.com.example.two"])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_DEMO_PLUGINS"] != nil))
    func reviewRealCollectionAndSkipIdenticalPackages() async throws {
        defer { cleanUp() }
        let current = URL(filePath: try #require(ProcessInfo.processInfo.environment["ECHOLENS_DEMO_PLUGINS"]))
        let plugins = registry()
        let review = await PluginImportSession(folders: [current], plugins: plugins)
        await review.check()
        try #require(review.phase == .review && review.items.count == 3 && review.selection.count == 3)
        #expect(review.containsNew && !review.needsTrust && files.isEmpty)
        try await snapshot(review, "collection")
        let first = await PluginImportSession(folders: [review.items[0].folder], plugins: plugins)
        await first.check()
        try await snapshot(first, "single")
        await review.apply(trustingUpdates: false)
        #expect(review.successful.count == 3 && !review.hasErrors && plugins.activeCommands.isEmpty)
        let installedFiles = files
        let again = await PluginImportSession(folders: [current], plugins: plugins)
        await again.check()
        #expect(again.selection.isEmpty && !again.hasErrors && again.items.count == 3)
        #expect(again.items.allSatisfy { $0.plan?.result == .unchanged })
        #expect(installedFiles == files && files.count == 3)
        try await snapshot(again, "current")
    }

    @Test func mixedSelectionUpdatesOnlyTheReviewedItems() async throws {
        defer { cleanUp() }
        let plugins = registry()
        try await plugins.install(from: fixture("1.0"))
        let tool = plugins.installed[0]
        plugins.setEnabled(true, for: tool)
        let current = try fixture("1.0", id: "com.example.old", keyword: "prior")
        try await plugins.install(from: current)
        let next = try fixture("1.1")
        let fresh = try fixture("2.0", id: "com.example.new", keyword: "fresh")
        let review = await PluginImportSession(folders: [next, current, fresh], plugins: plugins)
        await review.check()
        try #require(review.items.count == 3 && review.needsTrust && review.containsNew)
        #expect(review.selection == [next, fresh] && !review.items[1].canImport)
        try await snapshot(review, "mixed")
        review.select(review.items[0], false)
        #expect(!review.needsTrust && review.selection == [fresh])
        review.select(review.items[1], true)
        await review.apply(trustingUpdates: false)
        #expect(review.successful.map(\.id) == [fresh])
        #expect(plugins.isEnabled(tool) && plugins.installed[0].external?.manifest.version == "1.0")
        #expect(plugins.installed.last?.external?.enabled == false)
        await review.apply(trustingUpdates: true)
        #expect(plugins.installed.count == 3 && files.count == 3)
    }

    @Test func nativeSheetOpensNewPluginThenRequiresExplicitUpdateApproval() async throws {
        defer { cleanUp() }
        _ = NSApplication.shared
        let plugins = registry()
        let first = try fixture("1.0")
        let next = try fixture("1.1.2")
        var opened: [String?] = []
        for folder in [first, next] {
            let session = await PluginImportSession(folders: [folder], plugins: plugins)
            await session.check()
            try #require(session.selection == [folder] && session.needsTrust == (folder == next))
            let view = NSHostingView(rootView: PluginImportSheet(session: session, chooseAgain: {}) { opened.append($0) })
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 400),
                                  styleMask: .borderless, backing: .buffered, defer: false)
            window.contentView = view
            window.isExcludedFromWindowsMenu = true
            window.alphaValue = 0
            window.setFrameOrigin(CGPoint(x: -30000, y: -30000))
            window.orderFront(nil)
            defer {
                window.orderOut(nil)
                window.contentView = nil
            }
            try await Task.sleep(for: .milliseconds(65))
            window.setContentSize(view.fittingSize)
            view.layoutSubtreeIfNeeded()
            if session.needsTrust {
                let enter = try #require(NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                    isARepeat: false, keyCode: 36))
                _ = window.performKeyEquivalent(with: enter)
                try await Task.sleep(for: .milliseconds(80))
                try #require(session.phase == .review && plugins.installed[0].external?.manifest.version == "1.0")
            }
            try clickPluginReviewButton(in: window)
            let deadline = ContinuousClock.now + .seconds(3)
            while session.phase != .finished && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(15))
            }
            try #require(session.successful.count == 1 && plugins.installed.count == 1)
            if folder == first {
                #expect(opened == [plugins.installed[0].id] && plugins.activeCommands.isEmpty)
                plugins.setEnabled(true, for: plugins.installed[0])
            }
        }
        #expect(opened == ["external.com.example.tool", nil])
        #expect(plugins.installed[0].external?.manifest.version == "1.1.2" && plugins.isEnabled(plugins.installed[0]))
    }

    @Test(arguments: [false, true])
    func droppingPluginPresentsReadOnlyReviewBeforeOpeningNewPlugin(singleFile: Bool) async throws {
        defer { cleanUp() }
        _ = NSApplication.shared
        let state = AppState(defaults: defaults, pluginDirectory: directory)
        let window = pluginSettingsWindow(state: state, defaults: defaults)
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            window.orderOut(nil)
            window.contentView = nil
        }
        try await Task.sleep(for: .milliseconds(120))
        let view = try #require(window.contentView)
        view.layoutSubtreeIfNeeded()
        var file = try fixture("1.0")
        if singleFile {
            let data = try PluginPackageTests.bytes(manifest: Data(contentsOf: file.appending(path: "plugin.json")),
                                                    executable: Data(contentsOf: file.appending(path: "plugin")))
            file = root.appending(path: "Tool.elpk")
            try data.write(to: file)
        }
        let drag = FileDrag(window: window, file: file)
        defer { drag.draggingPasteboard.releaseGlobally() }
        drag.draggingLocation = NSPoint(x: 485, y: 290)
        let target = try #require(drag.destination(in: view))
        try #require(target.draggingEntered(drag).contains(.copy))
        try #require(target.prepareForDragOperation(drag))
        try #require(target.performDragOperation(drag))
        target.concludeDragOperation(drag)
        let deadline = ContinuousClock.now + .seconds(3)
        while (window.attachedSheet?.frame.height ?? 0) < 210 && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let sheet = try #require(window.attachedSheet)
        #expect(WindowID.isSettingsWindow(window) && !WindowID.isSettingsWindow(sheet))
        try #require(files.isEmpty && state.quickActionPlugins.installed.allSatisfy { $0.external == nil })
        try await Task.sleep(for: .milliseconds(180))
        try clickPluginReviewButton(in: sheet)
        let finish = ContinuousClock.now + .seconds(3)
        while window.attachedSheet != nil && ContinuousClock.now < finish {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(window.attachedSheet == nil && files.count == 1)
        #expect(state.pluginSettingsID == "external.com.example.tool")
        #expect(state.quickActionPlugins.activeCommands.isEmpty)
    }

    private func snapshot(_ session: PluginImportSession, _ name: String) async throws {
        guard let path = ProcessInfo.processInfo.environment["ECHOLENS_SETTINGS_SNAPSHOT"] else { return }
        _ = NSApplication.shared
        let directory = URL(filePath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (appearance, suffix) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            try await MenuBarPanelSnapshotTests().renderSnapshot(
                PluginImportSheet(session: session, chooseAgain: {}, finish: { _ in }),
                width: 540, appearanceName: appearance,
                to: directory.appending(path: "import-\(name)-\(suffix).png"))
        }
    }
}

@MainActor
func pluginSettingsWindow(state: AppState, defaults: UserDefaults) -> NSWindow {
    let hotkeys = HotkeyManager(defaults: defaults, activatesHotKeys: false)
    let view = NSHostingView(rootView: SettingsView(selection: .constant(.plugins))
        .environment(state).environment(hotkeys).frame(width: 812, height: 664))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 812, height: 664),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.identifier = NSUserInterfaceItemIdentifier(WindowID.settings)
    window.contentView = view
    window.isExcludedFromWindowsMenu = true
    window.alphaValue = 0
    window.setFrameOrigin(CGPoint(x: -30000, y: -30000))
    window.orderBack(nil)
    return window
}

@MainActor
func clickPluginReviewButton(in window: NSWindow, at location: NSPoint = NSPoint(x: 490, y: 33)) throws {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let click = try #require(NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        window.sendEvent(click)
    }
}
