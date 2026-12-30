import Accessibility
import AppKit
import SwiftUI

struct QuickActionsView: View {
    let model: QuickActionsModel
    let showsPanelIcon: Bool
    let canUseOriginal: Bool
    let onReturn: (String?) -> Void
    let onPerform: (QuickActionsModel.Operation) -> Void
    let onFileAccess: (() -> Void)?

    @Environment(\.quickPanelStyle) private var style
    @State private var lastPointer = NSEvent.mouseLocation
    @State private var compact = false
    @State private var previewHeight: CGFloat = 124
    private let visibleRows = 5
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.colorSchemeContrast) private var contrast
    private let rowHeight: CGFloat = 40

    var body: some View {
        VStack(spacing: 0) {
            searchField
            if !model.isComposing {
                QuickPanelCard(bottom: 7) {
                    VStack(spacing: 0) {
                        if model.hasPreview, case .value(let value) = model.selection {
                            QuickValueRow(value: value, selected: true, logo: model.logo(for: .value(value))) {
                                onPerform(.activate)
                            }
                        } else if !model.results.isEmpty {
                            candidates
                            if case .value(let value) = model.selection, value.detail != nil,
                               value.text.contains(where: \.isNewline) || value.text.count > 60 {
                                pluginPreview(value.text)
                            } else if case .browser(let link) = model.selection, link.title.count > 60 {
                                pluginPreview(link.url.absoluteString)
                            }
                        }
                        if let message { notice(message) }
                    }
                }
            }
        }
        .onGeometryChange(for: Bool.self, of: { $0.size.width < 500 }) { compact = $0 }
        .onChange(of: model.configuration) { model.refreshIfNeeded() }
        .onChange(of: voiceOver ? announcement : nil, initial: true) { _, text in
            if let text { AccessibilityNotification.Announcement(text).post() }
        }
    }

    private var announcement: String? {
        guard !model.isComposing else { return nil }
        if let feedback = model.feedback { return feedback }
        guard let selection = model.selection else { return model.isSearching ? nil : message }
        return [String(selection.title.prefix(120)), subtitle(selection)]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func pluginPreview(_ text: String) -> some View {
        let reserved = message != nil && model.results.count >= visibleRows ? rowHeight : 0
        return ScrollView {
            Text(verbatim: text)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(style.previewText)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { height in
                    previewHeight = ceil(height)
                }
        }
        .id(model.selectedID)
        .frame(height: min(previewHeight, 124 - reserved))
        .scrollBounceBehavior(.basedOnSize)
        .background(style.module, in: .rect(cornerRadius: style.rowRadius))
    }

    private var searchField: some View {
        QuickPanelHeader(showsIcon: showsPanelIcon) {
            HStack(spacing: 8) {
                if model.showsSlash && !model.hasPreview {
                    Text(verbatim: "/")
                        .font(.system(size: style.fontSize + 2, weight: .semibold))
                        .foregroundStyle(style.accent)
                        .accessibilityHidden(true)
                }
                ZStack(alignment: .leading) {
                    if model.query.isEmpty {
                        Text(model.inputPrompt)
                            .font(.system(size: style.fontSize))
                            .foregroundStyle(style.placeholder)
                            .lineLimit(1)
                            .accessibilityHidden(true)
                    }
                    QuickTranslationInput(
                        text: model.query, focusRequest: model.focusRequest,
                        foreground: NSColor(style.text), caret: NSColor(style.accent),
                        onEdit: { text, composing, _ in model.edit(text, composing: composing) },
                        onPaste: { model.edit($0, composing: false) },
                        onPasteImage: {}, onPasteUnavailable: {}, onHeightChange: { _ in },
                        fontSize: style.fontSize, isSearch: true, prompt: model.inputPrompt
                    )
                    .frame(height: QuickTranslationInput.lineHeight(for: style.fontSize))
                }
                .frame(maxWidth: .infinity)
            }
        } controls: {
            Button { onReturn(nil) } label: { Text(verbatim: "esc") }
                .buttonStyle(QuickTranslationCommand(appearance: .selected))
                .accessibilityLabel(L10n.tr("返回快译"))
                .help(L10n.tr("返回快译"))
        }
    }

    private struct RowPosition: Equatable {
        let id: QuickAction.ID?
        let index: Int?
    }

    private var candidates: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.results) { action in
                        row(action)
                            .id(action.id)
                    }
                }
            }
            .frame(height: CGFloat(min(visibleRows, model.results.count)) * rowHeight)
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: RowPosition(id: model.selectedID, index: model.selectedIndex)) { _, position in
                if let id = position.id { scroll.scrollTo(id) }
            }
        }
    }

    private func row(_ action: QuickAction) -> some View {
        let selected = action.id == model.selectedID
        let detail = subtitle(action)
        return HStack(spacing: 8) {
            Button {
                if model.select(action.id) { onPerform(.activate) }
            } label: {
                QuickActionLabel(title: action.title, detail: detail, selected: selected, compact: compact) {
                    PluginLogoImage(logo: model.logo(for: action), size: 19) { icon(action) }
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(action.title + "  " + detail)
            if selected && action.canTranslate {
                Button {
                    if model.select(action.id) { onPerform(.enqueue) }
                } label: {
                    HStack(spacing: 5) {
                        if compact { Image(systemName: "text.badge.plus") }
                        else { Text(L10n.tr("加入待译")) }
                        Text(verbatim: "⌥↩")
                    }
                    .lineLimit(1)
                }
                .buttonStyle(QuickTranslationCommand())
                .accessibilityLabel(L10n.tr("加入待译"))
                .help(L10n.tr("加入待译"))
                .layoutPriority(2)
            }
        }
        .padding(.horizontal, 10)
        .background(selected ? style.selection : .clear, in: .rect(cornerRadius: style.rowRadius))
        .overlay {
            if selected && contrast == .increased {
                RoundedRectangle(cornerRadius: style.rowRadius).strokeBorder(style.accent, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .onContinuousHover { phase in
            guard case .active = phase, lastPointer != NSEvent.mouseLocation else { return }
            lastPointer = NSEvent.mouseLocation
            model.select(action.id)
        }
    }

    @ViewBuilder
    private func icon(_ action: QuickAction) -> some View {
        switch action {
        case .command(let command):
            let symbol = switch command {
            case .shot: "viewfinder"
            case .doc: "doc.text"
            case .history: "clock.arrow.circlepath"
            case .check: "checkmark.circle"
            case .settings: "gearshape"
            }
            Image(systemName: symbol).font(.system(size: 16))
        case .plugin(let command):
            Image(systemName: command.browserAction == nil ? "puzzlepiece.extension" : "globe").font(.system(size: 16))
        case .browser(let link):
            Image(systemName: link.action == .openURL ? "arrow.up.forward.square" : "magnifyingglass")
                .font(.system(size: 16))
        case .value(let value):
            QuickActionIconView(icon: value.icon, size: 19)
        case .local(let item):
            LocalIcon(url: item.url).equatable()
        }
    }

    private struct LocalIcon: View, Equatable {
        let url: URL

        var body: some View {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().scaledToFit()
        }
    }

    private func subtitle(_ action: QuickAction) -> String {
        switch action {
        case .command(let command): return "/" + command.rawValue
        case .browser(let link):
            return link.action == .openURL ? L10n.tr("用默认浏览器打开") : L10n.tr("谷歌搜索") + " · www.google.com"
        case .plugin(let command): return command.exampleCommand
        case .value(let value): return value.detail ?? ""
        case .local(let item):
            let parent = item.url.deletingLastPathComponent()
            if model.duplicateNames.contains(item.name) {
                return (parent.path as NSString).abbreviatingWithTildeInPath
            }
            return item.isApplication ? L10n.tr("应用程序") : parent.lastPathComponent
        }
    }

    private var message: String? {
        if let feedback = model.feedback { return feedback }
        if model.searchFailed { return L10n.tr("本机搜索暂不可用") }
        guard model.results.isEmpty else { return nil }
        return model.isSearching ? L10n.tr("正在搜索") : L10n.tr("未找到结果")
    }

    private func notice(_ message: String) -> some View {
        HStack {
            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(style.detail)
            Spacer()
            if model.showOriginal, model.offersFileAccess, let onFileAccess {
                Button(action: onFileAccess) {
                    if compact { Image(systemName: "lock.shield") }
                    else { Text(L10n.tr("文件权限…")) }
                }
                .buttonStyle(QuickTranslationCommand())
                .accessibilityLabel(L10n.tr("文件权限…"))
                .help(L10n.tr("本机文件搜索"))
            }
            if canUseOriginal && model.showOriginal {
                Button(L10n.tr("作为原文")) { onReturn(model.original) }
                    .buttonStyle(QuickTranslationCommand(appearance: .selected))
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: rowHeight)
    }
}

struct QuickActionLabel<Icon: View>: View {
    @Environment(\.quickPanelStyle) private var style
    let title: String
    let detail: String
    let selected: Bool
    let compact: Bool
    @ViewBuilder var icon: Icon

    var body: some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                             : AnyLayout(HStackLayout(spacing: 10))
        return HStack(spacing: 10) {
            icon
                .frame(width: 20, height: 20)
                .foregroundStyle(selected ? style.accent : style.icon)
                .accessibilityHidden(true)
            layout {
                Text(verbatim: title)
                    .font(.system(size: min(17, max(13, style.fontSize - 3)), weight: .medium))
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.system(size: compact ? 11 : 12))
                        .foregroundStyle(style.detail)
                        .truncationMode(.middle)
                        .frame(minWidth: compact ? 0 : 64, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
            if selected {
                Image(systemName: "return")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(style.accent)
                    .accessibilityHidden(true)
            }
        }
        .lineLimit(1)
        .frame(height: 40)
        .contentShape(Rectangle())
    }
}
