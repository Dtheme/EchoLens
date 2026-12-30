import AppKit
import Observation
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
                && (displayedQuery.isEmpty || results.matchingIDs.contains(session.id))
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
        let archive = archiveRecords(excluding: log.current?.id)
        let worker = Task.detached(priority: .userInitiated) {
            HistorySearchResults.search(term, archive: archive, store: .shared(for: folder))
        }
        let found = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled, term == query, indexGeneration == generation else { return }
        let updates = Observations { [log] in (log.revision, log.current) }
        for await (revision, session) in updates {
            let next = await found.includingLive(session)
            guard !Task.isCancelled, term == query, indexGeneration == generation else { return }
            guard revision == log.revision else { continue }
            if results != next { results = next }
        }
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
}

enum HistoryCleanupPeriod: CaseIterable, Hashable {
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

struct HistoryCleanupRequest {
    let period: HistoryCleanupPeriod
    let summaries: [TranscriptSessionSummary]
}

enum HistoryFilter: Hashable {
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
struct HistorySearchResults: Equatable, Sendable {
    var query = ""
    var hits: [UUID: TranscriptSearchHit] = [:]
    var matchingIDs: Set<UUID> = []

    static func search(_ term: String, archive: [HistoryRecord], store: TranscriptIndexStore) -> Self {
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
        return result
    }

    @concurrent
    func includingLive(_ session: TranscriptSession?) async -> Self {
        guard let session, !query.isEmpty, !Task.isCancelled else { return self }
        var result = self
        let metadata = [L10n.tr("进行中"), EchoFormatters.dateTimeString(from: session.startedAt),
                        HistoryDayLabel.text(for: session.startedAt)].joined(separator: " ")
        let remaining = query.split(whereSeparator: \.isWhitespace)
            .filter { !metadata.localizedCaseInsensitiveContains(String($0)) }
            .joined(separator: " ")
        let hit = TranscriptIndexStore.inMemorySearchHit(for: session, query: remaining)
        result.hits[session.id] = hit
        if remaining.isEmpty || hit != nil { result.matchingIDs.insert(session.id) }
        else { result.matchingIDs.remove(session.id) }
        return result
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

struct HistoryArchiveActionStyle: ButtonStyle {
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
