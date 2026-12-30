import Foundation
import Observation

@MainActor
@Observable
final class PluginImportSession: Identifiable {
    typealias Plan = QuickActionPlugins.ImportPlan
    enum Phase { case checking, review, installing, finished }

    struct Item: Identifiable {
        let folder: URL
        var plan: Plan?
        var error: PluginError?
        var installedID: String?
        var id: URL { folder }
        var canImport: Bool { plan != nil && plan?.result != .unchanged && error == nil && installedID == nil }
    }

    private let plugins: QuickActionPlugins
    let folders: [URL]
    private(set) var phase: Phase = .checking
    private(set) var items: [Item] = []
    private(set) var selection = Set<URL>()
    private(set) var count = 0
    private(set) var total = 0

    init(folders: [URL], plugins: QuickActionPlugins) async {
        self.folders = await ExternalPlugin.importFolders(folders)
        self.plugins = plugins
        total = self.folders.count
    }

    var selected: [Plan] {
        items.compactMap { selection.contains($0.id) ? $0.plan : nil }
    }

    var needsTrust: Bool { selected.contains(where: \.requiresTrust) }
    var containsNew: Bool { selected.contains { $0.result == .installed } }
    var hasCandidates: Bool { items.contains(where: \.canImport) }
    var successful: [Item] { items.filter { $0.installedID != nil } }
    var hasErrors: Bool { items.contains { $0.error != nil } }

    func conflicts(_ item: Item) -> Bool {
        guard phase == .review, item.canImport, !selection.contains(item.id),
              let manifest = item.plan?.manifest else { return false }
        return selected.contains {
            $0.manifest.id == manifest.id || !$0.manifest.keywords.isDisjoint(with: manifest.keywords)
        }
    }

    func select(_ item: Item, _ included: Bool) {
        guard phase == .review, item.canImport else { return }
        if !included { selection.remove(item.id) }
        else if !conflicts(item) { selection.insert(item.id) }
    }

    func check() async {
        guard phase == .checking else { return }
        var ids = Set<String>(), keywords = Set<String>()
        for url in folders {
            guard !Task.isCancelled else { return }
            do {
                let plan = try await plugins.prepareImport(from: url)
                items.append(Item(folder: url, plan: plan))
                if plan.result != .unchanged, !ids.contains(plan.manifest.id),
                   keywords.isDisjoint(with: plan.manifest.keywords) {
                    ids.insert(plan.manifest.id)
                    keywords.formUnion(plan.manifest.keywords)
                    selection.insert(url)
                }
            } catch is CancellationError { return }
            catch {
                items.append(Item(folder: url, error: error as? PluginError ?? .storage))
            }
            count += 1
        }
        phase = .review
    }

    func apply(trustingUpdates: Bool) async {
        guard phase == .review, !selection.isEmpty, !needsTrust || trustingUpdates else { return }
        phase = .installing
        count = 0
        total = selection.count
        let chosen = selection
        for index in items.indices where chosen.contains(items[index].id) {
            guard let plan = items[index].plan, !Task.isCancelled else { break }
            do {
                let result = try await plugins.install(plan, trustingUpdate: trustingUpdates)
                items[index].installedID = result.id
            } catch is CancellationError { break }
            catch { items[index].error = error as? PluginError ?? .storage }
            count += 1
        }
        phase = .finished
    }
}
