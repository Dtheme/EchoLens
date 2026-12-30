import Foundation

struct ShortcutSection: Identifiable {
    struct Command: Identifiable {
        let title: String
        let keys: [String]
        let hold: Bool
        var id: String { title }

        init(_ title: String, _ keys: String..., hold: Bool = false) {
            self.title = title
            self.keys = keys
            self.hold = hold
        }
    }

    let title: String
    let symbol: String
    var actions: [HotkeyManager.Action] = []
    var commands: [Command] = []
    var id: String { title }

    static let all: [Self] = [
        .init(title: L10n.tr("实时翻译"), symbol: "waveform", actions: [
            .startStopTranslation, .adjustSubtitleLayout, .cycleDisplayMode, .toggleSubtitleHistory
        ], commands: [
            .init(L10n.tr("悬停回看未固定的字幕条"), "⌥", hold: true)
        ]),
        .init(title: L10n.tr("翻译工具"), symbol: "square.grid.2x2", actions: [
            .quickTranslation, .regionQuickTranslation, .documentTranslation, .translationHistory
        ]),
        .init(title: L10n.tr("Echo 快译"), symbol: "character.textbox", commands: [
            .init(L10n.tr("翻译或复制选中结果并关闭"), "↩"),
            .init(L10n.tr("重新翻译"), "⌘ ↩"),
            .init(L10n.tr("打开搜索"), "/"),
            .init(L10n.tr("返回快译"), "Esc"),
            .init(L10n.tr("在访达中显示原文件"), "⌘ R"),
            .init(L10n.tr("加入待译"), "⌥ ↩"),
            .init(L10n.tr("原文换行"), "⇧ ↩"),
            .init(L10n.tr("拖动选取原文"), "⇧", hold: true),
            .init(L10n.tr("选择结果"), "↑", "↓"),
            .init(L10n.tr("复制选中结果并保留窗口"), "⇧⌘ C"),
            .init(L10n.tr("粘贴文字或图片"), "⌘ V"),
            .init(L10n.tr("移除图片"), "⌫", "⌦"),
            .init(L10n.tr("撤销清除"), "⌘ Z"),
            .init(L10n.tr("关闭快译"), "Esc"),
            .init(L10n.tr("保存常用译法"), "↩"),
            .init(L10n.tr("取消常用译法编辑"), "Esc")
        ]),
        .init(title: L10n.tr("截屏翻译 · 取景"), symbol: "viewfinder", commands: [
            .init(L10n.tr("暂停窗口吸附"), "⌥", hold: true),
            .init(L10n.tr("拖动时移动选区"), L10n.tr("空格"), hold: true),
            .init(L10n.tr("取消截屏"), "Esc")
        ]),
        .init(title: L10n.tr("截屏翻译 · 结果"), symbol: "photo", commands: [
            .init(L10n.tr("选择译图"), "↑"),
            .init(L10n.tr("选择译文"), "↓"),
            .init(L10n.tr("复制所选并关闭"), "↩"),
            .init(L10n.tr("复制所选并保留窗口"), "⌘ C"),
            .init(L10n.tr("直接复制译文"), "⇧⌘ C"),
            .init(L10n.tr("切换大图预览"), L10n.tr("空格")),
            .init(L10n.tr("对照原图"), "⌥", hold: true),
            .init(L10n.tr("展开或收起原文"), "⌘ E"),
            .init(L10n.tr("立即重译或应用译文修改"), "⌘ ↩"),
            .init(L10n.tr("编辑时换行"), "⇧ ↩"),
            .init(L10n.tr("返回或关闭截屏结果"), "Esc")
        ]),
        .init(title: L10n.tr("文档翻译 · 文件"), symbol: "doc.text", commands: [
            .init(L10n.tr("添加文件"), "⌘ O"),
            .init(L10n.tr("显示或隐藏文件列表"), "⌃⌘ S"),
            .init(L10n.tr("移除列表中选定的文件"), "⌫"),
            .init(L10n.tr("开始翻译"), "⌘ ↩"),
            .init(L10n.tr("停止翻译"), "⌘ ."),
            .init(L10n.tr("导出"), "⌘ S")
        ]),
        .init(title: L10n.tr("文档翻译 · 阅读与编辑"), symbol: "square.and.pencil", commands: [
            .init(L10n.tr("目录与文件操作"), "⇧⌘ O"),
            .init(L10n.tr("查找原文和译文"), "⌘ F"),
            .init(L10n.tr("上一处匹配或差异"), "⇧⌘ G"),
            .init(L10n.tr("下一处匹配或差异"), "⌘ G"),
            .init(L10n.tr("查找下一处"), "↩"),
            .init(L10n.tr("关闭查找并返回原处"), "Esc"),
            .init(L10n.tr("放大文字"), "⌘ ="),
            .init(L10n.tr("缩小文字"), "⌘ -"),
            .init(L10n.tr("恢复默认字号"), "⌘ 0"),
            .init(L10n.tr("完成译文编辑"), "⌘ ↩"),
            .init(L10n.tr("取消译文编辑"), "Esc")
        ]),
        .init(title: L10n.tr("翻译记录"), symbol: "clock.arrow.circlepath", commands: [
            .init(L10n.tr("搜索会话"), "⌘ F"),
            .init(L10n.tr("刷新会话"), "⌘ R"),
            .init(L10n.tr("切换会话"), "↑", "↓"),
            .init(L10n.tr("在当前会话中查找"), "⇧⌘ F"),
            .init(L10n.tr("查找下一处"), "↩"),
            .init(L10n.tr("标记或取消重点"), "⌘ D"),
            .init(L10n.tr("切换阅读模式"), "←", "→"),
            .init(L10n.tr("保存字幕修改"), "⌘ ↩"),
            .init(L10n.tr("保存会话标题或发言者姓名"), "↩"),
            .init(L10n.tr("清空搜索、关闭查找或退出多选"), "Esc"),
            .init(L10n.tr("取消编辑"), "Esc")
        ]),
        .init(title: L10n.tr("通用"), symbol: "gearshape", commands: [
            .init(L10n.tr("打开设置"), "⌘ ,"),
            .init(L10n.tr("切换设置侧栏页面"), "↑", "↓"),
            .init(L10n.tr("完成会前检查"), "↩"),
            .init(L10n.tr("保存术语库"), "↩"),
            .init(L10n.tr("取消保存术语库"), "Esc"),
            .init(L10n.tr("保存快捷键"), "↩"),
            .init(L10n.tr("保存并切换快捷键焦点"), "Tab", "⇧ Tab"),
            .init(L10n.tr("取消快捷键录入"), "Esc"),
            .init(L10n.tr("清空或退出快捷键搜索"), "Esc"),
            .init(L10n.tr("退出 EchoLens"), "⌘ Q")
        ])
    ]

