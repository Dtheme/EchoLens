import AppKit
import Carbon
import Foundation
import Testing
@testable import EchoLens

@MainActor
struct ShortcutRecordingTests {
    @Test(arguments: [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")])
    func acceptsEachSingleModifierWithAFunctionKey(modifier: Int, symbol: String) {
        let shortcut = QuickTranslationShortcut(keyCode: UInt32(kVK_F12), modifiers: UInt32(modifier))
        #expect(shortcut.modifierSymbols == symbol)
        #expect(shortcut.recordingValidationIssue == nil)
        #expect(shortcut.display == "\(symbol) F12")
    }

    @Test func rejectsCombinationsThatWouldInterceptShiftTypingOrNavigation() {
        for key in [kVK_ANSI_A, kVK_Space, kVK_Tab, kVK_LeftArrow, kVK_Return] {
            let shortcut = QuickTranslationShortcut(keyCode: UInt32(key), modifiers: UInt32(shiftKey))
            #expect(shortcut.recordingValidationIssue != nil)
        }
        let plainKey = QuickTranslationShortcut(keyCode: UInt32(kVK_F12), modifiers: 0)
        let additionalModifier = QuickTranslationShortcut(keyCode: UInt32(kVK_RightCommand), modifiers: UInt32(optionKey))
        #expect(plainKey.recordingValidationIssue != nil)
        #expect(additionalModifier.recordingValidationIssue != nil)
        #expect(QuickTranslationShortcut.standard.recordingValidationIssue == nil)
    }

    @Test(arguments: [kVK_ANSI_T, kVK_ANSI_L, kVK_ANSI_D, kVK_ANSI_P])
    func existingLiveDefaultsFitTheThreeKeyLimit(key: Int) {
        let shortcut = QuickTranslationShortcut(keyCode: UInt32(key), modifiers: UInt32(optionKey | cmdKey))
        #expect(shortcut.validationIssue == nil)
        #expect(shortcut.recordingValidationIssue == nil)
    }

    @Test func acceptsThreeKeysFromAKeyboardEventAndRejectsFour() throws {
        let threeKeys = try keyboardShortcut(flags: [.control, .option])
        let fourKeys = try keyboardShortcut(flags: [.control, .option, .command])

        #expect(threeKeys.display == "⌃⌥ F12")
        #expect(threeKeys.recordingValidationIssue == nil)
        #expect(fourKeys.display == "⌃⌥⌘ F12")
        #expect(fourKeys.recordingValidationIssue != nil)
    }

    @Test func preservesThePreviouslySavedQuickTranslationFormat() throws {
        let data = Data("{\"keyCode\":\(kVK_F12),\"modifiers\":\(cmdKey | optionKey | shiftKey)}".utf8)
        let shortcut = try JSONDecoder().decode(QuickTranslationShortcut.self, from: data)
        #expect(shortcut.validationIssue == nil)
        #expect(shortcut.recordingValidationIssue != nil)
        #expect(shortcut.display == "⌥⇧⌘ F12")
        let fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(shortcut)) as? [String: Int])
        #expect(fields == ["keyCode": kVK_F12, "modifiers": cmdKey | optionKey | shiftKey])
    }

    @Test func compactDisplayUsesMenuStyleGlyphsWithoutSpaces() {
        #expect(QuickTranslationShortcut(keyCode: UInt32(kVK_F12), modifiers: UInt32(cmdKey | shiftKey)).compactDisplay == "⇧⌘F12")
        #expect(QuickTranslationShortcut.standard.compactDisplay == "⌥" + L10n.tr("空格"))
        #expect(QuickTranslationShortcut(keyCode: UInt32(kVK_F12), modifiers: UInt32(cmdKey | shiftKey)).keyCapLabels == ["⇧", "⌘", "F12"])
        #expect(QuickTranslationShortcut.standard.keyCapLabels == ["⌥", L10n.tr("空格")])
    }

    private func keyboardShortcut(flags: NSEvent.ModifierFlags) throws -> QuickTranslationShortcut {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
            windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
            isARepeat: false, keyCode: UInt16(kVK_F12)
        ))
        return QuickTranslationShortcut(event: event)
    }
}
