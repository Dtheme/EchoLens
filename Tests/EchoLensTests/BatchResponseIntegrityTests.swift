import Foundation
import Testing
@testable import EchoLens

struct BatchResponseIntegrityTests {
    private func segments(_ lines: [String]) -> [TranslationSegment] {
        lines.enumerated().map { index, line in
            TranslationSegment(id: 20 + index * 2, ordinal: index + 1, sourceText: line, kind: .subtitleCue)
        }
    }

    @Test func missingClosingTagAndTruncatedTailDoNotStealAdjacentTranslations() async throws {
        let input = segments(["A", "B", "C", "D"])
        let backend = RecordingBackend(batch: { request in
            if request.isTier1Salvage {
                return #"<seg id="4">丁</seg><seg id="2">乙</seg>"#
            }
            return #"<seg id="1">甲</seg><seg id="2">残缺<seg id="3">丙</seg><seg id="4">断"#
        })

        let report = try await BatchDocumentTranslator().translateSegments(
            input, from: .english, to: .chinese, backend: backend
        )
        #expect(report.translations == ["甲", "乙", "丙", "丁"])
        #expect(report.tier2FallbackSegmentCount == 0)
        let jobs = await backend.batches
        #expect(jobs.count == 2)
        let retry = try #require(jobs.last)
        #expect(retry.items.map(\.localID) == [2, 4])
        #expect(retry.precedingContext.map(\.sourceText) == ["A"])
    }

    @Test func ambiguousAndDuplicateIDsAreNotGuessed() throws {
        let job = try #require(BatchDocumentTranslator().planBatches(for: segments(["A", "B", "C", "D"])).first)
        let output = """
        <context_readonly><seg id="4">旁白</seg></context_readonly>
        <seg id="1">甲</seg><seg id="1"> </seg>
        <seg data-id="2">乙</seg><seg id="3b">丙</seg>
        <SEG speaker="A" id='4'>丁</SEG>
        """
        #expect(BatchDocumentTranslator.parseStructuredSegments(output, expectedItems: job.items) == [4: "丁"])
        let shifted = #"<seg id="0">甲</seg><seg id="1">乙</seg>"#
        #expect(BatchDocumentTranslator.parseStructuredSegments(shifted, expectedItems: job.items).isEmpty)
        let retry = #"<seg id="1">乙</seg><seg id="2">丁</seg>"#
        let missing = [job.items[1], job.items[3]]
        #expect(BatchDocumentTranslator.parseStructuredSegments(retry, expectedItems: missing).isEmpty)
    }

    @Test func embeddedProtocolTagsAndLiteralEntitiesRoundTripOnlyOnce() throws {
        let text = #"<i>R&D</i> &lt; &amp; </seg><seg id="7">Test</seg>"#
        let job = try #require(BatchDocumentTranslator().planBatches(for: segments([text])).first)
        let context = BatchContextSegment(globalSegmentID: 10, sourceText: "</context_readonly>", speaker: nil, pageNumber: nil)
        let prompt = BatchDocumentTranslator.buildStructuredBatchPrompt(
            items: job.items, precedingContext: [context], glossary: "R&D </glossary_hints>"
        )
        #expect(prompt.contains("R&amp;D &lt;/glossary_hints&gt;"))
        #expect(prompt.contains("[1] &lt;/context_readonly&gt;"))
        #expect(prompt.components(separatedBy: "<seg id=").count == 2)
        #expect(BatchDocumentTranslator.parseStructuredSegments(prompt, expectedItems: job.items) == [1: text])
    }

