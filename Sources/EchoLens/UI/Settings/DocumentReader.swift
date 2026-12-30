import SwiftUI

struct DocumentReader: View {
    struct Edit {
        let segmentID: Int
        let caret: Int
    }

    let document: DocumentTranslationView.QueuedDocument
    let segments: [TranslationSegment]
    @Binding var readingMode: DocumentReadingMode
    @Binding var edit: Edit?
    let isBusy: Bool
    let isTranslating: Bool
    let startingID: Int?
    let remember: (Int) -> Void
    let onRemove: () -> Void
    let onReveal: () -> Void
    let onEdit: (Int, String?) -> TranslationSegment?

    @AppStorage("documentReader.fontSize") private var fontSize = 17.0
    @AppStorage("documentReader.serif") private var serif = true
    @AppStorage("documentReader.spacious") private var spacious = false
    @AppStorage("documentReader.translationFirst") private var translationFirst = false
    @State private var index = DocumentReadingIndex()
    @State private var topID: Int?
    @State private var atEnd = false
    @State private var pinned: Int?
    @State private var showsOutline = false
    @State private var showsPDF = false
    @State private var page = 1
    @State private var draft = ""
    @State private var revision = 0
    @State private var excursionOrigin: Int?
    @State private var tool: Tool?
    @State private var review: DocumentReview?
    @State private var query = ""
    @State private var matchedTerm = ""
    @State private var matches: [Int] = []
    @State private var cursor = 0
    @State private var searching = false
    @State private var hoveringID: Int?
    @State private var optionHeld = false
    @State private var peekAbove = false
    @State private var narrowColumns = false
    @FocusState private var searchFocused: Bool

    private enum Tool { case search, review }
    private struct SearchRequest: Equatable {
        let query: String
        let translating: Bool
        let revision: Int
    }

    private var style: DocumentTypography {
        DocumentTypography(size: fontSize, serif: serif, translationFirst: translationFirst, spacious: spacious)
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var resultCount: Int { tool == .review ? review?.flagged.count ?? 0 : matches.count }
    private var resultID: Int? {
        if tool == .review {
            guard let review, review.flagged.indices.contains(cursor) else { return nil }
            return review.flagged[cursor].id
        }
        return tool == .search && matches.indices.contains(cursor) ? matches[cursor] : nil
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let failure = document.translationFailure {
                Label(failure, systemImage: "exclamationmark.circle")
                    .foregroundStyle(EchoPanelPalette.warning).padding(10).textSelection(.enabled)
            }
            if let tool {
                toolBar(tool)
                Divider()
            }
            HSplitView {
                if showsPDF {
                    OriginalPDFPreview(url: document.url, targetPageNumber: page) { target in
                        page = target
                        if edit == nil, let id = index.firstSegment(onPage: target) { topID = id }
                    }
                    .frame(minWidth: 206, idealWidth: 400)
                }
                GeometryReader { proxy in
                    let mode = readingMode.resolved(width: proxy.size.width, hasTranslation: document.canExport,
                                                    fontSize: fontSize)
                    readingSurface(mode: mode)
                        .onGeometryChange(for: Bool.self) { geometry in
                            DocumentReadingMode.parallel.resolved(width: geometry.size.width, hasTranslation: true,
                                                                  fontSize: fontSize) != .parallel
                        } action: { narrowColumns = $0 }
                        .onContinuousHover { phase in
                            if case .active(let point) = phase {
                                let above = point.y > proxy.size.height / 2
                                if above != peekAbove { peekAbove = above }
                            }
                        }
                        .overlay(alignment: peekAbove ? .top : .bottom) {
                            if optionHeld, edit == nil, mode == .original || mode == .translation,
                               let hoveringID, let i = index.position(for: hoveringID),
                               let translated = segments[i].translatedText {
                                glance(mode == .original ? translated : segments[i].sourceText,
                                       title: mode == .original ? L10n.tr("译文") : L10n.tr("原文"), ordinal: segments[i].ordinal)
                            }
                        }
                }.frame(minWidth: 300)
            }
            .onModifierKeysChanged(mask: .option) { _, keys in optionHeld = keys.contains(.option) }
            Divider()
            DocumentScrubber(segments: segments, index: index, topID: $topID, atEnd: atEnd, pinned: pinned)
        }
        .task {
            if let startingID { topID = startingID }
            if let result = try? await DocumentReadingIndex.build(segments), !Task.isCancelled {
                index = result
            }
        }
        .task(id: SearchRequest(query: tool == .search ? term : "", translating: isTranslating, revision: revision)) {
            guard tool == .search else { return }
            let updatedTerm = matchedTerm != term
            if updatedTerm {
                matches = []
                cursor = 0
            }
            searching = !term.isEmpty
            guard searching else { matchedTerm = ""; return }
            do {
                try await Task.sleep(for: .milliseconds(150))
                let hits = try await DocumentReadingIndex.matches(segments, query: term)
                try Task.checkCancellation()
                let previous = resultID
                matches = hits
                matchedTerm = term
                cursor = previous.flatMap { hits.firstIndex(of: $0) } ?? min(cursor, max(0, hits.count - 1))
                searching = false
                if updatedTerm, edit == nil, let id = hits.first { topID = id }
            } catch { return }
        }
        .task(id: tool) {
            guard tool == .review else { return }
            if let result = try? await DocumentReview.scan(segments), !Task.isCancelled {
                review = result
                if let first = result.flagged.first { topID = first.id }
            }
        }
        .onChange(of: isBusy) {
            if isBusy && tool == .review { closeTool(returnToOrigin: true) }
        }
        .onDisappear { if let topID { remember(topID) } }
    }

