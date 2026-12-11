import Foundation
import os

// MARK: - Batch Request & Progress Models

struct BatchContextSegment: Equatable, Sendable {
    let globalSegmentID: Int
    let sourceText: String
    let speaker: String?
    let pageNumber: Int?
}

struct BatchSegmentItem: Equatable, Sendable {
    let localID: Int
    let globalSegmentID: Int
    let sourceText: String
    let speaker: String?
    let pageNumber: Int?
    let kind: TranslationSegmentKind
}

struct StructuredBatchRequest: Equatable, Sendable {
    let batchIndex: Int
    let isTier1Salvage: Bool
    let items: [BatchSegmentItem]
    let precedingContext: [BatchContextSegment]
    let glossary: String
    let sourceLanguage: SpeechLanguage
    let targetLanguage: SpeechLanguage
    let prompt: String
}

struct SingleSegmentRequest: Equatable, Sendable {
    let globalSegmentID: Int
    let sourceText: String
    let speaker: String?
    let pageNumber: Int?
    let precedingContext: [BatchContextSegment]
    let glossary: String
    let sourceLanguage: SpeechLanguage
    let targetLanguage: SpeechLanguage
}

struct SegmentTranslationUpdate: Equatable, Sendable {
    let segmentID: Int
    let translation: String
}

struct BatchTranslationProgress: Equatable, Sendable {
    let completedSegments: Int
    let totalSegments: Int
    let updates: [SegmentTranslationUpdate]
    let estimatedRemainingSeconds: Double?
    let tier1SalvageCount: Int
    let tier2FallbackCount: Int
}

struct BatchTranslationReport: Equatable, Sendable {
    let translations: [String]
    let batchCount: Int
    let tier0BatchCount: Int
    let tier1SalvageBatchCount: Int
    let tier2FallbackSegmentCount: Int
}

struct BatchRetryPolicy: Equatable, Sendable {
    var maxTransientAttempts: Int = 4
    var baseDelayMilliseconds: Int = 350
    var maxDelayMilliseconds: Int = 4_000

    static let `default` = Self()
    static let fastTest = Self(maxTransientAttempts: 4, baseDelayMilliseconds: 5, maxDelayMilliseconds: 30)
}

// MARK: - Backend Protocol & Production Implementations

protocol BatchTranslationBackend: Sendable {
    var supportsStructuredBatching: Bool { get }
    var defaultMaxConcurrency: Int { get }

    func translateStructuredBatch(_ request: StructuredBatchRequest) async throws -> String
    func translateSingleSegment(_ request: SingleSegmentRequest) async throws -> String
}

/// Cloud LLM backend supporting 4-way concurrent context-aware `<seg id="k">` structured batches.
struct CloudBatchTranslationBackend: BatchTranslationBackend {
    let translator: CloudTranslator
    var supportsStructuredBatching: Bool { true }
    var defaultMaxConcurrency: Int { 4 }

    init(engine: TranslationEngine, config: CloudEngineConfig, apiKey: String) {
        self.translator = CloudTranslator(engine: engine, config: config, apiKey: apiKey)
    }

    init(translator: CloudTranslator) {
        self.translator = translator
    }

    func translateStructuredBatch(_ request: StructuredBatchRequest) async throws -> String {
        let options = TranslationOptions(
            glossary: request.glossary,
            isWrittenText: true
        )
        return try await translator.translate(
            request.prompt,
            from: request.sourceLanguage,
            to: request.targetLanguage,
            context: [],
            options: options
        )
    }

    func translateSingleSegment(_ request: SingleSegmentRequest) async throws -> String {
        let singlePrompt: String
        if request.precedingContext.isEmpty && (request.speaker?.isEmpty != false) {
            singlePrompt = request.sourceText
        } else {
            singlePrompt = BatchDocumentTranslator.buildSingleFallbackPrompt(request: request)
        }
        let options = TranslationOptions(
            speaker: request.speaker,
            glossary: request.glossary,
            isWrittenText: true
        )
        let raw = try await translator.translate(
            singlePrompt,
            from: request.sourceLanguage,
            to: request.targetLanguage,
            context: [],
            options: options
        )
        return BatchDocumentTranslator.unwrapSingleSegmentFallbackOutput(raw)
    }
}

