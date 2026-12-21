import Carbon
import Foundation
import Testing
@testable import EchoLens

@MainActor
struct HotkeyManagerTests {
    @Test func searchesActionsByNameAndKeyCombinationInListOrder() throws {
        try withDefaults { defaults in
            let hotkeys = HotkeyManager(defaults: defaults, activatesHotKeys: false)
            @MainActor func actions(_ query: String) -> [HotkeyManager.Action] {
                ShortcutSection.results(for: query, hotkeys: hotkeys).flatMap(\.actions)
            }
            #expect(actions("  ") == HotkeyManager.Action.allCases)
            #expect(actions(L10n.tr("截屏翻译")) == [.regionQuickTranslation])
            #expect(actions(L10n.tr("Echo 快译").lowercased()) == [.quickTranslation])
            #expect(actions("⌥") == [
                .startStopTranslation, .adjustSubtitleLayout, .toggleSubtitleHistory, .quickTranslation
            ])
            #expect(actions("⌘⇧A") == [.regionQuickTranslation])
            #expect(actions("Shift + CMD + a") == [.regionQuickTranslation])
            #expect(actions("Ctrl Shift F") == [.documentTranslation])
            #expect(actions("option-space") == [.quickTranslation])
            #expect(actions("⌘A").isEmpty)
            #expect(actions("没有此项").isEmpty)
            for action in HotkeyManager.Action.allCases {
                #expect(actions(hotkeys.shortcut(for: action).display) == [action])
            }
        }
    }

    @Test func searchTracksEditsAndDisabledBindings() throws {
        try withDefaults { defaults in
            defaults.set(false, forKey: "quickTranslationShortcutEnabled")
            let hotkeys = HotkeyManager(defaults: defaults, activatesHotKeys: false)
            @MainActor func actions(_ query: String) -> [HotkeyManager.Action] {
                ShortcutSection.results(for: query, hotkeys: hotkeys).flatMap(\.actions)
            }
            let shortcut = QuickTranslationShortcut(keyCode: UInt32(kVK_F18), modifiers: UInt32(controlKey | shiftKey))
            #expect(hotkeys.changeShortcut(for: .quickTranslation, to: shortcut) == nil)
            #expect(actions("⌃⇧F18") == [.quickTranslation])
            #expect(actions("⌥" + L10n.tr("空格")).isEmpty)
            #expect(actions("⌃⇧F1").isEmpty)
        }
    }

    @Test func searchesWindowShortcutsWithoutLosingTheirContext() throws {
        try withDefaults { defaults in
            let hotkeys = HotkeyManager(defaults: defaults, activatesHotKeys: false)
            @MainActor func sections(_ query: String) -> [ShortcutSection] {
                ShortcutSection.results(for: query, hotkeys: hotkeys)
            }
            #expect(sections("cmd+f").map(\.title) == [L10n.tr("文档翻译 · 阅读与编辑"), L10n.tr("翻译记录")])
            #expect(sections("⌘↩").flatMap(\.commands).count == 5)
            #expect(sections("cmd+return").map(\.title) == sections("⌘回车").map(\.title))
            #expect(sections("⌘-").flatMap(\.commands).map(\.title) == [L10n.tr("缩小文字")])
            #expect(sections(L10n.tr("对照原图")).first?.title == L10n.tr("截屏翻译 · 结果"))
            #expect(sections(L10n.tr("截屏翻译")).count == 3)
            #expect(sections("不存在的功能").isEmpty)
            for section in ShortcutSection.all {
                #expect(Set(section.commands.map(\.id)).count == section.commands.count)
                for command in section.commands {
                    for keys in command.keys {
                        let group = sections(keys).first { $0.id == section.id }
                        #expect(group?.commands.contains(where: { $0.id == command.id }) == true)
                    }
                }
            }
        }
    }

    @Test func keepsExistingQuickTranslationPreferencesAndOtherDefaultCombinations() throws {
        try withDefaults { defaults in
            let legacy = QuickTranslationShortcut(keyCode: UInt32(kVK_ANSI_X), modifiers: UInt32(optionKey | cmdKey))
            defaults.set(try JSONEncoder().encode(legacy), forKey: "quickTranslationShortcut")
            defaults.set(false, forKey: "quickTranslationShortcutEnabled")

            let hotkeys = HotkeyManager(defaults: defaults)
            #expect(!hotkeys.quickTranslationEnabled)
            #expect(hotkeys.shortcut(for: .quickTranslation) == legacy)
            #expect(hotkeys.activeQuickTranslationShortcut == nil)

            let defaultsByAction: [(HotkeyManager.Action, Int, Int)] = [
                (.startStopTranslation, kVK_ANSI_T, optionKey | cmdKey),
                (.adjustSubtitleLayout, kVK_ANSI_L, optionKey | cmdKey),
                (.cycleDisplayMode, kVK_ANSI_D, controlKey | shiftKey),
                (.toggleSubtitleHistory, kVK_ANSI_P, optionKey | cmdKey)
            ]
            for (action, keyCode, modifiers) in defaultsByAction {
                let expected = QuickTranslationShortcut(keyCode: UInt32(keyCode), modifiers: UInt32(modifiers))
                #expect(hotkeys.shortcut(for: action) == expected)
            }
        }
    }

    @Test func duplicateAndInvalidEditsKeepThePreviousSavedCombination() throws {
        try withDefaults { defaults in
            let existingQuick = QuickTranslationShortcut(keyCode: UInt32(kVK_F20), modifiers: UInt32(optionKey))
            let conflict = QuickTranslationShortcut(keyCode: UInt32(kVK_F19), modifiers: UInt32(optionKey))
            let oldData = try JSONEncoder().encode(existingQuick)
            defaults.set(oldData, forKey: "quickTranslationShortcut")
            defaults.set(false, forKey: "quickTranslationShortcutEnabled")
            defaults.set(try JSONEncoder().encode(conflict), forKey: "globalShortcut.1")
            defaults.set(try JSONEncoder().encode(QuickTranslationShortcut.standard), forKey: "globalShortcut.2")

            let hotkeys = HotkeyManager(defaults: defaults)
            let duplicate = hotkeys.changeShortcut(for: .quickTranslation, to: conflict)
            #expect(duplicate?.contains(HotkeyManager.Action.startStopTranslation.title) == true)
            let blockedRestore = hotkeys.restoreDefaultShortcut(for: .quickTranslation)
            #expect(blockedRestore?.contains(HotkeyManager.Action.adjustSubtitleLayout.title) == true)
            let fourKeyShortcut = QuickTranslationShortcut(keyCode: UInt32(kVK_F18), modifiers: UInt32(controlKey | optionKey | cmdKey))
            #expect(hotkeys.changeShortcut(for: .quickTranslation, to: fourKeyShortcut) != nil)
            #expect(hotkeys.shortcut(for: .quickTranslation) == existingQuick)
            #expect(defaults.data(forKey: "quickTranslationShortcut") == oldData)
        }
    }

    @Test func threeKeyEditPersistsForTheSelectedAction() throws {
        try withDefaults { defaults in
            defaults.set(false, forKey: "quickTranslationShortcutEnabled")
            let hotkeys = HotkeyManager(defaults: defaults)
            let shortcut = QuickTranslationShortcut(keyCode: UInt32(kVK_F18), modifiers: UInt32(controlKey | shiftKey))
            #expect(hotkeys.changeShortcut(for: .quickTranslation, to: shortcut) == nil)
            let reopened = HotkeyManager(defaults: defaults)
            #expect(reopened.shortcut(for: .quickTranslation) == shortcut)
            #expect(reopened.shortcut(for: .cycleDisplayMode) == HotkeyManager.Action.cycleDisplayMode.defaultShortcut)
        }
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let suite = "EchoLens.Hotkeys.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(defaults)
    }
}
