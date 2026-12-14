import Foundation
import Testing
@testable import EchoLens

struct DocumentPerformanceTests {
    private struct Backend: BatchTranslationBackend {
        var supportsStructuredBatching = false
        var translatesWithoutContext: Bool { !supportsStructuredBatching }
        let defaultMaxConcurrency = 4
        var stopAt: Int?
        var cancel = false

        func translateSingleSegment(_ request: SingleSegmentRequest) async throws -> String {
            if request.globalSegmentID == stopAt {
                if cancel { withUnsafeCurrentTask { $0?.cancel() } }
                throw TranslatorError.badResponse("测试中断")
            }
            return "译文 · " + request.sourceText
        }

        func translateStructuredBatch(_ request: StructuredBatchRequest) async throws -> String {
            request.items.reversed().map {
                "<seg id=\"\($0.localID)\">译文 · \($0.sourceText)</seg>"
            }.joined(separator: "\n")
        }
    }

    private actor ProgressLog {
        private(set) var events: [BatchTranslationProgress] = []
        func record(_ progress: BatchTranslationProgress) { events.append(progress) }
    }

    private actor ResumeBackend: BatchTranslationBackend {
        let supportsStructuredBatching: Bool
        let defaultMaxConcurrency = 1
        var batches: [StructuredBatchRequest] = []
        var singles: [SingleSegmentRequest] = []

        init(structured: Bool) { supportsStructuredBatching = structured }

        func translateSingleSegment(_ request: SingleSegmentRequest) async throws -> String {
            singles.append(request)
            return "新" + request.sourceText
        }

        func translateStructuredBatch(_ request: StructuredBatchRequest) async throws -> String {
            batches.append(request)
            return request.items.filter { $0.globalSegmentID != 4 }.map {
                "<seg id=\"\($0.localID)\">新\($0.sourceText)</seg>"
            }.joined()
        }
    }

    private func rows(_ count: Int) -> [TranslationSegment] {
        (0..<count).map {
            TranslationSegment(id: 10 + $0 * 2, ordinal: $0 + 1, sourceText: "Entry \($0)", kind: .paragraph)
        }
    }

    @Test func distinctRowsPublishImmediateFirstResultAndBoundedDeltas() async throws {
        let input = rows(1_003)
        let log = ProgressLog()
        let report = try await BatchDocumentTranslator().translateSegments(
            input, from: .english, to: .chinese, backend: Backend()
        ) { await log.record($0) }
        let events = await log.events
        #expect(events.first?.completedSegments == 1)
        #expect(events.last?.completedSegments == input.count)
        #expect(events.last?.estimatedRemainingSeconds == 0)
        #expect(events.count < input.count / 4)
        #expect(events.allSatisfy { (1...32).contains($0.updates.count) })
        #expect(events.flatMap(\.updates).map(\.segmentID) == input.map(\.id))
        #expect(events.flatMap(\.updates).map(\.translation) == report.translations)
        #expect(report.translations == input.map { "译文 · " + $0.sourceText })
    }

    @Test(arguments: [false, true])
    func interruptedRequestPublishesAllPreviouslyCompletedRows(cancel: Bool) async {
        let input = rows(50)
        let log = ProgressLog()
        let backend = Backend(stopAt: input[12].id, cancel: cancel)
        let task = Task {
            try await BatchDocumentTranslator().translateSegments(
                input, from: .english, to: .chinese, backend: backend
            ) { await log.record($0) }
        }
        do {
            _ = try await task.value
            Issue.record("Expected interrupted translation")
        } catch {
            #expect((error is CancellationError) == cancel)
        }
        let events = await log.events
        #expect(events.last?.completedSegments == 12)
        #expect(events.flatMap(\.updates).map(\.segmentID) == input.prefix(12).map(\.id))
    }

    @Test func manyCloudBatchesKeepSparseIDsAndReportEveryRowExactlyOnce() async throws {
        let input = rows(607)
        let log = ProgressLog()
        let translator = BatchDocumentTranslator(maxSegmentsPerBatch: 7)
        let report = try await translator.translateSegments(
            input, from: .english, to: .chinese, backend: Backend(supportsStructuredBatching: true)
        ) { await log.record($0) }
        #expect(report.batchCount == 87)
        #expect(report.tier0BatchCount == report.batchCount)
        #expect(report.translations == input.map { "译文 · " + $0.sourceText })
        let events = await log.events
        #expect(events.flatMap(\.updates).map(\.segmentID).sorted() == input.map(\.id))
    }

