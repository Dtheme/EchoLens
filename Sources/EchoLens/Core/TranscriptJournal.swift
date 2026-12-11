import Foundation
import os

/// Append-only v2 newline-delimited JSON write-ahead log (`.jsonl`) for live transcript sessions,
/// with deterministic crash-recovery replay and compaction into canonical `.json` + `.md` archives.
enum TranscriptJournal {
    static let schemaVersion = 2

    struct HeaderPayload: Codable, Equatable, Sendable {
        let id: UUID
        let startedAt: Date
        var speakers: [SpeakerInfo]
        var engine: String
        var route: String
        var usesAudioSourceLabels: Bool?
    }

    enum Event: Sendable {
        case header(HeaderPayload)
        case upsert(caption: Caption, status: TranscriptTranslationStatus? = nil)
        case translation(
            captionID: UUID,
            translation: String?,
            engine: String?,
            updatedAt: Date,
            status: TranscriptTranslationStatus?
        )
        case speaker(captionID: UUID, detectedSpeaker: CaptionSpeaker?)
        case star(captionID: UUID, starred: Bool, note: String?)
        case interruption(TranscriptInterruption)
        case title(customTitle: String?)
        case speakerEdits(TranscriptSpeakerEdits?)
        case removeCaption(captionID: UUID)
        case end(endedAt: Date)
    }

    // MARK: - Wire Codable Representation

    private enum OperationKind: String, Codable, Sendable {
        case header
        case upsert
        case translation
        case speaker
        case star
        case interruption
        case title
        case speakerEdits
        case removeCaption
        case end
    }

    private struct WireEnvelope: Codable, Sendable {
        var v: Int = TranscriptJournal.schemaVersion
        var op: OperationKind

        // header
        var id: UUID? = nil
        var startedAt: Date? = nil
        var speakers: [SpeakerInfo]? = nil
        var engine: String? = nil
        var route: String? = nil
        var usesAudioSourceLabels: Bool? = nil

        // upsert
        var caption: Caption? = nil

        // translation / speaker / star / removeCaption
        var captionID: UUID? = nil
        var translation: String? = nil
        var updatedAt: Date? = nil
        var status: TranscriptTranslationStatus? = nil
        var detectedSpeaker: CaptionSpeaker? = nil
        var starred: Bool? = nil
        var note: String? = nil

        // interruption
        var interruption: TranscriptInterruption? = nil

        // title / speakerEdits / end
        var customTitle: String? = nil
        var speakerEdits: TranscriptSpeakerEdits? = nil
        var endedAt: Date? = nil

        init(event: Event) {
            switch event {
            case .header(let header):
                self.op = .header
                self.id = header.id
                self.startedAt = header.startedAt
                self.speakers = header.speakers
                self.engine = header.engine
                self.route = header.route
                self.usesAudioSourceLabels = header.usesAudioSourceLabels
            case .upsert(let caption, let status):
                self.op = .upsert
                self.caption = caption
                self.status = status
            case .translation(let captionID, let translation, let engine, let updatedAt, let status):
                self.op = .translation
                self.captionID = captionID
                self.translation = translation
                self.engine = engine
                self.updatedAt = updatedAt
                self.status = status
            case .speaker(let captionID, let detectedSpeaker):
                self.op = .speaker
                self.captionID = captionID
                self.detectedSpeaker = detectedSpeaker
            case .star(let captionID, let starred, let note):
                self.op = .star
                self.captionID = captionID
                self.starred = starred
                self.note = note
            case .interruption(let interruption):
                self.op = .interruption
                self.interruption = interruption
            case .title(let customTitle):
                self.op = .title
                self.customTitle = customTitle
            case .speakerEdits(let edits):
                self.op = .speakerEdits
                self.speakerEdits = edits
            case .removeCaption(let captionID):
                self.op = .removeCaption
                self.captionID = captionID
            case .end(let endedAt):
                self.op = .end
                self.endedAt = endedAt
            }
        }

