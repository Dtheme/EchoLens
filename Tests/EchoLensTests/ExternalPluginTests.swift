import AppKit
import Carbon
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct ExternalPluginTests {
    private let suite = "EchoLens.External.\(UUID().uuidString)"
    private let root = FileManager.default.temporaryDirectory.appending(path: "PluginTest-\(UUID().uuidString)")
    private var source: URL { root.appending(path: "Source") }
    private var destination: URL { root.appending(path: "Installed") }
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    private func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func state() -> AppState {
        AppState(defaults: defaults, plugins: [.calculator], pluginDirectory: destination)
    }

    private func makeFixture(_ name: String = "sample") throws {
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let command = PluginCommand(keyword: name, name: "Sample", localizedNames: nil, example: "Echo Lens")
        let manifest = PluginManifest(protocolVersion: 1, id: "com.example.sample", name: "Sample",
                                      localizedNames: nil, version: "1.0", commands: [command])
        try JSONEncoder().encode(manifest).write(to: source.appending(path: "plugin.json"))
        try FileManager.default.copyItem(at: URL(filePath: "/bin/cat"), to: source.appending(path: "plugin"))
    }

    @Test func rejectsUnversionedCommandsReservedNamesAndControlCharacters() {
        func manifest(_ command: String, version: Int = 1, count: Int = 1) -> PluginManifest {
            .init(protocolVersion: version, id: "org.example.test", name: "Test", localizedNames: nil,
                  version: "1.0", commands: Array(repeating: .init(keyword: command, name: "Test",
                                                                   localizedNames: nil, example: "Hello"), count: count))
        }
        #expect(manifest("count-2").isValid)
        #expect(!manifest("count", version: 2).isValid)
        #expect(!manifest("count", count: 2).isValid)
        #expect(!manifest("count", count: 0).isValid)
        for name in ["settings", "doc", "jt", "screenshot", "a", "../bin", "a b", "Foo", "c\n", "⏎"] {
            #expect(!manifest(name).isValid)
        }
        #expect(!PluginManifest.isLine("one\ntwo", limit: 80))
        #expect(!PluginManifest.isLine("a\u{202e}xyz", limit: 80))
        #expect(PluginManifest.isLine("🧑‍💻", limit: 1))
    }

    @Test func resultsKeepMultilinePayloadsAndDistinctIdentities() throws {
        let input = #"{"version":1,"items":[{"text":"42","subtitle":"A"},{"text":"42","subtitle":"B"}]}"#
        let results = try PluginProcess.batch(from: Data(input.utf8), keyword: "count").results
        #expect(results.map(\.title) == ["42", "42"])
        #expect(Set(results.map(\.id)).count == 2)
        #expect(results.allSatisfy { !$0.canTranslate })
        let multiline = #"{"version":1,"items":[{"text":"a\n  b"}]}"#
        let batch = try PluginProcess.batch(from: Data(multiline.utf8), keyword: "json")
        guard case .value(let value) = batch.results.first else { throw PluginError.output }
        #expect(value.text == "a\n  b" && value.description == "a b")
        for invalid in [
            #"{"version":2,"items":[]}"#, #"{"items":[]}"#, "not JSON",
            #"{"version":1,"items":[{"command":"settings"}]}"#,
            #"{"version":1,"items":[{"text":"\n"}]}"#,
            #"{"version":1,"items":[{"text":"ok","subtitle":"no\u0000"}]}"#
        ] {
            #expect(throws: PluginError.output) {
                try PluginProcess.batch(from: Data(invalid.utf8), keyword: "count")
            }
        }
        let many = try JSONSerialization.data(withJSONObject: ["version": 1, "items": Array(repeating: ["text": "0"], count: 13)])
        #expect(throws: PluginError.output) { try PluginProcess.batch(from: many, keyword: "count") }
    }

    @Test func transportBoundsInputOutputTimeAndEnvironment() async throws {
        let input = Data(#"{"query":"a b $1 \"hello\" 世界"}"#.utf8)
        let echo = URL(filePath: "/bin/cat")
        let roundTrip = try await PluginProcess.exchange(executable: echo, input: input)
        #expect(roundTrip == input)
        let full = Data(repeating: 0x41, count: 65_536)
        let largeRoundTrip = try await PluginProcess.exchange(executable: echo, input: full)
        #expect(largeRoundTrip == full)
        let environment = try await PluginProcess.exchange(executable: URL(filePath: "/usr/bin/env"), input: Data())
        let names = String(decoding: environment, as: UTF8.self).split(separator: "\n").map { $0.prefix(while: { $0 != "=" }) }
        #expect(names.contains("LANG"))
        #expect(!names.contains("HOME") && !names.contains("PATH"))
        await #expect(throws: PluginError.input) {
            try await PluginProcess.exchange(executable: echo, input: Data(repeating: 1, count: 65_537))
        }
        await #expect(throws: PluginError.output) {
            try await PluginProcess.exchange(executable: URL(filePath: "/usr/bin/yes"), input: Data())
        }
        await #expect(throws: PluginError.timeout) {
            try await PluginProcess.exchange(executable: echo, input: input, timeout: .zero)
        }
        await #expect(throws: PluginError.execution) {
            try await PluginProcess.exchange(executable: URL(filePath: "/usr/bin/false"), input: full)
        }
    }

    @Test func characterLimitsUseScalarsForInputAndEachCompleteResult() throws {
        for length in [7_999, 8_000, 8_001] {
            for unit in ["a", "字", "😀"] {
                let text = String(repeating: unit, count: length)
                #expect(PluginProcess.fits(text) == (length <= 8_000))
                let payload = try JSONSerialization.data(withJSONObject: ["version": 1, "items": [["text": text]]])
                if length <= 8_000 {
                    let response = try PluginProcess.batch(from: payload, keyword: "json")
                    guard case .value(let value) = response.results.first else { throw PluginError.output }
                    #expect(value.text == text)
                } else {
                    #expect(throws: PluginError.output) { try PluginProcess.batch(from: payload, keyword: "json") }
                }
            }
        }
        #expect(!PluginProcess.fits(String(repeating: "e\u{301}", count: 4_001)))
    }

    @Test func legacyPluginIdentifiersPreserveInstallationSettingsAndTrust() throws {
        defer { cleanUp() }
        let key = "externalQuickActionPlugins.v1"
        let group = PluginSettingGroup(name: "Options", fields: [
            .init(key: "enabled", type: .toggle, name: "Setting", defaultValue: "false")
        ])
        let records = ["time", "browser", "tools", "other"].enumerated().map { index, name in
            let legacy = ["com", "echolens", "demo", name].joined(separator: ".")
            let manifest = PluginManifest(protocolVersion: 1, id: legacy, name: name, localizedNames: nil,
                                          version: "1.1.0", commands: [
                                            PluginCommand(keyword: "test-" + name, name: name, localizedNames: nil, example: "1")
                                          ], settings: [group])
            return ExternalPlugin(manifest: manifest, token: UUID(), digest: "digest-\(index)", enabled: index.isMultiple(of: 2))
        }
        defaults.set(try JSONEncoder().encode(records), forKey: key)
        defaults.set(["enabled": "true"], forKey: "quickActionSettings.v1." + records[1].token.uuidString)

        let plugins = state().quickActionPlugins.installed.filter { $0.external != nil }
        let migrated = plugins.compactMap(\.external)
        #expect(migrated.map(\.manifest.id) == [
            "com.echolens.plugin.time", "com.echolens.plugin.browser", "com.echolens.plugin.tools", records[3].manifest.id
        ])
        #expect(migrated.map(\.token) == records.map(\.token))
        #expect(migrated.map(\.digest) == records.map(\.digest))
        #expect(migrated.map(\.enabled) == records.map(\.enabled))
        #expect(plugins.first { $0.id == "external.com.echolens.plugin.browser" }?.values["enabled"] == "true")
        let saved = try #require(defaults.data(forKey: key))
        #expect(try JSONDecoder().decode([ExternalPlugin].self, from: saved) == migrated)
        #expect(state().quickActionPlugins.installed.compactMap(\.external) == migrated)
        #expect(defaults.data(forKey: key) == saved)
        var duplicate = records[1].manifest
        let changed = duplicate.migrateExampleIdentifier(excluding: ["com.echolens.plugin.browser"])
        #expect(!changed)
        #expect(duplicate == records[1].manifest)
    }

    @Test func importingAnEarlierBrowserPluginUsesItsCurrentIdentifier() async throws {
        defer { cleanUp() }
        try makeFixture("web")
        let url = source.appending(path: "plugin.json")
        var data = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        data["id"] = ["com", "echolens", "demo", "browser"].joined(separator: ".")
        try JSONSerialization.data(withJSONObject: data).write(to: url)
        let plugins = state().quickActionPlugins
        try await plugins.install(from: source)
        let plugin = try #require(plugins.installed.last)
        #expect(plugin.id == "external.com.echolens.plugin.browser" && !plugins.isEnabled(plugin))
        #expect(plugin.external?.manifest.id == "com.echolens.plugin.browser")
        #expect(state().quickActionPlugins.installed.last?.id == plugin.id)
    }

    @Test func importedCopiesAreDisabledPersistedPinnedAndRemovedIndependently() async throws {
        defer { cleanUp() }
        try makeFixture()
        let plugins = state().quickActionPlugins
        try await plugins.install(from: source)
        let plugin = try #require(plugins.installed.last)
        let record = try #require(plugin.external)
        #expect(!plugins.isEnabled(plugin) && plugins.activeCommands.isEmpty)
        #expect(plugins.providers(for: "sample hello").isEmpty)
        let duplicate = try await plugins.install(from: source)
        #expect(duplicate.result == .unchanged && duplicate.id == plugin.id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).count == 1)
        plugins.setEnabled(true, for: plugin)
        let restored = state().quickActionPlugins
        #expect(restored.isEnabled(plugin))
        #expect(restored.activeCommands == record.manifest.commands)
        let executable = try record.checkedExecutable(in: destination)
        let check = Task { @MainActor in try record.checkedExecutable(in: destination) }
        check.cancel()
        await #expect(throws: CancellationError.self) { try await check.value }
        try Data("changed".utf8).write(to: executable, options: .atomic)
        #expect(throws: PluginError.changed) { try record.checkedExecutable(in: destination) }
        try restored.remove(plugin)
        #expect(!FileManager.default.fileExists(atPath: executable.path))
        #expect(FileManager.default.fileExists(atPath: source.appending(path: "plugin").path))
        #expect(state().quickActionPlugins.installed.count == 1)
        try await restored.install(from: source)
        restored.setEnabled(true, for: plugin)
        #expect(restored.activeCommands.isEmpty)
    }

    @Test func rejectsLinkedExecutablesScriptsAndReservedKeywords() async throws {
        defer { cleanUp() }
        let plugins = state().quickActionPlugins
        try makeFixture()
        let binary = source.appending(path: "plugin")
        try FileManager.default.removeItem(at: binary)
        try FileManager.default.createSymbolicLink(at: binary, withDestinationURL: URL(filePath: "/bin/cat"))
        await #expect(throws: PluginError.binary) { try await plugins.install(from: source) }
        try FileManager.default.removeItem(at: binary)
        try Data("#!/bin/sh\nexit 1".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        await #expect(throws: PluginError.binary) { try await plugins.install(from: source) }
        try FileManager.default.removeItem(at: binary)
        try makeFixture("settings")
        await #expect(throws: PluginError.manifest) { try await plugins.install(from: source) }
        #expect(plugins.installed.count == 1)
    }

    @Test func onlyExplicitCommittedCommandsCanLaunchWithInput() async throws {
        defer { cleanUp() }
        try makeFixture()
        let current = state()
        let plugins = current.quickActionPlugins
        try await plugins.install(from: source)
        let plugin = try #require(plugins.installed.last)
        let command = try #require(plugin.external?.manifest.commands.first)
        let actions = QuickActionsModel(state: current)
        actions.begin(.preference)
        defer { actions.end() }
        actions.edit("/sample 42", composing: false)
        #expect(!actions.isSearching && actions.results.isEmpty)
        actions.edit("", composing: false)
        plugins.setEnabled(true, for: plugin)
        actions.refreshIfNeeded()
        #expect(actions.results.last == .plugin(command))
        #expect(current.quickActionPlugins.preview("/sample 42", in: .translation) == nil)
        actions.edit("sample 42", composing: false)
        #expect(actions.results.isEmpty && !actions.isSearching)
        actions.edit("smp", composing: false)
        #expect(actions.confirm(.activate)?.action == .plugin(command))
        actions.completeCommand(command)
        #expect(actions.query == "/sample " && !actions.isSearching && actions.feedback != nil)
        actions.edit("/sample 42", composing: true)
        #expect(!actions.isSearching && actions.results.isEmpty)
        actions.edit("/SAMPLE " + String(repeating: "🌐", count: 8_000), composing: false)
        #expect(actions.isSearching && actions.feedback == nil)
        actions.edit("/sample 42", composing: false)
        #expect(actions.isSearching && !actions.offersFileAccess)
        actions.edit("2+3", composing: false)
        try await Task.sleep(for: .milliseconds(200))
        #expect(actions.selection?.title == "5" && actions.feedback == nil)
        try FileManager.default.removeItem(at: try #require(plugin.external).executable(in: destination))
        actions.edit("/sample " + String(repeating: "文", count: 8001), composing: false)
        #expect(!actions.isSearching && actions.feedback == PluginError.input.localizedDescription)
        actions.edit("/sample 42", composing: false)
        try await waitForResults(actions)
        #expect(actions.results.isEmpty)
        #expect(actions.feedback == PluginError.changed.localizedDescription)
        actions.edit("/sample 43", composing: false)
        plugins.setEnabled(false, for: plugin)
        actions.refreshIfNeeded()
        #expect(!actions.isSearching && actions.feedback == nil)
        #expect(actions.confirm(.activate) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_DEMO_PLUGINS"] != nil))
    func pluginEdgesKeepCompleteValuesAndRejectAmbiguousInput() async throws {
        defer { cleanUp() }
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["ECHOLENS_DEMO_PLUGINS"]))
        for name in ["SwiftTime", "GoBrowser", "RustTools"] {
            let plugin = try await ExternalPlugin.importCopy(from: folder.appending(path: name), into: destination)
            func run(_ keyword: String, _ query: String) async throws -> QuickSearchBatch {
                let command = try #require(plugin.manifest.commands.first { $0.keyword == keyword })
                return try await PluginProcess.run(plugin, in: destination, command: command, query: query,
                                                   settings: ["zone": "UTC"])
            }
            func contains(_ command: String, _ query: String, _ expected: String) async throws {
                let batch = try await run(command, query)
                let texts = batch.results.compactMap { action -> String? in
                    if case .value(let value) = action { return value.text }
                    if case .browser(let link) = action { return link.url.absoluteString }
                    return nil
                }
                #expect(texts.contains(expected), "/\(command) \(query.prefix(60))")
            }
            func rejects(_ command: String, _ query: String) async throws {
                let batch = try await run(command, query)
                #expect(batch.results.isEmpty && batch.notice != nil, "/\(command) \(query.prefix(60))")
            }
            switch name {
            case "SwiftTime":
                try await contains("ts", "-0.001s", "1969-12-31T23:59:59.999Z")
                try await contains("ts", "-62135596800000ms", "0001-01-01T00:00:00.000Z")
                try await contains("ts", "0001-01-01 UTC", "-62135596800000")
                try await contains("ts", "2026-11-01 01:30 -04:00", "2026-11-01T05:30:00.000Z")
                try await contains("ts", "1970-01-01 08:00 UTC+8", "0")
                try await contains("ts", "1970-01-01 08:00 GMT+08:00", "0")
                try await contains("date", "2026-01-01T12:30:00 +1d", "2026-01-02")
                try await contains("date", "1582-10-04 +1d", "1582-10-05")
                try await contains("date", "1500-01-31 +1mo", "1500-02-28")
                try await contains("date", "2024-02-29 +1y", "2025-02-28")
                try await contains("date", "2025-12-28 -5bd", "2025-12-22")
                try await contains("date", "2024-12-30", "2025-W01")
                for query in ["2026-01-01 GMT+13:60", "2026-01-01 UTC+15:00", "1500-02-29", "2026/01-01"] {
                    try await rejects("ts", query)
                }
            case "GoBrowser":
                try await contains("google", "a+b & 100%", "https://www.google.com/search?q=a%2Bb%20%26%20100%25")
                try await contains("open", "[::1]:8080", "https://[::1]:8080")
                for query in ["http://999.0.0.1/", "https://example.org/?a=%zz", "https://example.org:0"] {
                    try await rejects("open", query)
                }
                let copy = try plugin.checkedExecutable(in: destination)
                let handle = try FileHandle(forWritingTo: copy)
                try #require(try handle.seekToEnd() > 256 * 1024)
                try handle.write(contentsOf: Data([0x01]))
                try handle.close()
                #expect(throws: PluginError.changed) { try plugin.checkedExecutable(in: destination) }
            default:
                try await contains("case", "Cafe\u{301}Parser", "café_parser")
                try await contains("base", "-0x8000000000000000", "-9223372036854775808")
                try await rejects("base", "9223372036854775808")
                let json = #"{"x":""# + String(repeating: "界", count: 7_992) + #""}"#
                try await contains("json", json, json)
                try await contains("json", #"/a~1b/~0 {"a/b":{"~":42}}"#, "42")
                try await contains("json", #"{"label":"a\u202eb"}"#, #"{"label":"a\u202eb"}"#)
                try await contains("json", #"{"label":"x\u200by"}"#, #"{"label":"x\u200by"}"#)
                try await rejects("json", "\"" + String(repeating: "\u{200B}", count: 2_000) + "\"")
                try await rejects("url", "https://example.org/?a=%zz")
                try await rejects("json", #"/bad~2 {"bad~2":42}"#)
                for query in ["https://@example.org", "http:///example.org", #"https://example.org\a"#] {
                    try await rejects("url", query)
                }
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_DEMO_PLUGINS"] != nil))
    func threeCompiledDemosWorkAcrossRestartsAndKeyboardSelection() async throws {
        defer { cleanUp() }
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["ECHOLENS_DEMO_PLUGINS"]))
        let plugins = state().quickActionPlugins
        for name in ["SwiftTime", "GoBrowser", "RustTools"] {
            try await plugins.install(from: folder.appending(path: name))
            let plugin = try #require(plugins.installed.last)
            plugins.setEnabled(true, for: plugin)
        }
        let restored = state()
        #expect(restored.quickActionPlugins.activeCommands.count == 8)
        let actions = QuickActionsModel(state: restored)
        actions.begin(.slash)
        defer { actions.end() }
        actions.edit("/ts 1700000000", composing: false)
        try await waitForResults(actions)
        #expect(!actions.showsSlash && actions.original == "/ts 1700000000")
        #expect(actions.results.contains { $0.title == "2023-11-14T22:13:20.000Z" })
        let samples = [
            ("case Echo Lens", ["echo_lens", "echo-lens", "echoLens", "EchoLens", "ECHO_LENS"]),
            ("base 255", ["0xFF", "0b11111111", "0o377", "255"]),
            ("base -0xFF", ["-0xFF", "-0b11111111", "-0o377", "-255"])
        ]
        for (query, expected) in samples {
            actions.edit(query, composing: false)
            try await waitForResults(actions)
            #expect(actions.results.map(\.title) == expected)
            #expect(actions.feedback == nil)
            actions.move(by: 1)
            #expect(actions.confirm(.reveal) == nil)
            #expect(actions.confirm(.enqueue) == nil)
            let operation = try #require(actions.confirm(.activate))
            guard case .value(let value) = operation.action else { throw PluginError.output }
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            #expect(QuickTranslationClipboard.copyGeneratedText(value.text, to: board))
            #expect(board.string(forType: .string) == expected[1])
            #expect(actions.finish(token: operation.token))
        }
        for (query, expected) in [
            ("ts 1700000000", "2023-11-14T22:13:20.000Z"),
            ("ts 1700000000000", "2023-11-14T22:13:20.000Z"),
            ("ts 2023-11-15 06:13:20.123 +08:00", "1700000000123"),
            ("date 2024-01-31 +1mo", "2024-02-29"),
            ("date 2026-12-31 +5bd", "2027-01-07"),
            (#"json {"id":42}"#, "{\n  \"id\": 42\n}"),
            (#"json /users/0/name {"users":[{"name":"Echo"}]}"#, "Echo"),
            ("url https://example.com/?q=a%20b&utm_source=mail#top", "https://example.com/?q=a%20b#top")
        ] {
            actions.edit(query, composing: false)
            try await waitForResults(actions)
            let values = actions.results.compactMap { result -> String? in
                if case .value(let value) = result { return value.text }
                return nil
            }
            #expect(values.contains(expected), "\(query) • \(actions.feedback ?? "")")
        }
        for (query, url) in [
            ("/open example.com", "https://example.com"),
            ("打开链接 https://example.com/a?a=1&b=2#sample", "https://example.com/a?a=1&b=2#sample"),
            ("谷歌搜索C++ & Swift", "https://www.google.com/search?q=C%2B%2B%20%26%20Swift"),
            ("google Echo Lens", "https://www.google.com/search?q=Echo%20Lens")
        ] {
            actions.edit(query, composing: false)
            try await waitForResults(actions)
            #expect(actions.confirm(.enqueue) == nil && actions.confirm(.reveal) == nil)
            let confirmed = try #require(actions.confirm(.activate))
            guard case .browser(let link) = confirmed.action else { throw PluginError.output }
            #expect(link.url.absoluteString == url)
            #expect(actions.finish(token: confirmed.token))
        }
        for invalid in ["open file:///tmp", "open javascript:alert(1)", "打开链接 https://user@example.com", "base invalid", "ts 2026-02-29", "ts 2026-03-08 02:30 America/New_York",
                        "ts 2026-11-01 01:30 America/New_York", "json {", "url file:///tmp"] {
            actions.edit(invalid, composing: false)
            try await waitForResults(actions)
            #expect(actions.feedback != nil && actions.selection == nil && actions.confirm(.activate) == nil)
        }
        for (count, character) in [(7_999, "汉"), (8_000, "😀"), (8_001, "x")] {
            let query = #"{"a":""# + String(repeating: character, count: count - 8) + #""}"#
            try #require(query.unicodeScalars.count == count)
            actions.edit("json " + query, composing: false)
            if count > 8_000 {
                #expect(!actions.isSearching)
                #expect(actions.feedback == PluginError.input.localizedDescription)
                #expect(actions.confirm(.activate) == nil && actions.query == "json " + query)
            } else {
                try await waitForResults(actions)
                guard case .value(let value) = actions.selection else { throw PluginError.output }
                #expect(value.text == query)
            }
        }
        let fields = (0..<8).map { "\"field\($0)\":\"sample value \($0)\"" }
        actions.edit("json {" + fields.joined(separator: ",") + "}", composing: false)
        try await waitForResults(actions)
        try #require(actions.results.count > 5)
        let action = try #require(actions.confirm(.activate))
        let copyError = L10n.tr("未能写入剪贴板，请再试一次")
        #expect(!actions.finish(token: action.token, error: copyError))
        let view = QuickTranslationView(model: QuickTranslationModel(state: restored), onClose: {}, actions: actions)
        let host = NSHostingView(rootView: view.frame(width: 360))
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height <= 404)
        #expect(actions.feedback == copyError && actions.selection == action.action)
        if let path = ProcessInfo.processInfo.environment["ECHOLENS_QUICK_ACTION_SNAPSHOT"] {
            try await MenuBarPanelSnapshotTests().renderSnapshot(view, width: 360, appearanceName: .darkAqua,
                to: URL(filePath: path).appending(path: "json-retry.png"))
            try await snapshots(state: restored, model: actions, directory: URL(filePath: path))
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_DEMO_PLUGINS"] != nil))
    func perPluginSettingsSurviveARestartAndRefreshOnlyConfirmedActions() async throws {
        defer { cleanUp() }
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["ECHOLENS_DEMO_PLUGINS"]))
        let initial = state().quickActionPlugins
        for name in ["SwiftTime", "GoBrowser", "RustTools"] {
            try await initial.install(from: folder.appending(path: name))
        }
        let time = try #require(initial.installed.first { $0.id == "external.com.echolens.plugin.time" })
        let browser = try #require(initial.installed.first { $0.id == "external.com.echolens.plugin.browser" })
        let tools = try #require(initial.installed.first { $0.id == "external.com.echolens.plugin.tools" })
        initial.setValue("UTC", key: "zone", for: time)
        initial.setValue("ms", key: "unit", for: time)
        initial.setValue("false", key: "iso", for: time)
        initial.setValue("false", key: "fields", for: tools)
        initial.setValue("compact", key: "jsonFirst", for: tools)
        initial.setValue("false", key: "uppercase", for: tools)
        initial.setValue("true", key: "exact", for: browser)
        initial.setValue("zh-CN", key: "language", for: browser)
        initial.setValue("false", key: "autoHTTPS", for: browser)
        #expect(initial.activeCommands.isEmpty)
        let app = state()
        let plugins = app.quickActionPlugins
        #expect(plugins.installed[1].values == ["zone": "UTC", "unit": "ms", "iso": "false"])
        #expect(plugins.installed[2].values == ["exact": "true", "language": "zh-CN", "autoHTTPS": "false"])
        #expect(plugins.installed[3].values == ["fields": "false", "uppercase": "false", "jsonFirst": "compact"])
        for plugin in [time, browser, tools] { plugins.setEnabled(true, for: plugin) }
        let actions = QuickActionsModel(state: app)
        actions.begin(.button)
        defer { actions.end() }
        actions.edit("谷歌搜索C++ 学习", composing: true)
        #expect(actions.results.isEmpty && !actions.isSearching)
        actions.edit("谷歌搜索C++ 学习", composing: false)
        try await waitForResults(actions)
        guard case .browser(let link) = actions.selection else { throw PluginError.output }
        #expect(link.url.absoluteString == "https://www.google.com/search?hl=zh-CN&q=%22C%2B%2B%20%E5%AD%A6%E4%B9%A0%22")
        plugins.setValue("false", key: "exact", for: browser)
        #expect(actions.confirm(.activate) == nil)
        try await waitForResults(actions)
        #expect(actions.selection?.title == "C++ 学习")
        actions.edit("打开链接 example.com", composing: false)
        try await waitForResults(actions)
        #expect(actions.feedback != nil && actions.confirm(.activate) == nil)
        plugins.resetSettings(for: browser)
        actions.refreshIfNeeded()
        try await waitForResults(actions)
        #expect(actions.selection?.title == "https://example.com")
        #expect(defaults.object(forKey: browser.settingsKey) == nil)
        plugins.setEnabled(false, for: browser)
        #expect(actions.confirm(.activate) == nil)
        #expect(actions.browserPhrase(in: "谷歌搜索C++") == nil)
        actions.edit("/ts 2023-11-14 22:13:20", composing: false)
        try await waitForResults(actions)
        #expect(actions.selection?.title == "1700000000000")
        #expect(!actions.results.contains { $0.title.hasSuffix("Z") })
        actions.edit("/base 255", composing: false)
        try await waitForResults(actions)
        #expect(actions.selection?.title == "0xff")
        actions.edit(#"/json {"test":42}"#, composing: false)
        try await waitForResults(actions)
        #expect(actions.results.count == 2)
        #expect(actions.selection?.title == #"{"test":42}"#)
        try plugins.remove(tools)
        #expect(defaults.object(forKey: tools.settingsKey) == nil)
        #expect(actions.confirm(.activate) == nil)
        try await plugins.install(from: folder.appending(path: "RustTools"))
        let reinstalled = try #require(plugins.installed.last)
        #expect(!plugins.isEnabled(reinstalled) && reinstalled.settingsKey != tools.settingsKey)
        plugins.setValue("false", key: "fields", for: tools)
        #expect(plugins.installed.last?.values["fields"] == "true")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_DEMO_PLUGINS"] != nil))
    func liveBrowserCommandsWhenEnabled() async throws {
        guard ProcessInfo.processInfo.environment["ECHOLENS_PANEL_PROBE"] == "1" else { return }
        _ = NSApplication.shared
        defer { cleanUp() }
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["ECHOLENS_DEMO_PLUGINS"]))
        let app = state()
        app.quickTranslationAutoImport = false
        app.quickTranslationStartMode = .translation
        try await app.quickActionPlugins.install(from: folder.appending(path: "GoBrowser"))
        let plugin = try #require(app.quickActionPlugins.installed.last)
        app.quickActionPlugins.setEnabled(true, for: plugin)
        let actions = QuickActionsModel(state: app)
        let controller = QuickTranslationController(state: app, actions: actions)
        var urls: [URL] = []
        var simulatedSuccess = false
        let systemOpen = controller.openBrowser
        controller.openBrowser = { url in urls.append(url); return simulatedSuccess }
        controller.show()
        let panel = try #require(NSApp.windows.compactMap { $0 as? QuickTranslationPanel }.first { $0.actions === actions })
        defer { panel.onOutsideInteraction?(); app.quickActionPlugins.stop() }

        func wait(_ condition: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(4)
            while !condition(), .now < limit { try await Task.sleep(for: .milliseconds(15)) }
            try #require(condition())
        }
        func press(_ key: Int, repeating: Bool = false) throws {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: "",
                charactersIgnoringModifiers: "", isARepeat: repeating, keyCode: UInt16(key)))
            #expect(panel.handleShortcut(event))
        }
        func typePhrase(_ text: String) async throws {
            try await wait {
                panel.contentView?.layoutSubtreeIfNeeded()
                return panel.isVisible && !actions.isActive && panel.firstResponder is NSTextView
            }
            let source = try #require(panel.firstResponder as? NSTextView)
            #expect(source.string.isEmpty)
            source.insertText(text, replacementRange: source.selectedRange())
            try await wait { actions.isActive && actions.query == text && panel.searchEditor?.window === panel }
            try await wait { panel.firstResponder === panel.searchEditor }
            try await waitForResults(actions)
        }

        try await typePhrase("谷歌搜索")
        #expect(actions.results.isEmpty && actions.feedback != nil)
        let editor = try #require(panel.searchEditor)
        editor.insertText("C++ 学习", replacementRange: editor.selectedRange())
        try await waitForResults(actions)
        #expect(actions.query == "谷歌搜索C++ 学习")
        #expect(urls.isEmpty)
        try press(kVK_Return, repeating: true)
        #expect(urls.isEmpty)
        try press(kVK_Return)
        #expect(urls.map(\.absoluteString) == ["https://www.google.com/search?q=C%2B%2B%20%E5%AD%A6%E4%B9%A0"])
        #expect(panel.isVisible && actions.feedback != nil && actions.query == "谷歌搜索C++ 学习")
        try press(kVK_Escape)
        try await typePhrase("打开链接 example.com")
        #expect(urls.count == 1)
        simulatedSuccess = true
        try press(kVK_Return)
        #expect(urls.last?.absoluteString == "https://example.com")
        #expect(!panel.isVisible && !actions.isActive)

        if let port = ProcessInfo.processInfo.environment["ECHOLENS_LOOPBACK_BROWSER_PORT"].flatMap(UInt16.init),
           port > 1024 {
            let address = "http://127.0.0.1:\(port)/EchoLensBuild4"
            controller.show()
            try await typePhrase("打开链接 " + address)
            guard case .browser(let target) = actions.selection else { throw PluginError.output }
            try #require(target.url.absoluteString == address)
            controller.openBrowser = systemOpen
            try press(kVK_Return)
            #expect(!panel.isVisible)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_DEMO_PLUGINS"] != nil))
    func appKitEditsToPastedTextRequireAWholeNewBrowserCommand() async throws {
        _ = NSApplication.shared
        defer { cleanUp() }
        let folder = URL(filePath: try #require(ProcessInfo.processInfo.environment["ECHOLENS_DEMO_PLUGINS"]))
        let app = state()
        try await app.quickActionPlugins.install(from: folder.appending(path: "GoBrowser"))
        let browser = try #require(app.quickActionPlugins.installed.last)
        app.quickActionPlugins.setEnabled(true, for: browser)
        for compose in [false, true] {
            let actions = QuickActionsModel(state: app)
            let draft = QuickTranslationModel(state: app, translate: { _, _, _, engine in
                .init(text: "fixture", source: .chinese, target: .english, engine: engine)
            })
            draft.didPaste("谷歌搜索 sample", automatically: true)
            let panel = QuickTranslationPanel(size: NSSize(width: 620, height: 126))
            let view = QuickTranslationView(model: draft, onClose: {}, actions: actions,
                                            onSearch: {
                                                guard panel.resignEditorForModeChange() else { return }
                                                draft.stop()
                                                actions.begin(.button)
                                            })
            let host = OverlayHostingView(rootView: view)
            host.sizingOptions = []
            panel.contentView = host
            defer { actions.end(); draft.stop(); panel.contentView = nil }
            host.layoutSubtreeIfNeeded()
            func find(in view: NSView) -> NSTextView? {
                if let editor = view as? NSTextView, editor.isEditable { return editor }
                return view.subviews.lazy.compactMap { find(in: $0) }.first
            }
            let source = try #require(find(in: host))
            try #require(panel.makeFirstResponder(source))
            #expect(!actions.isActive)
            source.insertText("!", replacementRange: NSRange(location: source.string.utf16.count, length: 0))
            #expect(!actions.isActive && draft.input == "谷歌搜索 sample!")
            let all = NSRange(location: 0, length: source.string.utf16.count)
            source.setSelectedRange(all)
            if compose {
                source.setMarkedText("gu'ge", selectedRange: NSRange(location: 5, length: 0), replacementRange: all)
                #expect(!panel.resignEditorForModeChange())
                #expect(source.hasMarkedText() && panel.firstResponder === source)
                #expect(!actions.isActive)
                source.insertText("谷歌搜索", replacementRange: source.markedRange())
                #expect(actions.isActive && actions.query == "谷歌搜索")
                #expect(!actions.isSearching)
            } else {
                source.insertText("打开链接 example.com", replacementRange: all)
                #expect(actions.isActive && actions.query == "打开链接 example.com")
                try await waitForResults(actions)
                #expect(actions.selection?.title == "https://example.com")
            }
            host.layoutSubtreeIfNeeded()
            #expect(panel.firstResponder !== source)
            #expect(draft.input.isEmpty)
        }
    }

    private func snapshots(state: AppState, model: QuickActionsModel, directory: URL) async throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        model.edit(#"json {"user":{"id":42,"name":"Echo Lens"},"active":true}"#, composing: false)
        try await waitForResults(model)
        let renderer = MenuBarPanelSnapshotTests()
        let directoryState = AppState(defaults: defaults, pluginDirectory: destination)
        try #require(directoryState.quickActionPlugins.installed.count == 6)
        let hotkeys = HotkeyManager(defaults: defaults, activatesHotKeys: false)
        for (width, height, appearance, label) in [
            (812, 664, NSAppearance.Name.aqua, "light"), (812, 664, .darkAqua, "dark"),
            (660, 420, .aqua, "small"), (1108, 780, .darkAqua, "wide")
        ] {
            try await renderer.renderSnapshot(
                SettingsView(selection: .constant(.plugins)).environment(directoryState).environment(hotkeys)
                    .frame(width: CGFloat(width), height: CGFloat(height)),
                width: CGFloat(width), appearanceName: appearance,
                to: directory.appending(path: "library-\(label).png")
            )
        }
        for id in ["time", "browser", "tools"] {
            directoryState.pluginSettingsID = "external.com.echolens.plugin." + id
            try await renderer.renderSnapshot(
                SettingsView(selection: .constant(.plugins)).environment(directoryState).environment(hotkeys)
                    .frame(width: 812, height: 1050),
                width: 812, appearanceName: .darkAqua,
                to: directory.appending(path: "product-\(id).png")
            )
        }
        directoryState.pluginSettingsID = nil
        let library = directoryState.quickActionPlugins
        for plugin in library.installed where plugin.external != nil {
            library.setEnabled(false, for: plugin)
        }
        try #require(library.activeCommands.isEmpty)
        try await renderer.renderSnapshot(
            SettingsView(selection: .constant(.plugins)).environment(directoryState).environment(hotkeys)
                .frame(width: 812, height: 664),
            width: 812, appearanceName: .darkAqua,
            to: directory.appending(path: "library-imported.png")
        )
        for (appearance, label) in [(NSAppearance.Name.darkAqua, "dark"), (.aqua, "light")] {
            let panel = QuickTranslationView(model: QuickTranslationModel(state: state), onClose: {}, actions: model)
            try await renderer.renderSnapshot(panel, width: 620, appearanceName: appearance,
                                              to: directory.appending(path: "json-\(label).png"))
            for (name, id) in [("external", nil), ("details", "time"), ("browser", "browser"), ("tools", "tools")] {
                state.pluginSettingsID = id.map { "external.com.echolens.plugin." + $0 }
                let settings = PluginSettingsTab().environment(state).environment(hotkeys)
                    .frame(width: 496, height: 660).echoWorkspaceStyle()
                    .toggleStyle(EchoSwitchStyle()).buttonStyle(EchoButtonStyle())
                try await renderer.renderSnapshot(settings, width: 496, appearanceName: appearance,
                                                  to: directory.appending(path: "\(name)-\(label).png"))
            }
        }
    }

    private func waitForResults(_ actions: QuickActionsModel) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while actions.isSearching && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(!actions.isSearching)
    }
}
