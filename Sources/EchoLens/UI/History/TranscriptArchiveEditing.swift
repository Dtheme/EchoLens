import AppKit
import SwiftUI

struct TranscriptTitleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var errorMessage: String?

    private let onSave: (TranscriptArchiveChange) throws -> Void

    init(title: String?, onSave: @escaping (TranscriptArchiveChange) throws -> Void) {
        _draft = State(initialValue: title ?? "")
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(L10n.tr("会话标题"))
                .font(.system(size: 21, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            TextField(L10n.tr("会话标题"), text: $draft)
                .textFieldStyle(.roundedBorder)

            if let errorMessage {
                Text(errorMessage).foregroundStyle(HistoryPalette.speakerInk(.coral))
            }

            HStack {
                Spacer()
                Button(L10n.tr("取消")) { dismiss() }
                    .buttonStyle(EchoButtonStyle(.quiet))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("保存")) { save() }
                    .buttonStyle(EchoButtonStyle(.prominent))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(23)
        .frame(width: 365)
        .background(HistoryPalette.paper)
        .foregroundStyle(HistoryPalette.ink)
    }

    private func save() {
        do {
            try onSave(.title(draft))
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

@Observable
final class TranscriptInlineEdit {
    static let coordinateSpace = "transcript-inline-edit"

    let caption: Caption
    let field: TranscriptInlineEditor.Field
    var draft: String
    fileprivate var retranslationRequestID: UUID?
    @ObservationIgnored fileprivate var editorFrame: CGRect?

    var hasChanges: Bool {
        draft.trimmingCharacters(in: .whitespacesAndNewlines)
            != field.text(in: caption).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isRetranslating: Bool { retranslationRequestID != nil }

    init(caption: Caption, field: TranscriptInlineEditor.Field) {
        self.caption = caption
        self.field = field
        self.draft = field.text(in: caption)
    }

    fileprivate func canDismiss(in window: NSWindow?) -> Bool {
        !hasChanges && !isRetranslating
            && (window?.firstResponder as? NSTextView)?.hasMarkedText() != true
    }
}

struct TranscriptInlineEditor: View {
    enum Field: Hashable {
        case original, translation

        fileprivate var title: String { self == .original ? L10n.tr("原文") : L10n.tr("译文") }

        fileprivate func text(in caption: Caption) -> String {
            self == .original ? caption.original : caption.translation ?? ""
        }
    }

    @Environment(AppState.self) private var state
    @FocusState private var isFocused: Bool
    @State private var translationTask: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var isClosed = false

    @Bindable var edit: TranscriptInlineEdit
    let fontSize: CGFloat
    let onSave: (TranscriptArchiveChange) throws -> Void
    let onClose: () -> Void

    private var original: String { edit.field == .original ? edit.draft : edit.caption.original }
    private var hasOriginal: Bool { !original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            textEditor

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(HistoryPalette.speakerInk(.coral))
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 6) {
                if edit.field == .original {
                    Button(action: retranslate) {
                        HStack(spacing: 6) {
                            if edit.isRetranslating {
                                ProgressView().controlSize(.small)
                            }
                            Text(edit.isRetranslating ? L10n.tr("正在重译…") : L10n.tr("重译并保存"))
                        }
                    }
                    .buttonStyle(EchoButtonStyle())
                    .disabled(!hasOriginal || edit.isRetranslating)
                }

                Button {
                    if edit.canDismiss(in: NSApp.keyWindow) { close() }
                } label: {
                    Color.clear.frame(height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .accessibilityHidden(true)

                Button(L10n.tr("取消"), action: close)
                    .buttonStyle(EchoButtonStyle(.quiet))
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("保存"), action: save)
                    .buttonStyle(EchoButtonStyle(.prominent))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!hasOriginal || !edit.hasChanges || edit.isRetranslating)
            }
            .controlSize(.small)
        }
        .foregroundStyle(HistoryPalette.ink)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(TranscriptInlineEdit.coordinateSpace))
        } action: { frame in
            edit.editorFrame = frame
        }
        .defaultFocus($isFocused, true)
        .task {
            await Task.yield()
            guard !Task.isCancelled else { return }
            isFocused = true
        }
        .onChange(of: edit.draft) { _, _ in
            cancelTranslation()
            errorMessage = nil
        }
        .onDisappear {
            edit.editorFrame = nil
            cancelTranslation()
        }
    }

    private var textEditor: some View {
        Text(edit.draft + "\u{200B}")
            .lineLimit(5)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .hidden()
            .accessibilityHidden(true)
            .overlay {
                TextEditor(text: $edit.draft)
                    .focused($isFocused)
                    .tint(HistoryPalette.editorCaret)
                    .scrollContentBackground(.hidden)
                    .padding(3)
                    .accessibilityLabel(edit.field.title)
            }
            .font(.system(size: fontSize))
            .lineSpacing(4)
            .background(isFocused ? HistoryPalette.editorFill : HistoryPalette.canvas, in: .rect(cornerRadius: 6))
    }

    private func retranslate() {
        guard edit.field == .original, hasOriginal, !edit.isRetranslating, !isClosed else { return }
        let id = UUID()
        let text = original
        edit.retranslationRequestID = id
        errorMessage = nil
        translationTask = Task { @MainActor in
            defer {
                if edit.retranslationRequestID == id {
                    edit.retranslationRequestID = nil
                    translationTask = nil
                }
            }
            do {
                let result = try await QuickTextTranslation.translate(
                    text,
                    from: LanguageSelection(language: edit.caption.sourceLanguage),
                    to: LanguageSelection(language: edit.caption.targetLanguage),
                    state: state,
                    engine: state.translationEngine
                )
                guard edit.retranslationRequestID == id, !Task.isCancelled, edit.draft == text else { return }
                try persist(original: text, translation: result.text, engine: result.engine.rawValue)
            } catch {
                guard edit.retranslationRequestID == id, !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
            }
        }
    }

    private func save() {
        guard hasOriginal, edit.hasChanges, !edit.isRetranslating, !isClosed else { return }
        let translation = edit.field == .translation ? edit.draft : edit.caption.translation ?? ""
        do {
            try persist(original: original, translation: translation)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func persist(original: String, translation: String, engine: String? = nil) throws {
        try onSave(.segment(previous: edit.caption, original: original, translation: translation, translationEngine: engine))
        close()
    }

    private func close() {
        guard !isClosed else { return }
        isClosed = true
        cancelTranslation()
        onClose()
    }

    private func cancelTranslation() {
        translationTask?.cancel()
        translationTask = nil
        edit.retranslationRequestID = nil
    }
}

struct TranscriptEditorClickAway: NSViewRepresentable {
    let edit: TranscriptInlineEdit
    let onDismiss: () -> Void

    func makeNSView(context: Context) -> ObserverView { ObserverView(edit: edit, onDismiss: onDismiss) }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.edit = edit
        view.onDismiss = onDismiss
    }

    static func dismantleNSView(_ view: ObserverView, coordinator: Void) {
        view.detach()
    }

    final class ObserverView: NSView {
        var edit: TranscriptInlineEdit
        var onDismiss: () -> Void

        private var monitor: Any?
        private var clickStart: NSPoint?

        init(edit: TranscriptInlineEdit, onDismiss: @escaping () -> Void) {
            self.edit = edit
            self.onDismiss = onDismiss
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

        override var isFlipped: Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            detach()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]) {
                [weak self] event in
                MainActor.assumeIsolated { self?.observeClick(event) }
                return event
            }
        }

        func detach() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            clickStart = nil
        }

        private func observeClick(_ event: NSEvent) {
            guard let window, event.window === window else {
                clickStart = nil
                return
            }
            let point = convert(event.locationInWindow, from: nil)
            if event.type == .leftMouseDown {
                clickStart = nil
                guard event.modifierFlags.intersection([.shift, .control, .option, .command]).isEmpty,
                      edit.canDismiss(in: window), edit.editorFrame?.contains(point) != true else { return }
                clickStart = point
                return
            }
            guard let start = clickStart else { return }
            let isClick = abs(point.x - start.x) <= 4 && abs(point.y - start.y) <= 4
            if event.type == .leftMouseDragged {
                if !isClick { clickStart = nil }
                return
            }
            clickStart = nil
            guard isClick, edit.editorFrame?.contains(point) != true else { return }

            let activeEdit = edit
            // Let the clicked control finish before removing an editor that can change its layout.
            Task { @MainActor [weak self, weak window] in
                guard let self, let window, self.window === window, self.edit === activeEdit,
                      activeEdit.canDismiss(in: window) else { return }
                self.onDismiss()
            }
        }
    }
}

