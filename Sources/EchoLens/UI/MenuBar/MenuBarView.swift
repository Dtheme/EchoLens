import AppKit
import SwiftUI

/// The status-bar icon itself. Renders as a template image so macOS adapts contrast cleanly.
struct MenuBarLabel: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Binding var settingsSection: SettingsSection

    private var statusLabel: String {
        if state.isStopping { return "EchoLens 正在停止" }
        if state.isStarting { return "EchoLens 正在启动" }
        if state.isCapturePaused { return "EchoLens 采集已暂停" }
        return state.isRunning ? "EchoLens 正在实时翻译" : "EchoLens 已停止"
    }

    var body: some View {
        let isActive = state.isStarting || (state.isRunning && !state.isCapturePaused) || state.isStopping
        Image(nsImage: isActive ? EchoBubbleIcon.filled : EchoBubbleIcon.outlined)
            .renderingMode(.template)
            .accessibilityLabel(statusLabel)
            .onAppear {
                let openSettingsHandler: (SettingsSection) -> Void = { section in
                    settingsSection = section
                    showWorkspaceWindow(WindowID.settings, with: openWindow)
                }
                QuickTranslationController.shared.openSettings = openSettingsHandler
                RegionCaptureController.shared.openSettings = openSettingsHandler
                HotkeyManager.shared.onDocumentTranslation = {
                    showWorkspaceWindow(WindowID.documentTranslation, with: openWindow)
                }
                HotkeyManager.shared.onTranslationHistory = {
                    showWorkspaceWindow(WindowID.history, with: openWindow)
                }
            }
    }
}

