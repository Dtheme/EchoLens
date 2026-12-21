import Foundation
import Observation
import os

/// Speaker metadata stored with a session.
struct SpeakerInfo: Codable, Equatable, Sendable {
    let source: AudioSource
    let name: String
    let language: SpeechLanguage
    let targetLanguage: SpeechLanguage
    /// Original picker selection (optional for backwards compatibility with older JSON logs).
    var selection: LanguageSelection? = nil
    var automaticTarget: Bool? = nil

    var languageSummary: String {
        if selection == .auto {
            let pair = BilingualPair.chineseEnglish
            return automaticTarget == false
                ? L10n.tr("自动 (%@/%@) → %@", pair.primary.compactSymbol, pair.secondary.compactSymbol, targetLanguage.displayName)
                : pair.displayName
        }
        return "\(language.displayName) → \(targetLanguage.displayName)"
    }
}

struct TranscriptParticipant: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let source: AudioSource
    let languageSummary: String
    var capturedAsSourceLabel: Bool? = nil
    var detectedSpeaker: CaptionSpeaker? = nil

    var isSourceLabel: Bool {
        capturedAsSourceLabel ?? (name == source.defaultSpeakerName && id == Self.recordedID(source: source, name: name))
    }

    fileprivate static func recordedID(source: AudioSource, name: String) -> String {
        "recorded:\(source.rawValue):\(name)"
    }

    fileprivate static func detectedID(for speaker: CaptionSpeaker) -> String {
        "detected:\(speaker.ordinal)"
    }
}

enum TranscriptSpeakerChange: Sendable {
    case rename(id: String, name: String)
    case assign(captionID: UUID, speakerID: String)
    case add(captionID: UUID, name: String)
}

enum TranscriptArchiveChange: Sendable {
    case segment(previous: Caption, original: String, translation: String, translationEngine: String?)
    case title(String)
    case star(captionID: UUID, starred: Bool, note: String?)
}

struct TranscriptSpeakerEdits: Codable, Sendable {
    fileprivate var names: [String: String] = [:]
    fileprivate var assignments: [String: String] = [:]
    fileprivate var newParticipants: [TranscriptParticipant] = []
}

struct TranscriptInterruption: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let source: AudioSource
    let timestamp: Date
    let message: String
    var endTimestamp: Date? = nil
}

enum TranscriptTranslationStatus: String, Codable, Equatable, Sendable {
    case pending, unavailable

    var title: String {
        switch self {
        case .pending: L10n.tr("等待翻译")
        case .unavailable: L10n.tr("翻译未完成")
        }
    }
}

/// A persisted conversation session (one Start → Stop).
struct TranscriptSession: Codable, Identifiable, Sendable {
    let id: UUID
    let startedAt: Date
    var endedAt: Date?
    var speakers: [SpeakerInfo]
    var engine: String               // e.g. "Apple 本地翻译" / "DeepSeek (deepseek-chat)"
    var route: String                // "耳机" / "外放"
    var entries: [Caption]           // finalized captions only, chronological
    var speakerEdits: TranscriptSpeakerEdits? = nil
    var customTitle: String? = nil
    var interruptions: [TranscriptInterruption]? = nil
    var usesAudioSourceLabels: Bool? = nil
    var translationStatuses: [String: TranscriptTranslationStatus]? = nil

    var hasRecordContent: Bool { !entries.isEmpty || interruptions?.isEmpty == false }
    var starredCount: Int { entries.reduce(0) { $0 + ($1.starred ? 1 : 0) } }

    func translationStatus(for caption: Caption) -> TranscriptTranslationStatus? {
        guard TranscriptLog.availableTranslation(caption) == nil else { return nil }
        return translationStatuses?[caption.id.uuidString]
    }

    fileprivate mutating func storeTranslationStatus(_ status: TranscriptTranslationStatus?, for id: UUID) {
        let key = id.uuidString
        if let status {
            if translationStatuses == nil { translationStatuses = [:] }
            translationStatuses?[key] = status
        } else {
            translationStatuses?.removeValue(forKey: key)
            if translationStatuses?.isEmpty == true { translationStatuses = nil }
        }
    }

    var participants: [TranscriptParticipant] {
        var seen: Set<String> = []
        var result: [TranscriptParticipant] = []
        for speaker in speakers {
            let participant = recordedParticipant(speaker)
            if seen.insert(participant.id).inserted { result.append(withEditedName(participant)) }
        }
        for caption in entries where seen.insert(recordedID(for: caption)).inserted {
            result.append(withEditedName(recordedParticipant(caption)))
        }
        for participant in speakerEdits?.newParticipants ?? [] where seen.insert(participant.id).inserted {
            result.append(withEditedName(participant))
        }
        return result
    }

    var participantsByID: [String: TranscriptParticipant] {
        Dictionary(uniqueKeysWithValues: participants.map { ($0.id, $0) })
    }

    func participant(for caption: Caption, using known: [String: TranscriptParticipant]? = nil) -> TranscriptParticipant {
        let originalID = recordedID(for: caption)
        let assignedID = speakerEdits?.assignments[caption.id.uuidString] ?? originalID
        if let known {
            return known[assignedID] ?? withEditedName(recordedParticipant(caption))
        }
        if assignedID != originalID {
            if let manual = speakerEdits?.newParticipants.first(where: { $0.id == assignedID }) {
                return withEditedName(manual)
            }
            if let speaker = speakers.first(where: { TranscriptParticipant.recordedID(source: $0.source, name: $0.name) == assignedID }) {
                return withEditedName(recordedParticipant(speaker))
            }
            if let originalCaption = entries.first(where: { recordedID(for: $0) == assignedID }) {
                return withEditedName(recordedParticipant(originalCaption))
            }
        }
        return withEditedName(recordedParticipant(caption))
    }

    var nextParticipantName: String {
        let current = participants
        var ordinal = current.count(where: { !$0.isSourceLabel }) + 1
        while true {
            let candidate = CaptionSpeaker(ordinal: ordinal).name
            if !current.contains(where: { $0.name.caseInsensitiveCompare(candidate) == .orderedSame }) {
                return candidate
            }
            ordinal += 1
        }
    }

    var endedAtForDisplay: Date? {
        let end: Date?
        if let endedAt {
            end = endedAt
        } else {
            let speechEnd = entries.lazy.map { max($0.startedAt, $0.speechUpdatedAt ?? $0.updatedAt) }.max()
            let noteEnd = interruptions?.lazy.map { $0.endTimestamp ?? $0.timestamp }.max()
            end = [speechEnd, noteEnd].compactMap { $0 }.max()
        }
        return end.map { max(startedAt, $0) }
    }

    var title: String {
        if let customTitle { return customTitle }
        return L10n.tr("会话 %@", TranscriptLog.CachedFormatters.formatSessionTitle(startedAt))
    }

