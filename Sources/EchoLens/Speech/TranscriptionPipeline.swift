@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import NaturalLanguage
import os
import Speech
import Synchronization

private protocol TranscriptionResult: SpeechModuleResult {
    var text: AttributedString { get }
}

extension SpeechTranscriber.Result: TranscriptionResult {}
extension DictationTranscriber.Result: TranscriptionResult {}

/// One streaming speech-recognition pipeline per audio source, built on macOS 26
/// `SpeechAnalyzer` with on-device transcription and volatile results.
///
/// - Fixed selection runs one on-device transcriber. Fixed Chinese prefers installed Dictation assets.
/// - When `selection.bilingualPair != nil`, runs dual `pair.primary` + `pair.secondary` `SpeechTranscriber`
///   instances in parallel and reconciles their streams via `DualTrackArbiter(pair:)`, falling back gracefully
///   to whichever track succeeded if one locale's on-device asset is not installed yet.
/// - `append` is called from an audio thread with mono Float32 buffers at any sample rate;
///   the pipeline converts once per unique target format and yields `AnalyzerInput`s. Non-blocking.
/// - `onEvent` delivers `TranscriptEvent`s on the main actor: volatile results share a segmentID until
///   the matching final result arrives; the next utterance gets a new segmentID.
final class TranscriptionPipeline: @unchecked Sendable {
    let source: AudioSource
    let selection: LanguageSelection
    /// Concrete primary language (`selection.bilingualPair?.primary` for automatic bilingual detection).
    let language: SpeechLanguage
    var onEvent: (@MainActor @Sendable (TranscriptEvent) -> Void)?
    enum CoverageIssue: Sendable {
        case inputLost, finalizationFailed
    }
    var onCoverageIssue: (@MainActor @Sendable (CoverageIssue) -> Void)?
    var onError: ((String) -> Void)?
    /// Reports the reason when every active recognition track has ended unexpectedly.
    var onFailure: ((String) -> Void)?
    /// Fired when a fixed-language pipeline repeatedly recognizes clear speech in the opposite language.
    var onLanguageMismatchHint: ((SpeechLanguage) -> Void)?

    // Each normal packet is about 100 ms. Keep live recognition close to real time under load.
    static let defaultPendingAudioLimit = 48

    private enum Lifecycle {
        case idle
        case starting
        case running
        case stopping
    }

    private enum TrackTranscriber {
        case speech(SpeechTranscriber)
        case dictation(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case .speech(let transcriber): return transcriber
            case .dictation(let transcriber): return transcriber
            }
        }