/// Apple on-device Translation framework fast path reusing cached `TranslationSession` without cross-talk.
struct AppleBatchTranslationBackend: BatchTranslationBackend {
    private static let sharedTranslator = AppleTranslator()
    private let translator: AppleTranslator

    var supportsStructuredBatching: Bool { false }
    var defaultMaxConcurrency: Int { 1 }

    init(translator: AppleTranslator? = nil) {
        self.translator = translator ?? Self.sharedTranslator
    }

    func translateStructuredBatch(_ request: StructuredBatchRequest) async throws -> String {
        var lines: [String] = []
        lines.reserveCapacity(request.items.count)
        for item in request.items {
            try Task.checkCancellation()
            let translated = try await translator.translate(
                item.sourceText,
                from: request.sourceLanguage,
                to: request.targetLanguage,
                context: []
            )
            lines.append("<seg id=\"\(item.localID)\">\(translated)</seg>")
        }
        return lines.joined(separator: "\n")
    }

    func translateSingleSegment(_ request: SingleSegmentRequest) async throws -> String {
        try await translator.translate(
            request.sourceText,
            from: request.sourceLanguage,
            to: request.targetLanguage,
            context: []
        )
    }
}

// MARK: - Concurrent Sliding-Window Batch Translator with 3-Tier Alignment Self-Healing

struct BatchDocumentTranslator: Sendable {
    static let defaultMaxSegmentsPerBatch = 20
    static let defaultMaxCharactersPerBatch = 1_600
    static let precedingContextWindow = 3
    private static let maxGlossaryChars = 600

    struct PlannedBatch: Equatable, Sendable {
        let batchIndex: Int
        let items: [BatchSegmentItem]
        let precedingContext: [BatchContextSegment]
    }

    var maxSegmentsPerBatch: Int = Self.defaultMaxSegmentsPerBatch
    var maxCharactersPerBatch: Int = Self.defaultMaxCharactersPerBatch
    var contextWindowSize: Int = Self.precedingContextWindow
    var maxConcurrencyOverride: Int?
    var retryPolicy: BatchRetryPolicy = .default

    init(
        maxSegmentsPerBatch: Int = Self.defaultMaxSegmentsPerBatch,
        maxCharactersPerBatch: Int = Self.defaultMaxCharactersPerBatch,
        contextWindowSize: Int = Self.precedingContextWindow,
        maxConcurrencyOverride: Int? = nil,
        retryPolicy: BatchRetryPolicy = .default
    ) {
        self.maxSegmentsPerBatch = max(1, maxSegmentsPerBatch)
        self.maxCharactersPerBatch = max(120, maxCharactersPerBatch)
        self.contextWindowSize = max(0, contextWindowSize)
        self.maxConcurrencyOverride = maxConcurrencyOverride
        self.retryPolicy = retryPolicy
    }

    // MARK: - Smart Batch Grouping + Preceding 3-Segment Sliding Window

    func planBatches(for segments: [TranslationSegment]) -> [PlannedBatch] {
        guard !segments.isEmpty else { return [] }
        var batches: [PlannedBatch] = []
        var currentSlice: [TranslationSegment] = []
        var currentChars = 0

        func flushSlice() {
            guard !currentSlice.isEmpty else { return }
            let firstArrayIndex = segments.firstIndex(where: { $0.id == currentSlice[0].id }) ?? 0
            let contextStart = max(0, firstArrayIndex - contextWindowSize)
            let preceding = segments[contextStart..<firstArrayIndex].map { seg in
                BatchContextSegment(
                    globalSegmentID: seg.id,
                    sourceText: seg.sourceText,
                    speaker: seg.speaker,
                    pageNumber: seg.pageNumber
                )
            }

            let items = currentSlice.enumerated().map { idx, seg in
                BatchSegmentItem(
                    localID: idx + 1,
                    globalSegmentID: seg.id,
                    sourceText: seg.sourceText,
                    speaker: seg.speaker,
                    pageNumber: seg.pageNumber,
                    kind: seg.kind
                )
            }

            batches.append(
                PlannedBatch(
                    batchIndex: batches.count,
                    items: items,
                    precedingContext: preceding
                )
            )
            currentSlice.removeAll(keepingCapacity: true)
            currentChars = 0
        }

        for segment in segments {
            let len = segment.sourceText.count
            let exceedsCount = currentSlice.count >= maxSegmentsPerBatch
            let exceedsChars = !currentSlice.isEmpty && (currentChars + len > maxCharactersPerBatch)
            if exceedsCount || exceedsChars {
                flushSlice()
            }
            currentSlice.append(segment)
            currentChars += len
        }
        flushSlice()

        return batches
    }

