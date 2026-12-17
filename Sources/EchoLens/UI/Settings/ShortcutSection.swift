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
    var actions: [HotkeyManager.Action] = []
    var commands: [Command] = []
    var id: String { title }

    static let all: [Self] = [
        .init(title: "实时翻译", actions: [
            .startStopTranslation, .adjustSubtitleLayout, .cycleDisplayMode, .toggleSubtitleHistory
        ], commands: [
            .init("悬停回看未固定的字幕条", "⌥", hold: true)
        ]),
        .init(title: "翻译工具", actions: [
            .quickTranslation, .regionQuickTranslation, .documentTranslation, .translationHistory
        ]),
        .init(title: "Echo 快译", commands: [
            .init("翻译或复制译文并关闭", "↩"),
            .init("重新翻译", "⌘ ↩"),
            .init("原文换行", "⇧ ↩"),
            .init("拖动选取原文", "⇧", hold: true),
            .init("选中译文", "↑", "↓"),
            .init("复制译文并保留窗口", "⇧⌘ C"),
            .init("粘贴文字或图片", "⌘ V"),
            .init("移除图片", "⌫", "⌦"),
            .init("撤销清除", "⌘ Z"),
            .init("关闭快译", "Esc"),
            .init("保存常用译法", "↩"),
            .init("取消常用译法编辑", "Esc")
        ]),
        .init(title: "截屏翻译 · 取景", commands: [
            .init("暂停窗口吸附", "⌥", hold: true),
            .init("拖动时移动选区", "空格", hold: true),
            .init("取消截屏", "Esc")
        ]),
        .init(title: "截屏翻译 · 结果", commands: [
            .init("选择译图", "↑"),
            .init("选择译文", "↓"),
            .init("复制所选并关闭", "↩"),
            .init("复制所选并保留窗口", "⌘ C"),
            .init("直接复制译文", "⇧⌘ C"),
            .init("切换大图预览", "空格"),
            .init("对照原图", "⌥", hold: true),
            .init("展开或收起原文", "⌘ E"),
            .init("立即重译或应用译文修改", "⌘ ↩"),
            .init("编辑时换行", "⇧ ↩"),
            .init("返回或关闭截屏结果", "Esc")
        ]),
        .init(title: "文档翻译 · 文件", commands: [
            .init("添加文件", "⌘ O"),
            .init("显示或隐藏文件列表", "⌃⌘ S"),
            .init("移除列表中选定的文件", "⌫"),
            .init("开始翻译", "⌘ ↩"),
            .init("停止翻译", "⌘ ."),
            .init("导出", "⌘ S")
        ]),
        .init(title: "文档翻译 · 阅读与编辑", commands: [
            .init("目录与文件操作", "⇧⌘ O"),
            .init("查找原文和译文", "⌘ F"),
            .init("上一处匹配或差异", "⇧⌘ G"),
            .init("下一处匹配或差异", "⌘ G"),
            .init("查找下一处", "↩"),
            .init("关闭查找并返回原处", "Esc"),
            .init("放大文字", "⌘ ="),
            .init("缩小文字", "⌘ -"),
            .init("恢复默认字号", "⌘ 0"),
            .init("完成译文编辑", "⌘ ↩"),
            .init("取消译文编辑", "Esc")
        ]),
        .init(title: "翻译记录", commands: [
            .init("搜索会话", "⌘ F"),
            .init("刷新会话", "⌘ R"),
            .init("切换会话", "↑", "↓"),
            .init("在当前会话中查找", "⇧⌘ F"),
            .init("查找下一处", "↩"),
            .init("标记或取消重点", "⌘ D"),
            .init("切换阅读模式", "←", "→"),
            .init("保存字幕修改", "⌘ ↩"),
            .init("保存会话标题或发言者姓名", "↩"),
            .init("清空搜索、关闭查找或退出多选", "Esc"),
            .init("取消编辑", "Esc")
        ]),
        .init(title: "通用", commands: [
            .init("打开设置", "⌘ ,"),
            .init("切换设置侧栏页面", "↑", "↓"),
            .init("完成会前检查", "↩"),
            .init("保存术语库", "↩"),
            .init("取消保存术语库", "Esc"),
            .init("保存快捷键", "↩"),
            .init("保存并切换快捷键焦点", "Tab", "⇧ Tab"),
            .init("取消快捷键录入", "Esc"),
            .init("清空或退出快捷键搜索", "Esc"),
            .init("退出 EchoLens", "⌘ Q")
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
            "up": "↑", "down": "↓", "left": "←", "right": "→", "space": "空格",
            "return": "↩", "enter": "↩", "escape": "esc", "backspace": "⌫", "delete": "⌫"
        ][keys] ?? keys
    }

    func matchesText(_ value: String) -> Bool {
        Self.compact(value).contains(text)
    }

    func matchesKeys(_ value: String) -> Bool {
        let keys = Self.compact(value)
        let flags = keys.prefix(while: Self.symbols.contains)
        if key.isEmpty { return modifiers.isSubset(of: flags) }
        guard modifiers.isEmpty || modifiers == Set(flags) else { return false }
        let label = keys.dropFirst(flags.count)
        return label == key || (label == "delete" && key == "⌫")
    }

    private static func compact(_ value: String) -> String {
        value.lowercased().filter { !$0.isWhitespace }
            .replacingOccurrences(of: "回车", with: "↩")
            .replacingOccurrences(of: "退格", with: "⌫")
    }
}