        func toEvent() -> Event? {
            switch op {
            case .header:
                guard let id, let startedAt, let speakers, let engine, let route else { return nil }
                return .header(HeaderPayload(
                    id: id,
                    startedAt: startedAt,
                    speakers: speakers,
                    engine: engine,
                    route: route,
                    usesAudioSourceLabels: usesAudioSourceLabels
                ))
            case .upsert:
                guard let caption else { return nil }
                return .upsert(caption: caption, status: status)
            case .translation:
                guard let captionID, let updatedAt else { return nil }
                return .translation(
                    captionID: captionID,
                    translation: translation,
                    engine: engine,
                    updatedAt: updatedAt,
                    status: status
                )
            case .speaker:
                guard let captionID else { return nil }
                return .speaker(captionID: captionID, detectedSpeaker: detectedSpeaker)
            case .star:
                guard let captionID, let starred else { return nil }
                return .star(captionID: captionID, starred: starred, note: note)
            case .interruption:
                guard let interruption else { return nil }
                return .interruption(interruption)
            case .title:
                return .title(customTitle: customTitle)
            case .speakerEdits:
                return .speakerEdits(speakerEdits)
            case .removeCaption:
                guard let captionID else { return nil }
                return .removeCaption(captionID: captionID)
            case .end:
                guard let endedAt else { return nil }
                return .end(endedAt: endedAt)
            }
        }
    }

    // MARK: - Active Live Journal Protection

    private struct ActiveRegistry: Sendable {
        var urls: Set<String> = []
        var sessionIDsByDirectory: [String: Set<UUID>] = [:]
    }

    private static let activeRegistry = OSAllocatedUnfairLock(initialState: ActiveRegistry())

    nonisolated static func registerActive(sessionID: UUID, journalURL: URL) {
        let stdPath = journalURL.standardizedFileURL.path
        let dirPath = journalURL.deletingLastPathComponent().standardizedFileURL.path
        activeRegistry.withLock { reg in
            reg.urls.insert(stdPath)
            reg.sessionIDsByDirectory[dirPath, default: []].insert(sessionID)
        }
    }

    nonisolated static func unregisterActive(sessionID: UUID, journalURL: URL) {
        let stdPath = journalURL.standardizedFileURL.path
        let dirPath = journalURL.deletingLastPathComponent().standardizedFileURL.path
        activeRegistry.withLock { reg in
            reg.urls.remove(stdPath)
            reg.sessionIDsByDirectory[dirPath]?.remove(sessionID)
            if reg.sessionIDsByDirectory[dirPath]?.isEmpty == true {
                reg.sessionIDsByDirectory.removeValue(forKey: dirPath)
            }
        }
    }

    nonisolated static func isActive(journalURL: URL) -> Bool {
        let stdPath = journalURL.standardizedFileURL.path
        return activeRegistry.withLock { $0.urls.contains(stdPath) }
    }

    nonisolated static func activeSessionIDs(in directory: URL) -> Set<UUID> {
        let dirPath = directory.standardizedFileURL.path
        return activeRegistry.withLock { $0.sessionIDsByDirectory[dirPath] ?? [] }
    }

    // MARK: - Date Formatting & Coders

