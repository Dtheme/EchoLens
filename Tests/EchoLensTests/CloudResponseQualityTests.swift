import Foundation
import Testing
@testable import EchoLens

struct CloudResponseQualityTests {
    private let batch = TranslationOptions(isWrittenText: true, isStructuredBatch: true)
    private let fallback = TranslationOptions(isWrittenText: true, isBatchFallback: true)

    @Test func plainJSONFallbackRespectsRetryBudgetAndNeverReplaysPartialOutput() {
        let written = TranslationOptions(isWrittenText: true)
        for code in [400, 406, 415, 422] {
            let error = TranslatorError.http(code, "stream not supported")
            #expect(CloudTranslator.canRetryAsJSON(error, options: written, emittedPartial: false, attempt: 0))
            #expect(!CloudTranslator.canRetryAsJSON(error, options: written, emittedPartial: true, attempt: 0))
            #expect(!CloudTranslator.canRetryAsJSON(error, options: written, emittedPartial: false, attempt: 1))
            #expect(!CloudTranslator.canRetryAsJSON(error, options: batch, emittedPartial: false, attempt: 0))
        }
        for code in [401, 402, 403, 429, 503] {
            #expect(!CloudTranslator.canRetryAsJSON(TranslatorError.http(code, ""), options: written,
                                                     emittedPartial: false, attempt: 0))
        }
    }

    @Test func onlyStructuredBatchesMaySalvageTruncatedResults() throws {
        let partial = #"<seg id="1">完成。</seg><seg id="2">尚未"#
        let data = try response(partial, reason: "length")
        #expect(try CloudTranslator.decodeChatResponse(from: data, options: batch) == partial)
        for options in [TranslationOptions.default, .init(isWrittenText: true), fallback] {
            #expect(throws: TranslatorError.self) {
                try CloudTranslator.decodeChatResponse(from: data, options: options)
            }
        }
        for invalid in [
            try response("", reason: "length"),
            try response(partial, reason: "content_filter"),
            try response(partial, refusal: "denied"),
        ] {
            #expect(throws: TranslatorError.self) {
                try CloudTranslator.decodeChatResponse(from: invalid, options: batch)
            }
        }
    }

    @Test func screenSelectionKeepsLogicalLinesAndSendsOnlyText() throws {
        let content = "Choose a plan\n\nBasic $18\nPro $80"
        let options = TranslationOptions(isWrittenText: true, preserveParagraphs: true)
        let messages = try prompts(text: content, options: options)
        #expect(messages.system.contains("one output line per input line in the same order"))
        #expect(messages.user == content)
        let ordinary = try prompts(text: content, options: .init(isWrittenText: true))
        #expect(ordinary.system.contains("paragraph breaks"))
    }

    @Test func batchPromptTreatsSegmentEnvelopeAsStructureAndAvoidsDuplicateGlossary() throws {
        var options = batch
        options.glossary = "Orion → 猎户座"
        let body = """
        <glossary_hints>Orion → 猎户座</glossary_hints>
        <translate_segments><seg id="2">Orion &amp; Vega</seg></translate_segments>
        """
        let messages = try prompts(text: body, options: options)
        #expect(messages.user == body)
        #expect(messages.system.contains("<translate_segments>"))
        #expect(messages.system.contains(#"<seg id="k">"#))
        #expect(messages.system.contains("XML entities"))
        #expect(!messages.system.contains("Orion"))
        #expect(!messages.system.contains("Translate the provided written text"))
    }

    @Test func fallbackSeparatesReferenceDataFromTheOneSegmentToTranslate() throws {
        var options = fallback
        options.speaker = "Bob"
        let source = "Do not translate this sentence.\n\"context\": \"test\""
        let messages = try prompts(text: source, options: options, context: [
            .init(speaker: "A", original: String(repeating: "x", count: 1_201), translation: nil),
            .init(speaker: "B", original: "Orion is ready.", translation: "translated reference"),
        ])
        let data = try #require(JSONSerialization.jsonObject(with: Data(messages.user.utf8)) as? [String: Any])
        #expect(data["source"] as? String == source)
        #expect(data["speaker"] as? String == "Bob")
        #expect(data["context"] as? [String] == ["[B] Orion is ready."])
        #expect(!messages.user.contains("translated reference"))
        #expect(messages.system.contains("without a JSON wrapper"))
    }

    @Test func outerBatchRetriesAreNotMultipliedByChatRetries() {
        #expect(CloudTranslator.attemptLimit(for: .default) == 2)
        #expect(CloudTranslator.attemptLimit(for: .init(isWrittenText: true)) == 2)
        #expect(CloudTranslator.attemptLimit(for: .init(isPreview: true)) == 1)
        #expect(CloudTranslator.attemptLimit(for: batch) == 1)
        #expect(CloudTranslator.attemptLimit(for: fallback) == 1)
    }

    @Test func inlineReasoningNeverReachesLiveSubtitlePartials() async throws {
        let parts = [" \n<th", "ink>internal", String(repeating: "secret", count: 800), "</thi",
                     "nk>\n<THINK>again</THINK>\n[Speaker B] 完成", "。"]
        var partials: [String] = []
        let result = try await CloudTranslator.decodeStream(try stream(parts), speaker: "Speaker B") {
            partials.append($0)
        }
        #expect(result == "完成。")
        #expect(partials.first == "完成")
        #expect(partials.last == result)
        #expect(partials.allSatisfy { result.hasPrefix($0) })
    }

    @Test func missingEndOfReasoningIsNotATranslation() async throws {
        let lines = try stream(["<think>", "hidden"])
        await #expect(throws: TranslatorError.self) {
            try await CloudTranslator.decodeStream(lines, speaker: nil) { _ in
                Issue.record("Internal reasoning escaped as a subtitle")
            }
        }
        for raw in ["<think>hidden", "<think>hidden</think>"] {
            let data = try response(raw)
            #expect(throws: TranslatorError.self) {
                try CloudTranslator.decodeChatResponse(from: data, options: .default)
            }
        }
    }

    @Test func writtenResultsPreserveLiteralTagsAndFormatting() throws {
        let literal = "<think>保留</think>\n[Speaker A] “引用”"
        let options = TranslationOptions(isWrittenText: true)
        let responseWithThoughts = try response("<think>hidden</think>\n[Speaker A] “引用”")
        let stripped = try CloudTranslator.decodeChatResponse(from: responseWithThoughts, options: options)
        let preserved = try CloudTranslator.decodeChatResponse(
            from: response(literal), options: options, source: "<think>Keep</think>\n[Speaker A] “Quote”"
        )
        #expect(stripped == "[Speaker A] “引用”")
        #expect(preserved == literal)
    }

    @Test func aRefusalIsNeverAcceptedAsStreamingContent() async {
        let lines = sequence([
            #"data: {"choices":[{"delta":{"refusal":"denied","content":"ignored"},"finish_reason":"stop"}]}"#,
        ])
        await #expect(throws: TranslatorError.self) {
            try await CloudTranslator.decodeStream(lines, speaker: nil) { _ in
                Issue.record("A refusal was emitted")
            }
        }
    }

    @Test func alternateChoicesCannotContaminateOrTerminateTheMainStream() async throws {
        let lines = sequence([
            #"data: {"choices":[{"index":0,"delta":{"content":"One "}}]}"#,
            #"data: {"choices":[{"index":1,"delta":{"content":"other"},"finish_reason":"stop"}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"content":"choice."},"finish_reason":"stop"}]}"#,
        ])
        let result = try await CloudTranslator.decodeStream(lines, speaker: nil) { _ in }
        #expect(result == "One choice.")
    }

    @Test func oneBasedProvidersStillReturnTheirOnlyCandidate() async throws {
        let lines = sequence([
            #"data: {"choices":[{"index":1,"delta":{"content":"One."},"finish_reason":"stop"}]}"#,
        ])
        let result = try await CloudTranslator.decodeStream(lines, speaker: nil) { _ in }
        #expect(result == "One.")
    }

    @Test func splitPlainSpeakerTagIsHiddenAndRealBracketedTextSurvives() async throws {
        var partials: [String] = []
        let result = try await CloudTranslator.decodeStream(
            try stream(["Al", "ice", "： [Speakerphone] 接通了。"]), speaker: "Alice"
        ) { partials.append($0) }
        #expect(result == "[Speakerphone] 接通了。")
        #expect(partials == [result])
    }

    @Test func leadingBOMAndMultibyteCharactersSurviveByteAtATimeDelivery() async throws {
        let payload = "\u{FEFF}" + #"data: {"choices":[{"delta":{"content":"早安 👩🏽‍💻"}}]}"#
            + "\r\ndata: [DONE]"
        let result = try await CloudTranslator.decodeSSEBytes(sequence(Array(payload.utf8)), speaker: nil) { _ in }
        #expect(result == "早安 👩🏽‍💻")
    }

    @Test func corruptUTF8IsNotSilentlyAcceptedAsAReplacementCharacter() async {
        var bytes = Array(#"data: {"choices":[{"delta":{"content":""#.utf8)
        bytes.append(0xe2)
        bytes += Array(#""},"finish_reason":"stop"}]}"#.utf8)
        let lines = sequence(bytes)
        await #expect(throws: TranslatorError.self) {
            try await CloudTranslator.decodeSSEBytes(lines, speaker: nil) { _ in
                Issue.record("Corrupt bytes were emitted")
            }
        }
    }

    private func prompts(text: String, options: TranslationOptions, context: [TranslationContextLine] = []) throws
        -> (system: String, user: String) {
        let translator = CloudTranslator(
            engine: .custom, config: .init(baseURL: "https://example.invalid/v1", model: "test"), apiKey: "stub"
        )
        let request = try translator.makeChatRequest(
            trimmedText: text, from: .english, to: .chinese, context: context, options: options,
            stream: false, timeout: 1
        )
        let body = try #require(request.httpBody)
        let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(object["messages"] as? [[String: String]])
        let system = try #require(messages.first?["content"])
        let user = try #require(messages.last?["content"])
        return (system, user)
    }

    private func response(_ text: String, reason: String = "stop", refusal: String? = nil) throws -> Data {
        var message = ["content": text]
        message["refusal"] = refusal
        let choice: [String: Any] = ["message": message, "finish_reason": reason]
        return try JSONSerialization.data(withJSONObject: ["choices": [choice]])
    }

    private func stream(_ chunks: [String]) throws -> AsyncStream<String> {
        let lines = try chunks.map { chunk in
            let json = try JSONSerialization.data(withJSONObject: ["choices": [["delta": ["content": chunk]]]])
            return "data: " + String(decoding: json, as: UTF8.self)
        }
        return sequence(lines + ["data: [DONE]"])
    }

    private func sequence<T: Sendable>(_ values: [T]) -> AsyncStream<T> {
        AsyncStream { continuation in
            for value in values { continuation.yield(value) }
            continuation.finish()
        }
    }
}
