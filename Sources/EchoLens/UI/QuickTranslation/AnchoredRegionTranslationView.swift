import AppKit
import Observation
import SwiftUI

// MARK: - Anchored Region Translation Model

@MainActor
@Observable
final class AnchoredRegionTranslationModel {
    enum Mode: Equatable, Sendable {
        case capture
        case permissionRequired
        case captureFailed
    }

    private let state: AppState
    @ObservationIgnored private var activeWorkTask: Task<Void, Never>?
    @ObservationIgnored private var editDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var requestGeneration = 0
    @ObservationIgnored private var isComposing = false

    private(set) var mode: Mode = .capture
    private(set) var thumbnail: QuickTranslationImage?
    private(set) var captureScale: CGFloat = 2.0
    private(set) var initialOCRText = ""
    private(set) var recognizedLineCount = 0
    var sourceText = ""
    var isSourceDrawerExpanded = false
    var isPinned = false

    private(set) var isRecognizingOCR = false
    private(set) var isTranslating = false
    private(set) var isEmptyOCR = false
    private(set) var streamingText: String?
    private var completedResult: QuickTextTranslation.Result?
    private(set) var result: QuickTextTranslation.Result? {
        get { phrasebook.current(completedResult, original: sourceText) }
        set { completedResult = newValue }
    }
    private(set) var activeStreamMetadata: (source: SpeechLanguage, target: SpeechLanguage, engine: TranslationEngine)?
    private(set) var failure: String?
    private(set) var configurationDestination: QuickTextTranslation.ConfigurationDestination?
    private(set) var didCopyTranslation = false
    private(set) var didCopySource = false
    private(set) var feedbackMessage: String?
    private(set) var editorFocusRequest = 0

    init(state: AppState? = nil) {
        let state = state ?? .shared
        self.state = state
        self.source = state.quickSourceLanguage
        self.target = state.quickTargetLanguage
    }

    // Keep a pinned result and its language label together as other windows change preferences.
    private(set) var source: LanguageSelection
    private(set) var target: LanguageSelection
    var configuredEngine: TranslationEngine { QuickTextTranslation.provider(for: state.quickTranslationEngine) }
    var phrasebook: QuickPhrasebook { state.quickPhrasebook }
    func reportPhraseError(_ message: String) { feedbackMessage = message }

    var isSourceEdited: Bool {
        let currentTrimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        let initialTrimmed = initialOCRText.trimmingCharacters(in: .whitespacesAndNewlines)
        if initialTrimmed.isEmpty {
            return !currentTrimmed.isEmpty
        }
        return currentTrimmed != initialTrimmed
    }

    var displayTranslationText: String? {
        if let text = result?.text, !text.isEmpty { return text }
        if let partial = streamingText, !partial.isEmpty { return partial }
        return nil
    }

    var canFixInSettings: Bool { configurationDestination != nil }

    func presentCaptureIssue(_ mode: Mode) {
        didDismiss()
        self.mode = mode
    }

