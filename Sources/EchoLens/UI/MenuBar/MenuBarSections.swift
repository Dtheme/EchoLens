import SwiftUI

struct MenuBarStatusIndicator: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var transientStatus: String? {
        if state.isStopping { return "停止中…" }
        if state.isOpeningSystemAudio { return "等待授权…" }
        if state.isStarting { return "启动中…" }
        return nil
    }

    var body: some View {
        let transient = transientStatus
        let isTranslating = transient == nil && state.isRunning && !state.isCapturePaused
        let status = transient ?? (state.isRunning ? (isTranslating ? "翻译中" : "已暂停") : "待机")

        HStack(spacing: 6) {
            ZStack {
                if transient != nil {
                    if reduceMotion {
                        Image(systemName: "hourglass")
                            .font(.system(size: 9, weight: .medium))
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                } else if isTranslating {
                    liveStatusDot
                } else {
                    statusDot(state.isRunning ? EchoPanelPalette.warning : EchoPanelPalette.consoleInk)
                }
            }
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)

            Text(status)
                .contentTransition(reduceMotion ? .identity : .opacity)

            if isTranslating, let startedAt = TranscriptLog.shared.current?.startedAt {
                TimelineView(.periodic(from: startedAt, by: 1)) { timeline in
                    let elapsed = Self.elapsedString(from: startedAt, to: timeline.date)
                    Text(elapsed)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .fixedSize()
                        .contentTransition(reduceMotion ? .identity : .numericText())
                        .animation(reduceMotion ? nil : PanelMotion.feedback, value: elapsed)
                }
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(EchoPanelPalette.consoleInk)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(EchoPanelPalette.controlFill, in: .rect(cornerRadius: 7))
        .animation(reduceMotion ? nil : PanelMotion.change, value: status)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var liveStatusDot: some View {
        if reduceMotion {
            statusDot(EchoPanelPalette.liveDot)
        } else {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                let elapsed = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3.6)
                let brightness = 0.57 + 0.43 * (1 - cos(elapsed / 3.6 * 2 * .pi)) / 2
                statusDot(EchoPanelPalette.liveDot).opacity(brightness)
            }
            .accessibilityHidden(true)
        }
    }

    private func statusDot(_ color: Color) -> some View {
        Circle()
            .fill(color)
            .frame(width: 6, height: 6)
            .accessibilityHidden(true)
    }

    private static func elapsedString(from start: Date, to now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(start)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }
}

struct MenuBarSessionControl: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum ActionState: Equatable {
        case idle, starting, running(paused: Bool), stopping
    }

    private var actionState: ActionState {
        if state.isStopping { return .stopping }
        if state.isStarting { return .starting }
        return state.isRunning ? .running(paused: state.isCapturePaused) : .idle
    }

    var body: some View {
        VStack(spacing: 11) {
            VStack(spacing: 11) {
                HStack(spacing: 8) {
                    Text("实时翻译")
                        .font(.system(size: 20, weight: .semibold))
                        .tracking(-0.3)
                        .foregroundStyle(EchoPanelPalette.consoleTitle)
                        .accessibilityAddTraits(.isHeader)

                    Spacer(minLength: 8)

                    actionControls
                }
                .padding(.horizontal, 1)

                MenuBarChannels()
            }
            .padding(13)
            .background(EchoPanelPalette.console, in: .rect(cornerRadius: PanelMetrics.groupRadius))

            if state.isRunning {
                MenuBarLiveMonitor()
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : PanelMotion.change, value: state.isRunning)
    }

    private var actionControls: some View {
        let phase = actionState
        let shortcut = HotkeyManager.shared.shortcut(for: .startStopTranslation).display
        let presentation: (title: String, symbol: String?) = switch phase {
        case .idle: ("开始翻译", "play.fill")
        case .starting: ("取消启动", nil)
        case .running: ("停止", "stop.fill")
        case .stopping: ("停止中", nil)
        }

        return HStack(spacing: 5) {
            if case .running(let paused) = phase {
                Button {
                    SessionController.shared.toggleCapturePause()
                } label: {
                    HStack(spacing: 5) {
                        actionIcon(paused ? "play.fill" : "pause.fill")
                            .frame(width: 12)
                        if paused {
                            Text("继续").transition(.opacity)
                        }
                    }
                }
                .buttonStyle(SessionButtonStyle(prominent: paused))
                .help(paused ? "继续当前会话采集" : "暂停采集并保留当前会话")
                .accessibilityLabel(paused ? "继续" : "暂停")
                .transition(.asymmetric(insertion: .opacity, removal: .identity))
            }

            Button {
                SessionController.shared.toggle()
            } label: {
                HStack(spacing: 5) {
                    if let symbol = presentation.symbol {
                        actionIcon(symbol).transition(.opacity)
                    }
                    Text(presentation.title)
                        .contentTransition(reduceMotion ? .identity : .opacity)
                }
            }
            .buttonStyle(SessionButtonStyle(prominent: phase == .idle))
            .disabled(phase == .stopping)
            .help(actionHelp(for: phase, shortcut: shortcut))
        }
        .animation(reduceMotion ? nil : PanelMotion.change, value: phase)
    }

    private func actionIcon(_ name: String) -> some View {
        Image(systemName: name)
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .accessibilityHidden(true)
    }

    private func actionHelp(for phase: ActionState, shortcut: String) -> String {
        switch phase {
        case .idle: "开始翻译（\(shortcut)）"
        case .starting: "取消启动（\(shortcut)）"
        case .running: "停止翻译（\(shortcut)）"
        case .stopping: ""
        }
    }
}

