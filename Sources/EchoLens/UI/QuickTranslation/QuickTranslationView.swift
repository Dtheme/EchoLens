import AppKit
import SwiftUI

struct QuickTranslationView: View {
    @State private var pasteRequest = 0
    @State private var inputHeight = QuickTranslationInput.minimumHeight
    @State private var resultHeight: CGFloat = 24
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let model: QuickTranslationModel
    let onClose: @MainActor () -> Void
    var onOpenSettings: (@MainActor () -> Void)? = nil
    var onHeightChange: @MainActor (CGFloat) -> Void = { _ in }
    var onWindowMoved: @MainActor (NSWindow) -> Void = { _ in }

    private var showsOutput: Bool {
        model.result != nil || model.isImportingImage || model.isRecognizingImage || model.isTranslating || model.failure != nil
            || model.exceedsLimit || model.clipboardFeedback != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            inputRow

            if showsOutput {
                output
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(EchoPanelPalette.module, in: RoundedRectangle(cornerRadius: 11))
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .echoWorkspaceStyle()
        .clipShape(.rect(cornerRadius: 15))
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
            onHeightChange(height)
        }
        .onChange(of: [model.source, model.target]) { model.invalidateIfDirectionChanged() }
        .onChange(of: model.configuredEngine) { model.invalidateIfEngineChanged() }
        .accessibilityAction(named: Text("关闭 Echo快译")) { onClose() }
    }

