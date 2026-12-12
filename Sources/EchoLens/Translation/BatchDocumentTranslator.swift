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
    var translatesWithoutContext: Bool { get }
    var defaultMaxConcurrency: Int { get }

    func translateStructuredBatch(_ request: StructuredBatchRequest) async throws -> String
    func translateSingleSegment(_ request: SingleSegmentRequest) async throws -> String
}

extension BatchTranslationBackend {
    var translatesWithoutContext: Bool { false }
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
            isWrittenText: true,
            isStructuredBatch: true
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
        let options = TranslationOptions(
            speaker: request.speaker,
            glossary: request.glossary,
            isWrittenText: true,
            isBatchFallback: true
        )
        return try await translator.translate(
            request.sourceText,
            from: request.sourceLanguage,
            to: request.targetLanguage,
            context: request.precedingContext.map {
                TranslationContextLine(speaker: $0.speaker ?? "", original: $0.sourceText, translation: nil)
            },
            options: options
        )
    }
}

/// Apple on-device Translation framework fast path reusing cached `TranslationSession` without cross-talk.
struct AppleBatchTranslationBackend: BatchTranslationBackend {
    private static let sharedTranslator = AppleTranslator()
    private let translator: AppleTranslator

    var supportsStructuredBatching: Bool { false }
    var translatesWithoutContext: Bool { true }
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
        let startIndex: Int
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

    private func context(before index: Int, in segments: [TranslationSegment]) -> [BatchContextSegment] {
        let start = max(0, index - contextWindowSize)
        return segments[start..<index].map { segment in
            BatchContextSegment(
                globalSegmentID: segment.id,
                sourceText: segment.sourceText,
                speaker: segment.speaker,
                pageNumber: segment.pageNumber
            )
        }
    }

    func planBatches(for segments: [TranslationSegment]) -> [PlannedBatch] {
        var batches: [PlannedBatch] = []
        var start = segments.startIndex
        var currentChars = 0

        func flushSlice(endingAt end: Int) {
            guard start < end else { return }
            let items = segments[start..<end].enumerated().map { idx, seg in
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
                    startIndex: start,
                    items: items,
                    precedingContext: context(before: start, in: segments)
                )
            )
            start = end
            currentChars = 0
        }

        for (index, segment) in segments.enumerated() {
            let len = segment.sourceText.count
            let exceedsCount = index - start >= maxSegmentsPerBatch
            let exceedsChars = currentChars + len > maxCharactersPerBatch
            if exceedsCount || exceedsChars {
                flushSlice(endingAt: index)
            }
            currentChars += len
        }
        flushSlice(endingAt: segments.endIndex)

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
        try Task.checkCancellation()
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

        // Production ASTs use array offsets. Imported/custom segment lists may use sparse IDs.
        if !segments.enumerated().allSatisfy({ $0.offset == $0.element.id }),
           Set(segments.lazy.map(\.id)).count != segments.count {
            throw TranslatorError.badResponse("文档段落编号重复，请重新导入文件")
        }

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

