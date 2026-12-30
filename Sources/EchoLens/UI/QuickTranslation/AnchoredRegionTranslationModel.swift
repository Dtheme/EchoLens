import AppKit
import Observation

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
        comparingOriginal ? nil : translatedImage
    }
    var imageTitle: String {
        guard let displayedImage else { return L10n.tr("原图") }
        return displayedImage.retainedCount == 0 ? L10n.tr("译图") : L10n.tr("部分译图")
    }
    var imageNotice: String? {
        if let count = translatedImage?.retainedCount, count > 0 { return L10n.tr("%@ 处保留原文", "\(count)") }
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
    private var translationFailure: QuickTextTranslation.ProviderFailure?
    var failure: String? {
        guard let translationFailure else { return nil }
        return translationFailure.destination == .languagePacks
            ? translationFailure.message + "\n" + L10n.tr("安装后请重新框选。")
            : translationFailure.message
    }
    var configurationDestination: QuickTextTranslation.ConfigurationDestination? { translationFailure?.destination }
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

    var canRetry: Bool { translationFailure?.canRetry == true && !sourceText.isEmpty && !isComposing }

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
                self.translationFailure = .init(message: L10n.tr("未能识别文字，请重新框选清晰的文字区域。"))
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
        let wrote = QuickTranslationClipboard.copyGeneratedText(text, to: pasteboard)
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
        guard mode == .capture, thumbnail != nil, row != selectedRow, !isEditingTranslation,
              row == .text || imageFailure == nil else { return }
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
                self.select(.text)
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
                self.feedbackMessage = L10n.tr("剪贴板已更改，未覆盖")
                return
            }
            let item = NSPasteboardItem()
            guard let png, item.setData(png, forType: .png) else {
                self.reportCopy(false, row: .image)
                return
            }
            let wrote = QuickTranslationClipboard.writeGeneratedItem(item, to: board)
            self.reportCopy(wrote, row: .image)
            if wrote { onSuccess() }
        }
    }

    private func reportCopy(_ success: Bool, row: Row?) {
        feedbackTask?.cancel()
        didCopySource = success && row == nil
        copiedRow = success ? row : nil
        feedbackMessage = success ? nil : L10n.tr("未能写入剪贴板，请重试")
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
        translationFailure = nil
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
            if (error as? QuickTextTranslation.ValidationError) == .inputTooLong {
                translationFailure = .init(message: L10n.tr("选区文字超过 %@ 字，请缩小选区后重新框选。", "\(QuickTextTranslation.maximumCharacters)"))
            } else {
                translationFailure = QuickTextTranslation.providerFailure(for: error)
                    ?? .init(message: error.localizedDescription)
            }
        }
    }
}
