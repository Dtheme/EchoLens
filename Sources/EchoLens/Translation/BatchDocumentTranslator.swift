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

    fileprivate static func estimate(completed: Int, total: Int, since start: ContinuousClock.Instant) -> Double? {
        guard completed < total else { return 0 }
        guard completed >= 2 else { return nil }
        let elapsed = start.duration(to: .now).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        guard seconds > 0.05 else { return nil }
        return seconds * Double(total - completed) / Double(completed)
    }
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
        while start < segments.endIndex {
            let batch = planBatch(in: segments, start: start, index: batches.count)
            batches.append(batch)
            start += batch.items.count
        }
        return batches
    }

    private func planBatch(in segments: [TranslationSegment], start: Int, index: Int, resume: Bool = false) -> PlannedBatch {
        var end = start + 1
        var characters = segments[start].sourceText.count
        while end < segments.endIndex && end - start < maxSegmentsPerBatch {
            // Keep the original offsets and context on both sides of a completed range.
            if resume && segments[end].engineTranslatedText != nil { break }
            characters += segments[end].sourceText.count
            guard characters <= maxCharactersPerBatch else { break }
            end += 1
        }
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
        return PlannedBatch(
            batchIndex: index,
            startIndex: start,
            items: items,
            precedingContext: context(before: start, in: segments)
        )
    }

    // MARK: - Translate Full AST

    func translate(
        ast: TranslationDocumentAST,
        from sourceLanguage: SpeechLanguage,
        to targetLanguage: SpeechLanguage,
        glossary: String = "",
        backend: any BatchTranslationBackend,
        resume: Bool = false,
        onProgress: (@Sendable (BatchTranslationProgress) async -> Void)? = nil
    ) async throws -> (ast: TranslationDocumentAST, report: BatchTranslationReport) {
        let report = try await translateSegments(
            ast.segments,
            from: sourceLanguage,
            to: targetLanguage,
            glossary: glossary,
            backend: backend,
            resume: resume,
            onProgress: onProgress
        )

        var updatedAST = ast
        for (idx, translated) in report.translations.enumerated() where updatedAST.segments.indices.contains(idx) {
            if resume && updatedAST.segments[idx].engineTranslatedText != nil { continue }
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
        resume: Bool = false,
        onProgress: (@Sendable (BatchTranslationProgress) async -> Void)? = nil
    ) async throws -> BatchTranslationReport {
        try Task.checkCancellation()
        let completed = resume ? segments.count(where: { $0.engineTranslatedText != nil }) : 0
        guard completed < segments.count else {
            return BatchTranslationReport(
                translations: segments.compactMap(\.engineTranslatedText),
                batchCount: 0,
                tier0BatchCount: 0,
                tier1SalvageBatchCount: 0,
                tier2FallbackSegmentCount: 0
            )
        }

        if sourceLanguage.matchesTranslationLanguage(targetLanguage) {
            let passthrough = segments.map { resume ? ($0.engineTranslatedText ?? $0.sourceText) : $0.sourceText }
            if let onProgress {
                let updates = segments.compactMap { segment -> SegmentTranslationUpdate? in
                    if resume && segment.engineTranslatedText != nil { return nil }
                    return SegmentTranslationUpdate(segmentID: segment.id, translation: segment.sourceText)
                }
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
            throw TranslatorError.badResponse(L10n.tr("文档段落编号重复，请重新导入文件"))
        }

        // Apple Local Engine Fast Path: sequential per-segment execution reusing cached TranslationSession
        if !backend.supportsStructuredBatching {
            return try await runSequentialSingleSegmentFastPath(
                segments: segments,
                from: sourceLanguage,
                to: targetLanguage,
                glossary: trimmedGlossary,
                backend: backend,
                previouslyCompleted: completed,
                onProgress: onProgress
            )
        }

        // Cloud Structured Batch Path: 4-way bounded concurrency + 3-tier self-healing
        let concurrency = max(1, maxConcurrencyOverride ?? backend.defaultMaxConcurrency)
        let coordinator = ProgressCoordinator(totalSegments: segments.count, previouslyCompleted: completed)

        let batchCount = try await withThrowingTaskGroup(of: Void.self) { group in
            var nextStart = segments.startIndex
            var count = 0

            func enqueueNextBatch() {
                while resume && nextStart < segments.endIndex && segments[nextStart].engineTranslatedText != nil {
                    nextStart += 1
                }
                guard nextStart < segments.endIndex else { return }
                let batch = planBatch(in: segments, start: nextStart, index: count, resume: resume)
                nextStart += batch.items.count
                count += 1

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
                }
            }

            while count < concurrency && nextStart < segments.endIndex {
                try Task.checkCancellation()
                enqueueNextBatch()
            }

            while try await group.next() != nil {
                try Task.checkCancellation()
                if nextStart < segments.endIndex { enqueueNextBatch() }
            }
            return count
        }

        return try await coordinator.finalizeReport(segments: segments, batchCount: batchCount)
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
        previouslyCompleted: Int,
        onProgress: (@Sendable (BatchTranslationProgress) async -> Void)?
    ) async throws -> BatchTranslationReport {
        let reuse = backend.translatesWithoutContext
        var translatedBySource: [String: String] = [:]
        var translations: [String] = []
        translations.reserveCapacity(segments.count)
        let startedAt = ContinuousClock.now
        var lastPublish = startedAt
        var published = 0
        var pending: [SegmentTranslationUpdate] = []

        func publishPending() async {
            guard let onProgress, !pending.isEmpty else { return }
            published += pending.count
            await onProgress(BatchTranslationProgress(
                completedSegments: previouslyCompleted + published,
                totalSegments: segments.count,
                updates: pending,
                estimatedRemainingSeconds: BatchTranslationProgress.estimate(
                    completed: published, total: segments.count - previouslyCompleted, since: startedAt
                ),
                tier1SalvageCount: 0,
                tier2FallbackCount: 0
            ))
            pending.removeAll(keepingCapacity: true)
            lastPublish = .now
        }

        do {
            for (idx, segment) in segments.enumerated() {
                try Task.checkCancellation()
                if previouslyCompleted > 0, let existing = segment.engineTranslatedText {
                    translations.append(existing)
                    continue
                }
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
                translations.append(effective)
                guard onProgress != nil else { continue }
                pending.append(SegmentTranslationUpdate(segmentID: segment.id, translation: effective))
                if published == 0 || pending.count >= 32
                    || lastPublish.duration(to: .now) >= .milliseconds(80) {
                    await publishPending()
                }
            }
        } catch {
            await publishPending()
            throw error
        }

        await publishPending()
        try Task.checkCancellation()
        return BatchTranslationReport(
            translations: translations, batchCount: 1, tier0BatchCount: 1,
            tier1SalvageBatchCount: 0, tier2FallbackSegmentCount: 0
        )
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

        throw lastError ?? TranslatorError.badResponse(L10n.tr("批量翻译请求失败"))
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
            case .missingAPIKey, .languageNotInstalled, .unsupportedLanguagePair:
                return true
            case .http(let status, _):
                return status == 401 || status == 402 || status == 403 || status == 404
            case .badResponse, .temporarilyUnavailable, .networkFailure:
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
            case .networkFailure:
                return true
            case .badResponse(let msg), .temporarilyUnavailable(let msg):
                return msg.contains("超时") || msg.contains("连接") || msg.contains("429")
            case .missingAPIKey, .languageNotInstalled, .unsupportedLanguagePair:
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
                    throw TranslatorError.badResponse(L10n.tr("第 %@ 段返回了额外的内容，请重试", String(segment.ordinal)))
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
                throw TranslatorError.badResponse(L10n.tr("第 %@ 段未返回译文，请重试", String(segment.ordinal)))
            }
            return source
        }
        if structuredFallback, segment.kind == .subtitleCue, !preservesSubtitleTags(cleaned, source: source) {
            throw TranslatorError.badResponse(L10n.tr("第 %@ 条字幕的格式标记不完整，请重试", String(segment.ordinal)))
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
        guard raw.utf8.contains(UInt8(ascii: "&")) || raw.utf8.contains(UInt8(ascii: "<"))
            || raw.utf8.contains(UInt8(ascii: ">")) else { return raw }
        return raw.replacingOccurrences(of: "&", with: "&amp;")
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
    private let previouslyCompleted: Int
    private let startedAt: ContinuousClock.Instant
    private var resultsBySegmentID: [Int: String] = [:]
    private var tier0Count = 0
    private var tier1Count = 0
    private var tier2Count = 0

    init(totalSegments: Int, previouslyCompleted: Int) {
        self.totalSegments = totalSegments
        self.previouslyCompleted = previouslyCompleted
        self.startedAt = ContinuousClock().now
        self.resultsBySegmentID.reserveCapacity(totalSegments - previouslyCompleted)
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
        return BatchTranslationProgress(
            completedSegments: previouslyCompleted + completed,
            totalSegments: totalSegments,
            updates: updates,
            estimatedRemainingSeconds: BatchTranslationProgress.estimate(
                completed: completed, total: totalSegments - previouslyCompleted, since: startedAt
            ),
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
            if previouslyCompleted > 0, let existing = seg.engineTranslatedText { return existing }
            guard let value = resultsBySegmentID[seg.id] else {
                throw TranslatorError.badResponse(L10n.tr("第 %@ 段缺少译文，请重试", String(seg.ordinal)))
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
