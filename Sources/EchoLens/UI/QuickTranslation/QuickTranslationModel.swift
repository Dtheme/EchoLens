import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class QuickTranslationModel {
    enum ResultRow { case translation, value }

    typealias Translation = @MainActor (String, LanguageSelection, LanguageSelection, TranslationEngine) async throws -> QuickTextTranslation.Result
    typealias ImageRecognition = @Sendable (QuickTranslationImage) async throws -> String

    private struct ClearedDraft {
        let input: String
        let hasImportedSource: Bool
        let image: QuickTranslationImage?
        let recognizedImageText: String?
        let source: LanguageSelection
        let target: LanguageSelection
        let engine: TranslationEngine
        let result: QuickTextTranslation.Result?
        let failure: QuickTextTranslation.ProviderFailure?
        let wasTranslating: Bool
    }

    private let state: AppState
    private let copyFeedbackDuration: Duration
    private let performTranslation: Translation?
    private let recognizeImage: @Sendable (QuickTranslationImage, LanguageSelection, LanguageSelection) async throws -> String
    @ObservationIgnored private var pendingTranslation: Task<Void, Never>?
    private var typingTranslation: Task<Void, Never>?
    @ObservationIgnored private var draftSource: LanguageSelection
    @ObservationIgnored private var draftTarget: LanguageSelection
    @ObservationIgnored private var clipboardImportTask: Task<Void, Never>?
    @ObservationIgnored private var clipboardImportGeneration = 0
    @ObservationIgnored private var request = 0
    @ObservationIgnored private var requestedEngine: TranslationEngine?
    @ObservationIgnored private var retention: QuickTranslationDraftRetention
    @ObservationIgnored private var closedAt: ContinuousClock.Instant?
    @ObservationIgnored private var draftExpiry: Task<Void, Never>?
    @ObservationIgnored private var recognizedImageText: String?
    @ObservationIgnored private var resetCopyTask: Task<Void, Never>?
    private var clearedDraft: ClearedDraft?
    private var valueSelected = false
    private(set) var undoGeneration = 0
    @ObservationIgnored private var hasImportedSource = false
    @ObservationIgnored private var cachedPreview: (disabled: Set<String>, revision: Int, preview: QuickPreview?)?

    var input = "" {
        didSet {
            guard oldValue != input else { return }
            cachedPreview = nil
            if input.isEmpty { hasImportedSource = false }
            else { clearedDraft = nil }
            selectImportedText = false
            valueSelected = false
            invalidate()
        }
    }
    var source: LanguageSelection { state.quickSourceLanguage }
    var target: LanguageSelection { state.quickTargetLanguage }
    private var completedResult: QuickTextTranslation.Result?
    private(set) var result: QuickTextTranslation.Result? {
        get { phrasebook.current(completedResult, original: original) }
        set { completedResult = newValue }
    }
    private(set) var streamingText: String?
    var phrasebook: QuickPhrasebook { state.quickPhrasebook }
    var original: String { recognizedImageText ?? input }
    private var translationFailure: QuickTextTranslation.ProviderFailure?
    var failure: String? {
        guard let translationFailure else { return nil }
        guard translationFailure.destination == .languagePacks else { return translationFailure.message }
        let nextStep = retention == .clear ? L10n.tr("安装后请重新输入或粘贴原文。") : L10n.tr("已安装请按 ⌘ + 回车重试。")
        return "\(translationFailure.message)\n\(nextStep)"
    }
    var configurationDestination: QuickTextTranslation.ConfigurationDestination? { translationFailure?.destination }
    private(set) var clipboardFeedback: String?
    private(set) var image: QuickTranslationImage?
    private(set) var isImportingImage = false
    private(set) var isRecognizingImage = false
    private(set) var isTranslating = false
    private(set) var copiedRow: ResultRow?
    var didCopy: Bool { copiedRow == .translation }
    private(set) var resultSelectionCount = 0
    private(set) var focusRequest = 0
    private(set) var selectImportedText = false
    private var isComposing = false

    init(
        state: AppState? = nil,
        retention: QuickTranslationDraftRetention = .current,
        copyFeedbackDuration: Duration = .milliseconds(1_500),
        recognizeImage: ImageRecognition? = nil,
        translate: Translation? = nil
    ) {
        let state = state ?? .shared
        self.state = state
        self.copyFeedbackDuration = copyFeedbackDuration
        self.draftSource = state.quickSourceLanguage
        self.draftTarget = state.quickTargetLanguage
        self.retention = retention
        if let recognizeImage {
            self.recognizeImage = { image, _, _ in try await recognizeImage(image) }
        } else {
            self.recognizeImage = { image, source, target in
                try await QuickTranslationImageRecognition.recognize(
                    image, source: source, target: target
                )
            }
        }
        performTranslation = translate
    }

    var engine: TranslationEngine {
        result?.engine ?? configuredEngine
    }

    var configuredEngine: TranslationEngine { state.quickTranslationEngine }

    var exceedsLimit: Bool { QuickTextTranslation.exceedsLimit(input) }
    var inlinePreview: QuickPreview? {
        guard !isComposing, !isImportingImage, image == nil, !exceedsLimit else { return nil }
        let plugins = state.quickActionPlugins
        if let cachedPreview, cachedPreview.disabled == plugins.disabledIDs,
           cachedPreview.revision == plugins.settingsRevision { return cachedPreview.preview }
        let preview = plugins.preview(input, in: .translation)
        cachedPreview = (plugins.disabledIDs, plugins.settingsRevision, preview)
        return preview
    }

    var showsPanelIcon: Bool { state.showQuickTranslationIcon }
    var calculatorLogo: PluginLogo? { state.quickActionPlugins.installed.first { $0.icon == .calculator }?.logo }
    var panelAppearance: QuickPanelAppearance.Values { state.quickPanelAppearance.current }

    var inputPrompt: String {
        state.quickActionPlugins.hasInlinePreview ? L10n.tr("输入原文或算式") : L10n.tr("输入或粘贴原文")
    }
    var selectedRow: ResultRow {
        guard let inlinePreview else { return .translation }
        return inlinePreview.isStandalone || valueSelected || failure != nil ? .value : .translation
    }
    var canUndoClear: Bool { clearedDraft != nil && input.isEmpty && image == nil && !isComposing }
    var hasDraft: Bool { image != nil || input.contains { !$0.isWhitespace } }
    var canRetry: Bool { translationFailure?.canRetry == true && canTranslate }
    var canTranslate: Bool {
        !isImportingImage && !isRecognizingImage && !isTranslating && !isComposing && !exceedsLimit && hasDraft
            && inlinePreview?.isStandalone != true
    }

    var needsManualTranslation: Bool {
        canTranslate && typingTranslation == nil && result == nil && failure == nil
    }

    func prepareToShow(allowRetry: Bool = true) {
        invalidateIfDirectionChanged()
        invalidateIfEngineChanged()
        draftExpiry?.cancel()
        draftExpiry = nil
        if let closedAt, ContinuousClock.now >= closedAt + .seconds(retention.rawValue) {
            discardDraft()
        }
        closedAt = nil
        resetCopyFeedback()
        clipboardFeedback = nil
        focusRequest &+= 1
        if allowRetry, configurationDestination == .languagePacks, configuredEngine == .apple { retranslate() }
    }

    func returnFromSearch(original: String? = nil) {
        if let original, image == nil, input.isEmpty {
            input = original
            hasImportedSource = !original.isEmpty
        }
        focusRequest &+= 1
    }

    func didHide() {
        resultSelectionCount = 0
        valueSelected = false
        selectImportedText = false
        cancelClipboardImport()
        cancelTranslation()
        clearedDraft = nil
        isComposing = false
        resetCopyFeedback()
        closedAt = .now
        scheduleDraftExpiry()
        if input.isEmpty { undoGeneration &+= 1 }
    }

    func setDraftRetention(_ retention: QuickTranslationDraftRetention) {
        self.retention = retention
        scheduleDraftExpiry()
    }

    private func scheduleDraftExpiry() {
        draftExpiry?.cancel()
        draftExpiry = nil
        guard let closedAt, !input.isEmpty || image != nil else { return }
        let expiration = closedAt + .seconds(retention.rawValue)
        if expiration <= .now {
            discardDraft()
            return
        }
        draftExpiry = Task { [weak self] in
            do { try await Task.sleep(until: expiration, clock: .continuous) }
            catch { return }
            guard let self, !Task.isCancelled, self.closedAt == closedAt else { return }
            discardDraft()
            draftExpiry = nil
        }
    }

    private func discardDraft() {
        image = nil
        recognizedImageText = nil
        if input.isEmpty { invalidate() }
        else { input = "" }
    }

    func setDirection(source: LanguageSelection, target: LanguageSelection) {
        guard self.source != source || self.target != target else { return }
        state.quickSourceLanguage = source
        state.quickTargetLanguage = target
        invalidateIfDirectionChanged()
        if image != nil { translate() }
        else { scheduleTypingTranslation() }
    }

    /// A region translation can change the shared direction while a draft is hidden.
    func invalidateIfDirectionChanged() {
        guard source != draftSource || target != draftTarget else { return }
        if source != draftSource || (source.isAutomatic && target.isAutomatic != draftTarget.isAutomatic) {
            recognizedImageText = nil
        }
        draftSource = source
        draftTarget = target
        invalidate()
    }

    func canStartBrowserCommand(_ phrase: String, replacingAll: Bool = false) -> Bool {
        image == nil && (replacingAll || (!hasImportedSource && (isComposing || phrase.hasPrefix(input))))
    }

    func didEditFromKeyboard(_ text: String, isComposing: Bool, replacingAll: Bool = false) {
        guard image == nil else { return }
        if replacingAll { hasImportedSource = false }
        guard self.isComposing != isComposing || input != text else { return }
        cancelClipboardImport()
        self.isComposing = isComposing
        input = text
        scheduleTypingTranslation()
    }

    func restoreEditedSource(_ text: String) {
        didEditFromKeyboard(text, isComposing: false)
        hasImportedSource = !text.isEmpty
    }

    private func scheduleTypingTranslation() {
        typingTranslation?.cancel()
        typingTranslation = nil
        guard canTranslate, input.unicodeScalars.contains(where: CharacterSet.letters.contains) else { return }
        let engine = configuredEngine
        requestedEngine = engine
        // Keep the longer debounce for metered cloud requests.
        let delay: Duration = engine == .apple ? .milliseconds(320) : .milliseconds(550)
        typingTranslation = Task { [weak self] in
            do { try await Task.sleep(for: delay) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            typingTranslation = nil
            guard engine == configuredEngine else { return }
            translate()
        }
    }

    func didPaste(_ text: String, automatically: Bool = false) {
        cancelClipboardImport()
        let replacedImage = image != nil
        clearedDraft = nil
        isComposing = false
        image = nil
        recognizedImageText = nil
        input = text
        hasImportedSource = !text.isEmpty
        selectImportedText = automatically
        clipboardFeedback = nil
        if replacedImage { focusRequest &+= 1 }
        cancelTranslation()
        translate()
    }

    func didPasteImage(_ image: QuickTranslationImage) {
        cancelClipboardImport()
        isComposing = false
        clearedDraft = nil
        discardDraft()
        self.image = image
        translate()
    }

    func loadClipboardIfEmpty(from pasteboard: NSPasteboard? = nil,
                              accessBehavior: NSPasteboard.AccessBehavior? = nil) {
        guard state.quickTranslationAutoImport, !hasDraft, clearedDraft == nil, !isComposing else { return }
        let pasteboard = pasteboard ?? .general
        guard (accessBehavior ?? pasteboard.accessBehavior) != .alwaysDeny else {
            clipboardFeedback = L10n.tr("系统已阻止自动读取剪贴板，可按 ⌘V 粘贴。")
            return
        }
        guard QuickTranslationClipboard.allowsAutomaticImport(from: pasteboard) else { return }
        importClipboard(from: pasteboard, reportEmpty: false)
    }

    func didPasteClipboard(from pasteboard: NSPasteboard = .general) {
        importClipboard(from: pasteboard, reportEmpty: true)
    }

    private func importClipboard(from pasteboard: NSPasteboard, reportEmpty: Bool) {
        cancelClipboardImport()
        let containsImage = reportEmpty
            ? QuickTranslationClipboard.containsImage(in: pasteboard)
            : QuickTranslationClipboard.mayContainImage(in: pasteboard)
        if pasteboard.name == .general || containsImage {
            let generation = clipboardImportGeneration
            let revision = pasteboard.changeCount
            let engine = configuredEngine
            if containsImage {
                cancelTranslation()
                isImportingImage = true
            }
            clipboardImportTask = Task { [weak self] in
                defer {
                    if let self, self.clipboardImportGeneration == generation {
                        self.clipboardImportTask = nil
                        self.isImportingImage = false
                    }
                }
                guard !Task.isCancelled, revision == pasteboard.changeCount else { return }
                do {
                    let content = try await QuickTranslationClipboard.readAsync(from: pasteboard)
                    guard let self, !Task.isCancelled, self.clipboardImportGeneration == generation else { return }
                    guard engine == self.configuredEngine, revision == pasteboard.changeCount else { return }
                    if !reportEmpty {
                        guard self.state.quickTranslationAutoImport, !self.hasDraft,
                              self.clearedDraft == nil, !self.isComposing,
                              QuickTranslationClipboard.allowsAutomaticImport(from: pasteboard) else { return }
                    }
                    switch content {
                    case .text(let text): self.didPaste(text, automatically: !reportEmpty)
                    case .image(let image): self.didPasteImage(image)
                    case nil:
                        if reportEmpty {
                            self.pasteUnavailable()
                        } else if pasteboard.accessBehavior == .ask || pasteboard.accessBehavior == .alwaysDeny {
                            self.clipboardFeedback = L10n.tr("未能自动读取剪贴板，可按 ⌘V 粘贴。")
                        }
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, !Task.isCancelled, self.clipboardImportGeneration == generation else { return }
                    guard revision == pasteboard.changeCount else { return }
                    self.reportPasteError(error)
                }
            }
            return
        }

        do {
            switch try QuickTranslationClipboard.read(from: pasteboard) {
            case .text(let text): didPaste(text, automatically: !reportEmpty)
            case .image(let image): didPasteImage(image)
            case nil: if reportEmpty { pasteUnavailable() }
            }
        } catch {
            reportPasteError(error)
        }
    }

    private func cancelClipboardImport() {
        clipboardImportGeneration &+= 1
        clipboardImportTask?.cancel()
        clipboardImportTask = nil
        isImportingImage = false
    }

    func stop() {
        cancelClipboardImport()
        cancelTranslation()
    }

    func reportPasteError(_ error: any Error) {
        clipboardFeedback = error.localizedDescription
    }

    func reportPhraseError(_ message: String) {
        clipboardFeedback = message
    }

    func pasteUnavailable() {
        clipboardFeedback = L10n.tr("剪贴板中没有可粘贴的文字或图片")
    }

    func clear() {
        cancelClipboardImport()
        if image != nil || !input.isEmpty {
            clearedDraft = ClearedDraft(input: input, hasImportedSource: hasImportedSource,
                                        image: image, recognizedImageText: recognizedImageText,
                                        source: source, target: target, engine: configuredEngine, result: result,
                                        failure: translationFailure,
                                        wasTranslating: pendingTranslation != nil || typingTranslation != nil)
        }
        isComposing = false
        discardDraft()
        focusRequest &+= 1
    }

    func undoClear() -> Bool {
        guard let draft = clearedDraft, input.isEmpty, image == nil, !isComposing else { return false }
        cancelClipboardImport()
        clearedDraft = nil
        input = draft.input
        hasImportedSource = draft.hasImportedSource
        image = draft.image
        if draft.source == source, !source.isAutomatic || (draft.target == .auto) == (target == .auto) {
            recognizedImageText = draft.recognizedImageText
        }
        clipboardFeedback = nil
        focusRequest &+= 1

        if draft.source == source, draft.target == target, draft.engine == configuredEngine {
            if draft.result != nil || draft.failure != nil { requestedEngine = draft.engine }
            result = draft.result
            translationFailure = draft.failure
        }
        if draft.engine == configuredEngine, result == nil, failure == nil,
           draft.wasTranslating || draft.result != nil { translate() }
        return true
    }

    func selectResult() -> Bool {
        guard !isImportingImage, !isComposing else { return false }
        if let inlinePreview {
            guard inlinePreview.value != nil else { return false }
            valueSelected = result == nil || !valueSelected
        } else if result == nil {
            return false
        }
        resultSelectionCount &+= 1
        return true
    }

    @discardableResult
    func copyResult(_ row: ResultRow = .translation, to clipboard: NSPasteboard = .general) -> Bool {
        invalidateIfDirectionChanged()
        invalidateIfEngineChanged()
        guard !isImportingImage, !isComposing else { return false }
        let text: String
        switch row {
        case .translation:
            guard let result else { return false }
            text = result.text
        case .value:
            guard let value = inlinePreview?.value else { return false }
            text = value.text
        }
        let success = QuickTranslationClipboard.copyGeneratedText(text, to: clipboard)
        resetCopyFeedback()
        clipboardFeedback = success ? nil : L10n.tr("未能写入剪贴板，请再试一次")
        if success {
            copiedRow = row
            let deadline = ContinuousClock.now + copyFeedbackDuration
            resetCopyTask = Task { [weak self] in
                do { try await Task.sleep(until: deadline, clock: .continuous) }
                catch { return }
                self?.copiedRow = nil
                self?.resetCopyTask = nil
            }
        }
        return success
    }

    private func resetCopyFeedback() {
        resetCopyTask?.cancel()
        resetCopyTask = nil
        copiedRow = nil
    }

    func translate() {
        startTranslation(useSavedPhrases: true)
    }

    func retranslate() {
        startTranslation(useSavedPhrases: false)
    }

    private func startTranslation(useSavedPhrases: Bool) {
        invalidateIfDirectionChanged()
        guard canTranslate else { return }
        invalidate()
        let engine = configuredEngine
        requestedEngine = engine
        let request = self.request
        let image = self.image
        let needsRecognition = image != nil && recognizedImageText == nil
        let existingText = recognizedImageText ?? input.trimmingCharacters(in: .whitespacesAndNewlines)
        let recognizeImage = self.recognizeImage
        isRecognizingImage = needsRecognition
        isTranslating = !needsRecognition
        let (source, target, performTranslation, state) = (source, target, performTranslation, state)
        pendingTranslation = Task { [weak self] in
            do {
                try Task.checkCancellation()
                var text = existingText
                if let image, needsRecognition {
                    text = try await recognizeImage(image, source, target)
                    guard let self, acceptsTranslation(request, engine: engine) else { return }
                    recognizedImageText = text
                    isRecognizingImage = false
                    isTranslating = true
                }
                let translation: QuickTextTranslation.Result
                if let performTranslation {
                    translation = try await performTranslation(text, source, target, engine)
                } else {
                    translation = try await QuickTextTranslation.translate(
                        text, from: source, to: target, state: state, engine: engine,
                        useSavedPhrases: useSavedPhrases
                    ) { [weak self] partial in
                        Task { @MainActor [weak self] in
                            guard let self, self.isTranslating,
                                  self.acceptsTranslation(request, engine: engine) else { return }
                            self.streamingText = partial
                        }
                    }
                }
                guard let self, acceptsTranslation(request, engine: engine) else { return }
                streamingText = nil
                result = translation
                isTranslating = false
                pendingTranslation = nil
            } catch {
                guard let self, acceptsTranslation(request, engine: engine) else { return }
                streamingText = nil
                isRecognizingImage = false
                isTranslating = false
                pendingTranslation = nil
                guard !(error is CancellationError) else { return }
                if image != nil, (error as? QuickTextTranslation.ValidationError) == .inputTooLong {
                    translationFailure = .init(message: L10n.tr("图片文字太多，请裁剪后分次翻译。"))
                } else if case QuickTranslationImageRecognition.RecognitionError.failed = error {
                    translationFailure = .init(message: error.localizedDescription, canRetry: true)
                } else {
                    translationFailure = QuickTextTranslation.providerFailure(for: error)
                        ?? .init(message: error.localizedDescription)
                }
            }
        }
    }

    func cancelTranslation() {
        streamingText = nil
        request &+= 1
        typingTranslation?.cancel()
        typingTranslation = nil
        pendingTranslation?.cancel()
        pendingTranslation = nil
        isRecognizingImage = false
        isTranslating = false
    }

    private func invalidate() {
        cancelTranslation()
        resultSelectionCount = 0
        requestedEngine = nil
        result = nil
        translationFailure = nil
        clipboardFeedback = nil
        resetCopyFeedback()
    }

    func invalidateIfEngineChanged() {
        if let requestedEngine, requestedEngine != configuredEngine { invalidate() }
    }

    private func acceptsTranslation(_ request: Int, engine: TranslationEngine) -> Bool {
        guard self.request == request, !Task.isCancelled else { return false }
        if engine != configuredEngine {
            invalidate()
            return false
        }
        invalidateIfDirectionChanged()
        return self.request == request
    }
}
