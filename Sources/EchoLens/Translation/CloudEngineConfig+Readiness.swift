import Foundation

extension CloudEngineConfig {
    func isReady(for engine: TranslationEngine, apiKey: String?) -> Bool {
        guard engine.isCloud, let apiKey,
              !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }

        if engine.usesLiveAudio {
            return baseURL == engine.defaultBaseURL
        }

        let configuredModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveModel = configuredModel.isEmpty ? engine.defaultModel : configuredModel
        let effectiveBaseURL = engine == .openAI ? engine.defaultBaseURL : baseURL
        return !effectiveModel.isEmpty
            && (try? CloudTranslator.endpointURL(baseURL: effectiveBaseURL, path: "chat/completions")) != nil
    }
}