    fileprivate mutating func applyArchiveChange(_ change: TranscriptArchiveChange) throws {
        switch change {
        case .segment(let previous, let original, let translation, let engine):
            guard let index = entries.firstIndex(where: { $0.id == previous.id }) else {
                throw TranscriptArchiveEditError.segmentChanged
            }
            var entry = entries[index]
            guard entry.original == previous.original,
                  entry.recordedOriginal == previous.recordedOriginal,
                  entry.translation == previous.translation,
                  entry.translationEngine == previous.translationEngine,
                  entry.translationSourceBeforeEdit == previous.translationSourceBeforeEdit else {
                throw TranscriptArchiveEditError.segmentChanged
            }
            let original = original.trimmingCharacters(in: .whitespacesAndNewlines)
            let translation = translation.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !original.isEmpty else { throw TranscriptArchiveEditError.missingOriginal }
            let updatedTranslation = translation.isEmpty ? nil : translation
            if original != entry.original {
                let recordedOriginal = entry.recordedOriginal ?? entry.original
                entry.recordedOriginal = original == recordedOriginal ? nil : recordedOriginal
            }
            if updatedTranslation == nil || updatedTranslation != entry.translation || engine != nil {
                entry.translationEngine = updatedTranslation == nil ? nil : engine
                entry.translationSourceBeforeEdit = nil
            } else if original != entry.original {
                let translatedOriginal = entry.translationSourceBeforeEdit ?? entry.original
                entry.translationSourceBeforeEdit = original == translatedOriginal ? nil : translatedOriginal
            }
            entry.original = original
            entry.translation = updatedTranslation
            entries[index] = entry
            if updatedTranslation != nil { storeTranslationStatus(nil, for: entry.id) }
        case .title(let input):
            let title = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard title.count <= 100, !title.contains(where: \.isNewline) else {
                throw TranscriptArchiveEditError.invalidTitle
            }
            customTitle = title.isEmpty ? nil : title
        case .star(let captionID, let starred, let note):
            guard let index = entries.firstIndex(where: { $0.id == captionID }) else {
                throw TranscriptArchiveEditError.segmentChanged
            }
            entries[index].applyStar(starred, note: note)
        }
    }

    fileprivate mutating func applySpeakerChange(_ change: TranscriptSpeakerChange) throws {
        var edits = speakerEdits ?? TranscriptSpeakerEdits()
        let known = participants

        func validateName(_ input: String, excluding id: String? = nil) throws -> String {
            let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !name.contains(where: \.isNewline) else { throw TranscriptSpeakerEditError.invalidName }
            guard !known.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw TranscriptSpeakerEditError.duplicateName
            }
            return name
        }

        switch change {
        case .rename(let id, let name):
            guard known.contains(where: { $0.id == id }) else { throw TranscriptSpeakerEditError.participantMissing }
            edits.names[id] = try validateName(name, excluding: id)
        case .assign(let captionID, let speakerID):
            guard let caption = entries.first(where: { $0.id == captionID }) else { throw TranscriptSpeakerEditError.captionMissing }
            guard known.contains(where: { $0.id == speakerID }) else { throw TranscriptSpeakerEditError.participantMissing }
            edits.assignments[captionID.uuidString] = speakerID == recordedID(for: caption) ? nil : speakerID
        case .add(let captionID, let name):
            guard let caption = entries.first(where: { $0.id == captionID }) else { throw TranscriptSpeakerEditError.captionMissing }
            let participant = TranscriptParticipant(
                id: "manual:\(UUID().uuidString)", name: try validateName(name), source: caption.source,
                languageSummary: "\(caption.sourceLanguage.displayName) → \(caption.targetLanguage.displayName)"
            )
            edits.newParticipants.append(participant)
            edits.assignments[captionID.uuidString] = participant.id
        }
        speakerEdits = edits
    }

    private func recordedParticipant(_ speaker: SpeakerInfo) -> TranscriptParticipant {
        TranscriptParticipant(id: TranscriptParticipant.recordedID(source: speaker.source, name: speaker.name),
                              name: speaker.name, source: speaker.source, languageSummary: speaker.languageSummary,
                              capturedAsSourceLabel: usesAudioSourceLabels)
    }

    private func recordedParticipant(_ caption: Caption) -> TranscriptParticipant {
        if caption.detectedSpeaker == nil,
           let speaker = speakers.first(where: { $0.source == caption.source && $0.name == caption.speaker }) {
            return recordedParticipant(speaker)
        }
        return TranscriptParticipant(id: recordedID(for: caption),
                                     name: caption.displaySpeakerName, source: caption.source,
                                     languageSummary: "\(caption.sourceLanguage.displayName) → \(caption.targetLanguage.displayName)",
                                     capturedAsSourceLabel: caption.detectedSpeaker == nil ? usesAudioSourceLabels : false,
                                     detectedSpeaker: caption.detectedSpeaker)
    }

    private func recordedID(for caption: Caption) -> String {
        if let speaker = caption.detectedSpeaker { return TranscriptParticipant.detectedID(for: speaker) }
        return TranscriptParticipant.recordedID(source: caption.source, name: caption.speaker)
    }

    private func withEditedName(_ participant: TranscriptParticipant) -> TranscriptParticipant {
        guard let name = speakerEdits?.names[participant.id] else { return participant }
        return TranscriptParticipant(id: participant.id, name: name, source: participant.source,
                                     languageSummary: participant.languageSummary,
                                     capturedAsSourceLabel: participant.capturedAsSourceLabel,
                                     detectedSpeaker: participant.detectedSpeaker)
    }
}

/// Lightweight listing info for the history window.
struct TranscriptSessionSummary: Identifiable, Sendable {
    let id: UUID
    let url: URL                     // JSON file
    let startedAt: Date
    let endedAt: Date?
    let entryCount: Int
    let preview: String
}

enum TranscriptRetentionPolicy: String, CaseIterable, Sendable {
    case forever, sevenDays, thirtyDays, ninetyDays

    static let preferenceKey = "transcriptRetentionPolicy"

    var days: Int? {
        switch self {
        case .forever: nil
        case .sevenDays: 7
        case .thirtyDays: 30
        case .ninetyDays: 90
        }
    }

    var title: String { days.map { L10n.tr("%@ 天", "\($0)") } ?? L10n.tr("永久保留") }

    func cutoff(at date: Date, calendar: Calendar) -> Date? {
        days.flatMap { calendar.date(byAdding: .day, value: -$0, to: date) }
    }

    static func isExpired(_ summary: TranscriptSessionSummary, before cutoff: Date) -> Bool {
        isExpired(endedAt: summary.endedAt, startedAt: summary.startedAt, before: cutoff)
    }

