import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct ReadinessSample: Equatable {
    let source: LanguageSelection
    let target: LanguageSelection
    let engine: TranslationEngine
    private let configuration: CloudEngineConfig?
    private let keyRevision: Int

    @MainActor
    init(state: AppState) {
        engine = state.translationEngine
        configuration = engine.isCloud ? state.cloudConfig(for: engine) : nil
        keyRevision = state.apiKeyRevision(for: engine)
        let checkSource = Self.preferredCheckSource(in: state)
        (source, target) = Self.direction(from: state.languageSelection(for: checkSource),
                                          to: state.targetLanguageSelection(for: checkSource))
    }

    @MainActor
    private static func preferredCheckSource(in state: AppState) -> AudioSource {
        let enabled = AudioSource.allCases.filter(state.isEnabled)
        let candidates = enabled.isEmpty ? AudioSource.allCases : enabled
        // Prefer validating any source configured with a non-zh/en Tier-1 language so missing language packs surface early.
        if let multilingualSource = candidates.first(where: { src in
            !LanguageCapabilities.doubaoSupports(
                source: state.languageSelection(for: src),
                target: state.targetLanguageSelection(for: src)
            )
        }) {
            return multilingualSource
        }
        return state.micEnabled ? .microphone : .system
    }

    var text: String {
        guard let language = source.concrete else { return "" }
        switch language.languageCode {
        case "zh":
            return language.translationLanguage.maximalIdentifier.contains("Hant")
                ? "大家好，我們現在開始今天的會議。"
                : "大家好，我们现在开始会议。"
        case "en":
            return "Hello everyone, let's get started with today's meeting."
        case "ja":
            return "皆さん、こんにちは。本日の会議を始めましょう。"
        case "ko":
            return "여러분 안녕하세요, 오늘 회의를 시작하겠습니다."
        case "fr":
            return "Bonjour à tous, commençons la réunion d'aujourd'hui."
        case "de":
            return "Hallo zusammen, fangen wir mit der heutigen Besprechung an."
        case "es":
            return "Hola a todos, empecemos con la reunión de hoy."
        default:
            return Date(timeIntervalSinceReferenceDate: 0)
                .formatted(.dateTime.weekday(.wide).month(.wide).day().year().locale(language.locale))
        }
    }

    private static func direction(
        from configuredSource: LanguageSelection, to configuredTarget: LanguageSelection
    ) -> (LanguageSelection, LanguageSelection) {
        if let concreteSource = configuredSource.concrete {
            let targetLang = configuredTarget.concrete ?? concreteSource.counterpart
            let safeTarget = concreteSource.matchesTranslationLanguage(targetLang)
                ? concreteSource.counterpart
                : targetLang
            return (configuredSource, LanguageSelection(language: safeTarget))
        }

        let pair = configuredSource.bilingualPair ?? .chineseEnglish
        if pair.isDefaultChineseEnglish {
            if configuredTarget.concrete?.isChinese == true {
                return (.english, configuredTarget)
            }
            let target = configuredTarget.concrete?.isChinese == false ? configuredTarget : .english
            return (.chinese, target)
        }

        // For non-zh/en bilingual pairs (e.g. 中⇄日, 英⇄日, 中⇄韩, 英⇄法), test the secondary (foreign) leg first
        // unless the explicit target matches `pair.secondary`.
        let chosenSource: SpeechLanguage
        if let explicitTarget = configuredTarget.concrete {
            chosenSource = pair.secondary.matchesTranslationLanguage(explicitTarget) ? pair.primary : pair.secondary
        } else {
            chosenSource = pair.secondary
        }
        let resolvedTarget = configuredTarget.concrete ?? pair.counterpart(of: chosenSource)
        return (
            LanguageSelection(language: chosenSource),
            LanguageSelection(language: resolvedTarget)
        )
    }
}

