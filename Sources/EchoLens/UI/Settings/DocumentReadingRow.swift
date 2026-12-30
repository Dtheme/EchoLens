import SwiftUI

enum DocumentReadingMode: CaseIterable {
    case parallel, interleaved, translation, original

    var title: String {
        switch self {
        case .parallel: L10n.tr("双栏")
        case .interleaved: L10n.tr("逐段")
        case .translation: L10n.tr("译文")
        case .original: L10n.tr("原文")
        }
    }

    var symbol: String {
        switch self {
        case .parallel: "rectangle.split.2x1"
        case .interleaved: "rectangle.split.1x2"
        case .translation: "character.book.closed"
        case .original: "doc.plaintext"
        }
    }

    func resolved(width: CGFloat, hasTranslation: Bool, fontSize: Double) -> Self {
        if !hasTranslation { return .original }
        if self == .parallel, width < max(820, fontSize * 47) { return .interleaved }
        return self
    }
}

struct DocumentTypography: Equatable {
    let size: Double
    let serif: Bool
    let translationFirst: Bool
    let spacious: Bool

    func fontSize(level: Int, secondary: Bool = false) -> Double {
        let base = size - (secondary ? 1.5 : 0)
        switch level {
        case 1: return base * 1.65
        case 2: return base * 1.34
        case 3...6: return base * 1.16
        default: return base
        }
    }

    func lineSpacing(for size: Double) -> Double { size * (spacious ? 0.43 : 0.29) }
}

struct DocumentReadingRow: View {
    let segment: TranslationSegment
    let isMarkdown: Bool
    let mode: DocumentReadingMode
    let style: DocumentTypography
    let warning: String?
    let query: String
    let marked: Bool
    let pinned: Bool
    let canEdit: Bool
    let insertionOffset: Int?
    @Binding var draft: String
    @Binding var hoveringID: Int?
    let onPin: () -> Void
    let onEdit: (Int) -> Void
    let onSave: () -> Void
    let onRestore: () -> Void
    let onCancel: () -> Void
    @State private var hovered = false
    @Environment(\.appearsActive) private var windowActive