    private static let iso8601WithFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let iso8601Standard = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    nonisolated static func makeLineEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        enc.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(iso8601WithFractional.format(date))
        }
        return enc
    }

    nonisolated static func makeLineDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .custom { decoder in
            let value = try decoder.singleValueContainer().decode(String.self)
            if let parsed = try? iso8601WithFractional.parse(value) {
                return parsed
            }
            return try iso8601Standard.parse(value)
        }
        return dec
    }

    nonisolated static func encodeEventLine(_ event: Event, using encoder: JSONEncoder? = nil) throws -> Data {
        let enc = encoder ?? makeLineEncoder()
        var data = try enc.encode(WireEnvelope(event: event))
        data.append(0x0A) // '\n'
        return data
    }

    // MARK: - Append-Only FileHandle Writer

    /// Serial append writer owned by `TranscriptLog`'s `writeQueue` (or direct unit test caller).
    final class Writer: @unchecked Sendable {
        let url: URL
        private var handle: FileHandle?
        private let encoder = TranscriptJournal.makeLineEncoder()
        private(set) var hasWrittenHeader = false

        nonisolated init(url: URL) {
            self.url = url
        }

        deinit {
            try? handle?.close()
        }

        nonisolated func append(_ event: Event) throws {
            try append([event])
        }

        nonisolated func append(_ events: [Event]) throws {
            guard !events.isEmpty else { return }
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )

            var buffer = Data()
            buffer.reserveCapacity(events.count * 320)
            var wroteHeaderInBatch = false
            for event in events {
                let line = try TranscriptJournal.encodeEventLine(event, using: encoder)
                buffer.append(line)
                if case .header = event { wroteHeaderInBatch = true }
            }

            let fh = try openHandleIfNeeded()
            try fh.write(contentsOf: buffer)
            if wroteHeaderInBatch {
                hasWrittenHeader = true
            }
        }

        nonisolated func close() {
            try? handle?.close()
            handle = nil
        }

        nonisolated func discard() throws {
            close()
            hasWrittenHeader = false
            do {
                try FileManager.default.removeItem(at: url)
            } catch CocoaError.fileNoSuchFile {
                // Already absent.
            }
        }

        private nonisolated func openHandleIfNeeded() throws -> FileHandle {
            if let handle { return handle }
            if !FileManager.default.fileExists(atPath: url.path) {
                let created = FileManager.default.createFile(
                    atPath: url.path,
                    contents: nil,
                    attributes: [.posixPermissions: 0o600]
                )
                if !created {
                    // Trigger standard CocoaError diagnostics (e.g., parent path is a regular file).
                    try Data().write(to: url, options: .atomic)
                }
            }
            let opened = try FileHandle(forWritingTo: url)
            try opened.seekToEnd()
            self.handle = opened
            return opened
        }
    }

    // MARK: - Deterministic Crash-Recovery Replay

    /// Reconstructs a `TranscriptSession` from an append-only `.jsonl` file.
    /// Tolerates a truncated/incomplete final line caused by power loss or mid-write crash.
    nonisolated static func replay(url: URL) -> TranscriptSession? {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return nil }
        return replay(data: data)
    }

    nonisolated static func replay(data: Data) -> TranscriptSession? {
        guard !data.isEmpty else { return nil }
        let decoder = makeLineDecoder()

        // Extract non-empty line ranges split by '\n' (0x0A).
        var lineRanges: [Range<Data.Index>] = []
        var lineStart = data.startIndex
        var idx = data.startIndex
        while idx < data.endIndex {
            if data[idx] == 0x0A {
                if let trimmed = trimLineRange(data, range: lineStart..<idx) {
                    lineRanges.append(trimmed)
                }
                lineStart = data.index(after: idx)
            }
            idx = data.index(after: idx)
        }
        if lineStart < data.endIndex, let trimmed = trimLineRange(data, range: lineStart..<data.endIndex) {
            lineRanges.append(trimmed)
        }

        guard !lineRanges.isEmpty else { return nil }

        var session: TranscriptSession?
        var entryIndexByID: [UUID: Int] = [:]

        for (lineIndex, range) in lineRanges.enumerated() {
            let slice = Data(data[range])
            guard let envelope = try? decoder.decode(WireEnvelope.self, from: slice),
                  let event = envelope.toEvent() else {
                if lineIndex == 0 || session == nil {
                    // Corrupt or missing header line.
                    return nil
                }
                // Tolerate truncated trailing record (or stop at crash boundary to preserve causal order).
                break
            }

            switch event {
            case .header(let header):
                if session == nil {
                    session = TranscriptSession(
                        id: header.id,
                        startedAt: header.startedAt,
                        endedAt: nil,
                        speakers: header.speakers,
                        engine: header.engine,
                        route: header.route,
                        entries: [],
                        usesAudioSourceLabels: header.usesAudioSourceLabels
                    )
                } else if session?.id == header.id {
                    session?.speakers = header.speakers
                    session?.engine = header.engine
                    session?.route = header.route
                    session?.usesAudioSourceLabels = header.usesAudioSourceLabels
                }

            case .upsert(let caption, let desiredStatus):
                guard var current = session,
                      caption.startedAt >= current.startedAt,
                      caption.isFinal,
                      !caption.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    continue
                }
                if let existingIdx = entryIndexByID[caption.id] {
                    guard current.entries[existingIdx].isOverlapSupplement == caption.isOverlapSupplement else {
                        continue
                    }
                    var updated = caption
                    if updated.detectedSpeaker == nil {
                        updated.detectedSpeaker = current.entries[existingIdx].detectedSpeaker
                    }
                    if updated.isStarred == nil {
                        updated.isStarred = current.entries[existingIdx].isStarred
                        updated.starNote = current.entries[existingIdx].starNote
                    }
                    current.entries[existingIdx] = updated
                } else {
                    entryIndexByID[caption.id] = current.entries.count
                    current.entries.append(caption)
                }

                let previousStatus = current.translationStatuses?[caption.id.uuidString]
                if let targetStatus = desiredStatus ?? previousStatus {
                    let translated = hasNonEmptyTranslation(caption)
                        || caption.sourceLanguage.matchesTranslationLanguage(caption.targetLanguage)
                    setTranslationStatus(translated ? nil : targetStatus, for: caption.id, in: &current)
                }
                session = current

            case .translation(let captionID, let translation, let engine, let updatedAt, let status):
                guard var current = session, let existingIdx = entryIndexByID[captionID] else { continue }
                let trimmed = translation?.trimmingCharacters(in: .whitespacesAndNewlines)
                let normalizedTranslation = (trimmed?.isEmpty == false) ? translation : nil
                current.entries[existingIdx].translation = normalizedTranslation
                current.entries[existingIdx].translationEngine = normalizedTranslation == nil ? nil : engine
                current.entries[existingIdx].updatedAt = updatedAt
                let entry = current.entries[existingIdx]
                let requiresTranslation = !entry.sourceLanguage.matchesTranslationLanguage(entry.targetLanguage)
                let effectiveStatus = (requiresTranslation && !hasNonEmptyTranslation(entry)) ? status : nil
                setTranslationStatus(effectiveStatus, for: captionID, in: &current)
                session = current

            case .speaker(let captionID, let detectedSpeaker):
                guard var current = session, let existingIdx = entryIndexByID[captionID] else { continue }
                current.entries[existingIdx].detectedSpeaker = detectedSpeaker
                session = current

            case .star(let captionID, let starred, let note):
                guard var current = session, let existingIdx = entryIndexByID[captionID] else { continue }
                current.entries[existingIdx].isStarred = starred ? true : nil
                let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
                current.entries[existingIdx].starNote = (starred && trimmedNote?.isEmpty == false) ? trimmedNote : nil
                session = current

            case .interruption(let interruption):
                guard var current = session else { continue }
                if current.interruptions == nil { current.interruptions = [] }
                if let existingIdx = current.interruptions?.firstIndex(where: { $0.id == interruption.id }) {
                    current.interruptions?[existingIdx] = interruption
                } else {
                    current.interruptions?.append(interruption)
                }
                session = current

            case .title(let customTitle):
                guard var current = session else { continue }
                let trimmed = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
                current.customTitle = (trimmed?.isEmpty == false) ? trimmed : nil
                session = current

            case .speakerEdits(let edits):
                guard var current = session else { continue }
                current.speakerEdits = edits
                session = current

            case .removeCaption(let captionID):
                guard var current = session, let removedIdx = entryIndexByID.removeValue(forKey: captionID) else {
                    continue
                }
                current.entries.remove(at: removedIdx)
                for offset in removedIdx..<current.entries.count {
                    entryIndexByID[current.entries[offset].id] = offset
                }
                setTranslationStatus(nil, for: captionID, in: &current)
                session = current

            case .end(let endedAt):
                guard var current = session else { continue }
                current.endedAt = max(endedAt, current.startedAt)
                current.translationStatuses = current.translationStatuses?.mapValues {
                    $0 == .pending ? .unavailable : $0
                }
                if current.translationStatuses?.isEmpty == true {
                    current.translationStatuses = nil
                }
                session = current
            }
        }

        guard var result = session else { return nil }
        result.entries.sort { first, second in
            if first.startedAt != second.startedAt { return first.startedAt < second.startedAt }
            return !first.isOverlapSupplement && second.isOverlapSupplement
        }
        return result
    }

    private nonisolated static func trimLineRange(_ data: Data, range: Range<Data.Index>) -> Range<Data.Index>? {
        var lower = range.lowerBound
        var upper = range.upperBound
        while lower < upper {
            let b = data[lower]
            if b == 0x20 || b == 0x09 || b == 0x0D || b == 0x00 {
                lower = data.index(after: lower)
            } else {
                break
            }
        }
        while upper > lower {
            let prev = data.index(before: upper)
            let b = data[prev]
            if b == 0x20 || b == 0x09 || b == 0x0D || b == 0x00 {
                upper = prev
            } else {
                break
            }
        }
        return lower < upper ? (lower..<upper) : nil
    }

    private nonisolated static func hasNonEmptyTranslation(_ caption: Caption) -> Bool {
        guard let text = caption.translation?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !text.isEmpty
    }

    private nonisolated static func setTranslationStatus(
        _ status: TranscriptTranslationStatus?,
        for id: UUID,
        in session: inout TranscriptSession
    ) {
        let key = id.uuidString
        if let status {
            if session.translationStatuses == nil { session.translationStatuses = [:] }
            session.translationStatuses?[key] = status
        } else {
            session.translationStatuses?.removeValue(forKey: key)
            if session.translationStatuses?.isEmpty == true {
                session.translationStatuses = nil
            }
        }
    }
}
