import AppKit
import SwiftUI

struct QuickTranslationInput: NSViewRepresentable {
    static let minimumHeight: CGFloat = 24

    let text: String
    let focusRequest: Int
    let pasteRequest: Int
    let foreground: NSColor
    let caret: NSColor
    let onEdit: (String, Bool) -> Void
    let onPaste: (String) -> Void
    let onPasteImage: () -> Void
    let onPasteUnavailable: () -> Void
    let onHeightChange: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = InputScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder

        let editor = Editor()
        editor.delegate = context.coordinator
        editor.drawsBackground = false
        editor.focusRingType = .none
        editor.isRichText = false
        editor.importsGraphics = false
        editor.allowsUndo = true
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.font = .systemFont(ofSize: 17)
        editor.textColor = foreground
        editor.insertionPointColor = caret
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5
        editor.defaultParagraphStyle = paragraph
        editor.textContainerInset = NSSize(width: 0, height: 1)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.setAccessibilityLabel("原文输入")
        editor.setAccessibilityIdentifier("quick-translation-source")
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        let coordinator = context.coordinator
        coordinator.parent = self
        editor.onPaste = { [weak coordinator] text in
            coordinator?.rememberEdit(text, composing: false)
            onPaste(text)
        }
        editor.onPasteImage = onPasteImage
        editor.onPasteUnavailable = onPasteUnavailable
        editor.onCompositionChange = { [weak coordinator, weak editor] in
            if let editor { coordinator?.reportEdit(from: editor) }
        }
        editor.onMeasuredHeight = { [weak coordinator] height in
            coordinator?.reportHeight(height)
        }

        if editor.string != text && !editor.hasMarkedText() {
            coordinator.applyingExternalText = true
            editor.string = text
            editor.invalidateMeasurement()
            editor.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            coordinator.undo.removeAllActions()
            coordinator.rememberEdit(text, composing: false)
            coordinator.applyingExternalText = false
        }
        if editor.textColor != foreground { editor.textColor = foreground }
        if editor.insertionPointColor != caret { editor.insertionPointColor = caret }
        editor.measureHeight()

        let requestFocus = coordinator.lastFocus != focusRequest
        let requestPaste = coordinator.lastPaste != pasteRequest
        guard requestFocus || requestPaste else { return }
        coordinator.lastFocus = focusRequest
        coordinator.lastPaste = pasteRequest

        Task { @MainActor [weak editor] in
            guard let editor, let window = editor.window, window.isKeyWindow else { return }
            if window.firstResponder !== editor { window.makeFirstResponder(editor) }
            if requestPaste { editor.paste(nil) }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: QuickTranslationInput
        var lastFocus: Int?
        var lastPaste: Int
        var applyingExternalText = false
        let undo = UndoManager()
        private var lastText = ""
        private var lastMarked = false
        private var lastHeight: CGFloat?

        init(_ parent: QuickTranslationInput) {
            self.parent = parent
            self.lastPaste = parent.pasteRequest
        }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? Editor else { return }
            editor.invalidateMeasurement()
            editor.measureHeight()
            reportEdit(from: editor)
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        fileprivate func reportEdit(from editor: Editor) {
            guard !editor.pasting, !applyingExternalText else { return }
            let text = editor.string
            let composing = editor.hasMarkedText()
            guard text != lastText || composing != lastMarked else { return }
            rememberEdit(text, composing: composing)
            parent.onEdit(text, composing)
        }

        func rememberEdit(_ text: String, composing: Bool) {
            lastText = text
            lastMarked = composing
        }

        func reportHeight(_ height: CGFloat) {
            guard lastHeight != height else { return }
            lastHeight = height
            Task { @MainActor [weak self] in
                guard let self, lastHeight == height else { return }
                parent.onHeightChange(height)
            }
        }
    }

    private final class InputScrollView: NSScrollView {
        override func layout() {
            super.layout()
            guard let editor = documentView as? Editor else { return }
            let viewport = contentSize
            editor.minSize = NSSize(width: 0, height: viewport.height)
            if editor.frame.width != viewport.width || editor.frame.height < viewport.height {
                editor.setFrameSize(NSSize(width: viewport.width, height: max(viewport.height, editor.frame.height)))
            }
            editor.measureHeight()
        }
    }

    fileprivate final class Editor: NSTextView {
        var onPaste: ((String) -> Void)?
        var onPasteImage: (() -> Void)?
        var onPasteUnavailable: (() -> Void)?
        var onCompositionChange: (() -> Void)?
        var onMeasuredHeight: ((CGFloat) -> Void)?
        private(set) var pasting = false
        private var readPastedText = false

        private var measuredWidth: CGFloat?
        func invalidateMeasurement() { measuredWidth = nil }

        func measureHeight() {
            guard frame.width > 0, let layoutManager, let textContainer,
                  textContainer.size.width > 0, measuredWidth != textContainer.size.width else { return }
            measuredWidth = textContainer.size.width
            // The field stops growing at three lines. Leave the rest of a long paste to the scroll view.
            let visible = CGRect(x: 0, y: 0, width: textContainer.size.width,
                                 height: QuickTranslationInput.minimumHeight * 5)
            layoutManager.ensureLayout(forBoundingRect: visible, in: textContainer)
            let range = layoutManager.glyphRange(forBoundingRectWithoutAdditionalLayout: visible, in: textContainer)
            let lineSpacing = defaultParagraphStyle?.lineSpacing ?? 0
            var lines = 0
            var bottom: CGFloat = 0
            layoutManager.enumerateLineFragments(forGlyphRange: range) { fragment, _, _, glyphs, stop in
                lines += 1
                bottom = fragment.maxY
                if lines == 3 {
                    let hasMoreText = NSMaxRange(glyphs) < NSMaxRange(range)
                    let hasTrailingBlankLine = layoutManager.extraLineFragmentTextContainer === textContainer
                    if hasMoreText || hasTrailingBlankLine { bottom -= lineSpacing }
                    stop.pointee = true
                }
            }
            if lines < 3, layoutManager.extraLineFragmentTextContainer === textContainer {
                bottom = max(bottom, layoutManager.extraLineFragmentRect.maxY)
            }
            onMeasuredHeight?(max(QuickTranslationInput.minimumHeight, ceil(bottom + textContainerInset.height * 2)))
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

        override func paste(_ sender: Any?) {
            reportPaste { super.paste(sender) }
        }

        override func pasteAsPlainText(_ sender: Any?) {
            reportPaste { super.pasteAsPlainText(sender) }
        }

        override func pasteAsRichText(_ sender: Any?) {
            reportPaste { super.pasteAsRichText(sender) }
        }

        override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
            let didRead = super.readSelection(from: pasteboard, type: type)
            if pasting && didRead { readPastedText = true }
            return didRead
        }

        private func reportPaste(_ insert: () -> Void) {
            guard !pasting else {
                insert()
                return
            }
            if let onPasteImage, QuickTranslationClipboard.containsImage(in: .general) {
                onPasteImage()
                return
            }

            let previous = string
            pasting = true
            readPastedText = false
            insert()
            pasting = false
            if readPastedText || previous != string { onPaste?(string) }
            else { onPasteUnavailable?() }
        }
    }
}
