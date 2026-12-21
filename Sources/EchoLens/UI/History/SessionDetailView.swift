import AppKit
import SwiftUI

struct SessionDetailView: View {
    fileprivate static let readingWidth: CGFloat = 760

    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let session: TranscriptSession
    let isLive: Bool
    let fileURL: URL?
    var onDelete: (() -> Void)? = nil
    var onEditSpeaker: ((TranscriptSpeakerChange) throws -> Void)? = nil
    var onEditArchive: ((TranscriptArchiveChange) throws -> Void)? = nil
    /// Stars or unstars one utterance. `nil` hides star controls.
    var onToggleStar: ((Caption) throws -> Void)? = nil
    /// When opened from a search hit, the find bar starts with this query and lands on the first match.
    var initialFind: String? = nil

    @State private var copyFeedback: CopyFeedback?
    @State private var resetCopyTask: Task<Void, Never>?
    @State private var actionError: String?
    @State private var followsLive = true
    @State private var readingMode = TranscriptReadingMode.bilingual
    @State private var speakerNameRequest: SpeakerNameRequest?
    @State private var showsTitleEditor = false
    @State private var inlineEdit: TranscriptInlineEdit?
    @State private var showsFind = false
    @State private var findFocusRequest = 0
    @State private var findText = ""
    @State private var activeMatch: UUID?
    @State private var starredOnly = false

    private enum CopyFeedback: Equatable {
        case session
        case entry(UUID)
    }

    private enum TranscriptAnchor {
        case latest
    }

    var body: some View {
        let participants = session.participants
        let speakerColors = colors(for: participants)
        let editSpeaker = isLive ? nil : onEditSpeaker
        let renameSpeaker: ((TranscriptParticipant) -> Void)? = editSpeaker == nil ? nil : { participant in
            speakerNameRequest = .rename(participant)
        }

        VStack(spacing: 0) {
            SessionReadingHeader(
                session: session,
                isLive: isLive,
                participants: participants,
                speakerColors: speakerColors,
                onRenameSpeaker: renameSpeaker
            )

            SessionReadingCommands(
                readingMode: $readingMode,
                starredOnly: $starredOnly,
                starredCount: session.starredCount,
                hasEntries: !session.entries.isEmpty,
                hasRecordContent: session.hasRecordContent,
                revealsFile: fileURL != nil,
                copiedAll: copyFeedback == .session,
                onCopy: { copy(TranscriptLog.plainText(for: session), feedback: .session) },
                onExport: export,
                onReveal: reveal,
                participants: participants.filter { !$0.isSourceLabel },
                onRenameSpeaker: renameSpeaker,
                onFind: {
                    showsFind = true
                    findFocusRequest += 1
                },
                onEditTitle: onEditArchive.map { _ in { showsTitleEditor = true } },
                onDelete: isLive ? nil : onDelete
            )

            if !session.hasRecordContent {
                SessionEmptyTranscript(isLive: isLive)
            } else {
                transcript(participants: participants, speakerColors: speakerColors, onEditSpeaker: editSpeaker)
            }
        }
        .background(HistoryPalette.canvas)
        .background {
            if let inlineEdit {
                TranscriptEditorClickAway(edit: inlineEdit) {
                    if self.inlineEdit === inlineEdit { self.inlineEdit = nil }
                }
            }
        }
        .coordinateSpace(.named(TranscriptInlineEdit.coordinateSpace))
        .sheet(item: $speakerNameRequest) { request in
            if let editSpeaker {
                SpeakerNameEditor(request: request, onSave: editSpeaker)
            }
        }
        .sheet(isPresented: $showsTitleEditor) {
            if let onEditArchive {
                TranscriptTitleEditor(title: session.customTitle, onSave: onEditArchive)
            }
        }
        .alert(L10n.tr("会话操作失败"), isPresented: Binding(
            get: { actionError != nil },
            set: { if !$0 { actionError = nil } }
        )) {
            Button(L10n.tr("好"), role: .cancel) {}
        } message: {
            Text(actionError ?? "")
        }
        .onChange(of: readingMode) { _, _ in
            if case .entry = copyFeedback { copyFeedback = nil }
        }
        .onChange(of: session.starredCount) { _, count in
            if count == 0 { starredOnly = false }
        }
        .onChange(of: initialFind, initial: true) { previous, next in
            // A sidebar search may keep this session selected. Update its matches
            // without stealing keyboard focus or replacing a manual in-session query.
            guard !showsFind || findText == (previous ?? "") else { return }
            findFocusRequest = 0
            findText = next ?? ""
            showsFind = !findText.isEmpty
        }
        .background {
            // ⌘D stars the find selection, or else the most recent utterance.
            Button(L10n.tr("标记重点")) {
                guard let target = activeMatch.flatMap({ id in session.entries.first { $0.id == id } })
                    ?? session.entries.last else { return }
                toggleStar(target)
            }
            .keyboardShortcut("d", modifiers: .command)
            .disabled(onToggleStar == nil || session.entries.isEmpty)
            .hidden()
            .accessibilityHidden(true)
        }
        .onDisappear { resetCopyTask?.cancel() }
    }