private struct SessionButtonStyle: ButtonStyle {
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        ActionLabel(configuration: configuration, prominent: prominent)
    }

    private struct ActionLabel: View {
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.isFocused) private var isFocused
        @Environment(\.displayScale) private var displayScale
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var isHovered = false

        let configuration: Configuration
        let prominent: Bool

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 9)
            let hovered = isEnabled && isHovered
            let pressed = isEnabled && configuration.isPressed
            let focused = isEnabled && isFocused
            let fill = prominent
                ? (hovered ? EchoPanelPalette.primaryHoverFill : EchoPanelPalette.primaryFill)
                : (hovered ? EchoPanelPalette.selectionFill : EchoPanelPalette.controlFill)
            let ink = prominent ? EchoPanelPalette.primaryInk : EchoPanelPalette.consoleTitle
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(ink)
                .padding(.horizontal, prominent ? 11 : 8)
                .frame(minWidth: 28)
                .frame(height: 28)
                .background(fill, in: shape)
                .opacity(isEnabled ? (pressed ? 0.88 : 1) : 0.56)
                .scaleEffect(!reduceMotion && pressed ? 0.985 : 1)
                .overlay {
                    shape.strokeBorder(ink.opacity(0.68), lineWidth: 1 / max(displayScale, 1))
                        .opacity(focused ? 1 : 0)
                        .animation(reduceMotion ? nil : PanelMotion.feedback, value: focused)
                        .allowsHitTesting(false)
                }
                .animation(reduceMotion ? nil : PanelMotion.feedback, value: hovered)
                .animation(reduceMotion ? nil : (pressed ? PanelMotion.press : PanelMotion.release), value: pressed)
                .contentShape(shape)
                .onHover { isHovered = $0 }
        }
    }
}

