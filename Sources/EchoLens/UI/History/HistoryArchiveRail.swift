import SwiftUI

struct HistoryArchiveRail: View {
    let archive: [HistoryRecord]
    let live: TranscriptSession?
    let selectedID: UUID?
    let isLoading: Bool
    let isSearching: Bool
    let automaticSaving: Bool
    @Binding var searchText: String
    @Binding var filter: HistoryFilter
    let totalCount: Int
    let starredCount: Int
    let searchHits: [UUID: TranscriptSearchHit]
    @Binding var isSelecting: Bool
    let isExporting: Bool
    @Binding var batchSelection: Set<UUID>
    let onSelect: (UUID) -> Void
    let onRefresh: () -> Void
    let onDelete: (TranscriptSessionSummary) -> Void
    let cleanupRequests: [HistoryCleanupRequest]
    let onCleanup: (HistoryCleanupRequest) -> Void
    let onExportSelection: (TranscriptExportFormat, Bool) -> Void
    let onOpenFolder: () -> Void
    let onOpenSettings: () -> Void

    @FocusState private var searchFocused: Bool
    @FocusState private var focusedRowID: UUID?
    @State private var showsSearchProgress = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var archivedDays: [HistoryDay] {
        let calendar = Calendar.current
        let recordsByDay = Dictionary(grouping: archive) { calendar.startOfDay(for: $0.session.startedAt) }
        return recordsByDay.keys.sorted(by: >).map { day in
            HistoryDay(date: day, records: recordsByDay[day] ?? [])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.tr("会话记录"))
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(HistoryPalette.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 18)
                .padding(.top, 21)
                .padding(.bottom, 15)

            search
                .padding(.horizontal, 18)
                .padding(.bottom, 10)

            filterPills
                .padding(.horizontal, 18)
                .padding(.bottom, 14)

            archiveList
                .frame(maxHeight: .infinity)

            footer
        }
        .disabled(isExporting)
    }

    private var filterPills: some View {
        HStack(spacing: 6) {
            HistoryFilterPill(title: L10n.tr("全部"), count: totalCount, symbol: nil, tint: HistoryPalette.accent,
                              wash: HistoryPalette.accentWash, isSelected: filter == .all) { filter = .all }
            HistoryFilterPill(title: L10n.tr("重点"), count: starredCount, symbol: "star.fill", tint: HistoryPalette.bookmark,
                              wash: HistoryPalette.bookmarkWash, isSelected: filter == .starred) { filter = .starred }
                .disabled(starredCount == 0 && filter != .starred)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("筛选会话"))
    }

    private var search: some View {
        HStack(spacing: 8) {
            Button {
                searchFocused = true
            } label: {
                Group {
                    if showsSearchProgress {
                        ProgressView().controlSize(.small)
                    } else {
                        HistoryGlyph(.search, size: 14)
                            .foregroundStyle(searchFocused ? HistoryPalette.accent : HistoryPalette.muted)
                    }
                }
                .frame(width: 22, height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("f", modifiers: .command)
            .accessibilityLabel(L10n.tr("聚焦会话搜索"))
            .accessibilityValue(isSearching ? L10n.tr("正在搜索") : "")
            .task(id: isSearching) {
                guard isSearching else { showsSearchProgress = false; return }
                try? await Task.sleep(for: .milliseconds(250))
                if !Task.isCancelled { showsSearchProgress = true }
            }

            TextField(L10n.tr("搜索会话"), text: $searchText)
                .textFieldStyle(.plain)
                .help(L10n.tr("搜索字幕、发言者或日期"))
                .accessibilityHint(L10n.tr("搜索字幕、发言者或日期"))
                .font(.system(size: 13))
                .foregroundStyle(HistoryPalette.ink)
                .tint(HistoryPalette.accent)
                .focused($searchFocused)
                .onKeyPress(.escape) {
                    guard !searchText.isEmpty else { return .ignored }
                    searchText = ""
                    return .handled
                }
                .onKeyPress(.downArrow) {
                    guard !isSearching, let first = orderedIDs.first else { return .ignored }
                    onSelect(first)
                    focusedRowID = first
                    return .handled
                }

            if !searchText.isEmpty {
                Button {
                    searchText = ""
                    searchFocused = true
                } label: {
                    HistoryGlyph(.close, size: 12)
                        .foregroundStyle(HistoryPalette.muted)
                        .frame(width: 21, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("清除搜索"))
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .background(searchFocused ? HistoryPalette.editorFill : EchoPanelPalette.controlFill,
                    in: .rect(cornerRadius: 8))
        .overlay {
            if searchFocused {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color(nsColor: .keyboardFocusIndicatorColor), lineWidth: 2)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .animation(reduceMotion ? nil : PanelMotion.feedback, value: searchFocused)
    }

    private var archiveList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 15) {
                    if let live {
                        row(id: live.id, time: live.startedAt, preview: live.entries.last?.original ?? live.interruptions?.last?.message,
                            count: live.entries.count, duration: nil, status: .live, starCount: live.starredCount)
                    }
                    ForEach(archivedDays) { day in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(HistoryDayLabel.text(for: day.date))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(HistoryPalette.muted)
                                .accessibilityAddTraits(.isHeader)
                                .padding(.horizontal, 10)
                                .padding(.bottom, 3)
                            ForEach(day.records) { record in
                                archivedRow(record)
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 16)
            }
            .scrollIndicators(.automatic)
            .onChange(of: focusedRowID) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        }
    }

    @ViewBuilder
    private func archivedRow(_ record: HistoryRecord) -> some View {
        let session = record.session
        let end = session.endedAtForDisplay
        let duration = end.map { EchoFormatters.durationString(from: session.startedAt, to: $0) }
        let archiveRow = row(id: record.id, time: session.startedAt, preview: record.preview,
                            count: session.entries.count, duration: duration, status: record.summary == nil ? .unsaved : nil,
                            starCount: record.starredCount)
        if let summary = record.summary {
            archiveRow
                .contextMenu {
                    Button(L10n.tr("在访达中显示")) { SessionExporter.reveal(url: summary.url) }
                    Divider()
                    Button(L10n.tr("删除会话"), role: .destructive) { onDelete(summary) }
                }
        } else {
            archiveRow
        }
    }

    private func row(id: UUID, time: Date, preview: String?, count: Int, duration: String?, status: HistoryArchiveRow.Status?,
                     starCount: Int) -> some View {
        HistoryArchiveRow(
            time: time,
            preview: preview,
            count: count,
            duration: duration,
            status: status,
            starCount: starCount,
            hit: searchHits[id],
            selectionState: isSelecting ? batchSelection.contains(id) : nil,
            isSelected: !isSelecting && selectedID == id,
            isFocused: focusedRowID == id,
            action: {
                if isSelecting {
                    if batchSelection.contains(id) { batchSelection.remove(id) } else { batchSelection.insert(id) }
                } else {
                    onSelect(id)
                }
            }
        )
        .focused($focusedRowID, equals: id)
        .onMoveCommand { direction in
            switch direction {
            case .up: move(from: id, by: -1)
            case .down: move(from: id, by: 1)
            default: break
            }
        }
        .id(id)
    }

    private var orderedIDs: [UUID] {
        [live?.id].compactMap { $0 } + archive.map(\.id)
    }

    private func move(from id: UUID, by offset: Int) {
        let ids = orderedIDs
        guard let current = ids.firstIndex(of: id), ids.indices.contains(current + offset) else { return }
        let next = ids[current + offset]
        onSelect(next)
        focusedRowID = next
    }

    private var footer: some View {
        VStack(spacing: 0) {
            PanelHairline(leadingInset: 18, trailingInset: 18, color: HistoryPalette.line)
            if isSelecting {
                selectionFooter
            } else {
                browseFooter
            }
        }
    }

    private var selectionFooter: some View {
        let ids = orderedIDs
        let selectedCount = ids.count { batchSelection.contains($0) }
        let allSelected = !ids.isEmpty && selectedCount == ids.count
        return VStack(alignment: .leading, spacing: 2) {
            let selectionTitle = allSelected ? L10n.tr("取消全选") : L10n.tr("全选")
            let actions = HStack(spacing: 12) {
                Button(selectionTitle, systemImage: allSelected ? "minus.square" : "checkmark.square") {
                    if allSelected { batchSelection.subtract(ids) } else { batchSelection.formUnion(ids) }
                }
                .disabled(ids.isEmpty || isSearching)
                .help(selectionTitle)
                Menu(L10n.tr("导出所选"), systemImage: "square.and.arrow.up") {
                    Section(L10n.tr("压缩包")) {
                        ForEach(TranscriptExportFormat.allCases) { format in
                            Button(format.title) { onExportSelection(format, true) }
                        }
                    }
                    Section(L10n.tr("文件夹")) {
                        ForEach(TranscriptExportFormat.allCases) { format in
                            Button(format.title) { onExportSelection(format, false) }
                        }
                    }
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .disabled(selectedCount == 0 || isSearching)
                .help(L10n.tr("导出所选"))
                Spacer(minLength: 0)
                Button(L10n.tr("完成")) { isSelecting = false }
                    .keyboardShortcut(.cancelAction)
            }
            .buttonStyle(HistoryArchiveActionStyle())
            ViewThatFits(in: .horizontal) {
                actions.labelStyle(.titleOnly)
                actions.labelStyle(.iconOnly)
            }

            Text(isExporting ? L10n.tr("正在导出…") : L10n.tr("已选 %@ 场", "\(selectedCount)"))
                .font(.system(size: 11))
                .monospacedDigit()
                .foregroundStyle(HistoryPalette.muted)
        }
        .padding(.horizontal, 16)
        .padding(.top, 9)
        .padding(.bottom, 13)
    }

    private var browseFooter: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                let actions = HStack(spacing: 8) {
                    Button(isLoading ? L10n.tr("正在读取") : L10n.tr("刷新"), systemImage: "arrow.clockwise", action: onRefresh)
                        .help(L10n.tr("刷新会话"))
                        .disabled(isLoading)
                        .keyboardShortcut("r", modifiers: .command)
                        .accessibilityLabel(isLoading ? L10n.tr("正在读取会话") : L10n.tr("刷新会话"))
                    Button(L10n.tr("选择"), systemImage: "checklist") { isSelecting = true }
                        .disabled(orderedIDs.isEmpty)
                        .help(L10n.tr("选择多场会话并批量导出"))
                    Button(L10n.tr("文件夹"), systemImage: "folder", action: onOpenFolder)
                        .help(L10n.tr("在访达中打开记录文件夹"))
                        .accessibilityLabel(L10n.tr("在访达中打开记录文件夹"))
                    Menu(L10n.tr("清理"), systemImage: "trash") {
                        ForEach(cleanupRequests, id: \.period) { request in
                            Button(request.period.title) { onCleanup(request) }
                                .disabled(request.summaries.isEmpty)
                        }
                    }
                    .menuStyle(.button)
                    .menuIndicator(.hidden)
                    .disabled(cleanupRequests.allSatisfy { $0.summaries.isEmpty })
                    .help(L10n.tr("清理"))
                    Spacer(minLength: 0)
                    Button(L10n.tr("设置"), systemImage: "gearshape", action: onOpenSettings)
                        .help(L10n.tr("打开设置"))
                        .accessibilityLabel(L10n.tr("打开设置"))
                }
                .buttonStyle(HistoryArchiveActionStyle())
                ViewThatFits(in: .horizontal) {
                    actions.labelStyle(.titleOnly)
                    actions.labelStyle(.iconOnly)
                }

                if !automaticSaving {
                    Button(L10n.tr("开启自动保存"), action: onOpenSettings)
                        .buttonStyle(.plain)
                        .font(.system(size: 11))
                        .foregroundStyle(HistoryPalette.muted)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 9)
            .padding(.bottom, 12)
        }
    }
}

private struct HistoryDay: Identifiable {
    let date: Date
    let records: [HistoryRecord]

    var id: Date { date }
}

enum HistoryDayLabel {
    static func text(for date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return L10n.tr("今天") }
        if calendar.isDateInYesterday(date) { return L10n.tr("昨天") }
        if calendar.isDate(date, equalTo: Date(), toGranularity: .year) {
            return date.formatted(.dateTime.month().day())
        }
        return date.formatted(.dateTime.year().month().day())
    }
}

private struct HistoryArchiveRow: View {
    enum Status { case live, unsaved }

    let time: Date
    let preview: String?
    let count: Int
    let duration: String?
    let status: Status?
    var starCount = 0
    var hit: TranscriptSearchHit? = nil
    /// `nil` outside batch selection; otherwise whether this row is checked.
    var selectionState: Bool? = nil
    let isSelected: Bool
    let isFocused: Bool
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var isHovered = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.tileRadius)

        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                if let checked = selectionState {
                    Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 14, weight: .regular))
                        .foregroundStyle(checked ? HistoryPalette.accent : HistoryPalette.muted)
                        .frame(width: 16, height: 20)
                        .accessibilityHidden(true)
                }
                content
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected || selectionState == true
                    ? HistoryPalette.accentWash
                    : (isHovered ? EchoPanelPalette.rowHover : .clear),
                in: shape
            )
            .overlay {
                if isFocused {
                    shape
                        .strokeBorder(HistoryPalette.accent.opacity(0.55), lineWidth: 1 / max(displayScale, 1))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(shape)
            .animation(reduceMotion ? nil : PanelMotion.feedback, value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits((selectionState ?? isSelected) ? .isSelected : [])
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(preview ?? L10n.tr("暂无字幕"))
                .font(.system(size: 14, weight: isSelected ? .semibold : .medium))
                .foregroundStyle(preview == nil ? HistoryPalette.muted : HistoryPalette.ink)
                .lineSpacing(2)
                .lineLimit(hit == nil ? 2 : 1)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let hit {
                Text(highlighted(hit))
                    .font(.system(size: 12))
                    .foregroundStyle(HistoryPalette.sourceInk)
                    .lineSpacing(2)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(L10n.tr("匹配片段：%@", hit.snippet))
            }

            HStack(spacing: 9) {
                if let status {
                    let tint = status == .live ? HistoryPalette.accent : EchoPanelPalette.warning
                    HStack(spacing: 4) {
                        Circle()
                            .fill(tint)
                            .frame(width: 5, height: 5)
                            .accessibilityHidden(true)
                        Text(status == .live ? L10n.tr("进行中") : L10n.tr("待保存")).fontWeight(.medium)
                    }
                    .foregroundStyle(tint)
                }
                Text(time.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits)))
                if let duration { Text(duration) }
                if starCount > 0 {
                    HStack(spacing: 2) {
                        Image(systemName: "star.fill").font(.system(size: 8, weight: .bold))
                        Text("\(starCount)")
                    }
                    .foregroundStyle(HistoryPalette.bookmark)
                    .accessibilityLabel(L10n.tr("%@ 条重点", "\(starCount)"))
                }
                Spacer(minLength: 0)
                if let hit, hit.matchCount > 1 {
                    Text(L10n.tr("%@ 处", "\(hit.matchCount)"))
                        .foregroundStyle(HistoryPalette.accent)
                        .accessibilityLabel(L10n.tr("%@ 处匹配", "\(hit.matchCount)"))
                }
                Text(L10n.tr("%@ 条", "\(count)"))
            }
            .font(.system(size: 11))
            .monospacedDigit()
            .foregroundStyle(EchoPanelPalette.secondaryText(contrast))
        }
    }

    /// Highlights every case-insensitive occurrence of the matched term inside the snippet.
    private func highlighted(_ hit: TranscriptSearchHit) -> AttributedString {
        var text = AttributedString(hit.snippet)
        let term = hit.matchedTerm
        guard !term.isEmpty else { return text }
        var cursor = text.startIndex
        while cursor < text.endIndex,
              let range = text[cursor...].range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) {
            text[range].backgroundColor = HistoryPalette.accentWash
            text[range].foregroundColor = HistoryPalette.accent
            text[range].font = .system(size: 12, weight: .semibold)
            cursor = range.upperBound
        }
        return text
    }
}

private struct HistoryFilterPill: View {
    let title: String
    let count: Int
    let symbol: String?
    let tint: Color
    let wash: Color
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 9, weight: .bold))
                }
                Text(title)
                Text("\(count)").monospacedDigit().opacity(0.75)
            }
            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
            .foregroundStyle(isSelected ? tint : HistoryPalette.muted)
            .padding(.horizontal, 10)
            .frame(height: 27)
            .background(isSelected ? wash : EchoPanelPalette.controlFill, in: Capsule())
            .modifier(PanelControlSurface(cornerRadius: 14, isHovered: isHovered, focusInk: tint.opacity(0.65)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = isEnabled && $0 }
        .accessibilityLabel(L10n.tr("%@，%@ 场", title, "\(count)"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