struct SessionReadinessView: View {
    static let seenKey = "hasSeenSessionReadiness"

    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @AppStorage(SessionReadinessView.seenKey) private var hasSeen = false
    @Binding var settingsSection: SettingsSection
    @State private var audioStatus: [AudioSource: (text: String, pane: Permissions.PrivacyPane?)] = [:]
    @State private var micStatus = Permissions.microphoneStatus
    @State private var checkingSource: AudioSource?
    @State private var audioTask: Task<Void, Never>?
    @State private var sampleTask: Task<Void, Never>?
    @State private var sampleResult: String?
    @State private var sampleError: String?
    @State private var sampleErrorSection: SettingsSection?
    @State private var showsReport = false

    private var isDoubao: Bool { state.translationEngine == .doubao }
    private var sampleEngine: TranslationEngine { QuickTextTranslation.provider(for: state.translationEngine) }

    private var hasDoubaoIncompatibleDirection: Bool {
        guard isDoubao else { return false }
        let enabled = AudioSource.allCases.filter(state.isEnabled)
        let checked = enabled.isEmpty ? AudioSource.allCases : enabled
        return checked.contains { source in
            !LanguageCapabilities.doubaoSupports(
                source: state.languageSelection(for: source),
                target: state.targetLanguageSelection(for: source)
            )
        }
    }

