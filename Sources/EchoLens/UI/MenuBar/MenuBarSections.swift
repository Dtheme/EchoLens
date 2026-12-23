import SwiftUI

enum MenuBarSessionStatus {
    case idle, starting, openingSystemAudio, running, paused, interrupted, recovering, noInput, stopping

    @MainActor
    init(_ state: AppState) {
        if state.isStopping { self = .stopping }
        else if state.isOpeningSystemAudio { self = .openingSystemAudio }
        else if state.isStarting { self = .starting }
        else if !state.isRunning { self = state.micEnabled || state.systemEnabled ? .idle : .noInput }
        else if state.isCapturePaused { self = .paused }
        else {
            let enabled = AudioSource.allCases.filter { state.isEnabled($0) }
            if enabled.isEmpty {
                self = .noInput
            } else if enabled.contains(where: {
                state.audioSourceIssues[$0] == nil && !state.audioSourcesRecovering.contains($0)
            }) {
                self = .running
            } else {
                self = enabled.contains { state.audioSourcesRecovering.contains($0) } ? .recovering : .interrupted
            }
        }
    }

    var title: String {
        switch self {
        case .idle: L10n.tr("待机")
        case .starting: L10n.tr("启动中…")
        case .openingSystemAudio: L10n.tr("启动音频中…")
        case .running: L10n.tr("翻译中")
        case .paused: L10n.tr("已暂停")
        case .interrupted: L10n.tr("音频中断")
        case .recovering: L10n.tr("恢复音频中…")
        case .noInput: L10n.tr("未启用音频")
        case .stopping: L10n.tr("停止中…")
        }
    }

    var isBusy: Bool {
        self == .starting || self == .openingSystemAudio || self == .stopping || self == .recovering
    }
}