    fileprivate static func isExpired(endedAt: Date?, startedAt: Date, before cutoff: Date) -> Bool {
        (endedAt ?? startedAt) < cutoff
    }
}

struct TranscriptRetentionResult: Sendable {
    var trashedCount = 0
    var failedCount = 0
    var partialCount = 0
    var failureMessage: String?
}

private enum TranscriptTrashError: LocalizedError {
    case unsafeFile
    case markdownNotRestored(String)

    var errorDescription: String? {
        switch self {
        case .unsafeFile: L10n.tr("归档内存在非普通文件，已保留。")
        case .markdownNotRestored(let reason): L10n.tr("Markdown 已移到废纸篓，JSON 仍在归档中。%@", reason)
        }
    }
}

enum TranscriptDeletionError: LocalizedError {
    case stillRecording
    case recordChanged

    var errorDescription: String? {
        switch self {
        case .stillRecording: L10n.tr("正在录制的会话无法删除。")
        case .recordChanged: L10n.tr("会话文件已变更，请刷新会话列表。")
        }
    }
}

enum TranscriptSpeakerEditError: LocalizedError {
    case stillRecording
    case recordChanged
    case invalidName
    case duplicateName
    case participantMissing
    case captionMissing

    var errorDescription: String? {
        switch self {
        case .stillRecording: L10n.tr("请在录制结束并保存后编辑发言者。")
        case .recordChanged: L10n.tr("会话文件已变更，请刷新会话列表。")
        case .invalidName: L10n.tr("请输入一行发言者名称。")
        case .duplicateName: L10n.tr("此会话已经有同名发言者。")
        case .participantMissing: L10n.tr("找不到这位发言者，请刷新会话记录。")
        case .captionMissing: L10n.tr("找不到这条字幕，请刷新会话记录。")
        }
    }
}

enum TranscriptArchiveEditError: LocalizedError {
    case stillRecording, recordChanged, segmentChanged, missingOriginal, invalidTitle

    var errorDescription: String? {
        switch self {
        case .stillRecording: L10n.tr("请等这场会话录制结束并保存。")
        case .recordChanged: L10n.tr("会话文件已变更，请刷新会话列表。")
        case .segmentChanged: L10n.tr("这段字幕已修改，请取消编辑并刷新会话记录。")
        case .missingOriginal: L10n.tr("请填写原文。")
        case .invalidTitle: L10n.tr("请输入一行标题，最多 100 个字符。")
        }
    }
}

/// Persists finalized captions to disk while a session runs.
///
/// Stores one JSON file and a human-readable Markdown copy per session.
@MainActor
@Observable
final class TranscriptLog {
    static let shared = TranscriptLog()
    nonisolated static let supplementReviewLabel = L10n.tr("%@ · 待核对", Caption.overlapSupplementLabel)

    /// Incremented on every session/entry mutation so live views update immediately.
    private(set) var revision = 0
    private(set) var retentionRevision = 0
    private(set) var lastRetentionResult: TranscriptRetentionResult?

