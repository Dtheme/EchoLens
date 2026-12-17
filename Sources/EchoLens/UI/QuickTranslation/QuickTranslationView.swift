import AppKit
import SwiftUI

struct QuickTranslationView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var inputHeight = QuickTranslationInput.minimumHeight
    @State private var resultHeight: CGFloat = 24

    let model: QuickTranslationModel
    let onClose: @MainActor () -> Void
    var onOpenSettings: (@MainActor () -> Void)? = nil
    var onHeightChange: @MainActor (CGFloat) -> Void = { _ in }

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
                    .background(EchoPanelPalette.module, in: .rect(cornerRadius: 11))
                    .overlay { resultBorder }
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
            Image(nsImage: EchoBubbleIcon.outlined)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(EchoPanelPalette.iconInk)
                .frame(width: 32, height: 16)
                .frame(width: 34, height: toolbarHeight)
                .allowsHitTesting(false)
                .accessibilityHidden(true)

            if let image = model.image {
                Image(image.previewCGImage, scale: 1, label: Text("剪贴板图片"))
                    .resizable()
                    .scaledToFit()
                    .frame(height: 96)
                    .clipShape(.rect(cornerRadius: 7))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("quick-translation-image")
                    .accessibilityAction(named: "删除图片") { model.clear() }
                    .accessibilityAction(named: "粘贴") { model.didPasteClipboard() }
            } else {
                textInput
                    .padding(.vertical, 8)
                    .accessibilityActions {
                        if model.canUndoClear {
                            Button("撤销清空") { _ = model.undoClear() }
                        }
                    }
            }

            HStack(spacing: 6) {
                if model.needsManualTranslation {
                    Button("立即翻译", systemImage: "arrow.right", action: model.translate)
                        .buttonStyle(QuickTranslationCommand(appearance: .prominent))
                        .labelStyle(.iconOnly)
                        .help("立即翻译")
                }

                QuickTranslationDirectionMenu(
                    source: model.source, target: model.target,
                    engine: model.configuredEngine, setDirection: model.setDirection
                )
            }
            .fixedSize()
            .frame(height: toolbarHeight)
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
    }

    private var textInput: some View {
        ZStack(alignment: .topLeading) {
            QuickTranslationInput(
                text: model.input,
                focusRequest: model.focusRequest,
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
                Text("输入或粘贴原文")
                    .font(.system(size: 17))
                    .foregroundStyle(contrast == .increased ? EchoPanelPalette.detailInk : EchoPanelPalette.placeholderInk)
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
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 6) {
                    ScrollView {
                        Text(result.text)
                            .font(.system(size: 17, weight: .medium))
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("quick-translation-result")
                            .accessibilityAddTraits(model.resultSelectionCount > 0 ? .isSelected : [])
                            .accessibilityHint(model.didCopy ? "已复制" : "")
                            .accessibilityAction(named: "复制译文") { _ = model.copyResult() }
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { resultHeight = $0 }
                    }
                    .frame(height: min(model.image == nil ? 164 : 150, max(resultHeight, 22)))
                    .padding(.top, 2)

                    HStack(spacing: 0) {
                        if result.isSavedPhrase {
                            Button("重新翻译", systemImage: "arrow.clockwise", action: model.retranslate)
                                .labelStyle(.iconOnly)
                                .buttonStyle(QuickTranslationCommand())
                                .help("用\(model.configuredEngine.displayName)重新翻译（⌘回车）")
                        }
                        SavedPhraseButton(book: model.phrasebook, original: model.original, result: result,
                                          onFailure: model.reportPhraseError)
                    }
                    .fixedSize()
                }

                TranslationReviewNote(original: model.original, translation: result.text).equatable()
                if let feedback = model.clipboardFeedback {
                    Text(feedback)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(EchoPanelPalette.warning)
                        .padding(.top, 5)
                }
            }
            .padding(.leading, 42)
            .padding(.trailing, 8)
            .padding(.vertical, 9)
            .overlay(alignment: .topLeading) {
                Image(systemName: model.didCopy ? "checkmark" : "arrow.turn.down.right")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(EchoPanelPalette.liveDot)
                    .frame(width: 34, height: 26)
                    .padding(.top, 9)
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

    private var resultBorder: some View {
        let selected = model.resultSelectionCount > 0 && !model.isImportingImage
        let increased = contrast == .increased
        return RoundedRectangle(cornerRadius: 11)
            .strokeBorder(EchoPanelPalette.liveDot, lineWidth: increased ? 2 : 1.4)
            .keyframeAnimator(initialValue: 0.0, trigger: model.resultSelectionCount) { border, pulse in
                border.opacity(selected ? (increased ? 0.9 : 0.66) + pulse * (increased ? 0.1 : 0.34) : 0)
            } keyframes: { _ in
                MoveKeyframe(1)
                LinearKeyframe(1, duration: 0.10)
                CubicKeyframe(0, duration: reduceMotion ? 0.05 : 0.32)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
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
    @State private var anchor = DirectionMenuAnchor()

    var body: some View {
        let label = compactDirectionLabel
        return Button(action: showMenu) {
            HStack(spacing: 6) {
                Text(label).lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .accessibilityHidden(true)
            }
        }
        .background(anchor)
        .buttonStyle(QuickTranslationCommand(appearance: .selected))
        .accessibilityLabel("翻译方向")
        .accessibilityValue(label)
        .accessibilityAction(.showMenu, showMenu)
        .help("翻译方向")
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

    private func showMenu() {
        anchor.view.show(NSHostingMenu(rootView: directions))
    }

    static func menuFrame(button: CGRect, menuHeight: CGFloat, visible: CGRect) -> CGRect {
        // Allow seven rows plus scrolling arrows, independently of the floating window's height.
        let height = min(visible.height, max(196, menuHeight + 6))
        let below = button.minY - 4 - height
        let y = below >= visible.minY ? below : min(button.maxY + 4, visible.maxY - height)
        return CGRect(x: visible.minX, y: y, width: visible.width, height: height)
    }

    @ViewBuilder private var directions: some View {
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

private struct DirectionMenuAnchor: NSViewRepresentable {
    let view = Anchor()

    func makeNSView(context: Context) -> Anchor { view }
    func updateNSView(_ view: Anchor, context: Context) {}

    final class Anchor: NSView, NSMenuDelegate {
        private var menuFrame = NSRect.zero

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(_ menu: NSMenu) {
            guard let window = window as? TranslationPanel, let screen = window.screen else { return }
            let button = window.convertToScreen(convert(bounds, to: nil))
            let visible = screen.visibleFrame.insetBy(dx: 6, dy: 6)
            menu.update()
            let size = menu.size
            menuFrame = QuickTranslationDirectionMenu.menuFrame(button: button, menuHeight: size.height, visible: visible)
            menu.delegate = self
            for item in menu.items { item.submenu?.delegate = self }
            let point = NSPoint(x: max(visible.minX, button.maxX - size.width), y: menuFrame.maxY)
            window.showDirectionMenu(menu, at: point)
        }

        func confinementRect(for menu: NSMenu, on screen: NSScreen?) -> NSRect { menuFrame }
    }
}

struct QuickTranslationGrip: View {
    let height: CGFloat

    var body: some View {
        QuickTranslationMark()
            .stroke(style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
            .foregroundStyle(EchoPanelPalette.iconInk)
            .frame(width: 16, height: 16)
            .frame(width: 30, height: 30)
            .background(EchoPanelPalette.controlFill, in: RoundedRectangle(cornerRadius: 8))
            .frame(width: 34, height: height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct QuickTranslationWindowGrip: NSViewRepresentable {
    let onMove: @MainActor (NSWindow) -> Void

    func makeNSView(context: Context) -> GripView {
        GripView()
    }

    func updateNSView(_ view: GripView, context: Context) {
        view.onMove = onMove
    }

    final class GripView: NSView {
        var onMove: (@MainActor (NSWindow) -> Void)?
        private var drag: TranslationWindowDrag?
        private var didMove = false

        override var mouseDownCanMoveWindow: Bool { false }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            drag = TranslationWindowDrag(window: window, event: event)
            didMove = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let drag else { return }
            drag.move(window, event: event)
            didMove = true
        }

        override func mouseUp(with event: NSEvent) {
            drag = nil
            if let window, didMove { onMove?(window) }
            didMove = false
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
