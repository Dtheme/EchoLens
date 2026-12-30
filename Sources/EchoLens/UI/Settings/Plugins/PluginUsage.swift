import SwiftUI

struct PluginUsage: View {
    @Environment(AppState.self) private var state
    @Environment(HotkeyManager.self) private var manager: HotkeyManager?
    let plugin: QuickActionPlugin

    var body: some View {
        let hotkeys = manager ?? HotkeyManager.shared
        SettingsGroup(L10n.tr("用法与快捷键"), symbol: "keyboard") {
            if plugin.icon == .calculator {
                Text(verbatim: "(128 + 72) × 0.85  =  170")
                    .font(.system(size: 14, weight: .medium, design: .monospaced))
                    .textSelection(.enabled)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 204), spacing: 20)], spacing: 8) {
                ForEach(Self.shortcuts(for: plugin, start: state.quickTranslationStartMode, hotkeys: hotkeys)) { command in
                    HStack(spacing: 8) {
                        Text(command.title)
                            .lineLimit(command.title == HotkeyManager.Action.quickTranslation.title ? 1 : nil)
                            .minimumScaleFactor(0.85)
                            .allowsTightening(true)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        ForEach(command.keys, id: \.self) { key in
                            Text(verbatim: key)
                                .font(.system(size: 12, weight: .medium))
                                .padding(.horizontal, 7)
                                .frame(minWidth: 25, minHeight: 23)
                                .background(EchoPanelPalette.controlFill, in: .rect(cornerRadius: 6))
                                .fixedSize()
                        }
                    }
                    .frame(minHeight: 27)
                    .accessibilityElement(children: .combine)
                }
            }
            if hotkeys.quickTranslationEnabled, let issue = hotkeys.registrationIssue(for: .quickTranslation) {
                Text(issue).font(.callout).foregroundStyle(EchoPanelPalette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    static func shortcuts(for plugin: QuickActionPlugin, start: QuickTranslationStartMode,
                          hotkeys: HotkeyManager) -> [ShortcutSection.Command] {
        let key = hotkeys.quickTranslationEnabled
            ? hotkeys.shortcut(for: .quickTranslation).display : L10n.tr("已关闭")
        var keys: [ShortcutSection.Command] = [.init(L10n.tr("Echo 快译"), key)]
        if start == .translation && plugin.icon != .calculator {
            keys.append(.init(L10n.tr("打开搜索"), "/"))
        }
        keys.append(.init(L10n.tr("选择结果"), "↑", "↓"))
        if plugin.usesSearchFolders {
            keys.append(.init(L10n.tr("打开选中项"), "↩"))
            keys.append(.init(L10n.tr("在访达中显示"), "⌘ R"))
            keys.append(.init(L10n.tr("加入待译"), "⌥ ↩"))
        } else if plugin.icon == .applicationSearch {
            keys.append(.init(L10n.tr("打开选中项"), "↩"))
        } else if let commands = plugin.external?.manifest.commands,
                  commands.contains(where: { $0.browserAction != nil }) {
            let onlyLinks = commands.allSatisfy { $0.browserAction != nil }
            keys.append(.init(onlyLinks ? L10n.tr("用默认浏览器打开") : L10n.tr("执行选中结果"), "↩"))
        } else {
            keys.append(.init(L10n.tr("复制结果"), "↩"))
            if plugin.icon == .calculator && start == .translation {
                keys.append(.init(L10n.tr("复制选中结果并保留窗口"), "⇧⌘ C"))
            }
        }
        return keys
    }
}
