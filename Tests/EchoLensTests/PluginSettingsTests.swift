import Carbon
import Foundation
import Testing
@testable import EchoLens

@MainActor
struct PluginSettingsTests {
    private let suite = "EchoLens.PluginPreferences.\(UUID().uuidString)"
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    @Test func pluginUsageReflectsTheConfiguredLauncherAndSearchMode() throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let hotkeys = HotkeyManager(defaults: defaults, activatesHotKeys: false)
        let custom = QuickTranslationShortcut(keyCode: UInt32(kVK_F18), modifiers: UInt32(controlKey | shiftKey))
        try #require(hotkeys.changeShortcut(for: .quickTranslation, to: custom) == nil)
        let files = PluginUsage.shortcuts(for: .fileSearch, start: .translation, hotkeys: hotkeys)
        #expect(files.first?.keys == [custom.display])
        #expect(files.flatMap(\.keys).contains("/"))
        #expect(files.flatMap(\.keys).contains("⌘ R"))
        #expect(files.flatMap(\.keys).contains("⌥ ↩"))
        let apps = PluginUsage.shortcuts(for: .applicationSearch, start: .search, hotkeys: hotkeys)
        #expect(!apps.flatMap(\.keys).contains("/"))
        #expect(!apps.flatMap(\.keys).contains("⌘ R"))
        _ = hotkeys.setQuickTranslationEnabled(false)
        let calculator = PluginUsage.shortcuts(for: .calculator, start: .translation, hotkeys: hotkeys)
        #expect(calculator.first?.keys == [L10n.tr("已关闭")])
        #expect(calculator.contains { $0.title == L10n.tr("复制结果") && $0.keys == ["↩"] })
        #expect(calculator.last?.keys == ["⇧⌘ C"])
        #expect(!PluginUsage.shortcuts(for: .calculator, start: .search, hotkeys: hotkeys)
            .flatMap(\.keys).contains("⇧⌘ C"))
        #expect(!calculator.flatMap(\.keys).contains("/"))
    }

    @Test func builtInValuesPersistAndInvalidateBothKindsOfPreview() throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppState(defaults: defaults)
        let plugins = app.quickActionPlugins
        #expect(plugins.installed.map(\.icon) == [.calculator, .fileSearch, .applicationSearch])
        let calculator = try #require(plugins.installed.first)
        let quick = QuickTranslationModel(state: app)
        quick.input = "Total 2 / 3"
        let search = QuickActionsModel(state: app)
        search.begin(.slash)
        defer { search.end() }
        search.edit("2/3", composing: false)
        #expect(quick.inlinePreview?.value?.text == "0.666666666667")
        #expect(search.selection?.title == "≈ 0.666666666667")
        plugins.setValue("2", key: "precision", for: calculator)
        #expect(quick.inlinePreview?.value?.text == "0.67")
        #expect(search.confirm(.activate) == nil)
        #expect(search.selection?.title == "≈ 0.67")
        search.edit("1/1000", composing: false)
        #expect(search.feedback == L10n.tr("结果太小，请在计算器设置中增加小数位数"))
        #expect(search.selection == nil && search.confirm(.activate) == nil)
        plugins.setValue("false", key: "inText", for: calculator)
        #expect(quick.inlinePreview == nil)
        quick.input = "1/3"
        #expect(quick.inlinePreview?.value?.text == "0.33")
        let new = AppState(defaults: defaults).quickActionPlugins
        let restored = try #require(new.installed.first)
        #expect(restored.values == ["precision": "2", "inText": "false"])
        new.setValue("42", key: "precision", for: restored)
        new.setValue("true", key: "other", for: restored)
        #expect(new.settingsRevision == 0)
        new.resetSettings(for: restored)
        #expect(defaults.object(forKey: restored.settingsKey) == nil)
        #expect(new.preview("1/3", in: .translation)?.value?.text == "0.333333333333")
        #expect(new.installed[1].values == ["translatableOnly": "false"])
        #expect(new.installed[1].fields.first?.displayHint == nil)
    }

    @Test func preferencesFilterApplicationsAndFilesSeparately() {
        func item(_ path: String, name: String, app: Bool = false) -> QuickLocalItem {
            .init(url: URL(filePath: path), name: name, isApplication: app, modified: nil)
        }
        let app = item("/System/Applications/Calculator.app", name: "计算器", app: true)
        let own = item("/Applications/EchoLens.app", name: "EchoLens", app: true)
        let prefix = ["prefixOnly": "true"]
        #expect(LocalSearchPlugin.matches(app, term: "算", settings: [:]))
        #expect(!LocalSearchPlugin.matches(app, term: "算", settings: prefix))
        #expect(LocalSearchPlugin.matches(app, term: "计", settings: prefix))
        #expect(LocalSearchPlugin.matches(app, term: "cal", settings: prefix))
        #expect(!LocalSearchPlugin.matches(app, term: "cal", settings: ["includeSystem": "false"]))
        #expect(LocalSearchPlugin.matches(own, term: "Echo", settings: ["includeSystem": "false"]))
        let documents = ["translatableOnly": "true"]
        #expect(LocalSearchPlugin.matches(item("/test.srt", name: "test.srt"), term: "test", settings: documents))
        #expect(!LocalSearchPlugin.matches(item("/test.xls", name: "test.xls"), term: "test", settings: documents))
    }

    @Test func hidingSystemApplicationsAlsoHidesTheirPublicLinks() {
        let url = URL(filePath: "/Applications/Safari.app")
        guard url.resolvingSymlinksInPath().path.hasPrefix(QuickLocalItem.cryptexApps) else { return }
        let app = QuickLocalItem(url: url, name: "Safari", isApplication: true, modified: nil)
        #expect(LocalSearchPlugin.matches(app, term: "saf", settings: [:]))
        #expect(!LocalSearchPlugin.matches(app, term: "saf", settings: ["includeSystem": "false"]))
    }

    @Test func invalidOrUnknownSettingsAreNeverForwarded() throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let calculator = QuickActionPlugin.calculator
        defaults.set(["precision": "-1", "unknown": "NO", "inText": "false"], forKey: calculator.settingsKey)
        let app = AppState(defaults: defaults)
        let registered = try #require(app.quickActionPlugins.installed.first)
        #expect(registered.values == ["precision": "12", "inText": "false"])
        #expect(app.quickActionPlugins.installed.allSatisfy { PluginSettingGroup.valid($0.settings) })
        let valid = PluginSetting(key: "iso", type: .toggle, name: "ISO", defaultValue: "false")
        let group = PluginSettingGroup(name: "Output", fields: [valid])
        #expect(PluginSettingGroup.valid([]))
        #expect(PluginSettingGroup.valid([group]))
        #expect(!PluginSettingGroup.valid([group, group]))
        #expect(!PluginSettingGroup.valid([.init(name: "Empty", fields: [])]))
        #expect(!PluginSettingGroup.valid([.init(name: "", fields: [valid])]))
        #expect(!PluginSetting(key: "../notvalid", type: .toggle, name: "A", defaultValue: "true").isValid)
        #expect(!PluginSetting(key: "iso", type: .toggle, name: "A", defaultValue: "1").isValid)
        #expect(!PluginSetting(key: "iso", type: .choice, name: "A", defaultValue: "x").isValid)
        let options: [PluginSetting.Option] = [.init(value: "x", name: "X"), .init(value: "x", name: "Y")]
        #expect(!PluginSetting(key: "iso", type: .choice, name: "A", defaultValue: "x", options: options).isValid)
        #expect(!PluginSetting(key: "iso", type: .toggle, name: "A", defaultValue: "true", options: options).isValid)
        let fields = (0..<25).map { PluginSetting(key: "flag\($0)", type: .toggle, name: "A", defaultValue: "true") }
        #expect(!PluginSettingGroup.valid([.init(name: "A", fields: fields)]))
        #expect(PluginSettingGroup.valid([.init(name: "A", fields: Array(fields.prefix(24)))]))
        #expect(!PluginSettingGroup.valid(fields.prefix(9).map { .init(name: "A", fields: [$0]) }))
    }

    @Test func settingHintsAreOptionalLocalizedAndNeverPartOfSettingsValues() throws {
        let old = Data(#"{"key":"iso","type":"toggle","name":"ISO 8601","defaultValue":"true"}"#.utf8)
        var field = try JSONDecoder().decode(PluginSetting.self, from: old)
        #expect(field.isValid && field.displayHint == nil)
        field.localizedHints = ["zh-Hans": "额外显示 UTC 时间。"]
        #expect(!field.isValid)
        let hint = String(repeating: "a", count: 120)
        field.hint = hint
        #expect(field.isValid)
        #expect(field.displayHint == PluginManifest.localized(hint, field.localizedHints))
        #expect(try JSONDecoder().decode(PluginSetting.self, from: JSONEncoder().encode(field)) == field)
        var plugin = QuickActionPlugin.calculator
        plugin.settings = [.init(name: "Display", fields: [field])]
        #expect(plugin.resolvedSettings([:]) == ["iso": "true"])
        field.hint = String(repeating: "a", count: 121)
        #expect(!field.isValid)
        field.hint = "Add UTC time."
        for invalid in [" ", "two\nlines", "a\u{202E}b", String(repeating: "字", count: 121)] {
            field.localizedHints = ["zh": invalid]
            #expect(!field.isValid)
        }
    }

    @Test func destinationsStayBoundToCommandInput() throws {
        func allowed(_ target: String, query: String, action: PluginBrowserAction = .openURL,
                     settings: [String: String] = [:]) -> Bool {
            PluginBrowserLink(action: action, target: target, query: query, settings: settings) != nil
        }
        #expect(allowed("https://example.com", query: "example.com"))
        for target in ["https://例子.测试/中文", "https://localhost:8443/page", "HTTP://127.0.0.1:8123",
                       "https://[::1]:8080", "https://example.org/?q=%25%2B", "https://example.org./path:"] {
            #expect(allowed(target, query: target))
        }
        #expect(!allowed("https://example.com", query: "example.com", settings: ["autoHTTPS": "false"]))
        #expect(!allowed("https://example.net", query: "example.com"))
        for target in ["file:///tmp", "ftp://example.com", "javascript:x", "https://name:pass@example.com/",
                       "https://example.com:65536", "https://example.com\\other", "https://example.com\n",
                       "https://example.org:", "https://example.org:99999999999999999999999999/",
                       "https://999.0.0.1", "https://[example.org]", "https://a..example", "https://-a.org/",
                       "https://a.example/search?q=%zz", "http://example.org%2fother.org"] {
            #expect(!allowed(target, query: target))
        }
        let google = "https://www.google.com/search?q="
        #expect(allowed(google + "a%2Bb", query: "a+b", action: .googleSearch))
        for wrong in [google + "c", google + "a&q=c", google + "a#test", google + "a&unexpected=1",
                      "https://www.google.com.example.org/search?q=a", "http://www.google.com/search?q=a"] {
            #expect(!allowed(wrong, query: "a", action: .googleSearch))
        }
        let command = PluginCommand(keyword: "sample", name: "Open", localizedNames: nil,
                                    example: "a", browserAction: .openURL)
        #expect(!command.isValid)
    }

    @Test func restoringSourcePreservesBrowserCommandEligibility() {
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = QuickTranslationModel(state: AppState(defaults: defaults), translate: { _, _, _, engine in
            .init(text: "Fixture", source: .chinese, target: .english, engine: engine)
        })
        defer { model.stop() }
        for automatic in [false, true] {
            model.didPaste("谷歌", automatically: automatic)
            model.clear()
            #expect(model.undoClear())
            #expect(model.input == "谷歌")
            #expect(!model.canStartBrowserCommand("谷歌搜索"))
            #expect(model.canStartBrowserCommand("谷歌搜索", replacingAll: true))
        }
        model.clear()
        model.returnFromSearch(original: "打开链")
        #expect(!model.canStartBrowserCommand("打开链接"))
        model.didEditFromKeyboard("谷歌", isComposing: false, replacingAll: true)
        model.clear()
        #expect(model.undoClear())
        #expect(model.canStartBrowserCommand("谷歌搜索"))
    }

    @Test func togglingProviderInvalidatesItsPreviousSelection() throws {
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppState(defaults: defaults)
        let plugins = app.quickActionPlugins
        let calculator = try #require(plugins.installed.first)
        let model = QuickActionsModel(state: app)
        model.begin(.slash)
        defer { model.end() }
        model.edit("3+7", composing: false)
        plugins.setEnabled(false, for: calculator)
        plugins.setEnabled(true, for: calculator)
        #expect(model.confirm(.activate) == nil)
        #expect(model.selection?.title == "10")
        #expect(model.confirm(.activate) != nil)
    }

    @Test func pastedSourceDoesNotBecomeABrowserCommandDuringEditing() {
        defer { defaults.removePersistentDomain(forName: suite) }
        let app = AppState(defaults: defaults)
        let search = QuickActionsModel(state: app)
        let model = QuickTranslationModel(state: app, translate: { _, _, _, engine in
            .init(text: "Fixture", source: .chinese, target: .english, engine: engine)
        })
        #expect(search.browserPhrase(in: "打开链接 example.com") == nil)
        #expect(model.canStartBrowserCommand("打开链接"))
        model.didPaste("打开链接 example.com", automatically: true)
        defer { model.stop() }
        #expect(!model.canStartBrowserCommand("打开链接"))
        model.didEditFromKeyboard("打开链接 example.com abc", isComposing: true)
        #expect(!model.canStartBrowserCommand("打开链接"))
        model.didEditFromKeyboard("", isComposing: false)
        model.didEditFromKeyboard("谷歌", isComposing: false)
        #expect(model.canStartBrowserCommand("谷歌搜索"))
        #expect(!model.canStartBrowserCommand("打开链接"))
    }
}