    // MARK: - Translate Full AST

    func translate(
        ast: TranslationDocumentAST,
        from sourceLanguage: SpeechLanguage,
        to targetLanguage: SpeechLanguage,
        glossary: String = "",
        backend: any BatchTranslationBackend,
        onProgress: (@Sendable (BatchTranslationProgress) async -> Void)? = nil
    ) async throws -> (ast: TranslationDocumentAST, report: BatchTranslationReport) {
        let report = try await translateSegments(
            ast.segments,
            from: sourceLanguage,
            to: targetLanguage,
            glossary: glossary,
            backend: backend,
            onProgress: onProgress
        )

        var updatedAST = ast
        for (idx, translated) in report.translations.enumerated() where updatedAST.segments.indices.contains(idx) {
            updatedAST.applyEngineTranslation(translated, forSegmentID: updatedAST.segments[idx].id)
        }
        return (updatedAST, report)
    }

    func translateSegments(
        _ segments: [TranslationSegment],
        from sourceLanguage: SpeechLanguage,
        to targetLanguage: SpeechLanguage,
        glossary: String = "",
        backend: any BatchTranslationBackend,
        onProgress: (@Sendable (BatchTranslationProgress) async -> Void)? = nil
    ) async throws -> BatchTranslationReport {
        guard !segments.isEmpty else {
            return BatchTranslationReport(
                translations: [],
                batchCount: 0,
                tier0BatchCount: 0,
                tier1SalvageBatchCount: 0,
                tier2FallbackSegmentCount: 0
            )
        }

        if sourceLanguage.matchesTranslationLanguage(targetLanguage) {
            let passthrough = segments.map(\.sourceText)
            if let onProgress {
                let updates = segments.map { SegmentTranslationUpdate(segmentID: $0.id, translation: $0.sourceText) }
                await onProgress(
                    BatchTranslationProgress(
                        completedSegments: segments.count,
                        totalSegments: segments.count,
                        updates: updates,
                        estimatedRemainingSeconds: 0,
                        tier1SalvageCount: 0,
                        tier2FallbackCount: 0
                    )
                )
            }
            return BatchTranslationReport(
                translations: passthrough,
                batchCount: 1,
                tier0BatchCount: 1,
                tier1SalvageBatchCount: 0,
                tier2FallbackSegmentCount: 0
            )
        }

        let trimmedGlossary = String(
            glossary.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxGlossaryChars)
        )

        // Apple Local Engine Fast Path: sequential per-segment execution reusing cached TranslationSession
        if !backend.supportsStructuredBatching {
            return try await runSequentialSingleSegmentFastPath(
                segments: segments,
                from: sourceLanguage,
                to: targetLanguage,
                glossary: trimmedGlossary,
                backend: backend,
                onProgress: onProgress
            )
        }

        // Cloud Structured Batch Path: 4-way bounded concurrency + 3-tier self-healing
        let plannedBatches = planBatches(for: segments)
        let concurrency = max(1, min(maxConcurrencyOverride ?? backend.defaultMaxConcurrency, plannedBatches.count))
        let coordinator = ProgressCoordinator(totalSegments: segments.count)

