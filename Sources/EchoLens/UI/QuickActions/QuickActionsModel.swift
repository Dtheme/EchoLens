import Foundation
import Observation

@MainActor
@Observable
final class QuickActionsModel {
    enum Origin { case slash, button, preference }
    enum Operation { case activate, reveal, enqueue }

    struct Configuration: Equatable {
        let disabled: Set<String>
        let folders: Set<SearchFolder>
        let commands: [PluginCommand]
        let settingsRevision: Int
    }

    private(set) var origin: Origin?
    private(set) var focusRequest = 0
    private(set) var query = ""
    private(set) var results: [QuickAction] = []
    private(set) var selectedIndex: Int?
    private(set) var isSearching = false
    private(set) var hasPreview = false
    private(set) var isExecuting = false
    private(set) var isComposing = false
    private(set) var feedback: String?
    private(set) var searchFailed = false
    private(set) var duplicateNames = Set<String>()
    private(set) var offersFileAccess = false

    private let state: AppState
    @ObservationIgnored private var providers: [QuickActionPlugin] = []
    @ObservationIgnored private var batches: [String: QuickSearchBatch] = [:]
    @ObservationIgnored private var queryConfiguration: Configuration?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var ranking: Task<Void, Never>?
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var manualSelection = false

    init(state: AppState? = nil) {
        self.state = state ?? .shared
    }

    var configuration: Configuration {
        Configuration(disabled: state.quickActionPlugins.disabledIDs, folders: state.searchFolders,
                      commands: state.quickActionPlugins.activeCommands,
                      settingsRevision: state.quickActionPlugins.settingsRevision)
    }

    func logo(for action: QuickAction) -> PluginLogo? {
        let plugins = state.quickActionPlugins
        switch action {
        case .plugin(let command):
            return plugins.installed.first { $0.external?.manifest.commands.contains(command) == true }?.logo
        case .value(let value) where value.icon == .calculator:
            return plugins.installed.first { $0.icon == .calculator }?.logo
        case .browser, .value:
            guard let id = providers.first?.external?.id else { return nil }
            return plugins.installed.first { $0.id == id }?.logo
        case .local, .command:
            return nil
        }
    }

    func refreshIfNeeded() {
        if isActive && configuration != queryConfiguration { edit(query, composing: isComposing) }
    }

    private func accepts(_ revision: Int) -> Bool {
        guard revision == self.revision else { return false }
        refreshIfNeeded()
        return revision == self.revision
    }

    var inputPrompt: String {
        configuration.disabled.isEmpty ? L10n.tr("搜应用、文件、指令，或输入算式") : L10n.tr("搜索指令或输入关键词")
    }

    var isActive: Bool { origin != nil }
    var selectedID: QuickAction.ID? { selection?.id }
    var selection: QuickAction? {
        guard let selectedIndex, results.indices.contains(selectedIndex) else { return nil }
        return results[selectedIndex]
    }
    var showOriginal: Bool {
        isActive && !isComposing && !isSearching && !searchFailed && feedback == nil &&
            results.isEmpty && !query.isEmpty
    }
    var showsSlash: Bool { origin == .slash && !query.hasPrefix("/") }
    var original: String { showsSlash ? "/" + query : query }

    func begin(_ origin: Origin) {
        self.origin = origin
        focusRequest &+= 1
        edit("", composing: false)
    }

    func completeCommand(_ command: PluginCommand) {
        guard isActive, configuration.commands.contains(command) else { return }
        focusRequest &+= 1
        edit((origin == .slash ? "" : "/") + command.keyword + " ", composing: false)
    }

    func end() {
        guard isActive else { return }
        origin = nil
        reset()
        state.quickActionPlugins.stop()
        query = ""
        isComposing = false
    }

    private func reset() {
        revision &+= 1
        pending?.cancel()
        ranking?.cancel()
        for plugin in providers {
            if case .search(let provider) = plugin.provider { provider.cancelQuery() }
        }
        providers.removeAll()
        batches.removeAll()
        offersFileAccess = false
        manualSelection = false
        selectedIndex = nil
        results = []
        duplicateNames = []
        isExecuting = false
        isSearching = false
        hasPreview = false
        searchFailed = false
        feedback = nil
    }

    func edit(_ text: String, composing: Bool) {
        guard isActive else { return }
        reset()
        query = text
        isComposing = composing
        let current = configuration
        queryConfiguration = current
        guard !composing else { return }
        let explicitSlash = text.hasPrefix("/")
        let input = explicitSlash ? String(text.dropFirst()) : text
        if !current.commands.isEmpty,
           startExternalCommand(input, commands: current.commands, allowsKeyword: origin == .slash || explicitSlash) {
            return
        }
        guard PluginProcess.fits(input) else {
            feedback = L10n.tr("搜索内容最多 8,000 个字符，请缩短后重试。")
            return
        }
        let term = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let preview = state.quickActionPlugins.preview(term, in: .search) {
            hasPreview = true
            switch preview {
            case .value(let value, _): results = [.value(value)]
            case .notice(let message, _): feedback = message
            }
        } else {
            results = QuickActionSearch.results(for: term, commands: current.commands)
            providers = state.quickActionPlugins.providers(for: term)
            offersFileAccess = providers.contains { $0.usesSearchFolders }
            if !providers.isEmpty { search(term, revision: revision) }
        }
        selectedIndex = results.indices.first
    }

