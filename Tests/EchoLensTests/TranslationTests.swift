import Foundation
import Testing
@testable import EchoLens

struct TranslationTests {
    @Test func earlierRecognitionCanSupplyOneBoundedWordHint() {
        let hint = TranslationOptions.RecognitionHint.compare(
            earlier: "If the test fails, pause the rollout.",
            final: "If the test fails, cause the rollout."
        )
        #expect(hint?.earlier == "pause")
        #expect(hint?.final == "cause")
        #expect(TranslationOptions.RecognitionHint.compare(earlier: "Wait four hours.", final: "Wait hour hours.") == nil)
        #expect(TranslationOptions.RecognitionHint.compare(earlier: "We never publish.", final: "We newer publish.") == nil)
        #expect(TranslationOptions.RecognitionHint.compare(earlier: "Select the third option.", final: "Select the thirf option.") == nil)
        #expect(TranslationOptions.RecognitionHint.compare(earlier: "We accept online bookings only.", final: "We accept online bookings onhy.") == nil)
        #expect(TranslationOptions.RecognitionHint.compare(earlier: "Confirm them proceed.", final: "Confirm then proceed.") == nil)
        #expect(TranslationOptions.RecognitionHint.compare(earlier: "He spoke to Mark.", final: "He spoke to Mary.") == nil)
        #expect(TranslationOptions.RecognitionHint.compare(earlier: "Pause it.", final: "Cause the rollout.") == nil)
    }

    @Test func usesEarlierRecognitionAsEvidenceOnlyInTheWholeSentenceRequest() throws {
        let source = "If the test fails, cause the rollout."
        let hint = TranslationOptions.RecognitionHint(earlier: "pause", final: "cause")
        let final = try chatMessages(source: source, options: .init(recognitionHint: hint))
        let preview = try chatMessages(source: source, options: .init(isPreview: true, recognitionHint: hint))
        #expect(final.user.contains("Current line:\n\(source)"))
        #expect(final.user.contains("Earlier recognition of the same line heard “pause” in place of “cause”"))
        #expect(preview.user == "Current line:\n\(source)")
    }

    @Test func createsTheChatEndpointFromAnHTTPSBaseURL() throws {
        let url = try CloudTranslator.endpointURL(
            baseURL: " https://example.invalid:8443/compat/v1/// ",
            path: "chat/completions"
        )
        #expect(url.absoluteString == "https://example.invalid:8443/compat/v1/chat/completions")
    }

    @Test(arguments: ["localhost", "127.0.0.1", "[::1]"])
    func permitsCleartextForLoopbackProviders(host: String) throws {
        let url = try CloudTranslator.endpointURL(baseURL: "http://\(host):8000/v1", path: "models")
        #expect(url.absoluteString == "http://\(host):8000/v1/models")
    }

