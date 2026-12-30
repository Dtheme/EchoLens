import AppKit
import SwiftUI

struct TranscriptReviewEntry: View {
    let entry: Caption
    let readingMode: TranscriptReadingMode
    let translationStatus: TranscriptTranslationStatus?
    let isCopied: Bool
    let isLast: Bool
    let isFindSelection: Bool
    let participant: TranscriptParticipant
    let speakerColor: SpeakerColorPreset
    let speakerChoices: [TranscriptParticipant]
    let onAssignSpeaker: ((String) -> Void)?
    let onAddSpeaker: (() -> Void)?
    let inlineEdit: TranscriptInlineEdit?
    let canStartEdit: Bool
    let onEdit: ((TranscriptInlineEditor.Field) -> Void)?
    let onSaveEdit: ((TranscriptArchiveChange) throws -> Void)?
    let onCloseEdit: () -> Void
    var onToggleStar: (() -> Void)? = nil
    let onCopy: (String) -> Void

    @State private var isHovered = false
    @State private var showsRevision = false
    @FocusState private var copyIsFocused: Bool
    @FocusState private var starIsFocused: Bool

    var body: some View {
        let translation = readingMode == .original ? nil : entry.readableTranslation
        let copyLabel = translation == nil ? L10n.tr("复制原文") : L10n.tr("复制译文")
        let showsCopy = isHovered || copyIsFocused || isCopied

        HStack(alignment: .top, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text(EchoFormatters.timeString(from: entry.startedAt))
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(HistoryPalette.muted)
                speakerLabel

                if entry.isOverlapSupplement {
                    Text(L10n.tr("%@，待核对", Caption.overlapSupplementLabel))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(HistoryPalette.muted)
                }
                if entry.isRecognitionIncomplete {
                    Text(Caption.recognitionIncompleteLabel)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(HistoryPalette.muted)
                }

                Button {
                    onCopy(translation ?? entry.original)
                } label: {
                    Text(isCopied ? L10n.tr("已复制") : copyLabel)
                        .opacity(showsCopy ? 1 : 0)
                }
                .buttonStyle(SessionTextCommandStyle())
                .focused($copyIsFocused)
                .allowsHitTesting(showsCopy)
                .accessibilityHidden(!showsCopy)
                .accessibilityLabel(L10n.tr("%@（%@）", copyLabel, participant.name))
                .accessibilityValue(isCopied ? L10n.tr("已复制") : "")

                if let onToggleStar {
                    let showsStar = entry.starred || isHovered || starIsFocused
                    Button(action: onToggleStar) {
                        HStack(spacing: 4) {
                            Image(systemName: entry.starred ? "star.fill" : "star")
                                .font(.system(size: 10, weight: .semibold))
                            Text(entry.starred ? L10n.tr("重点") : L10n.tr("标记"))
                        }
                        .foregroundStyle(entry.starred ? HistoryPalette.bookmark : HistoryPalette.muted)
                    }
                    .buttonStyle(SessionTextCommandStyle())
                    .focused($starIsFocused)
                    .opacity(showsStar ? 1 : 0)
                    .allowsHitTesting(showsStar)
                    .accessibilityHidden(!showsStar)
                    .accessibilityLabel(entry.starred ? L10n.tr("取消重点标记") : L10n.tr("标记为重点"))
                    .help(entry.starred ? L10n.tr("取消重点标记") : L10n.tr("标记为重点（⌘D 标记最新一条）"))
                }
            }
            .frame(width: 91, alignment: .leading)

            transcriptText(translation: translation)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
        .background(isFindSelection ? HistoryPalette.accentWash : .clear, in: .rect(cornerRadius: PanelMetrics.tileRadius))
        .overlay(alignment: .leading) {
            if entry.starred {
                // Bookmark ribbon sits in the gutter, outside the text column, so reading rhythm is unchanged.
                RoundedRectangle(cornerRadius: 1.25)
                    .fill(HistoryPalette.bookmark)
                    .frame(width: 2.5)
                    .padding(.vertical, 14)
                    .padding(.leading, 3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) {
            if !isLast {
                PanelHairline(leadingInset: 12, trailingInset: 12, color: HistoryPalette.line.opacity(0.72))
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onChange(of: entry.recordedOriginal) { _, original in
            if original == nil { showsRevision = false }
        }
        .contextMenu {
            if inlineEdit == nil {
                if let onEdit, canStartEdit {
                    Button(L10n.tr("编辑原文"), systemImage: "pencil") { onEdit(.original) }
                    Button(L10n.tr("编辑译文")) { onEdit(.translation) }
                    Divider()
                }
                Button(L10n.tr("复制原文")) { onCopy(entry.original) }
                if let translation { Button(L10n.tr("复制译文")) { onCopy(translation) } }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text(copyLabel)) { onCopy(translation ?? entry.original) }
        .accessibilityActions {
            if let onEdit, canStartEdit {
                Button(L10n.tr("编辑原文")) { onEdit(.original) }
                Button(L10n.tr("编辑译文")) { onEdit(.translation) }
            }
            if let onToggleStar { Button(entry.starred ? L10n.tr("取消重点标记") : L10n.tr("标记为重点"), action: onToggleStar) }
        }
    }

    @ViewBuilder
    private var speakerLabel: some View {
        if let onAssignSpeaker, let onAddSpeaker {
            Menu {
                ForEach(speakerChoices, id: \.id) { choice in
                    let selected = choice.id == participant.id
                    let title = choice.menuTitle(in: speakerChoices)
                    Button(selected ? L10n.tr("%@（当前）", title) : title) { onAssignSpeaker(choice.id) }
                        .disabled(selected)
                }
                Divider()
                Button(L10n.tr("新增发言者…"), action: onAddSpeaker)
            } label: {
                HistorySpeakerName(name: participant.name, color: speakerColor, isEditable: true)
                    .lineLimit(2)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .help(L10n.tr("标注本条字幕的发言者"))
            .accessibilityLabel(L10n.tr("标注本条字幕的发言者"))
            .accessibilityValue(participant.name)
        } else {
            HistorySpeakerName(name: participant.name, color: speakerColor)
                .lineLimit(2)
                .help(participant.name)
        }
    }

    private func transcriptText(translation: String?) -> some View {
        let showsOriginal = translation == nil || readingMode == .bilingual || inlineEdit?.field == .original
        let editingTranslation = inlineEdit?.field == .translation

        return VStack(alignment: .leading, spacing: 10) {
            if editingTranslation {
                inlineEditor(fontSize: 18)
            } else if let translation {
                Text(translation)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(HistoryPalette.ink)
                    .lineSpacing(6)
                    .textSelection(.enabled)
                    .accessibilityLabel(L10n.tr("译文：%@", translation))
                    .frame(maxWidth: .infinity, alignment: .leading)
                if entry.translationNeedsRefresh {
                    Text(L10n.tr("译文待重译"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(HistoryPalette.speakerInk(.amber))
                }
            }

            if showsOriginal {
                originalBlock(companion: translation != nil || editingTranslation)
            }

            if !editingTranslation && translation == nil && readingMode != .original {
                if let translationStatus {
                    Text(translationStatus.title)
                        .font(.system(size: 12))
                        .foregroundStyle(HistoryPalette.muted)
                } else if readingMode == .translation {
                    Text(L10n.tr("暂无译文"))
                        .font(.system(size: 12))
                        .foregroundStyle(HistoryPalette.muted)
                }
            }
            if let note = entry.starNote, entry.starred {
                Text(note)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(HistoryPalette.bookmark)
                    .textSelection(.enabled)
                    .accessibilityLabel(L10n.tr("重点备注：%@", note))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func originalBlock(companion: Bool) -> some View {
        let isEditingOriginal = inlineEdit?.field == .original
        let fontSize: CGFloat = companion ? 15 : 18

        return HStack(alignment: .top, spacing: companion ? 10 : 8) {
            if isEditingOriginal {
                inlineEditor(fontSize: fontSize)
            } else {
                originalText
                    .font(.system(size: fontSize))
                    .foregroundStyle(companion ? HistoryPalette.sourceInk : HistoryPalette.ink)
                    .lineSpacing(companion ? 5 : 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if entry.recordedOriginal != nil { revisionButton }
            }
        }
        .padding(.horizontal, companion ? 8 : 0)
        .padding(.vertical, companion ? 5 : 0)
        .background(companion && !isEditingOriginal ? EchoPanelPalette.controlFill : .clear,
                    in: .rect(cornerRadius: 7))
    }

    @ViewBuilder
    private func inlineEditor(fontSize: CGFloat) -> some View {
        if let inlineEdit, let onSaveEdit {
            TranscriptInlineEditor(edit: inlineEdit, fontSize: fontSize, onSave: onSaveEdit, onClose: onCloseEdit)
        }
    }

    private var revisionButton: some View {
        Button(L10n.tr("修改记录")) { showsRevision.toggle() }
            .buttonStyle(SessionTextCommandStyle())
            .background(showsRevision ? HistoryPalette.accentWash : .clear, in: .rect(cornerRadius: 6))
            .help(showsRevision ? L10n.tr("收起原文修改记录") : L10n.tr("显示原文修改记录"))
            .accessibilityValue(showsRevision ? L10n.tr("已展开") : L10n.tr("已收起"))
    }

    @ViewBuilder
    private var originalText: some View {
        let text = Text(annotatedOriginal)
        let accessibilityLabel = showsRevision && entry.recordedOriginal != nil
            ? L10n.tr("原文修改记录。原为%@，改为%@", entry.recordedOriginal ?? "", entry.original)
            : L10n.tr("原文：%@", entry.original)

        if let onEdit, canStartEdit {
            Button {
                onEdit(.original)
            } label: {
                text
                    .multilineTextAlignment(.leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint(L10n.tr("编辑原文"))
        } else {
            text
                .textSelection(.enabled)
                .accessibilityLabel(accessibilityLabel)
        }
    }

    private var annotatedOriginal: AttributedString {
        guard showsRevision, let recordedOriginal = entry.recordedOriginal else {
            return AttributedString(entry.original)
        }
        var text = AttributedString()
        var lastRemovedCharacter: Character?
        for run in TranscriptTextDiff.runs(from: recordedOriginal, to: entry.original) {
            var part = AttributedString(run.text)
            switch run.kind {
            case .unchanged:
                break
            case .removed:
                part.strikethroughStyle = .single
                part.foregroundColor = HistoryPalette.speakerInk(.coral)
            case .inserted:
                if lastRemovedCharacter?.isCased == true, run.text.first?.isCased == true {
                    text.append(AttributedString("\u{2009}"))
                }
                part.foregroundColor = HistoryPalette.speakerInk(.emerald)
                part.backgroundColor = HistoryPalette.revisionWash
            }
            text.append(part)
            lastRemovedCharacter = run.kind == .removed ? run.text.last : nil
        }
        return text
    }
}