    @Test(arguments: [false, true])
    func resumeOnlyFillsGapsUsingOriginalContextAndPreservesEdits(structured: Bool) async throws {
        var ast = try TranslationDocumentAST.parse(text: "A\n\nB\n\nC\n\nD\n\nE\n\nF\n\nG\n\nH", format: .txt)
        for id in [0, 2, 5, 7] {
            ast.applyEngineTranslation("旧" + ast.segments[id].sourceText, forSegmentID: id)
        }
        ast.updateUserTranslation("已校对", forSegmentID: 2)
        ast.updateUserTranslation("手译", forSegmentID: 4)
        let backend = ResumeBackend(structured: structured)
        let log = ProgressLog()
        let result = try await BatchDocumentTranslator().translate(
            ast: ast, from: .english, to: .chinese, backend: backend, resume: true
        ) { await log.record($0) }
        #expect(result.report.translations == ["旧A", "新B", "旧C", "新D", "新E", "旧F", "新G", "旧H"])
        #expect(result.ast.segments.compactMap(\.engineTranslatedText) == result.report.translations)
        #expect(result.ast.segments[2].translatedText == "已校对")
        #expect(result.ast.segments[4].translatedText == "手译")
        let events = await log.events
        #expect(events.first?.completedSegments == 5)
        #expect(events.last?.completedSegments == 8)
        #expect(events.last?.estimatedRemainingSeconds == 0)
        #expect(events.allSatisfy { $0.totalSegments == 8 })
        #expect(events.flatMap(\.updates).map(\.segmentID) == [1, 3, 4, 6])
        let singles = await backend.singles
        if structured {
            let batches = await backend.batches
            #expect(batches.map { $0.items.map(\.globalSegmentID) } == [[1], [3, 4], [4], [6]])
            #expect(batches.map { $0.precedingContext.map(\.globalSegmentID) } == [[0], [0, 1, 2], [1, 2, 3], [3, 4, 5]])
            #expect(singles.map(\.globalSegmentID) == [4])
        } else {
            #expect(singles.map(\.globalSegmentID) == [1, 3, 4, 6])
        }
        #expect(singles.first { $0.globalSegmentID == 4 }?.precedingContext.map(\.sourceText) == ["B", "C", "D"])
    }

    @Test func resumeHandlesSameLanguageAndCompletedFilesWithoutChangingDefaultRetranslation() async throws {
        var ast = try TranslationDocumentAST.parse(text: "A\n\nB", format: .txt)
        ast.applyEngineTranslation("完成", forSegmentID: 0)
        let backend = Backend(stopAt: 0)
        let translator = BatchDocumentTranslator()
        let log = ProgressLog()
        let same = try await translator.translate(
            ast: ast, from: .english, to: .english, backend: backend, resume: true
        ) { await log.record($0) }
        #expect(same.report.translations == ["完成", "B"])
        let events = await log.events
        #expect(events.flatMap(\.updates).map(\.segmentID) == [1])
        let complete = try await translator.translate(
            ast: same.ast, from: .english, to: .english, backend: backend, resume: true
        )
        #expect(complete.report.batchCount == 0)
        #expect(complete.report.translations == same.report.translations)
        let fresh = try await translator.translate(ast: same.ast, from: .english, to: .chinese, backend: Backend())
        #expect(fresh.report.translations == ["译文 · A", "译文 · B"])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_DOCUMENT_BENCHMARK"] == "1"))
    func longMarkdownBenchmark() async throws {
        let text = (0..<12_000).map { "Product update \($0) is available for review." }.joined(separator: "\n\n")
        let parseStart = ContinuousClock.now
        var ast = try TranslationDocumentAST.parse(text: text, format: .md)
        let parseTime = parseStart.duration(to: .now)
        #expect(ast.segments.count == 12_000)
        ast.updateUserTranslation("手工校对 0", forSegmentID: 0)
        for structured in [false, true] {
            let log = ProgressLog()
            let start = ContinuousClock.now
            let result = try await BatchDocumentTranslator().translate(
                ast: ast, from: .english, to: .chinese, backend: Backend(supportsStructuredBatching: structured)
            ) { await log.record($0) }
            let translated = ContinuousClock.now
            let review = try await DocumentReview.scan(result.ast.segments)
            let reviewed = ContinuousClock.now
            let output = try result.ast.exportString(layout: .translationOnly)
            let exported = ContinuousClock.now
            let events = await log.events
            #expect(review.flagged.isEmpty)
            #expect(output.hasPrefix("手工校对 0\n\n译文 · Product update 1 "))
            #expect(events.reduce(0) { $0 + $1.updates.count } == ast.segments.count)
            print("12,000 rows, mock \(structured ? "structured" : "local"), \(result.report.batchCount) batches, "
                + "\(events.count) events, parse \(parseTime), translate \(start.duration(to: translated)), "
                + "review \(translated.duration(to: reviewed)), export \(reviewed.duration(to: exported))")
        }
    }
}
