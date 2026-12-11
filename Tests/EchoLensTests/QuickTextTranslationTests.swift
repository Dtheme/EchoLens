import Foundation
import Testing
@testable import EchoLens

struct QuickTextTranslationTests {
    @Test(arguments: [
        ("Hi", SpeechLanguage.english),
        ("都準備好了，可以開始。", .chinese),
        ("我们明天会把 API 更新发给团队。", .chinese),
    ])
    func autoDetectsBothDirections(input: String, language: SpeechLanguage) throws {
        let request = try QuickTextTranslation.request(input, from: .auto, to: .auto)
        #expect(request.source == language)
        #expect(request.target == language.counterpart)
    }

    @Test func validatesInputAndKeepsParagraphs() throws {
        let error = QuickTextTranslation.ValidationError.self
        #expect(throws: error.emptyText) { try QuickTextTranslation.request("  \n", from: .auto, to: .auto) }
        #expect(throws: error.undetectedLanguage) { try QuickTextTranslation.request("123-45", from: .auto, to: .auto) }
        #expect(throws: error.sameLanguage) { try QuickTextTranslation.request("Hi", from: .auto, to: .english) }
        #expect(throws: error.inputTooLong) {
            let oversized = String(repeating: "译", count: QuickTextTranslation.maximumCharacters + 1)
            _ = try QuickTextTranslation.request(oversized, from: .chinese, to: .english)
        }
        #expect(throws: error.unsupportedLanguage) {
            try QuickTextTranslation.request("Bonjour, comment allez-vous aujourd’hui ?", from: .auto, to: .auto)
        }

        let source = "我们会发送更新。\n\n接下来确认时间。"
        let request = try QuickTextTranslation.request(" \n\(source)\n ", from: .chinese, to: .auto)
        #expect(request.text == source)
        #expect(request.source == .chinese && request.target == .english)
    }

    @Test func manualLanguagesKeepTheirOriginalDirection() throws {
        let french = try #require(SpeechLanguage(rawValue: "fr-FR"))
        let japanese = try #require(SpeechLanguage(rawValue: "ja"))
        let request = try QuickTextTranslation.request(
            "Bonjour, comment allez-vous aujourd’hui ?",
            from: LanguageSelection(language: french), to: LanguageSelection(language: japanese)
        )
        #expect(request.source == french)
        #expect(request.target == japanese)

        let americanEnglish = LanguageSelection.english
        let britishEnglish = try #require(LanguageSelection(rawValue: "en-GB"))
        #expect(throws: QuickTextTranslation.ValidationError.sameLanguage) {
            _ = try QuickTextTranslation.request("Good afternoon.", from: britishEnglish, to: americanEnglish)
        }
    }

    @Test func automaticSourceWithAFixedTargetRecognizesOtherMacLanguages() throws {
        let french = try #require(SpeechLanguage(rawValue: "fr"))
        let frenchCanadian = try #require(SpeechLanguage(rawValue: "fr-CA"))
        let input = "Bonjour, pourriez-vous me confirmer l'heure du rendez-vous demain ?"
        let request = try QuickTextTranslation.request(input, from: .auto, to: .chinese)
        #expect(request.source == french)
        #expect(request.target == .chinese)
        let matched = try QuickTextTranslation.request(input, from: .auto, to: .chinese, availableSources: [frenchCanadian])
        #expect(matched.source == frenchCanadian)
        #expect(throws: QuickTextTranslation.ValidationError.unavailableDetectedLanguage) {
            _ = try QuickTextTranslation.request(input, from: .auto, to: .chinese, availableSources: [.english, .chinese])
        }
    }

    @Test func persistedLanguageIdentifiersKeepTheirSingleStringRepresentation() throws {
        let english = Data("\"en-US\"".utf8)
        let chinese = Data("\"zh-CN\"".utf8)
        let traditional = Data("\"zh-Hant\"".utf8)
        let automatic = Data("\"auto\"".utf8)
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()

        #expect(try decoder.decode(SpeechLanguage.self, from: english) == .english)
        #expect(try encoder.encode(SpeechLanguage.chinese) == chinese)
        #expect(try decoder.decode(LanguageSelection.self, from: automatic) == .auto)

        let selection = try decoder.decode(LanguageSelection.self, from: traditional)
        let language = try #require(selection.concrete)
        #expect(try encoder.encode(selection) == traditional)
        #expect(!language.matchesTranslationLanguage(.chinese))
        #expect(language.translationLanguage.maximalIdentifier.contains("Hant"))
    }

    @MainActor
    @Test func liveAndQuickDirectionsDefaultToAutomaticAndPersistIndependently() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }

        let state = AppState(defaults: defaults)
        #expect(state.liveLanguageScope == .shared)
        for source in AudioSource.allCases {
            #expect(state.languageSelection(for: source) == .auto)
            #expect(state.targetLanguageSelection(for: source) == .auto)
        }
        #expect(state.quickSourceLanguage == .auto && state.quickTargetLanguage == .auto)

        let french = try #require(LanguageSelection(rawValue: "fr-FR"))
        let japanese = try #require(LanguageSelection(rawValue: "ja"))
        state.liveLanguageScope = .bySource
        state.micLanguage = french
        state.micTargetLanguage = japanese
        state.systemLanguage = .english
        state.systemTargetLanguage = .chinese
        state.quickSourceLanguage = .chinese
        state.quickTargetLanguage = japanese
        state.swapLanguages()

        let restored = AppState(defaults: defaults)
        #expect(restored.liveLanguageScope == .bySource)
        #expect(restored.micLanguage == .english && restored.micTargetLanguage == .chinese)
        #expect(restored.systemLanguage == french && restored.systemTargetLanguage == japanese)
        #expect(restored.quickSourceLanguage == .chinese && restored.quickTargetLanguage == japanese)
    }

    @Test func usesALocalTextEngineWhenLiveAudioInterpretationIsSelected() {
        #expect(QuickTextTranslation.provider(for: .doubao) == .apple)
        #expect(QuickTextTranslation.provider(for: .deepseek) == .deepseek)
    }

    @Test func directsOnlyConfigurationFailuresToSettings() throws {
        let providerDetail = "private-provider-error-detail"
        for status in [307, 400, 401, 402, 403, 404, 422] {
            let error = TranslatorError.http(status, providerDetail)
            let failure = try #require(QuickTextTranslation.providerFailure(for: error))
            #expect(failure.destination == .cloud)
            #expect(!failure.localizedDescription.contains(providerDetail))
        }

        for status in [413, 429, 503] {
            let error = TranslatorError.http(status, providerDetail)
            let failure = try #require(QuickTextTranslation.providerFailure(for: error))
            #expect(failure.destination == nil)
            #expect(!failure.localizedDescription.contains(providerDetail))
        }

        #expect(QuickTextTranslation.configurationDestination(for: TranslatorError.missingAPIKey("DeepSeek")) == .cloud)
        #expect(QuickTextTranslation.configurationDestination(for: TranslatorError.languageNotInstalled("中文→English")) == .languagePacks)
        #expect(QuickTextTranslation.configurationDestination(for: URLError(.notConnectedToInternet)) == nil)
    }

    @Test func rejectsInvalidCloudEndpointsWithAnActionableError() throws {
        try QuickTextTranslation.validateCloudEndpoint("https://example.invalid/v1")
        try QuickTextTranslation.validateCloudEndpoint("http://localhost:8484/v1")

        do {
            try QuickTextTranslation.validateCloudEndpoint("https://example.invalid/v1?key=private-token")
            Issue.record("The base URL must not contain credentials or query parameters")
        } catch {
            #expect(QuickTextTranslation.configurationDestination(for: error) == .cloud)
            #expect(!error.localizedDescription.contains("private-token"))
        }
    }

    @Test func writtenTranslationKeepsTheSourceSeparateFromConversationInstructions() throws {
        let translator = CloudTranslator(
            engine: .custom,
            config: .init(baseURL: "https://example.invalid/v1", model: "test-model"),
            apiKey: "test-key"
        )
        let source = "‘Send me the report.’\n\n- Check the appendix."
        let request = try translator.makeChatRequest(
            trimmedText: source, from: .english, to: .chinese,
            context: [.init(speaker: "Speaker A", original: "Unrelated live caption", translation: nil)],
            options: .init(glossary: "appendix → 附录", isWrittenText: true), stream: false, timeout: 1
        )
        let body = try #require(request.httpBody)
        let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(payload["messages"] as? [[String: String]])
        let system = try #require(messages.first { $0["role"] == "system" }?["content"])
        #expect(payload["max_tokens"] as? Int == 4096)
        #expect(messages.first { $0["role"] == "user" }?["content"] == source)
        #expect(system.contains("paragraph breaks, lists, and meaningful quotation marks"))
        #expect(system.contains("appendix → 附录"))
    }

    @Test func writtenTranslationPreservesQuotationsAndSpeakerLabelsInTheResponse() async throws {
        let lines = AsyncStream<String> { continuation in
            continuation.yield(#"data: {"choices":[{"delta":{"content":"[Speaker A]: “先去查看附录。”"},"finish_reason":"stop"}]}"#)
            continuation.finish()
        }
        let translation = try await CloudTranslator.decodeStream(lines, speaker: nil, isWrittenText: true) { _ in }
        #expect(translation == "[Speaker A]: “先去查看附录。”")
    }

    @Test func cancelledWorkStopsBeforeEngineSelection() async {
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await QuickTextTranslation.translate("Hello", from: .auto, to: .auto)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}