        try await withThrowingTaskGroup(of: Int.self) { group in
            var nextBatchCursor = 0

            func enqueueNextBatch() {
                guard nextBatchCursor < plannedBatches.count else { return }
                let batch = plannedBatches[nextBatchCursor]
                nextBatchCursor += 1

                group.addTask {
                    try Task.checkCancellation()
                    try await self.executeBatchWithThreeTierHealing(
                        batch: batch,
                        allSegments: segments,
                        sourceLanguage: sourceLanguage,
                        targetLanguage: targetLanguage,
                        glossary: trimmedGlossary,
                        backend: backend,
                        coordinator: coordinator,
                        onProgress: onProgress
                    )
                    return batch.batchIndex
                }
            }

            for _ in 0..<concurrency {
                enqueueNextBatch()
            }

            while try await group.next() != nil {
                try Task.checkCancellation()
                enqueueNextBatch()
            }
        }

        return await coordinator.finalizeReport(
            segments: segments,
            batchCount: plannedBatches.count
        )
    }

    // MARK: - 3-Tier Self-Healing Batch Execution

    private func executeBatchWithThreeTierHealing(
        batch: PlannedBatch,
        allSegments: [TranslationSegment],
        sourceLanguage: SpeechLanguage,
        targetLanguage: SpeechLanguage,
        glossary: String,
        backend: any BatchTranslationBackend,
        coordinator: ProgressCoordinator,
        onProgress: (@Sendable (BatchTranslationProgress) async -> Void)?
    ) async throws {
        var unresolvedItems = batch.items

        // Tier 0: Full Structured Batch Request (<seg id="1">...</seg> ... <seg id="N">...</seg>)
        let tier0Prompt = Self.buildStructuredBatchPrompt(
            items: batch.items,
            precedingContext: batch.precedingContext,
            glossary: glossary,
            from: sourceLanguage,
            to: targetLanguage
        )
        let tier0Request = StructuredBatchRequest(
            batchIndex: batch.batchIndex,
            isTier1Salvage: false,
            items: batch.items,
            precedingContext: batch.precedingContext,
            glossary: glossary,
            sourceLanguage: sourceLanguage,
            targetLanguage: targetLanguage,
            prompt: tier0Prompt
        )

        var tier0Hits: [Int: String] = [:]
        do {
            let rawResponse = try await performWithJitteredBackoff {
                try await backend.translateStructuredBatch(tier0Request)
            }
            tier0Hits = Self.parseStructuredSegments(rawResponse, expectedItems: batch.items)
        } catch {
            try Task.checkCancellation()
            if Self.isFatalConfigurationError(error) {
                throw error
            }
            // Non-fatal error (e.g. persistent 429, timeout, or badResponse): proceed directly to Tier 2 recovery
            EchoLog.translation.warning("Batch \(batch.batchIndex, privacy: .public) Tier-0 failed, escalating to Tier-2 fallback")
        }

        if !tier0Hits.isEmpty {
            var updates: [SegmentTranslationUpdate] = []
            for item in batch.items {
                if let translated = tier0Hits[item.localID] {
                    updates.append(SegmentTranslationUpdate(segmentID: item.globalSegmentID, translation: translated))
                }
            }
            unresolvedItems = batch.items.filter { tier0Hits[$0.localID] == nil }

            let isFullHit = unresolvedItems.isEmpty
            let progress = await coordinator.recordUpdates(
                updates,
                tier0Hit: isFullHit,
                tier1Salvage: false,
                tier2Count: 0
            )
            if let onProgress {
                await onProgress(progress)
            }
            if isFullHit {
                return
            }
        }

        // Tier 1: Targeted Partial Salvage (only when Tier 0 partially succeeded: 1 <= valid < N)
        if !tier0Hits.isEmpty && !unresolvedItems.isEmpty {
            try Task.checkCancellation()
            let tier1Prompt = Self.buildStructuredBatchPrompt(
                items: unresolvedItems,
                precedingContext: batch.precedingContext,
                glossary: glossary,
                from: sourceLanguage,
                to: targetLanguage
            )
            let tier1Request = StructuredBatchRequest(
                batchIndex: batch.batchIndex,
                isTier1Salvage: true,
                items: unresolvedItems,
                precedingContext: batch.precedingContext,
                glossary: glossary,
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage,
                prompt: tier1Prompt
            )

            do {
                let salvageResponse = try await performWithJitteredBackoff {
                    try await backend.translateStructuredBatch(tier1Request)
                }
                let salvageHits = Self.parseStructuredSegments(salvageResponse, expectedItems: unresolvedItems)
                if !salvageHits.isEmpty {
                    var salvageUpdates: [SegmentTranslationUpdate] = []
                    for item in unresolvedItems {
                        if let translated = salvageHits[item.localID] {
                            salvageUpdates.append(
                                SegmentTranslationUpdate(segmentID: item.globalSegmentID, translation: translated)
                            )
                        }
                    }
                    unresolvedItems = unresolvedItems.filter { salvageHits[$0.localID] == nil }
                    let progress = await coordinator.recordUpdates(
                        salvageUpdates,
                        tier0Hit: false,
                        tier1Salvage: true,
                        tier2Count: 0
                    )
                    if let onProgress {
                        await onProgress(progress)
                    }
                }
            } catch {
                try Task.checkCancellation()
                if Self.isFatalConfigurationError(error) {
                    throw error
                }
            }
        }

        guard !unresolvedItems.isEmpty else { return }

        // Tier 2: Single-Segment Individual Fallback with Jittered Exponential Backoff
        // Mathematically guarantees 0.0% index shift or segment misalignment.
        let idToArrayIndex = Dictionary(uniqueKeysWithValues: allSegments.enumerated().map { ($1.id, $0) })

        for item in unresolvedItems {
            try Task.checkCancellation()
            let segPos = idToArrayIndex[item.globalSegmentID] ?? 0
            let ctxStart = max(0, segPos - contextWindowSize)
            let itemContext = allSegments[ctxStart..<segPos].map { seg in
                BatchContextSegment(
                    globalSegmentID: seg.id,
                    sourceText: seg.sourceText,
                    speaker: seg.speaker,
                    pageNumber: seg.pageNumber
                )
            }

            let singleRequest = SingleSegmentRequest(
                globalSegmentID: item.globalSegmentID,
                sourceText: item.sourceText,
                speaker: item.speaker,
                pageNumber: item.pageNumber,
                precedingContext: itemContext,
                glossary: glossary,
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage
            )

            let rawTranslated = try await performWithJitteredBackoff {
                try await backend.translateSingleSegment(singleRequest)
            }
            let cleaned = rawTranslated.trimmingCharacters(in: .whitespacesAndNewlines)
            let effective = cleaned.isEmpty ? item.sourceText : cleaned

            let progress = await coordinator.recordUpdates(
                [SegmentTranslationUpdate(segmentID: item.globalSegmentID, translation: effective)],
                tier0Hit: false,
                tier1Salvage: false,
                tier2Count: 1
            )
            if let onProgress {
                await onProgress(progress)
            }
        }
    }

    // MARK: - Apple Local Engine Sequential Fast Path

    private func runSequentialSingleSegmentFastPath(
        segments: [TranslationSegment],
        from sourceLanguage: SpeechLanguage,
        to targetLanguage: SpeechLanguage,
        glossary: String,
        backend: any BatchTranslationBackend,
        onProgress: (@Sendable (BatchTranslationProgress) async -> Void)?
    ) async throws -> BatchTranslationReport {
        let coordinator = ProgressCoordinator(totalSegments: segments.count)

        for (idx, segment) in segments.enumerated() {
            try Task.checkCancellation()
            let ctxStart = max(0, idx - contextWindowSize)
            let preceding = segments[ctxStart..<idx].map { seg in
                BatchContextSegment(
                    globalSegmentID: seg.id,
                    sourceText: seg.sourceText,
                    speaker: seg.speaker,
                    pageNumber: seg.pageNumber
                )
            }

            let request = SingleSegmentRequest(
                globalSegmentID: segment.id,
                sourceText: segment.sourceText,
                speaker: segment.speaker,
                pageNumber: segment.pageNumber,
                precedingContext: preceding,
                glossary: glossary,
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage
            )

            let translated = try await performWithJitteredBackoff {
                try await backend.translateSingleSegment(request)
            }
            let cleaned = translated.trimmingCharacters(in: .whitespacesAndNewlines)
            let effective = cleaned.isEmpty ? segment.sourceText : cleaned

            let progress = await coordinator.recordUpdates(
                [SegmentTranslationUpdate(segmentID: segment.id, translation: effective)],
                tier0Hit: idx == segments.count - 1,
                tier1Salvage: false,
                tier2Count: 0
            )
            if let onProgress {
                await onProgress(progress)
            }
        }

        return await coordinator.finalizeReport(segments: segments, batchCount: 1)
    }

    // MARK: - Exponential Backoff with Jitter

    private func performWithJitteredBackoff<T>(
        operation: () async throws -> T
    ) async throws -> T {
        let maxAttempts = max(1, retryPolicy.maxTransientAttempts)
        var lastError: (any Error)?

        for attempt in 0..<maxAttempts {
            try Task.checkCancellation()
            do {
                return try await operation()
            } catch {
                try Task.checkCancellation()
                lastError = error
                if Self.isFatalConfigurationError(error) || !Self.isTransientRetryableError(error) {
                    throw error
                }
                guard attempt + 1 < maxAttempts else {
                    break
                }
                let exponential = Double(retryPolicy.baseDelayMilliseconds) * pow(2.0, Double(attempt))
                let jitter = Double.random(in: 0.75...1.25)
                let delayMs = min(Double(retryPolicy.maxDelayMilliseconds), max(1.0, exponential * jitter))
                try await Task.sleep(for: .milliseconds(Int(delayMs.rounded())))
            }
        }

        throw lastError ?? TranslatorError.badResponse("批量翻译请求失败")
    }

    static func isFatalConfigurationError(_ error: any Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return true
        }
        if let providerFailure = error as? QuickTextTranslation.ProviderFailure {
            return providerFailure.destination != nil
        }
        if let translatorError = error as? TranslatorError {
            switch translatorError {
            case .missingAPIKey, .languageNotInstalled:
                return true
            case .http(let status, _):
                return status == 401 || status == 402 || status == 403 || status == 404
            case .badResponse:
                return false
            }
        }
        return false
    }

    static func isTransientRetryableError(_ error: any Error) -> Bool {
        if let translatorError = error as? TranslatorError {
            switch translatorError {
            case .http(let status, _):
                return status == 429 || status == 408 || (500...599).contains(status)
            case .badResponse(let msg):
                return msg.contains("超时") || msg.contains("连接") || msg.contains("429")
            case .missingAPIKey, .languageNotInstalled:
                return false
            }
        }
        if let urlError = error as? URLError {
            return urlError.code == .timedOut
                || urlError.code == .networkConnectionLost
                || urlError.code == .cannotConnectToHost
                || urlError.code == .notConnectedToInternet
        }
        return false
    }

    // MARK: - Structured <seg id="k"> Prompt Builder & Parser

    static func buildStructuredBatchPrompt(
        items: [BatchSegmentItem],
        precedingContext: [BatchContextSegment],
        glossary: String,
        from sourceLanguage: SpeechLanguage,
        to targetLanguage: SpeechLanguage
    ) -> String {
        let sourceName = promptLanguageName(from: sourceLanguage)
        let targetName = promptLanguageName(from: targetLanguage)

        var sections: [String] = []
        sections.append("""
        Translate each <seg id="..."> inside <translate_segments> from \(sourceName) into natural, accurate \(targetName).
        STRICT ALIGNMENT RULES:
        1. Return ONLY the <seg id="k">translated text</seg> elements matching the exact id attribute of every input <seg>.
        2. Never merge, split, drop, or reorder segments. Keep a strict 1-to-1 correspondence for every requested id.
        3. <context_readonly> and speaker/page attributes are read-only reference context for pronoun resolution and terminology continuity — NEVER translate <context_readonly> and NEVER output speaker or page labels inside <seg>.
        4. Preserve inline tags (e.g. <i>, <b>, `code`), numbers, and units inside each segment.
        """)

        if !glossary.isEmpty {
            sections.append("<glossary_hints>\n\(glossary)\n</glossary_hints>")
        }

        if !precedingContext.isEmpty {
            let contextLines = precedingContext.enumerated().map { idx, ctx -> String in
                var meta: [String] = []
                if let speaker = ctx.speaker, !speaker.isEmpty { meta.append("speaker=\(speaker)") }
                if let page = ctx.pageNumber { meta.append("page=\(page)") }
                let metaPrefix = meta.isEmpty ? "" : " (\(meta.joined(separator: ", ")))"
                return "[\(idx + 1)]\(metaPrefix) \(ctx.sourceText)"
            }.joined(separator: "\n")
            sections.append("<context_readonly>\n\(contextLines)\n</context_readonly>")
        }

        let segmentLines = items.map { item -> String in
            var attrs = "id=\"\(item.localID)\""
            if let speaker = item.speaker, !speaker.isEmpty {
                attrs += " speaker=\"\(escapeXMLAttribute(speaker))\""
            }
            if let page = item.pageNumber {
                attrs += " page=\"\(page)\""
            }
            if item.kind.isHeading {
                attrs += " role=\"heading\""
            } else if item.kind == .tableCell {
                attrs += " role=\"table_cell\""
            }
            return "<seg \(attrs)>\(item.sourceText)</seg>"
        }.joined(separator: "\n")

        sections.append("<translate_segments>\n\(segmentLines)\n</translate_segments>")
        return sections.joined(separator: "\n\n")
    }

    static func buildSingleFallbackPrompt(request: SingleSegmentRequest) -> String {
        var parts: [String] = []
        if !request.precedingContext.isEmpty {
            let ctxLines = request.precedingContext.map { ctx -> String in
                if let spk = ctx.speaker, !spk.isEmpty {
                    return "[\(spk)] \(ctx.sourceText)"
                }
                return ctx.sourceText
            }.joined(separator: "\n")
            parts.append("Read-only preceding context (DO NOT translate):\n\(ctxLines)")
        }
        var header = "Translate ONLY the following segment (output ONLY its translation, no XML tags or speaker labels):"
        if let speaker = request.speaker, !speaker.isEmpty {
            header += " [Speaker: \(speaker)]"
        }
        parts.append("\(header)\n\(request.sourceText)")
        return parts.joined(separator: "\n\n")
    }

    static func unwrapSingleSegmentFallbackOutput(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^<seg\b[^>]*>([\s\S]*?)</seg>$"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
           let bodyRange = Range(match.range(at: 1), in: trimmed) {
            return trimmed[bodyRange].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed
    }

    /// Parses `<seg id="k">...</seg>` elements, rejecting duplicate IDs and empty bodies.
    static func parseStructuredSegments(
        _ rawOutput: String,
        expectedItems: [BatchSegmentItem]
    ) -> [Int: String] {
        guard !expectedItems.isEmpty else { return [:] }

        // Strip any accidentally echoed <context_readonly>...</context_readonly>
        let sanitized = rawOutput.replacingOccurrences(
            of: #"<context_readonly>[\s\S]*?</context_readonly>"#,
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )

        let pattern = #"<seg\s+[^>]*?\bid\s*=\s*["']?(\d+)["']?[^>]*>([\s\S]*?)</seg>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return [:]
        }

        let expectedByID = Dictionary(uniqueKeysWithValues: expectedItems.map { ($0.localID, $0) })
        let matches = regex.matches(in: sanitized, range: NSRange(sanitized.startIndex..., in: sanitized))

        var parsed: [Int: String] = [:]
        var duplicateIDs: Set<Int> = []

        for match in matches {
            guard let idRange = Range(match.range(at: 1), in: sanitized),
                  let bodyRange = Range(match.range(at: 2), in: sanitized),
                  let rawID = Int(sanitized[idRange]) else {
                continue
            }

            // If Tier-1 salvage requested a single missing ID (e.g. localID == 3) and the LLM
            // responded with <seg id="1">...</seg>, map it cleanly when unambiguous.
            let effectiveID: Int
            if expectedByID[rawID] != nil {
                effectiveID = rawID
            } else if expectedItems.count == 1 && rawID == 1 && matches.count == 1 {
                effectiveID = expectedItems[0].localID
            } else {
                continue
            }

            guard let sourceItem = expectedByID[effectiveID] else { continue }

            var body = sanitized[bodyRange].trimmingCharacters(in: .whitespacesAndNewlines)
            body = decodeUnintendedXMLEntities(body, originalSource: sourceItem.sourceText)
            guard !body.isEmpty else { continue }

            if parsed[effectiveID] != nil {
                duplicateIDs.insert(effectiveID)
            } else {
                parsed[effectiveID] = body
            }
        }

        for dup in duplicateIDs {
            parsed.removeValue(forKey: dup)
        }
        return parsed
    }

    private static func decodeUnintendedXMLEntities(_ text: String, originalSource: String) -> String {
        var result = text
        if !originalSource.contains("&lt;") && result.contains("&lt;") {
            result = result.replacingOccurrences(of: "&lt;", with: "<")
        }
        if !originalSource.contains("&gt;") && result.contains("&gt;") {
            result = result.replacingOccurrences(of: "&gt;", with: ">")
        }
        if !originalSource.contains("&quot;") && result.contains("&quot;") {
            result = result.replacingOccurrences(of: "&quot;", with: "\"")
        }
        if !originalSource.contains("&apos;") && result.contains("&apos;") {
            result = result.replacingOccurrences(of: "&apos;", with: "'")
        }
        if !originalSource.contains("&#39;") && result.contains("&#39;") {
            result = result.replacingOccurrences(of: "&#39;", with: "'")
        }
        if !originalSource.contains("&amp;") && result.contains("&amp;") {
            result = result.replacingOccurrences(of: "&amp;", with: "&")
        }
        return result
    }

    private static func escapeXMLAttribute(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func promptLanguageName(from language: SpeechLanguage) -> String {
        switch language {
        case .chinese: return "Simplified Chinese"
        case .english: return "English"
        default: return language.englishName
        }
    }
}

