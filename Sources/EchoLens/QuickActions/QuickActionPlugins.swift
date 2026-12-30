import Foundation
import Observation

enum QuickActionIcon: Equatable, Sendable {
    case system(String)
    case calculator
    case fileSearch
    case applicationSearch
}

struct QuickValue: Equatable, Sendable {
    let text: String
    let icon: QuickActionIcon
    let description: String
    var displayPrefix = ""
    var detail: String?
    var resultID: String?
}

enum QuickPreview: Equatable {
    case value(QuickValue, standalone: Bool)
    case notice(String, warning: Bool)

    var isStandalone: Bool {
        if case .value(_, let standalone) = self { return standalone }
        return true
    }

    var value: QuickValue? {
        guard case .value(let value, _) = self else { return nil }
        return value
    }
}

struct QuickSearchBatch: Sendable {
    typealias Publish = @MainActor @Sendable (QuickSearchBatch) -> Void

    var results: [QuickAction] = []
    var loading = false
    var failed = false
    var notice: String?
}

@MainActor
protocol QuickSearchProvider: AnyObject {
    func accepts(_ term: String) -> Bool
    func search(_ term: String, excluding folders: [URL], settings: [String: String],
                publish: @escaping QuickSearchBatch.Publish)
    func cancelQuery()
    func stop()
}

struct QuickActionPlugin: Identifiable {
    enum Mode { case translation, search }
    enum Provider {
        case preview(@MainActor (String, Mode, [String: String]) -> QuickPreview?)
        case search(any QuickSearchProvider)
    }

    let id: String
    let title: String
    let subtitle: String
    let icon: QuickActionIcon
    var usesSearchFolders = false
    var external: ExternalPlugin?
    fileprivate(set) var logo: PluginLogo?
    var settings: [PluginSettingGroup] = []
    fileprivate(set) var values: [String: String] = [:]
    let provider: Provider

    @MainActor
    func loadingSettings(from defaults: UserDefaults, directory: URL = ExternalPlugin.directory) -> Self {
        var plugin = self
        plugin.logo = PluginLogo.restore(for: id, defaults: defaults, in: directory)
        let saved = defaults.dictionary(forKey: settingsKey) as? [String: String] ?? [:]
        plugin.values = resolvedSettings(saved)
        return plugin
    }
}

@MainActor
@Observable
final class QuickActionPlugins {
    private(set) var installed: [QuickActionPlugin]
    private let defaults: UserDefaults
    private let directory: URL
    private static let externalKey = "externalQuickActionPlugins.v1"
    private static let disabledKey = "disabledQuickActionPlugins"
    private(set) var disabledIDs: Set<String>
    private(set) var settingsRevision = 0

    init(defaults: UserDefaults, installed: [QuickActionPlugin]? = nil, directory: URL = ExternalPlugin.directory) {
        self.defaults = defaults
        self.directory = directory
        var ids = Set<String>()
        self.installed = (installed ?? [.calculator, .fileSearch, .applicationSearch])
            .filter { !$0.id.isEmpty && ids.insert($0.id).inserted }
            .map { $0.loadingSettings(from: defaults, directory: directory) }
        disabledIDs = Set(defaults.stringArray(forKey: Self.disabledKey) ?? [])
        if let data = defaults.data(forKey: Self.externalKey),
           var saved = try? JSONDecoder().decode([ExternalPlugin].self, from: data) {
            let identifiers = Set(saved.map(\.manifest.id))
            var migrated = false
            for index in saved.indices where saved[index].manifest.isValid {
                if saved[index].manifest.migrateExampleIdentifier(excluding: identifiers) { migrated = true }
                if !conflicts(with: saved[index].manifest, token: saved[index].token) { register(saved[index]) }
            }
            if migrated, let updated = try? JSONEncoder().encode(saved) {
                defaults.set(updated, forKey: Self.externalKey)
            }
        }
    }

    var activeCommands: [PluginCommand] {
        installed.compactMap(\.external).filter(\.enabled).flatMap(\.manifest.commands)
    }

    enum ImportResult { case installed, updated, unchanged }

    struct ImportPlan {
        let folder: URL
        let manifest: PluginManifest
        let digest: String
        let previous: ExternalPlugin?
        let result: ImportResult
        let incompatibleSettings: [String]

        var requiresTrust: Bool { result == .updated && previous?.enabled == true }
        var repairsCopy: Bool { result == .updated && previous?.manifest == manifest }
    }