    private func toggleStar(_ entry: Caption) {
        guard let onToggleStar else { return }
        do {
            try onToggleStar(entry)
        } catch {
            actionError = L10n.tr("标记重点失败。%@", error.localizedDescription)
        }
    }

    private func transcript(
        participants: [TranscriptParticipant],
        speakerColors: [String: SpeakerColorPreset],
        onEditSpeaker: ((TranscriptSpeakerChange) throws -> Void)?
    ) -> some View {
        let participantsByID = Dictionary(uniqueKeysWithValues: participants.map { ($0.id, $0) })
        let editingID = inlineEdit?.caption.id
        let visibleEntries = starredOnly
            ? session.entries.filter { $0.starred || $0.id == editingID }
            : session.entries
        let query = findText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches: [UUID] = query.isEmpty ? [] : visibleEntries.compactMap { entry in
            entry.original.localizedCaseInsensitiveContains(query) ||
                (entry.translation?.localizedCaseInsensitiveContains(query) ?? false) ||
                (entry.starNote?.localizedCaseInsensitiveContains(query) ?? false) ? entry.id : nil
        }
        return ScrollViewReader { proxy in
            VStack(spacing: 0) {
                if showsFind {
                    TranscriptFindBar(text: $findText, focusRequest: findFocusRequest,
                                      position: activeMatch.flatMap { matches.firstIndex(of: $0) },
                                      count: matches.count, onMove: { step in moveMatch(in: matches, by: step) }, onClose: {
                        showsFind = false
                        findText = ""
                    })
                    .padding(.horizontal, 24)
                    .frame(maxWidth: Self.readingWidth)
                }

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if let events = session.interruptions, !events.isEmpty {
                            TranscriptInterruptions(events: events, initiallyExpanded: session.entries.isEmpty)
                        }
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(visibleEntries) { entry in
                                let participant = session.participant(for: entry, using: participantsByID)
                                let assignSpeaker: ((String) -> Void)? = onEditSpeaker.map { edit in
                                    { id in
                                        do {
                                            try edit(.assign(captionID: entry.id, speakerID: id))
                                        } catch {
                                            actionError = L10n.tr("更改发言者失败。%@", error.localizedDescription)
                                        }
                                    }
                                }
                                let addSpeaker: (() -> Void)? = onEditSpeaker == nil ? nil : {
                                    speakerNameRequest = .add(captionID: entry.id, suggestedName: session.nextParticipantName)
                                }

                                TranscriptReviewEntry(
                                    entry: entry,
                                    readingMode: readingMode,
                                    translationStatus: session.translationStatus(for: entry).map {
                                        !isLive && $0 == .pending ? .unavailable : $0
                                    },
                                    isCopied: copyFeedback == .entry(entry.id),
                                    isLast: entry.id == visibleEntries.last?.id,
                                    isFindSelection: entry.id == activeMatch,
                                    participant: participant,
                                    speakerColor: speakerColors[participant.id] ?? state.speakerColor(for: participant.source),
                                    speakerChoices: participants.filter {
                                        !$0.isSourceLabel || $0.source == entry.source || $0.id == participant.id
                                    },
                                    onAssignSpeaker: assignSpeaker,
                                    onAddSpeaker: addSpeaker,
                                    inlineEdit: entry.id == editingID ? inlineEdit : nil,
                                    canStartEdit: editingID == nil,
                                    onEdit: onEditArchive.map { _ in { field in startEditing(entry, field: field) } },
                                    onSaveEdit: onEditArchive,
                                    onCloseEdit: { inlineEdit = nil },
                                    onToggleStar: onToggleStar.map { _ in { toggleStar(entry) } }
                                ) { text in
                                    copy(text, feedback: .entry(entry.id))
                                }
                                .id(entry.id)
                            }
                        }

                        Color.clear.frame(height: 1)
                            .id(TranscriptAnchor.latest)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 4)
                    .padding(.bottom, 20)
                    .frame(maxWidth: Self.readingWidth)
                    .frame(maxWidth: .infinity)
                }
            }
            .onAppear {
                if isLive { proxy.scrollTo(TranscriptAnchor.latest, anchor: .bottom) }
            }
            .onChange(of: findText) { _, _ in
                if !query.isEmpty {
                    if isLive { followsLive = false }
                    readingMode = .bilingual
                }
                if let first = matches.first, first == activeMatch { proxy.scrollTo(first, anchor: .center) }
                activeMatch = matches.first
            }
            .onChange(of: matches) { _, matches in
                if activeMatch.map(matches.contains) != true { activeMatch = matches.first }
            }
            .onChange(of: activeMatch) { _, id in
                if let id { proxy.scrollTo(id, anchor: .center) }
            }
            .onScrollPhaseChange { oldPhase, newPhase, context in
                guard isLive else { return }
                if newPhase == .interacting {
                    followsLive = false
                } else if newPhase == .idle && (oldPhase == .interacting || oldPhase == .decelerating) {
                    let geometry = context.geometry
                    followsLive = geometry.contentSize.height + geometry.contentInsets.bottom <=
                        geometry.contentOffset.y + geometry.containerSize.height + 30
                }
            }
            .onScrollGeometryChange(for: CGFloat.self, of: { $0.contentSize.height }) { oldHeight, newHeight in
                guard isLive, followsLive, newHeight != oldHeight else { return }
                proxy.scrollTo(TranscriptAnchor.latest, anchor: .bottom)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isLive && !followsLive {
                    Button {
                        followsLive = true
                        withAnimation(EchoTheme.gentleEase(reduceMotion: reduceMotion)) {
                            proxy.scrollTo(TranscriptAnchor.latest, anchor: .bottom)
                        }
                    } label: { Text(L10n.tr("回到最新")) }
                    .buttonStyle(SessionTextCommandStyle())
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 9)
                    .background(HistoryPalette.paper)
                    .overlay(alignment: .top) {
                        Rectangle().fill(HistoryPalette.line).frame(height: 1)
                    }
                }
            }
            .background(HistoryPalette.paper, in: .rect(cornerRadius: PanelMetrics.groupRadius))
            .clipShape(.rect(cornerRadius: PanelMetrics.groupRadius))
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
        }
    }

    private func moveMatch(in matches: [UUID], by step: Int) {
        guard !matches.isEmpty else { return }
        if isLive { followsLive = false }
        let index = activeMatch.flatMap { matches.firstIndex(of: $0) } ?? (step > 0 ? -1 : 0)
        activeMatch = matches[(index + step + matches.count) % matches.count]
    }

    private func startEditing(_ entry: Caption, field: TranscriptInlineEditor.Field) {
        guard inlineEdit == nil else { return }
        if (field == .original && readingMode == .translation) ||
            (field == .translation && readingMode == .original) {
            readingMode = .bilingual
        }
        inlineEdit = TranscriptInlineEdit(caption: entry, field: field)
    }

    private func colors(for participants: [TranscriptParticipant]) -> [String: SpeakerColorPreset] {
        var colors: [String: SpeakerColorPreset] = [:]
        var sources: Set<AudioSource> = []
        var used: Set<SpeakerColorPreset> = []
        let presets: [SpeakerColorPreset] = [.purple, .emerald, .coral, .indigo, .cyan, .pink, .blue, .amber]

        for participant in participants {
            guard let speaker = participant.detectedSpeaker else { continue }
            let preset = SpeakerColorPreset.forDetectedSpeaker(speaker, fallback: state.speakerColor(for: participant.source))
            colors[participant.id] = preset
            used.insert(preset)
        }

        for participant in participants where colors[participant.id] == nil && sources.insert(participant.source).inserted {
            let preferred = state.speakerColor(for: participant.source)
            if used.insert(preferred).inserted { colors[participant.id] = preferred }
        }

        for (index, participant) in participants.enumerated() where colors[participant.id] == nil {
            let preset = presets.first { !used.contains($0) } ?? presets[index % presets.count]
            colors[participant.id] = preset
            used.insert(preset)
        }
        return colors
    }

    private func export(_ format: TranscriptExportFormat) {
        do {
            try SessionExporter.export(session: session, format: format)
        } catch {
            actionError = L10n.tr("导出会话失败。%@", error.localizedDescription)
        }
    }

    private func reveal() {
        SessionExporter.reveal(url: fileURL)
    }

    private func copy(_ text: String, feedback: CopyFeedback) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(text, forType: .string) else {
            actionError = L10n.tr("无法写入剪贴板。")
            return
        }

        resetCopyTask?.cancel()
        copyFeedback = feedback
        resetCopyTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            copyFeedback = nil
        }
    }
}