        var results: any AsyncSequence<any TranscriptionResult, any Error> {
            switch self {
            case .speech(let transcriber): return transcriber.results.map { $0 as any TranscriptionResult }
            case .dictation(let transcriber): return transcriber.results.map { $0 as any TranscriptionResult }
            }
        }
    }

    private struct TrackRuntime {
        let language: SpeechLanguage
        let targetFormat: AVAudioFormat
        let inputBuilder: AsyncStream<AnalyzerInput>.Continuation
        let analyzer: SpeechAnalyzer
        let transcriber: TrackTranscriber
        var resultsTask: Task<Bool, Never>?
        var hasFedAudio = false
        var didLogAudioDrop = false
    }

    private struct FormatConverterSlot {
        let targetFormat: AVAudioFormat
        let targetFrames: AVAudioFrameCount
        let trackIndices: [Int]
        var cachedInputFormat: AVAudioFormat?
        var converter: AVAudioConverter?
        var stagingBuffer: AVAudioPCMBuffer?
        var scratchConvertedBuffer: AVAudioPCMBuffer?

        init(
            targetFormat: AVAudioFormat,
            trackIndices: [Int],
            cachedInputFormat: AVAudioFormat? = nil,
            converter: AVAudioConverter? = nil,
            stagingBuffer: AVAudioPCMBuffer? = nil,
            scratchConvertedBuffer: AVAudioPCMBuffer? = nil
        ) {
            self.targetFormat = targetFormat
            self.targetFrames = max(AVAudioFrameCount(targetFormat.sampleRate * 0.10), 1)
            self.trackIndices = trackIndices
            self.cachedInputFormat = cachedInputFormat
            self.converter = converter
            self.stagingBuffer = stagingBuffer
            self.scratchConvertedBuffer = scratchConvertedBuffer
        }
    }

    private struct RuntimeState {
        var lifecycle: Lifecycle = .idle
        var generation: UInt64 = 0
        var tracks: [TrackRuntime] = []
        var converterSlots: [FormatConverterSlot] = []
        var startTask: Task<Void, Error>?
        var stopTask: Task<Void, Never>?
        var didEmitLanguageMismatchHint = false
    }

    private let state = OSAllocatedUnfairLock(initialState: RuntimeState())

    private let speakerAudio: ((AVAudioPCMBuffer) -> Void)?
    private let analyzerOptions: SpeechAnalyzer.Options
    private let audioBufferLimit: Int?
    private let speakerClockIsValid = Atomic<Bool>(true)
    private let inputLossPending = Atomic<Bool>(false)
    var speakerTimingIsValid: Bool { speakerClockIsValid.load(ordering: .relaxed) }

    init(
        source: AudioSource, selection: LanguageSelection,
        speakerAudio: ((AVAudioPCMBuffer) -> Void)? = nil,
        analyzerOptions: SpeechAnalyzer.Options = .init(priority: .userInitiated, modelRetention: .lingering),
        audioBufferLimit: Int? = TranscriptionPipeline.defaultPendingAudioLimit
    ) {
        self.source = source
        self.selection = selection
        self.language = selection.concrete ?? selection.bilingualPair?.primary ?? .chinese
        self.speakerAudio = speakerAudio
        self.analyzerOptions = analyzerOptions
        self.audioBufferLimit = audioBufferLimit
    }

    convenience init(source: AudioSource, language: SpeechLanguage) {
        self.init(source: source, selection: LanguageSelection(language: language))
    }

    deinit {
        let cleanup = state.withLock { s -> (Task<Void, Error>?, [AsyncStream<AnalyzerInput>.Continuation], [Task<Bool, Never>]) in
            let startTask = s.startTask
            s.startTask = nil
            let builders = s.tracks.map(\.inputBuilder)
            let tasks = s.tracks.compactMap(\.resultsTask)
            s.tracks.removeAll()
            s.converterSlots.removeAll()
            s.lifecycle = .idle
            return (startTask, builders, tasks)
        }
        cleanup.0?.cancel()
        for builder in cleanup.1 { builder.finish() }
        for task in cleanup.2 { task.cancel() }
    }

    /// Starts on-device speech recognition for `selection`.
    func start() async throws {
        let setup = state.withLock { s -> Task<Void, Error>? in
            guard s.lifecycle == .idle else { return nil }
            s.generation &+= 1
            let session = s.generation
            s.lifecycle = .starting
            s.didEmitLanguageMismatchHint = false
            speakerClockIsValid.store(true, ordering: .relaxed)
            let task = Task<Void, Error> { [weak self] in
                guard let self else { throw CancellationError() }
                try await self.performStart(session: session)
            }
            s.startTask = task
            return task
        }
        guard let task = setup else { return }
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func performStart(session: UInt64) async throws {
        EchoLog.speech.info("(\(self.source.rawValue, privacy: .public)) starting pipeline selection=\(self.selection.rawValue, privacy: .public)")

        var startedTracks: [TrackRuntime] = []
        let arbiter = selection.bilingualPair.map { DualTrackArbiter(pair: $0) }

        do {
            if let fixedLanguage = selection.concrete {
                let track = try await startFixedTrack(for: fixedLanguage)
                startedTracks.append(track)
            } else {
                let pair = selection.bilingualPair ?? .chineseEnglish
                var primaryFailure: Error?
                do {
                    let primaryTrack = try await startTrack(
                        for: pair.primary,
                        attributeOptions: [.transcriptionConfidence, .audioTimeRange]
                    )
                    startedTracks.append(primaryTrack)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    let aborted = state.withLock { $0.generation != session || $0.lifecycle != .starting }
                    if aborted { throw CancellationError() }
                    primaryFailure = error
                }

                try Task.checkCancellation()
                let stillStarting = state.withLock { $0.generation == session && $0.lifecycle == .starting }
                guard stillStarting else { throw CancellationError() }

                do {
                    let secondaryTrack = try await startTrack(
                        for: pair.secondary,
                        attributeOptions: [.transcriptionConfidence, .audioTimeRange]
                    )
                    startedTracks.append(secondaryTrack)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    let aborted = state.withLock { $0.generation != session || $0.lifecycle != .starting }
                    if aborted { throw CancellationError() }
                    if let primaryFailure {
                        throw primaryFailure
                    }
                    EchoLog.speech.warning(
                        "(\(self.source.rawValue, privacy: .public)) secondary \(pair.secondary.rawValue, privacy: .public) analyzer failed to start, degrading to \(pair.primary.rawValue, privacy: .public) single-model auto detection: \(error.localizedDescription, privacy: .public)"
                    )
                    onError?(L10n.tr("「%@」语音模型未能并行启动，自动检测已降级为单模型模式", pair.secondary.displayName))
                }

                if let primaryFailure, !startedTracks.isEmpty {
                    EchoLog.speech.warning(
                        "(\(self.source.rawValue, privacy: .public)) primary \(pair.primary.rawValue, privacy: .public) analyzer failed to start, degrading to \(pair.secondary.rawValue, privacy: .public) single-model auto detection: \(primaryFailure.localizedDescription, privacy: .public)"
                    )
                    onError?(L10n.tr("「%@」语音模型未能并行启动，自动检测已降级为单模型模式", pair.primary.displayName))
                }
            }

            try Task.checkCancellation()
            guard commitStartup(tracks: startedTracks, arbiter: arbiter, generation: session) else {
                throw CancellationError()
            }
        } catch {
            await Self.teardownTracksNow(startedTracks)
            state.withLock { s in
                if s.generation == session {
                    s.startTask = nil
                    if s.lifecycle == .starting { s.lifecycle = .idle }
                }
            }
            if !(error is CancellationError) {
                EchoLog.speech.error("(\(self.source.rawValue, privacy: .public)) start failed: \(error.localizedDescription, privacy: .public)")
            }
            throw error
        }
    }

    /// Converts, coalesces to ~100 ms chunks, and enqueues audio buffers from a capture callback. Non-blocking.
    func append(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }

        let needsSpeakerBuffers = speakerAudio != nil
        let (lostInput, speakerBuffers): (Bool, [AVAudioPCMBuffer]) = state.withLock { s in
            guard s.lifecycle == .running, !s.tracks.isEmpty else { return (false, []) }

            var lost = false
            var collected: [AVAudioPCMBuffer] = []
            let inputFormat = buffer.format
            // Common dual-track case: all tracks share the same targetFormat (1 ch, 16 kHz, Int16),
            // so we perform a single AVAudioConverter + 100 ms coalescing pass per unique targetFormat.
            for slotIndex in s.converterSlots.indices {
                let matchingTrackIndices = s.converterSlots[slotIndex].trackIndices
                guard !matchingTrackIndices.isEmpty else { continue }

                guard let converted = convertBuffer(
                    buffer,
                    slot: &s.converterSlots[slotIndex],
                    inputFormat: inputFormat
                ) else {
                    continue
                }

                let readyBuffers = Self.coalesceConvertedBuffer(converted, slot: &s.converterSlots[slotIndex])
                for ready in readyBuffers {
                    if !Self.deliverBuffer(ready, to: matchingTrackIndices, tracks: &s.tracks) {
                        lost = true
                    }
                }
                if slotIndex == 0, needsSpeakerBuffers {
                    collected.append(contentsOf: readyBuffers)
                }
            }
            return (lost, collected)
        }
        if lostInput {
            reportLostInput()
        }
        if let speakerAudio {
            for ready in speakerBuffers {
                speakerAudio(ready)
            }
        }
    }

    /// Finalize remaining audio and tear down.
    func stop(discardPendingAudio: Bool = false) async {
        let needsSpeakerBuffers = speakerAudio != nil
        let (task, lostInput, flushedSpeakerBuffers): (Task<Void, Never>?, Bool, [AVAudioPCMBuffer]) = state.withLock { s in
            switch s.lifecycle {
            case .idle:
                return (nil, false, [])
            case .stopping:
                return (s.stopTask, false, [])
            case .starting, .running:
                let wasStarting = s.lifecycle == .starting
                let inFlightStart = s.startTask
                s.lifecycle = .stopping
                inFlightStart?.cancel()
                // Flush any accumulated partial (< 100 ms) frames before finishing input streams
                // so the final milliseconds of speech are never truncated.
                var flushedFrames = 0
                var lost = false
                var flushed: [AVAudioPCMBuffer] = []
                for slotIndex in s.converterSlots.indices where !discardPendingAudio {
                    guard let queued = s.converterSlots[slotIndex].stagingBuffer,
                          queued.frameLength > 0 else {
                        continue
                    }
                    s.converterSlots[slotIndex].stagingBuffer = nil
                    let matchingTrackIndices = s.converterSlots[slotIndex].trackIndices
                    guard !matchingTrackIndices.isEmpty else { continue }
                    flushedFrames += Int(queued.frameLength)
                    if !Self.deliverBuffer(queued, to: matchingTrackIndices, tracks: &s.tracks) {
                        lost = true
                    }
                    if slotIndex == 0, needsSpeakerBuffers {
                        flushed.append(queued)
                    }
                }
                let tracks = s.tracks
                s.tracks.removeAll()
                s.converterSlots.removeAll()
                let task = Task { [source] in
                    if wasStarting, let inFlightStart {
                        _ = await inFlightStart.result
                    }
                    if !tracks.isEmpty {
                        if discardPendingAudio {
                            for track in tracks { track.resultsTask?.cancel() }
                            await Self.teardownTracksNow(tracks)
                        } else {
                            let complete = await Self.finishTracks(tracks, source: source, flushedFrames: flushedFrames)
                            if !complete { await onCoverageIssue?(.finalizationFailed) }
                        }
                    }
                    await deliverInputLoss()
                    state.withLock { s in
                        s.startTask = nil
                        s.stopTask = nil
                        s.lifecycle = .idle
                        s.didEmitLanguageMismatchHint = false
                    }
                }
                s.stopTask = task
                return (task, lost, flushed)
            }
        }
        if lostInput {
            reportLostInput()
        }
        if let speakerAudio {
            for ready in flushedSpeakerBuffers {
                speakerAudio(ready)
            }
        }
        await task?.value
    }

    private func reportLostInput() {
        guard speakerClockIsValid.exchange(false, ordering: .relaxed), onCoverageIssue != nil else { return }
        inputLossPending.store(true, ordering: .releasing)
        Task { @MainActor [weak self] in self?.deliverInputLoss() }
    }

    @MainActor private func deliverInputLoss() {
        guard inputLossPending.exchange(false, ordering: .acquiringAndReleasing) else { return }
        onCoverageIssue?(.inputLost)
    }

    private static func finishTracks(_ tracks: [TrackRuntime], source: AudioSource, flushedFrames: Int) async -> Bool {
        if flushedFrames > 0 {
            EchoLog.speech.info("(\(source.rawValue, privacy: .public)) flushed \(flushedFrames, privacy: .public) trailing frames on stop")
        }
        let complete = await withTaskGroup(of: Bool.self) { group in
            for track in tracks {
                track.inputBuilder.finish()
                group.addTask {
                    var complete = true
                    if track.hasFedAudio {
                        let timeout = Task { () -> Bool in
                            do { try await Task.sleep(for: .seconds(3)) }
                            catch { return false }
                            EchoLog.speech.warning("(\(source.rawValue, privacy: .public))[\(track.language.rawValue, privacy: .public)] finalize timed out")
                            await track.analyzer.cancelAndFinishNow()
                            return true
                        }
                        do {
                            try await track.analyzer.finalizeAndFinishThroughEndOfInput()
                        } catch {
                            complete = false
                            EchoLog.speech.error(
                                "(\(source.rawValue, privacy: .public))[\(track.language.rawValue, privacy: .public)] finalize error: \(error.localizedDescription, privacy: .public)"
                            )
                            await track.analyzer.cancelAndFinishNow()
                        }
                        timeout.cancel()
                        let timedOut = await timeout.value
                        complete = complete && !timedOut
                    } else {
                        // A track with no input can finish immediately.
                        await track.analyzer.cancelAndFinishNow()
                    }
                    if let resultsTask = track.resultsTask {
                        let resultsComplete = await resultsTask.value
                        complete = complete && resultsComplete
                    }
                    return complete
                }
            }
            var complete = true
            for await trackComplete in group { complete = complete && trackComplete }
            return complete
        }
        EchoLog.speech.info("(\(source.rawValue, privacy: .public)) stopped (\(tracks.count, privacy: .public) track(s))")
        return complete
    }

    /// Ensure on-device speech models for these languages are installed (downloads if needed).
    /// Optional models can fail without preventing the required models from starting.
    /// `progress` reports 0...1 on the main actor.
    static func ensureAssets(for languages: [SpeechLanguage],
                             optional optionalLanguages: [SpeechLanguage] = [],
                             progress: (@MainActor (Double) -> Void)? = nil) async throws {
        try Task.checkCancellation()
        let required = Set(languages)
        var uniqueLanguages: [SpeechLanguage] = []
        for lang in languages + optionalLanguages where !uniqueLanguages.contains(lang) {
            uniqueLanguages.append(lang)
        }
        guard !uniqueLanguages.isEmpty else {
            if let progress { await MainActor.run { progress(1.0) } }
            return
        }

        var resolvedPairs: [(language: SpeechLanguage, locale: Locale)] = []
        resolvedPairs.reserveCapacity(uniqueLanguages.count)

        func handleAssetError(_ error: Error, language: SpeechLanguage) throws {
            try Task.checkCancellation()
            if error is CancellationError || required.contains(language) { throw error }
            EchoLog.speech.warning("optional \(language.rawValue, privacy: .public) asset unavailable: \(error.localizedDescription, privacy: .public)")
        }

        for lang in uniqueLanguages {
            try Task.checkCancellation()
            do {
                let locale = try await resolveSupportedLocale(for: lang)
                resolvedPairs.append((lang, locale))
            } catch {
                try handleAssetError(error, language: lang)
            }
        }

        let targetLocales = Set(resolvedPairs.map(\.locale))
        var reserved = await AssetInventory.reservedLocales
        var pendingDownloads: [(language: SpeechLanguage, transcriber: SpeechTranscriber)] = []
        for pair in resolvedPairs {
            try Task.checkCancellation()
            do {
                if !reserved.contains(pair.locale) {
                    if reserved.count >= AssetInventory.maximumReservedLocales,
                       let evictable = reserved.first(where: { !targetLocales.contains($0) }) {
                        _ = await AssetInventory.release(reservedLocale: evictable)
                        reserved = await AssetInventory.reservedLocales
                    }
                    _ = try await AssetInventory.reserve(locale: pair.locale)
                    reserved = await AssetInventory.reservedLocales
                }

                let transcriber = makeTranscriber(locale: pair.locale, attributeOptions: [])
                switch await AssetInventory.status(forModules: [transcriber]) {
                case .unsupported:
                    throw PipelineError.unsupportedLanguage(pair.language.displayName)
                case .installed:
                    EchoLog.speech.info("asset already installed: \(pair.locale.identifier, privacy: .public)")
                case .supported, .downloading:
                    pendingDownloads.append((pair.language, transcriber))
                @unknown default:
                    throw PipelineError.unsupportedLanguage(pair.language.displayName)
                }
            } catch {
                try handleAssetError(error, language: pair.language)
            }
        }

        try Task.checkCancellation()
        guard !pendingDownloads.isEmpty else {
            if let progress { await MainActor.run { progress(1.0) } }
            return
        }

        if let progress { await MainActor.run { progress(0.0) } }
        let totalCount = Double(pendingDownloads.count)

        for (index, item) in pendingDownloads.enumerated() {
            try Task.checkCancellation()
            do {
                guard let request = try await AssetInventory.assetInstallationRequest(supporting: [item.transcriber]) else {
                    continue
                }
                EchoLog.speech.info("downloading asset for \(item.language.rawValue, privacy: .public)")

                let observation: NSKeyValueObservation? = progress.map { cb in
                    request.progress.observe(\.fractionCompleted, options: [.initial, .new]) { prog, _ in
                        let clamped = min(max(prog.fractionCompleted, 0), 1)
                        let overall = min(max((Double(index) + clamped) / totalCount, 0), 0.99)
                        Task { @MainActor in cb(overall) }
                    }
                }
                defer { observation?.invalidate() }

                try await request.downloadAndInstall()
                EchoLog.speech.info("installed asset for \(item.language.rawValue, privacy: .public)")
            } catch {
                try handleAssetError(error, language: item.language)
            }
        }

        try Task.checkCancellation()
        if let progress { await MainActor.run { progress(1.0) } }
    }

    // MARK: - Private startup & conversion helpers

    private func startFixedTrack(for language: SpeechLanguage) async throws -> TrackRuntime {
        if language == .chinese,
           let locale = await DictationTranscriber.supportedLocale(equivalentTo: language.locale) {
            let preset = DictationTranscriber.Preset.progressiveLongDictation
            let dictation = DictationTranscriber(
                locale: locale,
                contentHints: preset.contentHints,
                transcriptionOptions: preset.transcriptionOptions,
                reportingOptions: preset.reportingOptions.union([.frequentFinalization]),
                attributeOptions: preset.attributeOptions.union([.audioTimeRange])
            )
            if await AssetInventory.status(forModules: [dictation]) == .installed {
                do {
                    return try await startTrack(for: language, locale: locale, transcriber: .dictation(dictation))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    try Task.checkCancellation()
                    EchoLog.speech.warning("installed Chinese Dictation could not start: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
        return try await startTrack(for: language, attributeOptions: [.audioTimeRange])
    }

    private func startTrack(
        for trackLanguage: SpeechLanguage,
        attributeOptions: Set<SpeechTranscriber.ResultAttributeOption>
    ) async throws -> TrackRuntime {
        try Task.checkCancellation()
        let locale = try await Self.resolveSupportedLocale(for: trackLanguage)
        let transcriber = Self.makeTranscriber(locale: locale, attributeOptions: attributeOptions)
        return try await startTrack(for: trackLanguage, locale: locale, transcriber: .speech(transcriber))
    }

    private func startTrack(
        for trackLanguage: SpeechLanguage,
        locale: Locale,
        transcriber: TrackTranscriber
    ) async throws -> TrackRuntime {
        try Task.checkCancellation()
        _ = try? await AssetInventory.reserve(locale: locale)

        let module = transcriber.module
        let assetStatus = await AssetInventory.status(forModules: [module])
        switch assetStatus {
        case .unsupported:
            throw PipelineError.unsupportedLanguage(trackLanguage.displayName)
        case .supported, .downloading:
            throw PipelineError.modelNotInstalled(trackLanguage.displayName)
        case .installed:
            break
        @unknown default:
            throw PipelineError.unsupportedLanguage(trackLanguage.displayName)
        }

        guard let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module]) else {
            throw PipelineError.noCompatibleAudioFormat(trackLanguage.displayName)
        }
        try Task.checkCancellation()

        let bufferingPolicy: AsyncStream<AnalyzerInput>.Continuation.BufferingPolicy =
            audioBufferLimit.map { .bufferingNewest($0) } ?? .unbounded
        let (inputSequence, inputBuilder) = AsyncStream.makeStream(
            of: AnalyzerInput.self,
            bufferingPolicy: bufferingPolicy
        )
        let analyzer = SpeechAnalyzer(modules: [module], options: analyzerOptions)

        do {
            try await analyzer.prepareToAnalyze(in: bestFormat)
            try Task.checkCancellation()
            try await analyzer.start(inputSequence: inputSequence)
            try Task.checkCancellation()
        } catch {
            inputBuilder.finish()
            await analyzer.cancelAndFinishNow()
            throw error
        }

        EchoLog.speech.info(
            "(\(self.source.rawValue, privacy: .public)) started track=\(trackLanguage.rawValue, privacy: .public) locale=\(locale.identifier, privacy: .public) format=\(bestFormat.description, privacy: .public)"
        )

        return TrackRuntime(
            language: trackLanguage,
            targetFormat: bestFormat,
            inputBuilder: inputBuilder,
            analyzer: analyzer,
            transcriber: transcriber
        )
    }

    private func commitStartup(
        tracks: [TrackRuntime],
        arbiter: DualTrackArbiter?,
        generation: UInt64
    ) -> Bool {
        var uniqueFormats: [AVAudioFormat] = []
        for track in tracks {
            if !uniqueFormats.contains(track.targetFormat) {
                uniqueFormats.append(track.targetFormat)
            }
        }
        let slots = uniqueFormats.map { format in
            let indices = tracks.indices.filter { tracks[$0].targetFormat == format }
            return FormatConverterSlot(targetFormat: format, trackIndices: indices)
        }
        let eventHandler = onEvent

        return state.withLock { s in
            guard s.generation == generation, s.lifecycle == .starting, !Task.isCancelled else { return false }
            s.startTask = nil
            s.tracks = tracks
            s.converterSlots = slots
            for index in s.tracks.indices {
                let track = s.tracks[index]
                s.tracks[index].resultsTask = Task { [weak self] in
                    let error = await Self.consumeResults(
                        from: track.transcriber.results,
                        trackLanguage: track.language,
                        arbiter: arbiter,
                        onEvent: eventHandler
                    ) { text, count in
                        self?.updateLanguageMismatchDetector(text: text, expected: track.language, consecutiveCount: &count)
                    }
                    guard !Task.isCancelled else { return true }
                    await self?.handleTrackEnd(track.language, generation: generation, error: error)
                    return error == nil
                }
            }
            s.lifecycle = .running
            return true
        }
    }

    private static func teardownTracksNow(_ tracks: [TrackRuntime]) async {
        for track in tracks {
            track.inputBuilder.finish()
            await track.analyzer.cancelAndFinishNow()
        }
    }

    private func convertBuffer(
        _ buffer: AVAudioPCMBuffer,
        slot: inout FormatConverterSlot,
        inputFormat: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let targetFormat = slot.targetFormat
        if inputFormat == targetFormat {
            return Self.copyPCMBuffer(buffer)
        }

        let converter: AVAudioConverter
        if let existing = slot.converter, slot.cachedInputFormat == inputFormat {
            converter = existing
        } else {
            guard let created = AVAudioConverter(from: inputFormat, to: targetFormat) else {
                EchoLog.speech.error(
                    "(\(self.source.rawValue, privacy: .public)) failed to create AVAudioConverter \(inputFormat.description, privacy: .public) -> \(targetFormat.description, privacy: .public)"
                )
                reportLostInput()
                return nil
            }
            created.sampleRateConverterQuality = AVAudioQuality.max.rawValue
            slot.converter = created
            slot.cachedInputFormat = inputFormat
            converter = created
            EchoLog.speech.info(
                "(\(self.source.rawValue, privacy: .public)) audio converter \(inputFormat.description, privacy: .public) -> \(targetFormat.description, privacy: .public) quality=\(created.sampleRateConverterQuality, privacy: .public)"
            )
        }

        let ratio = targetFormat.sampleRate / max(inputFormat.sampleRate, 1)
        let outCapacity = max(AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 64, 64)
        let converted: AVAudioPCMBuffer
        if outCapacity < slot.targetFrames {
            if let scratch = slot.scratchConvertedBuffer, scratch.frameCapacity >= outCapacity {
                scratch.frameLength = scratch.frameCapacity
                converted = scratch
            } else {
                guard let allocated = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
                    reportLostInput()
                    return nil
                }
                slot.scratchConvertedBuffer = allocated
                converted = allocated
            }
        } else {
            guard let allocated = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
                reportLostInput()
                return nil
            }
            converted = allocated
        }

        var providedInput = false
        var convertError: NSError?
        let status = converter.convert(to: converted, error: &convertError) { _, outStatus in
            if providedInput {
                outStatus.pointee = .noDataNow
                return nil
            }
            providedInput = true
            outStatus.pointee = .haveData
            return buffer
        }

        if status == .error {
            EchoLog.speech.error(
                "(\(self.source.rawValue, privacy: .public)) AVAudioConverter error: \(convertError?.localizedDescription ?? "unknown", privacy: .public)"
            )
            reportLostInput()
            return nil
        }

        guard converted.frameLength > 0 else { return nil }
        return converted
    }

    private static func coalesceConvertedBuffer(
        _ converted: AVAudioPCMBuffer,
        slot: inout FormatConverterSlot
    ) -> [AVAudioPCMBuffer] {
        var ready: [AVAudioPCMBuffer] = []
        func detached(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
            buffer === slot.scratchConvertedBuffer ? copyPCMBuffer(buffer) : buffer
        }

        if converted.frameLength >= slot.targetFrames {
            if let queued = slot.stagingBuffer, queued.frameLength > 0 {
                ready.append(queued)
            }
            slot.stagingBuffer = nil
            if let emitted = detached(converted) {
                ready.append(emitted)
            }
            return ready
        }

        if slot.stagingBuffer == nil {
            let capacity = max(slot.targetFrames * 2, slot.targetFrames + converted.frameLength)
            slot.stagingBuffer = AVAudioPCMBuffer(pcmFormat: slot.targetFormat, frameCapacity: capacity)
        }
        guard let staging = slot.stagingBuffer else {
            if let emitted = detached(converted) {
                ready.append(emitted)
            }
            return ready
        }

        if staging.frameLength + converted.frameLength > staging.frameCapacity {
            if staging.frameLength > 0 {
                ready.append(staging)
            }
            let capacity = max(slot.targetFrames * 2, converted.frameLength)
            if let fresh = AVAudioPCMBuffer(pcmFormat: slot.targetFormat, frameCapacity: capacity),
               appendPCMBuffer(converted, into: fresh) {
                if fresh.frameLength >= slot.targetFrames {
                    ready.append(fresh)
                    slot.stagingBuffer = nil
                } else {
                    slot.stagingBuffer = fresh
                }
            } else {
                slot.stagingBuffer = nil
                if let emitted = detached(converted) {
                    ready.append(emitted)
                }
            }
            return ready
        }

        if appendPCMBuffer(converted, into: staging) {
            if staging.frameLength >= slot.targetFrames {
                ready.append(staging)
                slot.stagingBuffer = nil
            }
        } else {
            if staging.frameLength > 0 {
                ready.append(staging)
            }
            slot.stagingBuffer = nil
            if let emitted = detached(converted) {
                ready.append(emitted)
            }
        }
        return ready
    }

    private static func deliverBuffer(
        _ buffer: AVAudioPCMBuffer,
        to trackIndices: [Int],
        tracks: inout [TrackRuntime]
    ) -> Bool {
        var contiguous = true
        for (offset, trackIndex) in trackIndices.enumerated() {
            let payload: AVAudioPCMBuffer
            if offset == trackIndices.count - 1 {
                payload = buffer
            } else if let cloned = copyPCMBuffer(buffer) {
                // Give sibling analyzers distinct buffer instances to avoid cross-actor buffer aliasing.
                payload = cloned
            } else {
                contiguous = false
                continue
            }
            let result = tracks[trackIndex].inputBuilder.yield(AnalyzerInput(buffer: payload))
            if case .terminated = result {
                contiguous = false
                continue
            }
            if case .dropped = result {
                contiguous = false
                if !tracks[trackIndex].didLogAudioDrop {
                    tracks[trackIndex].didLogAudioDrop = true
                    let language = tracks[trackIndex].language.rawValue
                    EchoLog.speech.warning("[\(language, privacy: .public)] recognition input queue is full; dropping oldest audio")
                }
            }
            tracks[trackIndex].hasFedAudio = true
        }
        return contiguous
    }

    private static func resolveSupportedLocale(for language: SpeechLanguage) async throws -> Locale {
        guard SpeechTranscriber.isAvailable else {
            throw PipelineError.speechUnavailable
        }
        guard let resolved = await SpeechTranscriber.supportedLocale(equivalentTo: language.locale) else {
            throw PipelineError.unsupportedLanguage(language.displayName)
        }
        return resolved
    }

    private static func makeTranscriber(
        locale: Locale,
        attributeOptions: Set<SpeechTranscriber.ResultAttributeOption>
    ) -> SpeechTranscriber {
        SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: attributeOptions
        )
    }

    private static func dictationText(_ text: AttributedString) -> String {
        // Dictation may prefix a caption with its inferred separator from the previous caption.
        String(text.characters.drop(while: { $0.isWhitespace || $0 == "，" || $0 == "," }))
    }

    private static func alignDictationTemporalComma(
        in text: AttributedString, drafts: [String]
    ) -> String? {
        guard drafts.count >= 2 else { return nil }
        let runs = Array(text.runs)
        for index in runs.indices.dropFirst(2).dropLast() {
            let comma = runs[index]
            let previous = runs[index - 1]
            let next = runs[index + 1]
            let separator = String(text[comma.range].characters)
            guard separator == "，" || separator == ",",
                  comma.audioTimeRange?.duration.seconds == 0,
                  let before = runs[index - 2].audioTimeRange,
                  let action = previous.audioTimeRange,
                  let marker = next.audioTimeRange,
                  before.duration.seconds > 0, action.duration.seconds > 0, marker.duration.seconds > 0,
                  action.start.seconds - before.end.seconds >= 0.06,
                  abs(marker.start.seconds - action.end.seconds) <= 0.03 else { continue }

            let tail = String(text[comma.range.upperBound...].characters)
            guard tail.hasPrefix("以后再") || tail.hasPrefix("之后再"), tail.count > 3 else { continue }
            let head = dictationText(AttributedString(text[..<previous.range.lowerBound]))
            let word = String(text[previous.range].characters)
            let joined = word + String(tail.prefix(4))
            guard !head.isEmpty,
                  drafts.filter({ $0.hasPrefix(head + joined) || $0.hasPrefix(head + separator + joined) }).count >= 2 else { continue }

            let clause = word + tail
            let tagger = NLTagger(tagSchemes: [.lexicalClass])
            tagger.string = clause
            tagger.setLanguage(.simplifiedChinese, range: clause.startIndex..<clause.endIndex)
            guard tagger.tag(at: clause.startIndex, unit: .word, scheme: .lexicalClass).0 == .verb else { continue }
            return head + separator + clause
        }
        return nil
    }

    private static func consumeResults(
        from results: any AsyncSequence<any TranscriptionResult, any Error>,
        trackLanguage: SpeechLanguage,
        arbiter: DualTrackArbiter?,
        onEvent: (@MainActor @Sendable (TranscriptEvent) -> Void)?,
        checkLanguage: (String, inout Int) -> Void
    ) async -> String? {
        var currentSegmentID = UUID()
        var emittedCurrentSegment = false
        var consecutiveMismatchCount = 0
        var lastVolatileText: String?
        var lastVolatileEnd: CMTime?
        var lastVolatileRange: CMTimeRange?
        var lastVolatileConfidence: Double?
        var dictationDrafts: [String] = []

        do {
            for try await result in results {
                if Task.isCancelled { break }
                let isDictation = result is DictationTranscriber.Result
                let rawText = isDictation ? dictationText(result.text) : String(result.text.characters)
                let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                let now = CFAbsoluteTimeGetCurrent()

                // Guard against a module advancing `resultsFinalizationTime` past an earlier
                // volatile range without re-emitting an explicit `isFinal == true` result.
                if let prevEnd = lastVolatileEnd,
                   !result.isFinal,
                   prevEnd.isNumeric,
                   result.resultsFinalizationTime.isNumeric,
                   result.range.start.isNumeric,
                   result.resultsFinalizationTime >= prevEnd,
                   result.range.start >= prevEnd {
                    if let arbiter {
                        let synth = LanguageArbiter.Candidate(
                            language: trackLanguage,
                            text: lastVolatileText ?? "",
                            confidence: lastVolatileConfidence,
                            isFinal: true,
                            range: lastVolatileRange ?? result.range,
                            receivedAt: now
                        )
                        await arbiter.process(synth, onEvent: onEvent)
                    } else {
                        let flushedText = LanguageArbiter.sanitizeASRText(lastVolatileText ?? "", language: trackLanguage)
                        if !flushedText.isEmpty || emittedCurrentSegment {
                            await onEvent?(TranscriptEvent(
                                segmentID: currentSegmentID,
                                text: flushedText,
                                isFinal: true,
                                language: trackLanguage,
                                audioRange: LanguageArbiter.audioSeconds(lastVolatileRange)
                            ))
                        }
                        currentSegmentID = UUID()
                        emittedCurrentSegment = false
                        dictationDrafts.removeAll(keepingCapacity: true)
                    }
                    lastVolatileText = nil
                    lastVolatileEnd = nil
                    lastVolatileRange = nil
                    lastVolatileConfidence = nil
                }

                if let arbiter {
                    let confidence = LanguageArbiter.extractMeanConfidence(from: result.text)
                    if result.isFinal {
                        let cand = LanguageArbiter.Candidate(
                            language: trackLanguage,
                            text: rawText,
                            confidence: confidence,
                            isFinal: true,
                            range: LanguageArbiter.spokenRange(in: result.text) ?? result.range,
                            receivedAt: now
                        )
                        await arbiter.process(cand, onEvent: onEvent)
                        lastVolatileText = nil
                        lastVolatileEnd = nil
                        lastVolatileRange = nil
                        lastVolatileConfidence = nil
                    } else {
                        if trimmed.isEmpty && lastVolatileText == nil {
                            continue
                        }
                        lastVolatileText = rawText
                        lastVolatileEnd = result.range.end
                        lastVolatileRange = result.range
                        lastVolatileConfidence = confidence

                        let cand = LanguageArbiter.Candidate(
                            language: trackLanguage,
                            text: rawText,
                            confidence: confidence,
                            isFinal: false,
                            range: result.range,
                            receivedAt: now
                        )
                        await arbiter.process(cand, onEvent: onEvent)
                    }
                } else {
                    let text = if isDictation && result.isFinal {
                        alignDictationTemporalComma(in: result.text, drafts: dictationDrafts) ?? rawText
                    } else {
                        rawText
                    }
                    let sanitized = LanguageArbiter.sanitizeASRText(text, language: trackLanguage)
                    if !sanitized.isEmpty {
                        checkLanguage(sanitized, &consecutiveMismatchCount)
                    }

                    if result.isFinal {
                        if !sanitized.isEmpty || emittedCurrentSegment {
                            await onEvent?(TranscriptEvent(
                                segmentID: currentSegmentID,
                                text: sanitized,
                                isFinal: true,
                                language: trackLanguage,
                                audioRange: LanguageArbiter.audioSeconds(
                                    LanguageArbiter.spokenRange(in: result.text) ?? result.range
                                )
                            ))
                        }
                        currentSegmentID = UUID()
                        emittedCurrentSegment = false
                        lastVolatileText = nil
                        lastVolatileEnd = nil
                        lastVolatileRange = nil
                        lastVolatileConfidence = nil
                        dictationDrafts.removeAll(keepingCapacity: true)
                    } else {
                        if isDictation, sanitized.contains("以后再") || sanitized.contains("之后再"),
                           !dictationDrafts.contains(sanitized) {
                            if dictationDrafts.count == 8 { dictationDrafts.removeFirst() }
                            dictationDrafts.append(sanitized)
                        }
                        if sanitized.isEmpty && lastVolatileText == nil {
                            continue
                        }
                        lastVolatileText = sanitized
                        lastVolatileEnd = result.range.end
                        lastVolatileRange = result.range
                        guard !sanitized.isEmpty else { continue }
                        emittedCurrentSegment = true
                        await onEvent?(TranscriptEvent(
                            segmentID: currentSegmentID,
                            text: sanitized,
                            isFinal: false,
                            language: trackLanguage,
                            audioRange: LanguageArbiter.audioSeconds(result.range)
                        ))
                    }
                }
            }
        } catch {
            return error.localizedDescription
        }
        return nil
    }

    private func handleTrackEnd(_ language: SpeechLanguage, generation: UInt64, error: String?) async {
        let track = state.withLock { s -> TrackRuntime? in
            guard s.generation == generation, s.lifecycle == .running else { return nil }
            return s.tracks.first { $0.language == language }
        }
        guard let track else { return }
        track.inputBuilder.finish()
        await track.analyzer.cancelAndFinishNow()

        let remaining = state.withLock { s -> Int? in
            guard s.generation == generation, s.lifecycle == .running else { return nil }
            s.tracks.removeAll { $0.language == language }
            s.converterSlots = s.converterSlots.compactMap { slot in
                let indices = s.tracks.indices.filter { s.tracks[$0].targetFormat == slot.targetFormat }
                guard !indices.isEmpty else { return nil }
                return FormatConverterSlot(
                    targetFormat: slot.targetFormat,
                    trackIndices: indices,
                    cachedInputFormat: slot.cachedInputFormat,
                    converter: slot.converter,
                    stagingBuffer: slot.stagingBuffer,
                    scratchConvertedBuffer: slot.scratchConvertedBuffer
                )
            }
            return s.tracks.count
        }
        guard let remaining else { return }
        let reason = error ?? L10n.tr("结果流意外结束")
        EchoLog.speech.error("(\(self.source.rawValue, privacy: .public))[\(language.rawValue, privacy: .public)] recognition ended: \(reason, privacy: .public)")
        if remaining == 0 {
            onFailure?(reason)
        } else {
            onError?(L10n.tr("「%@」语音识别已退回单模型模式：%@", language.displayName, reason))
        }
    }

    private func updateLanguageMismatchDetector(
        text: String,
        expected: SpeechLanguage,
        consecutiveCount: inout Int
    ) {
        let alreadySent = state.withLock { $0.didEmitLanguageMismatchHint }
        guard !alreadySent else { return }

        let profile = MultilingualScriptAnalyzer.analyze(text)
        let detected = LanguageArbiter.detectTextLanguage(text, fallback: expected)

        let mismatchLanguage: SpeechLanguage?
        if expected.isChinese {
            if profile.kanaCount >= 3 {
                mismatchLanguage = .japanese
            } else if profile.hangul >= 3 {
                mismatchLanguage = .korean
            } else if profile.latinLetters >= 18 && profile.hanIdeographs == 0 && detected == .english {
                mismatchLanguage = .english
            } else {
                mismatchLanguage = nil
            }
        } else if expected.isJapanese {
            if profile.hangul >= 3 && profile.cjkAndKanaCount == 0 {
                mismatchLanguage = .korean
            } else if profile.latinLetters >= 18 && profile.cjkAndKanaCount == 0
                        && LanguageArbiter.detectTextLanguage(text, fallback: .english) == .english {
                mismatchLanguage = .english
            } else {
                mismatchLanguage = nil
            }
        } else if expected.isKorean {
            if profile.kanaCount >= 3 && profile.hangul == 0 {
                mismatchLanguage = .japanese
            } else if profile.hanIdeographs >= 4 && profile.hangul == 0 {
                mismatchLanguage = .chinese
            } else if profile.latinLetters >= 18 && profile.hangul == 0
                        && LanguageArbiter.detectTextLanguage(text, fallback: .english) == .english {
                mismatchLanguage = .english
            } else {
                mismatchLanguage = nil
            }
        } else {
            if profile.kanaCount >= 2 {
                mismatchLanguage = .japanese
            } else if profile.hangul >= 3 {
                mismatchLanguage = .korean
            } else if profile.hanIdeographs >= 4 && detected == .chinese {
                mismatchLanguage = .chinese
            } else {
                mismatchLanguage = nil
            }
        }

        if let mismatchLanguage {
            consecutiveCount += 1
            guard consecutiveCount >= 2 else { return }
            let shouldFire = state.withLock { s -> Bool in
                guard !s.didEmitLanguageMismatchHint else { return false }
                s.didEmitLanguageMismatchHint = true
                return true
            }
            if shouldFire {
                EchoLog.speech.warning(
                    "(\(self.source.rawValue, privacy: .public)) fixed track \(expected.rawValue, privacy: .public) detected mismatch -> \(mismatchLanguage.rawValue, privacy: .public)"
                )
                onLanguageMismatchHint?(mismatchLanguage)
            }
        } else {
            let matchesExpected: Bool
            if expected.isChinese {
                matchesExpected = profile.hanIdeographs >= 1 && profile.kanaCount == 0
            } else if expected.isJapanese {
                matchesExpected = profile.cjkAndKanaCount >= 1
            } else if expected.isKorean {
                matchesExpected = profile.hangul >= 1
            } else {
                matchesExpected = profile.latinLetters >= 6 && profile.cjkAndKanaCount == 0 && profile.hangul == 0
            }
            if matchesExpected {
                consecutiveCount = 0
            }
        }
    }

    private static func appendPCMBuffer(_ source: AVAudioPCMBuffer, into destination: AVAudioPCMBuffer) -> Bool {
        let srcFrames = Int(source.frameLength)
        guard srcFrames > 0 else { return true }
        let dstOffset = Int(destination.frameLength)
        guard dstOffset + srcFrames <= Int(destination.frameCapacity),
              source.format == destination.format else {
            return false
        }

        let bytesPerFrame = Int(destination.format.streamDescription.pointee.mBytesPerFrame)
        guard bytesPerFrame > 0 else { return false }

        let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: source.audioBufferList))
        let dstList = UnsafeMutableAudioBufferListPointer(destination.mutableAudioBufferList)
        let count = min(srcList.count, dstList.count)
        let copyBytes = srcFrames * bytesPerFrame
        let dstByteOffset = dstOffset * bytesPerFrame
        let totalDstCapacity = Int(destination.frameCapacity) * bytesPerFrame

        for i in 0..<count {
            guard let srcData = srcList[i].mData,
                  let dstData = dstList[i].mData,
                  Int(srcList[i].mDataByteSize) >= copyBytes,
                  dstByteOffset + copyBytes <= totalDstCapacity else {
                return false
            }
            memcpy(dstData.advanced(by: dstByteOffset), srcData, copyBytes)
            dstList[i].mDataByteSize = UInt32(dstByteOffset + copyBytes)
        }
        destination.frameLength = AVAudioFrameCount(dstOffset + srcFrames)
        return true
    }

    private static func copyPCMBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
            return nil
        }
        copy.frameLength = source.frameLength
        let srcList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: source.audioBufferList))
        let dstList = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        let count = min(srcList.count, dstList.count)
        for i in 0..<count {
            let byteCount = Int(min(srcList[i].mDataByteSize, dstList[i].mDataByteSize))
            if byteCount > 0, let srcData = srcList[i].mData, let dstData = dstList[i].mData {
                memcpy(dstData, srcData, byteCount)
                dstList[i].mDataByteSize = UInt32(byteCount)
            }
        }
        return copy
    }

    private enum PipelineError: LocalizedError {
        case speechUnavailable
        case unsupportedLanguage(String)
        case modelNotInstalled(String)
        case noCompatibleAudioFormat(String)

        var errorDescription: String? {
            switch self {
            case .speechUnavailable:
                return L10n.tr("当前设备不支持设备端语音识别。")
            case .unsupportedLanguage(let name):
                return L10n.tr("当前设备不支持「%@」的设备端语音识别。", name)
            case .modelNotInstalled(let name):
                return L10n.tr("「%@」语音识别模型尚未安装，请先下载完成。", name)
            case .noCompatibleAudioFormat(let name):
                return L10n.tr("无法为「%@」获取兼容的语音识别音频格式，请检查模型是否已完整下载。", name)
            }
        }
    }
}