struct MenuBarStatusIndicator: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let status = MenuBarSessionStatus(state)
        let isTranslating = status == .running
        let ink = isTranslating ? EchoPanelPalette.liveDot :
            (status == .idle || status.isBusy ? EchoPanelPalette.consoleInk : EchoPanelPalette.warning)

        HStack(spacing: 6) {
            ZStack {
                if status.isBusy {
                    if reduceMotion {
                        Image(systemName: "hourglass")
                            .font(.system(size: 9, weight: .medium))
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                } else {
                    Circle().fill(ink).frame(width: 6, height: 6)
                }
            }
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)

            Text(status.title)
                .contentTransition(reduceMotion ? .identity : .opacity)

            if isTranslating, let startedAt = TranscriptLog.shared.current?.startedAt {
                TimelineView(.periodic(from: startedAt, by: 1)) { timeline in
                    let elapsed = Self.elapsedString(from: startedAt, to: timeline.date)
                    Text(elapsed)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                        .fixedSize()
                }
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(ink)
        .lineLimit(1)
        .frame(height: 24)
        .animation(reduceMotion ? nil : PanelMotion.change, value: status)
        .accessibilityElement(children: .combine)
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
                    Text(L10n.tr("实时翻译"))
                        .font(.system(size: 17, weight: .semibold))
                        .tracking(-0.3)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .foregroundStyle(EchoPanelPalette.consoleTitle)
                        .accessibilityAddTraits(.isHeader)

                    Spacer(minLength: 8)

                    actionControls.fixedSize()
                }
                .padding(.horizontal, 1)

                MenuBarChannels()
            }
            .padding(14)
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
        let needsAudio = phase == .idle && !state.micEnabled && !state.systemEnabled
        let shortcut = HotkeyManager.shared.shortcut(for: .startStopTranslation).display
        let presentation: (title: String, symbol: String?) = switch phase {
        case .idle: (L10n.tr("开始翻译"), "play.fill")
        case .starting: (L10n.tr("取消启动"), nil)
        case .running: (L10n.tr("停止"), "stop.fill")
        case .stopping: (L10n.tr("停止中"), nil)
        }

        return HStack(spacing: 5) {
            if case .running(let paused) = phase {
                Button {
                    SessionController.shared.toggleCapturePause()
                } label: {
                    HStack(spacing: 5) {
                        actionIcon(paused ? "play.fill" : "pause.fill")
                            .frame(width: 12)
                        Text(paused ? L10n.tr("继续") : L10n.tr("暂停"))
                    }
                }
                .buttonStyle(SessionButtonStyle(prominent: paused))
                .help(paused ? L10n.tr("继续当前会话采集") : L10n.tr("暂停采集并保留当前会话"))
                .accessibilityLabel(paused ? L10n.tr("继续") : L10n.tr("暂停"))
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
            .disabled(phase == .stopping || needsAudio)
            .help(needsAudio ? L10n.tr("请先启用麦克风或系统音频") : actionHelp(for: phase, shortcut: shortcut))
            .accessibilityHint(needsAudio ? L10n.tr("请先启用麦克风或系统音频") : "")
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
        case .idle: L10n.tr("开始翻译（%@）", shortcut)
        case .starting: L10n.tr("取消启动（%@）", shortcut)
        case .running: L10n.tr("停止翻译（%@）", shortcut)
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
                .padding(.horizontal, 11)
                .frame(minWidth: 28)
                .frame(height: 30)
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
        let status = MenuBarSessionStatus(state)
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.groupRadius)

        Group {
            if let caption {
                captionContent(caption, translation: hasTranslation ? translation : nil)
                    .transition(textArrival)
            } else {
                listeningPlaceholder(status)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(EchoPanelPalette.transcript, in: shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("实时字幕"))
        .animation(reduceMotion ? nil : PanelMotion.change, value: status)
        .animation(reduceMotion ? nil : PanelMotion.release, value: caption != nil)
        .animation(reduceMotion ? nil : PanelMotion.release, value: hasTranslation)
    }

    private func listeningPlaceholder(_ status: MenuBarSessionStatus) -> some View {
        let title = status == .running ? L10n.tr("正在聆听…") : status.title

        return HStack(spacing: 7) {
            Image(systemName: status == .paused ? "pause.circle" : "waveform")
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
            HStack(alignment: .top, spacing: 14) {
                SourceCardView(source: .microphone)
                Rectangle()
                    .fill(EchoPanelPalette.hairline)
                    .frame(width: 1)
                    .padding(.vertical, 3)
                    .accessibilityHidden(true)
                SourceCardView(source: .system)
            }
            .fixedSize(horizontal: false, vertical: true)

            if state.liveLanguageScope == .bySource && (!isBothAuto || canSwapSourceLanguages) {
                HStack(spacing: 5) {
                    Spacer(minLength: 0)
                    if !isBothAuto {
                        Button(L10n.tr("恢复自动")) {
                            withAnimation(EchoTheme.spring(reduceMotion: reduceMotion)) {
                                state.resetSourceLanguageSelections()
                            }
                            SessionController.shared.applySettingsChange()
                        }
                        .buttonStyle(PanelFooterButtonStyle())
                        .help(L10n.tr("两路均恢复为自动识别"))
                    }

                    if canSwapSourceLanguages {
                        Button {
                            withAnimation(EchoTheme.spring(reduceMotion: reduceMotion)) {
                                state.swapLanguages()
                            }
                            SessionController.shared.applySettingsChange()
                        } label: {
                            Label(L10n.tr("互换方向"), systemImage: "arrow.left.arrow.right")
                        }
                        .buttonStyle(PanelFooterButtonStyle())
                        .help(L10n.tr("互换两路翻译方向"))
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
        guard state.currentRoute != .unknown else { return nil }
        let name = state.currentRoute.deviceName
        return name.isEmpty || name == L10n.tr("未知设备") ? nil : name
    }

    var body: some View {
        @Bindable var bindableState = state
        let historyAction = state.subtitleInteractive ? L10n.tr("退出字幕历史") : L10n.tr("浏览字幕历史")
        let layoutAction = state.isLayoutEditing ? L10n.tr("完成字幕条布局调整") : L10n.tr("调整字幕条位置、宽度或高度")
        let historyShortcut = HotkeyManager.shared.shortcut(for: .toggleSubtitleHistory).display
        let layoutShortcut = HotkeyManager.shared.shortcut(for: .adjustSubtitleLayout).display

        return VStack(spacing: 0) {
            settingRow(L10n.tr("屏幕字幕"), symbol: "captions.bubble") {
                HStack(spacing: 5) {
                    if state.displayMode == .subtitleBar {
                        HStack(spacing: 0) {
                            MicroIconToggle(
                                symbol: state.subtitlePinned ? "pin.fill" : "pin",
                                isOn: state.subtitlePinned,
                                help: state.subtitlePinned ? L10n.tr("取消固定后可拖动字幕条") : L10n.tr("固定位置并保持字幕显示"),
                                accessibilityLabel: state.subtitlePinned ? L10n.tr("取消固定字幕条") : L10n.tr("固定字幕条")
                            ) {
                                OverlayController.shared.setSubtitlePinned(!state.subtitlePinned)
                            }

                            MicroIconToggle(
                                symbol: state.subtitleInteractive ? "lock.open.fill" : "scroll",
                                isOn: state.subtitleInteractive,
                                help: L10n.tr("%@（%@）", historyAction, historyShortcut),
                                accessibilityLabel: historyAction
                            ) {
                                OverlayController.shared.toggleInteractive()
                            }

                            MicroIconToggle(
                                symbol: state.isLayoutEditing ? "checkmark" : "arrow.up.left.and.arrow.down.right",
                                isOn: state.isLayoutEditing,
                                help: state.subtitlePinned ? L10n.tr("取消固定后可调整尺寸") : L10n.tr("%@（%@）", layoutAction, layoutShortcut),
                                accessibilityLabel: layoutAction
                            ) {
                                OverlayController.shared.toggleLayoutEditing()
                            }
                            .disabled(state.subtitlePinned)
                        }
                        .padding(.trailing, 5)
                        .overlay(alignment: .trailing) {
                            Rectangle().fill(EchoPanelPalette.hairline).frame(width: 1, height: 14)
                        }
                    }

                    InlineValueMenu(L10n.tr("屏幕字幕"), selection: state.displayMode.displayName) {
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

            settingRow(L10n.tr("翻译引擎"), symbol: "cpu", hasSecondaryValue: missingAPIKey) {
                InlineValueMenu(
                    L10n.tr("翻译引擎"),
                    selection: state.translationEngineChoice.displayName,
                    detail: missingAPIKey ? .below(L10n.tr("未配置"), tint: EchoPanelPalette.warning) : nil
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

            settingRow(L10n.tr("音频输出"), symbol: "headphones", hasSecondaryValue: routeDeviceName != nil) {
                InlineValueMenu(
                    L10n.tr("音频输出"),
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
                .help(routeDeviceName.map { L10n.tr("%@\n按听音方式调整回声抑制", $0) } ?? L10n.tr("按听音方式调整回声抑制"))
            }

            settingRow(
                L10n.tr("翻译时静音"),
                symbol: "speaker.slash",
                note: (state.outputIsMuted && !state.muteSystemOutputWhileRunning) ? L10n.tr("已静音") : nil
            ) {
                Toggle(L10n.tr("翻译时静音"), isOn: $bindableState.muteSystemOutputWhileRunning)
                    .toggleStyle(EchoSwitchStyle.menuBar)
                    .fixedSize()
                    .padding(.trailing, 5)
                    .onChange(of: state.muteSystemOutputWhileRunning) { _, _ in
                        SessionController.shared.applyCaptureSettingsChange()
                    }
            }
            .help(L10n.tr("翻译时静音，继续采集系统音频"))
        }
        .padding(.horizontal, 6)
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
                    .font(.system(size: 13, weight: .medium))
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
        .frame(minHeight: hasSecondaryValue ? 44 : 35)
    }
}

struct MenuBarBluetoothWarningBanner: View {
    @Environment(AppState.self) private var state
    @State private var builtInUID: String?

    var body: some View {
        PanelNotice(
            symbol: "exclamationmark.triangle",
            tint: EchoPanelPalette.warning,
            message: L10n.tr("蓝牙麦克风处于通话模式，音质会降低。"),
            actionTitle: builtInUID == nil ? nil : L10n.tr("切到内置"),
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