    func beginCaptureSession(croppedImage: CGImage, scale: CGFloat) {
        cancelAllWork()
        mode = .capture
        source = state.quickSourceLanguage
        target = state.quickTargetLanguage
        thumbnail = QuickTranslationImage(cgImage: croppedImage)
        captureScale = max(scale, 1.0)
        initialOCRText = ""
        sourceText = ""
        recognizedLineCount = 0
        isSourceDrawerExpanded = false
        isEmptyOCR = false
        isComposing = false
        resetTranslationOutputs()

        requestGeneration &+= 1
        let generation = requestGeneration
        let currentSource = source
        let currentTarget = target
        let captureEngine = configuredEngine
        isRecognizingOCR = true

        activeWorkTask = Task { [weak self] in
            do {
                let output = try await LayoutAwareOCR.recognize(
                    croppedImage,
                    source: currentSource,
                    target: currentTarget
                )
                guard let self, self.isCurrent(generation) else { return }
                self.isRecognizingOCR = false
                self.initialOCRText = output.text
                self.sourceText = output.text
                self.recognizedLineCount = output.lineCount

                let trimmed = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    self.isEmptyOCR = true
                    self.activeWorkTask = nil
                    return
                }

                guard captureEngine == self.configuredEngine else {
                    self.activeWorkTask = nil
                    return
                }
                await self.runTranslationPipeline(text: trimmed, generation: generation)
            } catch is CancellationError {
                return
            } catch {
                guard let self, self.isCurrent(generation) else { return }
                self.isRecognizingOCR = false
                self.isTranslating = false
                self.activeWorkTask = nil
                self.failure = error.localizedDescription
            }
        }
    }

    func toggleSourceDrawer() {
        guard mode == .capture, !isRecognizingOCR else { return }
        isSourceDrawerExpanded.toggle()
        if isSourceDrawerExpanded {
            editorFocusRequest &+= 1
        }
    }

    func togglePin() {
        isPinned.toggle()
    }

    func didEditSourceText(_ newText: String, isComposing: Bool) {
        guard mode == .capture else { return }
        guard self.isComposing != isComposing || sourceText != newText else { return }
        self.isComposing = isComposing
        sourceText = newText
        // Invalidate queued streaming callbacks as soon as editing starts, including IME composition.
        cancelAllWork()
        resetTranslationOutputs()

        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        isEmptyOCR = trimmed.isEmpty && initialOCRText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        guard !isComposing else { return }
        guard !trimmed.isEmpty else { return }

        // Debounce 280 ms and re-run translation without re-running OCR.
        let engine = configuredEngine
        editDebounceTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(280))
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.editDebounceTask = nil
            guard self.configuredEngine == engine else { return }
            self.translateEditedTextNow()
        }
    }

    func translateEditedTextNow() {
        guard mode == .capture, !isRecognizingOCR, !isComposing else { return }
        editDebounceTask?.cancel()
        editDebounceTask = nil
        activeWorkTask?.cancel()
        activeWorkTask = nil

        let trimmed = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            resetTranslationOutputs()
            if initialOCRText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                isEmptyOCR = true
            }
            return
        }

        isEmptyOCR = false
        resetTranslationOutputs()
        requestGeneration &+= 1
        let generation = requestGeneration
        let engine = configuredEngine
        activeWorkTask = Task { [weak self] in
            guard let self, self.isCurrent(generation), self.configuredEngine == engine else { return }
            await self.runTranslationPipeline(text: trimmed, generation: generation)
        }
    }

    func setDirection(source newSource: LanguageSelection, target newTarget: LanguageSelection) {
        guard source != newSource || target != newTarget else { return }
        let recognitionScriptChanged = !isSourceEdited && (source != newSource
            || (source.isAutomatic && target.isAutomatic != newTarget.isAutomatic))
        source = newSource
        target = newTarget
        state.quickSourceLanguage = newSource
        state.quickTargetLanguage = newTarget

        guard mode == .capture else { return }
        if recognitionScriptChanged, let cgImage = thumbnail?.cgImage {
            let preservePin = isPinned
            let preserveDrawer = isSourceDrawerExpanded
            beginCaptureSession(croppedImage: cgImage, scale: captureScale)
            isPinned = preservePin
            isSourceDrawerExpanded = preserveDrawer
        } else {
            translateEditedTextNow()
        }
    }

    func invalidateIfEngineChanged() {
        guard mode == .capture, !isRecognizingOCR else { return }
        // Never resubmit an existing selection to a different provider without a new action.
        cancelAllWork()
        resetTranslationOutputs()
    }

    @discardableResult
    func copyTranslation(to pasteboard: NSPasteboard = .general) -> Bool {
        guard let result, result.engine == configuredEngine, !isTranslating else { return false }
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return false
        }
        pasteboard.clearContents()
        let wrote = pasteboard.setString(text, forType: .string)
        didCopyTranslation = wrote
        feedbackMessage = wrote ? nil : "未能写入剪贴板，请重试"
        return wrote
    }

    @discardableResult
    func copySource(to pasteboard: NSPasteboard = .general) -> Bool {
        let text = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        pasteboard.clearContents()
        let wrote = pasteboard.setString(text, forType: .string)
        didCopySource = wrote
        feedbackMessage = wrote ? "已复制原文" : "未能写入剪贴板，请重试"
        return wrote
    }

    func cancelAllWork() {
        requestGeneration &+= 1
        streamingText = nil
        activeStreamMetadata = nil
        editDebounceTask?.cancel()
        editDebounceTask = nil
        activeWorkTask?.cancel()
        activeWorkTask = nil
        isRecognizingOCR = false
        isTranslating = false
    }

    func didDismiss() {
        cancelAllWork()
        isComposing = false
        thumbnail = nil
        initialOCRText = ""
        sourceText = ""
        recognizedLineCount = 0
        isSourceDrawerExpanded = false
        isEmptyOCR = false
        resetTranslationOutputs()
    }

    private func resetTranslationOutputs() {
        streamingText = nil
        result = nil
        activeStreamMetadata = nil
        failure = nil
        configurationDestination = nil
        didCopyTranslation = false
        didCopySource = false
        feedbackMessage = nil
    }

    private func isCurrent(_ generation: Int) -> Bool {
        !Task.isCancelled && requestGeneration == generation
    }

    private func runTranslationPipeline(text: String, generation: Int) async {
        let engine = configuredEngine
        let currentSource = source
        let currentTarget = target
        isTranslating = true

        do {
            try Task.checkCancellation()
            let resolved = try await QuickTextTranslation.resolveRequest(
                text, from: currentSource, to: currentTarget, engine: engine
            )
            guard isCurrent(generation), configuredEngine == engine else { return }
            activeStreamMetadata = (resolved.source, resolved.target, engine)
            let translated = try await QuickTextTranslation.translate(
                resolved, state: state, engine: engine, useSavedPhrases: true
            ) { [weak self] partial in
                Task { @MainActor [weak self] in
                    guard let self, self.isCurrent(generation), self.isTranslating,
                          self.configuredEngine == engine else { return }
                    self.streamingText = partial
                }
            }
            guard isCurrent(generation), configuredEngine == engine else { return }
            result = translated
            streamingText = nil
            isTranslating = false
            activeWorkTask = nil
        } catch is CancellationError {
            return
        } catch {
            guard isCurrent(generation) else { return }
            isTranslating = false
            streamingText = nil
            activeWorkTask = nil
            let providerFailure = QuickTextTranslation.providerFailure(for: error)
            if (error as? QuickTextTranslation.ValidationError) == .inputTooLong {
                failure = "选区文字超过 \(QuickTextTranslation.maximumCharacters) 字"
            } else {
                failure = providerFailure?.errorDescription ?? error.localizedDescription
            }
            configurationDestination = providerFailure?.destination
        }
    }
}