    private var paired: Bool { segment.translatedText != nil }
    private var isEditing: Bool { insertionOffset != nil }
    private var focused: Bool { marked || pinned || isEditing }
    private var showsBoth: Bool {
        mode == .interleaved || marked || pinned || warning != nil || (isEditing && (mode == .original || !paired))
    }
    private var inset: CGFloat { mode == .parallel ? 34 : 42 }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if segment.timeRangeLabel != nil || segment.usedOCR || segment.pageNumber != nil ||
                segment.speaker != nil || (!segment.kind.isHeading && segment.kind.badgeLabel != nil) {
                metadata
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(EchoPanelPalette.warning)
            }
            if mode == .parallel {
                HStack(alignment: .top, spacing: 0) {
                    prose(segment.sourceText, original: true)
                    marker
                    translation
                }
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    if showsBoth && (paired || isEditing || canEdit) {
                        if style.translationFirst && paired {
                            translation
                            prose(segment.sourceText, original: true, secondary: true)
                        } else {
                            prose(segment.sourceText, original: true, secondary: true)
                            translation
                        }
                    } else if mode == .translation && paired {
                        translation
                    } else {
                        if mode == .translation && !paired {
                            Text(L10n.tr("待译 · 原文")).font(.caption).foregroundStyle(EchoPanelPalette.warning)
                        }
                        prose(segment.sourceText, original: true)
                    }
                }
                .overlay(alignment: .topLeading) { marker.offset(x: -inset) }
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, style.spacious ? 13 : 9)
        .background {
            if hovered || focused {
                RoundedRectangle(cornerRadius: 9)
                    .fill(focused ? EchoPanelPalette.selectionFill.opacity(0.65) : EchoPanelPalette.rowHover.opacity(0.56))
            }
        }
        .padding(.top, segment.kind.isHeading && segment.ordinal != 1 ? 16 : 0)
        .contentShape(Rectangle())
        .onHover { inside in
            hovered = inside
            if inside { hoveringID = segment.id }
            else if hoveringID == segment.id { hoveringID = nil }
        }
        .onDisappear { if hoveringID == segment.id { hoveringID = nil } }
        .contextMenu {
            Button(pinned ? L10n.tr("取消定位") : L10n.tr("定位并对照此段"), action: onPin)
            if canEdit {
                Button(L10n.tr("编辑译文…"), action: editAtEnd)
                if segment.isUserEdited, segment.engineTranslatedText != nil {
                    Button(L10n.tr("还原机器译文"), action: onRestore)
                }
            }
            Divider()
            Button(L10n.tr("复制原文")) { copy(segment.sourceText) }
            if let translated = segment.translatedText {
                Button(L10n.tr("复制译文")) { copy(translated) }
                Button(L10n.tr("复制双语")) { copy(segment.sourceText + "\n" + translated) }
            }
        }
        .accessibilityActions {
            if canEdit { Button(L10n.tr("编辑译文"), action: editAtEnd) }
        }
    }

    private func copy(_ value: String) {
        if !QuickTranslationClipboard.copyGeneratedText(value) { NSSound.beep() }
    }

    private var marker: some View {
        Button(action: onPin) {
            Text("\(segment.ordinal)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .minimumScaleFactor(0.7)
                .lineLimit(1)
                .foregroundStyle(focused || hovered ? EchoPanelPalette.liveDot : EchoPanelPalette.detailInk.opacity(0.76))
                .frame(width: 35, height: 22)
                .background(EchoPanelPalette.surface, in: .capsule)
                .overlay {
                    if focused || hovered { Capsule().stroke(EchoPanelPalette.liveDot.opacity(0.55)) }
                }
                .frame(width: mode == .parallel ? 64 : inset)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(pinned ? L10n.tr("第 %@ 段，取消定位", "\(segment.ordinal)") : L10n.tr("第 %@ 段，定位对照", "\(segment.ordinal)"))
        .help(pinned ? L10n.tr("取消定位") : L10n.tr("定位这段，同时查看原文和译文"))
    }

    private var metadata: some View {
        HStack(spacing: 10) {
            if let timing = segment.timeRangeLabel { Text(timing).monospacedDigit() }
            if let speaker = segment.speaker, !speaker.isEmpty { Text(speaker).bold() }
            if let page = segment.pageNumber {
                Text(L10n.tr("第 %@ 页 · 第 %@ 段", "\(page)", "\(segment.paragraphInPage ?? segment.ordinal)"))
            }
            if segment.usedOCR { Text("OCR") }
            if !segment.kind.isHeading, let kind = segment.kind.badgeLabel { Text(kind) }
        }
        .font(.caption).foregroundStyle(EchoPanelPalette.liveDot)
    }

    private func prose(_ text: String, original: Bool, secondary: Bool = false) -> some View {
        DocumentProse(text: text, isMarkdown: isMarkdown, query: query,
                      level: segment.kind.headingLevel, style: style, secondary: secondary,
                      original: original && (mode == .parallel || secondary))
            .equatable()
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    private func editAtEnd() {
        onEdit(segment.translatedText?.utf16.count ?? 0)
    }

    @ViewBuilder private var translation: some View {
        if let insertionOffset {
            TranslationEditor(text: $draft, caret: insertionOffset, style: style, level: segment.kind.headingLevel,
                              onCommit: onSave, onCancel: onCancel)
                .fixedSize(horizontal: false, vertical: true)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                .onChange(of: windowActive) { if !windowActive { onSave() } }
                .onDisappear(perform: onSave)
        } else {
            Group {
                if let text = segment.translatedText {
                    prose(text, original: false)
                } else {
                    Text(L10n.tr("待译")).font(.callout).foregroundStyle(.secondary)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
            }
            .background {
                if canEdit {
                    TranslationDoubleClick { text, offset in
                        let raw = segment.translatedText ?? ""
                        onEdit(DocumentProse.sourceOffset(offset, displayed: text, source: raw))
                    }
                }
            }
        }
    }
}

// Selectable Text consumes the second click before SwiftUI tap gestures see it.
private struct TranslationDoubleClick: NSViewRepresentable {
    let onDoubleClick: (String, Int) -> Void

    func makeNSView(context: Context) -> Target { Target() }
    func updateNSView(_ view: Target, context: Context) { view.onDoubleClick = onDoubleClick }
    static func dismantleNSView(_ view: Target, coordinator: Void) { view.detach() }

    final class Target: NSView {
        var onDoubleClick: ((String, Int) -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard event.clickCount == 2, event.modifierFlags.intersection([.control, .option, .shift]).isEmpty,
                      let self, let window = self.window, event.window === window,
                      self.bounds.intersection(self.visibleRect).contains(self.convert(event.locationInWindow, from: nil)),
                      !self.isHiddenOrHasHiddenAncestor, let onDoubleClick = self.onDoubleClick else { return event }
                if let text = window.firstResponder as? NSTextView, text.window === window {
                    let point = text.convert(event.locationInWindow, from: nil)
                    onDoubleClick(text.string, text.characterIndexForInsertion(at: point))
                } else {
                    onDoubleClick("", 0)
                }
                return nil
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}

private struct TranslationEditor: NSViewRepresentable {
    @Binding var text: String
    let caret: Int
    let style: DocumentTypography
    let level: Int
    let onCommit: () -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> Editor {
        let view = Editor()
        view.isRichText = false
        view.drawsBackground = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        view.layoutManager?.usesFontLeading = false
        let size = style.fontSize(level: level)
        var font = NSFont.systemFont(ofSize: size, weight: level == 0 ? .regular : .semibold)
        if style.serif, let descriptor = font.fontDescriptor.withDesign(.serif) {
            font = NSFont(descriptor: descriptor, size: size) ?? font
        }
        let paragraph = NSMutableParagraphStyle()
        // Match the reading line height even when AppKit substitutes a CJK font.
        paragraph.minimumLineHeight = ceil(font.ascender - font.descender + font.leading)
        paragraph.maximumLineHeight = paragraph.minimumLineHeight
        paragraph.lineSpacing = style.lineSpacing(for: size)
        view.defaultParagraphStyle = paragraph
        view.string = text
        view.font = font
        view.textStorage?.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: text.utf16.count))
        view.textColor = NSColor(EchoPanelPalette.consoleTitle)
        view.insertionPointColor = NSColor(EchoPanelPalette.liveDot)
        view.setAccessibilityLabel(L10n.tr("输入译文"))
        view.setSelectedRange(NSRange(location: min(caret, text.utf16.count), length: 0))
        return view
    }

    func updateNSView(_ view: Editor, context: Context) { view.actions = self }
    static func dismantleNSView(_ view: Editor, coordinator: Void) { view.detach() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Editor, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0,
              let container = nsView.textContainer, let layout = nsView.layoutManager else { return nil }
        if container.containerSize.width != width {
            container.containerSize = CGSize(width: width, height: .greatestFiniteMagnitude)
        }
        layout.ensureLayout(for: container)
        let height = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        return CGSize(width: width, height: ceil(max(height, style.fontSize(level: level))))
    }

    final class Editor: NSTextView {
        var actions: TranslationEditor?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { detach(); return }
            window.makeFirstResponder(self)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                if event.type == .keyDown {
                    guard event.modifierFlags.contains(.command), !self.hasMarkedText(),
                          let key = event.charactersIgnoringModifiers?.lowercased(),
                          ["\r", "s", "f", "g"].contains(key) else { return event }
                    window.makeFirstResponder(nil)
                    return key == "\r" ? nil : event
                }
                if !self.bounds.contains(self.convert(event.locationInWindow, from: nil)) {
                    window.makeFirstResponder(nil)
                }
                return event
            }
        }

        override func didChangeText() {
            super.didChangeText()
            actions?.text = string
            invalidateIntrinsicContentSize()
        }

        override func resignFirstResponder() -> Bool {
            guard super.resignFirstResponder() else { return false }
            actions?.onCommit()
            return true
        }

        override func cancelOperation(_ sender: Any?) { actions?.onCancel() }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            actions = nil
        }
    }
}