/// Content of the menu bar popover (MenuBarExtra .window style).
struct MenuBarView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var settingsSection: SettingsSection

    @State private var bodyHeight: CGFloat = 300
    @State private var pinnedHeight: CGFloat = 190
    @State private var maximumHeight = PanelMetrics.maximumHeight
    @State private var missingAPIKey = false

    private var diagnostics: PipelineDiagnostics { PipelineDiagnostics.shared }

    private var audioIssueSources: [AudioSource] {
        AudioSource.allCases.filter { source in
            guard let issue = state.audioSourceIssues[source] else { return false }
            return issue != state.statusMessage
        }
    }

    private var hasNotices: Bool {
        state.statusMessage != nil
            || !audioIssueSources.isEmpty
            || state.isOpeningSystemAudio
            || diagnostics.tapSilentWarning != nil
            || state.inputIsBluetoothHFP
    }

    private var isTranslating: Bool {
        state.isRunning && !state.isCapturePaused && !state.isStarting && !state.isStopping && !state.isOpeningSystemAudio
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                headerSection

                MenuBarSessionControl()
                    .padding(.horizontal, PanelMetrics.outerPadding)
            }
            .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                pinnedHeight = height
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if hasNotices {
                        noticesStack
                            .transition(reduceMotion ? .identity : .asymmetric(
                                insertion: .opacity.combined(with: .offset(y: 2)),
                                removal: .opacity
                            ))
                    }

                    MenuBarInlineSettings(
                        missingAPIKey: missingAPIKey,
                        onSelectEngine: selectTranslationEngine
                    )

                    toolsSection

                    RecentCaptionsCard()
                }
                .animation(
                    reduceMotion ? nil : .easeOut(duration: hasNotices ? 0.18 : 0.14),
                    value: hasNotices
                )
                .padding(.horizontal, PanelMetrics.outerPadding)
                .padding(.vertical, 12)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    if height > 0 { bodyHeight = height }
                }
            }
            .scrollIndicators(.automatic)
            .frame(height: min(bodyHeight, max(64, maximumHeight - pinnedHeight - PanelMetrics.footerHeight)))

            footerSection
                .padding(.horizontal, PanelMetrics.outerPadding)
                .frame(height: PanelMetrics.footerHeight)
        }
        .frame(width: EchoTheme.popoverWidth)
        .background {
            MenuBarMaterial(isTranslating: isTranslating)
        }
        .background {
            MenuBarOutline(isTranslating: isTranslating)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .onAppear {
            let location = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(location) } ?? NSScreen.screens.first
            if let screen { maximumHeight = min(PanelMetrics.maximumHeight, screen.visibleFrame.height - 32) }
            refreshAPIKeyStatus()
        }
        .onChange(of: state.translationEngine) { _, _ in refreshAPIKeyStatus() }
        .onChange(of: state.cloudConfig(for: state.translationEngine).baseURL) { _, _ in refreshAPIKeyStatus() }
        .onChange(of: state.apiKeyRevision) { _, _ in refreshAPIKeyStatus() }
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
    }

    private var headerSection: some View {
        HStack {
            HStack(spacing: 8) {
                Image(nsImage: EchoBubbleIcon.popoverHeader)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 36, height: 18)
                    .accessibilityHidden(true)

                Text("EchoLens")
                    .font(.custom("AvenirNext-DemiBold", size: 17, relativeTo: .headline))
                    .tracking(-0.25)
                    .foregroundStyle(EchoPanelPalette.consoleTitle)
                    .accessibilityAddTraits(.isHeader)
            }

            Spacer()

            MenuBarStatusIndicator()
        }
        .padding(.horizontal, PanelMetrics.outerPadding + 5)
        .frame(height: 52)
    }

    private func refreshAPIKeyStatus() {
        let engine = state.translationEngine
        let baseURL = state.cloudConfig(for: engine).baseURL
        missingAPIKey = engine.isCloud && KeychainStore.apiKey(for: engine, baseURL: baseURL)?.isEmpty != false
    }

    // MARK: - Notices

    private var noticesStack: some View {
        let animation = reduceMotion ? nil : PanelMotion.change
        return VStack(spacing: 8) {
            if let message = state.statusMessage {
                MenuBarStatusBanner(message: message) {
                    state.statusMessage = nil
                }
            }

            ForEach(audioIssueSources) { source in
                if let issue = state.audioSourceIssues[source] {
                    let canRetry = state.isRunning && !state.isCapturePaused && !state.audioSourcesRecovering.contains(source)
                    PanelNotice(
                        symbol: "exclamationmark.triangle",
                        tint: EchoPanelPalette.warning,
                        message: issue,
                        actionTitle: canRetry ? "重试" : nil,
                        action: { SessionController.shared.retryAudioSource(source) }
                    )
                }
            }

            if state.isOpeningSystemAudio {
                PanelNotice(
                    symbol: "exclamationmark.triangle",
                    tint: EchoPanelPalette.warning,
                    message: "请在 macOS 提示中允许录制系统音频。",
                    actionTitle: "检查权限",
                    action: { Permissions.openPrivacySettings("Privacy_AudioCapture") }
                )
            } else if let warning = diagnostics.tapSilentWarning {
                PanelNotice(
                    symbol: "exclamationmark.triangle",
                    tint: EchoPanelPalette.warning,
                    message: warning,
                    actionTitle: "检查权限",
                    action: { Permissions.openPrivacySettings("Privacy_AudioCapture") }
                )
            }

            if state.inputIsBluetoothHFP {
                MenuBarBluetoothWarningBanner()
            }
        }
        .animation(animation, value: state.statusMessage != nil)
        .animation(animation, value: audioIssueSources)
        .animation(animation, value: state.isOpeningSystemAudio)
        .animation(animation, value: diagnostics.tapSilentWarning != nil)
        .animation(animation, value: state.inputIsBluetoothHFP)
    }

    private func selectTranslationEngine(_ choice: TranslationEngineChoice) {
        let previous = state.translationEngine
        if state.chooseTranslationEngine(choice) {
            if state.translationEngine != previous {
                SessionController.shared.applyTranslationSettingsChange()
            }
        } else {
            settingsSection = .translation
            showWorkspaceWindow(WindowID.settings, with: openWindow)
        }
    }

    // MARK: - Tools & Footer

    private var toolsSection: some View {
        let hotkeys = HotkeyManager.shared
        let quickShortcut = hotkeys.quickTranslationEnabled
            ? hotkeys.shortcut(for: .quickTranslation).display
            : nil
        let regionShortcut = hotkeys.shortcut(for: .regionQuickTranslation).display
        let documentShortcut = hotkeys.shortcut(for: .documentTranslation).display
        let historyShortcut = hotkeys.shortcut(for: .translationHistory).display

        return Grid(horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow {
                MenuBarToolButton(
                    symbol: "character.textbox",
                    title: "Echo 快译",
                    shortcut: quickShortcut,
                    onCustomizeShortcut: openShortcutSettings
                ) {
                    dismissMenuBarPopover()
                    QuickTranslationController.shared.show()
                }

                MenuBarToolButton(
                    symbol: "viewfinder",
                    title: "截屏翻译",
                    shortcut: regionShortcut,
                    onCustomizeShortcut: openShortcutSettings
                ) {
                    dismissMenuBarPopover()
                    RegionCaptureController.shared.startCapture()
                }
            }

            GridRow {
                MenuBarToolButton(
                    symbol: "doc.text",
                    title: "文档翻译",
                    shortcut: documentShortcut,
                    onCustomizeShortcut: openShortcutSettings
                ) {
                    dismissMenuBarPopover()
                    showWorkspaceWindow(WindowID.documentTranslation, with: openWindow)
                }

                MenuBarToolButton(
                    symbol: "clock.arrow.circlepath",
                    title: "翻译记录",
                    shortcut: historyShortcut,
                    onCustomizeShortcut: openShortcutSettings
                ) {
                    dismissMenuBarPopover()
                    showWorkspaceWindow(WindowID.history, with: openWindow)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(EchoPanelPalette.module, in: .rect(cornerRadius: PanelMetrics.groupRadius))
    }

    private var footerSection: some View {
        HStack {
            Button {
                dismissMenuBarPopover()
                showWorkspaceWindow(WindowID.settings, with: openWindow)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11.5))
                        .accessibilityHidden(true)
                    Text("设置")
                    PanelShortcut(value: "⌘,")
                }
            }
            .buttonStyle(PanelFooterButtonStyle())
            .keyboardShortcut(",", modifiers: .command)
            .help("设置（⌘,）")
            .accessibilityLabel("设置")

            Spacer()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                HStack(spacing: 6) {
                    Text("退出")
                    PanelShortcut(value: "⌘Q")
                }
            }
            .buttonStyle(PanelFooterButtonStyle())
            .keyboardShortcut("q", modifiers: .command)
            .help("退出 EchoLens（⌘Q）")
        }
    }

    private func openShortcutSettings() {
        dismissMenuBarPopover()
        settingsSection = .general
        showWorkspaceWindow(WindowID.settings, with: openWindow)
    }

    private func dismissMenuBarPopover() {
        for window in NSApplication.shared.windows where window.isVisible
            && !WindowID.isWorkspaceWindow(window)
            && (window.className.localizedCaseInsensitiveContains("MenuBarExtra")
                || window.className.localizedCaseInsensitiveContains("StatusBarPopup")) {
            window.orderOut(nil)
        }
    }
}

private struct MenuBarToolButton: View {
    let symbol: String
    let title: String
    let shortcut: String?
    let onCustomizeShortcut: () -> Void
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(EchoPanelPalette.iconInk)
                    .frame(width: 22, height: 23)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(EchoPanelPalette.consoleTitle)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 0)

                if let shortcut {
                    PanelShortcut(value: shortcut)
                }
            }
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        }
        .buttonStyle(PanelControlButtonStyle(cornerRadius: 8))
        .contextMenu {
            Button("自定义快捷键…", action: onCustomizeShortcut)
        }
        .accessibilityLabel(shortcut.map { "\(title)，快捷键 \($0)" } ?? title)
    }
}

@MainActor
func showWorkspaceWindow(_ id: String, with openWindow: OpenWindowAction) {
    if NSApp.activationPolicy() != .regular {
        NSApp.setActivationPolicy(.regular)
    }
    openWindow(id: id)
    NSApp.activate()
}