private enum SpeakerNameRequest: Identifiable {
    case rename(TranscriptParticipant)
    case add(captionID: UUID, suggestedName: String)

    var id: String {
        switch self {
        case .rename(let participant): "rename-\(participant.id)"
        case .add(let captionID, _): "add-\(captionID)"
        }
    }

    var initialName: String {
        switch self {
        case .rename(let participant): participant.name
        case .add(_, let suggestedName): suggestedName
        }
    }

    var title: String {
        switch self {
        case .rename: L10n.tr("编辑发言者")
        case .add: L10n.tr("新增发言者")
        }
    }

    func change(name: String) -> TranscriptSpeakerChange {
        switch self {
        case .rename(let participant): .rename(id: participant.id, name: name)
        case .add(let captionID, _): .add(captionID: captionID, name: name)
        }
    }
}

private struct SpeakerNameEditor: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameIsFocused: Bool
    @State private var name: String
    @State private var errorMessage: String?

    let request: SpeakerNameRequest
    let onSave: (TranscriptSpeakerChange) throws -> Void

    init(request: SpeakerNameRequest, onSave: @escaping (TranscriptSpeakerChange) throws -> Void) {
        self.request = request
        self.onSave = onSave
        _name = State(initialValue: request.initialName)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.title)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(HistoryPalette.ink)
                .accessibilityAddTraits(.isHeader)

            TextField(L10n.tr("发言者姓名"), text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 15))
                .foregroundStyle(HistoryPalette.ink)
                .focused($nameIsFocused)
                .padding(.vertical, 8)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(nameIsFocused ? HistoryPalette.accent : HistoryPalette.line).frame(height: 1)
                        .allowsHitTesting(false)
                }
                .onChange(of: name) { _, _ in errorMessage = nil }

            if let errorMessage {
                Text(errorMessage)
                    .font(.system(size: 12))
                    .foregroundStyle(HistoryPalette.speakerInk(.coral))
            }

            HStack(spacing: 17) {
                Spacer()
                Button(L10n.tr("取消")) { dismiss() }
                    .buttonStyle(SessionTextCommandStyle())
                    .keyboardShortcut(.cancelAction)
                Button(L10n.tr("保存"), action: save)
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(HistoryPalette.accent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmedName.isEmpty)
            }
        }
        .padding(23)
        .frame(width: 350)
        .background(HistoryPalette.paper)
        .onAppear { nameIsFocused = true }
    }

    private func save() {
        guard !trimmedName.isEmpty else { return }
        do {
            try onSave(request.change(name: trimmedName))
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

private enum TranscriptReadingMode: CaseIterable, Hashable, Identifiable {
    case bilingual, translation, original

    var id: Self { self }

    var title: String {
        switch self {
        case .bilingual: L10n.tr("双语")
        case .translation: L10n.tr("译文")
        case .original: L10n.tr("原文")
        }
    }
}

private struct SessionReadingCommands: View {
    @Binding var readingMode: TranscriptReadingMode
    @Binding var starredOnly: Bool
    let starredCount: Int

    let hasEntries: Bool
    let hasRecordContent: Bool
    let revealsFile: Bool
    let copiedAll: Bool
    let onCopy: () -> Void
    let onExport: (TranscriptExportFormat) -> Void
    let onReveal: () -> Void
    let participants: [TranscriptParticipant]
    let onRenameSpeaker: ((TranscriptParticipant) -> Void)?
    let onFind: (() -> Void)?
    let onEditTitle: (() -> Void)?
    let onDelete: (() -> Void)?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            commands(compact: false)
            commands(compact: true)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 11)
        .frame(maxWidth: SessionDetailView.readingWidth)
        .frame(maxWidth: .infinity)
    }

    private func commands(compact: Bool) -> some View {
        HStack(spacing: 9) {
            TranscriptReadingTabs(selection: $readingMode)

            if starredCount > 0 || starredOnly {
                Button {
                    starredOnly.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: starredOnly ? "star.fill" : "star")
                            .font(.system(size: 10, weight: .semibold))
                        if !compact { Text(L10n.tr("只看重点")) }
                        Text("\(starredCount)")
                            .monospacedDigit()
                            .foregroundStyle(starredOnly ? HistoryPalette.bookmark : HistoryPalette.muted)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(starredOnly ? HistoryPalette.bookmark : HistoryPalette.muted)
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(starredOnly ? HistoryPalette.bookmarkWash : EchoPanelPalette.controlFill, in: Capsule())
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("只看重点"))
                .accessibilityValue(starredOnly ? L10n.tr("已开启，%@ 条", "\(starredCount)") : L10n.tr("%@ 条重点", "\(starredCount)"))
                .help(L10n.tr("只显示标记为重点的字幕（⌘D 标记）"))
            }

            Spacer(minLength: 4)

            if let onFind {
                Button(action: onFind) {
                    HistoryGlyph(.search, size: 14)
                }
                .buttonStyle(SessionTextCommandStyle())
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .accessibilityLabel(L10n.tr("在此会话中查找"))
                .help(L10n.tr("在此会话中查找 ⌘⇧F"))
                .disabled(!hasEntries)
            }

            let copyTitle = copiedAll ? L10n.tr("已复制全文") : L10n.tr("复制全文")
            Button(action: onCopy) {
                if compact { Image(systemName: copiedAll ? "checkmark" : "doc.on.doc") }
                else { Text(copyTitle) }
            }
            .buttonStyle(SessionTextCommandStyle())
            .help(copyTitle)
            .accessibilityLabel(copyTitle)
            .disabled(!hasRecordContent)

            Menu {
                ForEach(TranscriptExportFormat.allCases) { format in
                    Button(format.title) { onExport(format) }
                        .disabled(format.isSubtitle && !hasEntries)
                }
            } label: {
                if compact { Image(systemName: "square.and.arrow.up") }
                else { menuTitle(L10n.tr("导出")) }
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(SessionTextCommandStyle())
            .help(L10n.tr("导出会话"))
            .accessibilityLabel(L10n.tr("导出会话"))
            .disabled(!hasRecordContent)

            Menu {
                Button(revealsFile ? L10n.tr("在访达中显示") : L10n.tr("打开记录文件夹"), action: onReveal)
                if let onEditTitle { Button(L10n.tr("编辑会话标题…"), action: onEditTitle) }
                if let onRenameSpeaker, !participants.isEmpty {
                    Menu(L10n.tr("编辑发言者")) {
                        ForEach(participants, id: \.id) { participant in
                            Button(participant.menuTitle(in: participants)) { onRenameSpeaker(participant) }
                        }
                    }
                }
                if let onDelete {
                    Divider()
                    Button(L10n.tr("删除会话"), role: .destructive, action: onDelete)
                }
            } label: {
                if compact { Image(systemName: "ellipsis.circle") }
                else { menuTitle(L10n.tr("管理")) }
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(SessionTextCommandStyle())
            .help(L10n.tr("管理会话"))
            .accessibilityLabel(L10n.tr("管理会话"))
        }
    }

    private func menuTitle(_ title: String) -> some View {
        HStack(spacing: 5) {
            Text(title)
            HistoryGlyph(.chevronDown, size: 10)
        }
    }
}

private struct TranscriptReadingTabs: View {
    @Environment(\.layoutDirection) private var layoutDirection
    @FocusState private var focusedMode: TranscriptReadingMode?
    @Binding var selection: TranscriptReadingMode

    var body: some View {
        HStack(spacing: 2) {
            ForEach(TranscriptReadingMode.allCases) { mode in
                let isSelected = selection == mode
                let shape = RoundedRectangle(cornerRadius: 6)
                Button {
                    selection = mode
                    focusedMode = mode
                } label: {
                    Text(mode.title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? HistoryPalette.accent : HistoryPalette.muted)
                        .padding(.horizontal, 8)
                        .frame(minHeight: 26)
                        .background(isSelected ? HistoryPalette.accentWash : .clear, in: shape)
                        .contentShape(shape)
                        .overlay {
                            if focusedMode == mode {
                                shape
                                    .strokeBorder(HistoryPalette.accent.opacity(0.55))
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                }
                .buttonStyle(.plain)
                .focused($focusedMode, equals: mode)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .onKeyPress(.leftArrow) { move(from: mode, left: true) }
                .onKeyPress(.rightArrow) { move(from: mode, left: false) }
            }
        }
        .padding(2)
        .background(EchoPanelPalette.controlFill, in: .rect(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("阅读模式"))
    }

    private func move(from mode: TranscriptReadingMode, left: Bool) -> KeyPress.Result {
        let modes = TranscriptReadingMode.allCases
        let previous = left == (layoutDirection == .leftToRight)
        guard let index = modes.firstIndex(of: mode),
              let next = previous ? modes.prefix(index).last : modes.dropFirst(index + 1).first else { return .ignored }
        selection = next
        focusedMode = next
        return .handled
    }
}

private struct SessionReadingHeader: View {
    let session: TranscriptSession
    let isLive: Bool
    let participants: [TranscriptParticipant]
    let speakerColors: [String: SpeakerColorPreset]
    let onRenameSpeaker: ((TranscriptParticipant) -> Void)?

    private var endedAt: Date? {
        isLive ? nil : session.endedAtForDisplay
    }

    private var timeRange: String {
        let start = EchoFormatters.timeString(from: session.startedAt)
        if let endedAt {
            return L10n.tr("%@ 至 %@", start, EchoFormatters.timeString(from: endedAt))
        }
        return start
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            title

            if isLive {
                TimelineView(.periodic(from: session.startedAt, by: 1)) { context in
                    metadata(durationEnd: context.date)
                }
            } else {
                metadata(durationEnd: endedAt ?? session.startedAt)
            }

            if !participants.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 20) {
                        speakerDetails(showMetadata: true)
                    }
                    .fixedSize(horizontal: true, vertical: false)

                    ScrollView(.horizontal) {
                        HStack(alignment: .top, spacing: 20) {
                            speakerDetails(showMetadata: false)
                        }
                    }
                    .frame(height: 16)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 14)
        .frame(maxWidth: SessionDetailView.readingWidth, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    private var title: some View {
        Text(session.customTitle ?? session.startedAt.formatted(.dateTime.year().month().day()))
            .font(.system(size: 30, weight: .semibold))
            .tracking(-0.4)
            .foregroundStyle(HistoryPalette.ink)
            .lineLimit(2)
            .accessibilityAddTraits(.isHeader)
    }

    private func metadata(durationEnd: Date) -> some View {
        let duration = EchoFormatters.durationString(from: session.startedAt, to: durationEnd)
        let status: String? = isLive ? L10n.tr("进行中") : session.endedAt == nil ? L10n.tr("未正常结束") : nil
        let timing = HStack(spacing: 12) {
            if session.customTitle != nil {
                Text(session.startedAt.formatted(.dateTime.year().month().day()))
            }
            Text(timeRange)
            Text(duration)
            Text(L10n.tr("%@ 条字幕", "\(session.entries.count)"))
            if let status {
                let tint = isLive ? HistoryPalette.accent : EchoPanelPalette.warning
                HStack(spacing: 5) {
                    Circle()
                        .fill(tint)
                        .frame(width: 5, height: 5)
                        .accessibilityHidden(true)
                    Text(status)
                }
                .foregroundStyle(tint)
            }
        }
        let capture = HStack(spacing: 12) {
            Text(session.engine).lineLimit(2)
            Text(L10n.tr("输出 %@", session.route)).fixedSize()
        }

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 13) {
                timing
                Rectangle()
                    .fill(HistoryPalette.line)
                    .frame(width: 1, height: 10)
                    .accessibilityHidden(true)
                capture
            }
            .fixedSize(horizontal: true, vertical: false)

            VStack(alignment: .leading, spacing: 5) {
                timing
                capture
            }
        }
        .font(.system(size: 12, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(HistoryPalette.muted)
        .accessibilityElement(children: .combine)
    }

    private func speakerDetails(showMetadata: Bool) -> some View {
        ForEach(participants, id: \.id) { participant in
            let color = speakerColors[participant.id] ?? .blue
            let sourceName = participant.source.displayName
            let showsSourceSeparately = participant.name != sourceName
            let metadata = showsSourceSeparately ? "\(sourceName)\n\(participant.languageSummary)" : participant.languageSummary
            HStack(spacing: 7) {
                if let onRenameSpeaker, !participant.isSourceLabel {
                    Button {
                        onRenameSpeaker(participant)
                    } label: {
                        HistorySpeakerName(name: participant.name, color: color, size: 12, isEditable: true)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(showMetadata ? L10n.tr("编辑发言者姓名") : L10n.tr("编辑发言者姓名\n%@", metadata))
                    .accessibilityLabel(L10n.tr("编辑发言者 %@", participant.name))
                    .accessibilityHint(showMetadata ? "" : metadata)
                } else {
                    HistorySpeakerName(name: participant.name, color: color, size: 12)
                        .help(metadata)
                        .accessibilityHint(showMetadata ? "" : metadata)
                }
                if showMetadata {
                    if showsSourceSeparately { Text(sourceName) }
                    Text(participant.languageSummary)
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(HistoryPalette.muted)
            .accessibilityElement(children: onRenameSpeaker == nil || participant.isSourceLabel ? .combine : .contain)
        }
    }
}

private struct SessionEmptyTranscript: View {
    let isLive: Bool

    var body: some View {
        Text(isLive ? L10n.tr("等待字幕") : L10n.tr("暂无字幕"))
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(HistoryPalette.ink)
            .accessibilityAddTraits(.isHeader)
            .padding(.horizontal, 24)
            .padding(.top, 23)
            .frame(maxWidth: SessionDetailView.readingWidth, alignment: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(HistoryPalette.paper, in: .rect(cornerRadius: PanelMetrics.groupRadius))
            .padding(.horizontal, 16)
            .padding(.bottom, 16)
    }
}

private struct TranscriptReviewEntry: View {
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

private struct HistorySpeakerName: View {
    @State private var isHovered = false

    let name: String
    let color: SpeakerColorPreset
    var size: CGFloat = 13
    var isEditable = false

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(HistoryPalette.speakerInk(color))
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
            Text(name)
                .font(.system(size: size, weight: .semibold))
                .underline(isEditable && isHovered)
                .foregroundStyle(HistoryPalette.ink)
        }
        .onHover { isHovered = $0 }
    }
}

private extension TranscriptParticipant {
    func menuTitle(in participants: [TranscriptParticipant]) -> String {
        if isSourceLabel { return L10n.tr("%@（未标注发言者）", name) }
        if participants.contains(where: { $0.id != id && $0.name == name }) {
            return L10n.tr("%@（%@）", name, source.displayName)
        }
        return name
    }
}

private extension Caption {
    var readableTranslation: String? {
        guard let translation = translation?.trimmingCharacters(in: .whitespacesAndNewlines),
              !translation.isEmpty else { return nil }
        return translation
    }
}

private struct SessionTextCommandStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        CommandLabel(label: configuration.label, isEnabled: isEnabled, isPressed: configuration.isPressed)
    }

    private struct CommandLabel: View {
        let label: ButtonStyleConfiguration.Label
        let isEnabled: Bool
        let isPressed: Bool

        @State private var isHovered = false

        var body: some View {
            label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovered && isEnabled ? HistoryPalette.accent : HistoryPalette.muted)
                .padding(.horizontal, 5)
                .frame(minHeight: 24)
                .modifier(PanelControlSurface(
                    cornerRadius: 6, isHovered: isHovered,
                    isPressed: isPressed, focusInk: HistoryPalette.accent
                ))
                .onHover { isHovered = $0 }
        }
    }
}
