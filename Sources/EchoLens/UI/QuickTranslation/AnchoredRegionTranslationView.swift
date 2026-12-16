import AppKit
import Observation
import SwiftUI

// MARK: - Anchored Region Translation Model

@MainActor
@Observable
final class AnchoredRegionTranslationModel {
    enum Row { case image, text }
    enum ScreenAccess { case needed, waiting, checkFailed, granted }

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
    @ObservationIgnored private var paragraphs: [LayoutAwareOCR.Paragraph] = []
    @ObservationIgnored private var imageTask: Task<Void, Never>?
    @ObservationIgnored private var zoomTask: Task<Void, Never>?
    @ObservationIgnored private var feedbackTask: Task<Void, Never>?
    private var copyTask: Task<Void, Never>?
    private var imageTarget: String?
    private var rendered: RegionTranslationImage?
    private(set) var imageFailure: RegionTranslationImage.Failure?
    private(set) var selectedRow: Row = .text
    var cardLimit = CGSize(width: AnchoredRegionTranslationView.cardWidth, height: 496)
    private(set) var estimatedRows = 1
    private(set) var enlargedImage: CGImage?
    var translationDraft: String?
    private(set) var hasCorrection = false
    var isEditingTranslation: Bool { translationDraft != nil }
    var comparingOriginal = false
    var previewSize: CGSize?
    var isCopyingImage: Bool { copyTask != nil }
    var translatedImage: RegionTranslationImage? {
        guard let rendered, let result, result.engine == configuredEngine,
              result.text == imageTarget else { return nil }
        return rendered
    }
    var displayedImage: RegionTranslationImage? {
        comparingOriginal || isEditingTranslation ? nil : translatedImage
    }
    var imageTitle: String {
        guard let displayedImage else { return "原图" }
        return displayedImage.retainedCount == 0 ? "译图" : "部分译图"
    }
    var imageNotice: String? {
        if let count = translatedImage?.retainedCount, count > 0 { return "\(count) 处保留原文" }
        return imageFailure?.message
    }