    @Test func tagLossAffectsOnlyItsOwnSubtitle() async throws {
        let backend = RecordingBackend(batch: { request in
            if request.isTier1Salvage {
                return #"<seg id="1">&lt;i&gt;您好&lt;/i&gt;</seg>"#
            }
            return #"<seg id=1>{\i1}早安{\i0}</seg><seg id=2>您好</seg>"#
        })
        let report = try await BatchDocumentTranslator().translateSegments(
            segments([#"{\i1}Good morning{\i0}"#, "<i>Hello</i>"]),
            from: .english, to: .chinese, backend: backend
        )
        #expect(report.translations == [#"{\i1}早安{\i0}"#, "<i>您好</i>"])
        let jobs = await backend.batches
        #expect(jobs.last?.items.map(\.localID) == [2])
        #expect(report.tier2FallbackSegmentCount == 0)
    }

    @Test func rateLimitDoesNotMultiplyIntoOneRequestPerLine() async {
        let backend = RecordingBackend(batch: { _ in throw TranslatorError.http(429, "Limited") })
        let translator = BatchDocumentTranslator(
            retryPolicy: .init(maxTransientAttempts: 2, baseDelayMilliseconds: 1, maxDelayMilliseconds: 1)
        )
        await #expect(throws: TranslatorError.self) {
            try await translator.translateSegments(
                segments(["A", "B", "C"]), from: .english, to: .chinese, backend: backend
            )
        }
        #expect(await backend.batches.count == 2)
        #expect(await backend.singles.isEmpty)
    }

    @Test func invalidSingleFallbackCannotSilentlyCompleteTheDocument() async {
        for result in [" ", #"<seg id="1">A</seg><seg id="2">B</seg>"#] {
            let backend = RecordingBackend(single: { _ in result })
            await #expect(throws: TranslatorError.self) {
                try await BatchDocumentTranslator().translateSegments(
                    segments(["Hello"]), from: .english, to: .chinese, backend: backend
                )
            }
        }
    }

    @Test func repeatedRowsPublishEveryIDWithoutFloodingTheUI() async throws {
        actor Recorder {
            var log: [BatchTranslationProgress] = []
            func record(_ value: BatchTranslationProgress) { log.append(value) }
        }
        let recorder = Recorder()
        let input = segments(Array(repeating: "Open", count: 300))
        let backend = RecordingBackend(structured: false, reuse: true, single: { _ in "打开" })
        _ = try await BatchDocumentTranslator().translateSegments(input, from: .english, to: .chinese, backend: backend) {
            await recorder.record($0)
        }
        let log = await recorder.log
        #expect(log.first?.completedSegments == 1)
        #expect(log.last?.completedSegments == 300)
        #expect(log.count == 11)
        #expect(log.flatMap(\.updates).map(\.segmentID) == input.map(\.id))
        #expect(await backend.singles.count == 1)
    }

    @Test func duplicateGlobalIDsFailBeforeSendingAnyText() async throws {
        let input = segments(["One"])
        let backend = RecordingBackend()
        await #expect(throws: TranslatorError.self) {
            try await BatchDocumentTranslator().translateSegments(input + input, from: .english, to: .chinese, backend: backend)
        }
        #expect(await backend.batches.isEmpty)
    }

    @Test func contextFreeReuseIsExactAndEndsWithTheDocument() async throws {
        let input = segments(Array(repeating: ["Open", "open", "Open!"], count: 100).flatMap { $0 })
        let translator = BatchDocumentTranslator()
        for reuse in [true, false] {
            let backend = RecordingBackend(structured: false, reuse: reuse, single: { "译：" + $0.sourceText })
            for _ in 0..<2 {
                let report = try await translator.translateSegments(input, from: .english, to: .chinese, backend: backend)
                #expect(report.translations == input.map { "译：" + $0.sourceText })
            }
            #expect(await backend.singles.count == (reuse ? 6 : 600))
        }
    }
}

private actor RecordingBackend: BatchTranslationBackend {
    let supportsStructuredBatching: Bool
    let translatesWithoutContext: Bool
    let defaultMaxConcurrency = 1
    private(set) var batches: [StructuredBatchRequest] = []
    private(set) var singles: [SingleSegmentRequest] = []
    private let batch: @Sendable (StructuredBatchRequest) throws -> String
    private let single: @Sendable (SingleSegmentRequest) -> String

    init(
        structured: Bool = true,
        reuse: Bool = false,
        single: @escaping @Sendable (SingleSegmentRequest) -> String = { _ in "" },
        batch: @escaping @Sendable (StructuredBatchRequest) throws -> String = { _ in "" }
    ) {
        supportsStructuredBatching = structured
        translatesWithoutContext = reuse
        self.single = single
        self.batch = batch
    }

    func translateStructuredBatch(_ request: StructuredBatchRequest) async throws -> String {
        batches.append(request)
        return try batch(request)
    }

    func translateSingleSegment(_ request: SingleSegmentRequest) async throws -> String {
        singles.append(request)
        return single(request)
    }
}
