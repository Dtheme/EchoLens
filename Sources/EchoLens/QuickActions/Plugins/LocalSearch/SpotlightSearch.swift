import Foundation
import os
import UniformTypeIdentifiers

@MainActor
final class SpotlightSearch {
    enum Scope { case files, applications }

    private let scope: Scope
    private let roots: [URL]
    private let timeout: TimeInterval
    private let queue = Lookup.makeQueue()
    private var current: Lookup?
    private var applications: [QuickLocalItem]?
    private var completion: (@MainActor ([QuickLocalItem]?) -> Void)?
    private var filtering: Task<Void, Never>?

    init(_ scope: Scope, roots: [URL]? = nil, timeout: TimeInterval = 5) {
        self.scope = scope
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.roots = roots ?? (scope == .files ? [home] : QuickLocalItem.applicationRoots(in: home))
        self.timeout = timeout
    }

    deinit {
        current?.cancel()
        filtering?.cancel()
    }

    func search(_ text: String, excluding folders: [URL] = [],
                matching include: @escaping @Sendable (QuickLocalItem) -> Bool = { _ in true },
                update: @escaping @MainActor ([QuickLocalItem], Bool, Bool) -> Void) {
        cancelQuery()
        let term = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else {
            update([], false, false)
            return
        }
        completion = { [weak self] items in
            guard let self else { return }
            guard let items, !items.isEmpty else {
                update([], false, items == nil)
                return
            }
            self.filtering = Task { [weak self] in
                let results = await Self.filter(items, term: term, include: include)
                guard let self, !Task.isCancelled else { return }
                self.filtering = nil
                update(results, false, false)
            }
        }
        if let applications {
            finish(applications)
            return
        }

        if current == nil {
            let lookup = Lookup(queue: queue, timeout: timeout, excludedFolders: folders)
            current = lookup
            lookup.start(roots: roots, term: scope == .files ? term : nil) { [weak self, weak lookup] result in
                guard let self, let lookup, current === lookup else { return }
                current = nil
                if scope == .applications { applications = result }
                finish(result)
            }
        }
        update([], true, false)
    }

    func cancelQuery() {
        completion = nil
        filtering?.cancel()
        filtering = nil
        if scope == .files {
            current?.cancel()
            current = nil
        }
    }

    func stop() {
        cancelQuery()
        current?.cancel()
        current = nil
        applications = nil
    }

    private func finish(_ items: [QuickLocalItem]?) {
        let callback = completion
        completion = nil
        callback?(items)
    }

    @concurrent
    private static func filter(_ items: [QuickLocalItem], term: String,
                               include: @Sendable (QuickLocalItem) -> Bool) async -> [QuickLocalItem] {
        var matches: [QuickLocalItem] = []
        for item in items {
            guard !Task.isCancelled else { return [] }
            if item.isApplication, !item.name.localizedStandardContains(term),
               !item.stem.localizedStandardContains(term) { continue }
            if include(item) { matches.append(item) }
        }
        return matches
    }

    // NSMetadataQuery and its observer are confined to this serial operation queue.
    private final class Lookup: @unchecked Sendable {
        private let queue: OperationQueue
        private let query = NSMetadataQuery()
        private let cancelled = OSAllocatedUnfairLock(initialState: false)
        private var observer: NSObjectProtocol?

        private let deadline: DispatchTime
        private let excludedFolders: [URL]

        static func makeQueue() -> OperationQueue {
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            queue.qualityOfService = .userInitiated
            return queue
        }

        init(queue: OperationQueue, timeout: TimeInterval, excludedFolders: [URL] = []) {
            self.queue = queue
            self.excludedFolders = excludedFolders
            deadline = .now() + timeout
        }

        func start(roots: [URL], term: String?, completion: @escaping @MainActor @Sendable ([QuickLocalItem]?) -> Void) {
            // Resolving a protected directory can block inside start() itself.
            DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self] in
                guard let self, !cancelled.withLock({ $0 }) else { return }
                cancel()
                completion(nil)
            }
            queue.addOperation { [self] in
                guard !cancelled.withLock({ $0 }) else { return }
                let roots = roots.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
                guard !cancelled.withLock({ $0 }) else { return }
                guard !roots.isEmpty else {
                    Task { @MainActor in completion([]) }
                    return
                }
                query.operationQueue = queue
                query.searchScopes = roots
                if let term {
                    query.predicate = NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, term)
                } else {
                    query.predicate = NSPredicate(format: "%K == %@", NSMetadataItemContentTypeKey, UTType.applicationBundle.identifier)
                }
                observer = NotificationCenter.default.addObserver(
                    forName: .NSMetadataQueryDidFinishGathering, object: query, queue: nil
                ) { [weak self] _ in
                    guard let self, self.observer != nil else { return }
                    let items = self.collect(roots: roots, term: term)
                    self.finish()
                    Task { @MainActor in completion(items) }
                }
                guard query.start() else {
                    finish()
                    Task { @MainActor in completion(nil) }
                    return
                }
            }
        }

        func cancel() {
            cancelled.withLock { $0 = true }
            queue.addOperation { [self] in finish() }
        }

        private func finish() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            if query.isStarted && !query.isStopped { query.stop() }
        }

        private func collect(roots: [URL], term: String?) -> [QuickLocalItem]? {
            var seen = Set<URL>()
            var items: [QuickLocalItem] = []
            var folders: [URL: Bool] = [:]
            func checkFolder(_ folder: URL) -> Bool {
                if let allowed = folders[folder] { return allowed }
                let allowed = QuickLocalItem.isSearchableFolder(folder)
                folders[folder] = allowed
                return allowed
            }
            query.enumerateResults { result, _, stop in
                if self.cancelled.withLock({ $0 }) || DispatchTime.now() >= self.deadline {
                    stop.pointee = true
                    return
                }
                guard let item = result as? NSMetadataItem,
                      var path = item.value(forAttribute: NSMetadataItemPathKey) as? String else { return }
                // Spotlight may report the physical path on the APFS Data volume.
                if path.hasPrefix("/System/Volumes/Data/") { path.removeFirst("/System/Volumes/Data".count) }
                if term == nil, path.hasPrefix(QuickLocalItem.cryptexApps) {
                    path = "/Applications/" + path.dropFirst(QuickLocalItem.cryptexApps.count)
                }
                let url = URL(filePath: path, directoryHint: term == nil ? .isDirectory : .notDirectory)
                guard term.map({ url.lastPathComponent.localizedStandardContains($0) }) ?? true,
                      seen.insert(url).inserted,
                      QuickLocalItem.isAllowed(url, application: term == nil, roots: roots,
                                                excluding: self.excludedFolders, checkFolder: checkFolder) else { return }
                let name: String
                if term == nil {
                    let display = item.value(forAttribute: NSMetadataItemDisplayNameKey) as? String
                    name = display ?? url.deletingPathExtension().lastPathComponent
                } else {
                    name = url.lastPathComponent
                }
                let modified = item.value(forAttribute: NSMetadataItemFSContentChangeDateKey) as? Date
                items.append(QuickLocalItem(url: url, name: name, isApplication: term == nil, modified: modified))
            }
            return DispatchTime.now() < deadline ? items : nil
        }
    }
}