    private(set) var mode: Mode = .capture
    var screenAccess: ScreenAccess = .needed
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
    private(set) var copiedRow: Row?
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
        screenAccess = .needed
        self.mode = mode
    }

    func updateScreenAccess(granted: Bool, explicit: Bool = false) {
        guard mode == .permissionRequired else { return }
        if granted { screenAccess = .granted }
        else if explicit { screenAccess = .checkFailed }
    }

    func beginCaptureSession(croppedImage: CGImage, scale: CGFloat) {
        cancelAllWork()
        mode = .capture
        source = state.quickSourceLanguage
        target = state.quickTargetLanguage
        thumbnail = QuickTranslationImage(cgImage: croppedImage)
        selectedRow = .text
        estimatedRows = croppedImage.height * 2 > croppedImage.width ? 3 : 1
        paragraphs = []
        comparingOriginal = false
        previewSize = nil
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
                self.paragraphs = output.paragraphs
                self.sourceText = output.text
                self.recognizedLineCount = output.lineCount
                self.estimatedRows = output.paragraphs.reduce(0) { count, block in
                    count + max(1, (block.text.utf8.count + 57) / 58)
                }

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
        guard mode == .capture, !isRecognizingOCR, !isEditingTranslation else { return }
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
        guard mode == .capture, !isRecognizingOCR, !isComposing, !isEditingTranslation else { return }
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
        guard let result, result.engine == configuredEngine, !isTranslating, !isEditingTranslation else { return false }
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return false
        }
        cancelPendingCopy()
        pasteboard.clearContents()
        let wrote = pasteboard.setString(text, forType: .string)
        if wrote { QuickTranslationClipboard.didCopyRegionResult(to: pasteboard) }
        reportCopy(wrote, row: .text)
        return wrote
    }

    @discardableResult
    func copySource(to pasteboard: NSPasteboard = .general) -> Bool {
        let text = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        cancelPendingCopy()
        pasteboard.clearContents()
        let wrote = pasteboard.setString(text, forType: .string)
        reportCopy(wrote, row: nil)
        return wrote
    }

    func select(_ row: Row) {
        guard mode == .capture, thumbnail != nil, row != selectedRow, !isEditingTranslation else { return }
        cancelPendingCopy()
        feedbackMessage = nil
        copiedRow = nil
        selectedRow = row
    }

    func editTranslation(_ value: String, composing: Bool) {
        guard let result else { return }
        if !isEditingTranslation {
            select(.text)
            isSourceDrawerExpanded = false
        }
        translationDraft = value == result.text && !composing ? nil : value
    }

    func finishTranslationEdit() {
        guard let text = translationDraft?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty, let previous = result else { return }
        translationDraft = nil
        guard text != previous.text else { return }
        copiedRow = nil
        hasCorrection = true
        result = .init(text: text, source: previous.source, target: previous.target, engine: previous.engine)
        refreshImage()
    }

    func refreshImage() {
        guard let result, let bitmap = thumbnail?.cgImage, !paragraphs.isEmpty,
              result.engine == configuredEngine else {
            resetImage()
            return
        }
        guard imageTarget != result.text else { return }
        resetImage()
        imageTarget = result.text
        let generation = requestGeneration
        let blocks = paragraphs, original = sourceText
        let textFirst = selectedRow == .text && previewSize == nil
        imageTask = Task(priority: .utility) { [weak self] in
            do {
                // Give the text a frame to commit. A quick Return also skips the raster work entirely.
                if textFirst { try await Task.sleep(for: .milliseconds(16)) }
                let image = try await RegionTranslationImage.prepare(
                    image: bitmap, paragraphs: blocks, source: original, translation: result.text
                )
                guard let self, self.isCurrent(generation), self.result?.text == result.text else { return }
                self.rendered = image
                self.updateZoom()
            } catch {
                guard let self, self.isCurrent(generation), self.result?.text == result.text else { return }
                self.imageFailure = error as? RegionTranslationImage.Failure ?? .rendering
            }
        }
    }

    func updateZoom() {
        zoomTask?.cancel()
        zoomTask = nil
        enlargedImage = nil
        guard previewSize != nil, let image = translatedImage else { return }
        zoomTask = Task { [weak self] in
            let full = try? await image.fullSize()
            guard !Task.isCancelled else { return }
            self?.enlargedImage = full
        }
    }

    func cancelPendingCopy() {
        copyTask?.cancel()
        copyTask = nil
    }

    func copySelection(to board: NSPasteboard = .general, onSuccess: @escaping @MainActor () -> Void = {}) {
        guard !isEditingTranslation else { return }
        guard selectedRow == .image else {
            if copyTranslation(to: board) { onSuccess() }
            return
        }
        guard copyTask == nil, let image = translatedImage else { return }
        let revision = board.changeCount
        let generation = requestGeneration
        let zoom = zoomTask
        copiedRow = nil
        feedbackMessage = nil
        copyTask = Task { [weak self] in
            await zoom?.value
            guard !Task.isCancelled else { return }
            let png = try? await image.png(fullSize: self?.enlargedImage)
            guard let self, self.isCurrent(generation) else { return }
            self.copyTask = nil
            guard self.translatedImage != nil, self.selectedRow == .image else { return }
            guard revision == board.changeCount else {
                self.feedbackMessage = "剪贴板已更改，未覆盖"
                return
            }
            let item = NSPasteboardItem()
            guard let png, item.setData(png, forType: .png) else {
                self.reportCopy(false, row: .image)
                return
            }
            board.clearContents()
            let wrote = board.writeObjects([item])
            if wrote { QuickTranslationClipboard.didCopyRegionResult(to: board) }
            self.reportCopy(wrote, row: .image)
            if wrote { onSuccess() }
        }
    }

    private func reportCopy(_ success: Bool, row: Row?) {
        feedbackTask?.cancel()
        didCopySource = success && row == nil
        copiedRow = success ? row : nil
        feedbackMessage = success ? nil : "未能写入剪贴板，请重试"
        guard success else { return }
        feedbackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            self?.didCopySource = false
            self?.copiedRow = nil
        }
    }

    private func resetImage() {
        cancelPendingCopy()
        imageTask?.cancel()
        imageTask = nil
        zoomTask?.cancel()
        zoomTask = nil
        enlargedImage = nil
        rendered = nil
        imageTarget = nil
        imageFailure = nil
    }

    func cancelAllWork() {
        requestGeneration &+= 1
        resetImage()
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
        paragraphs = []
        comparingOriginal = false
        previewSize = nil
        initialOCRText = ""
        sourceText = ""
        recognizedLineCount = 0
        isSourceDrawerExpanded = false
        isEmptyOCR = false
        resetTranslationOutputs()
    }

    private func resetTranslationOutputs() {
        translationDraft = nil
        hasCorrection = false
        resetImage()
        feedbackTask?.cancel()
        streamingText = nil
        result = nil
        activeStreamMetadata = nil
        failure = nil
        configurationDestination = nil
        copiedRow = nil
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
                resolved, state: state, engine: engine, useSavedPhrases: true,
                preserveParagraphs: (2...RegionTranslationImage.maximumParagraphs).contains(paragraphs.count)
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
            refreshImage()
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
    static let permissionWidth: CGFloat = 352

    struct Layout {
        let width: CGFloat
        let imageHeight: CGFloat
        let textHeight: CGFloat
        let editorHeight: CGFloat
        var height: CGFloat { 98 + imageHeight + textHeight + (editorHeight > 0 ? editorHeight + 20 : 0) }

        @MainActor init(model: AnchoredRegionTranslationModel, sourceHeight: CGFloat = 62, measuredText: CGFloat = 0) {
            width = model.cardLimit.width
            let height = model.cardLimit.height
            let aspect = model.thumbnail.map { CGFloat($0.cgImage.height) / CGFloat($0.cgImage.width) } ?? 0
            let natural = min(240, max(54, ceil((width - 54) * aspect) + 12))
            let lines = max(1, min(5, model.estimatedRows))
            editorHeight = model.isSourceDrawerExpanded ? min(sourceHeight, max(44, height - 240)) : 0
            let free = height - 98 - (editorHeight > 0 ? editorHeight + 20 : 0)
            let estimate = CGFloat(lines * 26 + 17)
            let required = measuredText > 0 ? measuredText + 18 : estimate
            textHeight = min(max(44, required), 156, max(42, free - 50))
            imageHeight = aspect > 0 ? min(natural, max(36, free - textHeight)) : 0
        }
    }

    @State private var sourceEditorHeight: CGFloat = 62
    @State private var measuredText: CGFloat = 0
    private var layout: Layout {
        Layout(model: model, sourceHeight: sourceEditorHeight, measuredText: measuredText)
    }

    let model: AnchoredRegionTranslationModel
    let onClose: @MainActor () -> Void
    let onRecapture: @MainActor () -> Void
    let onConfirmCopyAndClose: @MainActor () -> Void
    var onOpenSettings: (@MainActor () -> Void)? = nil
    var onOpenScreenSettings: @MainActor () -> Void = {}
    var onCheckScreenAccess: @MainActor () -> Void = {}
    var applicationURL = Permissions.applicationURL
    var onHeightChange: @MainActor (CGFloat) -> Void = { _ in }
    var onWindowMoved: @MainActor (NSWindow) -> Void = { _ in }
    var onTogglePreview: @MainActor () -> Void = {}
    var onSelectRow: @MainActor (AnchoredRegionTranslationModel.Row) -> Void = { _ in }

    var body: some View {
        VStack(spacing: 6) {
            if model.mode != .capture {
                captureIssueView
            } else {
                headerStrip
                if let thumbnail = model.thumbnail {
                    RegionImageRow(model: model, original: thumbnail, height: layout.imageHeight,
                                   onSelect: { select(.image) }, onTogglePreview: onTogglePreview)
                        .contextMenu { secondaryActions }
                        .allowsHitTesting(!model.isEditingTranslation)
                }
                if model.isSourceDrawerExpanded { editableOCRDrawer }
                outputChamber
                commandBar
            }
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .frame(width: layout.width)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(EchoPanelPalette.consoleTitle)
        .background { EchoWorkspaceBackground() }
        .clipShape(.rect(cornerRadius: 15))
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
            onHeightChange(height)
        }
        .opacity(model.previewSize == nil ? 1 : 0)
        .allowsHitTesting(model.previewSize == nil)
        .accessibilityHidden(model.previewSize != nil)
        .frame(width: model.previewSize?.width, height: model.previewSize?.height)
        .overlay {
            if model.previewSize != nil, let original = model.thumbnail {
                RegionImageViewer(model: model, original: original.cgImage, onClose: onTogglePreview) {
                    copyButton
                }
            }
        }
        .onChange(of: model.configuredEngine) { _, _ in model.invalidateIfEngineChanged() }
        .onChange(of: model.result?.text) { _, text in
            if text == nil { measuredText = 0 }
            model.refreshImage()
        }
        .accessibilityAction(named: Text("关闭区域截屏快译")) { onClose() }
    }

    private func select(_ row: AnchoredRegionTranslationModel.Row) {
        model.select(row)
        onSelectRow(row)
    }

    // MARK: - Capture Issues

    private var captureIssueView: some View {
        let needsPermission = model.mode == .permissionRequired
        return VStack(spacing: 6) {
            HStack(spacing: 4) {
                windowGrip(height: 36)
                Text(needsPermission && model.screenAccess != .granted ? "截屏翻译需要录屏权限" : "截屏翻译")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .buttonStyle(QuickTranslationCommand())
                .accessibilityLabel("关闭")
            }
            if needsPermission {
                ScreenCapturePermissionGuide(
                    access: model.screenAccess,
                    openSettings: onOpenScreenSettings, retry: onCheckScreenAccess,
                    applicationURL: applicationURL
                )
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("暂时无法截屏").font(.system(size: 15, weight: .semibold))
                    Text("请确认显示器已连接，稍后再试。")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Button("重新截屏", action: onRecapture)
                        .buttonStyle(QuickTranslationCommand(appearance: .prominent))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(12)
                .background(EchoPanelPalette.module, in: .rect(cornerRadius: 11))
            }
        }
    }

    // MARK: - Header Strip

    private var headerStrip: some View {
        HStack(spacing: 0) {
            windowGrip(height: 40)
            HStack(spacing: 6) {
                Text(model.imageTitle)
                    .font(.system(size: 13, weight: .semibold))
                if model.isEditingTranslation {
                    Text("校订译文").font(.system(size: 11)).foregroundStyle(EchoPanelPalette.detailInk)
                } else if model.result != nil, model.translatedImage == nil, model.imageFailure == nil {
                    Text("正在排版…").font(.system(size: 11)).foregroundStyle(EchoPanelPalette.detailInk)
                } else if model.translatedImage != nil, layout.width >= 420 {
                    Text(model.comparingOriginal ? "松开 ⌥ 返回" : "⌥ 对照　空格放大")
                        .font(.system(size: 11)).foregroundStyle(EchoPanelPalette.detailInk)
                }

                Spacer(minLength: 4)

                HStack(spacing: 3) {
                    Button {
                        model.toggleSourceDrawer()
                    } label: {
                        Text("原文")
                    }
                    .buttonStyle(QuickTranslationCommand(appearance: model.isSourceDrawerExpanded ? .selected : .quiet))
                    .disabled(model.isRecognizingOCR || model.isEditingTranslation)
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
                    .disabled(model.isEditingTranslation)
                    Button(action: onClose) {
                        Image(systemName: "xmark").font(.system(size: 10.5, weight: .semibold))
                    }
                    .buttonStyle(QuickTranslationCommand())
                    .help("关闭（Esc）")
                    .accessibilityLabel("关闭")
                }
            }
            .lineLimit(1)
        }
        .frame(height: 40)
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
            AnchoredRegionTextView(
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
            .frame(height: layout.editorHeight)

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

    private var outputChamber: some View {
        RegionRowSurface(selected: model.selectedRow == .text, type: .text, onSelect: { select(.text) }) {
            if let displayText = model.translationDraft ?? model.displayTranslationText {
                AnchoredRegionTextView(
                    text: displayText, focusRequest: 0,
                    foreground: NSColor(EchoPanelPalette.consoleTitle), caret: NSColor(EchoPanelPalette.liveDot),
                    onEdit: model.editTranslation,
                    onHeightChange: { if model.result != nil { measuredText = $0 } },
                    isResult: true, editable: model.result != nil, hasDraft: model.isEditingTranslation,
                    onSelect: { select(.text) }
                )
                .accessibilityHint("点按修改，拖动选择文字")
                .padding(.vertical, 9)
                .padding(.trailing, 12)
            } else {
                statusRow
            }
        }
        .frame(height: layout.textHeight)
    }

    private var statusRow: some View {
        let working = model.isRecognizingOCR || model.isTranslating
        let message = model.isRecognizingOCR ? "正在识别文字…" : model.isTranslating ? "正在翻译…" :
            model.isEmptyOCR ? "未识别到文字" : model.failure ?? (model.sourceText.isEmpty ? "暂无原文" : "等待翻译")
        return HStack(spacing: 8) {
            if working { ProgressView().controlSize(.small).accessibilityHidden(true) }
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(model.failure == nil ? EchoPanelPalette.detailInk : EchoPanelPalette.warning)
                .lineLimit(layout.textHeight < 60 ? 2 : 3)
                .help(message)
            Spacer(minLength: 0)
        }
        .padding(.trailing, 10)
    }

    @ViewBuilder
    private var commandBar: some View {
        if model.isEditingTranslation {
            HStack(spacing: 6) {
                Text("仅修改本次译文　·　Esc 取消").font(.system(size: 12)).foregroundStyle(EchoPanelPalette.detailInk)
                Spacer()
                Button("完成 ⌘↩", action: model.finishTranslationEdit)
                    .buttonStyle(QuickTranslationCommand(appearance: .prominent))
                    .disabled(model.translationDraft?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false)
            }
            .padding(.leading, 8)
            .frame(height: 32)
        } else {
            resultCommands
        }
    }

    private var resultCommands: some View {
        HStack(spacing: 4) {
            if model.result != nil {
                Menu { secondaryActions } label: {
                    HStack(spacing: 5) {
                        resultMetadata
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    }
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .foregroundStyle(EchoPanelPalette.detailInk)
                .help("重截、复制原文与常用译法")
                if layout.width >= 420, model.feedbackMessage == nil, model.imageNotice == nil {
                    Text(measuredText + 18 > layout.textHeight ? "↑↓ 选择　滚动阅读" : "↑↓ 选择")
                        .font(.system(size: 11.5))
                        .foregroundStyle(EchoPanelPalette.shortcutInk)
                        .padding(.leading, 8)
                }
            } else {
                resultMetadata
            }
            Spacer(minLength: 0)
            if model.result != nil {
                copyButton
            } else if model.isTranslating || model.isRecognizingOCR {
                Button("停止", action: model.cancelAllWork)
                    .buttonStyle(QuickTranslationCommand(appearance: .selected))
            } else {
                Button("重新框选", action: onRecapture).buttonStyle(QuickTranslationCommand())
                if model.canFixInSettings, let onOpenSettings {
                    Button("打开设置", action: onOpenSettings)
                        .buttonStyle(QuickTranslationCommand(appearance: .prominent))
                } else if !model.sourceText.isEmpty {
                    Button(model.failure == nil ? "翻译" : "重试", action: model.translateEditedTextNow)
                        .buttonStyle(QuickTranslationCommand(appearance: .prominent))
                }
            }
        }
        .lineLimit(1)
        .padding(.leading, 8)
        .frame(height: 32)
    }

    @ViewBuilder private var secondaryActions: some View {
        Button("重新框选", systemImage: "viewfinder", action: onRecapture)
        if !model.sourceText.isEmpty {
            Button("复制原文", systemImage: "doc.on.doc") { model.copySource() }
        }
        if let result = model.result {
            SavedPhraseButton(book: model.phrasebook, original: model.sourceText, result: result,
                              onFailure: model.reportPhraseError, asMenuItem: true)
        }
    }

    private var copyButton: some View {
        let image = model.selectedRow == .image
        let copied = model.copiedRow == model.selectedRow
        let ready = image ? model.translatedImage != nil : model.result != nil
        let title = model.isCopyingImage ? "正在复制" : copied ? "已复制" :
            !ready && image ? (model.imageFailure == nil ? "排版中" : "仅供对照") : image ? "复制译图" : "复制译文"
        return Button(action: onConfirmCopyAndClose) {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: copied ? "checkmark" : "return").font(.system(size: 10, weight: .semibold))
            }
            .frame(minWidth: 66)
        }
        .buttonStyle(QuickTranslationCommand(appearance: ready ? .prominent : .quiet))
        .disabled(!ready || model.isCopyingImage)
        .help(ready ? "回车\(image ? "复制译图" : "复制译文")并关闭，⌘C 复制并保留" : model.imageFailure?.message ?? "正在排版")
        .accessibilityLabel(title)
    }

    private var resultMetadata: some View {
        HStack(spacing: 6) {
            if model.didCopySource {
                Text("已复制原文").foregroundStyle(EchoPanelPalette.liveDot)
            } else if let message = model.feedbackMessage ?? model.imageNotice {
                Label(message, systemImage: "exclamationmark.circle")
                    .foregroundStyle(EchoPanelPalette.warning)
                    .help(message)
            } else if let result = model.result {
                Text(model.hasCorrection ? "已校订" : result.providerLabel)
            } else if let pair = model.activeStreamMetadata {
                Text("\(pair.source.displayName) → \(pair.target.displayName)")
            }
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(EchoPanelPalette.detailInk)
        .lineLimit(1)
    }
}

// MARK: - Source editor and selectable result text

struct AnchoredRegionTextView: NSViewRepresentable {
    let text: String
    let focusRequest: Int
    let foreground: NSColor
    let caret: NSColor
    let onEdit: (String, Bool) -> Void
    let onHeightChange: (CGFloat) -> Void
    var isResult = false
    var editable = true
    var hasDraft = false
    var onSelect: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = SourceScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder

        let editor = SourceTextView()
        editor.isEditable = editable
        editor.isSelectable = true
        editor.delegate = context.coordinator
        editor.drawsBackground = false
        editor.focusRingType = .none
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.font = .systemFont(ofSize: isResult ? 16 : 13.5)
        editor.textColor = foreground
        editor.insertionPointColor = caret

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = isResult ? 5 : 4
        editor.defaultParagraphStyle = paragraph
        editor.textContainerInset = NSSize(width: 0, height: 2)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.setAccessibilityLabel(isResult ? "译文" : "识别原文编辑")
        editor.setAccessibilityIdentifier(isResult ? "region-translation-output" : "region-ocr-source-editor")

        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? SourceTextView else { return }
        let coordinator = context.coordinator
        coordinator.parent = self
        if editor.isEditable != editable { editor.isEditable = editable }
        editor.usesResultShortcuts = isResult && !hasDraft
        editor.onSelect = onSelect
        editor.onCompositionChange = { [weak coordinator, weak editor] in
            if let editor { coordinator?.reportEdit(from: editor) }
        }
        editor.onMeasuredHeight = editable ? { [weak coordinator] height in
            coordinator?.reportHeight(height)
        } : nil

        if editor.string != text && !editor.hasMarkedText() {
            coordinator.applyingExternalText = true
            coordinator.undo.removeAllActions()
            if !isResult {
                editor.string = text
                editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            } else {
                editor.showResult(text)
            }
            coordinator.applyingExternalText = false
        }
        if editor.textColor != foreground { editor.textColor = foreground }
        if editor.insertionPointColor != caret { editor.insertionPointColor = caret }
        editor.measureHeight()

        guard !isResult, coordinator.lastFocus != focusRequest else { return }
        coordinator.lastFocus = focusRequest
        Task { @MainActor [weak editor] in
            guard let editor, let window = editor.window, window.isKeyWindow else { return }
            if window.firstResponder !== editor {
                window.makeFirstResponder(editor)
            }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: AnchoredRegionTextView
        var lastFocus: Int?
        var applyingExternalText = false
        let undo = UndoManager()
        private var lastHeight: CGFloat?

        init(_ parent: AnchoredRegionTextView) {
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
        var usesResultShortcuts = false
        var onSelect: (() -> Void)?
        var onCompositionChange: (() -> Void)?
        var onMeasuredHeight: ((CGFloat) -> Void)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        func measureHeight() {
            guard let onMeasuredHeight, frame.width > 0, let layoutManager, let textContainer else { return }
            layoutManager.ensureLayout(for: textContainer)
            let used = layoutManager.usedRect(for: textContainer)
            onMeasuredHeight(ceil(used.height + textContainerInset.height * 2))
        }

        // Tighten blank paragraphs without changing what native text selection copies.
        func showResult(_ text: String) {
            let appending = !string.isEmpty && text.hasPrefix(string)
            let attributed = NSMutableAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 16),
                .foregroundColor: textColor ?? .labelColor,
                .paragraphStyle: defaultParagraphStyle ?? .default
            ])
            if text.contains("\n\n") {
                let blank = NSMutableParagraphStyle()
                blank.maximumLineHeight = 4
                let raw = text as NSString
                for i in 1 ..< raw.length where raw.character(at: i) == 10 && raw.character(at: i - 1) == 10 {
                    attributed.addAttribute(.paragraphStyle, value: blank, range: NSRange(location: i, length: 1))
                }
            }
            textStorage?.setAttributedString(attributed)
            if !appending {
                setSelectedRange(NSRange(location: 0, length: 0))
                scrollToBeginningOfDocument(nil)
            }
        }

        override func mouseDown(with event: NSEvent) {
            onSelect?()
            super.mouseDown(with: event)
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
