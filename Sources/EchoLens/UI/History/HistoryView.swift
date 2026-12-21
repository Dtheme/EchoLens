import AppKit
import SwiftUI

struct HistoryView: View {
    @Environment(AppState.self) private var state
    @Environment(\.openWindow) private var openWindow

    @State private var savedRecords: [HistoryRecord] = []
    @State private var selectedID: UUID?
    @State private var searchText = ""
    @State private var reloadGeneration = 0
    @State private var shouldRetrySaving = false
    @State private var isLoading = true
    @State private var unreadableCount = 0
    @State private var readError: String?
    @State private var deleteError: String?
    @State private var showsDeleteConfirmation = false
    @State private var pendingDelete: TranscriptSessionSummary?
    @State private var pendingCleanup: HistoryCleanupRequest?
    @State private var filter: HistoryFilter = .all
    @State private var results = HistorySearchResults()
    @State private var indexGeneration = 0
    @State private var retainedEditedRecordID: UUID?
    @State private var isSelecting = false
    @State private var isExporting = false
    @State private var batchSelection: Set<UUID> = []
    @State private var exportNotice: String?
    @State private var exportError: String?

    private let log: TranscriptLog
    private let archiveDirectory: URL?
    private var archiveFolder: URL { archiveDirectory ?? TranscriptLog.directory }
    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var displayedQuery: String { query.isEmpty ? "" : results.query }

    init(log: TranscriptLog? = nil, archiveDirectory: URL? = nil) {
        self.log = log ?? archiveDirectory.map { TranscriptLog(storageDirectory: $0) } ?? .shared
        self.archiveDirectory = archiveDirectory
    }

