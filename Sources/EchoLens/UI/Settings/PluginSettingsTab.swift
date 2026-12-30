import SwiftUI
import UniformTypeIdentifiers

struct PluginSettingsTab: View {
    @Environment(AppState.self) private var state
    @State private var query = ""
    @State private var returnID: String?
    @State private var importPanel: NSOpenPanel?
    @State private var selectedFiles: [URL] = []
    @State private var session: PluginImportSession?
    @State private var chooseAfterDismiss = false
    @State private var importFeedback: String?
    @State private var errorMessage: String?
    @State private var enabling: QuickActionPlugin?
    @State private var removing: QuickActionPlugin?

    private var plugins: QuickActionPlugins { state.quickActionPlugins }
    private var incomingFiles: [URL] {
        guard enabling == nil, removing == nil, errorMessage == nil else { return [] }
        return state.pendingPluginImports
    }

    var body: some View {
        VStack(spacing: 0) {
            if let plugin = plugins.installed.first(where: { $0.id == state.pluginSettingsID }) {
                detailHeader(plugin)
                PluginDetailView(plugin: plugin, plugins: plugins) { removing = plugin }
                    .id(plugin.id)
            } else {
                PluginLibrary(plugins: plugins.installed, query: $query, returnID: $returnID,
                              importing: importPanel != nil || !selectedFiles.isEmpty,
                              feedback: importFeedback, choose: choosePlugins,
                              open: { state.pluginSettingsID = $0.id }, enabledSwitch: enabledSwitch)
                    .modifier(DocumentFileDrop { urls in
                        if importPanel == nil { review(urls) }
                    })
            }
        }
        .onChange(of: incomingFiles, initial: true) { presentIncomingFiles() }
        .task(id: selectedFiles) {
            guard !selectedFiles.isEmpty else { return }
            let batch = await PluginImportSession(folders: selectedFiles, plugins: plugins)
            guard !Task.isCancelled else { return }
            selectedFiles = []
            session = batch
        }
        .sheet(item: $session, onDismiss: {
            if chooseAfterDismiss {
                chooseAfterDismiss = false
                choosePlugins()
            } else {
                presentIncomingFiles()
            }
        }) { batch in
            PluginImportSheet(session: batch) {
                chooseAfterDismiss = true
                session = nil
            } finish: { id in
                finish(batch, open: id)
            }
        }
        .onDisappear { state.pluginSettingsID = nil }
        .task(id: importFeedback) {
            guard importFeedback != nil else { return }
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            importFeedback = nil
        }
        .alert(L10n.tr("信任并启用“%@”？", enabling?.title ?? ""), isPresented: Binding(
            get: { enabling != nil }, set: { if !$0 { enabling = nil } }
        ), presenting: enabling) { plugin in
            Button(L10n.tr("取消"), role: .cancel) {}
            Button(L10n.tr("启用")) { plugins.setEnabled(true, for: plugin) }
        } message: { plugin in
            let browser = PluginDetailView.browserHint(plugin.external?.manifest.commands ?? [])
            Text(verbatim: [plugin.external?.manifest.id, browser, PluginDetailView.warning]
                .compactMap { $0 }.joined(separator: "\n\n"))
        }
        .alert(L10n.tr("移除“%@”？", removing?.title ?? ""), isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { plugin in
            Button(L10n.tr("取消"), role: .cancel) {}
            Button(L10n.tr("移除"), role: .destructive) {
                do {
                    try plugins.remove(plugin)
                    state.pluginSettingsID = nil
                } catch { errorMessage = error.localizedDescription }
            }
        } message: { _ in
            Text(L10n.tr("插件及其设置将被移除，原件会保留。"))
        }
        .alert(L10n.tr("插件"), isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) {
            Button(L10n.tr("关闭"), role: .cancel) {}
        } message: { Text(verbatim: errorMessage ?? "") }
    }

    private func detailHeader(_ plugin: QuickActionPlugin) -> some View {
        HStack(spacing: 10) {
            Button {
                returnID = plugin.id
                state.pluginSettingsID = nil
            } label: {
                Label(L10n.tr("插件"), systemImage: "chevron.backward").frame(minHeight: 28)
            }
            .buttonStyle(EchoButtonStyle(.quiet))
            .accessibilityIdentifier("plugin-back")
            .accessibilityLabel(L10n.tr("返回插件列表"))
            .help(L10n.tr("返回插件列表"))
            .keyboardShortcut("[", modifiers: .command)
            Spacer(minLength: 4)
            if plugin.values != plugin.resolvedSettings([:]) {
                Button(L10n.tr("恢复默认")) { plugins.resetSettings(for: plugin) }
                    .accessibilityIdentifier("plugin-reset")
                    .fixedSize()
            }
            Text(plugins.isEnabled(plugin) ? L10n.tr("已启用") : L10n.tr("已停用"))
                .font(.callout)
                .foregroundStyle(EchoPanelPalette.consoleInk)
                .accessibilityHidden(true)
            enabledSwitch(plugin)
        }
        .settingsColumn()
        .padding(.top, 18)
        .padding(.bottom, 10)
    }

    private func enabledSwitch(_ plugin: QuickActionPlugin) -> some View {
        Toggle(plugin.title, isOn: Binding(
            get: { plugins.isEnabled(plugin) },
            set: { value in
                if value && plugin.external != nil { enabling = plugin }
                else { plugins.setEnabled(value, for: plugin) }
            }
        ))
        .labelsHidden()
        .toggleStyle(EchoSwitchStyle(showsLabel: false))
        .accessibilityIdentifier("plugin-" + plugin.id)
        .accessibilityLabel(plugin.title)
    }

    private func presentIncomingFiles() {
        guard !incomingFiles.isEmpty else { return }
        // Finder can detach NSOpenPanel without completing it before delivering the open event.
        if let panel = importPanel {
            guard panel.sheetParent == nil, !panel.isVisible else { return }
            importPanel = nil
            panel.cancel(nil)
        }
        review(state.takePluginFiles(excluding: session?.folders ?? selectedFiles))
    }

    private func review(_ folders: [URL]) {
        guard !folders.isEmpty, session == nil, selectedFiles.isEmpty else { return }
        importFeedback = nil
        selectedFiles = folders
    }

    private func finish(_ batch: PluginImportSession, open id: String?) {
        session = nil
        let saved = batch.successful
        if !saved.isEmpty {
            query = ""
            returnID = saved.first?.installedID
            let updated = saved.filter { $0.plan?.result == .updated }.count
            importFeedback = [
                updated < saved.count ? L10n.tr("已导入 %@ 个插件", String(saved.count - updated)) : nil,
                updated > 0 ? L10n.tr("已更新 %@ 个插件", String(updated)) : nil
            ].compactMap { $0 }.joined(separator: "  ·  ")
        }
        if let id { state.pluginSettingsID = id }
    }

    private func choosePlugins() {
        // The dismissed review sheet can still be the key window when reselecting.
        guard importPanel == nil, session == nil, selectedFiles.isEmpty,
              let window = NSApp.windows.first(where: { $0.isVisible && WindowID.isSettingsWindow($0) }) else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [PluginPackage.type, .folder]
        panel.allowsMultipleSelection = true
        panel.resolvesAliases = false
        panel.prompt = L10n.tr("继续")
        panel.message = L10n.tr("选择插件包或文件夹")
        importPanel = panel
        panel.beginSheetModal(for: window) { [weak panel] response in
            guard let panel, importPanel === panel else { return }
            importPanel = nil
            if response == .OK { review(panel.urls) }
            presentIncomingFiles()
        }
    }
}
