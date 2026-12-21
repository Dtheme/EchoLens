import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

struct AudioSettingsTab: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

    @State private var devices: [(uid: String, name: String)] = []
    @State private var builtInMicUID: String?
    @State private var audioApps: [(bundleID: String, name: String)] = []
    @State private var chosenAudioApp: (bundleID: String, name: String)?
    @State private var appSelectionError: String?
    @State private var isChoosingApp = false
    @State private var micStatus = Permissions.microphoneStatus
    @State private var requestingMicrophone = false
    @State private var screenCaptureGranted = Permissions.screenCaptureGranted
    @State private var showDiagnostics = false
    @State private var copiedDiagnostics = false
    @State private var resetCopyTask: Task<Void, Never>?

    private var canChangeCaptureScope: Bool {
        !state.isStarting && !state.isStopping && !state.isCheckingAudio
    }

    var body: some View {
        @Bindable var bindableState = state

        SettingsPane {
            SettingsGroup {
                audioSourceToggle(.microphone, selection: $bindableState.micEnabled)

                LabeledContent(L10n.tr("输入设备")) {
                    HStack(spacing: 8) {
                        EchoMenuPicker(
                            L10n.tr("输入设备"),
                            selection: $bindableState.micDeviceUID,
                            options: inputOptions,
                            optionTitle: inputDeviceName
                        )
                        .help(inputDeviceName(state.micDeviceUID))
                        .onChange(of: state.micDeviceUID) { _, _ in
                            SessionController.shared.applyCaptureSettingsChange(for: .microphone)
                        }

                        Button {
                            reloadDevices()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .help(L10n.tr("刷新输入设备"))
                        .accessibilityLabel(L10n.tr("刷新输入设备"))
                        .fixedSize()
                    }
                }

                if state.inputIsBluetoothHFP {
                    HStack(spacing: 12) {
                        Label {
                            Text(L10n.tr("耳机麦克风处于通话模式，音质受限。"))
                        } icon: {
                            Image(systemName: "exclamationmark.triangle")
                                .foregroundStyle(.orange)
                        }
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 4)

                        if let builtInUID = builtInMicUID {
                            Button(L10n.tr("使用内置麦克风")) {
                                state.micDeviceUID = builtInUID
                                SessionController.shared.applyCaptureSettingsChange(for: .microphone)
                            }
                            .controlSize(.small)
                            .fixedSize()
                        }
                    }
                }

                audioSourceStatus(.microphone)
            }

            SettingsGroup {
                audioSourceToggle(.system, selection: $bindableState.systemEnabled)

                LabeledContent(L10n.tr("采集范围")) {
                    captureScopeControls
                }

                if let appSelectionError {
                    Text(appSelectionError)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                audioSourceStatus(.system)
                if state.isRunning {
                    Button(state.isCapturePaused ? L10n.tr("继续采集") : L10n.tr("暂停采集")) {
                        SessionController.shared.toggleCapturePause()
                    }
                    .buttonStyle(EchoButtonStyle(.quiet))
                }
            }

            SettingsGroup(L10n.tr("输出与回声")) {
                LabeledContent(L10n.tr("输出模式")) {
                    EchoSegmentedPicker(
                        L10n.tr("输出模式"),
                        selection: $bindableState.routeMode,
                        options: RouteMode.allCases,
                        optionTitle: \.displayName
                    )
                }
                .onChange(of: state.routeMode) { _, _ in
                    SessionController.shared.applyCaptureSettingsChange()
                }

                LabeledContent(L10n.tr("当前输出")) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Label(state.currentRoute.deviceName, systemImage: state.effectiveRoute.symbolName)
                            .fixedSize(horizontal: false, vertical: true)
                        if state.outputIsMuted {
                            Text(L10n.tr("已静音"))
                                .font(.subheadline)
                        }
                    }
                }

                Toggle(L10n.tr("翻译时静音播放"), isOn: $bindableState.muteSystemOutputWhileRunning)
                    .toggleStyle(EchoSwitchStyle())
                    .help(L10n.tr("静音时仍识别系统声音"))
                    .onChange(of: state.muteSystemOutputWhileRunning) { _, _ in
                        SessionController.shared.applyCaptureSettingsChange()
                    }

                VStack(alignment: .leading, spacing: 6) {
                    let suppressionValue = "\(Int((state.echoSuppression * 100).rounded()))%"
                    HStack {
                        Text(L10n.tr("回声抑制强度"))
                        Spacer()
                        Text(suppressionValue)
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityHidden(true)

                    EchoSlider(value: $bindableState.echoSuppression, in: 0...1, step: 0.05,
                               label: L10n.tr("回声抑制强度"), accessibilityValue: suppressionValue)
                    .onChange(of: state.echoSuppression) { _, _ in
                        SessionController.shared.applyLiveTuning()
                    }
                }
                .help(L10n.tr("仅在外放且未静音时生效"))

                Toggle(L10n.tr("语音增强"), isOn: $bindableState.autoGainControl)
                    .toggleStyle(EchoSwitchStyle())
                    .help(L10n.tr("降低底噪，增强轻声"))
                    .onChange(of: state.autoGainControl) { _, _ in
                        SessionController.shared.applyLiveTuning()
                    }
            }

            SettingsGroup(L10n.tr("字幕")) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L10n.tr("自动区分发言者"), isOn: $bindableState.automaticallyDetectSpeakers)
                        .toggleStyle(EchoSwitchStyle())
                        .help(L10n.tr("区分同一音源内的多位发言者"))

                    if let note = state.speakerDiarizationNote {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Toggle(L10n.tr("双人重叠补译"), isOn: $bindableState.overlapTranslationEnabled)
                        .toggleStyle(EchoSwitchStyle())

                    if let note = state.overlapTranslationNote {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if state.isRunning || state.isStarting {
                    Text(L10n.tr("更改将在下次会话生效"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                DisclosureGroup(L10n.tr("来源标签")) {
                    sourceLabelField(.microphone, text: $bindableState.micSpeakerName)
                    sourceLabelField(.system, text: $bindableState.systemSpeakerName)
                }
            }

            permissionsSection
            diagnosticsSection
        }
        .onAppear {
            reloadDevices()
            reloadAudioApps()
            refreshPermissions()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissions()
        }
        .onChange(of: state.isCheckingAudio) { micStatus = Permissions.microphoneStatus }
        .onChange(of: state.isStarting) { micStatus = Permissions.microphoneStatus }
        .onDisappear {
            resetCopyTask?.cancel()
            resetCopyTask = nil
            copiedDiagnostics = false
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            reloadAudioApps()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            reloadAudioApps()
        }
    }

    private var permissionsSection: some View {
        SettingsGroup(L10n.tr("权限")) {
            SettingsValueRowLayout {
                Text(L10n.tr("麦克风"))
                HStack(spacing: 10) {
                    switch micStatus {
                    case .authorized:
                        Label(L10n.tr("已授权"), systemImage: "checkmark")
                    case .notDetermined:
                        Button(L10n.tr("请求授权")) {
                            requestingMicrophone = true
                            Task {
                                _ = await Permissions.requestMicrophone()
                                micStatus = Permissions.microphoneStatus
                                SessionController.shared.refreshMicrophoneAccess()
                                requestingMicrophone = false
                            }
                        }
                        .accessibilityLabel(L10n.tr("请求麦克风权限"))
                        .disabled(requestingMicrophone || state.isStarting || state.isCheckingAudio)
                    case .restricted:
                        Text(L10n.tr("受系统限制")).foregroundStyle(.orange)
                    default:
                        Text(L10n.tr("未授权")).foregroundStyle(.orange)
                    }
                    Button(L10n.tr("系统设置…")) { Permissions.openPrivacySettings(.microphone) }
                        .accessibilityLabel(L10n.tr("打开麦克风权限设置"))
                }
            }
            .accessibilityElement(children: .contain)

            SettingsValueRowLayout {
                Text(L10n.tr("系统音频录制"))
                HStack(spacing: 10) {
                    Text(L10n.tr("首次采集时请求")).foregroundStyle(.secondary)
                    Button(L10n.tr("会前检查…")) { showWorkspaceWindow(WindowID.readiness, with: openWindow) }
                    Button(L10n.tr("系统设置…")) { Permissions.openPrivacySettings(.systemAudio) }
                        .accessibilityLabel(L10n.tr("打开系统音频权限设置"))
                }
            }
            .accessibilityElement(children: .contain)

            SettingsValueRowLayout {
                Text(L10n.tr("屏幕录制"))
                HStack(spacing: 10) {
                    if screenCaptureGranted {
                        Label(L10n.tr("已授权"), systemImage: "checkmark")
                    } else {
                        Text(L10n.tr("未授权")).foregroundStyle(.orange)
                        Button(L10n.tr("请求授权")) {
                            screenCaptureGranted = Permissions.requestScreenCapture()
                            if !screenCaptureGranted {
                                RegionCaptureController.shared.showScreenCaptureGuide()
                            }
                        }
                        .accessibilityLabel(L10n.tr("请求屏幕录制权限"))
                    }
                    Button(L10n.tr("系统设置…")) { RegionCaptureController.shared.openScreenCaptureSettings() }
                        .accessibilityLabel(L10n.tr("打开屏幕录制权限设置"))
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    private func refreshPermissions() {
        micStatus = Permissions.microphoneStatus
        screenCaptureGranted = Permissions.screenCaptureGranted
    }

    private func audioSourceToggle(_ source: AudioSource, selection: Binding<Bool>) -> some View {
        Toggle(source.displayName, isOn: Binding(
            get: { selection.wrappedValue },
            set: { isEnabled in
                guard selection.wrappedValue != isEnabled else { return }
                selection.wrappedValue = isEnabled
                SessionController.shared.applySettingsChange()
            }
        ))
        .font(.system(size: 15, weight: .semibold))
        .toggleStyle(EchoSwitchStyle())
        .accessibilityLabel(L10n.tr("启用%@", source.displayName))
    }

    private func sourceLabelField(_ source: AudioSource, text: Binding<String>) -> some View {
        LabeledContent(source.displayName) {
            TextField(L10n.tr("%@字幕来源标签", source.displayName), text: text, prompt: Text(source.defaultSpeakerName))
                .labelsHidden()
                .echoTextField()
                .frame(maxWidth: 320)
        }
    }

    private var inputOptions: [String?] {
        var options: [String?] = [nil] + devices.map { $0.uid }
        if let current = state.micDeviceUID, !options.contains(current) {
            options.append(current)
        }
        return options
    }

    private func inputDeviceName(_ uid: String?) -> String {
        guard let uid else { return L10n.tr("系统默认") }
        return devices.first(where: { $0.uid == uid })?.name ?? L10n.tr("上次选择（未连接）")
    }

    private var captureScopeControls: some View {
        let isGlobal = state.systemAudioAppBundleID == nil
        return HStack(spacing: 8) {
            Button(L10n.tr("所有 App")) { selectAudioApp(nil) }
                .buttonStyle(EchoButtonStyle(isGlobal ? .selected : .filled))
                .accessibilityAddTraits(isGlobal ? .isSelected : [])
                .fixedSize()

            HStack(spacing: 4) {
                Button(action: chooseAudioApp) {
                    Text(audioAppButtonTitle)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 3)
                }
                .buttonStyle(EchoButtonStyle(isGlobal ? .filled : .selected))
                .accessibilityAddTraits(isGlobal ? [] : .isSelected)
                .help(audioAppButtonTitle)

                Menu {
                    ForEach(audioAppOptions, id: \.self) { bundleID in
                        let name = audioAppName(bundleID, showsInactiveStatus: true)
                        let isSelected = state.systemAudioAppBundleID == bundleID
                        Button {
                            selectAudioApp(bundleID)
                        } label: {
                            if isSelected {
                                Label(name, systemImage: "checkmark")
                                    .labelStyle(.titleAndIcon)
                            } else {
                                Text(name)
                            }
                        }
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 12)
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(EchoButtonStyle())
                .accessibilityLabel(L10n.tr("选择运行中的 App"))
                .help(L10n.tr("从运行中的 App 中选择"))
                .disabled(audioAppOptions.isEmpty)
                .fixedSize()
            }
        }
        .disabled(!canChangeCaptureScope || isChoosingApp)
    }

    private var audioAppOptions: [String] {
        var options = audioApps.map { $0.bundleID }
        if let selected = state.systemAudioAppBundleID, !options.contains(selected) { options.append(selected) }
        return options
    }

    private var audioAppButtonTitle: String {
        guard let bundleID = state.systemAudioAppBundleID else { return L10n.tr("选择 App…") }
        let name = audioAppName(bundleID)
        return name.lowercased().hasSuffix(" app") ? name : L10n.tr("%@ App", name)
    }

    private func audioAppName(_ bundleID: String, showsInactiveStatus: Bool = false) -> String {
        if let name = audioApps.first(where: { $0.bundleID == bundleID })?.name { return name }
        if let name = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName {
            return name
        }
        let name = (chosenAudioApp?.bundleID == bundleID ? chosenAudioApp?.name : nil)
            ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map(appDisplayName)
            ?? bundleID
        return showsInactiveStatus ? L10n.tr("%@（未运行）", name) : name
    }

    private func appDisplayName(_ url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.lowercased().hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    private func chooseAudioApp() {
        guard canChangeCaptureScope, !isChoosingApp else { return }
        let window = NSApp.windows.first { $0.isVisible && WindowID.isSettingsWindow($0) }
        guard window?.attachedSheet == nil else { return }
        isChoosingApp = true
        appSelectionError = nil
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.prompt = L10n.tr("选择")
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false

        let complete: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            panel.orderOut(nil)
            isChoosingApp = false
            guard response == .OK, let url = panel.url else { return }
            applyAudioAppChoice(url)
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: complete)
        } else {
            panel.begin(completionHandler: complete)
        }
    }

    private func applyAudioAppChoice(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let bundleID = Bundle(url: url)?.bundleIdentifier, !bundleID.isEmpty else {
            appSelectionError = L10n.tr("无法读取所选 App 的标识。")
            return
        }
        guard bundleID != (Bundle.main.bundleIdentifier ?? "com.echolens.app") else {
            appSelectionError = L10n.tr("请选择要采集声音的其他 App。")
            return
        }
        selectAudioApp(bundleID, name: appDisplayName(url))
    }

    private func selectAudioApp(_ bundleID: String?, name: String? = nil) {
        guard canChangeCaptureScope else {
            appSelectionError = L10n.tr("采集状态正在切换，请稍后再选。")
            return
        }
        appSelectionError = nil
        if let bundleID, let name {
            chosenAudioApp = (bundleID, name)
        } else if chosenAudioApp?.bundleID != bundleID {
            chosenAudioApp = nil
        }
        guard state.systemAudioAppBundleID != bundleID else { return }
        state.systemAudioAppBundleID = bundleID
        SessionController.shared.applyCaptureSettingsChange(for: .system)
    }

    @ViewBuilder
    private func audioSourceStatus(_ source: AudioSource) -> some View {
        if let issue = state.audioSourceIssues[source] {
            HStack(alignment: .firstTextBaseline) {
                Text(issue.message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if let pane = issue.privacyPane {
                    Button(L10n.tr("检查权限")) { Permissions.openPrivacySettings(pane) }
                        .controlSize(.small)
                        .fixedSize()
                }
                if state.isRunning, !state.isCapturePaused, !state.audioSourcesRecovering.contains(source),
                   source == .system || micStatus == .authorized {
                    Button(L10n.tr("重试")) { SessionController.shared.retryAudioSource(source) }
                        .buttonStyle(EchoButtonStyle(.quiet))
                        .controlSize(.small)
                        .fixedSize()
                }
            }
        }
    }

    private var diagnosticsSection: some View {
        SettingsGroup {
            DisclosureGroup(L10n.tr("实时采集与翻译诊断"), isExpanded: $showDiagnostics) {
                if showDiagnostics {
                    AudioDiagnosticsContentView(
                        copiedDiagnostics: $copiedDiagnostics,
                        onCopy: copyDiagnosticsReport
                    )
                }
            }
        }
    }

    private func copyDiagnosticsReport() {
        let report = PipelineDiagnostics.shared.formattedReport(state: state)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)

        copiedDiagnostics = true
        resetCopyTask?.cancel()
        resetCopyTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            resetCopyTask = nil
            copiedDiagnostics = false
        }
    }

    private func reloadDevices() {
        devices = MicCapture.inputDevices()
        builtInMicUID = MicCapture.builtInInputDeviceUID()
    }

    private func reloadAudioApps() {
        var names: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let bundleID = app.bundleIdentifier, bundleID != Bundle.main.bundleIdentifier,
                  let name = app.localizedName else { continue }
            names[bundleID] = name
        }
        audioApps = names.map { (bundleID: $0.key, name: $0.value) }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.bundleID < $1.bundleID : comparison == .orderedAscending
        }
    }
}

private struct AudioDiagnosticsContentView: View {
    @Binding var copiedDiagnostics: Bool
    let onCopy: () -> Void

    private var diagnostics: PipelineDiagnostics { PipelineDiagnostics.shared }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            diagnosticRow(
                L10n.tr("当前发声应用"),
                value: diagnostics.activeOutputApps.isEmpty
                    ? L10n.tr("未检测到")
                    : diagnostics.activeOutputApps.formatted(.list(type: .and))
            )

            diagnosticRow(L10n.tr("系统音频格式"), value: diagnostics.tapFormatSummary)

            diagnosticRow(
                L10n.tr("麦克风状态"),
                value: L10n.tr("%@ 个缓冲区，%@ 条事件，%@ 条终稿，%@ dBFS", "\(diagnostics.micBuffersReceived)", "\(diagnostics.micEventsEmitted)", "\(diagnostics.micFinalsEmitted)", String(format: "%.1f", diagnostics.lastMicDB))
            )

            diagnosticRow(
                L10n.tr("系统音频状态"),
                value: L10n.tr("%@ 个缓冲区，%@ 条事件，%@ 条终稿，%@ dBFS", "\(diagnostics.sysBuffersReceived)", "\(diagnostics.sysEventsEmitted)", "\(diagnostics.sysFinalsEmitted)", String(format: "%.1f", diagnostics.lastSysDB))
            )

            if let timing = diagnostics.lastFinalTranslation {
                diagnosticRow(L10n.tr("终稿翻译耗时"), value: "\(timing.requestMs) ms (\(timing.model))")
                diagnosticRow(L10n.tr("识别定稿至显示"), value: "\(timing.recognitionToPublishedMs) ms")
                if let lead = timing.prefetchLeadMs {
                    diagnosticRow(L10n.tr("提前精译"), value: L10n.tr("已复用，提前 %@ ms", "\(lead)"))
                }
            } else {
                diagnosticRow(L10n.tr("最近终稿"), value: L10n.tr("暂无"))
            }

            if let warning = diagnostics.tapSilentWarning {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .padding(.top, 1)

                    Text(warning)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 4)

                    Button(L10n.tr("检查权限")) {
                        Permissions.openPrivacySettings(.systemAudio)
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }

            if !diagnostics.recentNotes.isEmpty {
                ScrollView {
                    Text(diagnostics.recentNotes.joined(separator: "\n"))
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(maxHeight: 90)
                .background(EchoPanelPalette.channel, in: .rect(cornerRadius: PanelMetrics.tileRadius))
            }

            HStack {
                Button(action: onCopy) {
                    if copiedDiagnostics {
                        Label(L10n.tr("已复制"), systemImage: "checkmark")
                    } else {
                        Label(L10n.tr("复制诊断报告"), systemImage: "doc.on.doc")
                    }
                }
                .controlSize(.small)

                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(.top, 6)
    }

    private func diagnosticRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: 8)

            Text(value)
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }
}