    @Test(arguments: [
        "http://example.invalid/v1",
        "http://localhost.example.invalid/v1",
        "https:///v1",
        "https://example.invalid:99999/v1",
        "https://user@example.invalid/v1",
        "https://example.invalid/v1?token=example",
        "https://example.invalid/v1#fragment",
    ])
    func rejectsUnsafeOrInvalidServiceAddresses(baseURL: String) {
        #expect(throws: TranslatorError.self) {
            try CloudTranslator.endpointURL(baseURL: baseURL, path: "models")
        }
    }

    @Test(arguments: [TranslationEngine.openAI, .deepseek, .kimi, .custom])
    func permitsEnvironmentKeysAtTheDefaultProvider(engine: TranslationEngine) {
        #expect(KeychainStore.allowsEnvironmentKey(for: engine, baseURL: engine.defaultBaseURL))
    }

    @Test func permitsAnExplicitHTTPSDefaultPortForEnvironmentKeys() {
        #expect(KeychainStore.allowsEnvironmentKey(for: .custom, baseURL: "https://api.openai.com:443/v1"))
    }

    @Test(arguments: [
        "http://127.0.0.1:8000/v1",
        "https://api.openai.com.example.invalid/v1",
        "https://api.openai.com:8443/v1",
        "https://api.openai.com@localhost/v1",
        "https://api.deepseek.com/v1",
    ])
    func keepsEnvironmentKeysAtTheirOriginalProvider(baseURL: String) {
        #expect(!KeychainStore.allowsEnvironmentKey(for: .custom, baseURL: baseURL))
    }

    @Test(arguments: [false, true])
    func usesOfficialOpenAIEndpointAndLatencySettings(stream: Bool) throws {
        let translator = CloudTranslator(
            engine: .openAI,
            config: .init(baseURL: "https://example.invalid/v1", model: ""),
            apiKey: "test-key"
        )
        let request = try translator.makeChatRequest(
            trimmedText: "We'll leave at six.", from: .english, to: .chinese,
            context: [], options: .init(isPreview: stream), stream: stream, timeout: 1
        )
        let body = try #require(request.httpBody)
        let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])

        #expect(request.url?.absoluteString == "https://api.openai.com/v1/chat/completions")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        #expect(request.value(forHTTPHeaderField: "Accept") == (stream ? "text/event-stream" : "application/json"))
        #expect(payload["model"] as? String == "gpt-6-luna")
        #expect(payload["stream"] as? Bool == stream)
        #expect(payload["reasoning_effort"] as? String == "none")
        #expect(payload["max_completion_tokens"] as? Int == (stream ? 256 : 1024))
        #expect(payload["max_tokens"] == nil && payload["temperature"] == nil)
    }

    @Test(arguments: ["https://example.invalid/api/v1", "https://example.invalid/api/v1/chat/completions/"])
    func keepsTheCustomEndpointAndItsCompatibleRequestFormat(address: String) throws {
        let translator = CloudTranslator(
            engine: .custom,
            config: .init(baseURL: address, model: "team-model"),
            apiKey: "test-key"
        )
        let request = try translator.makeChatRequest(
            trimmedText: "今晚见。", from: .chinese, to: .english,
            context: [], options: .default, stream: false, timeout: 1
        )
        let body = try #require(request.httpBody)
        let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])

        #expect(request.url?.absoluteString == "https://example.invalid/api/v1/chat/completions")
        #expect(payload["model"] as? String == "team-model")
        #expect(payload["max_tokens"] as? Int == 1024)
        #expect(payload["max_completion_tokens"] == nil && payload["reasoning_effort"] == nil)
    }

    @Test func requestsOneFaithfulTranslationOfTheWholeFinalLine() throws {
        let source = "We'll ship Orion to Paris in 15 ms—no, 50 ms—only if the check passes."
        let messages = try chatMessages(
            source: source,
            context: [.init(speaker: "Speaker B", original: "Yesterday we discussed Vega.", translation: "昨天谈的是织女星。")],
            options: .init(speaker: "Speaker A")
        )

        #expect(messages.system.contains("current line as a whole"))
        #expect(messages.system.contains("Context is only for references and terminology"))
        #expect(messages.system.contains("names, numbers, units, negation, conditions, uncertainty, and meaningful self-corrections"))
        #expect(messages.system.contains("Never guess missing source content"))
        #expect(messages.user.hasSuffix("Current line:\n[Speaker A] \(source)"))
    }

    @Test func previewLeavesAnUnfinishedConditionalOrNegationOpen() throws {
        let source = "If Orion isn't"
        let messages = try chatMessages(source: source, options: .init(isPreview: true))

        #expect(messages.system.contains("supported by the transcript so far"))
        #expect(messages.system.contains("Leave unfinished conditions and negative clauses open"))
        #expect(messages.user == "Current line:\n\(source)")
    }

    @Test func boundsContextWhileKeepingTheNearestCompleteSourceLinesInOrder() throws {
        let old = "Old topic: " + String(repeating: "a", count: 1_200)
        let context: [TranslationContextLine] = [
            .init(speaker: "Speaker A", original: old, translation: nil),
            .init(speaker: "Speaker B", original: "Staging is available.", translation: "预发布环境可用。"),
            .init(speaker: "Speaker A", original: "The limit applies to Orion.", translation: String(repeating: "长", count: 1_200)),
        ]
        let source = "It cannot exceed 512 MiB."
        let messages = try chatMessages(source: source, context: context)

        #expect(messages.user == """
        Context:
        [Speaker B] Staging is available. ⇒ 预发布环境可用。
        [Speaker A] The limit applies to Orion.

        Current line:
        It cannot exceed 512 MiB.
        """)
    }

    @Test(arguments: [false, true])
    func longTranslatedReferenceCannotDisplaceASourceTurn(preview: Bool) throws {
        let context: [TranslationContextLine] = [
            .init(speaker: "A", original: "Orion is the blue enclosure.", translation: "猎户座是蓝色外壳。"),
            .init(speaker: "B", original: "It is ready.", translation: String(repeating: "长", count: 1_175)),
        ]
        let messages = try chatMessages(source: "Use it.", context: context, options: .init(isPreview: preview))

        #expect(messages.user == """
        Context:
        [A] Orion is the blue enclosure. ⇒ 猎户座是蓝色外壳。
        [B] It is ready.

        Current line:
        Use it.
        """)
    }

    @Test(arguments: [
        ("“允许”改为“禁止”", "“允许”改为“禁止”"),
        (#""May" means "optional""#, #""May" means "optional""#),
        ("'90s technology", "'90s technology"),
        ("「先等等」再继续。", "「先等等」再继续。"),
        ("“[Speaker A] 可以。”", "可以。"),
        ("‘we’re ready’", "we’re ready"),
    ])
    func liveOutputKeepsIndependentQuotedPhrases(raw: String, expected: String) async throws {
        let json = try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": raw]]]])
        let lines = makeStream(["data: " + String(decoding: json, as: UTF8.self), "data: [DONE]"])
        var partials: [String] = []
        let result = try await CloudTranslator.decodeStream(lines, speaker: "Speaker A") { partials.append($0) }
        #expect(partials == [expected])
        #expect(result == expected)
    }

    @Test func streamsContentWithoutIncludingReasoningOrSpeakerTags() async throws {
        let lines = makeStream([
            ": keepalive",
            #"data: {"choices":[{"delta":{"reasoning_content":"hidden"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"[Speaker A] Hello"}}]}"#,
            #"data: {"choices":[{"delta":{"content":" world."}}]}"#,
            "data: [DONE]",
        ])
        var partials: [String] = []
        let translation = try await CloudTranslator.decodeStream(lines, speaker: "Speaker A") {
            partials.append($0)
        }

        #expect(partials.first == "Hello")
        #expect(partials.last == "Hello world.")
        #expect(translation == "Hello world.")
    }

    @Test func acceptsAStopReasonWithoutADoneSentinel() async throws {
        let lines = makeStream([
            #"data: {"choices":[{"delta":{"content":"Complete."},"finish_reason":"stop"}]}"#,
        ])
        let translation = try await CloudTranslator.decodeStream(lines, speaker: nil, onPartial: { _ in })
        #expect(translation == "Complete.")
    }

    @Test func withholdsAnIncompleteSpeakerTagFromStreamingPartials() async throws {
        let lines = makeStream([
            #"data: {"choices":[{"delta":{"content":"[Speaker B"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"]: Hello."}}]}"#,
            "data: [DONE]",
        ])
        var partials: [String] = []
        let translation = try await CloudTranslator.decodeStream(lines, speaker: "Speaker A") {
            partials.append($0)
        }

        #expect(partials == ["Hello."])
        #expect(translation == "Hello.")
    }

    @Test func rejectsEOFBeforeTheTranslationFinishes() async {
        let lines = makeStream([
            #"data: {"choices":[{"delta":{"content":"Partial"}}]}"#,
        ])
        await #expect(throws: TranslatorError.self) {
            try await CloudTranslator.decodeStream(lines, speaker: nil, onPartial: { _ in })
        }
    }

    @Test func rejectsTranslationsTruncatedByTheModel() async {
        let lines = makeStream([
            #"data: {"choices":[{"delta":{"content":"Partial"}}]}"#,
            #"data: {"choices":[{"finish_reason":"length"}]}"#,
            "data: [DONE]",
        ])
        await #expect(throws: TranslatorError.self) {
            try await CloudTranslator.decodeStream(lines, speaker: nil, onPartial: { _ in })
        }
    }

    @Test func preservesUnicodeLineSeparatorsInsideSSEJSONPayloadsAndHandlesCRLF() async throws {
        let payload = "data: {\"choices\":[{\"delta\":{\"content\":\"Alpha\u{2028}Beta\u{2029}Gamma\u{0085}Delta\"}}]}\r\n\r\n"
            + "data: {\"choices\":[{\"delta\":{\"content\":\"!\"}}]}\r"
            + "data: [DONE]\r\n"
        let bytes = makeByteStream(Data(payload.utf8))
        var partials: [String] = []
        let translation = try await CloudTranslator.decodeSSEBytes(bytes, speaker: nil) {
            partials.append($0)
        }

        #expect(translation == "Alpha\u{2028}Beta\u{2029}Gamma\u{0085}Delta!")
        #expect(partials.last == translation)

        var emittedLines: [String] = []
        let lineSequence = CloudTranslator.SSELineSequence(
            bytes: makeByteStream(Data("a\r\nb\r\n\r\nc\u{2028}d\r[DONE]".utf8)),
            maxBytes: 1_024
        )
        for try await line in lineSequence {
            emittedLines.append(line)
        }
        #expect(emittedLines == ["a", "b", "", "c\u{2028}d", "[DONE]"])
    }

    @Test func sseByteStreamAcceptsExactMaxBytesAndRejectsOverflow() async throws {
        let payload = Data("data: {\"choices\":[{\"delta\":{\"content\":\"OK\"},\"finish_reason\":\"stop\"}]}\n".utf8)
        let exact = try await CloudTranslator.decodeSSEBytes(
            makeByteStream(payload),
            maxBytes: payload.count,
            speaker: nil,
            onPartial: { _ in }
        )
        #expect(exact == "OK")

        await #expect(throws: TranslatorError.self) {
            try await CloudTranslator.decodeSSEBytes(
                makeByteStream(payload),
                maxBytes: payload.count - 1,
                speaker: nil,
                onPartial: { _ in }
            )
        }
    }

    private func chatMessages(
        source: String,
        context: [TranslationContextLine] = [],
        options: TranslationOptions = .default
    ) throws -> (system: String, user: String) {
        let translator = CloudTranslator(
            engine: .custom,
            config: .init(baseURL: "https://example.invalid/v1", model: "test-model"),
            apiKey: "test-key"
        )
        let request = try translator.makeChatRequest(
            trimmedText: source, from: .english, to: .chinese,
            context: context, options: options, stream: false, timeout: 1
        )
        let body = try #require(request.httpBody)
        let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(payload["messages"] as? [[String: String]])
        let system = try #require(messages.first { $0["role"] == "system" }?["content"])
        let user = try #require(messages.first { $0["role"] == "user" }?["content"])
        return (system, user)
    }

    private func makeStream(_ lines: [String]) -> AsyncStream<String> {
        AsyncStream { continuation in
            for line in lines {
                continuation.yield(line)
            }
            continuation.finish()
        }
    }

    private func makeByteStream(_ data: Data) -> AsyncStream<UInt8> {
        AsyncStream { continuation in
            for byte in data {
                continuation.yield(byte)
            }
            continuation.finish()
        }
    }
}