struct TranscriptFindBar: View {
    @Binding var text: String
    let focusRequest: Int
    let position: Int?
    let count: Int
    let onMove: (Int) -> Void
    let onClose: () -> Void

    @FocusState private var isFocused: Bool

    var body: some View {
        HStack(spacing: 9) {
            HistoryGlyph(.search, size: 13)
                .foregroundStyle(HistoryPalette.muted)
            TextField(L10n.tr("在此会话中查找"), text: $text)
                .textFieldStyle(.plain)
                .focused($isFocused)
                .onSubmit { onMove(1) }
            if !text.isEmpty {
                Text(position.map { "\($0 + 1) / \(count)" } ?? L10n.tr("无匹配"))
                    .monospacedDigit()
                    .foregroundStyle(HistoryPalette.muted)
                    .accessibilityLabel(position.map { L10n.tr("第 %@ 处匹配，共 %@ 处", "\($0 + 1)", "\(count)") } ?? L10n.tr("无匹配"))
            }
            Button(L10n.tr("上一处")) { onMove(-1) }
                .disabled(count == 0)
            Button(L10n.tr("下一处")) { onMove(1) }
                .disabled(count == 0)
            Button(action: onClose) { HistoryGlyph(.close, size: 11) }
                .accessibilityLabel(L10n.tr("关闭会话查找"))
        }
        .buttonStyle(EchoButtonStyle(.quiet))
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(HistoryPalette.canvas, in: .rect(cornerRadius: 6))
        .padding(.vertical, 8)
        .onChange(of: focusRequest, initial: true) { _, request in
            if request > 0 { isFocused = true }
        }
        .onExitCommand(perform: onClose)
    }
}

