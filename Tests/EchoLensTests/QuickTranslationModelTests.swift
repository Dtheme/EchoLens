import AppKit
import Testing
@testable import EchoLens

@MainActor
struct QuickTranslationModelTests {
    @Test func replacingOrClosingTheInputDiscardsPendingTranslations() async throws {
        let translator = PendingTranslations()
        defer { translator.finishAll() }
        let model = QuickTranslationModel(retention: .threeMinutes, translate: { text, _, _, _ in
            await translator.translate(text)
        })

        model.input = "First draft"
        model.translate()
        let firstStarted = try await waitFor { translator.hasRequest("First draft") }
        try #require(firstStarted)

        model.input = "Second draft"
        model.translate()
        let secondStarted = try await waitFor { translator.hasRequest("Second draft") }
        try #require(secondStarted)

        translator.finish("First draft")
        let firstReturned = try await waitFor { translator.didReturn("First draft") }
        try #require(firstReturned)
        #expect(model.result == nil)
        #expect(model.isTranslating)
        translator.finish("Second draft")
        let secondDisplayed = try await waitFor { model.result != nil }
        try #require(secondDisplayed)
        #expect(model.result?.text == "Second draft")

        model.input = "Unfinished draft"
        model.translate()
        let unfinishedStarted = try await waitFor { translator.hasRequest("Unfinished draft") }
        try #require(unfinishedStarted)
        model.didHide()
        translator.finish("Unfinished draft")
        model.prepareToShow()
        let unfinishedReturned = try await waitFor { translator.didReturn("Unfinished draft") }
        try #require(unfinishedReturned)

        #expect(model.input == "Unfinished draft")
        #expect(!model.isTranslating)
        #expect(model.result == nil)
    }

    @Test func changingRetentionClearsTheDraftWhenTheWindowIsClosed() {
        let model = QuickTranslationModel(retention: .fiveMinutes)
        model.input = "Draft"
        model.didHide()
        #expect(model.input == "Draft")

        model.setDraftRetention(.clear)
        #expect(model.input.isEmpty)
        model.prepareToShow()
        model.input = "Another draft"
        model.didHide()
        #expect(model.input.isEmpty)
    }

    @Test func composingTextStaysLocalAndPastingBypassesTheTypingDelay() async throws {
        let translator = PendingTranslations()
        defer { translator.finishAll() }
        let model = QuickTranslationModel(translate: { text, _, _, _ in await translator.translate(text) })

        model.didEditFromKeyboard("tushuguan", isComposing: true)
        #expect(!model.canTranslate)
        model.translate()
        try await Task.sleep(for: .milliseconds(575))
        #expect(!translator.hasRequest("tushuguan"))

        model.didEditFromKeyboard("图书馆", isComposing: false)
        #expect(model.canTranslate)
        let translationStarted = try await waitFor { translator.hasRequest("图书馆") }
        try #require(translationStarted)

        model.didPaste("The library opens at nine.")
        #expect(model.isTranslating)
        let pasteStarted = try await waitFor { translator.hasRequest("The library opens at nine.") }
        try #require(pasteStarted)
    }

    @Test func openingWithAnEmptyDraftImportsOnlyUnprotectedClipboardText() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let clipboardText = "The library opens at nine."
        let concealment = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
        let privateItem = NSPasteboardItem()
        privateItem.setString("Private", forType: .string)
        privateItem.setData(Data(), forType: concealment)
        try #require(pasteboard.writeObjects([privateItem]))

        let model = QuickTranslationModel(retention: .threeMinutes, translate: { text, _, _, _ in
            .init(text: "译文：\(text)", source: .english, target: .chinese, engine: .apple)
        })
        model.loadClipboardIfEmpty(from: pasteboard)
        #expect(!model.hasDraft)
        #expect(!model.isTranslating)

        pasteboard.clearContents()
        try #require(pasteboard.setString(clipboardText, forType: .string))
        model.loadClipboardIfEmpty(from: pasteboard)
        #expect(model.input == clipboardText)
        #expect(model.isTranslating)
        let translated = try await waitFor { model.result != nil }
        try #require(translated)
        #expect(model.result?.text == "译文：\(clipboardText)")