    var body: some View {
        let live = log.current
        let archive = archiveRecords(excluding: live?.id)
        let starredSessionCount = archive.count { $0.starredCount > 0 } + ((live?.starredCount ?? 0) > 0 ? 1 : 0)
        let filtered = filter == .starred ? archive.filter { $0.starredCount > 0 } : archive
        let matches = displayedQuery.isEmpty ? filtered : filtered.filter { results.matchingIDs.contains($0.id) }
        let matchingLive = live.flatMap { session in
            (filter == .all || session.starredCount > 0)
                && (displayedQuery.isEmpty || results.hits[session.id] != nil || matchesSearch(session)
                    || L10n.tr("进行中").localizedCaseInsensitiveContains(displayedQuery))
                ? session : nil
        }
        let visibleIDs = [matchingLive?.id].compactMap { $0 } + matches.map(\.id)
        let retainedRecord = retainedEditedRecordID.flatMap { id in
            id == selectedID ? archive.first { $0.id == id } : nil
        }
        let visibleSelection = selectedID.flatMap { visibleIDs.contains($0) ? $0 : nil }
            ?? retainedRecord?.id ?? visibleIDs.first
        let detailRecord = matches.first { $0.id == visibleSelection } ?? retainedRecord

        HStack(alignment: .top, spacing: 12) {
            HistoryArchiveRail(
                archive: matches,
                live: matchingLive,
                selectedID: visibleSelection,
                isLoading: isLoading,
                isSearching: query != displayedQuery,
                automaticSaving: state.saveTranscripts,
                searchText: $searchText,
                filter: $filter,
                totalCount: archive.count + (live == nil ? 0 : 1),
                starredCount: starredSessionCount,
                searchHits: displayedQuery.isEmpty ? [:] : results.hits,
                isSelecting: $isSelecting,
                isExporting: isExporting,
                batchSelection: $batchSelection,
                onSelect: {
                    retainedEditedRecordID = nil
                    selectedID = $0
                },
                onRefresh: refresh,
                onDelete: requestDeletion,
                cleanupRequests: cleanupRequests(for: archive),
                onCleanup: { pendingCleanup = $0 },
                onExportSelection: { format, asZip in
                    exportSelection(from: matches, live: matchingLive, format: format, asZip: asZip)
                },
                onOpenFolder: { NSWorkspace.shared.open(archiveFolder) },
                onOpenSettings: { showWorkspaceWindow(WindowID.settings, with: openWindow) }
            )
            .frame(width: 274)
            .background(HistoryPalette.rail, in: .rect(cornerRadius: PanelMetrics.groupRadius))

            VStack(spacing: 0) {
                detail(selection: visibleSelection, live: matchingLive, record: detailRecord, hasSessions: live != nil || !archive.isEmpty)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let message = statusMessage {
                    statusBanner(message)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(HistoryPalette.canvas, in: .rect(cornerRadius: PanelMetrics.groupRadius))
            .clipShape(.rect(cornerRadius: PanelMetrics.groupRadius))
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .frame(minWidth: 900, minHeight: 560)
        .echoWorkspaceStyle()
        .task(id: reloadGeneration) { await reloadSessions() }
        .task(id: "\(query)\u{1F}\(indexGeneration)") { await runIndexedSearch() }
        .onChange(of: query) { _, _ in retainedEditedRecordID = nil }
        .onChange(of: filter) { _, _ in retainedEditedRecordID = nil }
        .onChange(of: live?.id) { _, currentID in
            if selectedID == nil { selectedID = currentID }
            reloadGeneration += 1
        }
        .onChange(of: isSelecting) { _, selecting in
            if !selecting { batchSelection.removeAll() }
        }
        .onExitCommand {
            if isSelecting, !isExporting { isSelecting = false }
        }
        .alert(L10n.tr("导出完成"), isPresented: Binding(
            get: { exportNotice != nil },
            set: { if !$0 { exportNotice = nil } }
        )) {
            Button(L10n.tr("好"), role: .cancel) {}
        } message: {
            Text(exportNotice ?? "")
        }
        .alert(L10n.tr("导出失败"), isPresented: Binding(
            get: { exportError != nil },
            set: { if !$0 { exportError = nil } }
        )) {
            Button(L10n.tr("好"), role: .cancel) {}
        } message: {
            Text(exportError ?? "")
        }
        .onChange(of: log.retentionRevision) { _, _ in reloadGeneration += 1 }
        .confirmationDialog(
            L10n.tr("删除这场会话？"),
            isPresented: $showsDeleteConfirmation,
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { summary in
            Button(L10n.tr("删除会话"), role: .destructive) { deleteSession(summary) }
            Button(L10n.tr("取消"), role: .cancel) { pendingDelete = nil }
        } message: { _ in
            Text(L10n.tr("删除后无法恢复。"))
        }
        .confirmationDialog(L10n.tr("清理已保存会话？"), isPresented: Binding(
            get: { pendingCleanup != nil },
            set: { if !$0 { pendingCleanup = nil } }
        ), titleVisibility: .visible, presenting: pendingCleanup) { request in
            Button(L10n.tr("删除 %@ 场会话", "\(request.summaries.count)"), role: .destructive) { cleanArchives(request) }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: { request in
            if let days = request.period.policy.days {
                Text(L10n.tr("将删除 %@ 天前的已保存会话，删除后无法恢复。", "\(days)"))
            } else {
                Text(L10n.tr("将删除全部已保存会话，删除后无法恢复。"))
            }
        }
        .alert(L10n.tr("删除会话失败"), isPresented: Binding(
            get: { deleteError != nil },
            set: { if !$0 { deleteError = nil } }
        )) {
            Button(L10n.tr("关闭"), role: .cancel) {}
        } message: {
            Text(deleteError ?? "")
        }
    }

    @ViewBuilder
    private func detail(selection: UUID?, live: TranscriptSession?, record: HistoryRecord?, hasSessions: Bool) -> some View {
        let findQuery: String? = displayedQuery.isEmpty ? nil : displayedQuery
        if let live, selection == live.id {
            SessionDetailView(session: live, isLive: true, fileURL: nil, onDelete: nil,
                              onToggleStar: { caption in
                                  let starred = !caption.starred
                                  log.setStarred(starred, note: caption.starNote, for: caption.id)
                                  state.captions.setStarred(starred, note: caption.starNote, for: caption.id)
                              },
                              initialFind: findQuery)
                .id(live.id)
        } else if let record {
            SessionDetailView(
                session: record.session,
                isLive: false,
                fileURL: record.summary?.url,
                onDelete: record.summary.map { summary in { requestDeletion(summary) } },
                onEditSpeaker: record.summary.map { summary in { change in try editSpeaker(change, in: summary) } },
                onEditArchive: record.summary.map { summary in { change in try editArchive(change, in: summary) } },
                onToggleStar: record.summary.map { summary in
                    { caption in
                        try editArchive(.star(captionID: caption.id, starred: !caption.starred, note: caption.starNote),
                                        in: summary)
                    }
                },
                initialFind: findQuery
            )
            .id(record.id)
        } else if !query.isEmpty, displayedQuery != query, hasSessions {
            HistoryPlaceholder(title: L10n.tr("正在搜索会话"))
        } else if filter == .starred, query.isEmpty, hasSessions {
            HistoryPlaceholder(
                title: L10n.tr("还没有重点"),
                actionTitle: L10n.tr("显示全部会话"),
                action: { filter = .all }
            )
        } else if !query.isEmpty, hasSessions {
            HistoryPlaceholder(
                title: L10n.tr("没有匹配的会话"),
                actionTitle: L10n.tr("清除搜索"),
                action: { searchText = "" }
            )
        } else if isLoading {
            HistoryPlaceholder(title: L10n.tr("正在读取会话"))
        } else if readError != nil || unreadableCount > 0 {
            HistoryPlaceholder(
                title: L10n.tr("暂时无法读取会话"),
                actionTitle: L10n.tr("重新读取"),
                action: refresh
            )
        } else if state.saveTranscripts {
            HistoryPlaceholder(title: L10n.tr("暂无会话记录"))
        } else {
            HistoryPlaceholder(
                title: L10n.tr("会话自动保存已关闭"),
                actionTitle: L10n.tr("打开设置"),
                action: { showWorkspaceWindow(WindowID.settings, with: openWindow) }
            )
        }
    }

    private var statusMessage: String? {
        if let message = log.persistenceError { return message }
        if let readError { return readError }
        if unreadableCount > 0 { return L10n.tr("%@ 个会话文件无法读取。", "\(unreadableCount)") }
        return nil
    }

    private func statusBanner(_ message: String) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(HistoryPalette.line).frame(height: 1)
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(HistoryPalette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Button(log.unsavedSessions.isEmpty ? L10n.tr("重新读取") : L10n.tr("重试保存"), action: refresh)
                    .buttonStyle(HistoryArchiveActionStyle())
                    .disabled(isLoading)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 7)
            .background(HistoryPalette.paper)
        }
    }

    private func archiveRecords(excluding liveID: UUID?) -> [HistoryRecord] {
        let pending = log.unsavedSessions.filter { $0.id != liveID }
        let pendingIDs = Set(pending.map(\.id))
        let saved = savedRecords.filter { $0.id != liveID && !pendingIDs.contains($0.id) }
        guard !pending.isEmpty else { return saved }
        return (saved + pending.map { HistoryRecord(session: $0, summary: nil) })
            .sorted { $0.session.startedAt > $1.session.startedAt }
    }

    private func refresh() {
        shouldRetrySaving = true
        reloadGeneration += 1
    }

    private func reloadSessions() async {
        let generation = reloadGeneration
        isLoading = true
        defer {
            if !Task.isCancelled, reloadGeneration == generation { isLoading = false }
        }

        if shouldRetrySaving {
            shouldRetrySaving = false
            await log.retryUnsavedSessions()
        }
        guard !Task.isCancelled, reloadGeneration == generation else { return }

        let folder = archiveFolder
        let worker = Task.detached(priority: .userInitiated) { () throws -> (
            records: [HistoryRecord], unreadableCount: Int
        ) in
            let result = try TranscriptLog.readHistory(in: folder)
            try Task.checkCancellation()
            // Brings the FTS5 index in line with files added, edited, or removed outside the app.
            TranscriptIndexStore.shared(for: folder).syncWithDirectory()
            var seen: Set<UUID> = []
            let records: [HistoryRecord] = try result.sessions.compactMap { item in
                try Task.checkCancellation()
                guard seen.insert(item.summary.id).inserted else { return nil }
                return HistoryRecord(session: item.session, summary: item.summary)
            }
            return (records, result.unreadableCount)
        }
        do {
            let result = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
            guard !Task.isCancelled, reloadGeneration == generation else { return }
            indexGeneration += 1
            savedRecords = result.records
            unreadableCount = result.unreadableCount
            readError = nil

            let liveID = log.current?.id
            let archive = archiveRecords(excluding: liveID)
            if let selectedID, selectedID == liveID || archive.contains(where: { $0.id == selectedID }) {
                return
            }
            selectedID = liveID ?? archive.first?.id
        } catch {
            guard !Task.isCancelled, reloadGeneration == generation else { return }
            readError = L10n.tr("读取会话记录失败。%@", error.localizedDescription)
        }
    }

    private func requestDeletion(_ summary: TranscriptSessionSummary) {
        guard log.current?.id != summary.id else { return }
        pendingDelete = summary
        showsDeleteConfirmation = true
    }

    private func editSpeaker(_ change: TranscriptSpeakerChange, in summary: TranscriptSessionSummary) throws {
        let session = try log.editSpeaker(in: summary, change: change)
        updateRecord(session, summary: summary)
    }

    private func editArchive(_ change: TranscriptArchiveChange, in summary: TranscriptSessionSummary) throws {
        let session = try log.editArchive(in: summary, change: change)
        if case .segment = change, !query.isEmpty { retainedEditedRecordID = session.id }
        updateRecord(session, summary: summary)
    }

    /// FTS5 lookup for saved sessions plus an in-memory pass over live and unsaved sessions.
    private func runIndexedSearch() async {
        let term = query
        let generation = indexGeneration
        guard !term.isEmpty else {
            if !results.query.isEmpty { results = HistorySearchResults() }
            return
        }
        try? await Task.sleep(for: .milliseconds(110))
        guard !Task.isCancelled else { return }
        let folder = archiveFolder
        let live = log.current
        let archive = archiveRecords(excluding: live?.id)
        let worker = Task.detached(priority: .userInitiated) {
            HistorySearchResults.search(term, archive: archive, live: live, store: .shared(for: folder))
        }
        let found = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled, term == query, indexGeneration == generation else { return }
        results = found
    }

    private func exportSelection(from visible: [HistoryRecord], live: TranscriptSession?,
                                 format: TranscriptExportFormat, asZip: Bool) {
        var sessions = visible.filter { batchSelection.contains($0.id) }.map(\.session)
        if let live, batchSelection.contains(live.id) { sessions.append(live) }
        guard !sessions.isEmpty, !isExporting else { return }
        isExporting = true
        Task { [sessions] in
            defer { isExporting = false }
            do {
                guard let result = try await BatchSessionExporter.presentExport(sessions, format: format, asZip: asZip) else { return }
                if result.skippedCount > 0 {
                    exportNotice = L10n.tr("%@ 场会话没有字幕，未生成%@。", "\(result.skippedCount)", format.title)
                }
                isSelecting = false
            } catch {
                exportError = error.localizedDescription
            }
        }
    }

    private func updateRecord(_ session: TranscriptSession, summary: TranscriptSessionSummary) {
        let updatedPreview = session.entries.first.map { L10n.tr("%@：%@", session.participant(for: $0).name, $0.original) }
            ?? session.interruptions?.first?.message ?? ""
        let updatedSummary = TranscriptSessionSummary(
            id: summary.id,
            url: summary.url,
            startedAt: session.startedAt,
            endedAt: session.endedAtForDisplay,
            entryCount: session.entries.count,
            preview: updatedPreview
        )
        let updated = HistoryRecord(session: session, summary: updatedSummary)
        if let index = savedRecords.firstIndex(where: { $0.id == updated.id }) {
            savedRecords[index] = updated
        } else {
            savedRecords.append(updated)
            savedRecords.sort { $0.session.startedAt > $1.session.startedAt }
        }
        results.hits.removeValue(forKey: updated.id)
        if isLoading { reloadGeneration += 1 }
        indexGeneration += 1
        selectedID = updated.id
    }

    private func cleanupRequests(for archive: [HistoryRecord]) -> [HistoryCleanupRequest] {
        let date = Date.now
        let calendar = Calendar.current
        return HistoryCleanupPeriod.allCases.map { period in
            let cutoff = period.policy.cutoff(at: date, calendar: calendar)
            let summaries: [TranscriptSessionSummary] = archive.compactMap { record in
                guard let summary = record.summary else { return nil }
                if let cutoff, !TranscriptRetentionPolicy.isExpired(summary, before: cutoff) { return nil }
                return summary
            }
            return HistoryCleanupRequest(period: period, summaries: summaries)
        }
    }

    private func cleanArchives(_ request: HistoryCleanupRequest) {
        pendingCleanup = nil
        do {
            try log.deleteSessions(request.summaries)
            let deleted = Set(request.summaries.map(\.id))
            savedRecords.removeAll { deleted.contains($0.id) }
            batchSelection.subtract(deleted)
            if isLoading { reloadGeneration += 1 }
            if let selectedID, deleted.contains(selectedID) { self.selectedID = nil }
        } catch {
            deleteError = L10n.tr("清理未完成。%@", error.localizedDescription)
            reloadGeneration += 1
        }
    }

    private func deleteSession(_ summary: TranscriptSessionSummary) {
        defer { pendingDelete = nil }
        guard log.current?.id != summary.id else { return }
        do {
            try log.deleteSession(summary)
            savedRecords.removeAll { $0.id == summary.id }
            batchSelection.remove(summary.id)
            if isLoading { reloadGeneration += 1 }
            if selectedID == summary.id { selectedID = nil }
        } catch {
            deleteError = error.localizedDescription
        }
    }

    private func matchesSearch(_ session: TranscriptSession) -> Bool {
        let term = displayedQuery
        if EchoFormatters.dateTimeString(from: session.startedAt).localizedCaseInsensitiveContains(term)
            || (session.customTitle?.localizedCaseInsensitiveContains(term) ?? false)
            || HistoryDayLabel.text(for: session.startedAt).localizedCaseInsensitiveContains(term)
            || session.engine.localizedCaseInsensitiveContains(term)
            || session.route.localizedCaseInsensitiveContains(term)
            || session.participants.contains(where: { $0.name.localizedCaseInsensitiveContains(term) })
            || session.interruptions?.contains(where: { $0.message.localizedCaseInsensitiveContains(term) }) == true {
            return true
        }
        return session.entries.contains { entry in
            entry.original.localizedCaseInsensitiveContains(term)
                || (entry.translation?.localizedCaseInsensitiveContains(term) ?? false)
                || (entry.starNote?.localizedCaseInsensitiveContains(term) ?? false)
        }
    }
}

private enum HistoryCleanupPeriod: CaseIterable, Hashable {
    case olderThan30Days, olderThan90Days, all

    var policy: TranscriptRetentionPolicy {
        switch self {
        case .olderThan30Days: .thirtyDays
        case .olderThan90Days: .ninetyDays
        case .all: .forever
        }
    }

    var title: String {
        if let days = policy.days { return L10n.tr("%@ 天前", "\(days)") }
        return L10n.tr("全部已保存会话")
    }
}

private struct HistoryCleanupRequest {
    let period: HistoryCleanupPeriod
    let summaries: [TranscriptSessionSummary]
}

private enum HistoryFilter: Hashable {
    case all, starred
}

struct HistoryRecord: Identifiable, Sendable {
    let session: TranscriptSession
    let summary: TranscriptSessionSummary?
    let starredCount: Int
    let searchIndex: String

    var id: UUID { session.id }

    var preview: String? { session.customTitle ?? session.entries.first?.original ?? session.interruptions?.first?.message }

    init(session: TranscriptSession, summary: TranscriptSessionSummary?) {
        self.session = session
        self.summary = summary
        self.starredCount = session.starredCount
        var parts: [String] = [
            EchoFormatters.dateTimeString(from: session.startedAt),
            HistoryDayLabel.text(for: session.startedAt),
            session.engine,
            session.route
        ]
        if let customTitle = session.customTitle, !customTitle.isEmpty {
            parts.append(customTitle)
        }
        parts.append(contentsOf: session.participants.map(\.name))
        if let interruptions = session.interruptions {
            parts.append(contentsOf: interruptions.map(\.message))
        }
        for entry in session.entries {
            parts.append(entry.original)
            if let translation = entry.translation {
                parts.append(translation)
            }
            if let note = entry.starNote { parts.append(note) }
        }
        self.searchIndex = parts.joined(separator: "\n").lowercased()
    }
}

/// Publish the query, filtered IDs and rich snippets together. Fallback substring
/// matching for dates, short words and unindexed archives never runs during rendering.
struct HistorySearchResults: Sendable {
    var query = ""
    var hits: [UUID: TranscriptSearchHit] = [:]
    var matchingIDs: Set<UUID> = []

    static func search(_ term: String, archive: [HistoryRecord], live: TranscriptSession?,
                       store: TranscriptIndexStore) -> Self {
        var result = Self(query: term)
        let words = term.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return Self() }
        for hit in store.search(term) { result.hits[hit.sessionID] = hit }
        for record in archive {
            if Task.isCancelled { return Self() }
            if record.summary == nil {
                result.hits[record.id] = TranscriptIndexStore.inMemorySearchHit(for: record.session, query: term)
            }
            if result.hits[record.id] != nil || words.allSatisfy({ record.searchIndex.contains($0) }) {
                result.matchingIDs.insert(record.id)
            }
        }
        if let live {
            result.hits[live.id] = TranscriptIndexStore.inMemorySearchHit(for: live, query: term)
        }
        return result
    }
}

private struct HistoryArchiveRail: View {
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
                .frame(width: 17, height: 28)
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

            TextField(L10n.tr("搜索会话"), text: $searchText, prompt: Text(L10n.tr("搜索字幕、发言者或日期")))
                .textFieldStyle(.plain)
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
                    .strokeBorder(HistoryPalette.accent.opacity(0.42))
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

private enum HistoryDayLabel {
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
        .accessibilityAddTraits(isSelected || selectionState == true ? .isSelected : [])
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
            .foregroundStyle(HistoryPalette.muted)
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

private struct HistoryPlaceholder: View {
    let title: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 25, weight: .semibold))
                .foregroundStyle(HistoryPalette.ink)
                .accessibilityAddTraits(.isHeader)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(HistoryArchiveActionStyle())
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: 360, alignment: .leading)
        .padding(.horizontal, 45)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}

private struct HistoryArchiveActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        ActionLabel(configuration: configuration, isEnabled: isEnabled)
    }

    private struct ActionLabel: View {
        let configuration: ButtonStyleConfiguration
        let isEnabled: Bool
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isEnabled && isHovered ? HistoryPalette.ink : HistoryPalette.muted)
                .padding(.horizontal, 5)
                .frame(minHeight: 26)
                .modifier(PanelControlSurface(
                    cornerRadius: 6, isHovered: isHovered,
                    isPressed: configuration.isPressed, focusInk: HistoryPalette.accent
                ))
                .onHover { isHovered = $0 }
        }
    }
}
