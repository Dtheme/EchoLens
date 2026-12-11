import AppKit
import SwiftUI

struct QuickTranslationView: View {
    @State private var pasteRequest = 0
    @State private var inputHeight = QuickTranslationInput.minimumHeight
    @State private var resultHeight: CGFloat = 24
    @State private var languages = SpeechLanguage.automaticPair
    @State private var targets = SpeechLanguage.automaticPair

    let model: QuickTranslationModel
    let onClose: @MainActor () -> Void
    var onOpenSettings: (@MainActor () -> Void)? = nil
    var onHeightChange: @MainActor (CGFloat) -> Void = { _ in }
    var onWindowMoved: @MainActor (NSWindow) -> Void = { _ in }

    private var showsOutput: Bool {
        model.result != nil || model.isRecognizingImage || model.isTranslating || model.failure != nil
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
        .onChange(of: model.configuredEngine) { model.invalidateIfEngineChanged() }
        .task(id: [model.source.rawValue, model.configuredEngine.rawValue]) {
            let source = model.source
            let engine = model.configuredEngine
            let catalog = await LanguageCapabilities.catalog()
            let options = await LanguageCapabilities.targets(
                for: source, engine: engine, catalog: catalog, allowsMultilingualDetection: true
            )
            guard !Task.isCancelled else { return }
            languages = engine == .apple ? catalog.translation : LanguageCapabilities.sorted(catalog.translation + catalog.speech)
            targets = options
        }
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

            HStack(spacing: 4) {
                if model.hasDraft {
                    Button("清空", action: model.clear)
                        .help(model.image == nil ? "清空内容（⌘Z 撤销）" : "删除图片（Delete，⌘Z 撤销）")
                }
                Button("粘贴") {
                    if model.image != nil { model.didPasteClipboard() }
                    else { pasteRequest &+= 1 }
                }
                .help("粘贴并翻译（⌘V）")

                directionMenu
            }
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
                onPasteImage: model.didPasteImage,
                onPasteError: model.reportPasteError,
                onPasteUnavailable: model.pasteUnavailable,
                onHeightChange: { inputHeight = $0 }
            )
            .frame(height: model.input.isEmpty ? QuickTranslationInput.minimumHeight : inputHeight)

            if model.input.isEmpty {
                Text("输入或粘贴")
                    .font(.system(size: 17))
                    .foregroundStyle(EchoPanelPalette.detailInk)
                    .padding(.top, 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var directionMenu: some View {
        let sourceLabel = model.source.concrete?.shortName ?? "自动"
        let targetLabel = model.target.concrete?.shortName ?? model.source.concrete?.counterpart.shortName
        let label = targetLabel.map { "\(sourceLabel) → \($0)" } ?? sourceLabel

        return Menu {
            Button("自动中英互译") { setDirection(.auto, .auto) }
                .disabled(model.source == .auto && model.target == .auto)
            Button("中译英") { setDirection(.chinese, .english) }
                .disabled(model.source == .chinese && model.target == .english)
            Button("英译中") { setDirection(.english, .chinese) }
                .disabled(model.source == .english && model.target == .chinese)

            Divider()

            Menu("原语言") {
                languageOption(model.target == .auto ? "自动识别（中英）" : "自动识别", selected: model.source == .auto) {
                    setDirection(.auto, model.target)
                }
                ForEach(languages) { language in
                    let source = LanguageSelection(language: language)
                    languageOption(language.displayName, selected: source == model.source) {
                        let target = model.target.concrete.map { language.matchesTranslationLanguage($0) } == true
                            ? LanguageSelection.auto : model.target
                        setDirection(source, target)
                    }
                }
            }

            Menu("目标语言") {
                languageOption("自动目标", selected: model.target == .auto) { setDirection(model.source, .auto) }
                ForEach(targets) { language in
                    let target = LanguageSelection(language: language)
                    languageOption(language.displayName, selected: target == model.target) { setDirection(model.source, target) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .accessibilityHidden(true)
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(QuickTranslationCommand(appearance: .selected))
        .accessibilityLabel("翻译方向")
        .accessibilityValue("\(model.source.concrete?.displayName ?? "自动识别") → \(model.target.concrete?.displayName ?? "自动目标")")
    }

    private func languageOption(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(selected ? "✓ \(title)" : title) }
            .disabled(selected)
    }

    private func setDirection(_ source: LanguageSelection, _ target: LanguageSelection) {
        model.setDirection(source: source, target: target)
    }

    @ViewBuilder
    private var output: some View {
        if let result = model.result {
            VStack(alignment: .leading, spacing: 6) {
                ScrollView {
                    Text(result.text)
                        .font(.system(size: 17))
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("quick-translation-result")
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { resultHeight = $0 }
                }
                .frame(height: min(model.image == nil ? 164 : 150, max(resultHeight, 22)))

                HStack(spacing: 10) {
                    Text(model.clipboardFeedback ?? "\(result.source.displayName) → \(result.target.displayName)")
                        .font(.system(size: 11))
                        .foregroundStyle(model.clipboardFeedback == nil ? EchoPanelPalette.detailInk : EchoPanelPalette.warning)
                    Spacer(minLength: 8)
                    Button {
                        model.copyResult()
                    } label: {
                        if model.didCopy {
                            Text("已复制")
                        } else {
                            HStack(spacing: 6) {
                                Text("复制译文")
                                Image(systemName: "return")
                                    .font(.system(size: 10, weight: .medium))
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                    .accessibilityLabel(model.didCopy ? "已复制译文" : "复制译文")
                    .accessibilityHint("按回车复制译文并关闭窗口")
                    .help("Enter 复制译文并关闭")
                }
                .buttonStyle(QuickTranslationCommand(appearance: .prominent))
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 4)
        } else if model.isRecognizingImage {
            status("正在识别图片文字…", color: EchoPanelPalette.detailInk) {
                Button("停止", action: model.cancelTranslation)
            }
        } else if model.isTranslating {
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
            status("最多 \(QuickTextTranslation.maximumCharacters) 字，请分段翻译", color: EchoPanelPalette.warning) {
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
