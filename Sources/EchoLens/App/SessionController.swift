import AVFoundation
import CoreAudio
import Foundation
import os

/// Orchestrates capture → recognition → simultaneous translation → captions/transcript.
/// Owned by the app; UI calls `toggle()`, `cancelStart()`, `applySettingsChange()`,
/// `applyCaptureSettingsChange()`, `applyTranslationSettingsChange()`, `applyLiveTuning()`.
@MainActor
final class SessionController {
    static let shared = SessionController()

    private let state = AppState.shared
    private let log = TranscriptLog.shared
    private let diagnostics = PipelineDiagnostics.shared

    private struct AudioCounters {
        var micBuffers = 0
        var sysBuffers = 0
        var nextMicMeterUpdate: TimeInterval = 0
        var nextSystemMeterUpdate: TimeInterval = 0
    }
    private let audioCounters = OSAllocatedUnfairLock(initialState: AudioCounters())
    private var isDraining = false

    private let mic = MicCapture()
    private let tap = SystemAudioTap()
    private let captureQueue = DispatchQueue(label: "com.echolens.capture", qos: .userInitiated)
    private let echoGuard = EchoGuard()
    let routeMonitor = AudioRouteMonitor()

    private var pipelines: [AudioSource: TranscriptionPipeline] = [:]
    private var doubaoPipelines: [AudioSource: DoubaoInterpretation] = [:]
    private let appleTranslator = AppleTranslator()
    private let overlapAppleTranslator = AppleTranslator()
    private var speakerDiarization: SpeakerDiarization?
    private var overlapSeparation: OverlapSeparation?
    private var overlapWork: (id: UUID, task: Task<Void, Never>)?
    private var activeOverlap: OverlapSeparation.Segment?
    private var pendingOverlap: [OverlapSeparation.Segment] = []
    private var overlapArchiveOnly = false
    private var reportedOverlapGaps: Set<UUID> = []
    private var reportedOverlapGapOrder: [UUID] = []
    private var labelSpeakersInSession = false
    private struct OverlapEvidence {
        let id: UUID
        let line: OverlapCaptionDeduplication.Line
        let startedAt: Date
    }
    private var overlapOriginals: [AudioSource: [OverlapEvidence]] = [:]
    private var overlapSupplements: [AudioSource: [OverlapEvidence]] = [:]
    private var speakerModelReady = false
    private var speakerTimelines: [AudioSource: SpeakerTimeline] = [:]
    private var speakerIdentities: [AudioSource: [Int: CaptionSpeaker]] = [:]
    private var nextSpeakerOrdinal = 1
    private struct PendingSpeaker {
        let id: UUID
        let range: Range<Double>
    }
    private var pendingSpeakers: [AudioSource: [PendingSpeaker]] = [:]

    private var activeEngine: TranslationEngine { state.sessionTranslationEngine ?? state.translationEngine }

    // MARK: Concurrency & lifecycle tracking

    private var sessionEpoch: UInt64 = 0
    private var captureEpochs: [AudioSource: UInt64] = [:]
    private var startTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var settingsRestartTask: Task<Void, Never>?
    private var appleWarmupTask: Task<Void, Never>?
    private var sourceRecoveries: [AudioSource: (id: UUID, task: Task<Void, Never>)] = [:]
    private var pauseTransition: Task<Void, Never>?
    private var translationPackObserver: NSObjectProtocol?

    // MARK: Translation state

    private struct PairKey: Hashable {
        let from: SpeechLanguage
        let to: SpeechLanguage
    }

    private final class TailRequest {
        let text: String
        let pair: PairKey
        let translatorID: ObjectIdentifier
        let context: [TranslationContextLine]
        let options: TranslationOptions
        var clauseIndex: Int?

        init(
            text: String, caption: Caption, translator: Translator,
            context: [TranslationContextLine], options: TranslationOptions
        ) {
            self.text = text
            self.pair = PairKey(from: caption.sourceLanguage, to: caption.targetLanguage)
            self.translatorID = ObjectIdentifier(translator)
            self.context = context
            self.options = options
        }

        func canPromote(to clause: TailRequest) -> Bool {
            pair == clause.pair && translatorID == clause.translatorID
                && context == clause.context && options == clause.options
                && PreviewTiming.matchesCommittedClause(clause.text, preview: text)
        }
    }

    private final class SegmentTranslationState {
        var tracker: ClauseTracker
        var clauseTranslations: [Int: String] = [:]
        var committed: [String] = []
        var displayedTail: (request: TailRequest, translation: String, finished: Bool)?
        var clauseTasks: [Int: Task<Void, Never>] = [:]
        var tailRequest: TailRequest?
        var tailTask: Task<Void, Never>?
        var tailTimer: Task<Void, Never>?
        var tailDeadline: ContinuousClock.Instant?
        var pendingCaption: Caption?
        var tailTiming = PreviewTiming()
        var streamingClauses: Set<Int> = []
        var lastEngineID: String = "apple"

        init(segmentID: UUID, language: SpeechLanguage) {
            self.tracker = ClauseTracker(segmentID: segmentID, language: language)
        }

        var isStreaming: Bool {
            !streamingClauses.isEmpty || (displayedTail?.finished == false && displayedTail?.request === tailRequest)
        }

        func cancelAll() {
            for t in clauseTasks.values { t.cancel() }
            clauseTasks.removeAll()
            streamingClauses.removeAll()
            clearTail()
        }

        func clearTail() {
            tailTask?.cancel()
            tailTask = nil
            tailRequest = nil
            tailTimer?.cancel()
            tailTimer = nil
            tailDeadline = nil
            pendingCaption = nil
            tailTiming = PreviewTiming()
            displayedTail = nil
        }

        func promoteTail(matching clause: TailRequest, at index: Int) -> Bool {
            if let displayedTail, displayedTail.finished, !displayedTail.translation.isEmpty,
               displayedTail.request.canPromote(to: clause) {
                clauseTranslations[index] = displayedTail.translation
                return true
            }
            guard let tailRequest, let tailTask, tailRequest.canPromote(to: clause) else { return false }
            tailRequest.clauseIndex = index
            clauseTasks[index] = tailTask
            self.tailTask = nil
            if let displayedTail, displayedTail.request === tailRequest {
                clauseTranslations[index] = displayedTail.translation
                streamingClauses.insert(index)
            }
            return true
        }

        func resetForRevision() {
            cancelAll()
            clauseTranslations.removeAll()
            committed.removeAll()
        }
    }

    private var appleAvailability: [PairKey: AppleTranslator.PairStatus] = [:]
    private var segmentStates: [AudioSource: SegmentTranslationState] = [:]
    private var finalTasks: [UInt64: PendingTranslation] = [:]
    private struct PendingTranslation {
        let captionID: UUID
        let task: Task<Void, Never>
        var draftBeforeStreaming: Caption?
        var acceptsPartials = true
    }

    private final class PrefetchedFinal {
        let id: UUID
        let input: FinalTranslationInput
        let translator: CloudTranslator
        var task: Task<String, Error>?
        var startedAt: ContinuousClock.Instant?
        var completed: (text: String, at: ContinuousClock.Instant)?
        var failed = false
        var latestPartial: String?
        var onPartial: (@MainActor (String) -> Void)?

        init(id: UUID, input: FinalTranslationInput, translator: CloudTranslator) {
            self.id = id
            self.input = input
            self.translator = translator
        }
    }
    private var prefetchedFinals: [AudioSource: PrefetchedFinal] = [:]
    private var prefetchedSegmentIDs: [AudioSource: UUID] = [:]
    private var quietFinalDrafts: [AudioSource: (caption: Caption, unchangedSince: ContinuousClock.Instant, revisingPunctuation: Bool)] = [:]
    private var finalPrefetchTiming: [AudioSource: FinalPrefetchTiming] = [:]

    /// Monotonic request counter; results apply only if `seq >= appliedSeq[id]` (same seq allows streaming updates).
    private var requestSeq: UInt64 = 0
    private var appliedSeq: [UUID: UInt64] = [:]
    private var completedTranslations: [UUID: String] = [:]
    private var cloudTranslator: CloudTranslator?
    private struct CloudSettings: Equatable {
        let engine: TranslationEngine
        let config: CloudEngineConfig
        let keyRevision: Int
    }
    private var cloudSettings: CloudSettings?
    private var cloudContextExcludedIDs: Set<UUID> = []
    private var lastTranslationError: String?
    private var lastDiagnosticsLevelUpdate: [AudioSource: ContinuousClock.Instant] = [:]

    private init() {}

    // MARK: Lifecycle

    private var statusToastTask: Task<Void, Never>?

