import SwiftUI

struct SavedPhraseButton: View {
    @Environment(\.quickPanelStyle) private var style
    let book: QuickPhrasebook
    let original: String
    let result: QuickTextTranslation.Result
    let onFailure: (String) -> Void
    var asMenuItem = false

    var body: some View {
        let request = result.request(for: original)
        let entry = book.entry(for: request)
        let identical = entry?.translation == result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = identical ? L10n.tr("移除常用译法") : L10n.tr("保存为常用译法")
        Button {
            do {
                if let entry {
                    guard identical else {
                        onFailure(L10n.tr("已保存其他译法"))
                        return
                    }
                    try book.remove(entry.id)
                } else {
                    try book.save(request, translation: result.text)
                }
            } catch {
                onFailure(error.localizedDescription)
            }
        } label: {
            if asMenuItem {
                Label(title, systemImage: identical ? "bookmark.fill" : "bookmark")
            } else {
                Image(systemName: identical ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(identical ? style.accent : style.icon)
                    .frame(width: 18, height: 18)
            }
        }
        .buttonStyle(QuickTranslationCommand())
        .accessibilityLabel(title)
        .help(identical ? title : L10n.tr("存入本机常用译法"))
    }
}

struct TranslationReviewNote: View, Equatable {
    let original: String
    let translation: String
    var warningColor = EchoPanelPalette.warning

    var body: some View {
        if let message = TranslationReview.warning(source: original, translation: translation) {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(warningColor)
                .lineLimit(1)
                .padding(.top, 5)
                .help(message)
        }
    }
}

struct SavedPhrasesSettings: View {
    @Bindable var book: QuickPhrasebook
    @State private var presented = false

    var body: some View {
        LabeledContent(L10n.tr("常用译法")) {
            HStack(spacing: 8) {
                Button(L10n.tr("管理（%@）…", "\(book.entries.count)")) { presented = true }
                Toggle(L10n.tr("优先使用常用译法"), isOn: $book.enabled)
                    .toggleStyle(EchoSwitchStyle(showsLabel: false))
            }
        }
        .sheet(isPresented: $presented) { SavedPhrasesView(book: book) }
    }
}

struct SavedPhrasesView: View {
    let book: QuickPhrasebook
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var editing: QuickPhrasebook.Entry?
    @State private var removing: QuickPhrasebook.Entry?
    @State private var note: String?

    private var matches: [QuickPhrasebook.Entry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return book.entries.filter {
            term.isEmpty || $0.original.localizedCaseInsensitiveContains(term)
                || $0.translation.localizedCaseInsensitiveContains(term)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L10n.tr("常用译法")).font(.title2.bold()).foregroundStyle(EchoPanelPalette.consoleTitle)
                Text("\(book.entries.count) / \(QuickPhrasebook.maximumCount)")
                    .font(.callout.monospacedDigit()).foregroundStyle(EchoPanelPalette.detailInk)
                Spacer()
                if editing == nil {
                    Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.defaultAction)
                        .buttonStyle(EchoButtonStyle(.prominent))
                }
            }
            if let error = note ?? book.readError?.localizedDescription {
                Text(error).foregroundStyle(EchoPanelPalette.warning)
            }
            if let entry = editing {
                editor(entry)
            } else {
                TextField(L10n.tr("搜索原文或译文"), text: $query)
                    .textFieldStyle(.roundedBorder).disabled(book.entries.isEmpty)
                let results = matches
                if results.isEmpty {
                    ContentUnavailableView(
                        book.entries.isEmpty ? L10n.tr("暂无常用译法") : L10n.tr("无匹配结果"),
                        systemImage: book.entries.isEmpty ? "bookmark" : "magnifyingglass"
                    )
                } else {
                    List(results) { entry in
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(entry.source.displayName) → \(entry.target.displayName)")
                                    .font(.caption.weight(.medium)).foregroundStyle(EchoPanelPalette.liveDot)
                                Text(entry.original).lineLimit(2).foregroundStyle(EchoPanelPalette.detailInk)
                                Text(entry.translation).lineLimit(2).fontWeight(.medium)
                                    .foregroundStyle(EchoPanelPalette.consoleTitle)
                            }
                            .textSelection(.enabled)
                            Spacer()
                            Button(L10n.tr("编辑")) { note = nil; editing = entry }
                            Button(L10n.tr("删除"), systemImage: "trash") { removing = entry }
                                .labelStyle(.iconOnly).help(L10n.tr("删除这条译法"))
                        }
                        .buttonStyle(.borderless)
                        .padding(.vertical, 6)
                        .listRowBackground(Color.clear)
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .background(EchoPanelPalette.module, in: .rect(cornerRadius: 12))
                }
            }
        }
        .padding(22)
        .frame(width: 540, height: 440, alignment: .topLeading)
        .echoWorkspaceStyle()
        .alert(L10n.tr("删除这条常用译法？"), isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { entry in
            Button(L10n.tr("取消"), role: .cancel) {}
            Button(L10n.tr("删除"), role: .destructive) {
                do { try book.remove(entry.id) } catch { note = error.localizedDescription }
            }
        } message: { entry in Text(String(entry.original.prefix(120))) }
    }

    private func editor(_ entry: QuickPhrasebook.Entry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(entry.source.displayName) → \(entry.target.displayName)").foregroundStyle(.secondary)
            ScrollView {
                Text(entry.original).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 96)
            Divider()
            Text(L10n.tr("编辑译文")).font(.headline)
            TextEditor(text: Binding(get: { editing?.translation ?? "" }, set: { editing?.translation = $0 }))
                .font(.body).accessibilityLabel(L10n.tr("常用译文"))
            HStack {
                Text("\(entry.translation.count) / 1,000").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button(L10n.tr("取消")) { note = nil; editing = nil }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("保存")) {
                    do {
                        let request = QuickTextTranslation.Request(text: entry.original, source: entry.source, target: entry.target)
                        try book.save(request, translation: entry.translation)
                        note = nil
                        editing = nil
                    } catch { note = error.localizedDescription }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(entry.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || entry.translation.count > 1_000)
            }
        }
    }
}
