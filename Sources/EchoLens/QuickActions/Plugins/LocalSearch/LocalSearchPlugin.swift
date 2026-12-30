import Foundation

extension QuickActionPlugin {
    @MainActor static var fileSearch: Self {
        Self(id: "file-search", title: L10n.tr("文件搜索"),
             subtitle: L10n.tr("按文件名搜索，打开文件、在访达中定位或加入待译。"),
             icon: .fileSearch, usesSearchFolders: true,
             settings: [
                PluginSettingGroup(name: L10n.tr("搜索结果"), fields: [
                    PluginSetting(key: "translatableOnly", type: .toggle, name: L10n.tr("只显示可加入待译的文件"),
                                  defaultValue: "false")
                ])
             ],
             provider: .search(LocalSearchPlugin(.files)))
    }

    @MainActor static var applicationSearch: Self {
        Self(id: "application-search", title: L10n.tr("应用搜索"),
             subtitle: L10n.tr("按名称打开应用，或切换到已运行的应用。"),
             icon: .applicationSearch,
             settings: [
                PluginSettingGroup(name: L10n.tr("搜索结果"), fields: [
                    PluginSetting(key: "includeSystem", type: .toggle, name: L10n.tr("包含系统自带应用"),
                                  hint: L10n.tr("例如 Safari、日历和计算器。"), defaultValue: "true"),
                    PluginSetting(key: "prefixOnly", type: .toggle, name: L10n.tr("仅匹配名称开头"),
                                  hint: L10n.tr("查找 EchoLens 时，输入 Echo 可以匹配，输入 Lens 则不会。"),
                                  defaultValue: "false")
                ])
             ],
             provider: .search(LocalSearchPlugin(.applications)))
    }
}

@MainActor
final class LocalSearchPlugin: QuickSearchProvider {
    private let index: SpotlightSearch

    init(_ scope: SpotlightSearch.Scope, roots: [URL]? = nil) {
        index = SpotlightSearch(scope, roots: roots)
    }

    func accepts(_ term: String) -> Bool {
        term.unicodeScalars.contains { $0.properties.isIdeographic } ||
            term.lazy.filter { $0.isLetter || $0.isNumber }.prefix(2).count == 2
    }

    func search(_ term: String, excluding folders: [URL], settings: [String: String],
                publish: @escaping QuickSearchBatch.Publish) {
        index.search(term, excluding: folders, matching: { item in
            Self.matches(item, term: term, settings: settings)
        }) { items, loading, failed in
            publish(QuickSearchBatch(results: items.map(QuickAction.local), loading: loading, failed: failed))
        }
    }

    nonisolated static func matches(_ item: QuickLocalItem, term: String, settings: [String: String]) -> Bool {
        guard item.isApplication else {
            return settings["translatableOnly"] != "true" || QuickAction.local(item).canTranslate
        }
        if settings["includeSystem"] == "false", item.isSystemApplication { return false }
        guard settings["prefixOnly"] == "true" else { return true }
        let options: String.CompareOptions = [.anchored, .caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        return item.name.range(of: term, options: options) != nil ||
            item.stem.range(of: term, options: options) != nil
    }

    func cancelQuery() { index.cancelQuery() }
    func stop() { index.stop() }
}