    private func glance(_ text: String, title: String, ordinal: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(title)  \(ordinal)").font(.callout.bold())
                .foregroundStyle(EchoPanelPalette.liveDot)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(DocumentProse.render(text, markdown: document.format == .md, query: ""))
                .font(.system(size: min(18, fontSize), design: serif ? .serif : .default))
                .lineLimit(5).lineSpacing(4)
        }
        .padding(18).frame(maxWidth: 744)
        .background(EchoPanelPalette.surface, in: .rect(cornerRadius: 14))
        .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(EchoPanelPalette.liveDot.opacity(0.5)) }
        .shadow(color: .black.opacity(0.18), radius: 12, y: 5)
        .padding(14).allowsHitTesting(false)
    }

    private var header: some View {
        HStack(spacing: 14) {
            Button { showsOutline.toggle() } label: {
                HStack(spacing: 10) {
                    Image(systemName: "list.bullet.indent")
                        .font(.system(size: 16, weight: .medium)).foregroundStyle(EchoPanelPalette.liveDot)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Text(document.url.lastPathComponent)
                                .font(.system(size: 14, weight: .semibold))
                                .truncationMode(.middle)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                        HStack(spacing: 6) {
                            if isTranslating {
                                ProgressView(value: document.progressFraction).progressViewStyle(.circular).controlSize(.mini)
                                Text(L10n.tr("翻译中 %@ / %@", "\(document.completedSegments)", "\(segments.count)"))
                                if let eta = document.estimatedRemainingSeconds, eta >= 1,
                                   let value = Int(exactly: ceil(eta < 60 ? eta : eta / 60)) {
                                    ViewThatFits(in: .horizontal) {
                                        Text(eta < 60 ? L10n.tr("约 %@ 秒", "\(value)") : L10n.tr("约 %@ 分钟", "\(value)"))
                                        Color.clear.frame(width: 0, height: 0)
                                    }
                                }
                            } else {
                                if document.isTranslated {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(EchoPanelPalette.liveDot)
                                }
                                if let pair = document.resolvedPairLabel { Text(pair).fixedSize() }
                                if let pages = document.ast?.pageCount { Text(L10n.tr("%@ 页", "\(pages)")) }
                                if document.canExport && !document.isTranslated {
                                    Text(L10n.tr("已译 %@ / %@", "\(document.completedSegments)", "\(segments.count)"))
                                } else {
                                    let count = document.format.isSubtitle
                                        ? L10n.tr("%@ 条字幕", "\(segments.count)") : L10n.tr("%@ 段", "\(segments.count)")
                                    ViewThatFits(in: .horizontal) {
                                        Text(count)
                                        Label("\(segments.count)", systemImage: document.format.isSubtitle ? "captions.bubble" : "paragraphsign")
                                        Color.clear.frame(width: 0, height: 0)
                                    }
                                    .accessibilityLabel(count)
                                    .help(count)
                                }
                            }
                        }
                        .font(.caption.monospacedDigit()).foregroundStyle(EchoPanelPalette.detailInk)
                    }
                }.lineLimit(1).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L10n.tr("目录与文件操作 (⌘⇧O)"))
            .frame(minWidth: 146, alignment: .leading)
            .keyboardShortcut("o", modifiers: [.command, .shift])
            .popover(isPresented: $showsOutline, arrowEdge: .bottom) { outline }
            Spacer(minLength: 0)
            if document.canExport {
                ViewThatFits(in: .horizontal) {
                    modes(iconsOnly: false)
                    modes(iconsOnly: true)
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: 14) {
                if document.format == .pdf {
                    icon("doc.richtext", label: L10n.tr("对照 PDF 原稿"), active: showsPDF) {
                        showsPDF.toggle()
                        if showsPDF, let topID, let position = index.position(for: topID) {
                            page = segments[position].pageNumber ?? 1
                        }
                    }
                }
                if document.canExport {
                    icon("checklist", label: L10n.tr("核对译文"), active: tool == .review) { toggle(.review) }
                        .disabled(isBusy)
                }
                icon("magnifyingglass", label: L10n.tr("查找原文和译文 (⌘F)"), active: tool == .search) {
                    if tool == .search { searchFocused = true }
                    else { toggle(.search) }
                }
                .keyboardShortcut("f", modifiers: .command)
                typeMenu
            }.fixedSize()
        }
        .padding(.horizontal, 20)
        .frame(height: 62)
    }

    private func icon(_ symbol: String, label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                .foregroundStyle(active ? EchoPanelPalette.liveDot : EchoPanelPalette.iconInk)
                .frame(width: 24, height: 28)
                .background(active ? EchoPanelPalette.selectionFill : Color.clear, in: .rect(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label).help(label)
    }

    private func modes(iconsOnly: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(DocumentReadingMode.allCases, id: \.self) { option in
                Button {
                    readingMode = option
                    pinned = nil
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: option.symbol)
                        if !iconsOnly { Text(option == .parallel && narrowColumns ? L10n.tr("自动") : option.title) }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, iconsOnly ? 7 : 10)
                    .frame(height: 27)
                    .foregroundStyle(readingMode == option ? EchoPanelPalette.switchInk : EchoPanelPalette.detailInk)
                    .background(readingMode == option ? EchoPanelPalette.switchFill : Color.clear, in: .capsule)
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .help(option == .parallel ? L10n.tr("左右对照，窄窗自动切换为逐段对照") : option.title)
                .accessibilityLabel(option.title)
                .accessibilityAddTraits(readingMode == option ? .isSelected : [])
            }
        }
        .padding(3).background(EchoPanelPalette.controlFill, in: .capsule)
        .fixedSize()
    }

    private var typeMenu: some View {
        Menu {
            Button(L10n.tr("放大文字")) { fontSize += 1 }
                .keyboardShortcut("=", modifiers: .command).disabled(fontSize >= 26)
            Button(L10n.tr("缩小文字")) { fontSize -= 1 }
                .keyboardShortcut("-", modifiers: .command).disabled(fontSize <= 13)
            Button(L10n.tr("恢复默认字号（当前 %@）", "\(Int(fontSize))")) { fontSize = 17 }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
            Toggle(L10n.tr("衬线字体"), isOn: $serif)
            Toggle(L10n.tr("宽松行距"), isOn: $spacious)
            Toggle(L10n.tr("逐段对照时译文在上"), isOn: $translationFirst)
        } label: {
            Image(systemName: "textformat").font(.system(size: 16, weight: .medium))
                .frame(width: 26, height: 28)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help(L10n.tr("阅读排版")).accessibilityLabel(L10n.tr("阅读排版"))
    }

    private var outline: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("文档目录")).font(.headline)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(index.entries) { entry in
                            Button {
                                topID = entry.id
                                showsOutline = false
                            } label: {
                                HStack(spacing: 10) {
                                    Text(entry.title).lineLimit(2)
                                        .padding(.leading, CGFloat(entry.level - 1) * 10)
                                    Spacer()
                                    if let i = index.position(for: entry.id) {
                                        Text("\(segments[i].ordinal)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    }
                                }
                                .padding(8)
                                .background(entry.id == index.entry(for: topID ?? segments[0].id)?.id ?
                                            EchoPanelPalette.selectionFill : Color.clear, in: .rect(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: min(310, CGFloat(max(1, index.entries.count)) * 42))
                .onAppear {
                    if let topID, let entry = index.entry(for: topID) { scroll.scrollTo(entry.id, anchor: .center) }
                }
            }
            Divider()
            HStack {
                Button(L10n.tr("在访达中显示")) { showsOutline = false; onReveal() }
                Spacer()
                Button(L10n.tr("移除文件"), role: .destructive) { showsOutline = false; onRemove() }.disabled(isBusy)
            }
        }.padding(16).frame(width: 312)
    }

    private func toolBar(_ tool: Tool) -> some View {
        HStack(spacing: 10) {
            if tool == .search {
                TextField(L10n.tr("查找原文和译文"), text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($searchFocused)
                    .onAppear { searchFocused = true }
                    .onSubmit { advance(1) }
                    .onExitCommand { closeTool(returnToOrigin: true) }
            } else {
                Label(L10n.tr("核对译文"), systemImage: "checklist")
                Spacer(minLength: 5)
            }
            if tool == .review && review == nil || tool == .search && searching {
                ProgressView().controlSize(.small)
            } else if resultCount > 0 {
                Text("\(cursor + 1) / \(resultCount)").monospacedDigit()
            } else if tool == .review || !term.isEmpty {
                Text(tool == .review ? L10n.tr("未发现差异") : L10n.tr("无匹配结果"))
            }
            HStack(spacing: 4) {
                Button { advance(-1) } label: { Label(L10n.tr("上一处"), systemImage: "chevron.up") }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                Button { advance(1) } label: { Label(L10n.tr("下一处"), systemImage: "chevron.down") }
                    .keyboardShortcut("g", modifiers: .command)
            }.labelStyle(.iconOnly).disabled(resultCount == 0)
            Button(L10n.tr("返回原处")) { closeTool(returnToOrigin: true) }
                .help(L10n.tr("关闭并回到进入前的位置"))
            Button { closeTool(returnToOrigin: false) } label: {
                Label(L10n.tr("留在当前位置"), systemImage: "xmark").labelStyle(.iconOnly)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(L10n.tr("关闭并留在当前位置"))
        }
        .controlSize(.small).font(.callout)
        .padding(.horizontal, 20).frame(height: 44)
        .background(EchoPanelPalette.controlFill.opacity(0.45))
    }

    private func toggle(_ next: Tool) {
        if tool == next { closeTool(returnToOrigin: true); return }
        if tool == nil { excursionOrigin = topID ?? segments.first?.id }
        query = ""
        matchedTerm = ""
        matches = []
        pinned = nil
        cursor = 0
        review = nil
        tool = next
    }

    private func closeTool(returnToOrigin: Bool) {
        if returnToOrigin, let excursionOrigin { topID = excursionOrigin }
        tool = nil
        review = nil
        matches = []
        query = ""
        excursionOrigin = nil
    }

    private func advance(_ delta: Int) {
        guard resultCount > 0 else { return }
        cursor = (cursor + delta + resultCount) % resultCount
        if let resultID { topID = resultID }
    }

    private nonisolated static let bottomPadding: CGFloat = 64

    nonisolated static func isAtEnd(_ geometry: ScrollGeometry) -> Bool {
        guard geometry.containerSize.height > 0, geometry.contentSize.height > 0 else { return false }
        let lastRowBottom = geometry.contentSize.height - bottomPadding + geometry.contentInsets.bottom
        return geometry.visibleRect.maxY >= lastRowBottom - 1
    }

    private func readingSurface(mode: DocumentReadingMode) -> some View {
        let width: CGFloat = mode == .parallel ? 1310 : 810
        let typography = style
        let current = resultID
        let highlight = tool == .search && !searching ? term : ""
        let spotlight = optionHeld && edit == nil && (mode == .parallel || mode == .interleaved)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(segments) { segment in
                    DocumentReadingRow(
                        segment: segment, isMarkdown: document.format == .md, mode: mode, style: typography,
                        warning: review?.warnings[segment.id], query: highlight, marked: current == segment.id,
                        pinned: pinned == segment.id,
                        canEdit: !isBusy && edit == nil && (segment.translatedText != nil || tool == .review),
                        insertionOffset: edit?.segmentID == segment.id ? edit?.caret : nil,
                        draft: $draft, hoveringID: $hoveringID,
                        onPin: {
                            pinned = pinned == segment.id ? nil : segment.id
                            if let number = segment.pageNumber { page = number }
                        },
                        onEdit: { caret in
                            draft = segment.translatedText ?? ""
                            edit = Edit(segmentID: segment.id, caret: caret)
                        },
                        onSave: { finishEdit(segment, save: true) },
                        onRestore: { applyEdit(segment.id, text: nil) },
                        onCancel: { finishEdit(segment, save: false) }
                    )
                    .opacity(spotlight && hoveringID != nil && hoveringID != segment.id ? 0.46 : 1)
                }
            }
            .scrollTargetLayout()
            .padding(.bottom, Self.bottomPadding)
            .background {
                if mode == .parallel {
                    Rectangle().fill(EchoPanelPalette.hairline).frame(width: 1)
                }
            }
            .padding(.top, mode == .parallel ? 0 : 24)
            .frame(maxWidth: width)
            .padding(.horizontal, mode == .parallel ? 12 : 6)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: $topID, anchor: .top)
        .onScrollGeometryChange(for: Bool.self, of: Self.isAtEnd) { _, reachedEnd in
            atEnd = reachedEnd
        }
        .onChange(of: showsPDF ? topID : nil) {
            if showsPDF, let topID, let i = index.position(for: topID), let number = segments[i].pageNumber {
                page = number
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if mode == .parallel {
                HStack(spacing: 64) {
                    columnTitle(L10n.tr("原文"), color: EchoPanelPalette.detailInk)
                    columnTitle(L10n.tr("译文"), color: EchoPanelPalette.liveDot)
                }
                .padding(.horizontal, 34).frame(maxWidth: width).padding(.horizontal, 12)
                .frame(maxWidth: .infinity).frame(height: 42)
                .background(EchoPanelPalette.surface)
            }
        }
    }

    private func columnTitle(_ title: String, color: Color) -> some View {
        HStack(spacing: 10) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
            Rectangle().fill(EchoPanelPalette.hairline).frame(height: 1)
        }.frame(minWidth: 0, maxWidth: .infinity)
    }

    private func finishEdit(_ segment: TranslationSegment, save: Bool) {
        guard edit?.segmentID == segment.id else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        edit = nil
        draft = ""
        if save, !text.isEmpty, text != segment.translatedText {
            applyEdit(segment.id, text: text)
        }
    }

    private func applyEdit(_ id: Int, text: String?) {
        if let segment = onEdit(id, text) {
            review?.recheck(segment)
            if tool == .review {
                cursor = min(cursor, max(0, resultCount - 1))
            }
            revision += 1
        }
    }
}

private struct DocumentScrubber: View {
    let segments: [TranslationSegment]
    let index: DocumentReadingIndex
    @Binding var topID: Int?
    let atEnd: Bool
    let pinned: Int?
    @State private var preview: Int?

    private var current: Int {
        if atEnd { return segments.count - 1 }
        return index.position(for: topID ?? segments[0].id) ?? 0
    }

    var body: some View {
        HStack(spacing: 16) {
            HStack(spacing: 7) {
                Image(systemName: "book")
                Text(index.entry(for: segments[current].id)?.title ?? L10n.tr("阅读位置"))
                    .lineLimit(1)
            }
            .frame(maxWidth: 205, alignment: .leading)
            GeometryReader { proxy in
                let width = max(proxy.size.width, 1)
                let location = segments.count == 1 ? (atEnd ? width : 0) :
                    CGFloat(preview ?? current) / CGFloat(segments.count - 1) * width
                ZStack(alignment: .leading) {
                    Capsule().fill(EchoPanelPalette.controlFill).frame(height: 4)
                    Capsule().fill(EchoPanelPalette.liveDot).frame(width: location, height: 4)
                    Circle().fill(EchoPanelPalette.liveDot).frame(width: 10, height: 10).offset(x: location - 5)
                }
                .frame(width: width, height: proxy.size.height)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): preview = offset(point.x, width: width)
                    case .ended: preview = nil
                    }
                }
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { preview = offset($0.location.x, width: width) }
                    .onEnded {
                        topID = segments[offset($0.location.x, width: width)].id
                        preview = nil
                    })
                .overlay(alignment: .bottomLeading) {
                    if let preview {
                        let segment = segments[preview]
                        let boxWidth = min(340, width + 110)
                        VStack(alignment: .leading, spacing: 7) {
                            Text(segment.kind == .subtitleCue ? L10n.tr("第 %@ 条", "\(segment.ordinal)") : L10n.tr("第 %@ 段", "\(segment.ordinal)"))
                                .font(.caption.monospacedDigit()).foregroundStyle(EchoPanelPalette.liveDot)
                            Text(segment.sourceText).foregroundStyle(EchoPanelPalette.consoleInk)
                            if let translation = segment.translatedText {
                                Text(translation).foregroundStyle(EchoPanelPalette.consoleTitle)
                            }
                        }
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                        .padding(14).frame(width: boxWidth, alignment: .leading)
                        .background(EchoPanelPalette.surface, in: .rect(cornerRadius: 12))
                        .overlay { RoundedRectangle(cornerRadius: 12).stroke(EchoPanelPalette.hairline) }
                        .shadow(color: .black.opacity(0.16), radius: 10, y: 5)
                        .offset(x: max(-55, min(location - boxWidth / 2, width - boxWidth + 55)), y: -36)
                        .allowsHitTesting(false)
                    }
                }
                .accessibilityElement()
                .accessibilityLabel(L10n.tr("阅读位置"))
                .accessibilityValue(L10n.tr("第 %@ 段，共 %@ 段", "\(current + 1)", "\(segments.count)"))
                .accessibilityAdjustableAction { direction in
                    topID = segments[min(segments.count - 1, max(0, current + (direction == .increment ? 1 : -1)))].id
                }
            }
            .frame(minWidth: 90).frame(height: 26)
            Text("\(current + 1) / \(segments.count)").monospacedDigit().fixedSize()
            if let pinned {
                Button(L10n.tr("回到第 %@ 段", "\(pinned + 1)")) { topID = pinned }.buttonStyle(.plain).foregroundStyle(EchoPanelPalette.liveDot)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(EchoPanelPalette.detailInk)
        .frame(height: 42)
        .padding(.horizontal, 22)
        .background(EchoPanelPalette.surface)
    }

    private func offset(_ position: CGFloat, width: CGFloat) -> Int {
        Int((min(1, max(0, position / width)) * CGFloat(segments.count - 1)).rounded())
    }
}