    private func showTransientStatus(_ message: String, seconds: Double = 3.5) {
        statusToastTask?.cancel()
        state.statusMessage = message
        statusToastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard let self, !Task.isCancelled, self.state.statusMessage == message else { return }
            self.state.statusMessage = nil
        }
    }

    func bootstrap() {
        routeMonitor.onChange = { [weak self] route, hfp in
            guard let self else { return }
            let before = self.state.effectiveRoute
            let beforeDevice = self.state.currentRoute.deviceName
            let beforeHFP = self.state.inputIsBluetoothHFP
            self.state.currentRoute = route
            self.state.inputIsBluetoothHFP = hfp

            if self.state.isRunning && self.state.routeMode == .auto && before != self.state.effectiveRoute {
                let modeMsg: String
                if self.state.effectiveRoute == .headphones {
                    modeMsg = L10n.tr("已自动切换至耳机模式（%@）", route.deviceName)
                } else if self.state.outputIsMuted || self.state.muteSystemOutputWhileRunning {
                    modeMsg = L10n.tr("已自动切换至外放模式（%@ · 已静音免回声抑制）", route.deviceName)
                } else {
                    modeMsg = L10n.tr("已自动切换至外放模式（%@ · 已开启回声抑制）", route.deviceName)
                }
                self.showTransientStatus(modeMsg)
            }

            guard self.state.isRunning else { return }
            self.log.updateRoute(self.state.effectiveRoute.displayName)
            // Restart capture when the processing mode flips (VPIO on/off), or when the
            // speaker device changes so the echo canceller re-syncs to the new output.
            let defaultInputChangedProfile = self.state.micDeviceUID == nil && beforeHFP != hfp
            let speakerSetupChanged = self.state.effectiveRoute == .speakers
                && (beforeDevice != route.deviceName || defaultInputChangedProfile)
            if before != self.state.effectiveRoute || speakerSetupChanged {
                self.scheduleCaptureRestart()
            }
        }
        routeMonitor.onMuteChange = { [weak self] muted in
            guard let self else { return }
            let beforeSuppress = self.state.shouldSuppressEcho
            self.state.outputIsMuted = muted
            let afterSuppress = self.state.shouldSuppressEcho
            // Live-toggle EchoGuard immediately with zero audio interruption!
            self.updateEchoGuard()
            if !self.echoGuard.enabled {
                self.state.micGated = false
            }
            if self.state.isRunning && self.state.effectiveRoute == .speakers && beforeSuppress != afterSuppress {
                self.showTransientStatus(
                    muted ? L10n.tr("系统输出已静音，已自动关闭回声抑制") : L10n.tr("系统输出已恢复，已重新开启回声抑制")
                )
            }
        }
        routeMonitor.start()

        mic.onError = { [weak self] msg in Task { @MainActor in self?.handleCaptureError(msg, source: .microphone) } }
        tap.onError = { [weak self] msg in Task { @MainActor in self?.handleCaptureError(msg, source: .system) } }
        tap.onSilenceWarning = { [weak self] warning in
            Task { @MainActor [weak self] in
                guard let self, self.state.isRunning, !self.state.isCapturePaused, self.tap.isRunning else { return }
                self.diagnostics.tapSilentWarning = warning
                if let warning {
                    self.diagnostics.appendNote(L10n.tr("静音警告：%@", warning))
                    EchoLog.session.warning("System tap silence warning: \(warning, privacy: .private)")
                } else {
                    self.diagnostics.appendNote(L10n.tr("系统音频流已恢复"))
                }
            }
        }
        tap.onDiagnosticsUpdate = { [weak self] apps, format in
            Task { @MainActor [weak self] in
                guard let self, self.state.isRunning, !self.state.isCapturePaused, self.tap.isRunning else { return }
                if self.diagnostics.activeOutputApps != apps {
                    self.diagnostics.activeOutputApps = apps
                }
                if self.diagnostics.tapFormatSummary != format {
                    self.diagnostics.tapFormatSummary = format
                }
            }
        }
        echoGuard.onGateChange = { [weak self] gated in
            Task { @MainActor in
                guard let self, self.state.isRunning else { return }
                self.state.micGated = gated && self.echoGuard.enabled
            }
        }

        translationPackObserver = NotificationCenter.default.addObserver(
            forName: .echoLensTranslationStatusChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.refreshAppleAvailability()
            }
        }
        Task { await refreshAppleAvailability() }
    }

    func toggle() {
        settingsRestartTask?.cancel()
        settingsRestartTask = nil
        guard !state.isStopping else { return }
        if state.isStarting {
            cancelStart()
            return
        }
        Task {
            if state.isRunning { await stop() } else { await start() }
        }
    }

    /// Cancel an in-flight startup / speech-asset download.
    func cancelStart() {
        guard state.isStarting else { return }
        startTask?.cancel()
        appleWarmupTask?.cancel()
        state.statusMessage = nil
    }

    func start() async {
        guard !state.isRunning, !state.isStarting, !state.isStopping else { return }
        guard !state.isCheckingAudio else {
            state.statusMessage = L10n.tr("请结束会前自检后开始翻译。")
            return
        }
        guard state.micEnabled || state.systemEnabled else {
            state.statusMessage = L10n.tr("请至少开启一路音频（麦克风或系统音频）")
            return
        }

        state.isStarting = true
        state.sessionTranslationEngine = state.translationEngine
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performStart()
        }
        startTask = task
        await task.value
        if startTask == task {
            startTask = nil
            if !state.isRunning {
                state.sessionTranslationEngine = nil
                appleWarmupTask?.cancel()
            }
        }
    }

    private func performStart() async {
        state.statusMessage = nil
        state.audioSourceIssues.removeAll()
        state.isCapturePaused = false
        defer {
            state.isStarting = false
            if !state.isRunning { clearSpeakerDiarization() }
        }
        guard !Task.isCancelled else { return }
        sessionEpoch &+= 1
        let epoch = sessionEpoch
        var selections = Dictionary(uniqueKeysWithValues: AudioSource.allCases.filter(state.isEnabled).map {
            ($0, state.languageSelection(for: $0))
        })
        let doubaoKey: String?
        var doubaoFallbackNotice: String?
        if activeEngine.usesLiveAudio {
            let allSupportedByDoubao = selections.allSatisfy { source, selection in
                LanguageCapabilities.doubaoSupports(
                    source: selection,
                    target: state.targetLanguageSelection(for: source)
                )
            }
            if allSupportedByDoubao {
                let engine = TranslationEngine.doubao
                guard let key = KeychainStore.apiKey(for: engine, baseURL: engine.defaultBaseURL)?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                    state.statusMessage = TranslatorError.missingAPIKey(engine.displayName).errorDescription
                    return
                }
                doubaoKey = key
            } else {
                // Seamlessly fall back to On-Device SpeechAnalyzer + configured Cloud AI / Apple translation
                // rather than failing or sending unsupported non-zh/en codes to DoubaoWire.
                let fallbackEngine = LanguageCapabilities.preferredMultilingualEngine(in: state)
                state.sessionTranslationEngine = fallbackEngine
                doubaoKey = nil
                doubaoFallbackNotice = L10n.tr("豆包同传仅支持中英互译，本次会话已自动使用端侧识别 + %@", fallbackEngine.displayName)
            }
        } else {
            doubaoKey = nil
        }

        if selections[.microphone] != nil {
            let granted = await Permissions.requestMicrophone()
            if Task.isCancelled { return }
            if !granted {
                let issue = AudioSourceIssue.microphoneAccess(Permissions.microphoneStatus)
                state.audioSourceIssues[.microphone] = issue
                selections[.microphone] = nil
                if selections.isEmpty {
                    state.statusMessage = issue.message
                    return
                }
            }
        }

        var awaitingApp = false
        var readySelections = selections
        if selections[.system] != nil, let bundleID = state.systemAudioAppBundleID {
            do {
                _ = try SystemAudioTap.requireScopedProcessIDs(for: bundleID)
            } catch let issue as SystemAudioTap.ScopeError {
                awaitingApp = true
                readySelections[.system] = nil
                state.audioSourceIssues[.system] = .failure(issue.localizedDescription)
            } catch {
                // Capture startup reports audio failures per source.
            }
        }
        prepareSpeakerDiarization(epoch: epoch)
        if let doubaoKey, !readySelections.isEmpty {
            do {
                try await startDoubaoPipelines(selections: readySelections, apiKey: doubaoKey, epoch: epoch)
            } catch CaptureUnavailable.pipelines where awaitingApp {
                // The scoped source can still start independently of the other source.
            } catch {
                await teardownPipelines()
                if !Task.isCancelled {
                    state.statusMessage = AudioSource.allCases.compactMap { state.audioSourceIssues[$0]?.message }.first
                        ?? L10n.tr("豆包同传启动失败，请检查网络和接口配置。")
                }
                return
            }
        } else if !readySelections.isEmpty,
                  !(await startLocalPipelines(selections: readySelections, epoch: epoch)), !awaitingApp {
            return
        }

        if Task.isCancelled {
            await teardownPipelines()
            state.statusMessage = nil
            return
        }

        await routeMonitor.refresh()
        audioCounters.withLock { $0 = AudioCounters() }
        do {
            try Task.checkCancellation()
            let capture = await startAvailableCapture()
            try Task.checkCancellation()
            guard capture.running || capture.waitingForApp || awaitingApp else {
                await stopCapture()
                await teardownPipelines()
                state.statusMessage = AudioSource.allCases.compactMap { state.audioSourceIssues[$0]?.message }.first
                    ?? L10n.tr("音频采集启动失败，请检查音源。")
                return
            }
        } catch is CancellationError {
            await stopCapture()
            await teardownPipelines()
            state.statusMessage = nil
            return
        } catch {
            await stopCapture()
            await teardownPipelines()
            state.statusMessage = Task.isCancelled ? nil : L10n.tr("音频采集启动失败：%@", error.localizedDescription)
            return
        }

        isDraining = false
        resetTranslationState()
        cloudSettings = nil
        refreshCloudTranslator()
        cloudContextExcludedIDs.removeAll()
        diagnostics.resetSessionCounters()
        let microphoneLanguage = state.languageSelection(for: .microphone).rawValue
        let systemLanguage = state.languageSelection(for: .system).rawValue
        diagnostics.appendNote(L10n.tr("会话开始 · mic=%@ sys=%@ engine=%@", microphoneLanguage, systemLanguage, currentEngineDescription()))
        EchoLog.session.info("Session started (mic=\(microphoneLanguage, privacy: .public), sys=\(systemLanguage, privacy: .public), route=\(self.state.effectiveRoute.rawValue, privacy: .public), muted=\(self.state.outputIsMuted))")
        state.captions.clear()
        state.statusMessage = nil
        lastTranslationError = nil
        if state.saveTranscripts { beginTranscript() }
        state.isRunning = true
        if let doubaoFallbackNotice {
            diagnostics.appendNote(doubaoFallbackNotice)
            showTransientStatus(doubaoFallbackNotice, seconds: 6.0)
        }
        for source in AudioSource.allCases {
            if let message = state.audioSourceIssues[source]?.message {
                diagnostics.appendNote(message)
                log.recordInterruption(source: source, message: message)
            }
        }
        for source in selections.keys {
            if case .failure = state.audioSourceIssues[source] { scheduleSourceRecovery(source) }
        }
    }

    private func startLocalPipelines(selections: [AudioSource: LanguageSelection], epoch: UInt64) async -> Bool {
        let languages = Set(selections.values.flatMap(\.requiredAssets))
        appleWarmupTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.refreshAppleAvailability()
            await self.warmAppleTranslations(for: languages)
        }
        for source in AudioSource.allCases {
            guard let selection = selections[source], !Task.isCancelled else { continue }
            do {
                try await startLocalPipeline(source, selection: selection, epoch: epoch)
            } catch {
                guard !Task.isCancelled else { break }
                state.audioSourceIssues[source] = .failure(L10n.tr("%@语音识别无法启动。请检查语音模型后重试。", source.displayName))
                EchoLog.session.error("Speech recognition startup failed for \(source.rawValue, privacy: .public): \(error.localizedDescription, privacy: .private)")
            }
        }
        if Task.isCancelled {
            await teardownPipelines()
            state.statusMessage = nil
            return false
        }
        if pipelines.isEmpty {
            state.statusMessage = AudioSource.allCases.compactMap { state.audioSourceIssues[$0]?.message }.first
            return false
        }
        state.statusMessage = nil
        return true
    }

    private func startLocalPipeline(_ source: AudioSource, selection: LanguageSelection, epoch: UInt64) async throws {
        let required = selection.concrete ?? selection.bilingualPair?.primary ?? .chinese
        let optional: [SpeechLanguage] = selection.bilingualPair.map { [$0.secondary] } ?? []
        try await TranscriptionPipeline.ensureAssets(for: [required], optional: optional) { [weak self] p in
            guard let self, self.state.isStarting, self.sessionEpoch == epoch,
                  self.startTask?.isCancelled != true else { return }
            self.state.statusMessage = p < 1 ? L10n.tr("正在下载语音模型… %@%%", "\(Int(p * 100))") : nil
        }
        try Task.checkCancellation()
        let diarization = speakerDiarization
        let audioOffset = diarization?.audioEnd(for: source) ?? 0
        let pipeline = TranscriptionPipeline(
            source: source, selection: selection,
            speakerAudio: diarization.map { stream in { stream.append($0, from: source) } }
        )
        pipeline.onEvent = { [weak self, weak pipeline] event in
            guard let self, self.sessionEpoch == epoch,
                  self.isDraining || pipeline.map({ self.pipelines[source] === $0 }) == true else { return }
            let range = event.isFinal && self.speakerDiarization != nil && pipeline?.speakerTimingIsValid == true
                ? event.audioRange : nil
            self.handle(event, from: source, audioRange: range, audioOffset: audioOffset)
        }
        pipeline.onCoverageIssue = { [weak self] issue in
            guard let self, self.sessionEpoch == epoch, self.state.isRunning || self.isDraining else { return }
            let message = switch issue {
            case .inputLost: L10n.tr("转写未收到完整音频，此处记录待核对")
            case .finalizationFailed: L10n.tr("录音结束时仍有语音未确认转写，此处记录待核对")
            }
            self.log.recordInterruption(source: source, message: message)
            self.diagnostics.appendNote("\(source.displayName) · \(message)")
            self.showTransientStatus("\(source.displayName)\(message)", seconds: 8)
        }
        pipeline.onError = { [weak self, weak pipeline] message in
            Task { @MainActor in
                guard let self, let pipeline, self.pipelines[source] === pipeline,
                      self.sessionEpoch == epoch, self.state.isRunning else { return }
                self.state.statusMessage = message
            }
        }
        pipeline.onFailure = { [weak self, weak pipeline] _ in
            Task { @MainActor in
                guard let self else { return }
                if let start = self.startTask { await start.value }
                guard let pipeline, self.pipelines[source] === pipeline, self.sessionEpoch == epoch else { return }
                await self.handlePipelineFailure(source)
            }
        }
        pipeline.onLanguageMismatchHint = { [weak self, weak pipeline] detected in
            Task { @MainActor in
                guard let self, let pipeline, self.pipelines[source] === pipeline,
                      self.sessionEpoch == epoch, self.state.isRunning else { return }
                let tip = L10n.tr("检测到%@可能是%@，建议将源语言切换为「%@」", source.displayName, detected.displayName, detected.displayName)
                self.diagnostics.appendNote(tip)
                self.showTransientStatus(tip, seconds: 8.0)
            }
        }
        try await pipeline.start()
        if Task.isCancelled {
            await pipeline.stop()
            throw CancellationError()
        }
        pipelines[source] = pipeline
    }

    private func startDoubaoPipelines(selections: [AudioSource: LanguageSelection], apiKey: String, epoch: UInt64) async throws {
        await withTaskGroup(of: Void.self) { group in
            for (source, selection) in selections {
                group.addTask { @MainActor in
                    do {
                        try await self.startDoubaoPipeline(source, selection: selection, apiKey: apiKey, epoch: epoch)
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.state.audioSourceIssues[source] = .failure(L10n.tr("%@无法连接豆包同传。请检查网络或接口配置后重试。", source.displayName))
                    }
                }
            }
        }
        try Task.checkCancellation()
        if doubaoPipelines.isEmpty { throw CaptureUnavailable.pipelines }
    }

    private func startDoubaoPipeline(_ source: AudioSource, selection: LanguageSelection, apiKey: String, epoch: UInt64) async throws {
        let diarization = speakerDiarization
        let audioOffset = diarization?.audioEnd(for: source) ?? 0
        let pipeline = DoubaoInterpretation(
            selection: selection, apiKey: apiKey,
            speakerAudio: diarization.map { stream in { stream.append($0, from: source) } }
        )
        pipeline.onCaption = { [weak self, weak pipeline] update in
            guard let self, self.sessionEpoch == epoch,
                  self.isDraining || pipeline.map({ self.doubaoPipelines[source] === $0 }) == true else { return }
            let range = update.isFinal && self.speakerDiarization != nil && pipeline?.speakerTimingIsValid == true
                ? update.audioRange : nil
            self.handleDoubao(update, from: source, audioRange: range, audioOffset: audioOffset)
        }
        pipeline.onFailure = { [weak self, weak pipeline] _ in
            Task { @MainActor in
                guard let self else { return }
                if let start = self.startTask { await start.value }
                guard let pipeline, self.doubaoPipelines[source] === pipeline, self.sessionEpoch == epoch else { return }
                await self.handlePipelineFailure(source)
            }
        }
        try await pipeline.start()
        if Task.isCancelled {
            pipeline.cancel()
            throw CancellationError()
        }
        doubaoPipelines[source] = pipeline
    }

    func stop() async {
        settingsRestartTask?.cancel()
        settingsRestartTask = nil
        await stopSession()
    }

    private func stopSession() async {
        if let stopTask {
            await stopTask.value
            return
        }
        guard state.isStarting || state.isRunning else { return }
        state.isStopping = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performStop()
            self.stopTask = nil
            self.state.isStopping = false
        }
        stopTask = task
        await task.value
    }

    private func performStop() async {
        if state.isStarting {
            cancelStart()
            if let t = startTask { await t.value }
        }
        guard state.isRunning else { return }
        cancelSourceRecoveries()
        if let pauseTransition { await pauseTransition.value }
        state.isCapturePaused = false
        appleWarmupTask?.cancel()
        appleWarmupTask = nil
        state.isRunning = false
        state.audioSourceIssues.removeAll()
        isDraining = true
        overlapArchiveOnly = log.current != nil
        if !overlapArchiveOnly { stopOverlapSeparation() }
        await stopCapture()
        // Flush trailing speech results while `sessionEpoch` is still active so finalized
        // utterances trigger final translation instead of being dropped with `translation: nil`.
        await teardownPipelines()
        for caption in state.captions.items where !caption.isFinal { preserveUnconfirmed(caption) }
        if overlapSeparation != nil || (speakerModelReady && !pendingSpeakers.isEmpty) {
            speakerDiarization?.finish()
        } else {
            speakerDiarization?.cancel()
            speakerModelReady = false
        }
        // Wait briefly for in-flight final translations to land before closing the transcript file.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2.5))
        while !finalTasks.isEmpty, clock.now < deadline {
            if (try? await clock.sleep(for: .milliseconds(40))) == nil {
                break
            }
        }
        if let separation = overlapSeparation {
            // Keep the archive open briefly for audio already captured. This does not hold the live path.
            let overlapDeadline = clock.now.advanced(by: .seconds(4))
            while (overlapSeparation != nil && !separation.isFinished) || overlapWork != nil {
                if clock.now >= overlapDeadline { break }
                if (try? await clock.sleep(for: .milliseconds(40))) == nil { break }
            }
            stopOverlapSeparation()
        }
        for source in AudioSource.allCases { resolveArchivedSpeakers(from: source, finishing: true) }
        clearSpeakerDiarization()
        overlapArchiveOnly = false
        isDraining = false
        sessionEpoch &+= 1
        resetTranslationState()
        Task { @MainActor [weak self, appleTranslator, overlapAppleTranslator] in
            guard self == nil || (!self!.state.isRunning && !self!.state.isStarting) else { return }
            await appleTranslator.resetSessions()
            await overlapAppleTranslator.resetSessions()
        }
        state.captions.removeVolatile()
        log.endSession()
        diagnostics.tapSilentWarning = nil
        diagnostics.activeOutputApps = []
        diagnostics.tapFormatSummary = L10n.tr("未启动")
        diagnostics.appendNote(L10n.tr("会话已停止"))
        EchoLog.session.info("Session stopped")
        state.micLevel = 0
        state.systemLevel = 0
        state.micGated = false
        state.sessionTranslationEngine = nil
    }

    /// Call after changing languages or enabled audio sources while running.
    /// Debounced so multi-field changes (e.g. `swapLanguages()`) trigger only one restart.
    func applySettingsChange() {
        for source in AudioSource.allCases where !state.isEnabled(source) {
            if let issue = state.audioSourceIssues.removeValue(forKey: source), state.statusMessage == issue.message {
                state.statusMessage = nil
            }
            doubaoPipelines.removeValue(forKey: source)?.cancel()
            if state.needsRestartForTranslationEngine {
                cancelSourceRecovery(source)
                let local = pipelines.removeValue(forKey: source)
                clearInterruptedPreview(from: source)
                Task { @MainActor in
                    await stopCapture(source)
                    await local?.stop()
                }
            }
        }
        guard !state.needsRestartForTranslationEngine else { return }
        guard state.isRunning || state.isStarting || (state.isStopping && settingsRestartTask != nil) else { return }
        let audioMode = activeEngine.usesLiveAudio
        settingsRestartTask?.cancel()
        settingsRestartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled, !self.state.needsRestartForTranslationEngine else { return }
            await self.stopSession()
            guard !Task.isCancelled, self.state.translationEngine.usesLiveAudio == audioMode else { return }
            await self.start()
            if !Task.isCancelled { self.settingsRestartTask = nil }
        }
    }

    /// Call after changing `micDeviceUID` or `routeMode`: restarts capture only,
    /// preserving active recognition pipelines, captions, and the transcript session.
    func applyCaptureSettingsChange(for source: AudioSource? = nil) {
        guard state.isRunning else { return }
        log.updateRoute(state.effectiveRoute.displayName)
        scheduleCaptureRestart(for: source)
    }

    /// Text engines switch live. Audio engines take effect at the next explicit start.
    func applyTranslationSettingsChange() {
        if state.needsRestartForTranslationEngine {
            settingsRestartTask?.cancel()
            settingsRestartTask = nil
            showTransientStatus(L10n.tr("停止并重新开始后切换翻译引擎。"))
            return
        }
        if state.sessionTranslationEngine != nil {
            state.sessionTranslationEngine = state.translationEngine
        }
        if refreshCloudTranslator() {
            cloudContextExcludedIDs = Set(state.captions.items.map(\.id))
            resetTranslationState()
        } else {
            resetPreviewState()
        }
        guard state.isRunning else { return }
        log.updateEngine(currentEngineDescription())
    }

    func applyTranscriptSettingsChange() {
        if state.saveTranscripts {
            if state.isRunning, log.current == nil { beginTranscript() }
        } else {
            log.endSession()
        }
    }

    /// Settings that can be applied live without interrupting audio (echo suppression, speech AGC).
    func applyLiveTuning() {
        echoGuard.sensitivity = Float(state.echoSuppression)
        mic.autoGainEnabled = state.autoGainControl
        tap.autoGainEnabled = state.autoGainControl
    }

    // MARK: Availability cache

    private func configuredApplePairs() -> Set<PairKey> {
        Set(AudioSource.allCases.filter(state.isEnabled).flatMap { source in
            state.languageSelection(for: source).requiredAssets.compactMap { from in
                let to = state.targetLanguage(for: source, recognizedAs: from)
                return from.matchesTranslationLanguage(to) ? nil : PairKey(from: from, to: to)
            }
        })
    }

    private func refreshAppleAvailability() async {
        for pair in configuredApplePairs() {
            appleAvailability[pair] = await AppleTranslator.status(from: pair.from, to: pair.to)
        }
    }

    private func isAppleAvailable(from: SpeechLanguage, to: SpeechLanguage) -> Bool {
        appleAvailability[PairKey(from: from, to: to)] == .installed
    }

    private func warmAppleTranslations(for languages: Set<SpeechLanguage>) async {
        for pair in configuredApplePairs() where languages.contains(pair.from) {
            guard !Task.isCancelled else { return }
            guard isAppleAvailable(from: pair.from, to: pair.to) else { continue }
            let sample: String
            switch pair.from.languageCode {
            case "zh": sample = "你好。"
            case "en": sample = "Hello."
            case "ja": sample = "こんにちは。"
            case "ko": sample = "안녕하세요."
            case "fr": sample = "Bonjour."
            case "de": sample = "Hallo."
            case "es": sample = "Hola."
            default: continue
            }
            _ = try? await appleTranslator.translate(sample, from: pair.from, to: pair.to, context: [])
        }
    }

    private func markAppleUnavailableIfNeeded(_ error: Error, from: SpeechLanguage, to: SpeechLanguage) {
        if case TranslatorError.languageNotInstalled = error {
            appleAvailability[PairKey(from: from, to: to)] = .downloadable
        }
    }

    // MARK: Capture & recovery

    private enum CaptureUnavailable: Error {
        case pipelines
    }

    func refreshMicrophoneAccess() {
        let status = Permissions.microphoneStatus
        if case .microphoneAccess(let previous) = state.audioSourceIssues[.microphone] {
            guard previous != status else { return }
            if state.statusMessage == state.audioSourceIssues[.microphone]?.message { state.statusMessage = nil }
            if status == .authorized {
                state.audioSourceIssues[.microphone] = state.isRunning ? .failure(L10n.tr("麦克风已授权，请重试采集。")) : nil
            } else {
                state.audioSourceIssues[.microphone] = .microphoneAccess(status)
            }
        } else if status != .authorized, state.micEnabled, state.isRunning, !state.isStopping {
            cancelSourceRecovery(.microphone)
            reportSourceInterruption(.microphone, .microphoneAccess(status))
            Task { await stopCapture(.microphone) }
        }
    }

    private func handleCaptureError(_ message: String, source: AudioSource) {
        guard state.isRunning, !state.isCapturePaused, !state.isStopping else { return }
        if source == .microphone, Permissions.microphoneStatus != .authorized {
            refreshMicrophoneAccess()
            return
        }
        let capturing = source == .microphone ? mic.isRunning : tap.isRunning
        guard !capturing else {
            state.statusMessage = message
            return
        }
        guard sourceRecoveries[source] == nil else { return }
        if source == .microphone, state.micDeviceUID != nil {
            state.micDeviceUID = nil
            reportSourceInterruption(source, .failure(L10n.tr("所选麦克风已断开，正在使用系统默认输入恢复。")))
        } else {
            reportSourceInterruption(source, .failure(L10n.tr("%@采集中断，正在恢复。", source.displayName)))
        }
        scheduleSourceRecovery(source)
    }

    private func handlePipelineFailure(_ source: AudioSource) async {
        guard state.isRunning, !state.isCapturePaused, !state.isStopping else { return }
        let epoch = sessionEpoch
        cancelSourceRecovery(source)
        let local = pipelines[source]
        let doubao = doubaoPipelines[source]
        reportSourceInterruption(source, .failure(L10n.tr("%@识别中断，正在恢复。", source.displayName)))
        await stopCapture(source)
        await local?.stop()
        await doubao?.stop()
        if let local, pipelines[source] === local { pipelines.removeValue(forKey: source) }
        if let doubao, doubaoPipelines[source] === doubao { doubaoPipelines.removeValue(forKey: source) }
        guard sessionEpoch == epoch, state.isRunning, !state.isCapturePaused, !state.isStopping else { return }
        clearInterruptedPreview(from: source)
        scheduleSourceRecovery(source)
    }

    private func clearInterruptedPreview(from source: AudioSource) {
        if let segment = segmentStates.removeValue(forKey: source) {
            segment.cancelAll()
            let id = segment.tracker.segmentID
            invalidatePreview(for: id)
        }
        for caption in state.captions.items where caption.source == source && !caption.isFinal {
            preserveUnconfirmed(caption)
            state.captions.remove(id: caption.id)
        }
        prefetchedFinals.removeValue(forKey: source)?.task?.cancel()
        prefetchedSegmentIDs[source] = nil
        quietFinalDrafts[source] = nil
    }

    private func preserveUnconfirmed(_ caption: Caption) {
        guard state.saveTranscripts, !caption.isFinal,
              !isLikelyMicEcho(caption.original, language: caption.sourceLanguage, from: caption.source) else { return }
        var entry = caption
        entry.isFinal = true
        entry.recognitionIncomplete = true
        entry.translation = nil
        entry.translationEngine = nil
        log.record(entry, translationStatus: .unavailable)
    }

    func retryAudioSource(_ source: AudioSource) {
        guard sourceRecoveries[source] == nil else { return }
        scheduleSourceRecovery(source, delay: .zero)
    }

    private func scheduleCaptureRestart(for changedSource: AudioSource? = nil) {
        guard state.isRunning, !state.isCapturePaused, !state.isStopping else { return }
        for source in AudioSource.allCases where state.isEnabled(source) {
            guard changedSource == nil || changedSource == source else { continue }
            if changedSource != nil {
                cancelSourceRecovery(source)
            }
            scheduleSourceRecovery(source, delay: changedSource == nil ? .milliseconds(400) : .zero,
                                   rebind: changedSource == .system)
        }
    }

    private func reportSourceInterruption(_ source: AudioSource, _ issue: AudioSourceIssue) {
        guard state.audioSourceIssues[source] != issue else { return }
        state.audioSourceIssues[source] = issue
        diagnostics.appendNote(issue.message)
        log.recordInterruption(source: source, message: issue.message)
    }

    private func scheduleSourceRecovery(_ source: AudioSource, delay: Duration = .milliseconds(400), rebind: Bool = false) {
        guard state.isRunning, state.isEnabled(source), !state.isCapturePaused, !state.isStopping,
              sourceRecoveries[source] == nil else { return }
        let id = UUID()
        let epoch = sessionEpoch
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.sourceRecoveries[source]?.id == id {
                    self.sourceRecoveries[source] = nil
                    self.state.audioSourcesRecovering.remove(source)
                }
            }
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            if rebind {
                await self.stopCapture(source)
                guard !Task.isCancelled else { return }
                self.clearInterruptedPreview(from: source)
            }
            var failedAttempts = 0
            while !Task.isCancelled, self.sessionEpoch == epoch, self.state.isRunning,
                  self.state.isEnabled(source), !self.state.isCapturePaused, !self.state.isStopping {
                do {
                    if source == .microphone {
                        let status = Permissions.microphoneStatus
                        guard status == .authorized else { throw AudioSourceIssue.microphoneAccess(status) }
                    }
                    if self.pipelines[source] == nil && self.doubaoPipelines[source] == nil {
                        if source == .system, let bundleID = self.state.systemAudioAppBundleID {
                            _ = try SystemAudioTap.requireScopedProcessIDs(for: bundleID)
                        }
                        try await self.startRecoveryPipeline(source, epoch: epoch)
                    }
                    try Task.checkCancellation()
                    try await self.startCapture(source)
                    guard !Task.isCancelled, self.sessionEpoch == epoch else { return }
                    if self.state.audioSourceIssues.removeValue(forKey: source) != nil {
                        let message = L10n.tr("%@采集已恢复。", source.displayName)
                        self.diagnostics.appendNote(message)
                        self.log.recordInterruption(source: source, message: message)
                    }
                    return
                } catch is CancellationError {
                    return
                } catch let issue as AudioSourceIssue {
                    guard !Task.isCancelled else { return }
                    await self.stopCapture(source)
                    guard !Task.isCancelled else { return }
                    self.reportSourceInterruption(source, issue)
                    return
                } catch let issue as SystemAudioTap.ScopeError {
                    guard !Task.isCancelled else { return }
                    if self.tap.isRunning {
                        await self.stopCapture(.system)
                    }
                    if let idleDoubao = self.doubaoPipelines.removeValue(forKey: .system) {
                        await idleDoubao.stop()
                    }
                    guard !Task.isCancelled else { return }
                    self.reportSourceInterruption(source, .failure(issue.localizedDescription))
                    failedAttempts = 0
                } catch {
                    guard !Task.isCancelled else { return }
                    failedAttempts += 1
                    let message = failedAttempts >= 3
                        ? L10n.tr("%@恢复失败，请检查设备和翻译引擎后重试。", source.displayName)
                        : L10n.tr("%@暂时不可用，正在重试。", source.displayName)
                    self.reportSourceInterruption(source, .failure(message))
                    EchoLog.session.error("Audio source recovery failed for \(source.rawValue, privacy: .public): \(error.localizedDescription, privacy: .private)")
                    if failedAttempts >= 3 { return }
                }
                try? await Task.sleep(for: .milliseconds(1500))
            }
        }
        sourceRecoveries[source] = (id, task)
        state.audioSourcesRecovering.insert(source)
    }

    private func startRecoveryPipeline(_ source: AudioSource, epoch: UInt64) async throws {
        let selection = state.languageSelection(for: source)
        let targetSelection = state.targetLanguageSelection(for: source)
        if activeEngine.usesLiveAudio && LanguageCapabilities.doubaoSupports(source: selection, target: targetSelection) {
            let engine = TranslationEngine.doubao
            guard let key = KeychainStore.apiKey(for: engine, baseURL: engine.defaultBaseURL)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                throw TranslatorError.missingAPIKey(engine.displayName)
            }
            try await startDoubaoPipeline(source, selection: selection, apiKey: key, epoch: epoch)
        } else {
            try await startLocalPipeline(source, selection: selection, epoch: epoch)
        }
    }

    private func startAvailableCapture() async -> (running: Bool, waitingForApp: Bool) {
        var running = false
        var waitingForApp = false
        for source in AudioSource.allCases {
            guard !Task.isCancelled, state.isEnabled(source),
                  pipelines[source] != nil || doubaoPipelines[source] != nil else { continue }
            state.isOpeningSystemAudio = source == .system
            defer { state.isOpeningSystemAudio = false }
            do {
                try await startCapture(source)
                running = true
            } catch let issue as AudioSourceIssue {
                state.audioSourceIssues[source] = issue
            } catch let issue as SystemAudioTap.ScopeError {
                state.audioSourceIssues[source] = .failure(issue.localizedDescription)
                waitingForApp = true
            } catch {
                state.audioSourceIssues[source] = .failure(L10n.tr("%@无法开始采集，请检查音频设备后重试。", source.displayName))
                EchoLog.session.error("Audio capture startup failed for \(source.rawValue, privacy: .public): \(error.localizedDescription, privacy: .private)")
            }
        }
        return (running, waitingForApp)
    }

    private func startCapture(_ source: AudioSource) async throws {
        captureEpochs[source, default: 0] &+= 1
        let epoch = captureEpochs[source, default: 0]
        finalPrefetchTiming[source] = nil
        lastDiagnosticsLevelUpdate[source] = nil
        audioCounters.withLock {
            if source == .microphone { $0.nextMicMeterUpdate = 0 }
            else { $0.nextSystemMeterUpdate = 0 }
        }
        let pipeline = pipelines[source]
        let doubao = doubaoPipelines[source]
        let muteOutput = state.muteSystemOutputWhileRunning
        let bundleID = state.systemAudioAppBundleID
        let deviceUID = state.micDeviceUID
        let isUsingBluetoothInput: Bool
        if let deviceUID {
            if let devID = try? CoreAudioUtil.translateUIDToDevice(deviceUID) {
                let transport = CoreAudioUtil.deviceTransportType(devID)
                isUsingBluetoothInput = transport == kAudioDeviceTransportTypeBluetooth
                    || transport == kAudioDeviceTransportTypeBluetoothLE
            } else {
                isUsingBluetoothInput = false
            }
        } else {
            isUsingBluetoothInput = state.inputIsBluetoothHFP
        }
        let voiceProcessing = state.effectiveRoute == .speakers && !muteOutput && !isUsingBluetoothInput
        let autoGainEnabled = state.autoGainControl
        let guardRef = echoGuard
        let counters = audioCounters
        defer { updateEchoGuard() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            captureQueue.async { [weak self, mic, tap] in
                do {
                    switch source {
                    case .microphone:
                        mic.autoGainEnabled = autoGainEnabled
                        mic.onBuffer = { buffer in
                            counters.withLock { $0.micBuffers += 1 }
                            let processed = guardRef.processMic(buffer)
                            if let pipeline { pipeline.append(processed) }
                            else { doubao?.append(processed) }
                        }
                        mic.onLevel = { [weak self] level in self?.publishLevel(level, for: source, epoch: epoch) }
                        try mic.start(voiceProcessing: voiceProcessing, deviceUID: deviceUID)
                    case .system:
                        tap.autoGainEnabled = autoGainEnabled
                        tap.onBuffer = { buffer in
                            counters.withLock { $0.sysBuffers += 1 }
                            guardRef.feedReference(buffer)
                            if let pipeline { pipeline.append(buffer) }
                            else { doubao?.append(buffer) }
                        }
                        tap.onLevel = { [weak self] level in self?.publishLevel(level, for: source, epoch: epoch) }
                        try tap.start(muteOutput: muteOutput, bundleID: bundleID)
                    }
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func stopCapture(_ source: AudioSource? = nil) async {
        let stopMic = source == nil || source == .microphone
        let stopSystem = source == nil || source == .system
        if stopMic {
            captureEpochs[.microphone, default: 0] &+= 1
            lastDiagnosticsLevelUpdate[.microphone] = nil
            state.micLevel = 0
            state.micGated = false
        }
        if stopSystem {
            captureEpochs[.system, default: 0] &+= 1
            lastDiagnosticsLevelUpdate[.system] = nil
            state.systemLevel = 0
            diagnostics.activeOutputApps = []
            diagnostics.tapSilentWarning = nil
            diagnostics.tapFormatSummary = state.isCapturePaused ? L10n.tr("已暂停") : L10n.tr("未启动")
        }
        await withCheckedContinuation { continuation in
            captureQueue.async { [mic, tap] in
                if stopMic {
                    mic.onBuffer = nil
                    mic.onLevel = nil
                    mic.stop()
                }
                if stopSystem {
                    tap.onBuffer = nil
                    tap.onLevel = nil
                    tap.stop()
                }
                continuation.resume()
            }
        }
        updateEchoGuard()
    }

    private func updateEchoGuard() {
        let enabled = state.shouldSuppressEcho && mic.isRunning && tap.isRunning
        if echoGuard.enabled != enabled {
            echoGuard.reset()
            if enabled { echoGuard.prepare() }
        }
        echoGuard.enabled = enabled
        echoGuard.sensitivity = Float(state.echoSuppression)
    }

    func toggleCapturePause() {
        guard state.isRunning, !state.isStopping, pauseTransition == nil else { return }
        if state.isCapturePaused {
            state.isCapturePaused = false
            scheduleCaptureRestart()
            return
        }
        state.isCapturePaused = true
        cancelOverlapWork(message: L10n.tr("暂停前的重叠补译未完成"))
        for source in AudioSource.allCases { overlapSeparation?.reset(source: source) }
        cancelSourceRecoveries()
        pauseTransition = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.stopCapture()
            // Tear down both local and cloud pipelines so resuming starts clean without frozen partials.
            let localPipelines = Array(self.pipelines.values)
            let cloudPipelines = Array(self.doubaoPipelines.values)
            self.pipelines.removeAll()
            self.doubaoPipelines.removeAll()
            for source in AudioSource.allCases { self.clearInterruptedPreview(from: source) }
            await withTaskGroup(of: Void.self) { group in
                for pipeline in localPipelines {
                    group.addTask { await pipeline.stop() }
                }
                for pipeline in cloudPipelines {
                    group.addTask { await pipeline.stop() }
                }
            }
            self.pauseTransition = nil
        }
    }

    private func cancelSourceRecoveries() {
        for recovery in sourceRecoveries.values { recovery.task.cancel() }
        sourceRecoveries.removeAll()
        state.audioSourcesRecovering.removeAll()
    }

    private func cancelSourceRecovery(_ source: AudioSource) {
        sourceRecoveries.removeValue(forKey: source)?.task.cancel()
        state.audioSourcesRecovering.remove(source)
    }

    private func teardownPipelines() async {
        let ps = Array(pipelines.values)
        let doubao = Array(doubaoPipelines.values)
        pipelines.removeAll()
        doubaoPipelines.removeAll()
        await withTaskGroup(of: Void.self) { group in
            for pipeline in ps {
                group.addTask { await pipeline.stop() }
            }
            for pipeline in doubao {
                group.addTask { await pipeline.stop() }
            }
        }
    }

    private func resetPreviewState() {
        for pending in prefetchedFinals.values { pending.task?.cancel() }
        prefetchedFinals.removeAll()
        prefetchedSegmentIDs.removeAll()
        quietFinalDrafts.removeAll()
        finalPrefetchTiming.removeAll()
        for seg in segmentStates.values {
            seg.cancelAll()
            invalidatePreview(for: seg.tracker.segmentID)
        }
        segmentStates.removeAll()
    }

    private func resetTranslationState() {
        resetPreviewState()
        for (seq, pending) in finalTasks {
            log.setTranslationStatus(.unavailable, for: pending.captionID)
            pending.task.cancel()
            restoreInterruptedDraft(seq: seq, id: pending.captionID)
            if completedTranslations[pending.captionID] == nil {
                invalidatePreview(for: pending.captionID)
            }
        }
        finalTasks.removeAll()
        appliedSeq.removeAll()
        completedTranslations.removeAll()
    }

    /// Audio-thread entry: throttle to ~20 Hz before updating observable UI & diagnostics.
    nonisolated private func publishLevel(_ level: Float, for source: AudioSource, epoch: UInt64) {
        let now = ProcessInfo.processInfo.systemUptime
        let count = audioCounters.withLock { counters -> Int? in
            switch source {
            case .microphone:
                guard now >= counters.nextMicMeterUpdate else { return nil }
                counters.nextMicMeterUpdate = now + 0.05
                return counters.micBuffers
            case .system:
                guard now >= counters.nextSystemMeterUpdate else { return nil }
                counters.nextSystemMeterUpdate = now + 0.05
                return counters.sysBuffers
            }
        }
        guard let count else { return }
        Task { @MainActor [weak self] in
            guard let self, self.captureEpochs[source] == epoch, self.state.isRunning, !self.state.isCapturePaused else { return }
            self.observeFinalPrefetchLevel(level, from: source)
            let displayLevel: Float = level <= 0.0005 ? 0 : level
            let approxDB: Float = level <= 0.0001 ? -120 : (level * 60.0 - 60.0)
            let now = ContinuousClock.now
            let diagElapsed = self.lastDiagnosticsLevelUpdate[source].map { $0.duration(to: now) >= .milliseconds(250) } ?? true
            if source == .microphone {
                let current = self.state.micLevel
                if abs(current - displayLevel) >= 0.004 || (displayLevel == 0 && current > 0) {
                    self.state.micLevel = displayLevel
                }
                if diagElapsed || abs(self.diagnostics.lastMicDB - approxDB) >= 0.5 {
                    self.lastDiagnosticsLevelUpdate[source] = now
                    if self.diagnostics.micBuffersReceived != count {
                        self.diagnostics.micBuffersReceived = count
                    }
                    if self.diagnostics.lastMicDB != approxDB {
                        self.diagnostics.lastMicDB = approxDB
                    }
                }
            } else {
                let current = self.state.systemLevel
                if abs(current - displayLevel) >= 0.004 || (displayLevel == 0 && current > 0) {
                    self.state.systemLevel = displayLevel
                }
                if diagElapsed || abs(self.diagnostics.lastSysDB - approxDB) >= 0.5 {
                    self.lastDiagnosticsLevelUpdate[source] = now
                    if self.diagnostics.sysBuffersReceived != count {
                        self.diagnostics.sysBuffersReceived = count
                    }
                    if self.diagnostics.lastSysDB != approxDB {
                        self.diagnostics.lastSysDB = approxDB
                    }
                }
            }
        }
    }

    // MARK: Transcript events

    private func prepareSpeakerDiarization(epoch: UInt64) {
        state.speakerDiarizationNote = nil
        labelSpeakersInSession = state.automaticallyDetectSpeakers
        if state.overlapTranslationEnabled {
            overlapSeparation = OverlapSeparation(onStatus: { [weak self] status in
                await self?.updateOverlapStatus(status, epoch: epoch)
            }, onCoverageGap: { [weak self] gap in
                await self?.recordOverlapGap(gap, epoch: epoch)
            }, onSegment: { [weak self] segment in
                await self?.enqueueOverlap(segment, epoch: epoch)
            })
        }
        guard labelSpeakersInSession || overlapSeparation != nil else { return }
        if labelSpeakersInSession {
            state.speakerDiarizationNote = L10n.tr("正在准备本地发言者模型…")
        }
        speakerDiarization = SpeakerDiarization(
            overlap: overlapSeparation,
            tracksSpeakerTurns: labelSpeakersInSession
        ) { [weak self] source, turns, streamStart, through in
            guard let self, self.sessionEpoch == epoch, self.labelSpeakersInSession,
                  self.speakerDiarization != nil else { return }
            self.speakerTimelines[source, default: SpeakerTimeline()].append(turns, streamStart: streamStart, through: through)
            self.resolveArchivedSpeakers(from: source)
        } onStatus: { [weak self] status in
            guard let self, self.sessionEpoch == epoch, self.speakerDiarization != nil else { return }
            switch status {
            case .ready:
                self.speakerModelReady = true
                self.state.speakerDiarizationNote = nil
            case .finished:
                self.speakerModelReady = false
            case .unavailable:
                let showSpeakerError = self.labelSpeakersInSession
                let showOverlapError = self.overlapSeparation != nil
                self.clearSpeakerDiarization()
                if showSpeakerError { self.state.speakerDiarizationNote = L10n.tr("发言者模型暂不可用。下次开始翻译时重试。") }
                if showOverlapError { self.state.overlapTranslationNote = L10n.tr("重叠检测暂不可用。") }
            }
        }
    }

    private func clearSpeakerDiarization() {
        stopOverlapSeparation()
        reportedOverlapGaps.removeAll()
        reportedOverlapGapOrder.removeAll()
        overlapOriginals.removeAll()
        overlapSupplements.removeAll()
        labelSpeakersInSession = false
        speakerDiarization?.cancel()
        speakerDiarization = nil
        speakerModelReady = false
        speakerTimelines.removeAll()
        speakerIdentities.removeAll()
        pendingSpeakers.removeAll()
        nextSpeakerOrdinal = 1
        state.speakerDiarizationNote = nil
        state.overlapTranslationNote = nil
    }

    private func speakerIdentity(for slot: Int, from source: AudioSource) -> CaptionSpeaker {
        if let existing = speakerIdentities[source]?[slot] { return existing }
        let speaker = CaptionSpeaker(ordinal: nextSpeakerOrdinal)
        nextSpeakerOrdinal += 1
        speakerIdentities[source, default: [:]][slot] = speaker
        return speaker
    }

    private func annotateCaptionSpeaker(
        id: UUID, range: Range<Double>?, offset: Double, from source: AudioSource
    ) {
        guard labelSpeakersInSession, let range else { return }
        let absolute = (offset + range.lowerBound)..<(offset + range.upperBound)
        if let slot = speakerTimelines[source]?.speaker(in: absolute) {
            let speaker = speakerIdentity(for: slot, from: source)
            state.captions.updateSpeaker(id: id, detectedSpeaker: speaker)
            if state.saveTranscripts { log.updateSpeaker(id: id, detectedSpeaker: speaker) }
        } else if (state.captions.caption(id: id) != nil || state.saveTranscripts),
                  (speakerTimelines[source]?.analyzedThrough ?? 0) < absolute.upperBound {
            var pending = pendingSpeakers.removeValue(forKey: source) ?? []
            pending.append(.init(id: id, range: absolute))
            if pending.count > 200 { pending.removeFirst(pending.count - 200) }
            pendingSpeakers[source] = pending
        }
    }

    private func resolveArchivedSpeakers(from source: AudioSource, finishing: Bool = false) {
        guard let timeline = speakerTimelines[source],
              let pending = pendingSpeakers.removeValue(forKey: source) else { return }
        var remaining: [PendingSpeaker] = []
        for item in pending {
            if !finishing, item.range.upperBound > timeline.analyzedThrough {
                remaining.append(item)
            } else if let slot = timeline.speaker(in: item.range, allowTrailing: finishing) {
                let speaker = speakerIdentity(for: slot, from: source)
                state.captions.updateSpeaker(id: item.id, detectedSpeaker: speaker)
                if state.saveTranscripts { log.updateSpeaker(id: item.id, detectedSpeaker: speaker) }
            }
        }
        if !remaining.isEmpty { pendingSpeakers[source] = remaining }
    }

    private func updateOverlapStatus(_ status: OverlapSeparation.Status, epoch: UInt64) {
        guard sessionEpoch == epoch, overlapSeparation != nil else { return }
        switch status {
        case .loading:
            state.overlapTranslationNote = L10n.tr("正在准备本地分离模型…")
        case .ready:
            state.overlapTranslationNote = nil
            startPendingOverlap(epoch: epoch)
        case .paused:
            cancelActiveOverlap(message: L10n.tr("负载过高，重叠补译未完成"))
            state.overlapTranslationNote = L10n.tr("当前负载较高，已暂停重叠补译。")
        case .unavailable:
            cancelOverlapWork(message: L10n.tr("分离模型不可用，重叠补译未完成"))
            state.overlapTranslationNote = L10n.tr("分离模型暂不可用。下次开始翻译时重试。")
        }
    }

    private func recordOverlapGap(_ gap: OverlapSeparation.CoverageGap, epoch: UInt64) {
        guard sessionEpoch == epoch, log.current != nil, reportedOverlapGaps.insert(gap.id).inserted else { return }
        reportedOverlapGapOrder.append(gap.id)
        if reportedOverlapGapOrder.count > 512 {
            reportedOverlapGaps.remove(reportedOverlapGapOrder.removeFirst())
        }
        let message: String = switch gap.reason {
        case .cpuPressure: L10n.tr("负载过高，重叠补译未完成")
        case .queueOverflow: L10n.tr("补译队列已满，重叠区间待核对")
        case .audioDiscontinuity: L10n.tr("重叠检测收到的音频不连续")
        case .modelFailure: L10n.tr("分离模型未能处理此区间")
        case .threeOrMoreSpeakers: L10n.tr("检测到三人或更多同时发言，此区间待核对")
        case .sessionEnded: L10n.tr("会话结束时重叠补译未完成")
        }
        recordOverlapGap(source: gap.source, range: gap.range,
                         message: gap.isExact ? message : L10n.tr("%@（大致区间）", message))
    }

    private func recordOverlapGap(source: AudioSource, range: Range<Double>, message: String) {
        guard let session = log.current, !range.isEmpty else { return }
        let now = Date.now
        let anchor = overlapOriginals[source]?.last
        let zero = anchor.map { $0.startedAt.addingTimeInterval(-$0.line.audioRange.lowerBound) } ?? session.startedAt
        let start = max(session.startedAt, min(now, zero.addingTimeInterval(range.lowerBound)))
        let end = min(now, zero.addingTimeInterval(range.upperBound))
        log.recordInterruption(source: source, message: message, at: start, through: end)
    }

    private func cancelOverlapWork(message: String) {
        for segment in pendingOverlap {
            recordOverlapGap(source: segment.source, range: segment.overlap, message: message)
        }
        pendingOverlap.removeAll()
        cancelActiveOverlap(message: message)
    }

    private func cancelActiveOverlap(message: String) {
        if let activeOverlap {
            recordOverlapGap(source: activeOverlap.source, range: activeOverlap.overlap, message: message)
        }
        activeOverlap = nil
        overlapWork?.task.cancel()
    }

    private func stopOverlapSeparation() {
        if let separation = overlapSeparation {
            for gap in separation.cancel() { recordOverlapGap(gap, epoch: sessionEpoch) }
        }
        overlapSeparation = nil
        cancelOverlapWork(message: L10n.tr("会话结束时重叠补译未完成"))
        overlapWork = nil
    }

    private var overlapMayRun: Bool {
        (state.isRunning || (isDraining && overlapArchiveOnly)) && !state.isCapturePaused
            && overlapSeparation?.acceptsWork == true
    }

    private func enqueueOverlap(_ segment: OverlapSeparation.Segment, epoch: UInt64) {
        guard sessionEpoch == epoch else { return }
        guard overlapMayRun, state.isEnabled(segment.source) else {
            recordOverlapGap(source: segment.source, range: segment.overlap, message: L10n.tr("重叠补译未处理此区间"))
            return
        }
        guard pendingOverlap.count < 4 else {
            recordOverlapGap(source: segment.source, range: segment.overlap, message: L10n.tr("补译队列已满，重叠区间待核对"))
            return
        }
        pendingOverlap.append(segment)
        startPendingOverlap(epoch: epoch)
    }

    private func startPendingOverlap(epoch: UInt64) {
        guard sessionEpoch == epoch, overlapWork == nil, !pendingOverlap.isEmpty, overlapMayRun else { return }
        let id = UUID()
        let task = Task(priority: .background) { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.overlapWork?.id == id {
                    self.activeOverlap = nil
                    self.overlapWork = nil
                    self.startPendingOverlap(epoch: epoch)
                }
            }
            while !Task.isCancelled, self.sessionEpoch == epoch, self.overlapMayRun, !self.pendingOverlap.isEmpty {
                let segment = self.pendingOverlap.removeFirst()
                guard self.state.isEnabled(segment.source) else {
                    self.recordOverlapGap(source: segment.source, range: segment.overlap, message: L10n.tr("音源已关闭，重叠补译未完成"))
                    continue
                }
                self.activeOverlap = segment
                let selection = self.state.languageSelection(for: segment.source)
                let recognition = await OverlapTranscription.recognize(segment, selection: selection)
                guard !Task.isCancelled, self.sessionEpoch == epoch, self.overlapMayRun else { return }
                if recognition.needsReview {
                    self.recordOverlapGap(source: segment.source, range: segment.overlap, message: L10n.tr("分离后未能可靠转写两路语音"))
                }
                for line in recognition.lines {
                    guard !Task.isCancelled, self.sessionEpoch == epoch, self.overlapMayRun else { return }
                    await self.translateOverlapLine(line, from: segment.source, epoch: epoch)
                }
                self.activeOverlap = nil
            }
        }
        overlapWork = (id, task)
    }

    private func rememberOverlapPrimary(_ caption: Caption, range: Range<Double>?, offset: Double) {
        guard overlapSeparation != nil, let range else { return }
        let source = caption.source
        let absolute = (offset + range.lowerBound)..<(offset + range.upperBound)
        let line = OverlapCaptionDeduplication.Line(
            text: caption.original, language: caption.sourceLanguage, audioRange: absolute
        )
        let oldest = absolute.lowerBound - 45
        overlapOriginals[source, default: []].removeAll { $0.id == caption.id || $0.line.audioRange.upperBound < oldest }
        overlapOriginals[source, default: []].append(.init(id: caption.id, line: line, startedAt: caption.startedAt))
        if (overlapOriginals[source]?.count ?? 0) > 160 { overlapOriginals[source]?.removeFirst() }
        if caption.sourceLanguage.matchesTranslationLanguage(caption.targetLanguage) {
            removeSupersededOverlap(by: line, from: source)
        }
    }

    private func removeSupersededOverlap(by line: OverlapCaptionDeduplication.Line, from source: AudioSource) {
        guard var supplements = overlapSupplements[source], !supplements.isEmpty else { return }
        var superseded: [UUID] = []
        supplements.removeAll { item in
            if item.line.audioRange.upperBound < line.audioRange.lowerBound - 45 { return true }
            if !item.line.audioRange.overlaps(line.audioRange) { return false }
            guard OverlapCaptionDeduplication.newText(for: item.line, comparedTo: [line]) == nil else { return false }
            superseded.append(item.id)
            return true
        }
        overlapSupplements[source] = supplements
        for id in superseded {
            state.captions.remove(id: id)
            log.remove(id: id)
        }
    }

    private func overlapEvidence(from source: AudioSource) -> [OverlapCaptionDeduplication.Line] {
        var lines = (overlapOriginals[source] ?? []).map(\.line)
            + (overlapSupplements[source] ?? []).map(\.line)
        if source == .microphone && (echoGuard.enabled || (isDraining && state.shouldSuppressEcho)) {
            lines += (overlapOriginals[.system] ?? []).map(\.line)
        }
        return lines
    }

    private func awaitPrimaryOverlap(_ line: OverlapCaptionDeduplication.Line, from source: AudioSource) async {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(450))
        while !Task.isCancelled, overlapMayRun {
            let primaryReachedEnd = overlapOriginals[source]?.contains {
                $0.line.audioRange.upperBound >= line.audioRange.upperBound - 0.2
            } ?? false
            if primaryReachedEnd || ContinuousClock.now >= deadline { return }
            try? await Task.sleep(for: .milliseconds(45))
        }
    }

    private func translateOverlapLine(
        _ line: OverlapCaptionDeduplication.Line, from source: AudioSource, epoch: UInt64
    ) async {
        await awaitPrimaryOverlap(line, from: source)
        guard !Task.isCancelled, sessionEpoch == epoch, overlapMayRun, state.isEnabled(source),
              let text = OverlapCaptionDeduplication.newText(for: line, comparedTo: overlapEvidence(from: source)),
              !isLikelyMicEcho(text, language: line.language, from: source) else { return }
        let target = state.targetLanguage(for: source, recognizedAs: line.language)
        let shouldTranslate = !line.language.matchesTranslationLanguage(target)
        let candidate = OverlapCaptionDeduplication.Line(text: text, language: line.language, audioRange: line.audioRange)
        let caption = publishOverlap(candidate, target: target, from: source)
        guard shouldTranslate else { return }
        var publishedTranslation = false
        defer {
            log.setTranslationStatus(.unavailable, for: caption.id)
            if !publishedTranslation {
                overlapSupplements[source]?.removeAll { $0.id == caption.id }
            }
        }

        let translator: any Translator
        if activeEngine.isCloud, !activeEngine.usesLiveAudio, let cloudTranslator {
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(750))
            while !finalTasks.isEmpty, ContinuousClock.now < deadline, !Task.isCancelled, overlapMayRun {
                try? await Task.sleep(for: .milliseconds(45))
            }
            guard !Task.isCancelled, sessionEpoch == epoch, overlapMayRun else { return }
            if !finalTasks.isEmpty {
                guard isAppleAvailable(from: line.language, to: target) else { return }
                translator = overlapAppleTranslator
            } else {
                translator = cloudTranslator
            }
        } else {
            translator = overlapAppleTranslator
        }
        var options = TranslationOptions.default
        let glossary = state.translationGlossary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !glossary.isEmpty { options.glossary = glossary }
        var engine = translator.engineID
        var result = try? await translator.translate(text, from: line.language, to: target, context: [], options: options)
        if result?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false, translator is CloudTranslator,
           !Task.isCancelled, sessionEpoch == epoch, overlapMayRun, isAppleAvailable(from: line.language, to: target) {
            result = try? await overlapAppleTranslator.translate(text, from: line.language, to: target, context: [], options: options)
            engine = overlapAppleTranslator.engineID
        }
        guard !Task.isCancelled, sessionEpoch == epoch, overlapMayRun,
              let translated = result?.trimmingCharacters(in: .whitespacesAndNewlines), !translated.isEmpty else { return }
        publishedTranslation = true
        var entry = caption
        entry.translation = translated
        entry.translationEngine = engine
        log.updateTranslation(for: entry)
        if !overlapArchiveOnly, overlapSupplements[source]?.contains(where: { $0.id == entry.id }) == true {
            _ = state.captions.insertSupplement(entry)
        }
    }

    private func publishOverlap(
        _ line: OverlapCaptionDeduplication.Line, target: SpeechLanguage, from source: AudioSource
    ) -> Caption {
        let now = Date()
        let near = overlapOriginals[source]?.min {
            abs($0.line.audioRange.lowerBound - line.audioRange.lowerBound)
                < abs($1.line.audioRange.lowerBound - line.audioRange.lowerBound)
        }
        let estimate = near.flatMap { entry -> Date? in
            let delta = line.audioRange.lowerBound - entry.line.audioRange.lowerBound
            guard abs(delta) < 15 else { return nil }
            return entry.startedAt.addingTimeInterval(delta)
        } ?? now
        let start = max(log.current?.startedAt ?? .distantPast, min(estimate, now))
        let speechEnd = min(now, start.addingTimeInterval(line.audioRange.upperBound - line.audioRange.lowerBound))
        let detectedSpeaker: CaptionSpeaker? = if labelSpeakersInSession,
            let slot = speakerTimelines[source]?.speaker(in: line.audioRange, allowTrailing: true) {
            speakerIdentity(for: slot, from: source)
        } else {
            nil
        }
        let caption = Caption(
            id: UUID(), source: source, speaker: state.speakerName(for: source),
            original: line.text, translation: nil,
            sourceLanguage: line.language, targetLanguage: target, isFinal: true,
            startedAt: start, updatedAt: now, speechUpdatedAt: speechEnd,
            detectedSpeaker: detectedSpeaker, overlapSupplement: true
        )
        if !overlapArchiveOnly, line.language.matchesTranslationLanguage(target) {
            _ = state.captions.insertSupplement(caption)
        }
        overlapSupplements[source, default: []].append(.init(id: caption.id, line: line, startedAt: start))
        if (overlapSupplements[source]?.count ?? 0) > 90 { overlapSupplements[source]?.removeFirst() }
        if state.saveTranscripts {
            let needsTranslation = !line.language.matchesTranslationLanguage(target)
            log.record(caption, translationStatus: needsTranslation ? .pending : nil)
        }
        return caption
    }

    private func handleDoubao(
        _ update: DoubaoCaptionUpdate, from source: AudioSource, audioRange: Range<Double>?, audioOffset: Double
    ) {
        guard !state.isCapturePaused, state.isEnabled(source), state.isRunning || (isDraining && update.isFinal) else { return }
        if update.isFinal && isLikelyMicEcho(update.original, language: update.language, from: source) {
            state.captions.remove(id: update.id)
            log.remove(id: update.id)
            return
        }
        if source == .microphone {
            diagnostics.micEventsEmitted += 1
            if update.isFinal { diagnostics.micFinalsEmitted += 1 }
        } else {
            diagnostics.sysEventsEmitted += 1
            if update.isFinal { diagnostics.sysFinalsEmitted += 1 }
        }
        let event = TranscriptEvent(segmentID: update.id, text: update.original,
                                    isFinal: update.isFinal, language: update.language)
        state.captions.upsert(source: source, speaker: state.speakerName(for: source),
                              event: event, target: update.language.counterpart)
        if update.translation != nil || update.isFinal {
            state.captions.setTranslation(update.translation, engine: TranslationEngine.doubao.rawValue,
                                          for: update.id, isStreaming: !update.isFinal)
        }
        if state.saveTranscripts, update.isFinal, let caption = state.captions.caption(id: update.id) {
            log.record(caption, translationStatus: caption.translation == nil ? .unavailable : nil)
        }
        if update.isFinal, let caption = state.captions.caption(id: update.id) {
            rememberOverlapPrimary(caption, range: audioRange, offset: audioOffset)
            if caption.translation != nil, let primary = overlapOriginals[source]?.last, primary.id == caption.id {
                removeSupersededOverlap(by: primary.line, from: source)
            }
        }
        annotateCaptionSpeaker(id: update.id, range: audioRange, offset: audioOffset, from: source)
    }

    private func handle(_ ev: TranscriptEvent, from source: AudioSource, audioRange: Range<Double>?, audioOffset: Double) {
        guard !state.isCapturePaused, state.isRunning || (isDraining && ev.isFinal) else { return }
        let previous = state.captions.caption(id: ev.segmentID)
        guard previous?.isFinal != true else { return }
        let text = LanguageArbiter.sanitizeASRText(ev.text, language: ev.language)
        guard !text.isEmpty else {
            if ev.isFinal {
                if let previous { preserveUnconfirmed(previous) }
                clearSegmentState(for: source, matching: ev.segmentID)
                takePrefetch(for: source, id: ev.segmentID)?.task?.cancel()
                state.captions.remove(id: ev.segmentID)
            }
            return
        }

        if source == .microphone {
            diagnostics.micEventsEmitted += 1
            if ev.isFinal { diagnostics.micFinalsEmitted += 1 }
        } else {
            diagnostics.sysEventsEmitted += 1
            if ev.isFinal { diagnostics.sysFinalsEmitted += 1 }
        }

        // Speaker mode (unmuted): drop mic utterances that duplicate what the speakers just played.
        if ev.isFinal, isLikelyMicEcho(text, language: ev.language, from: source) {
            clearSegmentState(for: source, matching: ev.segmentID)
            takePrefetch(for: source, id: ev.segmentID)?.task?.cancel()
            state.captions.remove(id: ev.segmentID)
            log.remove(id: ev.segmentID)
            return
        }

        let target = state.targetLanguage(for: source, recognizedAs: ev.language)
        if let previous, previous.sourceLanguage != ev.language || previous.targetLanguage != target {
            clearSegmentState(for: source, matching: ev.segmentID)
            takePrefetch(for: source, id: ev.segmentID)?.task?.cancel()
        }
        var recognitionHint: TranslationOptions.RecognitionHint?
        if ev.isFinal, let previous {
            let terminalPunctuation = CharacterSet(charactersIn: "。.!?！？").union(.whitespacesAndNewlines)
            let before = previous.original.trimmingCharacters(in: terminalPunctuation)
            let after = text.trimmingCharacters(in: terminalPunctuation)
            if !PreviewTiming.covers(after, prefix: before, language: ev.language) {
                invalidatePreview(for: ev.segmentID)
            }
            if state.cloudLivePreview, ev.language == .english, previous.sourceLanguage == .english {
                recognitionHint = .compare(earlier: previous.original, final: text)
            }
        }
        let normalized = TranscriptEvent(segmentID: ev.segmentID, text: text, isFinal: ev.isFinal, language: ev.language)
        let caption = state.captions.upsert(source: source, speaker: state.speakerName(for: source),
                                            event: normalized, target: target)

        if caption.isFinal {
            let finalizedAt = ContinuousClock.now
            let needsTranslation = !ev.language.matchesTranslationLanguage(target)
            clearSegmentState(for: source, matching: caption.id)
            if state.saveTranscripts {
                var transcriptEntry = caption
                transcriptEntry.translation = nil
                transcriptEntry.translationEngine = nil
                log.record(transcriptEntry, translationStatus: needsTranslation ? .pending : nil)
            }
            rememberOverlapPrimary(caption, range: audioRange, offset: audioOffset)
            if needsTranslation {
                translateFinal(caption, finalizedAt: finalizedAt, recognitionHint: recognitionHint)
            } else {
                takePrefetch(for: source, id: caption.id)?.task?.cancel()
            }
            annotateCaptionSpeaker(id: caption.id, range: audioRange, offset: audioOffset, from: source)
        } else if !ev.language.matchesTranslationLanguage(target) {
            scheduleFinalPrefetch(caption, previous: previous)
            handleVolatile(caption, source: source)
        }
    }

    private func isLikelyMicEcho(_ text: String, language: SpeechLanguage, from source: AudioSource) -> Bool {
        source == .microphone && (echoGuard.enabled || (isDraining && state.shouldSuppressEcho))
            && state.captions.isLikelyEcho(text, language: language)
    }

    private func clearSegmentState(for source: AudioSource, matching segmentID: UUID) {
        guard let seg = segmentStates[source], seg.tracker.segmentID == segmentID else { return }
        seg.cancelAll()
        segmentStates.removeValue(forKey: source)
        state.captions.finishStreaming(for: segmentID)
    }

    // MARK: Simultaneous volatile translation (clauses + live tail)

    private func activeCloudTranslator() -> CloudTranslator? {
        if refreshCloudTranslator() {
            cloudContextExcludedIDs = Set(state.captions.items.map(\.id))
            resetTranslationState()
        }
        return cloudTranslator
    }

    @discardableResult
    private func refreshCloudTranslator() -> Bool {
        let engine = activeEngine
        let settings = CloudSettings(engine: engine, config: state.cloudConfig(for: engine), keyRevision: state.apiKeyRevision(for: engine))
        guard cloudSettings != settings else { return false }
        let destinationChanged = cloudSettings?.engine != engine
            || cloudSettings?.config.baseURL != settings.config.baseURL
            || cloudSettings?.keyRevision != settings.keyRevision
        cloudSettings = settings
        if engine.isCloud, !engine.usesLiveAudio,
           let key = KeychainStore.apiKey(for: engine, baseURL: settings.config.baseURL), !key.isEmpty {
            cloudTranslator = CloudTranslator(engine: engine, config: settings.config, apiKey: key)
        } else {
            cloudTranslator = nil
        }
        return destinationChanged
    }

    /// Translator used during speech (`!isFinal`): prefers fast free Apple on-device pack;
    /// falls back to CloudTranslator when `cloudLivePreview` is enabled and Apple pack is missing.
    private func previewTranslator(from: SpeechLanguage, to: SpeechLanguage) -> (translator: Translator, isCloud: Bool)? {
        if isAppleAvailable(from: from, to: to) {
            return (appleTranslator, false)
        }
        if state.cloudLivePreview, let cloud = activeCloudTranslator() {
            return (cloud, true)
        }
        return nil
    }

    private func handleVolatile(_ caption: Caption, source: AudioSource) {
        guard let (translator, isCloud) = previewTranslator(from: caption.sourceLanguage, to: caption.targetLanguage) else {
            return
        }

        let seg = segmentState(for: source, caption: caption)
        guard state.simultaneousMode else {
            offerTail(caption.original, for: caption, in: seg, translator: translator, isCloud: isCloud)
            return
        }

        let update = seg.tracker.update(with: caption.original)
        if update.didReset {
            seg.resetForRevision()
            invalidatePreview(for: caption.id)
        }
        seg.committed = update.committed

        if let first = update.newlyCommitted.first {
            let promotedText = update.newlyCommitted.map(\.text)
                .joined(separator: caption.sourceLanguage.usesUnspacedWords ? "" : " ")
            let keepTailOnScreen = seg.displayedTail.map {
                PreviewTiming.covers(promotedText, prefix: $0.request.text, language: caption.sourceLanguage)
            } ?? true
            let firstRequest = previewRequest(first.text, beforeClause: first.index, caption: caption,
                                              in: seg, translator: translator, isCloud: isCloud)
            let reusedTail = seg.promoteTail(matching: firstRequest, at: first.index)
            seg.clearTail()
            if !keepTailOnScreen || (reusedTail && seg.clauseTranslations[first.index] != nil) {
                publishStitchedPreview(
                    seg: seg, caption: caption, isPartial: seg.streamingClauses.contains(first.index), clearWhenEmpty: !keepTailOnScreen
                )
            }
            for (clauseIndex, _) in update.newlyCommitted.dropFirst(reusedTail ? 1 : 0) {
                launchClausePreview(at: clauseIndex, in: seg, caption: caption, translator: translator, isCloud: isCloud)
            }
        }

        offerTail(update.tail, for: caption, in: seg, translator: translator, isCloud: isCloud)
    }

    private func previewContext(beforeClause index: Int, caption: Caption, in seg: SegmentTranslationState) -> [TranslationContextLine] {
        var context = translationContext(before: caption.id, limit: 3)
        for prior in seg.committed.indices.prefix(index).suffix(3) {
            context.append(TranslationContextLine(
                speaker: caption.speaker, original: seg.committed[prior],
                translation: seg.streamingClauses.contains(prior) ? nil : seg.clauseTranslations[prior]
            ))
        }
        return context
    }

    private func previewRequest(
        _ text: String, beforeClause index: Int, caption: Caption, in seg: SegmentTranslationState,
        translator: Translator, isCloud: Bool
    ) -> TailRequest {
        TailRequest(text: text, caption: caption, translator: translator,
                    context: isCloud ? previewContext(beforeClause: index, caption: caption, in: seg) : [],
                    options: isCloud ? makeTranslationOptions(for: caption, isPreview: true) : .init(isPreview: true))
    }

    private func launchClausePreview(
        at index: Int, in seg: SegmentTranslationState, caption: Caption, translator: Translator, isCloud: Bool
    ) {
        let request = previewRequest(seg.committed[index], beforeClause: index, caption: caption,
                                     in: seg, translator: translator, isCloud: isCloud)
        seg.clauseTasks[index] = launchVolatileTask(
            request, caption: caption, translator: translator, isCloud: isCloud,
            onUpdate: { [weak self, weak seg] text, done in
                guard let self, let seg else { return }
                self.updateClausePreview(text, at: index, in: seg, caption: caption, engineID: translator.engineID, done: done)
            },
            onEndWithError: { [weak self, weak seg] in
                guard let self, let seg else { return }
                self.updateClausePreview(nil, at: index, in: seg, caption: caption, engineID: translator.engineID, done: true)
            }
        )
    }

    private func updateClausePreview(
        _ text: String?, at index: Int, in seg: SegmentTranslationState, caption: Caption, engineID: String, done: Bool
    ) {
        seg.clauseTranslations[index] = text
        if text != nil { seg.lastEngineID = engineID }
        if done {
            seg.streamingClauses.remove(index)
            seg.clauseTasks.removeValue(forKey: index)
        } else {
            seg.streamingClauses.insert(index)
        }
        publishStitchedPreview(seg: seg, caption: caption, isPartial: !done, clearWhenEmpty: text == nil)
    }

    private func offerTail(
        _ text: String, for caption: Caption, in seg: SegmentTranslationState,
        translator: Translator, isCloud: Bool
    ) {
        if let activeText = seg.tailTiming.lastStartedText,
           !PreviewTiming.covers(text, prefix: activeText, language: caption.sourceLanguage) {
            seg.tailTask?.cancel()
            seg.tailTask = nil
            seg.tailRequest = nil
            seg.tailTiming.invalidateStartedText()
        }
        if let displayedText = seg.displayedTail?.request.text,
           !PreviewTiming.covers(text, prefix: displayedText, language: caption.sourceLanguage) {
            seg.displayedTail = nil
            publishStitchedPreview(seg: seg, caption: caption, clearWhenEmpty: true)
        }
        let needsBoundary = isCloud && PreviewTiming.startsCondition(text, language: caption.sourceLanguage)
        guard !needsBoundary, text.count >= minimumPreviewChars(language: caption.sourceLanguage, isCloud: isCloud) else {
            let hadTail = seg.displayedTail != nil
            seg.clearTail()
            if hadTail { publishStitchedPreview(seg: seg, caption: caption, clearWhenEmpty: true) }
            return
        }
        seg.pendingCaption = caption
        seg.tailTiming.offer(text, at: .now)
        armTail(in: seg, translator: translator, isCloud: isCloud)
    }

    private func armTail(in seg: SegmentTranslationState, translator: Translator, isCloud: Bool) {
        guard seg.tailTask == nil else { return }
        let spacing: Duration = isCloud ? .milliseconds(1150) : .milliseconds(550)
        guard let deadline = seg.tailTiming.deadline(spacing: spacing), seg.tailDeadline != deadline else { return }
        seg.tailTimer?.cancel()
        seg.tailDeadline = deadline
        seg.tailTimer = Task { [weak self, weak seg] in
            do {
                try await Task.sleep(until: deadline)
            } catch {
                return
            }
            guard let self, let seg, !Task.isCancelled, seg.tailDeadline == deadline else { return }
            seg.tailTimer = nil
            seg.tailDeadline = nil
            guard let caption = seg.pendingCaption,
                  self.state.captions.caption(id: caption.id)?.isFinal == false,
                  let text = seg.tailTiming.take(at: .now, spacing: spacing) else { return }

            let request = self.previewRequest(text, beforeClause: seg.committed.count, caption: caption,
                                              in: seg, translator: translator, isCloud: isCloud)
            seg.tailRequest = request
            seg.tailTask = self.launchVolatileTask(
                request, caption: caption, translator: translator, isCloud: isCloud,
                onUpdate: { [weak self, weak seg] translation, done in
                    guard let self, let seg else { return }
                    if let index = request.clauseIndex {
                        self.updateClausePreview(translation, at: index, in: seg, caption: caption, engineID: translator.engineID, done: done)
                        return
                    }
                    guard seg.tailRequest === request else { return }
                    seg.displayedTail = (request, translation, done)
                    seg.lastEngineID = translator.engineID
                    self.publishStitchedPreview(seg: seg, caption: caption, isPartial: !done)
                    if done {
                        seg.tailTask = nil
                        seg.tailRequest = nil
                        self.armTail(in: seg, translator: translator, isCloud: isCloud)
                    }
                },
                onEndWithError: { [weak self, weak seg] in
                    guard let self, let seg else { return }
                    if let index = request.clauseIndex {
                        self.updateClausePreview(nil, at: index, in: seg, caption: caption, engineID: translator.engineID, done: true)
                        if isCloud, self.state.captions.caption(id: caption.id)?.isFinal == false,
                           seg.committed.indices.contains(index) {
                            self.launchClausePreview(at: index, in: seg, caption: caption, translator: translator, isCloud: isCloud)
                        }
                        return
                    }
                    guard seg.tailRequest === request else { return }
                    seg.tailTask = nil
                    seg.tailRequest = nil
                    if seg.displayedTail?.request === request {
                        seg.displayedTail = nil
                    }
                    self.publishStitchedPreview(seg: seg, caption: caption, clearWhenEmpty: true)
                    self.armTail(in: seg, translator: translator, isCloud: isCloud)
                }
            )
        }
    }

    private func invalidatePreview(for id: UUID) {
        guard var caption = state.captions.caption(id: id), caption.translation != nil else { return }
        caption.translation = nil
        caption.translationEngine = nil
        state.captions.restoreTranslation(from: caption)
    }

    private func segmentState(for source: AudioSource, caption: Caption) -> SegmentTranslationState {
        if let existing = segmentStates[source],
           existing.tracker.segmentID == caption.id,
           existing.tracker.language == caption.sourceLanguage {
            return existing
        }
        segmentStates[source]?.cancelAll()
        let created = SegmentTranslationState(segmentID: caption.id, language: caption.sourceLanguage)
        segmentStates[source] = created
        return created
    }

    private func minimumPreviewChars(language: SpeechLanguage, isCloud: Bool) -> Int {
        if language.usesUnspacedWords { return isCloud ? 7 : 4 }
        return isCloud ? 18 : 10
    }

    private func makeTranslationOptions(
        for caption: Caption, isPreview: Bool, recognitionHint: TranslationOptions.RecognitionHint? = nil
    ) -> TranslationOptions {
        let trimmedGlossary = state.translationGlossary.trimmingCharacters(in: .whitespacesAndNewlines)
        var modelOverride: String? = nil
        if isPreview, activeEngine == .deepseek, state.fastPreviewModel {
            let cfg = state.cloudConfig(for: .deepseek)
            let activeModel = cfg.model.trimmingCharacters(in: .whitespacesAndNewlines)
            let isOfficial = URLComponents(string: cfg.baseURL)?.host?.lowercased() == "api.deepseek.com"
            if isOfficial && activeModel != "deepseek-flash" {
                modelOverride = "deepseek-flash"
            }
        }
        return TranslationOptions(
            isPreview: isPreview,
            speaker: caption.speaker,
            glossary: trimmedGlossary.isEmpty ? nil : trimmedGlossary,
            modelOverride: modelOverride,
            recognitionHint: recognitionHint
        )
    }

    private func launchVolatileTask(
        _ request: TailRequest,
        caption: Caption,
        translator: Translator,
        isCloud: Bool,
        onUpdate: @escaping @MainActor (String, Bool) -> Void,
        onEndWithError: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        let epoch = sessionEpoch
        let (from, to, id) = (caption.sourceLanguage, caption.targetLanguage, caption.id)
        final class StreamGuard {
            let cancelled = OSAllocatedUnfairLock(initialState: false)
            var finished = false
            var maxLen = 0
        }
        let streamGuard = StreamGuard()
        return Task { [weak self] in
            await withTaskCancellationHandler {
                do {
                    try Task.checkCancellation()
                    let result: String
                    if isCloud && self?.state.simultaneousMode == true {
                        let controller = self
                        result = try await translator.translateStream(
                            request.text, from: from, to: to, context: request.context, options: request.options
                        ) { [weak controller] partial in
                            Task { @MainActor in
                                guard !streamGuard.finished, !streamGuard.cancelled.withLock({ $0 }),
                                      partial.count >= streamGuard.maxLen,
                                      let controller, controller.sessionEpoch == epoch,
                                      controller.state.captions.caption(id: id)?.isFinal == false else { return }
                                streamGuard.maxLen = partial.count
                                onUpdate(partial, false)
                            }
                        }
                    } else {
                        result = try await translator.translate(
                            request.text, from: from, to: to, context: request.context, options: request.options
                        )
                    }
                    streamGuard.finished = true
                    guard !Task.isCancelled, let self, self.sessionEpoch == epoch,
                          self.state.captions.caption(id: id)?.isFinal == false else { return }
                    onUpdate(result, true)
                } catch {
                    streamGuard.finished = true
                    guard !Task.isCancelled, let self, self.sessionEpoch == epoch else { return }
                    self.markAppleUnavailableIfNeeded(error, from: from, to: to)
                    onEndWithError()
                }
            } onCancel: {
                streamGuard.cancelled.withLock { $0 = true }
            }
        }
    }

    private func publishStitchedPreview(
        seg: SegmentTranslationState, caption: Caption, isPartial: Bool = false, clearWhenEmpty: Bool = false
    ) {
        guard let current = state.captions.caption(id: caption.id), !current.isFinal else { return }
        let count = seg.streamingClauses.min().map { min($0 + 1, seg.committed.count) } ?? seg.committed.count
        let stitched = ClauseTracker.stitch(
            clauses: seg.clauseTranslations,
            count: count,
            tail: seg.streamingClauses.isEmpty ? seg.displayedTail?.translation : nil,
            targetLanguage: caption.targetLanguage
        )
        guard !stitched.isEmpty else {
            if clearWhenEmpty { invalidatePreview(for: caption.id) }
            return
        }
        if isPartial && !PreviewTiming.canRevealPartial(stitched, over: current.translation) { return }
        let wasStreaming = state.captions.streamingIDs.contains(caption.id)
        guard current.translation != stitched || current.translationEngine != seg.lastEngineID
                || wasStreaming != seg.isStreaming else { return }
        state.captions.setTranslation(stitched, engine: seg.lastEngineID, for: caption.id, isStreaming: seg.isStreaming)
    }

    // MARK: Final translation (polished full sentence + SSE streaming)

    private func finalInput(for caption: Caption, streaming: Bool,
                            recognitionHint: TranslationOptions.RecognitionHint? = nil) -> FinalTranslationInput {
        FinalTranslationInput(text: caption.original, from: caption.sourceLanguage, to: caption.targetLanguage,
                              context: translationContext(before: caption.id),
                              options: makeTranslationOptions(for: caption, isPreview: false, recognitionHint: recognitionHint),
                              streaming: streaming)
    }

    private func takePrefetch(for source: AudioSource, id: UUID) -> PrefetchedFinal? {
        if quietFinalDrafts[source]?.caption.id == id { quietFinalDrafts.removeValue(forKey: source) }
        guard prefetchedFinals[source]?.id == id else { return nil }
        return prefetchedFinals.removeValue(forKey: source)
    }

    private func scheduleFinalPrefetch(_ caption: Caption, previous: Caption?) {
        let source = caption.source
        if state.prefetchCloudFinal, activeEngine.isCloud, caption.sourceLanguage == .chinese {
            if let pending = prefetchedFinals[source], pending.id == caption.id,
               pending.input.text == caption.original { return }
            prefetchedFinals.removeValue(forKey: source)?.task?.cancel()
            if let draft = quietFinalDrafts[source], draft.caption.id == caption.id,
               draft.caption.original == caption.original { return }
            guard prefetchedSegmentIDs[source] != caption.id,
                  caption.original.count >= minimumPreviewChars(language: caption.sourceLanguage, isCloud: true),
                  FinalPrefetchTiming.hasEnoughContext(caption.original) else {
                quietFinalDrafts.removeValue(forKey: source)
                return
            }
            let revisingPunctuation = if let previous, previous.sourceLanguage == caption.sourceLanguage {
                FinalPrefetchTiming.insertsInteriorComma(in: caption.original, after: previous.original)
            } else {
                false
            }
            quietFinalDrafts[source] = (caption, .now, revisingPunctuation)
            return
        }
        quietFinalDrafts.removeValue(forKey: source)
        guard state.cloudLivePreview, state.simultaneousMode, activeEngine.isCloud,
              !isAppleAvailable(from: caption.sourceLanguage, to: caption.targetLanguage),
              FinalTranslationInput.isPrefetchCandidate(caption.original), let cloud = activeCloudTranslator() else {
            prefetchedFinals.removeValue(forKey: source)?.task?.cancel()
            return
        }
        startFinalPrefetch(caption, with: cloud, after: .milliseconds(200))
    }

    private func observeFinalPrefetchLevel(_ level: Float, from source: AudioSource, at now: ContinuousClock.Instant = .now) {
        guard state.prefetchCloudFinal, activeEngine.isCloud, !activeEngine.usesLiveAudio else { return }
        finalPrefetchTiming[source, default: FinalPrefetchTiming()].observe(level: level, at: now)
        guard let draft = quietFinalDrafts[source], !draft.revisingPunctuation,
              finalPrefetchTiming[source]?.canStart(unchangedSince: draft.unchangedSince, at: now) == true else { return }
        quietFinalDrafts.removeValue(forKey: source)
        guard let current = state.captions.caption(id: draft.caption.id), !current.isFinal,
              current.original == draft.caption.original, current.sourceLanguage == .chinese,
              !isLikelyMicEcho(current.original, language: current.sourceLanguage, from: source),
              let cloud = activeCloudTranslator() else { return }
        startFinalPrefetch(current, with: cloud, after: .zero)
    }

    private func startFinalPrefetch(_ caption: Caption, with cloud: CloudTranslator, after delay: Duration) {
        let source = caption.source
        let input = finalInput(for: caption, streaming: state.simultaneousMode)
        if let pending = prefetchedFinals[source] {
            if pending.id == caption.id, pending.input == input, pending.translator === cloud { return }
            prefetchedFinals.removeValue(forKey: source)?.task?.cancel()
        }
        guard prefetchedSegmentIDs[source] != caption.id else { return }
        let pending = PrefetchedFinal(id: caption.id, input: input, translator: cloud)
        prefetchedFinals[source] = pending
        pending.task = Task { [weak self, weak pending] in
            if delay > .zero { try await Task.sleep(for: delay) }
            guard let self, let pending, self.prefetchedFinals[source] === pending else { throw CancellationError() }
            self.prefetchedSegmentIDs[source] = caption.id
            pending.startedAt = .now
            do {
                let text = try await input.translate(with: cloud) { [weak pending] partial in
                    Task { @MainActor in
                        guard let pending, pending.completed == nil,
                              partial.count >= (pending.latestPartial?.count ?? 0) else { return }
                        pending.latestPartial = partial
                        pending.onPartial?(partial)
                    }
                }
                try Task.checkCancellation()
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    pending.completed = (text, .now)
                }
                return text
            } catch {
                pending.failed = true
                throw error
            }
        }
    }

    private func translateFinal(
        _ caption: Caption, finalizedAt: ContinuousClock.Instant,
        recognitionHint: TranslationOptions.RecognitionHint?
    ) {
        let engine = activeEngine
        let appleReady = isAppleAvailable(from: caption.sourceLanguage, to: caption.targetLanguage)
        func requestLocal(isHybridDraft: Bool = false) {
            let input = FinalTranslationInput(text: caption.original, from: caption.sourceLanguage, to: caption.targetLanguage,
                                              context: [], options: .default, streaming: false)
            requestFinal(caption, with: appleTranslator, input: input,
                         finalizedAt: finalizedAt, isHybridDraft: isHybridDraft)
        }

        let prefetched = takePrefetch(for: caption.source, id: caption.id)
        guard engine.isCloud else {
            prefetched?.task?.cancel()
            requestLocal()
            return
        }
        guard let cloud = activeCloudTranslator() else {
            prefetched?.task?.cancel()
            state.statusMessage = TranslatorError.missingAPIKey(engine.displayName).errorDescription
            if appleReady {
                requestLocal()
            } else {
                invalidatePreview(for: caption.id)
                log.setTranslationStatus(.unavailable, for: caption.id)
            }
            return
        }

        let input = finalInput(for: caption, streaming: state.simultaneousMode, recognitionHint: recognitionHint)
        let adopted = prefetched.flatMap {
            $0.startedAt != nil && !$0.failed && $0.translator === cloud && $0.input == input ? $0 : nil
        }
        if adopted == nil { prefetched?.task?.cancel() }
        let launchedHybrid = state.hybridTranslation && appleReady && adopted?.completed == nil
        if launchedHybrid { requestLocal(isHybridDraft: true) }
        let fallback: Translator? = appleReady ? appleTranslator : nil
        requestFinal(caption, with: cloud, input: input, finalizedAt: finalizedAt,
                     fallback: fallback, hasHybridDraft: launchedHybrid, adopted: adopted)
    }

    private func requestFinal(
        _ caption: Caption,
        with translator: Translator,
        input: FinalTranslationInput,
        finalizedAt: ContinuousClock.Instant,
        fallback: Translator? = nil,
        isHybridDraft: Bool = false,
        hasHybridDraft: Bool = false,
        adopted: PrefetchedFinal? = nil
    ) {
        requestSeq += 1
        let seq = requestSeq
        let epoch = sessionEpoch
        let id = caption.id
        let modelLabel = (translator as? CloudTranslator).map {
            let m = $0.config.model.trimmingCharacters(in: .whitespacesAndNewlines)
            return m.isEmpty ? $0.engine.defaultModel : m
        } ?? translator.engineID

        if let completed = adopted?.completed, let startedAt = adopted?.startedAt {
            publishFinal(completed.text, model: modelLabel, engine: translator.engineID, seq: seq, to: caption,
                         finalizedAt: finalizedAt, startedAt: startedAt, completedAt: completed.at)
            return
        }

        let onPartial: @MainActor (String) -> Void = { [weak self] partial in
            guard let self, self.sessionEpoch == epoch, self.finalTasks[seq]?.acceptsPartials == true else { return }
            let startedThisSeq = self.appliedSeq[id] == seq
            if !startedThisSeq, !PreviewTiming.canRevealPartial(
                partial, over: self.state.captions.caption(id: id)?.translation
            ) { return }
            self.apply(partial, engine: translator.engineID, seq: seq, to: caption, isStreaming: true)
        }
        let task = Task { [weak self] in
            defer {
                adopted?.task?.cancel()
                if let self, self.finalTasks.removeValue(forKey: seq) != nil, self.sessionEpoch == epoch,
                   self.completedTranslations[id] == nil,
                   !self.finalTasks.values.contains(where: { $0.captionID == id }) {
                    self.invalidatePreview(for: id)
                    self.log.setTranslationStatus(.unavailable, for: id)
                }
            }
            do {
                try Task.checkCancellation()
                let startedAt = adopted?.startedAt ?? .now
                let out: String
                if let adopted, let inFlight = adopted.task {
                    adopted.onPartial = onPartial
                    if let latest = adopted.latestPartial { onPartial(latest) }
                    out = try await withTaskCancellationHandler {
                        try await inFlight.value
                    } onCancel: {
                        inFlight.cancel()
                    }
                } else {
                    out = try await input.translate(with: translator) { partial in
                        Task { @MainActor in onPartial(partial) }
                    }
                }
                guard !Task.isCancelled, let self, self.sessionEpoch == epoch else { return }
                if isHybridDraft {
                    self.apply(out, engine: translator.engineID, seq: seq, to: caption, isStreaming: false)
                } else {
                    self.publishFinal(out, model: modelLabel, engine: translator.engineID, seq: seq, to: caption,
                                      finalizedAt: finalizedAt, startedAt: startedAt, completedAt: adopted?.completed?.at ?? .now)
                }
            } catch is CancellationError {
                self?.restoreInterruptedDraft(seq: seq, id: id)
            } catch {
                guard !Task.isCancelled, let self, self.sessionEpoch == epoch else { return }
                self.finalTasks[seq]?.acceptsPartials = false
                self.restoreInterruptedDraft(seq: seq, id: id)
                self.markAppleUnavailableIfNeeded(error, from: input.from, to: input.to)
                if !isHybridDraft, self.state.captions.caption(id: id)?.isFinal == true {
                    let msg = error.localizedDescription
                    self.lastTranslationError = msg
                    self.state.statusMessage = msg
                }
                guard let fallback else { return }
                // Only a whole-sentence request can supply the fallback. The visible subtitle
                // may still contain a clause preview from before recognition finalized.
                if hasHybridDraft, self.completedTranslations[id] != nil
                    || self.finalTasks.contains(where: { $0.key != seq && $0.value.captionID == id }) { return }
                let startedAt = ContinuousClock.now
                if let out = try? await fallback.translate(input.text, from: input.from, to: input.to, context: []) {
                    guard !Task.isCancelled, self.sessionEpoch == epoch else { return }
                    self.publishFinal(out, model: fallback.engineID, engine: fallback.engineID, seq: seq, to: caption,
                                      finalizedAt: finalizedAt, startedAt: startedAt, completedAt: .now)
                }
            }
        }
        finalTasks[seq] = PendingTranslation(captionID: id, task: task)
    }

    private func publishFinal(
        _ text: String, model: String, engine: String, seq: UInt64, to caption: Caption,
        finalizedAt: ContinuousClock.Instant, startedAt: ContinuousClock.Instant, completedAt: ContinuousClock.Instant
    ) {
        guard apply(text, engine: engine, seq: seq, to: caption, isStreaming: false) else { return }
        let timing = FinalTranslationTiming(
            model: model, recognitionFinalAt: finalizedAt, requestStartedAt: startedAt,
            requestCompletedAt: completedAt, publishedAt: .now
        )
        diagnostics.lastFinalTranslation = timing
        EchoLog.translation.info("Final published source=\(caption.source.rawValue, privacy: .public) engine=\(engine, privacy: .public) translationMs=\(timing.requestMs) asrToPublishMs=\(timing.recognitionToPublishedMs) prefetchLeadMs=\(timing.prefetchLeadMs ?? -1)")
    }

    private func restoreInterruptedDraft(seq: UInt64, id: UUID) {
        guard appliedSeq[id] == seq, let draft = finalTasks[seq]?.draftBeforeStreaming else { return }
        state.captions.restoreTranslation(from: draft)
        finalTasks[seq]?.draftBeforeStreaming = nil
        appliedSeq.removeValue(forKey: id)
    }

    @discardableResult
    private func apply(_ translation: String, engine: String, seq: UInt64, to caption: Caption, isStreaming: Bool) -> Bool {
        let out = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        let id = caption.id
        guard !out.isEmpty else {
            if !isStreaming { restoreInterruptedDraft(seq: seq, id: id) }
            return false
        }
        let prev = appliedSeq[id] ?? 0
        if seq < prev {
            if !isStreaming, var draft = finalTasks[prev]?.draftBeforeStreaming {
                draft.translation = out
                draft.translationEngine = engine
                finalTasks[prev]?.draftBeforeStreaming = draft
                completedTranslations[id] = out
                if state.saveTranscripts { log.updateTranslation(for: draft) }
            }
            return false
        }
        if seq == prev {
            // Only accept same-seq updates while this seq is actively streaming (blocks late partials after finish).
            guard state.captions.streamingIDs.contains(id) else { return false }
            if isStreaming, let existingLen = state.captions.caption(id: id)?.translation?.count,
               out.count < existingLen {
                return false
            }
        }
        if isStreaming, seq != prev {
            guard let draft = state.captions.caption(id: id) else { return false }
            finalTasks[seq]?.draftBeforeStreaming = draft
        }
        appliedSeq[id] = seq

        if !isStreaming, let err = lastTranslationError, state.statusMessage == err,
           engine == activeEngine.rawValue {
            state.statusMessage = nil
            lastTranslationError = nil
        }

        state.captions.setTranslation(out, engine: engine, for: id, isStreaming: isStreaming)
        let publishedCaption = isStreaming ? nil : state.captions.caption(id: id)
        // Persist to TranscriptLog only once a translation finishes (avoid disk churn per token).
        if !isStreaming {
            completedTranslations[id] = out
            if state.saveTranscripts {
                var translated = publishedCaption ?? caption
                translated.translation = out
                translated.translationEngine = engine
                log.updateTranslation(for: translated)
            }
            if let primary = overlapOriginals[caption.source]?.first(where: { $0.id == id }) {
                removeSupersededOverlap(by: primary.line, from: caption.source)
            }
        }
        if appliedSeq.count > 1000 {
            appliedSeq = appliedSeq.filter { state.captions.caption(id: $0.key) != nil }
            completedTranslations = completedTranslations.filter { state.captions.caption(id: $0.key) != nil }
        }
        if cloudContextExcludedIDs.count > 1000 {
            cloudContextExcludedIDs = cloudContextExcludedIDs.filter { state.captions.caption(id: $0) != nil }
        }
        return isStreaming || publishedCaption != nil
    }

    private func translationContext(before id: UUID, limit: Int = 6) -> [TranslationContextLine] {
        state.captions.captions(before: id).reversed().lazy
            .filter { $0.isFinal && !$0.isOverlapSupplement && !self.cloudContextExcludedIDs.contains($0.id) }
            .prefix(limit)
            .reversed()
            .map {
                TranslationContextLine(speaker: $0.speaker, original: $0.original, translation: completedTranslations[$0.id])
            }
    }

    private func currentEngineDescription() -> String {
        let engine = activeEngine
        guard engine.isCloud, !engine.usesLiveAudio else { return engine.displayName }
        return "\(engine.displayName) (\(state.cloudConfig(for: engine).model))"
    }

    private func beginTranscript() {
        let speakers = AudioSource.allCases.filter(state.isEnabled).map { source in
            let sel = state.languageSelection(for: source)
            let primary = sel.concrete ?? sel.bilingualPair?.primary ?? .chinese
            return SpeakerInfo(source: source, name: state.speakerName(for: source),
                               language: primary, targetLanguage: state.targetLanguage(for: source, recognizedAs: primary),
                               selection: sel, automaticTarget: state.targetLanguageSelection(for: source) == .auto)
        }
        log.beginSession(speakers: speakers, engine: currentEngineDescription(), route: state.effectiveRoute.displayName)
    }
}