// MARK: - Actor-Isolated Progress & Alignment Coordinator

private actor ProgressCoordinator {
    private let totalSegments: Int
    private let startedAt: ContinuousClock.Instant
    private let clock = ContinuousClock()
    private var resultsBySegmentID: [Int: String] = [:]
    private var tier0Count = 0
    private var tier1Count = 0
    private var tier2Count = 0

    init(totalSegments: Int) {
        self.totalSegments = totalSegments
        self.startedAt = ContinuousClock().now
        self.resultsBySegmentID.reserveCapacity(totalSegments)
    }

    func recordUpdates(
        _ updates: [SegmentTranslationUpdate],
        tier0Hit: Bool,
        tier1Salvage: Bool,
        tier2Count addedTier2: Int
    ) -> BatchTranslationProgress {
        for update in updates {
            resultsBySegmentID[update.segmentID] = update.translation
        }
        if tier0Hit { tier0Count += 1 }
        if tier1Salvage { tier1Count += 1 }
        tier2Count += addedTier2

        let completed = resultsBySegmentID.count
        let remaining = max(0, totalSegments - completed)
        let eta: Double?
        if remaining == 0 {
            eta = 0
        } else if completed >= 2 {
            let elapsedDuration = startedAt.duration(to: clock.now)
            let elapsedSeconds = Double(elapsedDuration.components.seconds)
                + Double(elapsedDuration.components.attoseconds) / 1e18
            if elapsedSeconds > 0.05 {
                let rate = Double(completed) / elapsedSeconds
                eta = rate > 0 ? (Double(remaining) / rate) : nil
            } else {
                eta = nil
            }
        } else {
            eta = nil
        }

        return BatchTranslationProgress(
            completedSegments: completed,
            totalSegments: totalSegments,
            updates: updates,
            estimatedRemainingSeconds: eta,
            tier1SalvageCount: tier1Count,
            tier2FallbackCount: tier2Count
        )
    }

    func finalizeReport(
        segments: [TranslationSegment],
        batchCount: Int
    ) -> BatchTranslationReport {
        let ordered = segments.map { seg in
            resultsBySegmentID[seg.id] ?? seg.sourceText
        }
        return BatchTranslationReport(
            translations: ordered,
            batchCount: batchCount,
            tier0BatchCount: tier0Count,
            tier1SalvageBatchCount: tier1Count,
            tier2FallbackSegmentCount: tier2Count
        )
    }
}
