import SwiftUI

struct PluginDetailView: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let plugin: QuickActionPlugin
    let plugins: QuickActionPlugins
    let remove: () -> Void
    @State private var copied: String?
    @State private var copyError = false

    static var warning: String {
        L10n.tr("调用时会发送参数、界面语言和此插件的设置。插件在沙盒外运行，可能访问文件和网络。请只启用可信来源的插件。")
    }

    static func browserHint(_ commands: [PluginCommand]) -> String? {
        let phrases = commands.compactMap { command in
            command.browserAction.map { $0.phrase + " " + command.example }
        }
        guard !phrases.isEmpty else { return nil }
        return L10n.tr("也可直接键入中文指令，按回车在默认浏览器中打开。") + "\n" + phrases.joined(separator: "  ·  ")
    }

    var body: some View {
        SettingsPane {
            introduction
            if plugin.usesSearchFolders {
                SearchFolderAccess()
            }
            ForEach(plugin.settings.indices, id: \.self) { index in
                let group = plugin.settings[index]
                SettingsGroup(group.title, symbol: "slider.horizontal.3") {
                    ForEach(group.fields) { field in
                        control(for: field)
                            .accessibilityIdentifier("plugin-setting-" + plugin.id + "-" + field.key)
                    }
                }
            }
            PluginUsage(plugin: plugin)
            if let record = plugin.external {
                examples(record)
                pluginInformation(record)
            }
        }
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            copied = nil
        }
    }

    private var introduction: some View {
        HStack(alignment: .center, spacing: 17) {
            PluginLogoPicker(plugin: plugin, plugins: plugins)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    Text(verbatim: plugin.title)
                        .font(.system(size: 25, weight: .semibold))
                        .tracking(-0.35)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    if let record = plugin.external {
                        Text(verbatim: "v" + record.manifest.version)
                            .foregroundStyle(EchoPanelPalette.secondaryText(contrast))
                            .font(.callout.monospacedDigit())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(record.manifest.version)
                        PluginInformation(manifest: record.manifest, digest: record.digest)
                    }
                }
                Text(verbatim: plugin.external == nil ? plugin.subtitle : plugin.productSummary)
                    .font(.system(size: 13))
                    .foregroundStyle(EchoPanelPalette.secondaryText(contrast))
                    .lineLimit(plugin.external == nil ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .background(PluginCover(art: PluginArtwork(plugin), compact: true))
        .clipShape(.rect(cornerRadius: 17))
        .overlay {
            RoundedRectangle(cornerRadius: 17).strokeBorder(EchoPanelPalette.hairline)
                .allowsHitTesting(false)
        }
    }

    private func control(for field: PluginSetting) -> some View {
        let current = plugin.values[field.key] ?? field.defaultValue
        return HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: field.title).fixedSize(horizontal: false, vertical: true)
                if let hint = settingHint(field) {
                    Text(verbatim: hint)
                        .font(.callout)
                        .foregroundStyle(EchoPanelPalette.secondaryText(contrast))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            switch field.type {
            case .toggle:
                Toggle(field.title, isOn: Binding(
                    get: { current == "true" },
                    set: { plugins.setValue(String($0), key: field.key, for: plugin) }
                ))
                .toggleStyle(EchoSwitchStyle(showsLabel: false))
                .labelsHidden()
                .accessibilityLabel(field.title)
                .fixedSize()
            case .choice:
                let choices = field.options ?? []
                EchoMenuPicker(field.title, selection: Binding(
                    get: { current },
                    set: { plugins.setValue($0, key: field.key, for: plugin) }
                ), options: choices.map(\.value)) { value in
                    choices.first { $0.value == value }?.title ?? value
                }
                .frame(maxWidth: 190, alignment: .trailing)
                .help(choices.first { $0.value == current }?.title ?? field.title)
            }
        }
        .frame(minHeight: 34)
    }

    private func settingHint(_ field: PluginSetting) -> String? {
        guard plugin.icon == .calculator, field.key == "precision" else { return field.displayHint }
        let places = Int(plugin.values[field.key] ?? field.defaultValue) ?? 12
        guard case .value(let text, _) = QuickCalculator.evaluate("2/3", precision: places) else { return nil }
        return "2 ÷ 3 ≈ " + text
    }

    private func examples(_ record: ExternalPlugin) -> some View {
        SettingsGroup(L10n.tr("指令与示例"), symbol: "terminal") {
            if let hint = Self.browserHint(record.manifest.commands) {
                Text(verbatim: hint)
                    .font(.callout)
                    .foregroundStyle(EchoPanelPalette.secondaryText(contrast))
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(record.manifest.commands) { command in
                if command.id != record.manifest.commands.first?.id { Divider() }
                exampleRow(command)
            }
            if copyError {
                Text(L10n.tr("未能写入剪贴板，请再试一次")).foregroundStyle(EchoPanelPalette.warning)
            }
        }
    }

    private func pluginInformation(_ record: ExternalPlugin) -> some View {
        SettingsGroup(L10n.tr("插件信息"), symbol: "info.circle") {
            Button(L10n.tr("移除"), role: .destructive, action: remove)
                .buttonStyle(EchoButtonStyle(.quiet))
                .fixedSize()
                .accessibilityIdentifier("remove-" + plugin.id)
        } content: {
            Text(verbatim: record.manifest.id)
                .font(.callout.monospaced())
                .foregroundStyle(EchoPanelPalette.secondaryText(contrast))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private func exampleRow(_ command: PluginCommand) -> some View {
        let didCopy = copied == command.keyword
        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: command.title).font(.callout.weight(.medium))
                Text(verbatim: command.exampleCommand)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(EchoPanelPalette.secondaryText(contrast))
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 0)
            Button {
                if QuickTranslationClipboard.copyGeneratedText(command.exampleCommand) {
                    copied = command.keyword
                    copyError = false
                } else {
                    copyError = true
                }
            } label: {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .frame(width: 15)
            }
            .buttonStyle(EchoButtonStyle(.quiet))
            .accessibilityIdentifier("plugin-example-" + command.keyword)
            .help(L10n.tr(didCopy ? "已复制" : "复制示例"))
            .accessibilityLabel(L10n.tr(didCopy ? "已复制" : "复制示例") + " /" + command.keyword)
        }
    }
}