struct DocumentProse: View, Equatable {
    let text: String
    let isMarkdown: Bool
    let query: String
    let level: Int
    let style: DocumentTypography
    let secondary: Bool
    let original: Bool

    private var size: Double { style.fontSize(level: level, secondary: secondary) }

    var body: some View {
        Text(Self.render(text, markdown: isMarkdown, query: query))
            .font(.system(size: size, weight: level == 0 ? .regular : .semibold,
                          design: style.serif ? .serif : .default))
            .foregroundStyle(original ? EchoPanelPalette.consoleInk : EchoPanelPalette.consoleTitle)
            .lineSpacing(style.lineSpacing(for: size))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .accessibilityAddTraits(level > 0 ? .isHeader : [])
    }

    static func sourceOffset(_ offset: Int, displayed: String, source: String) -> Int {
        let end = source.utf16.count
        guard !displayed.isEmpty, offset >= 0, offset <= displayed.utf16.count else { return end }
        if displayed == source { return offset }
        guard source.utf8.count <= 16_384,
              let parsed = try? AttributedString(markdown: source, options: .init(
                interpretedSyntax: .inlineOnlyPreservingWhitespace, appliesSourcePositionAttributes: true)),
              String(parsed.characters) == displayed else { return end }
        for run in parsed.runs {
            let range = NSRange(run.range, in: parsed)
            if range.contains(offset) || (offset == displayed.utf16.count && range.upperBound == offset),
               let position = run.markdownSourcePosition, let raw = NSRange(position, in: source) {
                return min(end, raw.location + (offset - range.location))
            }
        }
        return end
    }

    static func render(_ text: String, markdown: Bool, query: String) -> AttributedString {
        var result: AttributedString
        if markdown, text.utf8.count <= 16_384, text.contains(where: { "*~_[`".contains($0) }),
           var parsed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)),
           !parsed.characters.isEmpty {
            parsed.link = nil
            result = parsed
        } else {
            result = AttributedString(text)
        }
        guard !query.isEmpty else { return result }
        var start = result.startIndex
        while start < result.endIndex,
              let range = result[start...].range(of: query, options: [.caseInsensitive], locale: .current),
              !range.isEmpty {
            result[range].backgroundColor = Color.yellow.opacity(0.48)
            start = range.upperBound
        }
        return result
    }
}
