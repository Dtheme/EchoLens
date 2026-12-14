import SwiftUI

enum DocumentReadingMode: String, CaseIterable {
    case parallel = "双栏"
    case interleaved = "逐段"
    case translation = "译文"
    case original = "原文"

    var symbol: String {
        switch self {
        case .parallel: "rectangle.split.2x1"
        case .interleaved: "rectangle.split.1x2"
        case .translation: "character.book.closed"
        case .original: "doc.plaintext"
        }
    }

    func resolved(width: CGFloat, hasTranslation: Bool, fontSize: Double) -> Self {
        if !hasTranslation { return .original }
        if self == .parallel, width < max(820, fontSize * 47) { return .interleaved }
        return self
    }
}

struct DocumentTypography: Equatable {
    let size: Double
    let serif: Bool
    let translationFirst: Bool
    let spacious: Bool
}

struct DocumentReadingRow: View {
    let segment: TranslationSegment
    let isMarkdown: Bool
    let mode: DocumentReadingMode
    let style: DocumentTypography
    let warning: String?
    let query: String
    let marked: Bool
    let pinned: Bool
    let canEdit: Bool
    let isEditing: Bool
    @Binding var draft: String
    @Binding var hoveringID: Int?
    let onPin: () -> Void
    let onEdit: () -> Void
    let onSave: () -> Void
    let onRestore: () -> Void
    let onCancel: () -> Void
    @State private var hovered = false
    @FocusState private var editing: Bool