    private var engineStatus: String? {
        let engine = state.translationEngine
        if isDoubao && hasDoubaoIncompatibleDirection {
            return L10n.tr("豆包同传仅支持中英互译")
        }
        guard engine.isCloud else { return nil }
        let config = state.cloudConfig(for: engine)
        guard let key = KeychainStore.apiKey(for: engine, baseURL: config.baseURL),
              !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return L10n.tr("未配置密钥") }
        return config.isReady(for: engine, apiKey: key) ? L10n.tr("已就绪") : L10n.tr("请检查 Base URL 和模型名称")
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(L10n.tr("会前检查"))
                    .font(.system(size: 25, weight: .semibold))
                    .tracking(-0.4)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.bottom, 2)

                VStack(alignment: .leading, spacing: 8) {
                    ForEach(AudioSource.allCases) { source in
                        ReadinessAudioSourceRow(
                            source: source,
                            statusText: audioStatus[source]?.text,
                            privacyPane: audioStatus[source]?.pane,
                            isCheckingThisSource: checkingSource == source,
                            onOpenAudioSettings: { showSettings(.audio) },
                            onCheckAudio: { checkAudio(source) }
                        )
                    }
                }
                .padding(10)
                .background(EchoPanelPalette.console, in: .rect(cornerRadius: PanelMetrics.groupRadius))

                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(state.translationEngine.displayName)
                            .font(.headline)
                            .accessibilityLabel(L10n.tr("翻译引擎，%@", state.translationEngine.displayName))
                        if let engineStatus {
                            Text(engineStatus)
                                .font(.caption)
                                .foregroundStyle(EchoPanelPalette.detailInk)
                        }
                    }
                    Spacer()
                    if hasDoubaoIncompatibleDirection {
                        Button(L10n.tr("切换引擎")) {
                            switchToMultilingualEngine()
                        }
                        .buttonStyle(EchoButtonStyle())
                    }
                    Button(L10n.tr("语言设置")) { showSettings(.language) }.buttonStyle(EchoButtonStyle(.quiet))
                    Button(L10n.tr("翻译设置")) { showSettings(.translation) }.buttonStyle(EchoButtonStyle(.quiet))
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(EchoPanelPalette.module, in: .rect(cornerRadius: PanelMetrics.groupRadius))

                VStack(alignment: .leading, spacing: 8) {
                    let spec = ReadinessSample(state: state)
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(isDoubao ? L10n.tr("豆包同传连接") : (sampleEngine.isCloud ? L10n.tr("云端试译") : L10n.tr("离线试译")))
                                .font(.headline)
                            if !isDoubao {
                                Text("\(spec.source.displayName) → \(spec.target.displayName)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button(
                            isDoubao
                                ? (sampleTask == nil ? L10n.tr("测试连接") : L10n.tr("测试中…"))
                                : (sampleTask == nil ? L10n.tr("试译") : L10n.tr("试译中…")),
                            action: testSample
                        )
                        .disabled(sampleTask != nil)
                        .buttonStyle(EchoButtonStyle())
                    }
                    if isDoubao && hasDoubaoIncompatibleDirection {
                        Text(L10n.tr("当前语向使用本地识别"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else if !isDoubao {
                        Text(spec.text).font(.system(size: 15))
                    }
                    if let sampleResult {
                        Text(sampleResult)
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(EchoPanelPalette.transcriptTitle)
                            .textSelection(.enabled)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(EchoPanelPalette.transcript, in: .rect(cornerRadius: PanelMetrics.tileRadius))
                    } else if let sampleError {
                        HStack(alignment: .top, spacing: 12) {
                            Text(sampleError).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if let sampleErrorSection {
                                Button(sampleErrorSection == .translation ? L10n.tr("接口设置") : L10n.tr("语言设置")) {
                                    showSettings(sampleErrorSection)
                                }
                                .buttonStyle(EchoButtonStyle(.quiet))
                            }
                        }
                    }
                }
                .padding(14)
                .background(EchoPanelPalette.module, in: .rect(cornerRadius: PanelMetrics.groupRadius))

                HStack {
                    Button(L10n.tr("预览诊断报告")) { showsReport = true }.buttonStyle(EchoButtonStyle(.quiet))
                    Spacer()
                    if !state.isRunning {
                        Button(state.isStarting ? L10n.tr("正在启动…") : L10n.tr("开始翻译")) {
                            dismissWindow(id: WindowID.readiness)
                            SessionController.shared.toggle()
                        }
                        .disabled(state.isStarting || state.isStopping || state.isCheckingAudio || (!state.micEnabled && !state.systemEnabled))
                        .buttonStyle(EchoButtonStyle(.prominent))
                    }
                    Button(L10n.tr("完成")) { dismissWindow(id: WindowID.readiness) }
                        .keyboardShortcut(.defaultAction)
                        .buttonStyle(EchoButtonStyle())
                }
            }
            .frame(maxWidth: 680)
            .padding(22)
            .frame(maxWidth: .infinity)
        }
        .frame(minWidth: 510, minHeight: 388)
        .echoWorkspaceStyle()
        .onAppear {
            hasSeen = true
            refreshMicrophoneCheck()
        }
        .onDisappear {
            audioTask?.cancel()
            sampleTask?.cancel()
            sampleTask = nil
        }
        .onChange(of: state.micEnabled) { resetAudioCheck(.microphone) }
        .onChange(of: state.systemEnabled) { resetAudioCheck(.system) }
        .onChange(of: state.micDeviceUID) { resetAudioCheck(.microphone) }
        .onChange(of: state.systemAudioAppBundleID) { resetAudioCheck(.system) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshMicrophoneCheck()
        }
        .onChange(of: ReadinessSample(state: state)) {
            sampleTask?.cancel()
            sampleTask = nil
            sampleResult = nil
            sampleError = nil
        }
        .sheet(isPresented: $showsReport) { DiagnosticReportPreview(state: state) }
    }

    private func switchToMultilingualEngine() {
        let fallback = LanguageCapabilities.preferredMultilingualEngine(in: state)
        state.cancelCloudSetup()
        state.translationEngine = fallback
        SessionController.shared.applyTranslationSettingsChange()
    }

    private func resetAudioCheck(_ source: AudioSource) {
        if checkingSource == source { audioTask?.cancel() }
        audioStatus[source] = nil
    }

    private func refreshMicrophoneCheck() {
        let status = Permissions.microphoneStatus
        guard status != micStatus else { return }
        micStatus = status
        guard audioStatus[.microphone] != nil, checkingSource != .microphone else { return }
        if status == .denied || status == .restricted {
            let issue = AudioSourceIssue.microphoneAccess(status)
            audioStatus[.microphone] = (issue.message, issue.privacyPane)
        } else {
            audioStatus[.microphone] = nil
        }
    }

    private func checkAudio(_ source: AudioSource) {
        guard state.isEnabled(source), !state.isRunning, !state.isStarting, !state.isStopping, !state.isCheckingAudio else { return }
        state.isCheckingAudio = true
        checkingSource = source
        audioStatus[source] = (source == .microphone ? L10n.tr("请对麦克风说话") : L10n.tr("请播放一段声音"), nil)
        audioTask = Task { @MainActor in
            defer {
                state.isCheckingAudio = false
                checkingSource = nil
                audioTask = nil
            }
            do {
                try Task.checkCancellation()
                if source == .microphone {
                    let granted = await Permissions.requestMicrophone()
                    try Task.checkCancellation()
                    micStatus = Permissions.microphoneStatus
                    guard granted else { throw AudioSourceIssue.microphoneAccess(micStatus) }
                }
                guard state.isEnabled(source) else { return }
                let signal = try await ReadinessAudioProbe.seesSignal(from: source, deviceUID: state.micDeviceUID,
                                                                     bundleID: state.systemAudioAppBundleID)
                try Task.checkCancellation()
                if source == .microphone {
                    micStatus = Permissions.microphoneStatus
                    guard micStatus == .authorized else { throw AudioSourceIssue.microphoneAccess(micStatus) }
                }
                if signal {
                    audioStatus[source] = (L10n.tr("检测到音频"), nil)
                } else if source == .system {
                    audioStatus[source] = (L10n.tr("未检测到声音，请检查播放和系统录音权限"), .systemAudio)
                } else {
                    audioStatus[source] = (L10n.tr("未检测到声音，请检查麦克风后重试"), nil)
                }
            } catch is CancellationError {
                audioStatus[source] = nil
            } catch {
                guard !Task.isCancelled else { return }
                audioStatus[source] = (error.localizedDescription, (error as? AudioSourceIssue)?.privacyPane)
            }
        }
    }

    private func testSample() {
        guard sampleTask == nil else { return }
        sampleError = nil
        sampleResult = nil
        let spec = ReadinessSample(state: state)
        sampleTask = Task { @MainActor in
            defer { if !Task.isCancelled { sampleTask = nil } }
            guard !Task.isCancelled, spec == ReadinessSample(state: state) else { return }
            do {
                let result: String
                if spec.engine == .doubao {
                    let config = state.cloudConfig(for: .doubao)
                    guard let key = KeychainStore.apiKey(for: .doubao, baseURL: config.baseURL)?
                        .trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
                        sampleErrorSection = .translation
                        sampleError = L10n.tr("豆包同传缺少 API Key。")
                        return
                    }
                    try await DoubaoInterpretation.checkConnection(apiKey: key)
                    result = L10n.tr("豆包同传连接正常")
                } else {
                    result = try await QuickTextTranslation.translate(
                        spec.text, from: spec.source, to: spec.target, state: state,
                        engine: spec.engine, useGlossary: false
                    ).text
                }
                guard !Task.isCancelled, spec == ReadinessSample(state: state) else { return }
                sampleResult = result
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, spec == ReadinessSample(state: state) else { return }
                sampleErrorSection = spec.engine == .doubao ? .translation
                    : QuickTextTranslation.configurationDestination(for: error).map {
                        $0 == .cloud ? .translation : .language
                    }
                sampleError = error.localizedDescription
            }
        }
    }

    private func showSettings(_ section: SettingsSection) {
        settingsSection = section
        showWorkspaceWindow(WindowID.settings, with: openWindow)
    }
}

