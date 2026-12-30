import AppKit
import ServiceManagement
import SwiftUI

struct GeneralSettingsTab: View {
    private struct RetentionChange {
        let previous: TranscriptRetentionPolicy
        let policy: TranscriptRetentionPolicy
        let count: Int
    }

    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow
    @Binding var settingsSection: SettingsSection
    @AppStorage(QuickTranslationDraftRetention.preferenceKey) private var draftRetention = QuickTranslationDraftRetention.clear
    @AppStorage(TranscriptRetentionPolicy.preferenceKey) private var transcriptRetention = TranscriptRetentionPolicy.forever
    @AppStorage(EchoLensUpdates.autoCheckKey) private var automaticallyCheckUpdates = false

    @State private var loginStatus: SMAppService.Status = .notRegistered
    @State private var loginError: String?
    @State private var retentionPreviewTask: Task<Void, Never>?
    @State private var retentionChange: RetentionChange?
    @State private var retentionError: String?

    var body: some View {
        @Bindable var bindableState = state
        SettingsPane {
            SettingsGroup(L10n.tr("应用启动"), symbol: "power") {
                if loginStatus == .requiresApproval {
                    LabeledContent(L10n.tr("登录时启动")) {
                        HStack(spacing: 8) {
                            Text(L10n.tr("待允许")).foregroundStyle(.secondary)
                            Button(L10n.tr("打开登录项…")) { SMAppService.openSystemSettingsLoginItems() }
                            Button(L10n.tr("移除登录项")) { updateLaunchAtLogin(enabled: false) }
                        }
                    }
                } else {
                    Toggle(L10n.tr("登录时启动"), isOn: Binding(
                        get: { loginStatus == .enabled },
                        set: { updateLaunchAtLogin(enabled: $0) }
                    ))
                    .disabled(loginStatus == .notFound)
                }

                if let loginError {
                    Text(loginError)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if loginStatus == .notFound {
                    Text(L10n.tr("需从 EchoLens.app 启动"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            SettingsGroup(L10n.tr("Echo快译"), symbol: "character.textbox") {
                LabeledContent(L10n.tr("唤起时")) {
                    EchoMenuPicker(L10n.tr("唤起时"), selection: $bindableState.quickTranslationStartMode,
                                   options: QuickTranslationStartMode.allCases) { $0.title }
                }
                Toggle(L10n.tr("自动读取剪贴板"), isOn: $bindableState.quickTranslationAutoImport)
                    .help(L10n.tr("仅在快译窗口为空时导入文字或图片"))
                LabeledContent(L10n.tr("翻译引擎")) {
                    HStack(spacing: 8) {
                        if state.quickTranslationEngineChoice == .customAI {
                            Button(L10n.tr("配置接口")) {
                                state.openQuickTranslationCloudSetup()
                                settingsSection = .translation
                            }
                        }
                        EchoMenuPicker(L10n.tr("Echo快译引擎"), selection: Binding(
                            get: { state.quickTranslationEngineChoice },
                            set: { if !state.chooseQuickTranslationEngine($0) { settingsSection = .translation } }
                        ), options: TranslationEngineChoice.allCases, optionTitle: \.displayName)
                    }
                }

                if state.quickTranslationAutoImport && state.quickTranslationEngine.isCloud {
                    Label(L10n.tr("剪贴板文字和图片识别结果可能发送至云端"), systemImage: "icloud")
                        .font(.callout)
                        .foregroundStyle(EchoPanelPalette.detailInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()
                LabeledContent(L10n.tr("关闭窗口后")) {
                    EchoMenuPicker(L10n.tr("Echo快译内容保留时长"), selection: $draftRetention,
                                   options: QuickTranslationDraftRetention.allCases) { $0.title }
                        .onChange(of: draftRetention) { _, value in
                            QuickTranslationController.shared.setDraftRetention(value)
                        }
                }
                SavedPhrasesSettings(book: state.quickPhrasebook)
            }

            SettingsGroup(L10n.tr("会话记录"), symbol: "clock.arrow.circlepath") {
                Button(L10n.tr("查看记录")) { showWorkspaceWindow(WindowID.history, with: openWindow) }
                    .accessibilityIdentifier("settings-open-history")
            } content: {
                Toggle(L10n.tr("自动保存会话"), isOn: $bindableState.saveTranscripts)
                    .onChange(of: state.saveTranscripts) { _, _ in
                        SessionController.shared.applyTranscriptSettingsChange()
                    }

                retentionControls

                LabeledContent(L10n.tr("存储位置")) {
                    Button(L10n.tr("在访达中显示")) {
                        NSWorkspace.shared.open(TranscriptLog.directory)
                    }
                    .help(TranscriptLog.directory.path(percentEncoded: false))
                }
            }

            SettingsGroup(L10n.tr("工具与诊断"), symbol: "wrench.and.screwdriver") {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { toolActions }
                        .fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 10) { toolActions }
                }
            }

            if EchoLensUpdates.isConfigured {
                SettingsGroup(L10n.tr("软件更新"), symbol: "arrow.triangle.2.circlepath") {
                    Button(L10n.tr("检查更新…"), action: EchoLensUpdates.checkForUpdates)
                } content: {
                    Toggle(L10n.tr("自动检查更新"), isOn: $automaticallyCheckUpdates)
                }
            }
        }
        .onAppear(perform: refreshLoginStatus)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginStatus()
        }
        .onDisappear { retentionPreviewTask?.cancel() }
        .alert(L10n.tr("更改会话保留期限？"), isPresented: Binding(
            get: { retentionChange != nil },
            set: { if !$0 { retentionChange = nil } }
        ), presenting: retentionChange) { change in
            Button(L10n.tr("确认更改")) {
                if transcriptRetention == change.previous { transcriptRetention = change.policy }
            }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: { change in
            Text(L10n.tr("将设为%@。目前有 %@ 场会话超过期限，将移到废纸篓。", change.policy.title, "\(change.count)"))
        }
    }

    @ViewBuilder
    private var toolActions: some View {
        Button(L10n.tr("会前检查…")) { showWorkspaceWindow(WindowID.readiness, with: openWindow) }
        Button(L10n.tr("文档与字幕翻译…")) { showWorkspaceWindow(WindowID.documentTranslation, with: openWindow) }
            .accessibilityIdentifier("settings-open-document")
    }

    @ViewBuilder
    private var retentionControls: some View {
        LabeledContent(L10n.tr("保留期限")) {
            EchoMenuPicker(L10n.tr("会话保留期限"), selection: Binding(
                get: { transcriptRetention }, set: selectRetention
            ), options: TranscriptRetentionPolicy.allCases, optionTitle: \.title)
            .disabled(retentionPreviewTask != nil)
        }
        if retentionPreviewTask != nil {
            Text(L10n.tr("正在计算受影响的会话…")).font(.caption).foregroundStyle(.secondary)
        } else if let retentionError {
            Text(retentionError).font(.caption).foregroundStyle(.secondary)
        } else if transcriptRetention != .forever, let result = TranscriptLog.shared.lastRetentionResult {
            if result.failedCount > 0 {
                Text(L10n.tr("已移到废纸篓 %@ 场，%@ 场清理失败。", "\(result.trashedCount)", "\(result.failedCount)"))
                    .font(.caption).foregroundStyle(.secondary)
                if let failure = result.failureMessage {
                    Text(failure).font(.caption).foregroundStyle(.secondary)
                }
            } else if let failure = result.failureMessage {
                Text(failure).font(.caption).foregroundStyle(.secondary)
            } else if result.trashedCount > 0 {
                Text(L10n.tr("已将 %@ 场过期会话移到废纸篓。", "\(result.trashedCount)"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func selectRetention(_ policy: TranscriptRetentionPolicy) {
        guard policy != transcriptRetention else { return }
        retentionError = nil
        let previous = transcriptRetention
        guard let days = policy.days, days < (previous.days ?? .max) else {
            transcriptRetention = policy
            return
        }

        retentionPreviewTask = Task { @MainActor in
            defer { retentionPreviewTask = nil }
            do {
                let count = try await TranscriptLog.shared.previewRetention(policy)
                guard !Task.isCancelled, transcriptRetention == previous else { return }
                retentionChange = RetentionChange(previous: previous, policy: policy, count: count)
            } catch is CancellationError {
                return
            } catch {
                retentionError = L10n.tr("无法检查会话：%@", error.localizedDescription)
            }
        }
    }

    private func refreshLoginStatus() {
        loginStatus = SMAppService.mainApp.status
        loginError = nil
    }

    private func updateLaunchAtLogin(enabled: Bool) {
        refreshLoginStatus()
        let registered = loginStatus == .enabled || loginStatus == .requiresApproval
        guard enabled != registered else { return }

        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refreshLoginStatus()
        } catch {
            refreshLoginStatus()
            if !enabled || loginStatus != .requiresApproval {
                loginError = L10n.tr("无法设置登录时启动：%@", error.localizedDescription)
            }
        }
    }
}
