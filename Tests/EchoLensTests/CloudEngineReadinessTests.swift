import Testing
@testable import EchoLens

struct CloudEngineReadinessTests {
    @Test func usesTheTextEngineDefaultModelAndValidatesItsEndpointAndKey() {
        var config = CloudEngineConfig(baseURL: "https://example.invalid/v1", model: "  \n")
        #expect(config.isReady(for: .custom, apiKey: " example-key \n"))
        #expect(!config.isReady(for: .custom, apiKey: nil))
        #expect(!config.isReady(for: .custom, apiKey: " \n"))
        #expect(!config.isReady(for: .apple, apiKey: "example-key"))

        config.baseURL = "http://example.invalid/v1"
        #expect(!config.isReady(for: .custom, apiKey: "example-key"))
        #expect(config.isReady(for: .openAI, apiKey: "example-key"))
    }

    @Test func usesTheFixedLiveAudioEndpointWithoutRequiringAModel() {
        var config = CloudEngineConfig(baseURL: TranslationEngine.doubao.defaultBaseURL, model: "")
        #expect(config.isReady(for: .doubao, apiKey: "example-key"))

        config.baseURL = "wss://example.invalid/translate"
        #expect(!config.isReady(for: .doubao, apiKey: "example-key"))
    }
}