struct TranscriptInterruptions: View {
    let events: [TranscriptInterruption]
    @State private var isExpanded: Bool

    init(events: [TranscriptInterruption], initiallyExpanded: Bool = false) {
        self.events = events.sorted { $0.timestamp < $1.timestamp }
        _isExpanded = State(initialValue: initiallyExpanded)
    }

    var body: some View {
        let heading = events.contains { $0.endTimestamp != nil } ? L10n.tr("采集与翻译状态") : L10n.tr("采集状态")
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(events) { event in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(timeRange(for: event)).monospacedDigit()
                        Text(event.source.displayName)
                            .fontWeight(.medium)
                            .fixedSize()
                        Text(event.message)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.vertical, 6)
        } label: {
            HStack(spacing: 7) {
                Text(heading)
                    .fontWeight(.semibold)
                    .foregroundStyle(HistoryPalette.ink)
                Text(L10n.tr("%@ 次", "\(events.count)"))
                    .monospacedDigit()
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(HistoryPalette.muted)
        .padding(.vertical, 8)
    }

    private func timeRange(for event: TranscriptInterruption) -> String {
        let start = EchoFormatters.timeString(from: event.timestamp)
        guard let end = event.endTimestamp else { return start }
        return L10n.tr("%@ 至 %@", start, EchoFormatters.timeString(from: end))
    }
}
