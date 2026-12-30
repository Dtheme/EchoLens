import AppKit
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
final class TestSearchProvider: QuickSearchProvider {
    typealias Update = @MainActor ([QuickLocalItem], Bool, Bool) -> Void
    typealias Lookup = @MainActor (String, @escaping Update) -> Void
    private let lookup: Lookup
    private let filter = LocalSearchPlugin(.files)
    private(set) var queries: [String] = []
    private(set) var excluded: [URL] = []
    private(set) var cancellations = 0
    private(set) var stops = 0

    init(_ lookup: @escaping Lookup) { self.lookup = lookup }

    func plugin(_ id: String, folders: Bool = false) -> QuickActionPlugin {
        QuickActionPlugin(id: id, title: id, subtitle: "", icon: .system("folder"),
                          usesSearchFolders: folders, provider: .search(self))
    }

    func accepts(_ term: String) -> Bool { filter.accepts(term) }

    func search(_ term: String, excluding folders: [URL], settings: [String: String],
                publish: @escaping QuickSearchBatch.Publish) {
        queries.append(term)
        excluded = folders
        lookup(term) { items, loading, failed in
            publish(.init(results: items.map(QuickAction.local), loading: loading, failed: failed))
        }
    }

    func cancelQuery() { cancellations += 1 }
    func stop() { stops += 1 }
}

@MainActor
struct QuickActionPluginsTests {
    @Test func settingsApplyIndependentlyAcrossLaunchesAndDoNotAffectCommands() throws {
        let suite = "EchoLens.Plugins.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        let plugins = state.quickActionPlugins
        #expect(plugins.installed.map(\.id) == ["calculator", "file-search", "application-search"])
        #expect(plugins.disabledIDs.isEmpty)
        let calculator = try #require(plugins.installed.first { $0.id == "calculator" })
        let files = try #require(plugins.installed.first { $0.usesSearchFolders })
        let model = QuickTranslationModel(state: state)
        model.input = "12/4"
        #expect(model.inlinePreview?.value?.text == "3")
        state.searchFolders = [.desktop, .downloads]
        plugins.setEnabled(false, for: files)
        #expect(plugins.providers(for: "note").map(\.id) == ["application-search"])
        plugins.setEnabled(false, for: calculator)
        #expect(model.inlinePreview == nil)
        #expect(plugins.preview("12/4", in: .search) == nil)
        let restored = AppState(defaults: defaults)
        #expect(restored.quickActionPlugins.disabledIDs == ["file-search", "calculator"])
        #expect(restored.searchFolders == [.desktop, .downloads])
        for plugin in plugins.installed { plugins.setEnabled(false, for: plugin) }
        let actions = QuickActionsModel(state: state)
        actions.begin(.slash)
        defer { actions.end() }
        #expect(actions.results.count == 5)
        actions.edit("doc", composing: false)
        #expect(actions.selection == .command(.doc) && !actions.isSearching)
        actions.edit("12/4", composing: false)
        #expect(actions.selection == nil && !actions.offersFileAccess)
        plugins.setEnabled(true, for: calculator)
        actions.refreshIfNeeded()
        #expect(actions.selection?.title == "3")
        #expect(model.inlinePreview?.value?.text == "3")
        plugins.setEnabled(false, for: calculator)
        #expect(actions.confirm(.activate) == nil)
    }

    @Test func registeringAValuePluginSupportsBothInputsWithoutASpecialCase() throws {
        let plugin = QuickActionPlugin(id: "test-value", title: "Test", subtitle: "", icon: .system("number"),
                                       provider: .preview { text, _, _ in
            guard text == "test" else { return nil }
            return .value(.init(text: "42", icon: .system("number"), description: "Answer 42"), standalone: true)
        })
        let suite = "EchoLens.TestValue.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let provider = TestSearchProvider { _, _ in Issue.record("Unexpected lookup") }
        let state = AppState(defaults: defaults, plugins: [plugin, plugin, provider.plugin("index")])
        #expect(state.quickActionPlugins.installed.count == 2)
        let draft = QuickTranslationModel(state: state)
        draft.didEditFromKeyboard("test", isComposing: true)
        #expect(draft.inlinePreview == nil)
        draft.didEditFromKeyboard("test", isComposing: false)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(draft.copyResult(draft.selectedRow, to: board))
        #expect(board.string(forType: .string) == "42")
        let actions = QuickActionsModel(state: state)
        actions.begin(.preference)
        defer { actions.end() }
        actions.edit("test", composing: false)
        #expect(actions.confirm(.activate)?.action.title == "Answer 42")
        #expect(provider.queries.isEmpty && !actions.isSearching)
    }

    @Test func concurrentProvidersKeepManualSelectionAndIgnoreLateDisabledResults() async throws {
        let suite = "EchoLens.TestSearch.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var sendFile: TestSearchProvider.Update?
        var sendApp: TestSearchProvider.Update?
        let files = TestSearchProvider { _, send in sendFile = send }
        let apps = TestSearchProvider { _, send in sendApp = send }
        let filePlugin = files.plugin("files", folders: true)
        let state = AppState(defaults: defaults, plugins: [filePlugin, apps.plugin("apps")])
        state.searchFolders = [.desktop]
        let model = QuickActionsModel(state: state)
        model.begin(.slash)
        model.edit("sample", composing: false)
        try await waitFor { sendFile != nil && sendApp != nil }
        #expect(files.excluded == [.documentsDirectory, .downloadsDirectory])
        #expect(apps.excluded.isEmpty)
        let file = QuickLocalItem(url: URL(filePath: "/sample.txt"), name: "sample.txt", isApplication: false, modified: nil)
        let app = QuickLocalItem(url: URL(filePath: "/sample.app"), name: "sample", isApplication: true, modified: nil)
        sendFile?([file], false, false)
        try await waitFor { model.selection == .local(file) }
        #expect(model.isSearching)
        try #require(model.select(file.url.path))
        sendApp?([app], false, false)
        try await waitFor { !model.isSearching }
        #expect(model.results == [.local(app), .local(file)])
        #expect(model.selection == .local(file))
        state.quickActionPlugins.setEnabled(false, for: filePlugin)
        sendFile?([file], false, false)
        try await waitFor { apps.queries.count == 2 }
        sendApp?([app], false, false)
        try await waitFor { !model.isSearching }
        #expect(model.results == [.local(app)])
        #expect(!model.offersFileAccess && files.queries == ["sample"])
        #expect(files.stops == 1 && files.cancellations > 0)
        model.end()
        #expect(apps.stops == 1)
    }

    @Test func pluginSettingsSnapshotWhenEnabled() async throws {
        guard let path = ProcessInfo.processInfo.environment["ECHOLENS_QUICK_ACTION_SNAPSHOT"] else { return }
        let suite = "EchoLens.PluginSnapshots.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.searchFolders = [.desktop]
        let hotkeys = HotkeyManager(defaults: defaults, activatesHotKeys: false)
        let output = URL(filePath: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for (width, appearance, label) in [(812, NSAppearance.Name.darkAqua, "dark"), (660, .aqua, "compact")] {
            for id in [nil, "calculator", "file-search", "application-search"] {
                state.pluginSettingsID = id
                try await MenuBarPanelSnapshotTests().renderSnapshot(
                    SettingsView(selection: .constant(.plugins)).environment(state).environment(hotkeys)
                        .frame(width: CGFloat(width), height: 664),
                    width: CGFloat(width), appearanceName: appearance,
                    to: output.appending(path: "\(id ?? "plugins")-\(label).png")
                )
            }
        }
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(4)
        while !predicate() && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(predicate())
    }
}