        model.didHide()
        model.prepareToShow()
        pasteboard.clearContents()
        try #require(pasteboard.setString("Another clipboard item", forType: .string))
        model.loadClipboardIfEmpty(from: pasteboard)
        #expect(model.input == clipboardText)
    }

    @Test func keepsTheImagePreviewAndRoutesToSettingsWhenItsTranslationNeedsAKey() async throws {
        let image = try makeImage()
        let model = QuickTranslationModel(
            retention: .threeMinutes,
            recognizeImage: { _ in "Library" },
            translate: { text, _, _, _ in
                #expect(text == "Library")
                throw TranslatorError.missingAPIKey("DeepSeek")
            }
        )

        model.didPasteImage(image)
        #expect(model.image != nil)
        #expect(model.isRecognizingImage)
        let failed = try await waitFor { model.failure != nil }
        try #require(failed)
        #expect(model.configurationDestination == .cloud)
        #expect(model.image != nil)
        #expect(!model.isRecognizingImage)
        #expect(!model.isTranslating)

        model.didHide()
        #expect(model.image != nil)
        model.setDraftRetention(.clear)
        #expect(model.image == nil)
        #expect(model.failure == nil)
    }

    @Test func undoingClearRestoresImageAndItsExistingTranslation() async throws {
        let image = try makeImage()
        let expected = QuickTextTranslation.Result(text: "图书馆", source: .english, target: .chinese, engine: .apple)
        var translationCount = 0
        let model = QuickTranslationModel(recognizeImage: { _ in "Library" }, translate: { _, _, _, _ in
            translationCount += 1
            return expected
        })

        model.didPasteImage(image)
        let translated = try await waitFor { model.result == expected }
        try #require(translated)

        model.clear()
        #expect(model.image == nil)
        #expect(model.result == nil)

        #expect(model.undoClear())
        #expect(model.image?.cgImage === image.cgImage)
        #expect(model.result == expected)
        #expect(!model.isRecognizingImage)
        #expect(!model.isTranslating)
        #expect(translationCount == 1)
    }

    @Test func typingOrClosingInvalidatesUndoingAQuickTranslationClear() {
        let model = QuickTranslationModel(retention: .threeMinutes)
        model.input = "Original draft"
        model.clear()
        #expect(model.undoClear())
        #expect(model.input == "Original draft")

        model.clear()
        model.didEditFromKeyboard("New draft", isComposing: false)
        model.didEditFromKeyboard("", isComposing: false)
        #expect(!model.undoClear())

        model.input = "Another draft"
        model.clear()
        model.didHide()
        model.prepareToShow()
        #expect(!model.undoClear())
    }

    @Test func disabledOrDeniedClipboardImportStillAllowsManualPaste() async throws {
        let suite = "EchoLens.QuickClipboard.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.quickTranslationAutoImport = false
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let text = "Read only after manual paste."
        try #require(pasteboard.setString(text, forType: .string))

        var requests: [String] = []
        let model = QuickTranslationModel(state: state, translate: { text, _, _, engine in
            requests.append(text)
            return .init(text: "已翻译", source: .english, target: .chinese, engine: engine)
        })
        model.loadClipboardIfEmpty(from: pasteboard)
        #expect(model.clipboardFeedback == nil)
        #expect(model.input.isEmpty)

        state.quickTranslationAutoImport = true
        model.loadClipboardIfEmpty(from: pasteboard, accessBehavior: .alwaysDeny)
        #expect(model.clipboardFeedback?.contains("⌘V") == true)
        #expect(model.input.isEmpty)
        #expect(!model.isTranslating)
        #expect(requests.isEmpty)

        model.didPasteClipboard(from: pasteboard)
        #expect(model.input == text)
        #expect(model.clipboardFeedback == nil)
        let translated = try await waitFor { model.result != nil }
        try #require(translated)
        #expect(requests == [text])
    }

    @Test func switchingEnginesDiscardsOldWorkAndRoutesTextAndRecognizedImagesTogether() async throws {
        let suite = "EchoLens.QuickEngineModel.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        let translator = PendingTranslations()
        defer { translator.finishAll() }
        var requestedEngines: [TranslationEngine] = []
        let model = QuickTranslationModel(state: state, recognizeImage: { _ in "Image words" }, translate: { text, _, _, engine in
            requestedEngines.append(engine)
            if text == "Old request" { return await translator.translate(text) }
            return .init(text: text, source: .english, target: .chinese, engine: engine)
        })

        model.didPaste("Old request")
        let firstStarted = try await waitFor { translator.hasRequest("Old request") }
        try #require(firstStarted)
        #expect(state.chooseQuickTranslationEngine(.customAI, keyProvider: { _, _ in "test-key" }))
        model.invalidateIfEngineChanged()
        #expect(!model.isTranslating)
        translator.finish("Old request")
        let firstReturned = try await waitFor { translator.didReturn("Old request") }
        try #require(firstReturned)
        #expect(model.result == nil)
        #expect(state.translationEngine == .apple)

        model.didPaste("New request")
        let textTranslated = try await waitFor { model.result?.text == "New request" }
        try #require(textTranslated)
        #expect(model.result?.engine == .custom)

        model.didPasteImage(try makeImage())
        let imageTranslated = try await waitFor { model.result?.text == "Image words" }
        try #require(imageTranslated)
        #expect(model.result?.engine == .custom)

        #expect(state.chooseQuickTranslationEngine(.apple))
        model.prepareToShow()
        #expect(model.result == nil)
        model.translate()
        let localImageTranslated = try await waitFor { model.result?.engine == .apple }
        try #require(localImageTranslated)
        #expect(model.result?.text == "Image words")
        #expect(requestedEngines == [.apple, .custom, .custom, .apple])
    }

    @Test func changingProviderDoesNotResubmitPendingKeyboardInput() async throws {
        let suite = "EchoLensTests.Debounce.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        var requests = 0
        let model = QuickTranslationModel(state: state, translate: { _, _, _, engine in
            requests += 1
            return .init(text: "译文", source: .english, target: .chinese, engine: engine)
        })
        model.didEditFromKeyboard("Local draft", isComposing: false)
        try #require(state.chooseQuickTranslationEngine(.customAI, keyProvider: { _, _ in "sample" }))
        model.invalidateIfEngineChanged()
        try await Task.sleep(for: .milliseconds(600))
        #expect(requests == 0)
        #expect(model.input == "Local draft")
        #expect(model.canTranslate)
    }

    @Test func byteLimitAndUndoAvailabilityAgreeWithTheEditor() {
        let model = QuickTranslationModel()
        model.input = String(repeating: "👩🏽‍💻", count: 2_000)
        #expect(model.input.count == 2_000)
        #expect(model.exceedsLimit)
        #expect(!model.canTranslate)
        model.clear()
        #expect(model.canUndoClear)
        #expect(model.undoClear())
        #expect(!model.canUndoClear)
    }

    @Test func copiedFeedbackExpiresWithoutLosingTheResult() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = QuickTranslationModel(copyFeedbackDuration: .milliseconds(40), translate: { _, _, _, engine in
            .init(text: "译文", source: .english, target: .chinese, engine: engine)
        })
        model.didPaste("Text")
        try #require(await waitFor { model.result != nil })
        #expect(model.copyResult(to: board))
        #expect(model.didCopy)
        try #require(await waitFor { !model.didCopy })
        #expect(model.result?.text == "译文")
        #expect(board.string(forType: .string) == "译文")
    }

    @Test func retainedDraftAndPinnedRegionUseTheirOwnCurrentDirection() async throws {
        let suite = "EchoLensTests.SharedDirection.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        let quick = QuickTranslationModel(state: state, retention: .fiveMinutes, translate: { _, _, _, engine in
            .init(text: "原译文", source: .english, target: .chinese, engine: engine)
        })
        quick.didPaste("A retained draft")
        try #require(await waitFor { quick.result != nil })
        quick.didHide()

        let region = AnchoredRegionTranslationModel(state: state)
        region.togglePin()
        region.setDirection(source: .japanese, target: .english)
        quick.prepareToShow()
        #expect(quick.result == nil)
        #expect(quick.input == "A retained draft")
        #expect(quick.needsManualTranslation)
        quick.setDirection(source: .english, target: .chinese)
        #expect(!quick.needsManualTranslation)
        #expect(region.source == .japanese)
        #expect(region.target == .english)
        quick.stop()
        #expect(quick.needsManualTranslation)
    }

    private func makeImage() throws -> QuickTranslationImage {
        let context = try #require(CGContext(data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        return QuickTranslationImage(cgImage: try #require(context.makeImage()))
    }

    private func waitFor(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(2)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }
}

@MainActor
private final class PendingTranslations {
    private var requests: [String: CheckedContinuation<QuickTextTranslation.Result, Never>] = [:]
    private var returned: Set<String> = []

    func translate(_ text: String) async -> QuickTextTranslation.Result {
        let result = await withCheckedContinuation { requests[text] = $0 }
        returned.insert(text)
        return result
    }

    func hasRequest(_ text: String) -> Bool { requests[text] != nil }
    func didReturn(_ text: String) -> Bool { returned.contains(text) }

    func finish(_ text: String) {
        requests.removeValue(forKey: text)?.resume(returning: .init(text: text, source: .english, target: .chinese, engine: .apple))
    }

    func finishAll() {
        for text in Array(requests.keys) { finish(text) }
    }
}