    static let commandKeys = Set(all.flatMap { $0.commands.flatMap(\.keys) })

    @MainActor
    static func results(for query: String, hotkeys: HotkeyManager) -> [Self] {
        let search = ShortcutSearch(query)
        guard !search.text.isEmpty else { return all }
        return all.compactMap { section in
            if search.matchesText(section.title) { return section }
            var result = section
            result.actions = section.actions.filter {
                search.matchesText($0.title) || search.matchesText($0.detail)
                    || search.matchesKeys(hotkeys.shortcut(for: $0).display)
            }
            result.commands = section.commands.filter {
                search.matchesText($0.title) || $0.keys.contains(where: search.matchesKeys)
            }
            return result.actions.isEmpty && result.commands.isEmpty ? nil : result
        }
    }
}

private struct ShortcutSearch {
    let text: String
    private let modifiers: Set<Character>
    private let key: String
    private static let symbols = "⌃⌥⇧⌘"
    private static let localizedKeys = [
        compact(L10n.tr("空格")): "space",
        compact(L10n.tr("回车")): "↩",
        compact(L10n.tr("退格")): "⌫"
    ]

    init(_ query: String) {
        text = Self.compact(query)
        var keys = text
        for (alias, symbol) in [
            ("command", "⌘"), ("cmd", "⌘"), ("option", "⌥"), ("opt", "⌥"), ("alt", "⌥"),
            ("control", "⌃"), ("ctrl", "⌃"), ("shift", "⇧")
        ] {
            keys = keys.replacingOccurrences(of: alias, with: symbol)
        }
        var flags = Set<Character>()
        while let first = keys.first, Self.symbols.contains(first) {
            flags.insert(keys.removeFirst())
            if keys.first == "+" || (keys.first == "-" && keys.count > 1) { keys.removeFirst() }
        }
        modifiers = flags
        key = [
            "up": "↑", "down": "↓", "left": "←", "right": "→", "空格": "space",
            "return": "↩", "enter": "↩", "escape": "esc", "backspace": "⌫", "delete": "⌫"
        ][keys] ?? Self.localizedKeys[keys] ?? keys
    }

    func matchesText(_ value: String) -> Bool {
        Self.compact(value).contains(text)
    }

    func matchesKeys(_ value: String) -> Bool {
        let keys = Self.compact(value)
        let flags = keys.prefix(while: Self.symbols.contains)
        if key.isEmpty { return modifiers.isSubset(of: flags) }
        guard modifiers.isEmpty || modifiers == Set(flags) else { return false }
        let label = String(keys.dropFirst(flags.count))
        return (Self.localizedKeys[label] ?? label) == key || (label == "delete" && key == "⌫")
    }

    private static func compact(_ value: String) -> String {
        value.lowercased().filter { !$0.isWhitespace }
            .replacingOccurrences(of: "回车", with: "↩")
            .replacingOccurrences(of: "退格", with: "⌫")
    }
}