private struct SearchFolderAccess: View {
    @Environment(AppState.self) private var state
    @State private var requesting: SearchFolder?
    @State private var notice: String?

    var body: some View {
        SettingsGroup(L10n.tr("允许的文件夹"), symbol: "folder") {
            Button(L10n.tr("文件夹权限…")) {
                notice = Permissions.openPrivacySettings(.filesAndFolders) ? nil : L10n.tr("无法打开系统设置。")
            }
            .accessibilityIdentifier("search-folder-settings")
        } content: {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(SearchFolder.allCases, id: \.self) { folder in
                    HStack(spacing: 8) {
                        Toggle(folder.title, isOn: Binding(
                            get: { state.searchFolders.contains(folder) },
                            set: { update(folder, enabled: $0) }
                        ))
                        .accessibilityIdentifier("search-folder-" + folder.rawValue)
                        if requesting == folder {
                            ProgressView().controlSize(.small).accessibilityLabel(folder.title)
                        }
                    }
                    .frame(minHeight: 24)
                }
            }
            .toggleStyle(.checkbox)
            .disabled(requesting != nil)
            Divider()
            HStack(spacing: 5) {
                Text(L10n.tr("完全磁盘访问权限"))
                    .fixedSize(horizontal: false, vertical: true)
                PluginHelpButton(label: L10n.tr("文件访问权限"), identifier: "search-access-info") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(L10n.tr("文件访问权限")).font(.headline)
                        Text(L10n.tr("一般只需文件夹权限。勾选只决定搜索范围。开启完全磁盘访问权限后，EchoLens 和外部插件可能访问其他 App 的数据。"))
                        Text(L10n.tr("如有需要，在「隐私与安全性」中打开「完全磁盘访问权限」，点「＋」添加 EchoLens 并开启。"))
                    }
                }
                Spacer(minLength: 4)
                Button(state.searchFolders.count == SearchFolder.allCases.count ? L10n.tr("打开系统设置…") : L10n.tr("全选并打开设置…")) {
                    notice = state.chooseFullDiskAccess() ? nil : L10n.tr("无法打开系统设置。")
                }
                .disabled(requesting != nil)
                .accessibilityIdentifier("search-full-disk-access")
                .accessibilityHint(L10n.tr("完全磁盘访问权限"))
            }
            if let notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(EchoPanelPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func update(_ folder: SearchFolder, enabled: Bool) {
        guard requesting == nil else { return }
        notice = nil
        guard enabled else {
            state.searchFolders.remove(folder)
            return
        }
        requesting = folder
        Task {
            defer { requesting = nil }
            do {
                try await Permissions.requestSearchAccess(to: folder.url)
                state.searchFolders.insert(folder)
            } catch let error as POSIXError where error.code == .EPERM || error.code == .EACCES {
                notice = L10n.tr("未获准访问「%@」。可在系统设置的「隐私与安全性 › 文件和文件夹」中更改。", folder.title)
            } catch {
                notice = L10n.tr("无法访问「%@」，请检查文件夹是否可用。", folder.title)
            }
        }
    }
}