    private var paired: Bool { segment.translatedText != nil }
    private var focused: Bool { marked || pinned || isEditing }
    private var showsBoth: Bool { mode == .interleaved || focused || warning != nil }
    private var inset: CGFloat { mode == .parallel ? 34 : 42 }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if segment.timeRangeLabel != nil || segment.usedOCR || segment.pageNumber != nil ||
                segment.speaker != nil || (!segment.kind.isHeading && segment.kind.badgeLabel != nil) {
                metadata
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(EchoPanelPalette.warning)
            }
            if mode == .parallel {
                HStack(alignment: .top, spacing: 0) {
                    prose(segment.sourceText, original: true)
                    marker
                    translation
                }
            } else {
                VStack(alignment: .leading, spacing: 7) {
                    if showsBoth && (paired || isEditing) {
                        if style.translationFirst && !isEditing {
                            translation
                            prose(segment.sourceText, original: true, secondary: true)
                        } else {
                            prose(segment.sourceText, original: true, secondary: true)
                            translation
                        }
                    } else if mode == .translation && paired {
                        translation
                    } else {
                        if mode == .translation && !paired {
                            Text("待译 · 原文").font(.caption).foregroundStyle(EchoPanelPalette.warning)
                        }
                        prose(segment.sourceText, original: true)
                    }
                }
                .overlay(alignment: .topLeading) { marker.offset(x: -inset) }
            }
        }
        .padding(.horizontal, inset)
        .padding(.vertical, style.spacious ? 13 : 9)
        .background {
            if hovered || focused {
                RoundedRectangle(cornerRadius: 9)
                    .fill(focused ? EchoPanelPalette.selectionFill.opacity(0.65) : EchoPanelPalette.rowHover.opacity(0.56))
            }
        }
        .overlay(alignment: .topTrailing) {
            if !isEditing && (segment.isUserEdited || (canEdit && (hovered || focused || warning != nil))) {
                Button(action: onEdit) {
                    Image(systemName: segment.isUserEdited ? "pencil.circle.fill" : "pencil")
                        .font(.system(size: 14))
                        .foregroundStyle(EchoPanelPalette.liveDot)
                        .frame(width: inset, height: 40)
                }
                .buttonStyle(.plain)
                .disabled(!canEdit)
                .accessibilityLabel("编辑第 \(segment.ordinal) 段译文")
                .help(segment.isUserEdited ? "编辑已校订的译文" : "编辑译文")
            }
        }
        .padding(.top, segment.kind.isHeading && segment.ordinal != 1 ? 16 : 0)
        .contentShape(Rectangle())
        .onHover { inside in
            hovered = inside
            if inside { hoveringID = segment.id }
            else if hoveringID == segment.id { hoveringID = nil }
        }
        .onDisappear { if hoveringID == segment.id { hoveringID = nil } }
        .contextMenu {
            Button(pinned ? "取消定位" : "定位并对照此段", action: onPin)
            if canEdit { Button("编辑译文…", action: onEdit) }
            Divider()
            Button("复制原文") { copy(segment.sourceText) }
            if let translated = segment.translatedText {
                Button("复制译文") { copy(translated) }
                Button("复制双语") { copy(segment.sourceText + "\n" + translated) }
            }
        }
        .accessibilityAction(named: "编辑译文") { if canEdit { onEdit() } }
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private var marker: some View {
        Button(action: onPin) {
            Text("\(segment.ordinal)")
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .minimumScaleFactor(0.7)
                .lineLimit(1)
                .foregroundStyle(focused || hovered ? EchoPanelPalette.liveDot : EchoPanelPalette.detailInk.opacity(0.76))
                .frame(width: 35, height: 22)
                .background(EchoPanelPalette.surface, in: .capsule)
                .overlay {
                    if focused || hovered { Capsule().stroke(EchoPanelPalette.liveDot.opacity(0.55)) }
                }
                .frame(width: mode == .parallel ? 64 : inset)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("第 \(segment.ordinal) 段，\(pinned ? "取消定位" : "定位对照")")
        .help(pinned ? "取消定位" : "定位这段，同时查看原文和译文")
    }

    private var metadata: some View {
        HStack(spacing: 10) {
            if let timing = segment.timeRangeLabel { Text(timing).monospacedDigit() }
            if let speaker = segment.speaker, !speaker.isEmpty { Text(speaker).bold() }
            if let page = segment.pageNumber {
                Text("第 \(page) 页 · 第 \(segment.paragraphInPage ?? segment.ordinal) 段")
            }
            if segment.usedOCR { Text("OCR") }
            if !segment.kind.isHeading, let kind = segment.kind.badgeLabel { Text(kind) }
        }
        .font(.caption).foregroundStyle(EchoPanelPalette.liveDot)
    }

    private func prose(_ text: String, original: Bool, secondary: Bool = false) -> some View {
        DocumentProse(text: text, isMarkdown: isMarkdown, query: query,
                      level: segment.kind.headingLevel, style: style, secondary: secondary,
                      original: original && (mode == .parallel || secondary))
            .equatable()
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var translation: some View {
        if isEditing {
            VStack(alignment: .leading, spacing: 10) {
                TextField("输入译文", text: $draft, axis: .vertical)
                    .font(.system(size: style.size))
                    .lineLimit(2...10)
                    .textFieldStyle(.plain)
                    .focused($editing)
                    .padding(10)
                    .background(EchoPanelPalette.surface, in: .rect(cornerRadius: 7))
                    .onAppear { editing = true }
                    .onExitCommand(perform: onCancel)
                HStack {
                    Button("完成", action: onSave)
                        .buttonStyle(.borderedProminent)
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("取消", action: onCancel)
                    if let original = segment.engineTranslatedText, original != draft || segment.isUserEdited {
                        Button("还原机器译文", action: onRestore)
                    }
                }.controlSize(.small)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        } else if let text = segment.translatedText {
            prose(text, original: false)
        } else {
            Text("待译").font(.callout).foregroundStyle(.secondary)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct DocumentProse: View, Equatable {
    let text: String
    let isMarkdown: Bool
    let query: String
    let level: Int
    let style: DocumentTypography
    let secondary: Bool
    let original: Bool

    private var size: Double {
        let base = style.size - (secondary ? 1.5 : 0)
        switch level {
        case 1: return base * 1.65
        case 2: return base * 1.34
        case 3...6: return base * 1.16
        default: return base
        }
    }

    var body: some View {
        Text(Self.render(text, markdown: isMarkdown, query: query))
            .font(.system(size: size, weight: level == 0 ? .regular : .semibold,
                          design: style.serif ? .serif : .default))
            .foregroundStyle(original ? EchoPanelPalette.consoleInk : EchoPanelPalette.consoleTitle)
            .lineSpacing(size * (style.spacious ? 0.43 : 0.29))
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .accessibilityAddTraits(level > 0 ? .isHeader : [])
    }

    static func render(_ text: String, markdown: Bool, query: String) -> AttributedString {
        var result: AttributedString
        if markdown, text.utf8.count <= 16_384, text.contains(where: { "*~_[`".contains($0) }),
           var parsed = try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)),
           !parsed.characters.isEmpty {
            parsed.link = nil
            result = parsed
        } else {
            result = AttributedString(text)
        }
        guard !query.isEmpty else { return result }
        var start = result.startIndex
        while start < result.endIndex,
              let range = result[start...].range(of: query, options: [.caseInsensitive], locale: .current),
              !range.isEmpty {
            result[range].backgroundColor = Color.yellow.opacity(0.48)
            start = range.upperBound
        }
        return result
    }
}
