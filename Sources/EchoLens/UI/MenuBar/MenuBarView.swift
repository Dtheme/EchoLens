import AppKit
import SwiftUI

/// The status-bar icon itself. Renders as a template image so macOS adapts contrast cleanly.
struct MenuBarLabel: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Binding var settingsSection: SettingsSection

    var body: some View {
        let status = MenuBarSessionStatus(state)
        let isActive = status.isBusy || status == .running
        Image(nsImage: isActive ? EchoBubbleIcon.filled : EchoBubbleIcon.outlined)
            .renderingMode(.template)
            .accessibilityLabel("EchoLens " + status.title)
            .onChange(of: state.pendingPluginImports, initial: true) { _, files in
                guard !files.isEmpty else { return }
                settingsSection = .plugins
                showWorkspaceWindow(WindowID.settings, with: openWindow)
            }
            .onAppear {
                let openSettingsHandler: (SettingsSection) -> Void = { section in
                    settingsSection = section
                    showWorkspaceWindow(WindowID.settings, with: openWindow)
                }
                QuickTranslationController.shared.openSettings = openSettingsHandler
                QuickTranslationController.shared.openWorkspace = { id in
                    showWorkspaceWindow(id, with: openWindow)
                }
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
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var settingsSection: SettingsSection

    @State private var bodyHeight: CGFloat = 300
    @State private var pinnedHeight: CGFloat = 190
    @State private var maximumHeight = PanelMetrics.maximumHeight
    @State private var missingAPIKey = false

    private var diagnostics: PipelineDiagnostics { PipelineDiagnostics.shared }

    private var audioIssueSources: [AudioSource] {
        AudioSource.allCases.filter { state.audioSourceIssues[$0] != nil }
    }

    private var hasNotices: Bool {
        state.statusMessage != nil
            || !audioIssueSources.isEmpty
            || state.isOpeningSystemAudio
            || diagnostics.tapSilentWarning != nil
            || state.inputIsBluetoothHFP
    }

    private var isTranslating: Bool {
        MenuBarSessionStatus(state) == .running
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
                VStack(alignment: .leading, spacing: 8) {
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

                    PanelHairline(leadingInset: 6, trailingInset: 6)
                    toolsSection

                    RecentCaptionsCard()
                }
                .animation(
                    reduceMotion ? nil : .easeOut(duration: hasNotices ? 0.18 : 0.14),
                    value: hasNotices
                )
                .padding(.horizontal, PanelMetrics.outerPadding)
                .padding(.vertical, 8)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    if height > 0 { bodyHeight = height }
                }
            }
            .scrollIndicators(.automatic)
            .frame(height: min(bodyHeight, max(64, maximumHeight - pinnedHeight - PanelMetrics.footerHeight)))

            footerSection
                .padding(.horizontal, PanelMetrics.outerPadding)
                .frame(height: PanelMetrics.footerHeight)
                .overlay(alignment: .top) { PanelHairline(leadingInset: 20, trailingInset: 20) }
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
            SessionController.shared.refreshMicrophoneAccess()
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
        .padding(.horizontal, PanelMetrics.outerPadding + 7)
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
            if let message = state.statusMessage, !state.audioSourceIssues.values.contains(where: { $0.message == message }) {
                MenuBarStatusBanner(message: message) {
                    state.statusMessage = nil
                }
            }

            ForEach(audioIssueSources) { source in
                if let issue = state.audioSourceIssues[source] {
                    let canRetry = state.isRunning && !state.isCapturePaused && !state.audioSourcesRecovering.contains(source)
                        && (source == .system || Permissions.microphoneStatus == .authorized)
                    let pane = canRetry && source == .system ? nil : issue.privacyPane
                    PanelNotice(
                        symbol: "exclamationmark.triangle",
                        tint: EchoPanelPalette.warning,
                        message: issue.message,
                        actionTitle: pane != nil ? L10n.tr("检查权限") : (canRetry ? L10n.tr("重试") : nil),
                        action: {
                            if let pane { Permissions.openPrivacySettings(pane) }
                            else { SessionController.shared.retryAudioSource(source) }
                        },
                        onDismiss: state.isRunning || state.isStarting ? nil : {
                            state.audioSourceIssues[source] = nil
                            if state.statusMessage == issue.message { state.statusMessage = nil }
                        }
                    )
                }
            }

            if state.isOpeningSystemAudio {
                PanelNotice(
                    symbol: "exclamationmark.triangle",
                    tint: EchoPanelPalette.warning,
                    message: L10n.tr("正在启动系统音频，首次使用时请允许录音。"),
                    actionTitle: L10n.tr("检查权限"),
                    action: { Permissions.openPrivacySettings(.systemAudio) }
                )
            } else if let warning = diagnostics.tapSilentWarning {
                PanelNotice(
                    symbol: "exclamationmark.triangle",
                    tint: EchoPanelPalette.warning,
                    message: warning,
                    actionTitle: L10n.tr("检查权限"),
                    action: { Permissions.openPrivacySettings(.systemAudio) }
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
            openWorkspace(WindowID.settings)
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

        return Grid(horizontalSpacing: 16, verticalSpacing: 0) {
            GridRow {
                MenuBarToolButton(
                    symbol: "character.textbox",
                    title: L10n.tr("Echo 快译"),
                    shortcut: quickShortcut,
                    onCustomizeShortcut: openShortcutSettings
                ) {
                    dismiss()
                    QuickTranslationController.shared.show()
                }

                MenuBarToolButton(
                    symbol: "viewfinder",
                    title: L10n.tr("截屏翻译"),
                    shortcut: regionShortcut,
                    onCustomizeShortcut: openShortcutSettings
                ) {
                    dismiss()
                    RegionCaptureController.shared.startCapture()
                }
            }

            GridRow {
                MenuBarToolButton(
                    symbol: "doc.text",
                    title: L10n.tr("文档翻译"),
                    shortcut: documentShortcut,
                    onCustomizeShortcut: openShortcutSettings
                ) {
                    openWorkspace(WindowID.documentTranslation)
                }

                MenuBarToolButton(
                    symbol: "clock.arrow.circlepath",
                    title: L10n.tr("翻译记录"),
                    shortcut: historyShortcut,
                    onCustomizeShortcut: openShortcutSettings
                ) {
                    openWorkspace(WindowID.history)
                }
            }
        }
        .padding(.horizontal, 3)
    }

    private var footerSection: some View {
        HStack {
            Button {
                openWorkspace(WindowID.settings)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11.5))
                        .accessibilityHidden(true)
                    Text(L10n.tr("设置"))
                    PanelShortcut(value: "⌘,")
                }
            }
            .buttonStyle(PanelFooterButtonStyle())
            .keyboardShortcut(",", modifiers: .command)
            .help(L10n.tr("设置（⌘,）"))
            .accessibilityLabel(L10n.tr("设置"))

            Spacer()

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                HStack(spacing: 6) {
                    PanelShortcut(value: "⌘Q")
                    Text(L10n.tr("退出"))
                }
            }
            .buttonStyle(PanelFooterButtonStyle())
            .keyboardShortcut("q", modifiers: .command)
            .help(L10n.tr("退出 EchoLens（⌘Q）"))
        }
    }

    private func openWorkspace(_ id: String) {
        dismiss()
        showWorkspaceWindow(id, with: openWindow)
    }

    private func openShortcutSettings() {
        settingsSection = .shortcuts
        openWorkspace(WindowID.settings)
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
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(EchoPanelPalette.iconInk)
                    .frame(width: 16, height: 23)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(EchoPanelPalette.consoleTitle)
                    .lineLimit(2)
                    .minimumScaleFactor(0.9)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                if let shortcut {
                    PanelShortcut(value: shortcut)
                }
            }
            .padding(.horizontal, 5)
            .frame(maxWidth: .infinity, minHeight: 35, alignment: .leading)
        }
        .buttonStyle(PanelControlButtonStyle(cornerRadius: 8))
        .contextMenu {
            Button(L10n.tr("自定义快捷键…"), action: onCustomizeShortcut)
        }
        .accessibilityLabel(shortcut.map { L10n.tr("%@，快捷键 %@", title, $0) } ?? title)
    }
}

@MainActor
@discardableResult
func dismissMenuBarPopover() -> Bool {
    var dismissed = false
    for window in NSApp.windows where window.isVisible
        && !WindowID.isWorkspaceWindow(window)
        && (window.className.localizedCaseInsensitiveContains("MenuBarExtra")
            || window.className.localizedCaseInsensitiveContains("StatusBarPopup")) {
        window.orderOut(nil)
        dismissed = true
    }
    return dismissed
}
