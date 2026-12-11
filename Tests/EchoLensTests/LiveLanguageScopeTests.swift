import Foundation
import Testing
@testable import EchoLens

@MainActor
struct LiveLanguageScopeTests {
    @Test func keepsMatchingLegacyValuesAsTheSharedDirection() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("fr-FR", forKey: "micLanguage")
        defaults.set("fr-FR", forKey: "systemLanguage")
        defaults.set("ja", forKey: "micTargetLanguage")
        defaults.set("ja", forKey: "systemTargetLanguage")

        let migrated = AppState(defaults: defaults)
        #expect(migrated.liveLanguageScope == .shared)
        #expect(migrated.sharedSourceLanguage.rawValue == "fr-FR")
        #expect(migrated.sharedTargetLanguage.rawValue == "ja")
        migrated.sharedSourceLanguage = .english
        migrated.liveLanguageScope = .bySource
        #expect(migrated.languageSelection(for: .microphone).rawValue == "fr-FR")
        #expect(migrated.languageSelection(for: .system).rawValue == "fr-FR")
    }

    @Test func preservesDifferentLegacyTargetsWhenOriginalLanguagesMatch() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("en-US", forKey: "micLanguage")
        defaults.set("en-US", forKey: "systemLanguage")
        defaults.set("zh-CN", forKey: "micTargetLanguage")
        defaults.set("ja", forKey: "systemTargetLanguage")

        let migrated = AppState(defaults: defaults)
        #expect(migrated.liveLanguageScope == .bySource)
        #expect(migrated.languageSelection(for: .microphone) == .english)
        #expect(migrated.languageSelection(for: .system) == .english)
        #expect(migrated.targetLanguage(for: .microphone, recognizedAs: .english) == .chinese)
        #expect(migrated.targetLanguage(for: .system, recognizedAs: .english).rawValue == "ja")
    }

    @Test func firstSwitchCopiesTheSharedDirectionAndLaterSwitchesKeepBothModes() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = AppState(defaults: defaults)
        state.setLanguageSelection(.english, for: .system)
        state.sharedTargetLanguage = .chinese
        #expect(state.languageSelection(for: .microphone) == .english)

        state.liveLanguageScope = .bySource
        #expect(state.languageSelection(for: .microphone) == .english)
        #expect(state.languageSelection(for: .system) == .english)
        #expect(state.targetLanguageSelection(for: .microphone) == .chinese)
        #expect(state.targetLanguageSelection(for: .system) == .chinese)
        state.setLanguageSelection(.chinese, for: .system)
        state.systemTargetLanguage = .english

        state.liveLanguageScope = .shared
        state.swapLanguages()
        state.resetSourceLanguageSelections()
        let restored = AppState(defaults: defaults)
        #expect(restored.liveLanguageScope == .shared)
        #expect(restored.languageSelection(for: .microphone) == .auto)
        #expect(restored.languageSelection(for: .system) == .auto)
        #expect(restored.targetLanguageSelection(for: .system) == .chinese)

        restored.liveLanguageScope = .bySource
        #expect(restored.languageSelection(for: .microphone) == .english)
        #expect(restored.languageSelection(for: .system) == .chinese)
        #expect(restored.targetLanguageSelection(for: .microphone) == .chinese)
        #expect(restored.targetLanguageSelection(for: .system) == .english)
        restored.resetSourceLanguageSelections()
        #expect(restored.languageSelection(for: .microphone) == .auto)
        #expect(restored.languageSelection(for: .system) == .auto)
        #expect(restored.targetLanguageSelection(for: .microphone) == .chinese)
        #expect(restored.targetLanguageSelection(for: .system) == .english)
    }
}