// MARK: - Anchored Region Translation View

struct AnchoredRegionTranslationView: View {
    static let cardWidth: CGFloat = 480

    @State private var sourceEditorHeight: CGFloat = 62
    @State private var translationTextHeight: CGFloat = 24

    let model: AnchoredRegionTranslationModel
    let onClose: @MainActor () -> Void
    let onRecapture: @MainActor () -> Void
    let onConfirmCopyAndClose: @MainActor () -> Void
    var onOpenSettings: (@MainActor () -> Void)? = nil
    var onHeightChange: @MainActor (CGFloat) -> Void = { _ in }
    var onWindowMoved: @MainActor (NSWindow) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 6) {
            if model.mode != .capture {
                captureIssueView
            } else {
                headerStrip

                if model.isSourceDrawerExpanded {
                    editableOCRDrawer
                }

                outputChamber
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .frame(width: Self.cardWidth)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(EchoPanelPalette.consoleTitle)
        .background { EchoWorkspaceBackground() }
        .clipShape(.rect(cornerRadius: 15))
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
            onHeightChange(height)
        }
        .onChange(of: model.configuredEngine) { _, _ in
            model.invalidateIfEngineChanged()
        }
        .accessibilityAction(named: Text("关闭区域截屏快译")) { onClose() }
    }

    // MARK: - Capture Issues

    private var captureIssueView: some View {
        let needsPermission = model.mode == .permissionRequired
        return VStack(spacing: 6) {
            HStack(spacing: 0) {
                windowGrip(height: 50)
                HStack(spacing: 9) {
                    Image(systemName: "viewfinder.rectangular")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(EchoPanelPalette.iconInk)
                    Text("区域截屏快译")
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Button {
                        onClose()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(QuickTranslationCommand())
                    .accessibilityLabel("关闭")
                }
                .padding(.trailing, 4)
            }

            VStack(alignment: .leading, spacing: 10) {
                Text(needsPermission ? "截屏翻译需要屏幕录制权限" : "暂时无法截屏")
                    .font(.system(size: 15, weight: .semibold))
                Text(needsPermission
                     ? "请在「隐私与安全性 › 录屏与系统录音」中允许 EchoLens 录屏。若已开启仍无法截屏，请退出并重新打开 EchoLens。"
                     : "请确认显示器已连接，稍后再试。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Spacer()
                    Button("重新截屏", action: onRecapture)
                        .buttonStyle(QuickTranslationCommand(appearance: needsPermission ? .quiet : .prominent))
                    if needsPermission {
                        Button("打开系统设置…") {
                            Permissions.openPrivacySettings(.screenCapture)
                        }
                        .buttonStyle(QuickTranslationCommand(appearance: .prominent))
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(EchoPanelPalette.module, in: .rect(cornerRadius: 11))
        }
    }

    // MARK: - Header Strip

    private var headerStrip: some View {
        HStack(spacing: 0) {
            windowGrip(height: 50)

            HStack(spacing: 10) {
                if let thumbnail = model.thumbnail {
                    Image(decorative: thumbnail.previewCGImage, scale: max(model.captureScale, 1.0))
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: 84, maxHeight: 34)
                        .background(EchoPanelPalette.module, in: .rect(cornerRadius: 6))
                        .clipShape(.rect(cornerRadius: 6))
                        .accessibilityLabel("截屏选区缩略图")
                }

                Spacer(minLength: 4)

                HStack(spacing: 3) {
                    Button {
                        model.toggleSourceDrawer()
                    } label: {
                        Text("原文")
                    }
                    .buttonStyle(QuickTranslationCommand(appearance: model.isSourceDrawerExpanded ? .selected : .quiet))
                    .disabled(model.isRecognizingOCR)
                    .help("编辑识别原文（⌘E）")
                    .accessibilityLabel(model.isSourceDrawerExpanded ? "收起原文" : "编辑原文")

                    Button {
                        model.togglePin()
                    } label: {
                        Image(systemName: model.isPinned ? "pin.fill" : "pin")
                            .font(.system(size: 11, weight: .medium))
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(QuickTranslationCommand(appearance: model.isPinned ? .selected : .quiet))
                    .help(model.isPinned ? "已固定卡片（切换窗口时不自动关闭）" : "固定卡片以对照阅读")
                    .accessibilityLabel(model.isPinned ? "取消固定卡片" : "固定卡片")

                    QuickTranslationDirectionMenu(
                        source: model.source, target: model.target,
                        engine: model.configuredEngine, setDirection: model.setDirection
                    )
                }
            }
            .padding(.vertical, 8)
            .padding(.trailing, 4)
        }
    }

    private func windowGrip(height: CGFloat) -> some View {
        AnchoredOpticalMark()
            .stroke(style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
            .foregroundStyle(EchoPanelPalette.iconInk)
            .frame(width: 15, height: 15)
            .padding(.leading, 10)
            .frame(width: 30, height: height, alignment: .leading)
            .overlay { AnchoredWindowGrip(onMove: onWindowMoved) }
            .accessibilityHidden(true)
    }

    // MARK: - Collapsible Editable OCR Drawer (⌘E)

    private var editableOCRDrawer: some View {
        ZStack(alignment: .topLeading) {
            AnchoredOCRSourceEditor(
                text: model.sourceText,
                focusRequest: model.editorFocusRequest,
                foreground: NSColor(EchoPanelPalette.consoleTitle),
                caret: NSColor(EchoPanelPalette.liveDot),
                onEdit: { text, composing in
                    model.didEditSourceText(text, isComposing: composing)
                },
                onHeightChange: { measured in
                    sourceEditorHeight = min(132, max(44, measured))
                }
            )
            .frame(height: sourceEditorHeight)

            if model.sourceText.isEmpty {
                Text("输入或修改原文")
                    .font(.system(size: 13.5))
                    .foregroundStyle(EchoPanelPalette.detailInk)
                    .padding(.top, 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(EchoPanelPalette.channel, in: .rect(cornerRadius: 11))
    }

    // MARK: - Output Chamber

    @ViewBuilder
    private var outputChamber: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let displayText = model.displayTranslationText {
                ScrollView {
                    Text(displayText)
                        .font(.system(size: 16))
                        .lineSpacing(5)
                        .foregroundStyle(EchoPanelPalette.consoleTitle)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("region-translation-output")
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                            translationTextHeight = height
                        }
                }
                .frame(height: min(196, max(translationTextHeight, 22)))

                if let result = model.result {
                    TranslationReviewNote(original: model.sourceText, translation: result.text).equatable()
                }
                commandBar(canCopyTranslation: model.result != nil)
            } else if model.isRecognizingOCR {
                statusRow("识别中…", isWorking: true) {
                    Button("停止", action: model.cancelAllWork)
                }
            } else if model.isTranslating {
                statusRow("翻译中…", isWorking: true) {
                    Button("停止", action: model.cancelAllWork)
                }
            } else if model.isEmptyOCR {
                statusRow("未识别到文字") {
                    Button("重截", action: onRecapture)
                }
            } else if let failure = model.failure {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 10) {
                        Text(failure)
                            .font(.system(size: 13))
                            .lineSpacing(3)
                            .foregroundStyle(EchoPanelPalette.warning)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        HStack(spacing: 4) {
                            if model.canFixInSettings, let onOpenSettings {
                                Button("打开设置", action: onOpenSettings)
                                    .buttonStyle(QuickTranslationCommand(appearance: .prominent))
                            } else {
                                Button("重试", action: model.translateEditedTextNow)
                                    .buttonStyle(QuickTranslationCommand(appearance: .selected))
                            }
                            Button("重新框选", action: onRecapture)
                                .buttonStyle(QuickTranslationCommand())
                        }
                    }
                }
            } else if !model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                statusRow("待翻译") {
                    Button("翻译", action: model.translateEditedTextNow)
                }
            } else {
                statusRow("暂无原文") {
                    Button("重截", action: onRecapture)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(EchoPanelPalette.module, in: .rect(cornerRadius: 11))
    }

    private func statusRow<Actions: View>(
        _ message: String,
        isWorking: Bool = false,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            if isWorking {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                    .accessibilityHidden(true)
            }
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(EchoPanelPalette.detailInk)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            actions()
                .buttonStyle(QuickTranslationCommand())
        }
        .padding(.vertical, 2)
    }

    private func commandBar(canCopyTranslation: Bool) -> some View {
        HStack(spacing: 6) {
            resultMetadata

            Spacer(minLength: 6)

            Button("重截", action: onRecapture)
                .buttonStyle(QuickTranslationCommand())
                .help("重新框选屏幕区域")

            if model.isSourceDrawerExpanded,
               !model.sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button(model.didCopySource ? "已复制原文" : "复制原文") {
                    model.copySource()
                }
                .buttonStyle(QuickTranslationCommand())
                .help("复制识别或校订后的原文")
            }

            if canCopyTranslation, let result = model.result {
                SavedPhraseButton(book: model.phrasebook, original: model.sourceText, result: result,
                                  onFailure: model.reportPhraseError)
                Button {
                    onConfirmCopyAndClose()
                } label: {
                    if model.didCopyTranslation {
                        Text("已复制")
                    } else {
                        HStack(spacing: 4) {
                            Text("复制译文")
                            Image(systemName: "return")
                                .font(.system(size: 10, weight: .medium))
                                .accessibilityHidden(true)
                        }
                    }
                }
                .buttonStyle(QuickTranslationCommand(appearance: .prominent))
                .help("按 Enter 复制译文并关闭")
                .accessibilityLabel(model.didCopyTranslation ? "已复制译文" : "复制译文")
            } else if model.isTranslating {
                Button("停止", action: model.cancelAllWork)
                    .buttonStyle(QuickTranslationCommand(appearance: .selected))
            }
        }
    }

    @ViewBuilder
    private var resultMetadata: some View {
        if let feedback = model.feedbackMessage {
            Text(feedback)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(EchoPanelPalette.liveDot)
                .lineLimit(1)
        } else if let pair = model.result.map({ (source: $0.source, target: $0.target, engine: $0.engine) })
            ?? model.activeStreamMetadata {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(pair.source.displayName) → \(pair.target.displayName)")
                    .font(.system(size: 11, weight: .medium))
                if pair.engine.isCloud || model.result?.isSavedPhrase == true {
                    Text(model.result?.providerLabel ?? pair.engine.displayName)
                        .font(.system(size: 10))
                }
            }
            .foregroundStyle(EchoPanelPalette.detailInk)
            .lineLimit(1)
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: - Editable OCR Source TextView (IME-Safe)

private struct AnchoredOCRSourceEditor: NSViewRepresentable {
    let text: String
    let focusRequest: Int
    let foreground: NSColor
    let caret: NSColor
    let onEdit: (String, Bool) -> Void
    let onHeightChange: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = SourceScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder

        let editor = SourceTextView()
        editor.delegate = context.coordinator
        editor.drawsBackground = false
        editor.focusRingType = .none
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.font = .systemFont(ofSize: 13.5)
        editor.textColor = foreground
        editor.insertionPointColor = caret

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        editor.defaultParagraphStyle = paragraph
        editor.textContainerInset = NSSize(width: 0, height: 2)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.setAccessibilityLabel("识别原文编辑")
        editor.setAccessibilityIdentifier("region-ocr-source-editor")

        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? SourceTextView else { return }
        let coordinator = context.coordinator
        coordinator.parent = self
        editor.onCompositionChange = { [weak coordinator, weak editor] in
            if let editor { coordinator?.reportEdit(from: editor) }
        }
        editor.onMeasuredHeight = { [weak coordinator] height in
            coordinator?.reportHeight(height)
        }

        if editor.string != text && !editor.hasMarkedText() {
            coordinator.applyingExternalText = true
            editor.string = text
            editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            coordinator.applyingExternalText = false
        }
        if editor.textColor != foreground { editor.textColor = foreground }
        if editor.insertionPointColor != caret { editor.insertionPointColor = caret }
        editor.measureHeight()

        guard coordinator.lastFocus != focusRequest else { return }
        coordinator.lastFocus = focusRequest
        Task { @MainActor [weak editor] in
            guard let editor, let window = editor.window, window.isKeyWindow else { return }
            if window.firstResponder !== editor {
                window.makeFirstResponder(editor)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AnchoredOCRSourceEditor
        var lastFocus: Int?
        var applyingExternalText = false
        let undo = UndoManager()
        private var lastHeight: CGFloat?

        init(_ parent: AnchoredOCRSourceEditor) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? SourceTextView else { return }
            editor.measureHeight()
            reportEdit(from: editor)
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func reportEdit(from editor: SourceTextView) {
            guard !applyingExternalText else { return }
            parent.onEdit(editor.string, editor.hasMarkedText())
        }

        func reportHeight(_ height: CGFloat) {
            guard lastHeight != height else { return }
            lastHeight = height
            Task { @MainActor [weak self] in
                guard let self, self.lastHeight == height else { return }
                self.parent.onHeightChange(height)
            }
        }
    }

    private final class SourceScrollView: NSScrollView {
        override func layout() {
            super.layout()
            guard let editor = documentView as? SourceTextView else { return }
            let viewport = contentSize
            editor.minSize = NSSize(width: 0, height: viewport.height)
            if editor.frame.width != viewport.width || editor.frame.height < viewport.height {
                editor.setFrameSize(NSSize(width: viewport.width, height: max(viewport.height, editor.frame.height)))
            }
            editor.measureHeight()
        }
    }

    final class SourceTextView: NSTextView {
        var onCompositionChange: (() -> Void)?
        var onMeasuredHeight: ((CGFloat) -> Void)?

        func measureHeight() {
            guard frame.width > 0, let layoutManager, let textContainer else { return }
            layoutManager.ensureLayout(for: textContainer)
            let used = layoutManager.usedRect(for: textContainer)
            onMeasuredHeight?(max(44, ceil(used.height + textContainerInset.height * 2 + 4)))
        }

        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
            onCompositionChange?()
        }

        override func unmarkText() {
            let hadMark = hasMarkedText()
            super.unmarkText()
            if hadMark { onCompositionChange?() }
        }

        override func insertText(_ string: Any, replacementRange: NSRange) {
            let hadMark = hasMarkedText()
            super.insertText(string, replacementRange: replacementRange)
            if hadMark { onCompositionChange?() }
        }
    }
}

// MARK: - Shared Optical Styling & Grip

private struct AnchoredWindowGrip: NSViewRepresentable {
    let onMove: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> GripView {
        let view = GripView()
        view.toolTip = "拖动以移动翻译卡片"
        return view
    }

    func updateNSView(_ view: GripView, context: Context) {
        view.onMove = onMove
    }

    final class GripView: NSView {
        var onMove: (@MainActor (NSWindow) -> Void)?
        private var dragStart: (pointer: CGPoint, topLeft: CGPoint)?
        private var didMove = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let frame = window.frame
            dragStart = (
                window.convertPoint(toScreen: event.locationInWindow),
                CGPoint(x: frame.minX, y: frame.maxY)
            )
            didMove = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let dragStart else { return }
            let pointer = window.convertPoint(toScreen: event.locationInWindow)
            var x = dragStart.topLeft.x + pointer.x - dragStart.pointer.x
            var top = dragStart.topLeft.y + pointer.y - dragStart.pointer.y
            let size = window.frame.size
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? window.screen ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                let maxX = max(visible.minX, visible.maxX - size.width)
                let minTop = min(visible.maxY, visible.minY + size.height)
                x = min(max(visible.minX, x), maxX)
                top = min(max(minTop, top), visible.maxY)
            }
            let origin = CGPoint(x: x, y: top - size.height)
            guard origin != window.frame.origin else { return }
            window.setFrameOrigin(origin)
            didMove = true
        }

        override func mouseUp(with event: NSEvent) {
            defer {
                dragStart = nil
                didMove = false
            }
            if let window, didMove {
                onMove?(window)
            }
        }
    }
}

private struct AnchoredOpticalMark: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX + 1, y: rect.midY - 1))
            path.addLine(to: CGPoint(x: rect.minX + 1, y: rect.minY + 2))
            path.addLine(to: CGPoint(x: rect.maxX - 5, y: rect.minY + 2))
            path.move(to: CGPoint(x: rect.minX + 5, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX - 5, y: rect.midY))
            path.move(to: CGPoint(x: rect.minX + 5, y: rect.maxY - 2))
            path.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.maxY - 2))
            path.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.midY + 1))
        }
    }
}
