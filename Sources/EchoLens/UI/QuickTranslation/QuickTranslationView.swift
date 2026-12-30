import Accessibility
import AppKit
import SwiftUI

struct QuickTranslationView: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver

    let model: QuickTranslationModel
    let onClose: @MainActor () -> Void
    var onOpenSettings: (@MainActor () -> Void)? = nil
    var onHeightChange: @MainActor (CGFloat) -> Void = { _ in }
    var actions: QuickActionsModel?
    var onSearch: @MainActor () -> Void = {}
    var onReturn: @MainActor (String?) -> Void = { _ in }
    var onPerform: @MainActor (QuickActionsModel.Operation) -> Void = { _ in }

    private var searching: Bool { actions?.isActive == true }

    var body: some View {
        QuickPanelSurface(appearance: model.panelAppearance) {
            VStack(spacing: 0) {
                QuickTranslationSource(model: model, actions: actions, onSearch: onSearch)
                    .frame(height: searching ? 0 : nil)
                    .opacity(searching ? 0 : 1)
                    .allowsHitTesting(!searching)
                    .accessibilityHidden(searching)

                if let actions, actions.isActive {
                    QuickActionsView(model: actions, showsPanelIcon: model.showsPanelIcon,
                                     canUseOriginal: model.image == nil && model.input.isEmpty,
                                     onReturn: onReturn, onPerform: onPerform, onFileAccess: onOpenSettings)
                } else {
                    QuickTranslationOutput(model: model, onClose: onClose, onOpenSettings: onOpenSettings)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
            onHeightChange(height)
        }
        .onChange(of: [model.source, model.target]) { model.invalidateIfDirectionChanged() }
        .onChange(of: model.configuredEngine) { model.invalidateIfEngineChanged() }
        .onChange(of: model.resultSelectionCount) { _, count in
            guard voiceOver, count > 0, !searching, let preview = model.inlinePreview else { return }
            if model.selectedRow == .value, let value = preview.value {
                AccessibilityNotification.Announcement(value.description + ", " + L10n.tr("复制结果")).post()
            } else if let result = model.result {
                AccessibilityNotification.Announcement(result.text).post()
            }
        }
        .accessibilityAction(named: Text(L10n.tr("关闭 Echo快译"))) { onClose() }
    }
}

private struct QuickTranslationSource: View {
    @Environment(\.quickPanelStyle) private var style
    @State private var inputHeight = QuickTranslationInput.minimumHeight

    let model: QuickTranslationModel
    let actions: QuickActionsModel?
    let onSearch: @MainActor () -> Void

    private var searching: Bool { actions?.isActive == true }
    private var lineHeight: CGFloat { QuickTranslationInput.lineHeight(for: style.fontSize) }

    var body: some View {
        QuickPanelHeader(showsIcon: model.showsPanelIcon) {
            if let image = model.image {
                Image(image.previewCGImage, scale: 1, label: Text(L10n.tr("剪贴板图片")))
                    .resizable()
                    .scaledToFit()
                    .frame(height: 96)
                    .clipShape(.rect(cornerRadius: 7))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("quick-translation-image")
                    .accessibilityAction(named: L10n.tr("删除图片")) { model.clear() }
                    .accessibilityAction(named: L10n.tr("粘贴")) { model.didPasteClipboard() }
            } else {
                textInput
                    .padding(.vertical, (40 - lineHeight) / 2)
                    .accessibilityActions {
                        if model.canUndoClear {
                            Button(L10n.tr("撤销清空")) { _ = model.undoClear() }
                        }
                    }
            }
        } controls: {
            if model.needsManualTranslation {
                Button(L10n.tr("立即翻译"), systemImage: "arrow.right", action: model.translate)
                    .buttonStyle(QuickTranslationCommand(appearance: .prominent))
                    .labelStyle(.iconOnly)
                    .help(L10n.tr("立即翻译"))
            }

            if let actions {
                Button("/", action: onSearch)
                    .buttonStyle(QuickTranslationCommand())
                    .accessibilityLabel(L10n.tr("打开搜索"))
                    .help(actions.inputPrompt)
            }
            QuickTranslationDirectionMenu(
                source: model.source, target: model.target,
                engine: model.configuredEngine, setDirection: model.setDirection
            )
        }
    }

    private var textInput: some View {
        ZStack(alignment: .topLeading) {
            QuickTranslationInput(
                text: model.input,
                focusRequest: model.focusRequest,
                foreground: NSColor(style.text),
                caret: NSColor(style.accent),
                onEdit: editSource,
                onPaste: { if !searching { model.didPaste($0) } },
                onPasteImage: { if !searching { model.didPasteClipboard() } },
                onPasteUnavailable: { if !searching { model.pasteUnavailable() } },
                onHeightChange: { inputHeight = $0 },
                onRestore: model.restoreEditedSource, undoGeneration: model.undoGeneration,
                fontSize: style.fontSize, isActive: !searching,
                selectImportedText: model.selectImportedText, prompt: model.inputPrompt
            )
            .frame(height: model.input.isEmpty ? lineHeight : max(lineHeight, inputHeight))

            if model.input.isEmpty {
                Text(model.inputPrompt)
                    .font(.system(size: style.fontSize))
                    .foregroundStyle(style.placeholder)
                    .lineLimit(1)
                    .padding(.top, 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func editSource(_ text: String, composing: Bool, replacesAll: Bool) {
        guard !searching else { return }
        if !composing, let actions, let phrase = actions.browserPhrase(in: text),
           model.canStartBrowserCommand(phrase, replacingAll: replacesAll) {
            onSearch()
            if actions.isActive {
                model.didEditFromKeyboard("", isComposing: false)
                actions.edit(text, composing: false)
                return
            }
        }
        model.didEditFromKeyboard(text, isComposing: composing, replacingAll: replacesAll)
    }
}

private struct QuickTranslationOutput: View {
    @Environment(\.quickPanelStyle) private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var resultHeight: CGFloat = 24

    let model: QuickTranslationModel
    let onClose: @MainActor () -> Void
    let onOpenSettings: (@MainActor () -> Void)?

    private var showsOutput: Bool {
        model.result != nil || model.isImportingImage || model.isRecognizingImage || model.isTranslating || model.failure != nil
            || model.exceedsLimit || model.clipboardFeedback != nil
    }

    var body: some View {
        if showsOutput {
            QuickPanelCard(inset: 0) {
                output
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay { resultBorder }
            }
        }
        if let preview = model.inlinePreview {
            QuickPanelCard(inset: 0) { previewOutput(preview) }
        }
    }

    @ViewBuilder
    private func previewOutput(_ preview: QuickPreview) -> some View {
        switch preview {
        case .value(let value, _):
            QuickValueRow(value: value, selected: model.selectedRow == .value, copied: model.copiedRow == .value,
                          logo: value.icon == .calculator ? model.calculatorLogo : nil) {
                if model.copyResult(.value) { onClose() }
            }
            .padding(4)
        case .notice(let message, let warning):
            status(message, color: warning ? style.warning : style.detail) {
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private var output: some View {
        if model.isImportingImage {
            status(L10n.tr("正在读取图片…"), color: style.detail) {
                Button(L10n.tr("停止"), action: model.stop)
            }
        } else if let result = model.result {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top, spacing: 6) {
                    ScrollView {
                        Text(result.text)
                            .font(.system(size: style.fontSize, weight: .medium))
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("quick-translation-result")
                            .accessibilityAddTraits(translationSelected ? .isSelected : [])
                            .accessibilityHint(model.didCopy ? L10n.tr("已复制") : "")
                            .accessibilityAction(named: L10n.tr("复制译文")) { _ = model.copyResult() }
                            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { resultHeight = $0 }
                    }
                    .frame(height: min(model.image == nil ? 164 : 150, max(resultHeight, style.fontSize + 5)))
                    .padding(.top, 2)

                    HStack(spacing: 0) {
                        if result.isSavedPhrase {
                            Button(L10n.tr("重新翻译"), systemImage: "arrow.clockwise", action: model.retranslate)
                                .labelStyle(.iconOnly)
                                .buttonStyle(QuickTranslationCommand())
                                .help(L10n.tr("用%@重新翻译（⌘回车）", model.configuredEngine.displayName))
                        }
                        SavedPhraseButton(book: model.phrasebook, original: model.original, result: result,
                                          onFailure: model.reportPhraseError)
                    }
                    .fixedSize()
                }

                TranslationReviewNote(original: model.original, translation: result.text, warningColor: style.warning)
                    .equatable()
                if let feedback = model.clipboardFeedback {
                    Text(feedback)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(style.warning)
                        .padding(.top, 5)
                }
            }
            .modifier(QuickResultInsets(copied: model.didCopy))
        } else if model.isRecognizingImage {
            status(L10n.tr("正在识别图片文字…"), color: style.detail) {
                Button(L10n.tr("停止"), action: model.cancelTranslation)
            }
        } else if model.isTranslating {
            if let partial = model.streamingText {
                Text(partial)
                    .font(.system(size: style.fontSize, weight: .medium))
                    .lineSpacing(4)
                    .lineLimit(4)
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
            }
            status(L10n.tr("正在翻译…"), color: style.detail) {
                Button(L10n.tr("停止"), action: model.cancelTranslation)
            }
        } else if let failure = model.failure {
            status(failure, color: style.warning) {
                if let destination = model.configurationDestination, let onOpenSettings {
                    Button(destination == .languagePacks ? L10n.tr("语言设置") : L10n.tr("打开设置"), action: onOpenSettings)
                } else if model.canRetry {
                    Button(L10n.tr("重试"), action: model.retranslate)
                }
            }
        } else if model.exceedsLimit {
            status(L10n.tr("原文超过 %@ 字，请分段翻译。", "\(QuickTextTranslation.maximumCharacters)"), color: style.warning) {
                EmptyView()
            }
        } else if let clipboardFeedback = model.clipboardFeedback {
            status(clipboardFeedback, color: style.warning) { EmptyView() }
        }
    }

    private var translationSelected: Bool {
        model.selectedRow == .translation && model.result != nil &&
            (model.resultSelectionCount > 0 || model.inlinePreview != nil)
    }

    private var resultBorder: some View {
        let selected = translationSelected && !model.isImportingImage
        let increased = contrast == .increased
        return RoundedRectangle(cornerRadius: style.cardRadius)
            .strokeBorder(style.accent, lineWidth: increased ? 2 : 1.4)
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
                .fixedSize()
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 12)
    }
}

struct QuickResultInsets: ViewModifier {
    @Environment(\.quickPanelStyle) private var style
    var copied = false

    func body(content: Content) -> some View {
        content
            .padding(.leading, 42)
            .padding(.trailing, 8)
            .padding(.vertical, 9)
            .overlay(alignment: .topLeading) {
                Image(systemName: copied ? "checkmark" : "arrow.turn.down.right")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(style.accent)
                    .frame(width: 34, height: 26)
                    .padding(.top, 9)
                    .accessibilityHidden(true)
            }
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
        .accessibilityLabel(L10n.tr("翻译方向"))
        .accessibilityValue(label)
        .accessibilityAction(.showMenu, showMenu)
        .help(L10n.tr("翻译方向"))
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
        Button(L10n.tr("自动中英互译")) { setDirection(.auto, .auto) }
            .disabled(source == .auto && target == .auto)
        Button(L10n.tr("自动中日互译")) { setDirection(.bilingual(.chineseJapanese), .auto) }
            .disabled(source == .bilingual(.chineseJapanese) && target == .auto)
        Button(L10n.tr("英译中")) { setDirection(.english, .chinese) }
            .disabled(source == .english && target == .chinese)
        Button(L10n.tr("中译英")) { setDirection(.chinese, .english) }
            .disabled(source == .chinese && target == .english)
        Button(L10n.tr("日译中")) { setDirection(.japanese, .chinese) }
            .disabled(source == .japanese && target == .chinese)

        Divider()

        Menu(L10n.tr("原语言")) {
            languageOption(
                target == .auto ? L10n.tr("自动识别（中⇄英）") : L10n.tr("自动识别"),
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

        Menu(L10n.tr("目标语言")) {
            languageOption(L10n.tr("自动目标"), selected: target == .auto) {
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
        Image(nsImage: EchoBubbleIcon.popoverHeader)
            .resizable()
            .scaledToFit()
            .frame(width: 36, height: 18)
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
        @Environment(\.quickPanelStyle) private var style
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @Environment(\.colorSchemeContrast) private var contrast
        @State private var isHovered = false

        let configuration: Configuration
        let appearance: Appearance

        var body: some View {
            let prominent = appearance == .prominent
            let hovered = isEnabled && isHovered
            let ink = prominent ? EchoPanelPalette.primaryInk
                : (appearance == .selected || hovered || contrast == .increased ? style.text : style.detail)
            let fill = prominent ? (hovered ? EchoPanelPalette.primaryHoverFill : EchoPanelPalette.primaryFill) : .clear

            configuration.label
                .font(.system(size: 12, weight: prominent ? .semibold : .medium))
                .foregroundStyle(ink)
                .padding(.horizontal, 8)
                .frame(minHeight: 26)
                .background(fill, in: RoundedRectangle(cornerRadius: style.commandRadius))
                .modifier(PanelControlSurface(
                    cornerRadius: style.commandRadius,
                    isHovered: hovered && !prominent,
                    isPressed: configuration.isPressed,
                    isSelected: appearance == .selected,
                    focusInk: prominent ? EchoPanelPalette.primaryInk : style.focusInk,
                    selectionFill: style.selection
                ))
                .onHover { isHovered = $0 }
                .animation(reduceMotion ? nil : PanelMotion.feedback, value: hovered)
        }
    }
}
