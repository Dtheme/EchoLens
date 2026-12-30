import AppKit
import SwiftUI

struct QuickTranslationInput: NSViewRepresentable {
    static let minimumHeight: CGFloat = 24

    static func lineHeight(for size: CGFloat) -> CGFloat {
        max(minimumHeight, ceil(size * 1.25) + 2)
    }

    let text: String
    let focusRequest: Int
    let foreground: NSColor
    let caret: NSColor
    let onEdit: (_ text: String, _ composing: Bool, _ replacesAll: Bool) -> Void
    let onPaste: (String) -> Void
    let onPasteImage: () -> Void
    let onPasteUnavailable: () -> Void
    let onHeightChange: (CGFloat) -> Void
    var onRestore: ((String) -> Void)?
    var undoGeneration = 0
    var fontSize: CGFloat = 17
    var isSearch = false
    var isActive = true
    var selectImportedText = false
    var prompt = L10n.tr("搜应用、文件、指令，或输入算式")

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
        editor.font = .systemFont(ofSize: fontSize)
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
        editor.isSearch = isSearch
        if isSearch {
            scroll.hasVerticalScroller = false
            editor.isVerticallyResizable = false
            editor.isHorizontallyResizable = true
            editor.textContainer?.widthTracksTextView = false
            editor.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                        height: Self.lineHeight(for: fontSize))
        }
        editor.setAccessibilityLabel(prompt)
        editor.setAccessibilityIdentifier(isSearch ? "quick-actions-query" : "quick-translation-source")
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? Editor else { return }
        let coordinator = context.coordinator
        if coordinator.parent.prompt != prompt { editor.setAccessibilityLabel(prompt) }
        if coordinator.parent.undoGeneration != undoGeneration { coordinator.undo.removeAllActions() }
        coordinator.parent = self
        scroll.isHidden = !isActive
        guard isActive else { return }
        if editor.font?.pointSize != fontSize, !editor.hasMarkedText() {
            editor.font = .systemFont(ofSize: fontSize)
            if isSearch {
                editor.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                            height: Self.lineHeight(for: fontSize))
            }
            editor.invalidateMeasurement()
        }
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
            let length = text.utf16.count
            editor.setSelectedRange(selectImportedText ? NSRange(location: 0, length: length)
                                                      : NSRange(location: length, length: 0))
            coordinator.undo.removeAllActions()
            coordinator.rememberEdit(text, composing: false)
            coordinator.applyingExternalText = false
        }
        if editor.textColor != foreground { editor.textColor = foreground }
        if editor.insertionPointColor != caret { editor.insertionPointColor = caret }
        editor.measureHeight()

        guard coordinator.lastFocus != focusRequest else { return }
        coordinator.lastFocus = focusRequest

        Task { @MainActor [weak editor] in
            guard let editor, !editor.isHiddenOrHasHiddenAncestor, let window = editor.window,
                  window.isKeyWindow || (window is QuickTranslationPanel && window.isVisible) else { return }
            if window.firstResponder !== editor { window.makeFirstResponder(editor) }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: QuickTranslationInput
        var lastFocus: Int?
        var applyingExternalText = false
        let undo = UndoManager()
        private var lastText = ""
        private var lastMarked = false
        private var lastHeight: CGFloat?

        init(_ parent: QuickTranslationInput) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? Editor else { return }
            editor.invalidateMeasurement()
            editor.measureHeight()
            reportEdit(from: editor)
        }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        fileprivate func reportEdit(from editor: Editor) {
            guard parent.isActive, !editor.pasting, !applyingExternalText else { return }
            let text = editor.string
            let composing = editor.hasMarkedText()
            guard text != lastText || composing != lastMarked else { return }
            rememberEdit(text, composing: composing)
            if let onRestore = parent.onRestore, undo.isUndoing || undo.isRedoing {
                onRestore(text)
            } else {
                parent.onEdit(text, composing, editor.replacesAll)
            }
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
            let width = editor.isSearch ? max(viewport.width, editor.frame.width) : viewport.width
            if editor.frame.width != width || editor.frame.height < viewport.height {
                editor.setFrameSize(NSSize(width: width, height: max(viewport.height, editor.frame.height)))
            }
            editor.measureHeight()
        }
    }

    final class Editor: NSTextView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let panel = window as? QuickTranslationPanel else { return }
            if isSearch { panel.searchEditor = self }
            else { panel.sourceEditor = self }
        }

        var onPaste: ((String) -> Void)?
        var onPasteImage: (() -> Void)?
        var onPasteUnavailable: (() -> Void)?
        var onCompositionChange: (() -> Void)?
        var onMeasuredHeight: ((CGFloat) -> Void)?
        var isSearch = false
        private(set) var wrapsText = false
        private(set) var pasting = false
        private(set) var replacesAll = false
        private var readPastedText = false

        private var measuredWidth: CGFloat?
        func invalidateMeasurement() { measuredWidth = nil }

        func measureHeight() {
            guard !isSearch, frame.width > 0, let layoutManager, let textContainer,
                  textContainer.size.width > 0, measuredWidth != textContainer.size.width else { return }
            measuredWidth = textContainer.size.width
            // The field stops growing at three lines. Leave the rest of a long paste to the scroll view.
            let lineHeight = QuickTranslationInput.lineHeight(for: font?.pointSize ?? 17)
            let visible = CGRect(x: 0, y: 0, width: textContainer.size.width, height: lineHeight * 5)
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
            wrapsText = lines > 1
            onMeasuredHeight?(max(lineHeight, ceil(bottom + textContainerInset.height * 2)))
        }

        private func coversEntireSource(_ replacementRange: NSRange) -> Bool {
            guard !isSearch, !pasting, !string.isEmpty else { return false }
            let range = replacementRange.location == NSNotFound ? selectedRange() : replacementRange
            return range.location == 0 && range.length == string.utf16.count
        }

        override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
            replacesAll = coversEntireSource(replacementRange)
            defer { replacesAll = false }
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
            replacesAll = coversEntireSource(replacementRange)
            defer { replacesAll = false }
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
            // Drops and Services can enter through readSelection without calling paste.
            let directImport = !isSearch && !pasting
            if directImport { pasting = true }
            let didRead = super.readSelection(from: pasteboard, type: type)
            if directImport {
                pasting = false
                if didRead { onPaste?(string) }
            } else if pasting && didRead {
                readPastedText = true
            }
            return didRead
        }

        private func reportPaste(_ insert: () -> Void) {
            guard !isHiddenOrHasHiddenAncestor else { return }
            if isSearch {
                guard let text = NSPasteboard.general.string(forType: .string) else { return }
                insertText(text.components(separatedBy: .newlines).joined(separator: " "), replacementRange: selectedRange())
                return
            }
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