    private var inputRow: some View {
        let toolbarHeight = QuickTranslationInput.minimumHeight + 16
        return HStack(alignment: .top, spacing: 8) {
            windowGrip(height: toolbarHeight)

            if let image = model.image {
                Image(image.previewCGImage, scale: 1, label: Text("剪贴板图片"))
                    .resizable()
                    .scaledToFit()
                    .frame(height: 96)
                    .clipShape(.rect(cornerRadius: 7))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("quick-translation-image")
            } else {
                textInput
                    .padding(.vertical, 8)
            }

            HStack(spacing: 3) {
                if model.needsManualTranslation {
                    Button("立即翻译", systemImage: "arrow.right", action: model.translate)
                        .buttonStyle(QuickTranslationCommand(appearance: .prominent))
                        .help("立即翻译（回车）")
                }
                if model.canUndoClear {
                    Button("撤销清空", systemImage: "arrow.uturn.backward") { _ = model.undoClear() }
                        .help("撤销清空（⌘Z）")
                } else if !model.input.isEmpty || model.image != nil {
                    Button("清空", systemImage: "xmark.circle.fill", action: model.clear)
                        .help(model.image == nil ? "清空内容（⌘Z 撤销）" : "删除图片（Delete，⌘Z 撤销）")
                }
                Button("粘贴", systemImage: "doc.on.clipboard") {
                    if model.image != nil { model.didPasteClipboard() }
                    else { pasteRequest &+= 1 }
                }
                .help("粘贴并翻译（⌘V）")

                QuickTranslationDirectionMenu(
                    source: model.source, target: model.target,
                    engine: model.configuredEngine, setDirection: model.setDirection
                )
                .padding(.leading, 3)
            }
            .labelStyle(.iconOnly)
            .fixedSize()
            .buttonStyle(QuickTranslationCommand())
            .frame(height: toolbarHeight)
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
    }

    private func windowGrip(height: CGFloat) -> some View {
        QuickTranslationMark()
            .stroke(style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
            .foregroundStyle(EchoPanelPalette.iconInk)
            .frame(width: 16, height: 16)
            .frame(width: 30, height: 30)
            .background(EchoPanelPalette.controlFill, in: RoundedRectangle(cornerRadius: 8))
            .frame(width: 34, height: height)
            .overlay { QuickTranslationWindowGrip(onMove: onWindowMoved) }
            .accessibilityHidden(true)
    }

    private var textInput: some View {
        ZStack(alignment: .topLeading) {
            QuickTranslationInput(
                text: model.input,
                focusRequest: model.focusRequest,
                pasteRequest: pasteRequest,
                foreground: NSColor(EchoPanelPalette.consoleTitle),
                caret: NSColor(EchoPanelPalette.liveDot),
                onEdit: model.didEditFromKeyboard(_:isComposing:),
                onPaste: model.didPaste,
                onPasteImage: { model.didPasteClipboard() },
                onPasteUnavailable: model.pasteUnavailable,
                onHeightChange: { inputHeight = $0 }
            )
            .frame(height: model.input.isEmpty ? QuickTranslationInput.minimumHeight : inputHeight)

            if model.input.isEmpty {
                Text("原文")
                    .font(.system(size: 17))
                    .foregroundStyle(EchoPanelPalette.detailInk)
                    .padding(.top, 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var output: some View {
        if model.isImportingImage {
            status("正在读取图片…", color: EchoPanelPalette.detailInk) {
                Button("停止", action: model.stop)
            }
        } else if let result = model.result {
            VStack(alignment: .leading, spacing: 10) {
                ScrollView {
                    Text(result.text)
                        .font(.system(size: 17, weight: .medium))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("quick-translation-result")
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { resultHeight = $0 }
                }
                .frame(height: min(model.image == nil ? 164 : 150, max(resultHeight, 22)))

                TranslationReviewNote(original: model.original, translation: result.text).equatable()

                HStack(spacing: 10) {
                    if let feedback = model.clipboardFeedback {
                        Text(feedback).foregroundStyle(EchoPanelPalette.warning)
                    } else {
                        Text("\(result.source.displayName) → \(result.target.displayName)")
                            .lineLimit(1)
                        Text(result.providerLabel)
                            .foregroundStyle(EchoPanelPalette.detailInk)
                            .lineLimit(1)
                            .padding(.leading, 4)
                            .overlay(alignment: .leading) {
                                Rectangle().fill(EchoPanelPalette.hairline)
                                    .frame(width: 1, height: 10).offset(x: -4)
                            }
                    }
                    Spacer(minLength: 4)
                    if result.isSavedPhrase {
                        Button("重新翻译", systemImage: "arrow.clockwise", action: model.retranslate)
                            .labelStyle(.iconOnly)
                            .buttonStyle(QuickTranslationCommand())
                            .help("用\(model.configuredEngine.displayName)重新翻译（⌘回车）")
                    }
                    SavedPhraseButton(book: model.phrasebook, original: model.original, result: result,
                                      onFailure: model.reportPhraseError)
                    Button {
                        model.copyResult()
                    } label: {
                        Label(model.didCopy ? "已复制" : "复制译文", systemImage: model.didCopy ? "checkmark" : "doc.on.doc")
                            .frame(minWidth: 72)
                            .contentTransition(reduceMotion ? .identity : .opacity)
                            .animation(reduceMotion ? nil : PanelMotion.feedback, value: model.didCopy)
                    }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .accessibilityLabel(model.didCopy ? "已复制译文" : "复制译文")
                    .accessibilityHint("按回车复制译文并关闭窗口")
                    .help("复制译文（⇧⌘C） · 回车复制并关闭")
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(EchoPanelPalette.detailInk)
                .buttonStyle(QuickTranslationCommand(appearance: .prominent))
            }
            .padding(.leading, 42)
            .padding(.trailing, 12)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .overlay(alignment: .topLeading) {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(EchoPanelPalette.liveDot)
                    .frame(width: 34, height: 22)
                    .padding(.top, 12)
                    .accessibilityHidden(true)
            }
        } else if model.isRecognizingImage {
            status("正在识别图片文字…", color: EchoPanelPalette.detailInk) {
                Button("停止", action: model.cancelTranslation)
            }
        } else if model.isTranslating {
            if let partial = model.streamingText {
                Text(partial)
                    .font(.system(size: 17, weight: .medium))
                    .lineSpacing(4)
                    .lineLimit(4)
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
            }
            status("正在翻译…", color: EchoPanelPalette.detailInk) {
                Button("停止", action: model.cancelTranslation)
            }
        } else if let failure = model.failure {
            status(failure, color: EchoPanelPalette.warning) {
                if model.canFixInSettings, let onOpenSettings {
                    Button("打开设置", action: onOpenSettings)
                } else if model.canTranslate {
                    Button("重试", action: model.translate)
                }
            }
        } else if model.exceedsLimit {
            status("原文超过 \(QuickTextTranslation.maximumCharacters) 字", color: EchoPanelPalette.warning) {
                EmptyView()
            }
        } else if let clipboardFeedback = model.clipboardFeedback {
            status(clipboardFeedback, color: EchoPanelPalette.warning) { EmptyView() }
        }
    }

    private func status<Actions: View>(
        _ text: String,
        color: Color,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(text)
                .font(.system(size: 13))
                .foregroundStyle(color)
                .lineLimit(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            actions()
                .buttonStyle(QuickTranslationCommand(appearance: .selected))
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
    }
}

/// Both floating windows share their language preferences and must show the same direction.
struct QuickTranslationDirectionMenu: View {
    let source: LanguageSelection
    let target: LanguageSelection
    let engine: TranslationEngine
    let setDirection: (LanguageSelection, LanguageSelection) -> Void

    @State private var languages = SpeechLanguage.tier1LiveLanguages
    @State private var targets = SpeechLanguage.tier1LiveLanguages

    var body: some View {
        let label = compactDirectionLabel
        return Menu {
            Button("自动中英互译") { setDirection(.auto, .auto) }
                .disabled(source == .auto && target == .auto)
            Button("自动中日互译") { setDirection(.bilingual(.chineseJapanese), .auto) }
                .disabled(source == .bilingual(.chineseJapanese) && target == .auto)
            Button("英译中") { setDirection(.english, .chinese) }
                .disabled(source == .english && target == .chinese)
            Button("中译英") { setDirection(.chinese, .english) }
                .disabled(source == .chinese && target == .english)
            Button("日译中") { setDirection(.japanese, .chinese) }
                .disabled(source == .japanese && target == .chinese)

            Divider()

            Menu("原语言") {
                languageOption(
                    target == .auto ? "自动识别（中⇄英）" : "自动识别",
                    selected: source == .auto
                ) {
                    setDirection(.auto, target)
                }
                ForEach(Array(BilingualPair.commonPresets.dropFirst())) { pair in
                    let selection = LanguageSelection.bilingual(pair)
                    languageOption(pair.displayName, selected: source == selection) {
                        setDirection(selection, .auto)
                    }
                }
                Divider()
                ForEach(languages) { language in
                    let candidate = LanguageSelection(language: language)
                    languageOption(language.menuDisplayName, selected: candidate == source) {
                        let nextTarget = target.concrete.map { language.matchesTranslationLanguage($0) } == true
                            ? LanguageSelection.auto
                            : target
                        setDirection(candidate, nextTarget)
                    }
                }
            }

            Menu("目标语言") {
                languageOption("自动目标", selected: target == .auto) {
                    setDirection(source, .auto)
                }
                ForEach(targets) { language in
                    let candidate = LanguageSelection(language: language)
                    languageOption(language.menuDisplayName, selected: candidate == target) {
                        setDirection(source, candidate)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(label).lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .accessibilityHidden(true)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(QuickTranslationCommand(appearance: .selected))
        .accessibilityLabel("翻译方向")
        .accessibilityValue(label)
        .help("翻译方向 · " + label)
        .task(id: [source.rawValue, engine.rawValue]) {
            let catalog = await LanguageCapabilities.catalog()
            guard !Task.isCancelled else { return }
            let available = engine == .apple ? catalog.translation : catalog.sortedLanguages
            if !available.isEmpty { languages = available }
            let options = await LanguageCapabilities.targets(
                for: source, engine: engine, catalog: catalog, allowsMultilingualDetection: true
            )
            guard !Task.isCancelled else { return }
            targets = options
        }
    }

    private var compactDirectionLabel: String {
        if let concreteSource = source.concrete {
            let targetSymbol = (target.concrete ?? concreteSource.counterpart).compactSymbol
            return "\(concreteSource.compactSymbol) → \(targetSymbol)"
        }
        if let concreteTarget = target.concrete {
            return "\(source.shortName) → \(concreteTarget.compactSymbol)"
        }
        return source.bilingualPair?.compactPairTitle ?? source.shortName
    }

    private func languageOption(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct QuickTranslationWindowGrip: NSViewRepresentable {
    let onMove: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> GripView {
        let view = GripView()
        view.toolTip = "拖动以移动 Echo快译窗口"
        return view
    }

    func updateNSView(_ view: GripView, context: Context) {
        view.onMove = onMove
    }

    final class GripView: NSView {
        var onMove: (@MainActor (NSWindow) -> Void)?
        private var dragStart: (pointer: CGPoint, topLeft: CGPoint)?
        private var didMove = false

        override var mouseDownCanMoveWindow: Bool { false }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: .openHand)
        }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            let frame = window.frame
            dragStart = (window.convertPoint(toScreen: event.locationInWindow), CGPoint(x: frame.minX, y: frame.maxY))
            didMove = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let dragStart else { return }
            let pointer = window.convertPoint(toScreen: event.locationInWindow)
            var x = dragStart.topLeft.x + pointer.x - dragStart.pointer.x
            var top = dragStart.topLeft.y + pointer.y - dragStart.pointer.y
            let size = window.frame.size
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? window.screen ?? NSScreen.main
            if let visible = screen?.visibleFrame {
                let maxX = max(visible.minX, visible.maxX - size.width)
                let minTop = min(visible.maxY, visible.minY + size.height)
                x = min(max(visible.minX, x), maxX)
                top = min(max(minTop, top), visible.maxY)
            }
            let origin = CGPoint(x: x, y: top - size.height)
            guard origin != window.frame.origin else { return }
            window.setFrameOrigin(origin)
            didMove = true
        }

        override func mouseUp(with event: NSEvent) {
            defer {
                dragStart = nil
                didMove = false
            }
            if let window, didMove { onMove?(window) }
        }
    }
}

struct QuickTranslationCommand: ButtonStyle {
    enum Appearance: Equatable {
        case quiet, selected, prominent
    }

    var appearance: Appearance = .quiet

    func makeBody(configuration: Configuration) -> some View {
        CommandLabel(configuration: configuration, appearance: appearance)
    }

    private struct CommandLabel: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false

        let configuration: Configuration
        let appearance: Appearance

        var body: some View {
            let prominent = appearance == .prominent
            let hovered = isEnabled && isHovered
            let ink = prominent ? EchoPanelPalette.primaryInk
                : (appearance == .selected || hovered ? EchoPanelPalette.consoleTitle : EchoPanelPalette.detailInk)
            let fill = prominent ? (hovered ? EchoPanelPalette.primaryHoverFill : EchoPanelPalette.primaryFill) : .clear

            configuration.label
                .font(.system(size: 12, weight: prominent ? .semibold : .medium))
                .foregroundStyle(ink)
                .padding(.horizontal, 8)
                .frame(minHeight: 26)
                .background(fill, in: RoundedRectangle(cornerRadius: 6))
                .modifier(PanelControlSurface(
                    cornerRadius: 6,
                    isHovered: hovered && !prominent,
                    isPressed: configuration.isPressed,
                    isSelected: appearance == .selected,
                    focusInk: prominent ? EchoPanelPalette.primaryInk : EchoPanelPalette.primaryFill
                ))
                .onHover { isHovered = $0 }
                .animation(reduceMotion ? nil : PanelMotion.feedback, value: hovered)
        }
    }
}

private struct QuickTranslationMark: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX + 1, y: rect.midY - 1))
            path.addLine(to: CGPoint(x: rect.minX + 1, y: rect.minY + 2))
            path.addLine(to: CGPoint(x: rect.maxX - 5, y: rect.minY + 2))
            path.move(to: CGPoint(x: rect.minX + 5, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.maxX - 5, y: rect.midY))
            path.move(to: CGPoint(x: rect.minX + 5, y: rect.maxY - 2))
            path.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.maxY - 2))
            path.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.midY + 1))
        }
    }
}
