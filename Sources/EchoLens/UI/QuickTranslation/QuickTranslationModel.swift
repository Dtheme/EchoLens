import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class QuickTranslationModel {
    typealias Translation = @MainActor (String, LanguageSelection, LanguageSelection, TranslationEngine) async throws -> QuickTextTranslation.Result
    typealias ImageRecognition = @Sendable (QuickTranslationImage) async throws -> String

    private struct ClearedDraft {
        let input: String
        let image: QuickTranslationImage?
        let recognizedImageText: String?
        let source: LanguageSelection
        let target: LanguageSelection
        let engine: TranslationEngine
        let result: QuickTextTranslation.Result?
        let failure: String?
        let configurationDestination: QuickTextTranslation.ConfigurationDestination?
        let wasTranslating: Bool
    }

    private let state: AppState
    private let performTranslation: Translation
    private let recognizeImage: @Sendable (QuickTranslationImage, SpeechLanguage?, Bool) async throws -> String
    @ObservationIgnored private var pendingTranslation: Task<Void, Never>?
    @ObservationIgnored private var typingTranslation: Task<Void, Never>?
    @ObservationIgnored private var clipboardImportTask: Task<Void, Never>?
    @ObservationIgnored private var clipboardImportGeneration = 0
    @ObservationIgnored private var request = 0
    @ObservationIgnored private var requestedEngine: TranslationEngine?
    @ObservationIgnored private var retention: QuickTranslationDraftRetention
    @ObservationIgnored private var closedAt: ContinuousClock.Instant?
    @ObservationIgnored private var draftExpiry: Task<Void, Never>?
    @ObservationIgnored private var recognizedImageText: String?
    @ObservationIgnored private var clearedDraft: ClearedDraft?

    var input = "" {
        didSet {
            guard oldValue != input else { return }
            if !input.isEmpty { clearedDraft = nil }
            invalidate()
        }
    }
    var source: LanguageSelection { state.quickSourceLanguage }
    var target: LanguageSelection { state.quickTargetLanguage }
    private(set) var result: QuickTextTranslation.Result?
    private(set) var failure: String?
    private(set) var configurationDestination: QuickTextTranslation.ConfigurationDestination?
    private(set) var clipboardFeedback: String?
    private(set) var image: QuickTranslationImage?
    private(set) var isRecognizingImage = false
    private(set) var isTranslating = false
    private(set) var didCopy = false
    private(set) var focusRequest = 0
    private var isComposing = false

    init(
        state: AppState? = nil,
        retention: QuickTranslationDraftRetention = .current,
        recognizeImage: ImageRecognition? = nil,
        translate: Translation? = nil
    ) {
        let state = state ?? .shared
        self.state = state
        self.retention = retention
        if let recognizeImage {
            self.recognizeImage = { image, _, _ in try await recognizeImage(image) }
        } else {
            self.recognizeImage = { image, language, restrictAutomaticToPair in
                try await QuickTranslationImageRecognition.recognize(
                    image, preferredLanguage: language, restrictAutomaticToPair: restrictAutomaticToPair
                )
            }
        }
        performTranslation = translate ?? { text, source, target, engine in
            try await QuickTextTranslation.translate(text, from: source, to: target, state: state, engine: engine)
        }
    }

    var engine: TranslationEngine {
        result?.engine ?? configuredEngine
    }

    var configuredEngine: TranslationEngine { state.quickTranslationEngine }

    var characterCount: Int { input.count }
    var exceedsLimit: Bool { characterCount > QuickTextTranslation.maximumCharacters }
    var hasDraft: Bool { image != nil || input.contains { !$0.isWhitespace } }
    var canFixInSettings: Bool { configurationDestination != nil }
    var canTranslate: Bool {
        !isRecognizingImage && !isTranslating && !isComposing && !exceedsLimit && hasDraft
    }
    func prepareToShow() {
        invalidateIfEngineChanged()
        draftExpiry?.cancel()
        draftExpiry = nil
        if let closedAt, ContinuousClock.now >= closedAt + .seconds(retention.rawValue) {
            discardDraft()
        }
        closedAt = nil
        didCopy = false
        clipboardFeedback = nil
        focusRequest &+= 1
    }

    func didHide() {
        cancelClipboardImport()
        cancelTranslation()
        clearedDraft = nil
        isComposing = false
        didCopy = false
        closedAt = .now
        scheduleDraftExpiry()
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
        let recognitionChanged = self.source != source || (source == .auto && (self.target == .auto) != (target == .auto))
        state.quickSourceLanguage = source
        state.quickTargetLanguage = target
        if image != nil {
            cancelTranslation()
            if recognitionChanged { recognizedImageText = nil }
            translate()
        } else {
            invalidate()
            scheduleTypingTranslation()
        }
    }

    func didEditFromKeyboard(_ text: String, isComposing: Bool) {
        guard image == nil else { return }
        guard self.isComposing != isComposing || input != text else { return }
        cancelClipboardImport()
        self.isComposing = isComposing
        input = text
        scheduleTypingTranslation()
    }

    private func scheduleTypingTranslation() {
        typingTranslation?.cancel()
        typingTranslation = nil
        guard canTranslate, input.unicodeScalars.contains(where: CharacterSet.letters.contains) else { return }
        typingTranslation = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(550)) }
            catch { return }
            guard let self, !Task.isCancelled else { return }
            typingTranslation = nil
            translate()
        }
    }

    func didPaste(_ text: String) {
        cancelClipboardImport()
        let replacedImage = image != nil
        clearedDraft = nil
        isComposing = false
        image = nil
        recognizedImageText = nil
        input = text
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

    func loadClipboardIfEmpty(from pasteboard: NSPasteboard? = nil) {
        guard state.quickTranslationAutoImport, !hasDraft, clearedDraft == nil, !isComposing else { return }
        let pasteboard = pasteboard ?? .general
        guard QuickTranslationClipboard.allowsAutomaticImport(from: pasteboard) else { return }
        importClipboard(from: pasteboard, reportEmpty: false)
    }

    func didPasteClipboard(from pasteboard: NSPasteboard = .general) {
        importClipboard(from: pasteboard, reportEmpty: true)
    }

    private func importClipboard(from pasteboard: NSPasteboard, reportEmpty: Bool) {
        cancelClipboardImport()
        if pasteboard.name == .general {
            let generation = clipboardImportGeneration
            clipboardImportTask = Task { [weak self] in
                do {
                    let content = try await QuickTranslationClipboard.readAsync(from: pasteboard)
                    guard let self, !Task.isCancelled, self.clipboardImportGeneration == generation else { return }
                    self.clipboardImportTask = nil
                    if !reportEmpty {
                        guard self.state.quickTranslationAutoImport, !self.hasDraft,
                              self.clearedDraft == nil, !self.isComposing,
                              QuickTranslationClipboard.allowsAutomaticImport(from: pasteboard) else { return }
                    }
                    switch content {
                    case .text(let text): self.didPaste(text)
                    case .image(let image): self.didPasteImage(image)
                    case nil: if reportEmpty { self.pasteUnavailable() }
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard let self, !Task.isCancelled, self.clipboardImportGeneration == generation else { return }
                    self.clipboardImportTask = nil
                    self.reportPasteError(error)
                }
            }
            return
        }

        do {
            switch try QuickTranslationClipboard.read(from: pasteboard) {
            case .text(let text): didPaste(text)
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
    }

    func reportPasteError(_ error: any Error) {
        clipboardFeedback = error.localizedDescription
    }

    func pasteUnavailable() {
        clipboardFeedback = "剪贴板中没有可粘贴的文字或图片"
    }

    func clear() {
        cancelClipboardImport()
        if image != nil || !input.isEmpty {
            clearedDraft = ClearedDraft(input: input, image: image, recognizedImageText: recognizedImageText,
                                        source: source, target: target, engine: configuredEngine, result: result, failure: failure,
                                        configurationDestination: configurationDestination,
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
        image = draft.image
        if draft.source == source, source != .auto || (draft.target == .auto) == (target == .auto) {
            recognizedImageText = draft.recognizedImageText
        }
        clipboardFeedback = nil
        focusRequest &+= 1

        if draft.source == source, draft.target == target, draft.engine == configuredEngine {
            if draft.result != nil || draft.failure != nil { requestedEngine = draft.engine }
            result = draft.result
            failure = draft.failure
            configurationDestination = draft.configurationDestination
        }
        if result == nil, failure == nil, draft.wasTranslating || draft.result != nil { translate() }
        return true
    }

    @discardableResult
    func copyResult(to clipboard: NSPasteboard = .general) -> Bool {
        guard let result else { return false }
        clipboard.clearContents()
        didCopy = clipboard.setString(result.text, forType: .string)
        clipboardFeedback = didCopy ? nil : "未能写入剪贴板，请再试一次"
        return didCopy
    }

    func translate() {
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
        let (source, target, performTranslation) = (source, target, performTranslation)
        pendingTranslation = Task { [weak self] in
            do {
                try Task.checkCancellation()
                var text = existingText
                if let image, needsRecognition {
                    text = try await recognizeImage(image, source.concrete, target == .auto)
                    guard let self, acceptsTranslation(request, engine: engine) else { return }
                    recognizedImageText = text
                    isRecognizingImage = false
                    isTranslating = true
                }
                let translation = try await performTranslation(text, source, target, engine)
                guard let self, acceptsTranslation(request, engine: engine) else { return }
                result = translation
                isTranslating = false
                pendingTranslation = nil
            } catch {
                guard let self, acceptsTranslation(request, engine: engine) else { return }
                isRecognizingImage = false
                isTranslating = false
                pendingTranslation = nil
                guard !(error is CancellationError) else { return }
                let providerFailure = QuickTextTranslation.providerFailure(for: error)
                if image != nil, (error as? QuickTextTranslation.ValidationError) == .inputTooLong {
                    failure = "图片文字太多，请裁剪后分次翻译。"
                } else {
                    failure = providerFailure?.errorDescription ?? error.localizedDescription
                }
                configurationDestination = providerFailure?.destination
            }
        }
    }

    func cancelTranslation() {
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
        requestedEngine = nil
        result = nil
        failure = nil
        configurationDestination = nil
        clipboardFeedback = nil
        didCopy = false
    }

    func invalidateIfEngineChanged() {
        if let requestedEngine, requestedEngine != configuredEngine { invalidate() }
    }

    private func acceptsTranslation(_ request: Int, engine: TranslationEngine) -> Bool {
        guard self.request == request, !Task.isCancelled else { return false }
        if engine == configuredEngine { return true }
        invalidate()
        return false
    }
}