    private nonisolated static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "EchoLens/Transcripts", directoryHint: .isDirectory)
    }

    static var directory: URL {
        let folder = defaultDirectory
        try? createStorageDirectory(folder)
        return folder
    }

    private let storageDirectory: URL
    private let moveToTrash: @Sendable (URL) throws -> URL?
    private let writeQueue = DispatchQueue(label: "EchoLens.TranscriptLog", qos: .userInitiated)
    private(set) var current: TranscriptSession?
    private var currentWriteError: String?
    private var pendingWrites: [String: (session: TranscriptSession, error: String)] = [:]
    private var isRetrying = false
    private var currentBaseName: String?
    private var entryIndexes: [UUID: Int] = [:]
    private var flushTask: Task<Void, Never>?
    private var writeGeneration = 0
    private var retentionGeneration = 0
    /// Append-only crash journal for the live session; created only once the session has record content.
    private var journalWriter: TranscriptJournal.Writer?
    /// Journals kept for sessions whose final save failed, keyed by base name (retried with `pendingWrites`).
    private var pendingJournals: [String: TranscriptJournal.Writer] = [:]

    /// Full `.json` + `.md` checkpoints run at this cadence while the journal captures every change in O(1).
    nonisolated static let checkpointInterval: Duration = .seconds(12)

    init(storageDirectory: URL? = nil, moveToTrash: (@Sendable (URL) throws -> URL?)? = nil) {
        self.storageDirectory = storageDirectory ?? Self.defaultDirectory
        self.moveToTrash = moveToTrash ?? { try Self.trashItem($0) }
    }

    var persistenceError: String? {
        currentWriteError ?? pendingWrites.values.first?.error
    }

    var unsavedSessions: [TranscriptSession] {
        pendingWrites.values.map(\.session).filter(\.hasRecordContent).sorted { $0.startedAt > $1.startedAt }
    }

    // MARK: Session lifecycle

    func beginSession(speakers: [SpeakerInfo], engine: String, route: String, at now: Date = Date()) {
        endSession()
        let id = UUID()
        current = TranscriptSession(id: id, startedAt: now, endedAt: nil,
                                    speakers: speakers, engine: engine, route: route, entries: [],
                                    usesAudioSourceLabels: true)
        currentBaseName = "\(Self.CachedFormatters.formatFileTimestamp(now))-\(id.uuidString)"
        revision += 1
    }

    /// Update the active session's engine description without ending the session.
    func updateEngine(_ engine: String) {
        guard current != nil else { return }
        current!.engine = engine
        revision += 1
        journalHeaderChange()
        scheduleFlush()
    }

    /// Update the active session's audio route label without ending the session.
    func updateRoute(_ route: String) {
        guard current != nil else { return }
        current!.route = route
        revision += 1
        journalHeaderChange()
        scheduleFlush()
    }

    func recordInterruption(source: AudioSource, message: String, at timestamp: Date = .now, through end: Date? = nil) {
        guard let wasEmpty = current.map({ !$0.hasRecordContent }) else { return }
        let endTimestamp = end.flatMap { $0 > timestamp ? $0 : nil }
        let event = TranscriptInterruption(id: UUID(), source: source, timestamp: timestamp, message: message, endTimestamp: endTimestamp)
        if current?.interruptions == nil { current?.interruptions = [] }
        current?.interruptions?.append(event)
        revision += 1
        journal(.interruption(event))
        if wasEmpty { flushInBackground() }
        else { scheduleFlush() }
    }

    /// Insert or update a finalized caption (translations can arrive / be refined later).
    func record(_ caption: Caption, translationStatus: TranscriptTranslationStatus? = nil) {
        guard let startedAt = current?.startedAt, caption.startedAt >= startedAt, caption.isFinal,
              !caption.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let wasEmpty = !current!.hasRecordContent
        var stored = caption
        if let idx = entryIndexes[caption.id] {
            guard current!.entries[idx].isOverlapSupplement == caption.isOverlapSupplement else { return }
            if stored.detectedSpeaker == nil { stored.detectedSpeaker = current!.entries[idx].detectedSpeaker }
            if stored.isStarred == nil {
                stored.isStarred = current!.entries[idx].isStarred
                stored.starNote = current!.entries[idx].starNote
            }
            current!.entries[idx] = stored
        } else {
            let index = current!.entries.last.map { !Self.precedes(caption, $0) } == true
                ? current!.entries.count
                : current!.entries.firstIndex { Self.precedes(caption, $0) } ?? current!.entries.count
            current!.entries.insert(caption, at: index)
            reindexEntries(from: index)
        }
        let previousStatus = current?.translationStatuses?[caption.id.uuidString]
        if let desiredStatus = translationStatus ?? previousStatus {
            let translated = Self.availableTranslation(caption) != nil || caption.sourceLanguage.matchesTranslationLanguage(caption.targetLanguage)
            let status = translated ? nil : desiredStatus
            if status != previousStatus { current?.storeTranslationStatus(status, for: caption.id) }
        }
        revision += 1
        journal(.upsert(caption: stored, status: current?.translationStatuses?[caption.id.uuidString]))
        if wasEmpty { flushInBackground() }
        else { scheduleFlush() }
    }

    func remove(id: UUID) {
        guard current != nil, let index = entryIndexes.removeValue(forKey: id) else { return }
        current!.entries.remove(at: index)
        current?.storeTranslationStatus(nil, for: id)
        reindexEntries(from: index)
        revision += 1
        journal(.removeCaption(captionID: id))
        scheduleFlush()
    }

    private func reindexEntries(from index: Int) {
        for offset in index..<current!.entries.count {
            entryIndexes[current!.entries[offset].id] = offset
        }
    }

    func updateTranslation(for caption: Caption) {
        guard let idx = entryIndexes[caption.id], let current else { return }
        var updated = caption
        updated.detectedSpeaker = current.entries[idx].detectedSpeaker
        updated.recognitionIncomplete = current.entries[idx].recognitionIncomplete
        record(updated)
    }

    func setTranslationStatus(_ status: TranscriptTranslationStatus?, for id: UUID) {
        guard let idx = entryIndexes[id], let caption = current?.entries[idx] else { return }
        let requiresTranslation = !caption.sourceLanguage.matchesTranslationLanguage(caption.targetLanguage)
        let effectiveStatus = requiresTranslation && Self.availableTranslation(caption) == nil ? status : nil
        guard current?.translationStatuses?[id.uuidString] != effectiveStatus else { return }
        current?.storeTranslationStatus(effectiveStatus, for: id)
        revision += 1
        journal(.translation(captionID: id, translation: caption.translation, engine: caption.translationEngine,
                             updatedAt: caption.updatedAt, status: effectiveStatus))
        scheduleFlush()
    }

    func updateSpeaker(id: UUID, detectedSpeaker: CaptionSpeaker?) {
        guard let idx = entryIndexes[id], current?.entries[idx].detectedSpeaker != detectedSpeaker else { return }
        current?.entries[idx].detectedSpeaker = detectedSpeaker
        revision += 1
        journal(.speaker(captionID: id, detectedSpeaker: detectedSpeaker))
        scheduleFlush()
    }

    /// Stars or unstars a caption in the live session. Returns `false` when the caption is not being recorded.
    @discardableResult
    func setStarred(_ starred: Bool, note: String? = nil, for id: UUID) -> Bool {
        guard let idx = entryIndexes[id], var entry = current?.entries[idx] else { return false }
        entry.applyStar(starred, note: note)
        guard entry.isStarred != current?.entries[idx].isStarred || entry.starNote != current?.entries[idx].starNote else {
            return true
        }
        current?.entries[idx] = entry
        revision += 1
        journal(.star(captionID: id, starred: entry.starred, note: entry.starNote))
        scheduleFlush()
        return true
    }

    func isStarred(_ id: UUID) -> Bool {
        entryIndexes[id].flatMap { current?.entries[$0].starred } ?? false
    }

    func endSession() {
        guard current != nil else { return }
        current!.endedAt = max(Date(), current!.startedAt)
        current!.translationStatuses = current!.translationStatuses?.mapValues { $0 == .pending ? .unavailable : $0 }
        flushTask?.cancel()
        flushTask = nil
        if let session = current, let base = currentBaseName {
            writeGeneration += 1
            let folder = storageDirectory
            journal(.end(endedAt: session.endedAt ?? session.startedAt))
            let writer = journalWriter
            let error = writeQueue.sync { () -> String? in
                let error = Self.write(session, base: base, to: folder)
                if error == nil { Self.sealJournal(writer, sessionID: session.id) }
                return error
            }
            if let error {
                pendingWrites[base] = (session, error)
                if let writer { pendingJournals[base] = writer }
            }
        }
        journalWriter = nil
        currentWriteError = nil
        current = nil
        currentBaseName = nil
        entryIndexes.removeAll(keepingCapacity: true)
        revision += 1
    }

    func retryUnsavedSessions() async {
        if currentWriteError != nil { flushInBackground() }
        guard !isRetrying, !pendingWrites.isEmpty else { return }
        isRetrying = true
        defer { isRetrying = false }
        let attempts = pendingWrites.mapValues(\.session)
        let journals = pendingJournals
        let folder = storageDirectory
        let errors: [String: String] = await withCheckedContinuation { continuation in
            writeQueue.async {
                var errors: [String: String] = [:]
                for (base, session) in attempts {
                    let error = Self.write(session, base: base, to: folder)
                    errors[base] = error
                    if error == nil { Self.sealJournal(journals[base], sessionID: session.id) }
                }
                continuation.resume(returning: errors)
            }
        }
        for (base, session) in attempts {
            pendingWrites[base] = errors[base].map { (session, $0) }
            if errors[base] == nil { pendingJournals[base] = nil }
        }
    }

    // MARK: Journal

    /// Appends events to the live session's `.jsonl` journal. The first append writes a full snapshot
    /// (header + every entry), so replay never depends on events from before the journal existed.
    private func journal(_ event: TranscriptJournal.Event) {
        // Removing the last caption still needs a journal entry. Otherwise replay brings it back.
        guard let session = current, session.hasRecordContent || journalWriter != nil,
              let base = currentBaseName else { return }
        let events: [TranscriptJournal.Event]
        let writer: TranscriptJournal.Writer
        if let existing = journalWriter {
            writer = existing
            events = [event]
        } else {
            let url = storageDirectory.appending(path: "\(base).\(Self.journalExtension)")
            writer = TranscriptJournal.Writer(url: url)
            journalWriter = writer
            TranscriptJournal.registerActive(sessionID: session.id, journalURL: url)
            events = Self.snapshotEvents(for: session) + (event.isEnd ? [event] : [])
        }
        writeQueue.async {
            do { try writer.append(events) }
            catch { EchoLog.session.error("Transcript journal append failed: \(error.localizedDescription, privacy: .private)") }
        }
    }

    private func journalHeaderChange() {
        guard let session = current, journalWriter != nil else { return }
        journal(.header(Self.header(for: session)))
    }

    nonisolated static let journalExtension = "jsonl"

    private nonisolated static func header(for session: TranscriptSession) -> TranscriptJournal.HeaderPayload {
        TranscriptJournal.HeaderPayload(id: session.id, startedAt: session.startedAt, speakers: session.speakers,
                                        engine: session.engine, route: session.route,
                                        usesAudioSourceLabels: session.usesAudioSourceLabels)
    }

    private nonisolated static func snapshotEvents(for session: TranscriptSession) -> [TranscriptJournal.Event] {
        var events: [TranscriptJournal.Event] = [.header(header(for: session))]
        events += session.entries.map { .upsert(caption: $0, status: session.translationStatuses?[$0.id.uuidString]) }
        events += (session.interruptions ?? []).map { .interruption($0) }
        if let title = session.customTitle { events.append(.title(customTitle: title)) }
        if let edits = session.speakerEdits { events.append(.speakerEdits(edits)) }
        return events
    }

    /// Runs on `writeQueue` after the canonical `.json`/`.md` are safely on disk.
    private nonisolated static func sealJournal(_ writer: TranscriptJournal.Writer?, sessionID: UUID) {
        guard let writer else { return }
        try? writer.discard()
        TranscriptJournal.unregisterActive(sessionID: sessionID, journalURL: writer.url)
    }

    /// Compacts journals left behind by a crash or power loss into canonical `.json` + `.md` archives.
    /// Journals belonging to a live or pending session are skipped. Returns the number recovered.
    @discardableResult
    nonisolated static func recoverUnsealedJournals(in folder: URL? = nil) -> Int {
        let directory = folder ?? defaultDirectory
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey], options: .skipsHiddenFiles
        ) else { return 0 }
        var recovered = 0
        for journal in files where journal.pathExtension.lowercased() == journalExtension {
            guard !TranscriptJournal.isActive(journalURL: journal),
                  (try? isRegularArchiveFile(journal)) == true else { continue }
            let base = journal.deletingPathExtension().lastPathComponent
            guard var session = TranscriptJournal.replay(url: journal) else { continue }
            if session.endedAt == nil {
                session.endedAt = session.endedAtForDisplay ?? session.startedAt
                session.translationStatuses = session.translationStatuses?.mapValues { $0 == .pending ? .unavailable : $0 }
            }
            guard write(session, base: base, to: directory) == nil else { continue }
            try? FileManager.default.removeItem(at: journal)
            recovered += 1
        }
        return recovered
    }

    // MARK: Disk

    private func scheduleFlush() {
        guard flushTask == nil else { return }
        // The journal already captures every change; full rewrites only checkpoint at a slower cadence.
        let interval: Duration = journalWriter == nil ? .seconds(1) : Self.checkpointInterval
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled, let self else { return }
            self.flushTask = nil
            self.flushInBackground()
        }
    }

    private func flushInBackground() {
        guard let session = current, let base = currentBaseName else { return }
        let folder = storageDirectory
        writeGeneration += 1
        let generation = writeGeneration
        writeQueue.async { [weak self] in
            let error = Self.write(session, base: base, to: folder)
            Task { @MainActor [weak self] in
                guard let self, self.writeGeneration == generation else { return }
                self.currentWriteError = error
            }
        }
    }

    private nonisolated static func createStorageDirectory(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
    }

    private nonisolated static let transcriptDateFormat = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private nonisolated static func encode(_ session: TranscriptSession) throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .custom { date, encoder in
            var value = encoder.singleValueContainer()
            try value.encode(transcriptDateFormat.format(date))
        }
        return try enc.encode(session)
    }

    private nonisolated static func write(_ session: TranscriptSession, base: String, to folder: URL) -> String? {
        let json = folder.appending(path: "\(base).json")
        let markdown = folder.appending(path: "\(base).md")
        do {
            if !session.hasRecordContent {
                try removeFiles(json: json, markdown: markdown)
                TranscriptIndexStore.existingStore(for: folder)?.removeSession(id: session.id)
                return nil
            }
            try createStorageDirectory(folder)
            let data = try encode(session)
            try data.write(to: json, options: .atomic)
            try Self.markdown(for: session).write(to: markdown, atomically: true, encoding: .utf8)
            if session.endedAt != nil {
                TranscriptIndexStore.existingStore(for: folder)?.upsertSession(session, fileURL: json)
            }
            return nil
        } catch {
            return L10n.tr("会话记录保存失败：%@", error.localizedDescription)
        }
    }

    // MARK: History

    nonisolated static func listHistory(in folder: URL? = nil) throws
        -> [(summary: TranscriptSessionSummary, session: TranscriptSession)] {
        try readHistory(in: folder).sessions
    }

    nonisolated static func readHistory(in folder: URL? = nil) throws -> (
        sessions: [(summary: TranscriptSessionSummary, session: TranscriptSession)], unreadableCount: Int
    ) {
        try readHistory(in: folder, checkCancellation: { try Task.checkCancellation() })
    }

    private nonisolated static func readHistory(in folder: URL?, checkCancellation: () throws -> Void) throws -> (
        sessions: [(summary: TranscriptSessionSummary, session: TranscriptSession)], unreadableCount: Int
    ) {
        recoverUnsealedJournals(in: folder)
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: folder ?? defaultDirectory,
                                                               includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                                               options: .skipsHiddenFiles)
        } catch CocoaError.fileReadNoSuchFile {
            return ([], 0)
        } catch CocoaError.fileNoSuchFile {
            return ([], 0)
        }
        var sessions: [(summary: TranscriptSessionSummary, session: TranscriptSession)] = []
        var unreadableCount = 0
        for url in files where url.pathExtension.lowercased() == "json" {
            try checkCancellation()
            guard (try? isRegularArchiveFile(url)) == true, let s = load(url) else {
                unreadableCount += 1
                continue
            }
            let preview = s.entries.first.map { "\(s.participant(for: $0).name)：\($0.original)" }
                ?? s.interruptions?.first?.message ?? ""
            let summary = TranscriptSessionSummary(id: s.id, url: url, startedAt: s.startedAt, endedAt: s.endedAtForDisplay,
                                                   entryCount: s.entries.count, preview: preview)
            sessions.append((summary, s))
        }
        sessions.sort { $0.summary.startedAt > $1.summary.startedAt }
        return (sessions, unreadableCount)
    }

    nonisolated static func load(_ url: URL) -> TranscriptSession? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            return try transcriptDateFormat.parse(value)
        }
        guard var session = try? dec.decode(TranscriptSession.self, from: data) else { return nil }
        session.entries.sort(by: precedes)
        return session
    }

    private nonisolated static func precedes(_ first: Caption, _ second: Caption) -> Bool {
        if first.startedAt != second.startedAt { return first.startedAt < second.startedAt }
        return !first.isOverlapSupplement && second.isOverlapSupplement
    }

    func previewRetention(_ policy: TranscriptRetentionPolicy, at date: Date = .now,
                          calendar: Calendar = .current) async throws -> Int {
        guard let cutoff = policy.cutoff(at: date, calendar: calendar) else { return 0 }
        return try await withExpiredSessions(before: cutoff) { summaries, _ in summaries.count }
    }

    @discardableResult
    func applyRetention(_ policy: TranscriptRetentionPolicy, at date: Date = .now,
                        calendar: Calendar = .current) async throws -> TranscriptRetentionResult {
        guard let cutoff = policy.cutoff(at: date, calendar: calendar) else { return TranscriptRetentionResult() }
        retentionGeneration += 1
        let generation = retentionGeneration
        let moveToTrash = moveToTrash
        do {
            let result: TranscriptRetentionResult = try await withExpiredSessions(before: cutoff) { summaries, isCancelled in
                var result = TranscriptRetentionResult()
                for summary in summaries {
                    if isCancelled() {
                        if result.trashedCount == 0 && result.failedCount == 0 { throw CancellationError() }
                        break
                    }
                    do {
                        try Self.trashArchive(summary, before: cutoff, moveToTrash: moveToTrash)
                        TranscriptIndexStore.existingStore(for: summary.url.deletingLastPathComponent())?
                            .removeSession(id: summary.id)
                        result.trashedCount += 1
                    } catch {
                        result.failedCount += 1
                        if let trashError = error as? TranscriptTrashError, case .markdownNotRestored = trashError {
                            result.partialCount += 1
                            result.failureMessage = error.localizedDescription
                        } else if result.failureMessage == nil {
                            result.failureMessage = error.localizedDescription
                        }
                    }
                }
                return result
            }
            if result.trashedCount > 0 {
                retentionRevision += 1
                revision += 1
            }
            if generation == retentionGeneration { lastRetentionResult = result }
            return result
        } catch {
            if !(error is CancellationError), generation == retentionGeneration {
                lastRetentionResult = TranscriptRetentionResult(failureMessage: L10n.tr("无法读取会话归档。%@", error.localizedDescription))
            }
            throw error
        }
    }

    private func withExpiredSessions<Value: Sendable>(before cutoff: Date,
        _ action: @escaping @Sendable ([TranscriptSessionSummary], @Sendable () -> Bool) throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let folder = storageDirectory
        var protectedIDs = Set(pendingWrites.values.map { $0.session.id })
        if let current { protectedIDs.insert(current.id) }
        var protectedNames = Set(pendingWrites.keys)
        if let currentBaseName { protectedNames.insert(currentBaseName) }
        let excludedIDs = protectedIDs
        let excludedNames = protectedNames
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let isCancelled: @Sendable () -> Bool = { cancelled.withLock { $0 } }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                writeQueue.async {
                    continuation.resume(with: Result {
                        func checkCancellation() throws {
                            if isCancelled() { throw CancellationError() }
                        }
                        try checkCancellation()
                        let history = try Self.readHistory(in: folder, checkCancellation: checkCancellation)
                        let expired = history.sessions.map(\.summary).filter { summary in
                            !excludedIDs.contains(summary.id) &&
                                !excludedNames.contains(summary.url.deletingPathExtension().lastPathComponent) &&
                                TranscriptRetentionPolicy.isExpired(summary, before: cutoff)
                        }
                        try checkCancellation()
                        return try action(expired, isCancelled)
                    })
                }
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    private nonisolated static func isRegularArchiveFile(_ file: URL) throws -> Bool {
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        return values.isRegularFile == true && values.isSymbolicLink == false
    }

    private nonisolated static func trashItem(_ file: URL) throws -> URL? {
        var destination: NSURL?
        try FileManager.default.trashItem(at: file, resultingItemURL: &destination)
        return destination as URL?
    }

    private nonisolated static func trashArchive(_ summary: TranscriptSessionSummary, before cutoff: Date,
                                                  moveToTrash: (URL) throws -> URL?) throws {
        let json = summary.url
        guard try isRegularArchiveFile(json), let session = load(json), session.id == summary.id,
              TranscriptRetentionPolicy.isExpired(endedAt: session.endedAtForDisplay, startedAt: session.startedAt, before: cutoff) else {
            throw TranscriptDeletionError.recordChanged
        }

        let markdown = json.deletingPathExtension().appendingPathExtension("md")
        do {
            guard try isRegularArchiveFile(markdown) else { throw TranscriptTrashError.unsafeFile }
        } catch CocoaError.fileReadNoSuchFile {
            _ = try moveToTrash(json)
            return
        } catch CocoaError.fileNoSuchFile {
            _ = try moveToTrash(json)
            return
        }

        let trashedMarkdown = try moveToTrash(markdown)
        do {
            _ = try moveToTrash(json)
        } catch {
            if let trashedMarkdown {
                do {
                    try FileManager.default.moveItem(at: trashedMarkdown, to: markdown)
                } catch let restoreError {
                    throw TranscriptTrashError.markdownNotRestored(restoreError.localizedDescription)
                }
            } else {
                throw TranscriptTrashError.markdownNotRestored(error.localizedDescription)
            }
            throw error
        }
    }

    func deleteSession(_ summary: TranscriptSessionSummary) throws {
        try deleteSessions([summary])
    }

    func deleteSessions(_ summaries: [TranscriptSessionSummary]) throws {
        guard !summaries.isEmpty else { return }
        let pendingIDs = Set(pendingWrites.values.map { $0.session.id })
        for summary in summaries {
            guard current?.id != summary.id else { throw TranscriptDeletionError.stillRecording }
            guard !pendingIDs.contains(summary.id), summary.url.isFileURL,
                  summary.url.pathExtension.lowercased() == "json",
                  summary.url.deletingLastPathComponent().standardizedFileURL.path == storageDirectory.standardizedFileURL.path else {
                throw TranscriptDeletionError.recordChanged
            }
        }
        defer { revision += 1 }
        try writeQueue.sync {
            for summary in summaries { try Self.delete(summary) }
        }
    }

    func editSpeaker(in summary: TranscriptSessionSummary, change: TranscriptSpeakerChange) throws -> TranscriptSession {
        try editSavedSession(in: summary,
                             recordingError: TranscriptSpeakerEditError.stillRecording,
                             changedError: TranscriptSpeakerEditError.recordChanged) { session in
            try session.applySpeakerChange(change)
        }
    }

    func editArchive(in summary: TranscriptSessionSummary, change: TranscriptArchiveChange) throws -> TranscriptSession {
        try editSavedSession(in: summary,
                             recordingError: TranscriptArchiveEditError.stillRecording,
                             changedError: TranscriptArchiveEditError.recordChanged) { session in
            try session.applyArchiveChange(change)
        }
    }

    private func editSavedSession(in summary: TranscriptSessionSummary, recordingError: any Error,
                                  changedError: any Error, update: (inout TranscriptSession) throws -> Void) throws -> TranscriptSession {
        guard current?.id != summary.id else { throw recordingError }
        guard !pendingWrites.values.contains(where: { $0.session.id == summary.id }),
              summary.url.isFileURL, summary.url.pathExtension.lowercased() == "json",
              summary.url.deletingLastPathComponent().standardizedFileURL.path == storageDirectory.standardizedFileURL.path else {
            throw changedError
        }

        let updated = try writeQueue.sync {
            guard var session = Self.load(summary.url), session.id == summary.id else {
                throw changedError
            }
            try update(&session)
            try Self.writeEditedSession(session, to: summary.url)
            TranscriptIndexStore.existingStore(for: summary.url.deletingLastPathComponent())?
                .upsertSession(session, fileURL: summary.url)
            return session
        }
        revision += 1
        return updated
    }

    private nonisolated static func writeEditedSession(_ session: TranscriptSession, to json: URL) throws {
        let markdownURL = json.deletingPathExtension().appendingPathExtension("md")
        let previousMarkdown: Data?
        do {
            previousMarkdown = try Data(contentsOf: markdownURL)
        } catch CocoaError.fileReadNoSuchFile {
            previousMarkdown = nil
        } catch CocoaError.fileNoSuchFile {
            previousMarkdown = nil
        }
        let data = try encode(session)
        try markdown(for: session).write(to: markdownURL, atomically: true, encoding: .utf8)
        do {
            try data.write(to: json, options: .atomic)
        } catch {
            if let previousMarkdown { try previousMarkdown.write(to: markdownURL, options: .atomic) }
            else { try FileManager.default.removeItem(at: markdownURL) }
            throw error
        }
    }

    nonisolated static func delete(_ summary: TranscriptSessionSummary) throws {
        let json = summary.url
        if FileManager.default.fileExists(atPath: json.path), load(json)?.id != summary.id {
            throw TranscriptDeletionError.recordChanged
        }
        try removeFiles(json: json, markdown: json.deletingPathExtension().appendingPathExtension("md"))
        TranscriptIndexStore.existingStore(for: json.deletingLastPathComponent())?.removeSession(id: summary.id)
    }

    private nonisolated static func removeFiles(json: URL, markdown: URL) throws {
        for file in [markdown, json] {
            do {
                try FileManager.default.removeItem(at: file)
            } catch CocoaError.fileNoSuchFile {
                continue
            }
        }
    }

    // MARK: Export formats

    fileprivate enum CachedFormatters {
        private final class State: @unchecked Sendable {
            let sessionTitle: DateFormatter
            let fileTimestamp: DateFormatter
            let dateTimeSeconds: DateFormatter
            let timeSeconds: DateFormatter

            init() {
                let posix = Locale(identifier: "en_US_POSIX")
                sessionTitle = DateFormatter()
                sessionTitle.locale = posix
                sessionTitle.dateFormat = "yyyy-MM-dd HH:mm"

                fileTimestamp = DateFormatter()
                fileTimestamp.locale = posix
                fileTimestamp.dateFormat = "yyyy-MM-dd_HH-mm-ss"

                dateTimeSeconds = DateFormatter()
                dateTimeSeconds.locale = posix
                dateTimeSeconds.dateFormat = "yyyy-MM-dd HH:mm:ss"

                timeSeconds = DateFormatter()
                timeSeconds.locale = posix
                timeSeconds.dateFormat = "HH:mm:ss"
            }
        }

        private static let state = OSAllocatedUnfairLock(initialState: State())

        nonisolated static func formatSessionTitle(_ date: Date) -> String {
            state.withLock { $0.sessionTitle.string(from: date) }
        }

        nonisolated static func formatFileTimestamp(_ date: Date) -> String {
            state.withLock { $0.fileTimestamp.string(from: date) }
        }

        nonisolated static func formatDateTimeSeconds(_ date: Date) -> String {
            state.withLock { $0.dateTimeSeconds.string(from: date) }
        }

        nonisolated static func formatTimeSeconds(_ date: Date) -> String {
            state.withLock { $0.timeSeconds.string(from: date) }
        }
    }

    nonisolated static func markdown(for s: TranscriptSession) -> String {
        let participants = s.participants
        let participantsByID = Dictionary(uniqueKeysWithValues: participants.map { ($0.id, $0) })
        var out = "# EchoLens 会话记录\n\n"
        out += "| 项目 | 内容 |\n|---|---|\n"
        if let title = s.customTitle { out += "| 标题 | \(markdownInline(title)) |\n" }
        out += "| 开始时间 | \(CachedFormatters.formatDateTimeSeconds(s.startedAt)) |\n"
        if let e = s.endedAt { out += "| 结束时间 | \(CachedFormatters.formatDateTimeSeconds(e)) |\n" }
        out += "| 翻译引擎 | \(markdownInline(s.engine)) |\n"
        out += "| 音频路由 | \(markdownInline(s.route)) |\n"
        for sp in participants {
            out += "| \(markdownInline(sp.name)) | \(sp.source.displayName) · \(sp.languageSummary) |\n"
        }
        out += "| 条目数 | \(s.entries.count) |\n\n---\n\n"
        if let interruptions = s.interruptions, !interruptions.isEmpty {
            let heading = interruptions.contains { $0.endTimestamp != nil } ? "采集与翻译状态" : "采集状态"
            out += "## \(heading)\n\n"
            for event in interruptions.sorted(by: { $0.timestamp < $1.timestamp }) {
                out += "- [\(interruptionTime(event))] \(event.source.displayName) · \(markdownInline(event.message))\n"
            }
            out += "\n"
        }
        let starred = s.entries.filter(\.starred).sorted(by: precedes)
        if !starred.isEmpty {
            out += "## ★ 重点摘录\n\n"
            for c in starred {
                let name = s.participant(for: c, using: participantsByID).name
                let gist = availableTranslation(c) ?? c.original
                out += "- [\(CachedFormatters.formatTimeSeconds(c.startedAt))] **\(markdownInline(name))**：\(markdownInline(gist))"
                if availableTranslation(c) != nil { out += "（原文：\(markdownInline(c.original))）" }
                if let note = c.starNote { out += " — \(markdownInline(note))" }
                out += "\n"
            }
            out += "\n## 对话记录\n\n"
        }
        for c in s.entries.sorted(by: precedes) {
            let name = s.participant(for: c, using: participantsByID).name
            let label = exportLabels(for: c)
            out += "**[\(CachedFormatters.formatTimeSeconds(c.startedAt))] \(markdownInline(name))**\(label)　`\(c.sourceLanguage.shortName)→\(c.targetLanguage.shortName)`\n\n"
            let translation = availableTranslation(c) ?? "（\(s.translationStatus(for: c)?.title ?? "未翻译")）"
            let lines = c.original.components(separatedBy: .newlines) + [""] + translation.components(separatedBy: .newlines)
            out += lines.map { "> \(markdownInline($0))" }.joined(separator: "\n") + "\n\n"
        }
        return out
    }

    private nonisolated static func markdownInline(_ text: String) -> String {
        var out = String()
        out.reserveCapacity(text.count + 8)
        for character in text {
            switch character {
            case "&": out.append("&amp;")
            case "<": out.append("&lt;")
            case ">": out.append("&gt;")
            case "\\", "`", "*", "_", "[", "]", "|", "~", "#":
                out.append("\\")
                out.append(character)
            default:
                if character.isNewline {
                    out.append(" ")
                } else {
                    out.append(character)
                }
            }
        }
        return out
    }

    nonisolated static func plainText(for s: TranscriptSession) -> String {
        let participants = s.participantsByID
        var rows = s.entries.sorted(by: precedes).map { c in
            let label = exportLabels(for: c)
            let header = "[\(CachedFormatters.formatTimeSeconds(c.startedAt))] \(s.participant(for: c, using: participants).name)\(label)：\(c.original)"
            if let translation = availableTranslation(c) { return "\(header)\n　　→ \(translation)" }
            if let status = s.translationStatus(for: c) { return "\(header)\n　　（\(status.title)）" }
            return header
        }
        if let interruptions = s.interruptions, !interruptions.isEmpty {
            let notes = interruptions.sorted(by: { $0.timestamp < $1.timestamp }).map { event in
                "[\(interruptionTime(event))] \(event.source.displayName) · \(event.message)"
            }
            rows.append((["会话状态"] + notes).joined(separator: "\n"))
        }
        return rows.joined(separator: "\n\n")
    }

    private nonisolated static func interruptionTime(_ event: TranscriptInterruption) -> String {
        let start = CachedFormatters.formatTimeSeconds(event.timestamp)
        guard let end = event.endTimestamp else { return start }
        return "\(start) 至 \(CachedFormatters.formatTimeSeconds(end))"
    }

    private nonisolated static func exportLabels(for caption: Caption) -> String {
        let supplement = caption.isOverlapSupplement ? " · \(supplementReviewLabel)" : ""
        let incomplete = caption.isRecognitionIncomplete ? " · \(Caption.recognitionIncompleteLabel)" : ""
        let star = caption.starred ? " · ★ 重点" : ""
        return supplement + incomplete + star
    }

    /// WebVTT subtitles; cue timing matches `srt(for:)`, speaker names use `<v>` voice spans.
    nonisolated static func vtt(for s: TranscriptSession) -> String {
        func ts(_ t: TimeInterval) -> String {
            let ms = Int((max(0, t) * 1000).rounded())
            return String(format: "%02d:%02d:%02d.%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
        }
        func escape(_ text: String) -> String {
            // "-->" inside cue text would be parsed as a timing line, so it is replaced before entity escaping.
            text.replacingOccurrences(of: "-->", with: "→")
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }
        var out = "WEBVTT\n\n"
        if let title = s.customTitle {
            out += "NOTE \(escape(title).replacingOccurrences(of: "\n", with: " "))\n\n"
        }
        let participants = s.participantsByID
        for (i, caption) in s.entries.sorted(by: precedes).enumerated() {
            let start = max(0, caption.startedAt.timeIntervalSince(s.startedAt))
            let speechEnd = (caption.speechUpdatedAt ?? caption.updatedAt).timeIntervalSince(s.startedAt)
            let end = max(start + 1.5, speechEnd)
            let speaker = escape(s.participant(for: caption, using: participants).name)
                .replacingOccurrences(of: "\n", with: " ")
            var lines: [String] = []
            if let translation = availableTranslation(caption) { lines.append(escape(subtitleLines(translation))) }
            lines.append(escape(subtitleLines(caption.original)))
            if availableTranslation(caption) == nil, let status = s.translationStatus(for: caption) {
                lines.append("（\(status.title)）")
            }
            out += "\(i + 1)\n\(ts(start)) --> \(ts(end))\n<v \(speaker)>\(lines.joined(separator: "\n"))\n\n"
        }
        return out
    }

    /// SRT subtitles; timestamps are relative to session start. Each cue shows translation over original.
    nonisolated static func srt(for s: TranscriptSession) -> String {
        func ts(_ t: TimeInterval) -> String {
            let ms = Int((max(0, t) * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
        }
        var out = ""
        let participants = s.participantsByID
        let entries = s.entries.sorted(by: precedes)
        for (i, caption) in entries.enumerated() {
            let start = max(0, caption.startedAt.timeIntervalSince(s.startedAt))
            let speechEnd = (caption.speechUpdatedAt ?? caption.updatedAt).timeIntervalSince(s.startedAt)
            let end = max(start + 1.5, speechEnd)
            let original = subtitleLines(caption.original)
            let speaker = subtitleLines(s.participant(for: caption, using: participants).name).replacingOccurrences(of: "\n", with: " ")
            let label = exportLabels(for: caption)
            let cue: String
            if let translation = availableTranslation(caption) {
                cue = "\(subtitleLines(translation))\n\(original)"
            } else if let status = s.translationStatus(for: caption) {
                cue = "\(original)\n（\(status.title)）"
            } else {
                cue = original
            }
            out += "\(i + 1)\n\(ts(start)) --> \(ts(end))\n\(speaker)\(label)：\(cue)\n\n"
        }
        return out
    }

    private nonisolated static func subtitleLines(_ text: String) -> String {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    fileprivate nonisolated static func availableTranslation(_ caption: Caption) -> String? {
        guard let translation = caption.translation?.trimmingCharacters(in: .whitespacesAndNewlines),
              !translation.isEmpty else { return nil }
        return translation
    }
}

private extension TranscriptJournal.Event {
    var isEnd: Bool {
        if case .end = self { return true }
        return false
    }
}
