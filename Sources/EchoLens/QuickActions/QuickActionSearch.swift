import Foundation

enum QuickTranslationStartMode: String, CaseIterable {
    case translation, search

    var title: String {
        self == .translation ? L10n.tr("快译优先") : L10n.tr("搜索优先")
    }
}

enum QuickAction: Equatable, Identifiable, Sendable {
    enum Command: String, CaseIterable, Sendable {
        case shot, doc, history, check, settings

        var title: String { L10n.tr(label) }

        static func isReserved(_ keyword: String) -> Bool {
            allCases.contains { $0.rawValue == keyword || $0.aliases.contains(keyword) }
        }

        fileprivate var label: String {
            switch self {
            case .shot: "截屏翻译"
            case .doc: "文档与字幕翻译"
            case .history: "翻译记录"
            case .check: "会前检查"
            case .settings: "设置"
            }
        }

        fileprivate var aliases: [String] {
            switch self {
            case .shot: ["截图", "框选", "jt", "jp", "screenshot"]
            case .doc: ["文件", "字幕", "pdf", "srt", "wd", "subtitle"]
            case .history: ["历史", "会话", "jl", "ls"]
            case .check: ["检查", "检测", "hq", "jc"]
            case .settings: ["偏好", "设置", "sz", "preferences"]
            }
        }
    }

    case command(Command)
    case plugin(PluginCommand)
    case local(QuickLocalItem)
    case value(QuickValue)
    case browser(PluginBrowserLink)

    var id: String {
        switch self {
        case .command(let command): command.rawValue
        case .plugin(let manifest): "plugin:" + manifest.id
        case .local(let item): item.id
        case .browser(let link): "browser:" + link.url.absoluteString
        case .value(let value): "value:" + (value.resultID ?? value.description)
        }
    }

    var title: String {
        switch self {
        case .command(let command): command.title
        case .plugin(let manifest): manifest.title
        case .local(let item): item.name
        case .browser(let link): link.title
        case .value(let value): value.description
        }
    }

    var canTranslate: Bool {
        guard case .local(let item) = self, !item.isApplication else { return false }
        return TranslationDocumentFormat(fileExtension: item.url.pathExtension) != nil
    }
}

enum QuickActionSearch {
    static func results(for text: String, candidates: [QuickAction] = [],
                        commands: [PluginCommand] = []) -> [QuickAction] {
        let query = normalize(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !query.isEmpty else {
            return QuickAction.Command.allCases.map(QuickAction.command) + commands.map(QuickAction.plugin)
        }
        var matches: [(rank: Int, action: QuickAction)] = []
        let shortCode = query.count == 1 && query.first?.isASCII == true
        for command in QuickAction.Command.allCases {
            var rank = score(command.rawValue, query: query, fuzzy: true)
            if !shortCode {
                rank = command.aliases.contains(query) ? 0 : min(rank,
                    score(command.label, query: query, fuzzy: true),
                    score(normalize(command.title), query: query, fuzzy: true))
            }
            if rank < 5 { matches.append((rank, .command(command))) }
        }
        for command in commands {
            let rank = min(score(command.keyword, query: query, fuzzy: true),
                           score(normalize(command.title), query: query, fuzzy: true),
                           score(normalize(command.name), query: query, fuzzy: true),
                           command.browserAction.map { score($0.phrase, query: query, fuzzy: true) } ?? 5)
            if rank < 5 { matches.append((rank, .plugin(command))) }
        }

        var seen = Set<String>(minimumCapacity: candidates.count)
        var ranks: [String: Int] = [:]
        func localRank(_ name: String) -> Int {
            if let rank = ranks[name] { return rank }
            let rank = score(normalize(name), query: query)
            ranks[name] = rank
            return rank
        }
        for candidate in candidates {
            guard !Task.isCancelled else { return [] }
            guard seen.insert(candidate.id).inserted else { continue }
            if case .value = candidate {
                matches.append((1, candidate))
                continue
            }
            guard case .local(let item) = candidate else { continue }
            var rank = localRank(item.name)
            // A file's stem can only improve a prefix match. An app may have an unrelated display name.
            if rank == 2 || !item.name.hasPrefix(item.stem) {
                rank = min(rank, localRank(item.stem))
            }
            if rank < 5 { matches.append((max(1, rank), .local(item))) }
        }

        let ordered = try? matches.sorted { left, right in
            try Task.checkCancellation()
            if left.rank != right.rank { return left.rank < right.rank }
            // Keep registration order for equally ranked non-file results.
            guard case .local(let a) = left.action else {
                if case .command = right.action { return false }
                if case .command = left.action { return true }
                if case .local = right.action { return true }
                return false
            }
            guard case .local(let b) = right.action else { return false }
            if a.isApplication != b.isApplication { return a.isApplication }
            if !a.isApplication {
                let lhs = a.modified ?? .distantPast
                let rhs = b.modified ?? .distantPast
                if lhs != rhs { return lhs > rhs }
            }
            if a.name == b.name { return a.id < b.id }
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
        return ordered?.map(\.action) ?? []
    }

    private static func normalize(_ value: String) -> String {
        value.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func score(_ name: String, query: String, fuzzy: Bool = false) -> Int {
        if name == query { return 0 }
        if name.hasPrefix(query) { return 2 }
        if name.contains(query) { return 3 }
        guard fuzzy else { return 5 }
        var rest = name[...]
        for letter in query {
            guard let index = rest.firstIndex(of: letter) else { return 5 }
            rest = rest[rest.index(after: index)...]
        }
        return 4
    }
}