    func prepareImport(from folder: URL) async throws -> ImportPlan {
        let (manifest, digest) = try await ExternalPlugin.inspect(folder)
        let current = installed.first { $0.external?.manifest.id == manifest.id }
        let previous = current?.external
        guard !conflicts(with: manifest, replacing: previous) else { throw PluginError.conflict }
        var result: ImportResult = .installed
        if let previous {
            switch manifest.compareVersion(to: previous.manifest) {
            case .orderedAscending: throw PluginError.olderVersion
            case .orderedSame:
                guard manifest == previous.manifest, digest == previous.digest else { throw PluginError.versionInUse }
                result = await previous.isIntact(in: directory) ? .unchanged : .updated
            case .orderedDescending: result = .updated
            }
        }
        try Task.checkCancellation()
        var incompatible: [String] = []
        if let current, result == .updated {
            let retained = current.compatibleValues(for: manifest)
            incompatible = current.fields.compactMap { field in
                guard retained[field.key] == nil, current.values[field.key] != field.defaultValue else { return nil }
                return field.title
            }
        }
        return ImportPlan(folder: folder, manifest: manifest, digest: digest, previous: previous,
                          result: result, incompatibleSettings: incompatible)
    }

    @discardableResult
    func install(from folder: URL,
                 confirmUpdate: @MainActor (ExternalPlugin, ImportPlan) async -> Bool = { _, _ in false })
        async throws -> (id: String, result: ImportResult) {
        let plan = try await prepareImport(from: folder)
        if let previous = plan.previous, plan.requiresTrust, !(await confirmUpdate(previous, plan)) {
            throw CancellationError()
        }
        return try await install(plan, trustingUpdate: plan.requiresTrust)
    }

    @discardableResult
    func install(_ plan: ImportPlan, trustingUpdate: Bool) async throws -> (id: String, result: ImportResult) {
        try Task.checkCancellation()
        guard !plan.requiresTrust || trustingUpdate else { throw CancellationError() }
        if plan.result == .unchanged, let previous = plan.previous {
            guard installed.contains(where: { $0.external == previous }) else { throw PluginError.changed }
            return (previous.id, .unchanged)
        }
        var candidate = try await ExternalPlugin.importCopy(from: plan.folder, into: directory)
        var committed = false
        defer { if !committed { try? candidate.deleteCopy(in: directory) } }
        try Task.checkCancellation()
        // Never transfer approval to a package or installation changed since the review.
        let index = installed.firstIndex { $0.id == candidate.id }
        guard candidate.digest == plan.digest, candidate.manifest == plan.manifest,
              index.flatMap({ installed[$0].external }) == plan.previous else { throw PluginError.changed }
        guard !conflicts(with: candidate.manifest, replacing: plan.previous) else { throw PluginError.conflict }
        if let previous = plan.previous, let index {
            candidate.enabled = previous.enabled
            try replace(at: index, with: candidate)
        } else {
            register(candidate)
            saveExternalPlugins()
        }
        committed = true
        return (candidate.id, plan.result)
    }

    private func replace(at index: Int, with candidate: ExternalPlugin) throws {
        let old = installed[index]
        guard let previous = old.external else { throw PluginError.conflict }
        var replacement = makePlugin(candidate)
        replacement.logo = old.logo
        replacement.values = replacement.resolvedSettings(old.compatibleValues(for: candidate.manifest))
        var next = installed
        next[index] = replacement
        let data = try JSONEncoder().encode(next.compactMap(\.external))

        // The new UUID isolates both its executable and settings from in-flight requests.
        persistSettings(replacement.values, for: replacement)
        defaults.set(data, forKey: Self.externalKey)
        do {
            try previous.deleteCopy(in: directory)
        } catch {
            saveExternalPlugins()
            defaults.removeObject(forKey: replacement.settingsKey)
            throw error
        }
        if case .search(let provider) = old.provider { provider.stop() }
        defaults.removeObject(forKey: old.settingsKey)
        installed = next
        settingsRevision &+= 1
    }

    func remove(_ plugin: QuickActionPlugin) throws {
        guard let record = plugin.external, let index = installed.firstIndex(where: {
            $0.external?.token == record.token
        }) else { return }
        if case .search(let provider) = installed[index].provider { provider.stop() }
        try record.deleteCopy(in: directory)
        try? installed[index].logo?.delete()
        PluginLogo.remember(nil, for: plugin.id, defaults: defaults)
        defaults.removeObject(forKey: installed[index].settingsKey)
        installed.remove(at: index)
        saveExternalPlugins()
    }

    private func conflicts(with manifest: PluginManifest, token: UUID? = nil, replacing old: ExternalPlugin? = nil) -> Bool {
        let keywords = manifest.keywords
        return installed.contains {
            if let old, $0.external?.token == old.token { return false }
            return $0.id == "external." + manifest.id || (token != nil && $0.external?.token == token) ||
                $0.external?.manifest.keywords.isDisjoint(with: keywords) == false
        }
    }

