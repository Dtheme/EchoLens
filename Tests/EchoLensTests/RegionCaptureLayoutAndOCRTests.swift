import AppKit
import Carbon
import CoreGraphics
import CoreText
import Foundation
import Testing
@testable import EchoLens

@MainActor
struct RegionCaptureLayoutAndOCRTests {
    // MARK: - 1. HotkeyManager Region Quick Translation Shortcut

    @Test func regionQuickTranslationDefaultShortcutIsValidAndConflictFree() throws {
        let action = HotkeyManager.Action.regionQuickTranslation
        let shortcut = action.defaultShortcut

        #expect(action.rawValue == 6)
        #expect(action.title == L10n.tr("截屏翻译"))
        #expect(shortcut == QuickTranslationShortcut(
            keyCode: UInt32(kVK_ANSI_A),
            modifiers: UInt32(cmdKey | shiftKey)
        ))
        #expect(shortcut.validationIssue == nil)
        #expect(shortcut.recordingValidationIssue == nil)
        #expect(shortcut.display == "⇧⌘ A")

        let otherActions = HotkeyManager.Action.allCases.filter { $0 != .regionQuickTranslation }
        #expect(otherActions.allSatisfy { $0.defaultShortcut != shortcut })

        for toolAction in [HotkeyManager.Action.documentTranslation, .translationHistory] {
            #expect(toolAction.defaultShortcut.validationIssue == nil)
            #expect(toolAction.defaultShortcut.recordingValidationIssue == nil)
        }
    }

    @Test func regionQuickTranslationShortcutPersistsAndDetectsActionConflicts() throws {
        let suite = "EchoLens.RegionHotkeys.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "quickTranslationShortcutEnabled")

        let custom = QuickTranslationShortcut(
            keyCode: UInt32(kVK_F17),
            modifiers: UInt32(controlKey | shiftKey)
        )
        defaults.set(try JSONEncoder().encode(custom), forKey: "globalShortcut.6")

        let hotkeys = HotkeyManager(defaults: defaults)
        #expect(hotkeys.shortcut(for: .regionQuickTranslation) == custom)

        // Attempting to assign the same shortcut to quickTranslation must report conflict with 截屏翻译.
        let conflictMessage = hotkeys.validationIssue(for: .quickTranslation, shortcut: custom)
        #expect(conflictMessage?.contains(HotkeyManager.Action.regionQuickTranslation.title) == true)

        // Fresh suite defaults to ⇧⌘A for regionQuickTranslation without conflicting with any default action.
        let cleanSuite = "EchoLens.RegionHotkeysClean.\(UUID().uuidString)"
        let cleanDefaults = try #require(UserDefaults(suiteName: cleanSuite))
        defer { cleanDefaults.removePersistentDomain(forName: cleanSuite) }
        cleanDefaults.set(false, forKey: "quickTranslationShortcutEnabled")
        let cleanHotkeys = HotkeyManager(defaults: cleanDefaults, activatesHotKeys: false)
        #expect(cleanHotkeys.shortcut(for: .regionQuickTranslation) == HotkeyManager.Action.regionQuickTranslation.defaultShortcut)
        for other in HotkeyManager.Action.allCases where other != .regionQuickTranslation {
            #expect(cleanHotkeys.shortcut(for: other) != cleanHotkeys.shortcut(for: .regionQuickTranslation))
        }

        // Customizing regionQuickTranslation via changeShortcut and restoring default ⇧⌘A works cleanly.
        let customCmdOpt = QuickTranslationShortcut(
            keyCode: UInt32(kVK_ANSI_X),
            modifiers: UInt32(cmdKey | shiftKey)
        )
        #expect(cleanHotkeys.changeShortcut(for: .regionQuickTranslation, to: customCmdOpt) == nil)
        #expect(cleanHotkeys.shortcut(for: .regionQuickTranslation) == customCmdOpt)
        #expect(cleanHotkeys.restoreDefaultShortcut(for: .regionQuickTranslation) == nil)
        #expect(cleanHotkeys.shortcut(for: .regionQuickTranslation).display == "⇧⌘ A")
    }

    @Test func regionCaptureRejectsOversizedTaggedStatusBarWindowNumbersWithoutTrapping() {
        // Regression test for macOS 26 NSStatusBarWindow.windowNumber returning 64-bit tagged ints (> UInt32.max).
        let taggedStatusBarWindowNumber = 4_611_686_057_386_217_264 // 0x400000090FC71330
        #expect(RegionCaptureController.validWindowID(from: taggedStatusBarWindowNumber) == nil)
        #expect(RegionCaptureController.validWindowID(from: -1) == nil)
        #expect(RegionCaptureController.validWindowID(from: 0) == nil)
        #expect(RegionCaptureController.validWindowID(from: 42_195) == CGWindowID(42_195))
    }

    // MARK: - 2. Deterministic Four-Quadrant Edge Placement

    @Test func popoverPlacementPrefersBelowLeftWhenVerticalRoomExists() {
        let visible = CGRect(x: 0, y: 24, width: 1440, height: 876)
        let selection = CGRect(x: 220, y: 420, width: 360, height: 140)
        let cardSize = CGSize(width: 480, height: 180)

        let placed = RegionPopoverPlacement.place(
            cardSize: cardSize,
            around: selection,
            in: visible,
            gap: 10,
            margin: 12
        )

        #expect(placed.origin.x == 220)
        // Typed explicitly: inside #expect an arithmetic right-hand side is inferred as Int on its own.
        let expectedBelowY: CGFloat = selection.minY - 10 - cardSize.height
        #expect(placed.origin.y == expectedBelowY)
        #expect(placed.origin.y == 230)
        #expect(placed.size == cardSize)
    }

    @Test func popoverPlacementFlipsAboveWhenSelectionApproachesBottomEdge() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let selection = CGRect(x: 300, y: 60, width: 400, height: 120)
        let cardSize = CGSize(width: 480, height: 190)

        let placed = RegionPopoverPlacement.place(
            cardSize: cardSize,
            around: selection,
            in: visible,
            gap: 10,
            margin: 12
        )

        // Below would require y = 60 - 10 - 190 = -140 (< 12), so it flips above maxY = 180 + 10 = 190.
        #expect(placed.origin.x == 300)
        #expect(placed.origin.y == 190)
        #expect(placed.size == cardSize)
    }

    @Test func popoverPlacementUsesRightOrLeftBesideTallVerticalColumn() {
        let visible = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let cardSize = CGSize(width: 480, height: 220)

        // Tall column on the left -> places to the Right, aligned to top edge.
        let leftColumn = CGRect(x: 40, y: 30, width: 320, height: 830)
        let rightPlaced = RegionPopoverPlacement.place(
            cardSize: cardSize,
            around: leftColumn,
            in: visible,
            gap: 10,
            margin: 12
        )
        #expect(rightPlaced.origin.x == leftColumn.maxX + 10)
        #expect(rightPlaced.maxY == leftColumn.maxY)

        // Tall column on the right -> places to the Left, aligned to top edge.
        let rightColumn = CGRect(x: 1020, y: 30, width: 360, height: 830)
        let leftPlaced = RegionPopoverPlacement.place(
            cardSize: cardSize,
            around: rightColumn,
            in: visible,
            gap: 10,
            margin: 12
        )
        #expect(leftPlaced.origin.x == rightColumn.minX - 10 - cardSize.width)
        #expect(leftPlaced.maxY == rightColumn.maxY)
    }

    @Test func popoverPlacementFallsBackToBottomRightInsetForFullscreenSelection() {
        let visible = CGRect(x: 0, y: 24, width: 1512, height: 958)
        let fullscreenSelection = visible
        let cardSize = CGSize(width: 480, height: 200)

        let placed = RegionPopoverPlacement.place(
            cardSize: cardSize,
            around: fullscreenSelection,
            in: visible
        )

        #expect(placed.origin.x == visible.maxX - 16 - cardSize.width)
        #expect(placed.origin.y == visible.minY + 16)
        #expect(placed.size == cardSize)
    }

    @Test func popoverPlacementClampsHorizontallyAgainstLeftAndRightScreenEdges() {
        let visible = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let cardSize = CGSize(width: 480, height: 160)

        let nearLeftEdge = CGRect(x: -1918, y: 500, width: 140, height: 100)
        let clampedLeft = RegionPopoverPlacement.place(
            cardSize: cardSize,
            around: nearLeftEdge,
            in: visible,
            gap: 10,
            margin: 12
        )
        #expect(clampedLeft.minX == visible.minX + 12)
        #expect(clampedLeft.minY == nearLeftEdge.minY - 10 - cardSize.height)

        let nearRightEdge = CGRect(x: -260, y: 500, width: 240, height: 100)
        let clampedRight = RegionPopoverPlacement.place(
            cardSize: cardSize,
            around: nearRightEdge,
            in: visible,
            gap: 10,
            margin: 12
        )
        #expect(clampedRight.maxX == visible.maxX - 12)
        #expect(clampedRight.minY == nearRightEdge.minY - 10 - cardSize.height)
    }

    // MARK: - 3. Multi-Monitor 1x + 2x Retina Crop & Quartz Coordinate Math

    @Test func screenGeometryConvertsRetinaAndNonRetinaMultiMonitorCoordinatesWithClamping() {
        // Primary 2x Retina display: (0, 0, 1512, 982) -> 3024 x 1964 px
        let retinaFrame = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let retinaPixels = CGSize(width: 3024, height: 1964)
        // Selection near top-left of Retina screen: AppKit y = 782..932 -> top offset = 50pt -> 100px
        let retinaSelection = CGRect(x: 100, y: 782, width: 300, height: 150)
        let retinaCrop = RegionScreenGeometry.pixelCropRect(
            for: retinaSelection,
            in: retinaFrame,
            backingScaleFactor: 2.0,
            imagePixelSize: retinaPixels
        )
        #expect(retinaCrop == CGRect(x: 200, y: 100, width: 600, height: 300))

        // Secondary 1x external monitor positioned to the left and shifted up: (-1920, 120, 1920, 1080)
        let externalFrame = CGRect(x: -1920, y: 120, width: 1920, height: 1080)
        let externalPixels = CGSize(width: 1920, height: 1080)
        // Selection extending slightly past the left and top edges to test boundary clamping:
        let overhangingSelection = CGRect(x: -1950, y: 1000, width: 250, height: 240)
        let externalCrop = RegionScreenGeometry.pixelCropRect(
            for: overhangingSelection,
            in: externalFrame,
            backingScaleFactor: 1.0,
            imagePixelSize: externalPixels
        )
        // Clipped in AppKit: x = -1920..-1700 (w=220), y = 1000..1200 (h=200, flush with screen maxY=1200 -> top px y=0)
        #expect(externalCrop == CGRect(x: 0, y: 0, width: 220, height: 200))

        // Disjoint selection returns nil
        let disjoint = RegionScreenGeometry.pixelCropRect(
            for: retinaSelection,
            in: externalFrame,
            backingScaleFactor: 1.0,
            imagePixelSize: externalPixels
        )
        #expect(disjoint == nil)

        // Quartz top-left global rect -> AppKit bottom-left global rect conversion
        let quartzWindow = CGRect(x: -1500, y: -120, width: 800, height: 500)
        let converted = RegionScreenGeometry.appKitRect(
            fromQuartzRect: quartzWindow,
            primaryScreenHeight: 982
        )
        #expect(converted == CGRect(x: -1500, y: 982 - 380, width: 800, height: 500))
    }

    // MARK: - 4. LayoutAwareOCR Geometric Paragraph Reconstruction

    @Test func reconstructParagraphsPreservesBulletAndNumberedListsOnSeparateLines() {
        let blocks: [LayoutAwareOCR.RecognizedLine] = [
            .init(text: "• Zero-flicker display capture", boundingBox: CGRect(x: 0.08, y: 0.80, width: 0.72, height: 0.05)),
            .init(text: "- Dual-contrast optical reticle", boundingBox: CGRect(x: 0.08, y: 0.73, width: 0.70, height: 0.05)),
            .init(text: "1. Four-quadrant card placement", boundingBox: CGRect(x: 0.08, y: 0.66, width: 0.74, height: 0.05)),
            .init(text: "① Editable source text drawer", boundingBox: CGRect(x: 0.08, y: 0.59, width: 0.71, height: 0.05))
        ]

        let reconstructed = LayoutAwareOCR.reconstructParagraphs(from: blocks)
        let expected = """
        • Zero-flicker display capture
        - Dual-contrast optical reticle
        1. Four-quadrant card placement
        ① Editable source text drawer
        """
        #expect(reconstructed == expected)
    }

    @Test func reconstructParagraphsMergesHyphenatedWrappedEnglishWords() {
        let blocks: [LayoutAwareOCR.RecognizedLine] = [
            .init(text: "The optical region trans-", boundingBox: CGRect(x: 0.10, y: 0.80, width: 0.76, height: 0.05)),
            .init(text: "lation pipeline uses clean architec-", boundingBox: CGRect(x: 0.10, y: 0.74, width: 0.78, height: 0.05)),
            .init(text: "ture for real-", boundingBox: CGRect(x: 0.10, y: 0.68, width: 0.65, height: 0.05)),
            .init(text: "time reading.", boundingBox: CGRect(x: 0.10, y: 0.62, width: 0.45, height: 0.05))
        ]

        let reconstructed = LayoutAwareOCR.reconstructParagraphs(from: blocks)
        #expect(reconstructed == "The optical region translation pipeline uses clean architecture for real-time reading.")
    }

    @Test func reconstructParagraphsJoinsWrappedCJKLinesWithoutSpuriousSpaces() {
        let blocks: [LayoutAwareOCR.RecognizedLine] = [
            .init(text: "区域截屏快译在本地完成画面文字识别，", boundingBox: CGRect(x: 0.08, y: 0.78, width: 0.82, height: 0.055)),
            .init(text: "自动将折行段落重组为自然通顺的原文，", boundingBox: CGRect(x: 0.08, y: 0.71, width: 0.82, height: 0.055)),
            .init(text: "绝不污染系统剪贴板。", boundingBox: CGRect(x: 0.08, y: 0.64, width: 0.46, height: 0.055))
        ]

        let reconstructed = LayoutAwareOCR.reconstructParagraphs(from: blocks)
        #expect(reconstructed == "区域截屏快译在本地完成画面文字识别，自动将折行段落重组为自然通顺的原文，绝不污染系统剪贴板。")
        #expect(!reconstructed.contains(" "))
    }

    @Test func reconstructParagraphsPreservesParagraphVerticalGapsAsDoubleNewlines() {
        let blocks: [LayoutAwareOCR.RecognizedLine] = [
            // Paragraph 1 (height = 0.05, internal gap = 0.015 <= 0.48 * H)
            .init(text: "First paragraph line one", boundingBox: CGRect(x: 0.10, y: 0.82, width: 0.75, height: 0.05)),
            .init(text: "continues smoothly on line two.", boundingBox: CGRect(x: 0.10, y: 0.755, width: 0.70, height: 0.05)),
            // Paragraph 2 after vertical gap = 0.085 (> 0.75 * 0.05 = 0.0375)
            .init(text: "Second paragraph starts after a clear gap", boundingBox: CGRect(x: 0.10, y: 0.62, width: 0.78, height: 0.05)),
            .init(text: "and finishes cleanly.", boundingBox: CGRect(x: 0.10, y: 0.555, width: 0.52, height: 0.05))
        ]

        let reconstructed = LayoutAwareOCR.reconstructParagraphs(from: blocks)
        let expected = "First paragraph line one continues smoothly on line two.\n\nSecond paragraph starts after a clear gap and finishes cleanly."
        #expect(reconstructed == expected)
    }

    @Test func reconstructParagraphsOrdersTwoColumnLayoutLeftThenRight() {
        // Interleaved Y coordinates across Left Column (x: 0.06..0.44) and Right Column (x: 0.56..0.94)
        let blocks: [LayoutAwareOCR.RecognizedLine] = [
            .init(text: "Left column first line", boundingBox: CGRect(x: 0.06, y: 0.80, width: 0.38, height: 0.05)),
            .init(text: "Right column first line", boundingBox: CGRect(x: 0.56, y: 0.80, width: 0.38, height: 0.05)),
            .init(text: "wraps cleanly on left.", boundingBox: CGRect(x: 0.06, y: 0.74, width: 0.36, height: 0.05)),
            .init(text: "wraps cleanly on right.", boundingBox: CGRect(x: 0.56, y: 0.74, width: 0.36, height: 0.05))
        ]

        let reconstructed = LayoutAwareOCR.reconstructParagraphs(from: blocks)
        let expected = "Left column first line wraps cleanly on left.\n\nRight column first line wraps cleanly on right."
        #expect(reconstructed == expected)
    }

    // MARK: - 5. Viewfinder Session Interaction Invariants

    @Test func viewfinderSessionSupportsWindowSnapOptionOverrideAndSpacePanning() {
        let candidate = RegionWindowCandidate(
            windowID: 42,
            ownerName: "Preview",
            title: "Paper.pdf",
            frame: CGRect(x: 100, y: 120, width: 640, height: 480)
        )
        let session = RegionViewfinderSession(
            windowCandidates: [candidate],
            initialCursorLocation: CGPoint(x: 250, y: 300),
            initialModifiers: [],
            isDarkAppearance: false
        )

        var capturedRect: CGRect?
        session.onCompleteSelection = { capturedRect = $0 }

        // Hover snaps to candidate window; holding Option suppresses snap for micro-selection.
        #expect(session.isWindowSnapActive)
        #expect(session.activeSelectionRect == candidate.frame)
        session.updateModifierFlags([.option])
        #expect(!session.isWindowSnapActive)
        #expect(session.activeSelectionRect == nil)
        session.updateModifierFlags([])
        #expect(session.activeSelectionRect == candidate.frame)

        // Freeform drag + Space panning shifts origin while keeping width & height fixed.
        session.beginDrag(at: CGPoint(x: 200, y: 200), modifierFlags: [])
        session.updateDrag(to: CGPoint(x: 500, y: 360), modifierFlags: [])
        #expect(session.isFreeformDragging)
        #expect(session.activeSelectionRect == CGRect(x: 200, y: 200, width: 300, height: 160))

        _ = session.handleKeyDown(keyCode: UInt16(kVK_Space))
        #expect(session.isSpacePanning)
        session.updateDrag(to: CGPoint(x: 540, y: 330), modifierFlags: [])
        #expect(session.activeSelectionRect == CGRect(x: 240, y: 170, width: 300, height: 160))
        _ = session.handleKeyUp(keyCode: UInt16(kVK_Space))

        session.endDrag(at: CGPoint(x: 540, y: 330), modifierFlags: [])
        #expect(capturedRect == CGRect(x: 240, y: 170, width: 300, height: 160))
    }

    @Test func anchoredModelSupportsPermissionGuideSourceEditingAndExplicitPasteboardCopy() throws {
        let suite = "EchoLens.AnchoredRegionModel.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)

        let model = AnchoredRegionTranslationModel(state: state)
        model.presentCaptureIssue(.permissionRequired)
        #expect(model.mode == .permissionRequired)
        #expect(!model.isSourceDrawerExpanded)

        let privatePasteboard = NSPasteboard.withUniqueName()
        defer { privatePasteboard.releaseGlobally() }

        let generalBefore = NSPasteboard.general.changeCount
        model.didEditSourceText("Edited source paragraph", isComposing: true)
        #expect(model.copySource(to: privatePasteboard) == false) // still in permissionRequired mode

        // Verify pin toggling works cleanly
        #expect(!model.isPinned)
        model.togglePin()
        #expect(model.isPinned)
        #expect(NSPasteboard.general.changeCount == generalBefore)
    }

    @Test func editingDuringCompositionAndDismissingDiscardStaleCaptureData() async throws {
        let model = AnchoredRegionTranslationModel()
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        model.didEditSourceText("test", isComposing: true)
        model.translateEditedTextNow()
        await Task.yield()
        #expect(!model.isTranslating)
        #expect(!model.copyTranslation(to: board))
        let bitmap = try makeBilingualTextBitmap(englishLine: "Draft", chineseLine: "草稿")
        model.beginCaptureSession(croppedImage: bitmap, scale: 2)
        #expect(model.thumbnail != nil)
        model.didDismiss()
        #expect(!model.isRecognizingOCR)
        #expect(model.thumbnail == nil)
        #expect(model.sourceText.isEmpty)
        #expect(model.displayTranslationText == nil)
        #expect(!model.copySource(to: board))
    }

    // MARK: - 6. Real End-to-End Vision OCR Without Pasteboard Pollution

    @Test func endToEndVisionOCRExtractsBilingualBitmapWithoutTouchingPasteboard() async throws {
        let bitmap = try makeBilingualTextBitmap(
            englishLine: "EchoLens Optical Region",
            chineseLine: "区域截屏快译识别"
        )

        let pasteboardBefore = NSPasteboard.general.changeCount
        let output = try await LayoutAwareOCR.recognize(bitmap, source: .auto, target: .auto)
        let pasteboardAfter = NSPasteboard.general.changeCount

        #expect(pasteboardAfter == pasteboardBefore)
        #expect(!output.lines.isEmpty)
        #expect(output.lineCount >= 1)
        #expect(output.text.localizedCaseInsensitiveContains("Echo"))
        #expect(output.text.localizedCaseInsensitiveContains("Optical"))
        #expect(output.text.contains("区域") || output.text.contains("截屏") || output.text.contains("快译"))
    }

    private func makeBilingualTextBitmap(englishLine: String, chineseLine: String) throws -> CGImage {
        let width = 1040
        let height = 340
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))

        context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.textMatrix = .identity

        let font = NSFont.systemFont(ofSize: 48, weight: .medium)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.black
        ]

        let attrEnglish = NSAttributedString(string: englishLine, attributes: attributes) as CFAttributedString
        let line1 = CTLineCreateWithAttributedString(attrEnglish)
        context.textPosition = CGPoint(x: 64, y: 214)
        CTLineDraw(line1, context)

        let attrChinese = NSAttributedString(string: chineseLine, attributes: attributes) as CFAttributedString
        let line2 = CTLineCreateWithAttributedString(attrChinese)
        context.textPosition = CGPoint(x: 64, y: 96)
        CTLineDraw(line2, context)

        return try #require(context.makeImage())
    }
}