private struct ReadinessAudioSourceRow: View {
    @Environment(AppState.self) private var state

    let source: AudioSource
    let statusText: String?
    let privacyPane: Permissions.PrivacyPane?
    let isCheckingThisSource: Bool
    let onOpenAudioSettings: () -> Void
    let onCheckAudio: () -> Void

    private var directionSummary: String {
        let src = state.languageSelection(for: source)
        let tgt = state.targetLanguageSelection(for: source)
        if let pair = src.bilingualPair {
            if tgt == .auto {
                return pair.displayName
            }
            if let explicit = tgt.concrete {
                return L10n.tr("自动 (%@/%@) → %@", pair.primary.compactSymbol, pair.secondary.compactSymbol, explicit.displayName)
            }
        }
        if let concrete = src.concrete {
            let resolvedTarget = tgt.concrete ?? concrete.counterpart
            return "\(concrete.displayName) → \(resolvedTarget.displayName)"
        }
        return src.displayName
    }

    var body: some View {
        let enabled = state.isEnabled(source)
        let running = state.isRunning || state.isStarting || state.isStopping
        let hasLiveSignal = enabled && running && (source == .microphone ? state.micLevel : state.systemLevel) > 0.025
        let audioState = !enabled ? L10n.tr("已关闭") : (hasLiveSignal ? L10n.tr("检测到音频") : (statusText ?? L10n.tr("等待检测")))

        HStack(spacing: 9) {
            Image(systemName: source.symbolName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(EchoPanelPalette.iconInk)
                .frame(width: 19)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(source.displayName).font(.subheadline.weight(.semibold))
                if enabled {
                    Text(directionSummary)
                        .font(.caption)
                        .foregroundStyle(EchoPanelPalette.detailInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 3)
            Text(audioState)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(hasLiveSignal ? EchoPanelPalette.liveDot : EchoPanelPalette.detailInk)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
            if !enabled {
                Button(L10n.tr("启用")) {
                    if source == .microphone {
                        state.micEnabled = true
                    } else {
                        state.systemEnabled = true
                    }
                    SessionController.shared.applySettingsChange()
                }
                .buttonStyle(EchoButtonStyle())
            }
            if enabled, !running, let privacyPane {
                Button(L10n.tr("检查权限")) { Permissions.openPrivacySettings(privacyPane) }
                    .buttonStyle(EchoButtonStyle(.quiet))
            } else {
                Button(L10n.tr("音频设置"), action: onOpenAudioSettings).buttonStyle(EchoButtonStyle(.quiet))
            }
            Button(isCheckingThisSource ? L10n.tr("检测中…") : L10n.tr("检测音频"), action: onCheckAudio)
                .disabled(!enabled || running || state.isCheckingAudio)
                .buttonStyle(EchoButtonStyle())
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .background(EchoPanelPalette.channel, in: .rect(cornerRadius: PanelMetrics.tileRadius))
    }
}

private struct DiagnosticReportPreview: View {
    let state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var includeDetails = false
    @State private var status: String?

    private var report: String {
        PipelineDiagnostics.shared.formattedReport(state: state, includeDeviceAndEventDetails: includeDetails)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("诊断报告")).font(.headline)
            Toggle(L10n.tr("包含设备名称、发声应用和运行事件"), isOn: $includeDetails)
            ScrollView {
                Text(report).font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(10)
            .background(EchoPanelPalette.module, in: .rect(cornerRadius: PanelMetrics.tileRadius))
            if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button(L10n.tr("关闭")) { dismiss() }
                Spacer()
                Button(L10n.tr("复制")) {
                    status = QuickTranslationClipboard.copyGeneratedText(report) ? L10n.tr("已复制") : L10n.tr("复制失败")
                }
                Button(L10n.tr("导出…"), action: export)
            }
            .buttonStyle(EchoButtonStyle())
        }
        .padding(18)
        .frame(width: 565, height: 360)
        .echoWorkspaceStyle()
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "EchoLens-Diagnostics.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try report.write(to: url, atomically: true, encoding: .utf8) }
        catch { status = L10n.tr("导出失败：%@", error.localizedDescription) }
    }
}
