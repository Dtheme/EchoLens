import Foundation
import Testing
@testable import EchoLens

@MainActor
struct QuickTranslationEngineTests {
    @Test(arguments: [
        (TranslationEngine.deepseek, false, TranslationEngine.deepseek),
        (.doubao, false, .apple),
        (.openAI, true, .apple)
    ])
    func migratesThePreviouslyEffectiveEngineAndPersistsItIndependently(
        realtime: TranslationEngine, localOnly: Bool, expected: TranslationEngine
    ) throws {
        let suite = "EchoLens.QuickEngineMigration.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(realtime.rawValue, forKey: "translationEngine")
        defaults.set(localOnly, forKey: "quickTranslationLocalOnly")

        let state = AppState(defaults: defaults)
        #expect(state.quickTranslationEngine == expected)
        state.translationEngine = .kimi
        #expect(state.quickTranslationEngine == expected)
        #expect(AppState(defaults: defaults).quickTranslationEngine == expected)
    }

    @Test func completingQuickSetupChangesOnlyQuickTranslationAndCanRestoreItsOwnCloudEngine() throws {
        let suite = "EchoLens.QuickCloudSetup.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.translationEngine = .deepseek
        state.sessionTranslationEngine = .deepseek

        #expect(!state.chooseQuickTranslationEngine(.customAI, keyProvider: { _, _ in nil }))
        #expect(state.quickTranslationEngineChoice == .apple)
        #expect(state.cloudSetupRequest == 1)
        #expect(state.cloudConfigurationEngine == .deepseek)
        #expect(state.pendingCloudTranslationEngine == nil)

        #expect(throws: TranslatorError.self) { try state.applyCloudAddress(TranslationEngine.doubao.defaultBaseURL) }
        try state.applyCloudAddress(TranslationEngine.kimi.defaultBaseURL)
        #expect(state.quickCloudConfigurationEngine == .kimi)
        #expect(!state.completeQuickCloudSetupIfReady(keyProvider: { _, _ in nil }))
        #expect(state.completeQuickCloudSetupIfReady(keyProvider: { engine, _ in engine == .kimi ? "test-key" : nil }))
        #expect(state.quickTranslationEngine == .kimi)
        #expect(state.translationEngine == .deepseek)
        #expect(state.sessionTranslationEngine == .deepseek)

        #expect(state.chooseQuickTranslationEngine(.apple))
        #expect(state.cloudConfigurationEngine == nil)
        let relaunched = AppState(defaults: defaults)
        #expect(relaunched.chooseQuickTranslationEngine(.customAI, keyProvider: { engine, _ in engine == .kimi ? "test-key" : nil }))
        #expect(relaunched.quickTranslationEngine == .kimi)
        #expect(relaunched.translationEngine == .deepseek)
    }
}