private struct MenuBarLiveMonitor: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var activeSources: [AudioSource] {
        guard state.isRunning, !state.isCapturePaused, !state.isStarting, !state.isStopping,
              !state.isOpeningSystemAudio else { return [] }
        return AudioSource.allCases.filter {
            state.isEnabled($0) && state.audioSourceIssues[$0] == nil && !state.audioSourcesRecovering.contains($0)
        }
    }

    private var textArrival: AnyTransition {
        reduceMotion ? .identity : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 3)),
            removal: .opacity
        )
    }

    var body: some View {
        let caption = state.captions.newestForPreview
        let translation = caption?.translation?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasTranslation = translation?.isEmpty == false
        let sources = activeSources
        let isListening = !sources.isEmpty
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.groupRadius)

        Group {
            if let caption {
                captionContent(caption, translation: hasTranslation ? translation : nil)
                    .transition(textArrival)
            } else {
                listeningPlaceholder(isListening: isListening)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .background {
            if isListening {
                LiveCaptionSpectrum(sources: sources)
                    .clipShape(shape)
                    .transition(.opacity)
            }
        }
        .background(EchoPanelPalette.transcript, in: shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("实时字幕")
        .animation(reduceMotion ? nil : PanelMotion.change, value: isListening)
        .animation(reduceMotion ? nil : PanelMotion.release, value: caption != nil)
        .animation(reduceMotion ? nil : PanelMotion.release, value: hasTranslation)
    }

    private func listeningPlaceholder(isListening: Bool) -> some View {
        let paused = state.isCapturePaused
        let title = paused ? "采集已暂停" : (isListening ? "正在聆听…" : "等待音频…")

        return HStack(spacing: 7) {
            Group {
                if isListening && !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 24)) { timeline in
                        let time = timeline.date.timeIntervalSinceReferenceDate
                        let phase = time.truncatingRemainder(dividingBy: 1.8) / 1.8
                        HStack(spacing: 2) {
                            ForEach(0..<4) { index in
                                let pulse = (1 + cos(2 * .pi * (phase - Double(index) * 0.16))) / 2
                                Capsule()
                                    .frame(width: 1.6, height: 3 + 7 * pulse * pulse)
                            }
                        }
                    }
                } else {
                    Image(systemName: paused ? "pause.circle" : "waveform")
                }
            }
            .frame(width: 15, height: 15)
            .accessibilityHidden(true)

            Text(title)
                .contentTransition(.opacity)
        }
        .font(.system(size: 12))
        .foregroundStyle(EchoPanelPalette.transcriptInk)
    }

    private func captionContent(_ caption: Caption, translation: String?) -> some View {
        let preset = SpeakerColorPreset
            .forDetectedSpeaker(caption.detectedSpeaker, fallback: state.speakerColor(for: caption.source))
        let hasTranslation = translation != nil

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(preset.badgeForeground)
                    .frame(width: 5, height: 5)
                    .accessibilityHidden(true)
                Text(caption.displaySpeakerName)
                    .lineLimit(1)

                Spacer(minLength: 6)

                Text(EchoFormatters.timeString(from: caption.startedAt))
                    .monospacedDigit()
                    .fixedSize()
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(EchoPanelPalette.transcriptInk)

            VStack(alignment: .leading, spacing: 3) {
                if let translation {
                    Text(translation)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(EchoPanelPalette.transcriptTitle)
                        .lineSpacing(2)
                        .lineLimit(2)
                        .transition(textArrival)
                }

                Text(caption.original)
                    .font(.system(size: hasTranslation ? 12 : 18, weight: hasTranslation ? .regular : .medium))
                    .foregroundStyle(hasTranslation ? EchoPanelPalette.transcriptInk : EchoPanelPalette.transcriptTitle)
                    .lineSpacing(2)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LiveCaptionSpectrum: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let sources: [AudioSource]

    var body: some View {
        let energy = reduceMotion ? 0.18 : audioEnergy
        TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion || energy == 0)) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let phase = time.truncatingRemainder(dividingBy: 4.8) / 4.8 * 2 * .pi

            Canvas { context, size in
                let count = 33
                let width = min(210, size.width * 0.57)
                let leading = size.width - width - 16
                let center = size.height * 0.62

                for index in 0..<count {
                    let position = Double(index) / Double(count - 1)
                    let envelope = 0.12 + 0.88 * sin(.pi * position)
                    let texture = 0.66 + 0.34 * cos(Double(index) * 1.42)
                    let drift = 0.70 + 0.21 * sin(phase - position * 9) + 0.09 * cos(phase * 2 + position * 13)
                    let height = 1.5 + min(54, size.height * 0.60) * envelope * texture * (0.055 + energy * drift)
                    let bar = CGRect(x: leading + width * position, y: center - height / 2, width: 2, height: height)
                    let opacity = (0.032 + energy * 0.175) * (0.18 + position * 0.82)
                    context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(EchoPanelPalette.transcriptInk.opacity(opacity)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var audioEnergy: Double {
        let microphone = sources.contains(.microphone) && !state.micGated ? state.micLevel : 0
        let system = sources.contains(.system) ? state.systemLevel : 0
        let normalized = (Double(max(microphone, system)) - 0.08) / 0.72
        return min(max(normalized, 0), 1)
    }
}

private struct MenuBarChannels: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isBothAuto: Bool {
        AudioSource.allCases.allSatisfy { state.languageSelection(for: $0).isAutomatic }
    }

    private var canSwapSourceLanguages: Bool {
        state.languageSelection(for: .microphone) != state.languageSelection(for: .system)
            || state.targetLanguageSelection(for: .microphone) != state.targetLanguageSelection(for: .system)
    }

    var body: some View {
        VStack(spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(AudioSource.allCases) { source in
                    SourceCardView(source: source)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .background(EchoPanelPalette.channel, in: .rect(cornerRadius: PanelMetrics.tileRadius))
                }
            }
            .fixedSize(horizontal: false, vertical: true)

            if state.liveLanguageScope == .bySource && (!isBothAuto || canSwapSourceLanguages) {
                HStack(spacing: 5) {
                    Spacer(minLength: 0)
                    if !isBothAuto {
                        Button("恢复自动") {
                            withAnimation(EchoTheme.spring(reduceMotion: reduceMotion)) {
                                state.resetSourceLanguageSelections()
                            }
                            SessionController.shared.applySettingsChange()
                        }
                        .buttonStyle(PanelFooterButtonStyle())
                        .help("两路均恢复为自动识别")
                    }

                    if canSwapSourceLanguages {
                        Button {
                            withAnimation(EchoTheme.spring(reduceMotion: reduceMotion)) {
                                state.swapLanguages()
                            }
                            SessionController.shared.applySettingsChange()
                        } label: {
                            Label("互换方向", systemImage: "arrow.left.arrow.right")
                        }
                        .buttonStyle(PanelFooterButtonStyle())
                        .help("互换两路翻译方向")
                    }
                }
            }
        }
    }
}

struct MenuBarInlineSettings: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let missingAPIKey: Bool
    let onSelectEngine: (TranslationEngineChoice) -> Void

    private var routeDeviceName: String? {
        let name = state.currentRoute.deviceName
        return name.isEmpty || name == "未知设备" ? nil : name
    }

    var body: some View {
        @Bindable var bindableState = state
        let historyAction = state.subtitleInteractive ? "退出字幕历史" : "浏览字幕历史"
        let layoutAction = state.isLayoutEditing ? "完成字幕条布局调整" : "调整字幕条位置、宽度或高度"
        let historyShortcut = HotkeyManager.shared.shortcut(for: .toggleSubtitleHistory).display
        let layoutShortcut = HotkeyManager.shared.shortcut(for: .adjustSubtitleLayout).display

        return VStack(spacing: 0) {
            settingRow("屏幕字幕", symbol: "captions.bubble") {
                HStack(spacing: 5) {
                    if state.displayMode == .subtitleBar {
                        HStack(spacing: 0) {
                            MicroIconToggle(
                                symbol: state.subtitlePinned ? "pin.fill" : "pin",
                                isOn: state.subtitlePinned,
                                help: state.subtitlePinned ? "取消固定后可拖动字幕条" : "固定位置并点击穿透",
                                accessibilityLabel: state.subtitlePinned ? "取消固定字幕条" : "固定字幕条"
                            ) {
                                OverlayController.shared.setSubtitlePinned(!state.subtitlePinned)
                            }

                            MicroIconToggle(
                                symbol: state.subtitleInteractive ? "lock.open.fill" : "scroll",
                                isOn: state.subtitleInteractive,
                                help: "\(historyAction)（\(historyShortcut)）",
                                accessibilityLabel: historyAction
                            ) {
                                OverlayController.shared.toggleInteractive()
                            }

                            MicroIconToggle(
                                symbol: state.isLayoutEditing ? "checkmark" : "arrow.up.left.and.arrow.down.right",
                                isOn: state.isLayoutEditing,
                                help: state.subtitlePinned ? "取消固定后可调整尺寸" : "\(layoutAction)（\(layoutShortcut)）",
                                accessibilityLabel: layoutAction
                            ) {
                                OverlayController.shared.toggleLayoutEditing()
                            }
                            .disabled(state.subtitlePinned)
                        }
                        .padding(2)
                        .background(EchoPanelPalette.controlFill, in: .rect(cornerRadius: 7))
                    }

                    InlineValueMenu("屏幕字幕", selection: state.displayMode.displayName) {
                        ForEach(DisplayMode.allCases) { mode in
                            Button {
                                if state.displayMode != mode { state.displayMode = mode }
                            } label: {
                                if state.displayMode == mode {
                                    Label(mode.displayName, systemImage: "checkmark")
                                } else {
                                    Text(mode.displayName)
                                }
                            }
                        }
                    }
                }
            }

            settingRow("翻译引擎", symbol: "cpu", hasSecondaryValue: missingAPIKey) {
                InlineValueMenu(
                    "翻译引擎",
                    selection: state.translationEngineChoice.displayName,
                    detail: missingAPIKey ? .below("未配置", tint: EchoPanelPalette.warning) : nil
                ) {
                    ForEach(TranslationEngineChoice.allCases) { choice in
                        Button {
                            onSelectEngine(choice)
                        } label: {
                            if state.translationEngineChoice == choice {
                                Label(choice.displayName, systemImage: "checkmark")
                            } else {
                                Text(choice.displayName)
                            }
                        }
                    }
                }
            }

            settingRow("音频输出", symbol: "headphones", hasSecondaryValue: routeDeviceName != nil) {
                InlineValueMenu(
                    "音频输出",
                    selection: state.routeMode.displayName,
                    detail: routeDeviceName.map { .below($0) }
                ) {
                    ForEach(RouteMode.allCases) { mode in
                        Button {
                            if state.routeMode != mode {
                                state.routeMode = mode
                                SessionController.shared.applyCaptureSettingsChange()
                            }
                        } label: {
                            if state.routeMode == mode {
                                Label(mode.displayName, systemImage: "checkmark")
                            } else {
                                Text(mode.displayName)
                            }
                        }
                    }
                }
                .help(routeDeviceName.map { "\($0)\n按听音方式调整回声抑制" } ?? "按听音方式调整回声抑制")
            }

            settingRow(
                "翻译时静音",
                symbol: "speaker.slash",
                note: (state.outputIsMuted && !state.muteSystemOutputWhileRunning) ? "已静音" : nil
            ) {
                Toggle("翻译时静音", isOn: $bindableState.muteSystemOutputWhileRunning)
                    .toggleStyle(EchoSwitchStyle.menuBar)
                    .fixedSize()
                    .padding(.trailing, 5)
                    .onChange(of: state.muteSystemOutputWhileRunning) { _, _ in
                        SessionController.shared.applyCaptureSettingsChange()
                    }
            }
            .help("翻译时静音，继续采集系统音频")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(EchoPanelPalette.module, in: .rect(cornerRadius: PanelMetrics.groupRadius))
        .animation(EchoTheme.gentleEase(reduceMotion: reduceMotion), value: state.displayMode)
    }

    private func settingRow<Trailing: View>(
        _ title: String,
        symbol: String,
        note: String? = nil,
        hasSecondaryValue: Bool = false,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(EchoPanelPalette.iconInk)
                .frame(width: 16)
                .accessibilityHidden(true)

            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(EchoPanelPalette.consoleTitle)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                if let note {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundStyle(EchoPanelPalette.consoleInk)
                        .lineLimit(1)
                }
            }

            trailing()
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 2)
        .frame(minHeight: hasSecondaryValue ? 44 : 38)
    }
}

struct MenuBarBluetoothWarningBanner: View {
    @Environment(AppState.self) private var state
    @State private var builtInUID: String?

    var body: some View {
        PanelNotice(
            symbol: "exclamationmark.triangle",
            tint: EchoPanelPalette.warning,
            message: "蓝牙麦克风处于通话模式，音质会降低。",
            actionTitle: builtInUID == nil ? nil : "切到内置",
            action: builtInUID.map { uid in
                {
                    state.micDeviceUID = uid
                    SessionController.shared.applyCaptureSettingsChange()
                }
            }
        )
        .onAppear {
            builtInUID = MicCapture.builtInInputDeviceUID()
        }
    }
}

struct MenuBarStatusBanner: View {
    let message: String
    let onDismiss: () -> Void

    var body: some View {
        PanelNotice(
            symbol: "info.circle",
            tint: .secondary,
            message: message,
            onDismiss: onDismiss
        )
    }
}
