import AppKit
import Carbon
import Testing
@testable import EchoLens

@MainActor
struct QuickTranslationModelTests {
    @Test func directTypingReplacesOnlyFreshClipboardTextAndKeepsDivisionInTheEditor() async throws {
        _ = NSApplication.shared
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let suite = "EchoLens.InlineTyping.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.quickTranslationAutoImport = true
        let draft = QuickTranslationModel(state: state, retention: .threeMinutes, translate: { text, _, _, engine in
            #expect(text == "sample")
            return .init(text: "样例", source: .english, target: .chinese, engine: engine)
        })
        try #require(board.setString("sample", forType: .string))
        draft.loadClipboardIfEmpty(from: board)
        try #require(await waitFor { draft.result != nil })
        let panel = QuickTranslationPanel(size: NSSize(width: 620, height: 126))
        let host = OverlayHostingView(rootView: QuickTranslationView(model: draft, onClose: {}))
        panel.contentView = host
        defer { panel.contentView = nil }
        host.layoutSubtreeIfNeeded()
        func source(in view: NSView) -> NSTextView? {
            if let editor = view as? NSTextView, editor.isEditable { return editor }
            return view.subviews.lazy.compactMap { source(in: $0) }.first
        }
        let editor = try #require(source(in: host))
        try #require(panel.makeFirstResponder(editor))
        #expect(editor.selectedRange() == NSRange(location: 0, length: 6))
        panel.onSlash = { untouched in untouched || draft.input.isEmpty }
        panel.onConfirm = { draft.copyResult(draft.selectedRow, to: board) }
        for (key, text) in [(kVK_ANSI_1, "1"), (kVK_ANSI_2, "2"), (kVK_ANSI_Slash, "/"),
                            (kVK_ANSI_4, "4"), (kVK_Return, "\r")] {
            let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: panel.windowNumber, context: nil, characters: text,
                charactersIgnoringModifiers: text, isARepeat: false, keyCode: UInt16(key)))
            panel.sendEvent(event)
        }
        #expect(draft.input == "12/4")
        #expect(board.string(forType: .string) == "3")
        #expect(!draft.selectImportedText)
        draft.didHide()
        draft.prepareToShow()
        #expect(draft.input == "12/4" && !draft.selectImportedText)
        draft.didPaste("sample")
        #expect(!draft.selectImportedText)
    }

    @Test func arithmeticNeedsNoPrefixAndNeverAutomaticallyTranslatesOrOpensAnApp() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.setString("unchanged", forType: .string))
        let model = QuickTranslationModel(translate: { _, _, _, _ in
            Issue.record("A standalone expression reached the translator")
            throw CancellationError()
        })
        model.didEditFromKeyboard("(128+72)*0.85", isComposing: true)
        #expect(model.inlinePreview == nil)
        model.didEditFromKeyboard("(128+72)*0.85", isComposing: false)
        #expect(model.inlinePreview?.value?.text == "170")
        #expect(!model.canTranslate && !model.needsManualTranslation)
        #expect(model.selectedRow == .value)
        #expect(board.string(forType: .string) == "unchanged")
        try #require(model.copyResult(model.selectedRow, to: board))
        #expect(board.string(forType: .string) == "170")
        #expect(!QuickTranslationClipboard.allowsAutomaticImport(from: board))
        model.didPaste("１＋２")
        #expect(model.inlinePreview?.value?.text == "3")
        #expect(!model.isTranslating)
        model.didPaste("1/3")
        try #require(model.copyResult(model.selectedRow, to: board))
        #expect(board.string(forType: .string) == "0.333333333333")
        for text in ["12+", "1/0", "2**3"] {
            model.didEditFromKeyboard(text, isComposing: false)
            guard case .notice = model.inlinePreview else { Issue.record("Expected calculation feedback"); return }
            #expect(!model.copyResult(model.selectedRow, to: board))
            model.translate()
            model.retranslate()
            #expect(!model.isTranslating)
            #expect(board.string(forType: .string) == "0.333333333333")
        }
        await Task.yield()
    }

    @Test func mixedResultsCanBeSelectedAndCopiedIndependently() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let model = QuickTranslationModel(translate: { text, _, _, engine in
            #expect(text == "Total: 128 × 2")
            return .init(text: "合计 128 × 2", source: .english, target: .chinese, engine: engine)
        })
        model.didPaste("Total: 128 × 2")
        #expect(model.inlinePreview?.value?.text == "256")
        #expect(model.selectedRow == .translation)
        #expect(model.selectResult())
        #expect(model.selectedRow == .value)
        try #require(await waitFor { model.result != nil })
        #expect(model.selectedRow == .value)
        try #require(model.copyResult(model.selectedRow, to: board))
        #expect(board.string(forType: .string) == "256")
        #expect(model.copiedRow == .value)
        #expect(model.selectResult())
        #expect(model.selectedRow == .translation)
        try #require(model.copyResult(model.selectedRow, to: board))
        #expect(board.string(forType: .string) == "合计 128 × 2")
        model.clear()
        #expect(model.inlinePreview == nil && model.result == nil)
        #expect(model.undoClear())
        #expect(model.inlinePreview?.value?.text == "256")
        #expect(model.result != nil)
        model.didEditFromKeyboard("2026-12-29", isComposing: false)
        #expect(model.inlinePreview == nil && model.result == nil)
        #expect(model.selectedRow == .translation)
    }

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

    @Test func reopeningRetainedDraftRetriesAfterLanguagePackInstallation() async throws {
        let suite = "EchoLens.QuickLanguagePack.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var installed = false
        let model = QuickTranslationModel(state: AppState(defaults: defaults), retention: .threeMinutes,
                                          translate: { _, _, _, _ in
            guard installed else { throw TranslatorError.languageNotInstalled("English → 中文") }
            return .init(text: "路标", source: .english, target: .chinese, engine: .apple)
        })
        model.didPaste("guidepost")
        let failed = try await waitFor { model.configurationDestination == .languagePacks }
        try #require(failed)
        #expect(!model.canRetry)
        #expect(model.failure?.contains("⌘") == true)

        model.didHide()
        installed = true
        model.prepareToShow(allowRetry: false)
        #expect(!model.isTranslating)
        #expect(model.configurationDestination == .languagePacks)
        model.didHide()
        model.prepareToShow()
        let finished = try await waitFor { !model.isTranslating }
        try #require(finished)
        #expect(model.result?.text == "路标")
        #expect(model.failure == nil)
        #expect(model.configurationDestination == nil)
    }

    @Test func languagePackGuidanceRespectsImmediateDraftClearing() async throws {
        let model = QuickTranslationModel(retention: .clear, translate: { _, _, _, _ in
            throw TranslatorError.languageNotInstalled("English → 中文")
        })
        model.didPaste("guidepost")
        let failed = try await waitFor { model.failure != nil }
        try #require(failed)
        #expect(model.failure?.contains(L10n.tr("安装后请重新输入或粘贴原文。")) == true)
        model.didHide()
        model.prepareToShow()
        #expect(!model.hasDraft)
        #expect(!model.isTranslating)
    }

    @Test func emptyCloudResultOffersRetryButFilteredTextDoesNot() async throws {
        for (reason, shouldRetry) in [("stop", true), ("content_filter", false)] {
            let response = Data(#"{"choices":[{"message":{"content":""},"finish_reason":"\#(reason)"}]}"#.utf8)
            let model = QuickTranslationModel(translate: { _, _, _, _ in
                let text = try CloudTranslator.decodeChatResponse(from: response, options: .init(isWrittenText: true))
                return .init(text: text, source: .english, target: .chinese, engine: .custom)
            })
            model.didPaste("guidepost")
            let failed = try await waitFor { model.failure != nil }
            try #require(failed)
            #expect(model.canRetry == shouldRetry)
        }
    }

    @Test func retryRequiresARecoverableFailureAndTheOriginalInput() async throws {
        for (error, retry) in [
            (TranslatorError.http(413, ""), false),
            (.http(401, ""), false),
            (.http(429, ""), true),
            (.http(503, ""), true),
            (.badResponse("无法解析模型响应"), false)
        ] {
            let model = QuickTranslationModel(translate: { _, _, _, _ in throw error })
            model.didPaste("guidepost")
            let failed = try await waitFor { model.failure != nil }
            try #require(failed)
            #expect(model.canRetry == retry)
            model.clear()
            #expect(!model.canRetry)
            try #require(model.undoClear())
            #expect(model.canRetry == retry)
            model.input = "another word"
            #expect(!model.canRetry)
        }
    }

    @Test func unsupportedInputDoesNotOfferRetryInEitherPanel() async throws {
        let text = String(repeating: "a", count: QuickTextTranslation.maximumCharacters + 1)
        let quick = QuickTranslationModel()
        quick.didPaste(text)
        #expect(!quick.canRetry)

        let region = AnchoredRegionTranslationModel()
        region.sourceText = text
        region.translateEditedTextNow()
        let failed = try await waitFor { region.failure != nil }
        try #require(failed)
        #expect(!region.canRetry)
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

    @Test func clipboardImportHonorsBooleanAndLaunchArgumentOverrides() throws {
        let suite = "EchoLens.ImportOverride.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AppState(defaults: defaults).quickTranslationAutoImport)
        for value in [false, "NO", "0"] as [Any] {
            defaults.set(value, forKey: "quickTranslationAutoImport")
            #expect(!AppState(defaults: defaults).quickTranslationAutoImport)
        }
        for value in [true, "YES", "1"] as [Any] {
            defaults.set(value, forKey: "quickTranslationAutoImport")
            #expect(AppState(defaults: defaults).quickTranslationAutoImport)
        }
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

    @Test func translationPanelsIgnoreClicksOnEditorsAndMenus() throws {
        _ = NSApplication.shared
        let size = NSSize(width: 620, height: 140)
        let panels: [TranslationPanel] = [QuickTranslationPanel(size: size), AnchoredRegionTranslationPanel(size: size)]
        let menu = NSPanel(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        menu.level = .popUpMenu
        for panel in panels {
            panel.setFrameOrigin(NSPoint(x: 200, y: 240))
            var outside = 0
            panel.onOutsideInteraction = { outside += 1 }
            func click(_ point: NSPoint, in window: NSWindow? = nil) throws {
                let event = try #require(NSEvent.mouseEvent(
                    with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                    windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1
                ))
                panel.handleClick(event)
            }
            try click(NSPoint(x: 105, y: 112), in: panel)
            try click(NSPoint(x: 577, y: 112), in: panel)
            try click(NSPoint(x: 30, y: 40), in: menu)
            try click(NSPoint(x: panel.frame.midX, y: panel.frame.midY))
            #expect(outside == 0)
            try click(NSPoint(x: panel.frame.minX - 1, y: panel.frame.midY))
            #expect(outside == 1)
        }
    }

    @Test func directionMenuUsesTheScreenAndFlipsAboveLowWindows() {
        let screen = CGRect(x: -1440, y: 20, width: 1440, height: 900)
        for y: CGFloat in [40, 760] {
            let button = CGRect(x: -160, y: y, width: 74, height: 26)
            let frame = QuickTranslationDirectionMenu.menuFrame(button: button, menuHeight: 189, visible: screen)
            #expect(screen.contains(frame))
            #expect(frame.height >= 189 && frame.height <= 200)
            #expect(y == 40 ? frame.minY > button.maxY : frame.maxY < button.minY)
        }
    }

    @Test func singleDragsMoveTheWholePanelAndPersistItsTopLeft() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.main)
        let visible = screen.visibleFrame
        let panel = QuickTranslationPanel(size: NSSize(width: 620, height: 106))
        let origin = NSPoint(x: visible.midX - 310, y: visible.midY - 53)
        let suite = "EchoLensTests.PanelMove.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var saves = 0
        panel.onMove = { window in
            saves += 1
            QuickTranslationWindowPosition(windowFrame: window.frame, visibleFrame: visible, displayID: 42)?.save(to: defaults)
        }
        for (i, point) in [NSPoint(x: 25, y: 78), NSPoint(x: 115, y: 78), NSPoint(x: 120, y: 26),
                           NSPoint(x: 575, y: 78), NSPoint(x: 360, y: 100)].enumerated() {
            panel.setFrameOrigin(origin)
            let before = panel.frame
            func mouse(_ type: NSEvent.EventType, dx: CGFloat = 0, dy: CGFloat = 0,
                       modifiers: NSEvent.ModifierFlags = [], count: Int = 1) throws -> NSEvent {
                try #require(NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: point.x + dx, y: point.y + dy), modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                    context: nil, eventNumber: 1, clickCount: count, pressure: 1
                ))
            }
            let down = try mouse(.leftMouseDown, modifiers: i == 0 ? .command : [])
            let drag = try mouse(.leftMouseDragged, dx: 28, dy: 14)
            let up = try mouse(.leftMouseUp, dx: 28, dy: 14)
            var events = [try mouse(.leftMouseDragged, dx: 1), up]
            func next(_ dequeue: Bool) -> NSEvent? {
                guard !events.isEmpty else { return nil }
                return dequeue ? events.removeFirst() : events.first
            }
            #expect(!panel.trackWindowDrag(from: down, next: next))
            #expect(events.first === up)
            events = [drag, up]
            #expect(try !panel.trackWindowDrag(from: mouse(.leftMouseDown, modifiers: .shift), next: next))
            #expect(try !panel.trackWindowDrag(from: mouse(.leftMouseDown, count: 2), next: next))
            #expect(panel.trackWindowDrag(from: down, next: next))
            #expect(events.isEmpty)
            #expect(panel.frame == before.offsetBy(dx: 28, dy: 14))
            #expect(saves == i + 1)
            let position = try #require(QuickTranslationWindowPosition.load(from: defaults))
            let collapsed = CGSize(width: 620, height: 56)
            let next = position.origin(visibleFrame: visible, windowSize: collapsed)
            #expect(next.x == panel.frame.minX && next.y + collapsed.height == panel.frame.maxY)
        }
    }

    @Test func arrowKeysHighlightEachCompletedResultWithoutTakingOverEditing() async throws {
        _ = NSApplication.shared
        let model = QuickTranslationModel(retention: .threeMinutes, translate: { _, _, _, engine in
            .init(text: "译文", source: .english, target: .chinese, engine: engine)
        })
        let panel = QuickTranslationPanel(size: NSSize(width: 620, height: 106))
        let host = OverlayHostingView(rootView: QuickTranslationView(model: model, onClose: {}))
        host.sizingOptions = []
        panel.contentView = host
        defer { panel.contentView = nil }
        host.layoutSubtreeIfNeeded()
        func source(in view: NSView) -> NSTextView? {
            if let editor = view as? NSTextView, editor.isEditable { return editor }
            return view.subviews.lazy.compactMap { source(in: $0) }.first
        }
        let editor = try #require(source(in: host))
        #expect(host.acceptsFirstMouse(for: nil) && editor.acceptsFirstMouse(for: nil))
        try #require(panel.makeFirstResponder(editor))
        panel.onSelectResult = model.selectResult
        func arrow(_ code: Int, _ flags: NSEvent.ModifierFlags = []) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: UInt16(code)
            ))
            return panel.handleShortcut(event)
        }
        #expect(try !arrow(kVK_UpArrow))
        model.didPaste("Text")
        try #require(await waitFor { model.result != nil })
        host.layoutSubtreeIfNeeded()
        #expect(try arrow(kVK_DownArrow))
        #expect(try arrow(kVK_DownArrow))
        #expect(try arrow(kVK_UpArrow))
        #expect(try !arrow(kVK_UpArrow, .shift))
        #expect(model.resultSelectionCount == 3)
        #expect(panel.firstResponder === editor)
        model.didPaste("First\nSecond")
        try #require(await waitFor { model.result != nil })
        host.layoutSubtreeIfNeeded()
        editor.setSelectedRange(NSRange(location: 3, length: 0))
        #expect(try !arrow(kVK_DownArrow))
        #expect(try !arrow(kVK_UpArrow))
        #expect(model.resultSelectionCount == 0)
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(try arrow(kVK_UpArrow))
        model.didHide()
        #expect(model.resultSelectionCount == 0)
    }

    @Test func panelShortcutsRemainAvailableWithoutToolbarButtons() throws {
        _ = NSApplication.shared
        let panel = QuickTranslationPanel(size: NSSize(width: 620, height: 140))
        var commands: [String] = []
        panel.onConfirm = { commands.append("confirm") }
        panel.onCopy = { commands.append("copy") }
        panel.onPasteWithoutEditor = { commands.append("paste"); return true }
        panel.onDeleteImage = { commands.append("delete"); return true }
        panel.onUndoClear = { commands.append("undo"); return true }
        func key(_ code: Int, _ modifiers: NSEvent.ModifierFlags = [], repeating: Bool = false) throws -> NSEvent {
            try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: repeating, keyCode: UInt16(code)
            ))
        }
        panel.sendEvent(try key(kVK_Return))
        panel.sendEvent(try key(kVK_Return, repeating: true))
        #expect(try panel.performKeyEquivalent(with: key(kVK_ANSI_C, [.command, .shift])))
        #expect(try panel.performKeyEquivalent(with: key(kVK_ANSI_V, .command)))
        panel.sendEvent(try key(kVK_Delete))
        #expect(try panel.performKeyEquivalent(with: key(kVK_ANSI_Z, .command)))
        panel.sendEvent(try key(kVK_ANSI_KeypadEnter, .numericPad))
        #expect(commands == ["confirm", "copy", "paste", "delete", "undo", "confirm"])
        #expect(try !panel.handleShortcut(key(kVK_ANSI_C, .command)))
    }

    @Test func copiedTranslationDoesNotRestartTranslationUntilManuallyPasted() async throws {
        let board = NSPasteboard.withUniqueName()
        let suite = "EchoLens.CopyResult.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { board.releaseGlobally(); defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.quickTranslationAutoImport = true
        let model = QuickTranslationModel(state: state, retention: .clear, translate: { _, _, _, engine in
            .init(text: "译文", source: .english, target: .chinese, engine: engine)
        })
        model.didPaste("Text")
        try #require(await waitFor { model.result != nil })
        try #require(model.copyResult(to: board))
        model.didHide()
        model.prepareToShow()
        model.loadClipboardIfEmpty(from: board)
        #expect(!model.hasDraft)
        #expect(!QuickTranslationClipboard.allowsAutomaticImport(types: board.types ?? []))
        model.didPasteClipboard(from: board)
        #expect(model.input == "译文")
        model.stop()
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