        return try await coordinator.finalizeReport(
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
            glossary: glossary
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
            if Self.isFatalConfigurationError(error) || Self.isTransientRetryableError(error) {
                throw error
            }
            // Only a shorter or simpler request can help here. Never turn a spent
            // rate-limit/network retry budget into another N individual retries.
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
        if !tier0Hits.isEmpty, let firstMissing = unresolvedItems.first {
            try Task.checkCancellation()
            let salvageContext = context(before: batch.startIndex + firstMissing.localID - 1, in: allSegments)
            let tier1Prompt = Self.buildStructuredBatchPrompt(
                items: unresolvedItems,
                precedingContext: salvageContext,
                glossary: glossary
            )
            let tier1Request = StructuredBatchRequest(
                batchIndex: batch.batchIndex,
                isTier1Salvage: true,
                items: unresolvedItems,
                precedingContext: salvageContext,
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
                if Self.isFatalConfigurationError(error) || Self.isTransientRetryableError(error) {
                    throw error
                }
            }
        }

        guard !unresolvedItems.isEmpty else { return }

        // Tier 2: Single-Segment Individual Fallback with Jittered Exponential Backoff
        for item in unresolvedItems {
            try Task.checkCancellation()
            // Salvage retains each item's original one-based position within the batch.
            let segPos = batch.startIndex + item.localID - 1

            let singleRequest = SingleSegmentRequest(
                globalSegmentID: item.globalSegmentID,
                sourceText: item.sourceText,
                speaker: item.speaker,
                pageNumber: item.pageNumber,
                precedingContext: context(before: segPos, in: allSegments),
                glossary: glossary,
                sourceLanguage: sourceLanguage,
                targetLanguage: targetLanguage
            )

            let rawTranslated = try await performWithJitteredBackoff {
                try await backend.translateSingleSegment(singleRequest)
            }
            let effective = try Self.validateSingleResult(rawTranslated, segment: allSegments[segPos], structuredFallback: true)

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
        // Only engines explicitly independent of context can reuse a translation.
        // This dictionary dies with the current document and language pair.
        let reuse = backend.translatesWithoutContext
        var translatedBySource: [String: String] = [:]
        var pending: [SegmentTranslationUpdate] = []

        for (idx, segment) in segments.enumerated() {
            try Task.checkCancellation()
            let effective: String
            if reuse, let cached = translatedBySource[segment.sourceText] {
                effective = cached
            } else {
                let request = SingleSegmentRequest(
                    globalSegmentID: segment.id,
                    sourceText: segment.sourceText,
                    speaker: segment.speaker,
                    pageNumber: segment.pageNumber,
                    precedingContext: reuse ? [] : context(before: idx, in: segments),
                    glossary: glossary,
                    sourceLanguage: sourceLanguage,
                    targetLanguage: targetLanguage
                )
                let translated = try await performWithJitteredBackoff {
                    try await backend.translateSingleSegment(request)
                }
                effective = try Self.validateSingleResult(translated, segment: segment, structuredFallback: false)
                if reuse && translatedBySource.count < 4_096 {
                    translatedBySource[segment.sourceText] = effective
                }
            }

            pending.append(SegmentTranslationUpdate(segmentID: segment.id, translation: effective))
            // Publish the first result immediately. Coalesce consecutive cache hits
            // without ever holding an update across the next model request.
            if reuse, idx > 0, pending.count < 32, idx + 1 < segments.count,
               translatedBySource[segments[idx + 1].sourceText] != nil { continue }
            let progress = await coordinator.recordUpdates(
                pending,
                tier0Hit: idx == segments.count - 1,
                tier1Salvage: false,
                tier2Count: 0
            )
            if let onProgress {
                await onProgress(progress)
            }
            pending.removeAll(keepingCapacity: true)
        }

        try Task.checkCancellation()
        return try await coordinator.finalizeReport(segments: segments, batchCount: 1)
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
                let response = try await operation()
                try Task.checkCancellation()
                return response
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
        glossary: String
    ) -> String {
        // The system message owns the alignment rules. Only send escaped data here.
        var sections: [String] = []

        if !glossary.isEmpty {
            sections.append("<glossary_hints>\n\(escapeXMLText(glossary))\n</glossary_hints>")
        }

        if !precedingContext.isEmpty {
            let contextLines = precedingContext.enumerated().map { idx, ctx -> String in
                var meta: [String] = []
                if let speaker = ctx.speaker, !speaker.isEmpty { meta.append("speaker=\(speaker)") }
                if let page = ctx.pageNumber { meta.append("page=\(page)") }
                let metaPrefix = meta.isEmpty ? "" : " (\(meta.joined(separator: ", ")))"
                return escapeXMLText("[\(idx + 1)]\(metaPrefix) \(ctx.sourceText)")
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
            return "<seg \(attrs)>\(escapeXMLText(item.sourceText))</seg>"
        }.joined(separator: "\n")

        sections.append("<translate_segments>\n\(segmentLines)\n</translate_segments>")
        return sections.joined(separator: "\n\n")
    }

    // Scan envelope boundaries independently. A missing </seg> must never absorb
    // its neighbour's translation. Regular expressions are compiled once per process.
    private static let envelopeTag = try? NSRegularExpression(
        pattern: #"<\s*(/?)\s*(seg|context_readonly|glossary_hints|translate_segments)(?=[\s/>]|$)([^<>]*)(>?)"#,
        options: [.caseInsensitive]
    )
    private static let segmentHeader: NSRegularExpression? = {
        // Permit echoed request metadata but never mistake data-id, an ID in a
        // speaker name, or a malformed numeric prefix (e.g. 2a) for a segment ID.
        let metadata = #"(?:\s+(?:speaker|page|role)\s*=\s*(?:"[^"]*"|'[^']*'|[0-9]+))*"#
        return try? NSRegularExpression(
            pattern: "^" + metadata + #"\s+id\s*=\s*(["']?)([0-9]+)\1"# + metadata + #"\s*$"#,
            options: [.caseInsensitive]
        )
    }()
    private static let subtitleTag = try? NSRegularExpression(
        pattern: #"</?(?:i|b|u|s|font|ruby|rt|c|v|lang)(?:[\s.][^<>]*)?>|\{\\[^{}]*\}"#,
        options: [.caseInsensitive]
    )

    static func preservesSubtitleTags(_ text: String, source: String) -> Bool {
        guard let subtitleTag, source.contains("<") || source.contains("{\\")
            || text.contains("<") || text.contains("{\\") else { return true }

        func tags(in string: String) -> [String] {
            let value = string as NSString
            return subtitleTag.matches(in: string, range: NSRange(location: 0, length: value.length)).map {
                value.substring(with: $0.range)
            }
        }
        return tags(in: source) == tags(in: text)
    }

    private static func validateSingleResult(
        _ raw: String, segment: TranslationSegment, structuredFallback: Bool
    ) throws -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = segment.sourceText
        if structuredFallback, cleaned.contains("<"), let envelopeTag,
           envelopeTag.firstMatch(in: source, range: NSRange(source.startIndex..., in: source)) == nil {
            let tags = envelopeTag.matches(in: cleaned, range: NSRange(cleaned.startIndex..., in: cleaned))
            if !tags.isEmpty {
                let ns = cleaned as NSString
                guard tags.count == 2, tags[0].range.location == 0, NSMaxRange(tags[1].range) == ns.length,
                      ns.substring(with: tags[0].range(at: 2)).lowercased() == "seg",
                      tags[0].range(at: 1).length == 0,
                      ns.substring(with: tags[1].range).lowercased() == "</seg>" else {
                    throw TranslatorError.badResponse("第 \(segment.ordinal) 段返回了额外的内容，请重试")
                }
                let start = NSMaxRange(tags[0].range)
                cleaned = ns.substring(with: NSRange(location: start, length: tags[1].range.location - start))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                cleaned = decodeUnintendedXMLEntities(cleaned, originalSource: source)
            }
        }
        if cleaned.isEmpty {
            // Apple may report nothingToTranslate for punctuation-only captions.
            guard source.rangeOfCharacter(from: .letters) == nil else {
                throw TranslatorError.badResponse("第 \(segment.ordinal) 段未返回译文，请重试")
            }
            return source
        }
        if structuredFallback, segment.kind == .subtitleCue, !preservesSubtitleTags(cleaned, source: source) {
            throw TranslatorError.badResponse("第 \(segment.ordinal) 条字幕的格式标记不完整，请重试")
        }
        return cleaned
    }

    static func parseStructuredSegments(
        _ rawOutput: String,
        expectedItems: [BatchSegmentItem]
    ) -> [Int: String] {
        guard !expectedItems.isEmpty, let envelopeTag, let segmentHeader else { return [:] }

        let raw = rawOutput as NSString
        let expectedByID = Dictionary(uniqueKeysWithValues: expectedItems.map { ($0.localID, $0) })
        var parsed: [Int: String] = [:]
        var seen: Set<Int> = []
        var pending: (id: Int, start: Int)?
        var readOnlyDepth = 0
        let tags = envelopeTag.matches(in: rawOutput, range: NSRange(location: 0, length: raw.length))
        for tag in tags {
            let name = raw.substring(with: tag.range(at: 2)).lowercased()
            let closing = tag.range(at: 1).length > 0
            if name != "seg" {
                pending = nil
                if name == "context_readonly" || name == "glossary_hints" {
                    readOnlyDepth = max(0, readOnlyDepth + (closing ? -1 : 1))
                }
                continue
            }

            let previous = pending
            pending = nil
            guard readOnlyDepth == 0, tag.range(at: 4).length > 0 else { continue }
            let attributes = raw.substring(with: tag.range(at: 3))
            if !closing {
                guard let match = segmentHeader.firstMatch(in: attributes, range: NSRange(attributes.startIndex..., in: attributes)),
                      let id = Int((attributes as NSString).substring(with: match.range(at: 2))) else { continue }
                // Unambiguous one-item salvage sometimes starts counting at 1 again.
                let effectiveID = expectedItems.count == 1 && tags.count == 2 && id == 1
                    ? expectedItems[0].localID : id
                guard seen.insert(effectiveID).inserted else {
                    parsed.removeValue(forKey: effectiveID)
                    continue
                }
                pending = (effectiveID, NSMaxRange(tag.range))
                continue
            }

            guard let (id, start) = previous, let item = expectedByID[id],
                  attributes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let range = NSRange(location: start, length: tag.range.location - start)
            let body = raw.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let decoded = decodeUnintendedXMLEntities(body, originalSource: item.sourceText)
            guard item.kind != .subtitleCue || preservesSubtitleTags(decoded, source: item.sourceText) else { continue }
            parsed[id] = decoded
        }

        // A zero-based response or a densely renumbered sparse retry can look
        // like a partial success while assigning lines to the wrong speakers.
        guard !seen.contains(0) else { return [:] }
        if seen.contains(where: { $0 <= expectedItems.count && expectedByID[$0] == nil }) {
            for (offset, item) in expectedItems.enumerated() where item.localID != offset + 1 {
                parsed.removeValue(forKey: offset + 1)
            }
        }
        return parsed
    }

    private static func decodeUnintendedXMLEntities(_ text: String, originalSource: String) -> String {
        guard text.contains("&") else { return text }
        var result = text
        if result.contains("&lt;") {
            result = result.replacingOccurrences(of: "&lt;", with: "<")
        }
        if result.contains("&gt;") {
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
        // Decode ampersands last so a literal &lt; encoded as &amp;lt; stays literal.
        if result.contains("&amp;") {
            result = result.replacingOccurrences(of: "&amp;", with: "&")
        }
        return result
    }

    private static func escapeXMLText(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func escapeXMLAttribute(_ raw: String) -> String {
        escapeXMLText(raw).replacingOccurrences(of: "\"", with: "&quot;")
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
    ) throws -> BatchTranslationReport {
        let ordered = try segments.map { seg in
            try Task.checkCancellation()
            guard let value = resultsBySegmentID[seg.id] else {
                throw TranslatorError.badResponse("第 \(seg.ordinal) 段缺少译文，请重试")
            }
            return value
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