    private func register(_ record: ExternalPlugin) {
        installed.append(makePlugin(record).loadingSettings(from: defaults, directory: directory))
    }

    private func makePlugin(_ record: ExternalPlugin) -> QuickActionPlugin {
        let manifest = record.manifest
        return QuickActionPlugin(
            id: record.id, title: manifest.title, subtitle: manifest.commands.map { "/" + $0.keyword }.joined(separator: "   "),
            icon: .system("puzzlepiece.extension"),
            external: record, settings: manifest.settings ?? [],
            provider: .search(ExternalCommandProvider(record, directory: directory))
        )
    }

    private func saveExternalPlugins() {
        let records = installed.compactMap(\.external)
        defaults.set(try? JSONEncoder().encode(records), forKey: Self.externalKey)
    }

    var hasInlinePreview: Bool {
        installed.contains { plugin in
            if case .preview = plugin.provider { return isEnabled(plugin) }
            return false
        }
    }

    func isEnabled(_ plugin: QuickActionPlugin) -> Bool {
        if let token = plugin.external?.token {
            return installed.first { $0.external?.token == token }?.external?.enabled == true
        }
        return !disabledIDs.contains(plugin.id)
    }

    func setEnabled(_ enabled: Bool, for plugin: QuickActionPlugin) {
        guard isEnabled(plugin) != enabled else { return }
        if let token = plugin.external?.token {
            guard let index = installed.firstIndex(where: { $0.external?.token == token }) else { return }
            if !enabled, case .search(let provider) = installed[index].provider { provider.stop() }
            installed[index].external?.enabled = enabled
            saveExternalPlugins()
            settingsRevision &+= 1
            return
        }
        if enabled {
            disabledIDs.remove(plugin.id)
        } else {
            disabledIDs.insert(plugin.id)
            if case .search(let provider) = plugin.provider { provider.stop() }
        }
        defaults.set(disabledIDs.sorted(), forKey: Self.disabledKey)
        settingsRevision &+= 1
    }

    func setLogo(from source: URL?, for plugin: QuickActionPlugin) async throws {
        let logo: PluginLogo?
        if let source { logo = try await PluginLogo.save(from: source, in: directory) }
        else { logo = nil }
        do {
            try Task.checkCancellation()
            guard let index = installed.firstIndex(where: { $0.settingsKey == plugin.settingsKey }),
                  installed[index].logo === plugin.logo else { throw PluginError.changed }
            try plugin.logo?.delete()
            PluginLogo.remember(logo, for: plugin.id, defaults: defaults)
            installed[index].logo = logo
        } catch {
            try? logo?.delete()
            throw error
        }
    }

    func setValue(_ value: String, key: String, for plugin: QuickActionPlugin) {
        guard let current = installed.first(where: { $0.settingsKey == plugin.settingsKey }),
              let field = current.fields.first(where: { $0.key == key }), field.accepts(value) else { return }
        var values = current.values
        values[key] = value
        updateSettings(values, for: current)
    }

    func resetSettings(for plugin: QuickActionPlugin) {
        updateSettings(plugin.resolvedSettings([:]), for: plugin)
    }

    private func updateSettings(_ values: [String: String], for plugin: QuickActionPlugin) {
        guard let index = installed.firstIndex(where: { $0.settingsKey == plugin.settingsKey }),
              installed[index].values != values else { return }
        if case .search(let provider) = installed[index].provider { provider.cancelQuery() }
        installed[index].values = values
        persistSettings(values, for: plugin)
        settingsRevision &+= 1
    }

    private func persistSettings(_ values: [String: String], for plugin: QuickActionPlugin) {
        let baseline = plugin.resolvedSettings([:])
        let overrides = values.filter { baseline[$0.key] != $0.value }
        if overrides.isEmpty { defaults.removeObject(forKey: plugin.settingsKey) }
        else { defaults.set(overrides, forKey: plugin.settingsKey) }
    }

    func preview(_ input: String, in mode: QuickActionPlugin.Mode) -> QuickPreview? {
        guard !input.isEmpty else { return nil }
        for plugin in installed {
            guard case .preview(let evaluate) = plugin.provider, isEnabled(plugin) else { continue }
            if let result = evaluate(input, mode, plugin.values) { return result }
        }
        return nil
    }

    func providers(for term: String) -> [QuickActionPlugin] {
        guard !term.isEmpty else { return [] }
        return installed.filter { plugin in
            guard plugin.external == nil, isEnabled(plugin),
                  case .search(let provider) = plugin.provider else { return false }
            return provider.accepts(term)
        }
    }

    func stop() {
        for plugin in installed {
            if case .search(let provider) = plugin.provider { provider.stop() }
        }
    }
}
