import Carbon
import Foundation
import Testing
@testable import EchoLens

@MainActor
struct HotkeyManagerTests {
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