    func browserPhrase(in text: String) -> String? {
        guard let action = PluginBrowserAction.allCases.first(where: { text.hasPrefix($0.phrase) }),
              configuration.commands.contains(where: { $0.browserAction == action }) else { return nil }
        return action.phrase
    }

    private func startExternalCommand(_ input: String, commands: [PluginCommand], allowsKeyword: Bool) -> Bool {
        let command: PluginCommand
        let argument: String
        if let action = PluginBrowserAction.allCases.first(where: { input.hasPrefix($0.phrase) }),
           let matched = commands.first(where: { $0.browserAction == action }) {
            command = matched
            argument = input.dropFirst(action.phrase.count).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            guard allowsKeyword, let separator = input.prefix(PluginCommand.maximumKeywordLength + 1)
                .firstIndex(where: \.isWhitespace) else { return false }
            let keyword = input[..<separator].lowercased()
            guard let matched = commands.first(where: { $0.keyword == keyword }) else { return false }
            command = matched
            argument = input[separator...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let plugin = state.quickActionPlugins.installed.first(where: {
            $0.external?.manifest.commands.contains(command) == true
        }) else { return false }
        guard !argument.isEmpty else {
            feedback = L10n.tr("示例 %@", command.exampleCommand)
            return true
        }
        guard PluginProcess.fits(argument) else {
            feedback = PluginError.input.localizedDescription
            return true
        }
        providers = [plugin]
        search(command.keyword + " " + argument, revision: revision)
        return true
    }

    private func search(_ term: String, revision: Int) {
        isSearching = true
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            guard let self, accepts(revision) else { return }
            for plugin in providers {
                guard case .search(let provider) = plugin.provider else { continue }
                let id = plugin.id
                let excluded = plugin.usesSearchFolders ? state.excludedSearchFolders : []
                provider.search(term, excluding: excluded, settings: plugin.values) { [weak self] batch in
                    guard let self, self.accepts(revision) else { return }
                    if plugin.external != nil {
                        self.results = batch.results
                        self.selectedIndex = batch.results.indices.first
                        self.feedback = batch.notice
                        self.isSearching = false
                        return
                    }
                    if batch.loading, !batch.failed, batch.results.isEmpty, self.batches[id] == nil { return }
                    self.batches[id] = batch
                    self.rank(term: term, revision: revision)
                }
            }
        }
    }

    private func rank(term: String, revision: Int) {
        ranking?.cancel()
        let snapshots = providers.compactMap { batches[$0.id] }
        let loading = snapshots.count < providers.count || snapshots.contains(where: \.loading)
        let failed = snapshots.contains(where: \.failed)
        let commands = configuration.commands
        ranking = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let (matches, duplicates) = await Self.ranked(snapshots, term: term, commands: commands)
            guard let self, !Task.isCancelled, accepts(revision) else { return }
            // Remap by identity only when a new batch arrives. Key repeats can move by index.
            let previous = self.selectedID
            self.selectedIndex = manualSelection
                ? previous.flatMap { id in matches.firstIndex { $0.id == id } }
                : matches.indices.first
            self.results = matches
            self.duplicateNames = duplicates
            self.isSearching = loading
            self.searchFailed = failed
            if self.manualSelection && self.selectedIndex == nil {
                self.feedback = L10n.tr("请重新选择")
            }
        }
    }

    @concurrent
    private static func ranked(_ snapshots: [QuickSearchBatch], term: String,
                               commands: [PluginCommand]) async -> ([QuickAction], Set<String>) {
        let matches = QuickActionSearch.results(for: term, candidates: snapshots.flatMap(\.results), commands: commands)
        var seen = Set<String>()
        var duplicates = Set<String>()
        for case .local(let item) in matches where !seen.insert(item.name).inserted {
            duplicates.insert(item.name)
        }
        return (matches, duplicates)
    }

    @discardableResult
    func select(_ id: QuickAction.ID) -> Bool {
        guard !isExecuting, !isComposing else { return false }
        if id == selectedID {
            manualSelection = true
            return true
        }
        guard let index = results.firstIndex(where: { $0.id == id }) else { return false }
        select(at: index)
        return true
    }

    private func select(at index: Int) {
        manualSelection = true
        guard selectedIndex != index else { return }
        selectedIndex = index
        feedback = nil
    }

    func move(by delta: Int) {
        guard !results.isEmpty, !isExecuting, !isComposing else { return }
        let index = selectedIndex ?? (delta > 0 ? -1 : 0)
        select(at: (index + delta % results.count + results.count) % results.count)
    }

    func confirm(_ operation: Operation) -> (action: QuickAction, token: Int)? {
        guard queryConfiguration == configuration else {
            refreshIfNeeded()
            return nil
        }
        guard isActive, !isExecuting, !isComposing, let selection else { return nil }
        switch operation {
        case .activate: break
        case .enqueue: guard selection.canTranslate else { return nil }
        case .reveal: guard case .local(let item) = selection, !item.isApplication else { return nil }
        }
        manualSelection = true
        feedback = nil
        isExecuting = true
        return (selection, revision)
    }

    func isCurrentExecution(_ token: Int) -> Bool {
        isExecuting && accepts(token)
    }

    func finish(token: Int, error: String? = nil) -> Bool {
        guard isCurrentExecution(token) else { return false }
        isExecuting = false
        feedback = error
        return error == nil
    }
}
