import SwiftUI

extension QuickActionPlugin {
    var productSummary: String {
        if let commands = external?.manifest.commands {
            return commands.map(\.title).joined(separator: " · ")
        }
        switch icon {
        case .calculator: return L10n.tr("输入算式，回车复制结果。")
        case .fileSearch: return L10n.tr("查找文件，按需加入待译。")
        case .applicationSearch: return L10n.tr("快速启动或切换应用。")
        case .system: return subtitle
        }
    }

    func matchesLibraryQuery(_ term: String) -> Bool {
        term.isEmpty || title.localizedStandardContains(term) || id.localizedStandardContains(term) ||
            subtitle.localizedStandardContains(term) || productSummary.localizedStandardContains(term) ||
            external?.manifest.name.localizedStandardContains(term) == true || !matchingCommands(term).isEmpty
    }

    func matchingCommands(_ term: String) -> [PluginCommand] {
        guard let commands = external?.manifest.commands else { return [] }
        return commands.filter {
            term.isEmpty || ("/" + $0.keyword).localizedStandardContains(term) ||
                $0.title.localizedStandardContains(term) || $0.name.localizedStandardContains(term) ||
                $0.browserAction?.phrase.localizedStandardContains(term) == true
        }
    }
}

struct PluginLibrary<Switch: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let plugins: [QuickActionPlugin]
    @Binding var query: String
    @Binding var returnID: String?
    let importing: Bool
    let feedback: String?
    let choose: () -> Void
    let open: (QuickActionPlugin) -> Void
    @ViewBuilder let enabledSwitch: (QuickActionPlugin) -> Switch
    @FocusState private var searching: Bool
    @FocusState private var focusedID: String?

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = plugins.filter { $0.matchesLibraryQuery(term) }
        VStack(spacing: 0) {
            header(singleMatch: !term.isEmpty && matches.count == 1 ? matches.first : nil)
            GeometryReader { geometry in
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 25) {
                            if matches.isEmpty && !term.isEmpty {
                                ContentUnavailableView.search(text: term)
                            } else {
                                section(title: L10n.tr("内置插件"), symbol: "square.grid.2x2",
                                        items: matches.filter { $0.external == nil },
                                        compact: geometry.size.width < 586)
                                let external = matches.filter { $0.external != nil }
                                if external.isEmpty && term.isEmpty {
                                    emptyState
                                } else {
                                    section(title: L10n.tr("外部插件"), symbol: "puzzlepiece.extension", items: external,
                                            compact: geometry.size.width < 586)
                                }
                            }
                        }
                        .settingsColumn()
                        .padding(.top, 2)
                        .padding(.bottom, 25)
                    }
                    .onChange(of: returnID, initial: true) {
                        guard let id = returnID else { return }
                        returnID = nil
                        guard matches.contains(where: { $0.id == id }) else { return }
                        scroll.scrollTo(id)
                        focusedID = id
                    }
                }
            }
        }
    }

    private func header(singleMatch: QuickActionPlugin?) -> some View {
        HStack(spacing: 12) {
            Text(L10n.tr("插件"))
                .font(.system(size: 26, weight: .semibold))
                .tracking(-0.3)
                .accessibilityAddTraits(.isHeader)
                .fixedSize()
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                Button { searching = true } label: {
                    Image(systemName: "magnifyingglass")
                        .frame(minWidth: 20, minHeight: 26)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("搜索插件或指令"))
                .keyboardShortcut("f", modifiers: .command)
                TextField(L10n.tr("搜索插件或指令"), text: $query)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
                    .focused($searching)
                    .help(L10n.tr("搜索插件或指令") + "  ⌘F")
                    .accessibilityIdentifier("plugin-search")
                    .onSubmit {
                        if let singleMatch { open(singleMatch) }
                    }
                    .onExitCommand {
                        if query.isEmpty { searching = false } else { query = "" }
                    }
                if !query.isEmpty {
                    Button {
                        query = ""
                        searching = true
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .frame(width: 22, height: 28).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.tr("清除搜索"))
                }
            }
            .padding(.horizontal, 10)
            .frame(minWidth: 184, maxWidth: 230, minHeight: 32)
            .background(EchoPanelPalette.controlFill, in: .rect(cornerRadius: 10))
            .overlay {
                if searching {
                    RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(.rect)
            .onTapGesture { searching = true }
            Button(action: choose) {
                if importing {
                    ProgressView().controlSize(.small)
                } else {
                    ViewThatFits(in: .horizontal) {
                        Label(L10n.tr("导入或更新…"), systemImage: "plus").fixedSize()
                        Image(systemName: "plus").frame(width: 16)
                    }
                    .frame(minHeight: 32)
                }
            }
            .buttonStyle(EchoButtonStyle(.prominent))
            .help(L10n.tr("导入或更新…"))
            .accessibilityLabel(L10n.tr("导入或更新…"))
            .accessibilityIdentifier("plugin-import")
            .disabled(importing)
        }
        .settingsColumn()
        .padding(.top, 25)
        .padding(.bottom, 18)
    }

    @ViewBuilder
    private func section(title: String, symbol: String, items: [QuickActionPlugin], compact: Bool) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SettingsGroupHeader(title: title, symbol: symbol) {
                    if items.first?.external != nil, let feedback {
                        Label(feedback, systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(EchoPanelPalette.liveDot)
                            .accessibilityIdentifier("plugin-import-summary")
                    }
                    if items.first?.external != nil { importHelp }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 13, alignment: .top),
                                         count: compact ? 1 : 3), spacing: 13) {
                    ForEach(items) { plugin in
                        ZStack(alignment: compact ? .trailing : .topTrailing) {
                            Button { open(plugin) } label: {
                                PluginCard(plugin: plugin, compact: compact, query: query)
                            }
                            .buttonStyle(PluginCardStyle())
                            .focused($focusedID, equals: plugin.id)
                            .accessibilityLabel(plugin.title + ", " + L10n.tr("插件详情"))
                            .accessibilityIdentifier("info-" + plugin.id)
                            .accessibilityHint(plugin.subtitle)
                            .help(plugin.title + " · " + plugin.subtitle)
                            VStack(alignment: .trailing, spacing: 6) {
                                enabledSwitch(plugin)
                                if let version = plugin.external?.manifest.version {
                                    Text(verbatim: "v" + version)
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(EchoPanelPalette.secondaryText(contrast))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .frame(maxWidth: compact ? 48 : 70, alignment: .trailing)
                                        .accessibilityIdentifier("version-" + plugin.id)
                                        .allowsHitTesting(false)
                                }
                            }
                            .padding(.top, compact ? 0 : 15)
                            .padding(.trailing, 15)
                        }
                        .id(plugin.id)
                    }
                }
            }
        }
    }

    private var importHelp: some View {
        PluginHelpButton(label: L10n.tr("导入插件"), identifier: "plugin-import-help") {
            VStack(alignment: .leading, spacing: 9) {
                Text(L10n.tr("双击 .elpk 插件包，或将插件包、插件文件夹拖到此处。"))
                Text(L10n.tr("新插件默认停用。导入后可在详情页查看用法并确认启用。"))
                Text(L10n.tr("更新会保留兼容的设置和启用状态。"))
            }
            .font(.callout)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsGroupHeader(title: L10n.tr("外部插件"), symbol: "puzzlepiece.extension") { importHelp }
            Button(action: choose) {
                HStack(spacing: 16) {
                    Image(systemName: "puzzlepiece.extension")
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(EchoPanelPalette.liveDot)
                        .frame(width: 50, height: 50)
                        .background(EchoPanelPalette.selectionFill, in: .rect(cornerRadius: 14))
                        .accessibilityHidden(true)
                    Text(L10n.tr("选择插件包或文件夹")).font(.headline)
                    Spacer(minLength: 0)
                    Image(systemName: "plus").accessibilityHidden(true)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(PluginCardStyle())
            .disabled(importing)
        }
    }
}

private struct PluginCard: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let plugin: QuickActionPlugin
    let compact: Bool
    let query: String

    var body: some View {
        let matching = plugin.matchingCommands(query.trimmingCharacters(in: .whitespacesAndNewlines))
        let commands = matching.isEmpty ? plugin.external?.manifest.commands ?? [] : matching
        let layout = compact ? AnyLayout(HStackLayout(spacing: 15)) :
            AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
        layout {
            PluginEmblem(plugin: plugin, size: 50)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text(verbatim: plugin.title)
                        .font(.system(size: 17, weight: .semibold))
                        .lineLimit(1)
                        .allowsTightening(true)
                        .minimumScaleFactor(0.8)
                    Image(systemName: "chevron.forward")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(EchoPanelPalette.secondaryText(contrast))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: compact ? nil : 21)
                Group {
                    if commands.isEmpty {
                        Text(verbatim: plugin.productSummary).lineLimit(2)
                    } else if compact {
                        Text(verbatim: commands.map(\.title).joined(separator: " · ")).lineLimit(2)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(commands.prefix(2)) { command in
                                Text(verbatim: command.title).lineLimit(1).minimumScaleFactor(0.9)
                            }
                        }
                    }
                }
                .font(.system(size: 13))
                .lineSpacing(2)
                .foregroundStyle(EchoPanelPalette.secondaryText(contrast))
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: compact ? nil : 34, alignment: .topLeading)
                if !commands.isEmpty {
                    ViewThatFits(in: .horizontal) {
                        keywords(commands, limit: commands.count).fixedSize()
                        keywords(commands, limit: 2).fixedSize()
                        keywords(commands, limit: 1)
                    }
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .lineLimit(1)
                    .foregroundStyle(EchoPanelPalette.secondaryText(contrast))
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, compact ? 54 : 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PluginCover(art: PluginArtwork(plugin), compact: compact))
        .clipShape(.rect(cornerRadius: 18))
        .contentShape(.rect(cornerRadius: 18))
    }

    private func keywords(_ commands: [PluginCommand], limit: Int) -> some View {
        let words = commands.prefix(limit).map { "/" + $0.keyword }.joined(separator: " ")
        let remaining = commands.count - limit
        return HStack(spacing: 8) {
            Text(verbatim: words).truncationMode(.middle)
            if remaining > 0 {
                Text(verbatim: "+\(remaining)").fixedSize()
            }
        }
    }
}

private struct PluginCardStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        let border = contrast == .increased ? EchoPanelPalette.iconInk : EchoPanelPalette.hairline
        configuration.label
            .background(EchoPanelPalette.controlFill.opacity(0.3), in: shape)
            .overlay {
                shape.strokeBorder(hovered ? EchoPanelPalette.liveDot : border,
                                   lineWidth: contrast == .increased ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .onHover { hovered = $0 }
            .opacity(configuration.isPressed ? 0.85 : 1)
            .offset(y: hovered && !reduceMotion && !configuration.isPressed ? -1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: hovered)
    }
}
