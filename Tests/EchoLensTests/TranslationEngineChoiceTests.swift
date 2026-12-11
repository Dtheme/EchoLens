import Foundation
import Testing
@testable import EchoLens

@MainActor
struct TranslationEngineChoiceTests {
    @Test func restoresLegacyCloudEngineAfterChoosingAppleAndRelaunching() throws {
        let suite = "EchoLens.TranslationEngineChoice.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(TranslationEngine.deepseek.rawValue, forKey: "translationEngine")
        let state = AppState(defaults: defaults)
        #expect(state.translationEngineChoice == .customAI)
        state.translationEngineChoice = .apple

        let relaunched = AppState(defaults: defaults)
        #expect(relaunched.translationEngineChoice == .apple)
        relaunched.translationEngineChoice = .customAI
        #expect(relaunched.translationEngine == .deepseek)
    }

    @Test func routesOfficialAddressesWithoutReplacingOtherCloudProfiles() throws {
        let suite = "EchoLens.CloudAddress.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = AppState(defaults: defaults)
        state.translationEngineChoice = .customAI
        #expect(state.translationEngine == .custom)
        let custom = CloudEngineConfig(baseURL: "https://api.openai.com/team/relay", model: "custom-model")
        let deepseek = CloudEngineConfig(baseURL: "https://api.deepseek.com/v1", model: "deepseek-chat")
        state.cloudConfigs = [.custom: custom, .deepseek: deepseek]

        try state.applyCloudAddress("https://api.openai.com/team/relay/")
        #expect(state.translationEngine == .custom)
        try state.applyCloudAddress("https://api.deepseek.com/v1/chat/completions")
        #expect(state.translationEngine == .deepseek)
        #expect(state.cloudConfig(for: .deepseek).model == deepseek.model)
        try state.applyCloudAddress("https://api.openai.com/v1/chat/completions")
        #expect(state.translationEngine == .openAI)
        #expect(state.cloudConfig(for: .openAI).baseURL == TranslationEngine.openAI.defaultBaseURL)
        try state.applyCloudAddress(TranslationEngine.doubao.defaultBaseURL)
        #expect(state.translationEngine == .doubao)
        try state.applyCloudAddress("https://api.openai.com/team/relay")
        #expect(state.translationEngine == .custom)
        #expect(state.cloudConfig(for: .custom) == custom)
    }

    @Test func unconfiguredCloudSelectionOpensSetupWithoutChangingTheActiveEngine() throws {
        let suite = "EchoLens.CloudSetup.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = AppState(defaults: defaults)
        state.sessionTranslationEngine = .apple
        #expect(!state.chooseTranslationEngine(.customAI, keyProvider: { _, _ in nil }))
        #expect(state.pendingCloudTranslationEngine == .custom)
        #expect(state.translationEngine == .apple)
        #expect(state.sessionTranslationEngine == .apple)
        let firstRequest = state.cloudSetupRequest

        #expect(!state.chooseTranslationEngine(.customAI, keyProvider: { _, _ in " \n" }))
        #expect(state.cloudSetupRequest == firstRequest + 1)
        #expect(!state.completeCloudSetupIfReady(keyProvider: { _, _ in nil }))
        #expect(state.chooseTranslationEngine(.apple, keyProvider: { _, _ in nil }))
        #expect(state.pendingCloudTranslationEngine == nil)
        #expect(state.translationEngine == .apple)
    }

    @Test func remembersPartiallyConfiguredProviderAndActivatesItOnceReady() throws {
        let suite = "EchoLens.CloudSetupProvider.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = AppState(defaults: defaults)
        #expect(!state.chooseTranslationEngine(.customAI, keyProvider: { _, _ in nil }))
        try state.applyCloudAddress(TranslationEngine.deepseek.defaultBaseURL)
        #expect(state.pendingCloudTranslationEngine == .deepseek)
        #expect(state.translationEngine == .apple)
        state.cancelCloudSetup()

        let reopened = AppState(defaults: defaults)
        #expect(!reopened.chooseTranslationEngine(.customAI, keyProvider: { _, _ in nil }))
        #expect(reopened.pendingCloudTranslationEngine == .deepseek)
        let savedKey: (TranslationEngine, String) -> String? = { engine, address in
            engine == .deepseek && address == TranslationEngine.deepseek.defaultBaseURL ? "fixture-key" : nil
        }
        #expect(reopened.completeCloudSetupIfReady(keyProvider: savedKey))
        #expect(reopened.pendingCloudTranslationEngine == nil)
        #expect(reopened.translationEngine == .deepseek)

        #expect(reopened.chooseTranslationEngine(.apple, keyProvider: savedKey))
        let setupRequests = reopened.cloudSetupRequest
        #expect(reopened.chooseTranslationEngine(.customAI, keyProvider: savedKey))
        #expect(reopened.translationEngine == .deepseek)
        #expect(reopened.pendingCloudTranslationEngine == nil)
        #expect(reopened.cloudSetupRequest == setupRequests)
    }
}
