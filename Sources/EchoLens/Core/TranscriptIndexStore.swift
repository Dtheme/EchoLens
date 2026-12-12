import Foundation
import SQLite3
import os

private let sqliteTransientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Rich search match returned by `TranscriptIndexStore` for a session.
struct TranscriptSearchHit: Sendable, Equatable, Identifiable {
    let sessionID: UUID
    let matchedEntryID: UUID
    let matchCount: Int
    let snippet: String
    let matchedTerm: String

    var id: UUID { sessionID }
}

/// Thread-safe, zero-dependency SQLite3 + dual-tokenizer FTS5 (`trigram` + `unicode61` CJK unigram/bigram)
/// index stored at `<directory>/index.sqlite`.
final class TranscriptIndexStore: @unchecked Sendable {
    private final class WeakBox: @unchecked Sendable {
        weak var store: TranscriptIndexStore?
        init(_ store: TranscriptIndexStore) { self.store = store }
    }

    private struct RegistryState: @unchecked Sendable {
        var sharedByPath: [String: TranscriptIndexStore] = [:]
        var weakByPath: [String: WeakBox] = [:]
    }

    private static let registry = OSAllocatedUnfairLock(initialState: RegistryState())

    /// Returns a shared per-directory store instance, creating `<directory>/index.sqlite` if needed.
    nonisolated static func shared(for directory: URL) -> TranscriptIndexStore {
        let key = directory.standardizedFileURL.path
        return registry.withLock { state in
            if let existing = state.sharedByPath[key] {
                return existing
            }
            if let alive = state.weakByPath[key]?.store {
                state.sharedByPath[key] = alive
                return alive
            }
            let created = TranscriptIndexStore(directory: directory, registerWeak: false)
            state.sharedByPath[key] = created
            state.weakByPath[key] = WeakBox(created)
            return created
        }
    }

    /// Returns an index store only if one is already open for `directory` OR `<directory>/index.sqlite` already exists on disk.
    /// Avoids creating `index.sqlite` inside directories that have never enabled search indexing.
    nonisolated static func existingStore(for directory: URL) -> TranscriptIndexStore? {
        let key = directory.standardizedFileURL.path
        if let active = registry.withLock({ state -> TranscriptIndexStore? in
            if let shared = state.sharedByPath[key] { return shared }
            return state.weakByPath[key]?.store
        }) {
            return active
        }
        let dbFile = directory.appending(path: "index.sqlite")
        guard FileManager.default.fileExists(atPath: dbFile.path) else { return nil }
        return shared(for: directory)
    }

    /// Releases a cached store for `directory` (useful in isolated tests).
    nonisolated static func releaseShared(for directory: URL) {
        let key = directory.standardizedFileURL.path
        _ = registry.withLock { state in
            state.sharedByPath.removeValue(forKey: key)
        }
    }

    let directory: URL
    let databaseURL: URL

    private let queue: DispatchQueue
    private var db: OpaquePointer?

    nonisolated convenience init(directory: URL) {
        self.init(directory: directory, registerWeak: true)
    }

    private nonisolated init(directory: URL, registerWeak: Bool) {
        let standardized = directory.standardizedFileURL
        self.directory = standardized
        self.databaseURL = standardized.appending(path: "index.sqlite")
        self.queue = DispatchQueue(
            label: "EchoLens.TranscriptIndexStore.\(UUID().uuidString)",
            qos: .userInitiated
        )
        queue.sync {
            self.openAndInitialize()
        }
        if registerWeak {
            let key = standardized.path
            Self.registry.withLock { state in
                state.weakByPath[key] = WeakBox(self)
            }
        }
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    // MARK: - Directory Sync & Incremental Mutations

    /// Compares `.json` files in `targetDirectory` `(filename, mtime, file_size)` against `sessions`,
    /// indexing any new or modified `.json` archives and pruning rows for deleted files.
    nonisolated func syncWithDirectory(_ targetDirectory: URL? = nil, excluding activeFilenames: Set<String> = []) {
        let folder = (targetDirectory ?? directory).standardizedFileURL
        let fm = FileManager.default
        let resourceKeys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .contentModificationDateKey,
            .fileSizeKey
        ]

        let urls: [URL]
        do {
            urls = try fm.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: Array(resourceKeys),
                options: .skipsHiddenFiles
            )
        } catch CocoaError.fileReadNoSuchFile, CocoaError.fileNoSuchFile {
            queue.sync {
                guard db != nil else { return }
                execute("BEGIN IMMEDIATE TRANSACTION;")
                execute("DELETE FROM fts_trigram;")
                execute("DELETE FROM fts_cjk;")
                execute("DELETE FROM entries;")
                execute("DELETE FROM sessions;")
                execute("COMMIT;")
            }
            return
        } catch {
            return
        }

        struct DiskFileInfo {
            let url: URL
            let filename: String
            let mtime: Double
            let fileSize: Int64
        }

        var diskFiles: [String: DiskFileInfo] = [:]
        for url in urls where url.pathExtension.lowercased() == "json" {
            guard !Task.isCancelled else { return }
            let filename = url.lastPathComponent
            guard !activeFilenames.contains(filename) else { continue }
            guard let values = try? url.resourceValues(forKeys: resourceKeys),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true else {
                continue
            }
            let mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            let fileSize = Int64(values.fileSize ?? 0)
            diskFiles[filename] = DiskFileInfo(url: url, filename: filename, mtime: mtime, fileSize: fileSize)
        }

        let indexedFiles: [String: (id: String, mtime: Double, fileSize: Int64)] = queue.sync {
            openAndInitializeIfNeeded()
            return fetchIndexedFiles()
        }

        var filenamesToDelete: [String] = []
        for (indexedFilename, _) in indexedFiles {
            if diskFiles[indexedFilename] == nil && !activeFilenames.contains(indexedFilename) {
                filenamesToDelete.append(indexedFilename)
            }
        }

        var sessionsToUpsert: [(session: TranscriptSession, info: DiskFileInfo)] = []
        var corruptFilenamesToPrune: [String] = []

        for (filename, diskInfo) in diskFiles {
            guard !Task.isCancelled else { return }
            if let existing = indexedFiles[filename],
               abs(existing.mtime - diskInfo.mtime) < 0.000_001,
               existing.fileSize == diskInfo.fileSize {
                continue
            }
            if let loaded = TranscriptLog.load(diskInfo.url) {
                sessionsToUpsert.append((loaded, diskInfo))
            } else if indexedFiles[filename] != nil {
                corruptFilenamesToPrune.append(filename)
            }
        }

        guard !filenamesToDelete.isEmpty || !sessionsToUpsert.isEmpty || !corruptFilenamesToPrune.isEmpty else {
            return
        }

        queue.sync {
            openAndInitializeIfNeeded()
            guard db != nil else { return }
            execute("BEGIN IMMEDIATE TRANSACTION;")
            for filename in filenamesToDelete + corruptFilenamesToPrune {
                deleteMatchingSessionsLocked(filename: filename)
            }
            for item in sessionsToUpsert {
                upsertSessionLocked(
                    item.session,
                    filename: item.info.filename,
                    mtime: item.info.mtime,
                    fileSize: item.info.fileSize
                )
            }
            execute("COMMIT;")
        }
    }

    /// Indexes or updates a single `TranscriptSession` directly (e.g., on `endSession` or archive edit).
    nonisolated func upsertSession(_ session: TranscriptSession, fileURL: URL) {
        let filename = fileURL.lastPathComponent
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .fileSizeKey]
        let values = try? fileURL.resourceValues(forKeys: keys)
        let mtime = values?.contentModificationDate?.timeIntervalSince1970 ?? Date().timeIntervalSince1970
        let fileSize = Int64(values?.fileSize ?? 0)

        queue.sync {
            openAndInitializeIfNeeded()
            guard db != nil else { return }
            execute("BEGIN IMMEDIATE TRANSACTION;")
            upsertSessionLocked(session, filename: filename, mtime: mtime, fileSize: fileSize)
            execute("COMMIT;")
        }
    }

    /// Removes a session by ID from all relational and FTS5 tables.
    nonisolated func removeSession(id: UUID) {
        let idString = id.uuidString
        queue.sync {
            openAndInitializeIfNeeded()
            guard db != nil else { return }
            execute("BEGIN IMMEDIATE TRANSACTION;")
            deleteSessionByIDLocked(idString)
            execute("COMMIT;")
        }
    }

    /// Returns total number of indexed sessions (handy for diagnostics & tests).
    nonisolated func indexedSessionCount() -> Int {
        queue.sync {
            openAndInitializeIfNeeded()
            guard let stmt = prepare("SELECT COUNT(*) FROM sessions;") else { return 0 }
            defer { sqlite3_finalize(stmt) }
            return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
        }
    }

    // MARK: - Dual-Tokenizer FTS5 Search

    /// Searches indexed sessions across `fts_trigram` (for >= 3 character queries) and `fts_cjk`
    /// (for 1-2 character CJK/Kana/Hangul unigrams/bigrams and short word prefixes),
    /// returning rich contextual snippets ordered by recency/relevance.
    nonisolated func search(_ rawQuery: String, limit: Int = 200) -> [TranscriptSearchHit] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }
        let terms = trimmed
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return [] }

        return queue.sync {
            openAndInitializeIfNeeded()
            guard db != nil else { return [] }

            var candidateSessionIDs: Set<String>? = nil
            for term in terms {
                guard !Task.isCancelled else { return [] }
                let termMatches = queryCandidateSessionIDsLocked(for: term)
                if let current = candidateSessionIDs {
                    candidateSessionIDs = current.intersection(termMatches)
                } else {
                    candidateSessionIDs = termMatches
                }
                if candidateSessionIDs?.isEmpty == true {
                    return []
                }
            }

            guard let matchedIDs = candidateSessionIDs, !matchedIDs.isEmpty else { return [] }
            let orderedSessions = fetchSessionsLocked(ids: matchedIDs)

            var hits: [TranscriptSearchHit] = []
            hits.reserveCapacity(min(orderedSessions.count, limit))

            for sessionRow in orderedSessions {
                guard !Task.isCancelled else { return [] }
                guard let sessionUUID = UUID(uuidString: sessionRow.id) else { continue }
                let entryRows = fetchEntriesLocked(sessionID: sessionRow.id)
                if let hit = Self.buildHit(
                    sessionID: sessionUUID,
                    title: sessionRow.title,
                    participantsText: sessionRow.participantsText,
                    engine: sessionRow.engine,
                    route: sessionRow.route,
                    preview: sessionRow.preview,
                    entries: entryRows,
                    terms: terms
                ) {
                    hits.append(hit)
                    if hits.count >= limit { break }
                }
            }
            return hits
        }
    }

    /// Computes an equivalent `TranscriptSearchHit` for an in-memory session (live or pending-write).
    nonisolated static func inMemorySearchHit(
        for session: TranscriptSession,
        query rawQuery: String
    ) -> TranscriptSearchHit? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let terms = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        guard !terms.isEmpty else { return nil }

        let participantsByID = session.participantsByID
        let sortedEntries = session.entries.sorted { first, second in
            if first.startedAt != second.startedAt { return first.startedAt < second.startedAt }
            return !first.isOverlapSupplement && second.isOverlapSupplement
        }
        let rows = sortedEntries.enumerated().map { idx, entry in
            IndexedEntryRow(
                id: entry.id.uuidString,
                seq: idx,
                speaker: session.participant(for: entry, using: participantsByID).name,
                original: entry.original,
                translation: entry.translation ?? "",
                starNote: entry.starNote ?? ""
            )
        }
        let participantsText = session.participants.map(\.name).joined(separator: " ")
        let interruptionsText = session.interruptions?.map(\.message).joined(separator: " ") ?? ""
        let preview = session.entries.first.map { "\(session.participant(for: $0, using: participantsByID).name)：\($0.original)" }
            ?? interruptionsText
        let titleWithDate = [
            session.title,
            session.customTitle ?? "",
            interruptionsText
        ].joined(separator: " ")

        return buildHit(
            sessionID: session.id,
            title: titleWithDate,
            participantsText: participantsText,
            engine: session.engine,
            route: session.route,
            preview: preview,
            entries: rows,
            terms: terms
        )
    }

    // MARK: - CJK / Kana / Hangul Unigram + Adjacent Bigram Tokenizer

    /// Generates space-separated CJK/Kana/Hangul unigrams + adjacent bigrams + lowercased words
    /// for `fts_cjk` (`unicode61` tokenizer).
    /// Example: `"讨论季度预算"` -> `"讨 论 季 度 预 算 讨论 论季 季度 度预 预算"`
    nonisolated static func cjkTokens(for text: String) -> String {
        guard !text.isEmpty else { return "" }
        var tokens: [String] = []
        var cjkRun: [Unicode.Scalar] = []
        var wordRun = String.UnicodeScalarView()

        func flushCJKRun() {
            guard !cjkRun.isEmpty else { return }
            for scalar in cjkRun {
                tokens.append(String(scalar))
            }
            if cjkRun.count >= 2 {
                for i in 0..<(cjkRun.count - 1) {
                    var pair = String.UnicodeScalarView()
                    pair.append(cjkRun[i])
                    pair.append(cjkRun[i + 1])
                    tokens.append(String(pair))
                }
            }
            cjkRun.removeAll(keepingCapacity: true)
        }

        func flushWordRun() {
            guard !wordRun.isEmpty else { return }
            tokens.append(String(wordRun))
            wordRun.removeAll(keepingCapacity: true)
        }

        for scalar in text.lowercased().unicodeScalars {
            if isEastAsianUnspacedScalar(scalar) {
                flushWordRun()
                cjkRun.append(scalar)
            } else if CharacterSet.alphanumerics.contains(scalar) {
                flushCJKRun()
                wordRun.append(scalar)
            } else {
                flushCJKRun()
                flushWordRun()
            }
        }
        flushCJKRun()
        flushWordRun()
        return tokens.joined(separator: " ")
    }

    nonisolated static func isEastAsianUnspacedScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        switch v {
        case 0x4E00...0x9FFF,     // CJK Unified Ideographs
             0x3400...0x4DBF,     // CJK Unified Ideographs Extension A
             0x20000...0x323AF,   // CJK Unified Ideographs Extensions B–I
             0xF900...0xFAFF,     // CJK Compatibility Ideographs
             0x2F800...0x2FA1F,   // CJK Compatibility Supplement
             0x3040...0x309F,     // Hiragana
             0x30A0...0x30FF,     // Katakana
             0x31F0...0x31FF,     // Katakana Phonetic Extensions
             0xFF65...0xFF9F,     // Halfwidth Katakana
             0xAC00...0xD7AF,     // Hangul Syllables
             0x1100...0x11FF,     // Hangul Jamo
             0x3130...0x318F,     // Hangul Compatibility Jamo
             0x3100...0x312F:     // Bopomofo
            return true
        default:
            return false
        }
    }

    // MARK: - Private SQLite Implementation

    private struct IndexedSessionRow {
        let id: String
        let startedAt: Double
        let title: String
        let engine: String
        let route: String
        let participantsText: String
        let preview: String
    }

    private struct IndexedEntryRow {
        let id: String
        let seq: Int
        let speaker: String
        let original: String
        let translation: String
        let starNote: String
    }

    private nonisolated func openAndInitializeIfNeeded() {
        if db == nil {
            openAndInitialize()
        }
    }

    private nonisolated func openAndInitialize() {
        guard db == nil else { return }
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            if let handle { sqlite3_close_v2(handle) }
            return
        }
        self.db = handle
        sqlite3_busy_timeout(handle, 3000)

        execute("PRAGMA journal_mode=WAL;")
        execute("PRAGMA synchronous=NORMAL;")
        execute("PRAGMA temp_store=MEMORY;")

        execute("""
        CREATE TABLE IF NOT EXISTS sessions (
            id TEXT PRIMARY KEY,
            filename TEXT UNIQUE,
            started_at REAL,
            ended_at REAL,
            title TEXT,
            engine TEXT,
            route TEXT,
            participants_text TEXT,
            entry_count INTEGER,
            star_count INTEGER,
            preview TEXT,
            mtime REAL,
            file_size INTEGER
        );
        """)
        execute("CREATE INDEX IF NOT EXISTS idx_sessions_started_at ON sessions(started_at DESC);")
        execute("CREATE INDEX IF NOT EXISTS idx_sessions_star_count ON sessions(star_count);")

        execute("""
        CREATE TABLE IF NOT EXISTS entries (
            id TEXT PRIMARY KEY,
            session_id TEXT,
            seq INTEGER,
            started_at REAL,
            speaker TEXT,
            source_lang TEXT,
            target_lang TEXT,
            original TEXT,
            translation TEXT,
            is_starred INTEGER,
            star_note TEXT
        );
        """)
        execute("CREATE INDEX IF NOT EXISTS idx_entries_session_seq ON entries(session_id, seq);")
        execute("CREATE INDEX IF NOT EXISTS idx_entries_session_starred ON entries(session_id, is_starred);")

        execute("""
        CREATE VIRTUAL TABLE IF NOT EXISTS fts_trigram USING fts5(
            entry_id UNINDEXED,
            session_id UNINDEXED,
            body,
            tokenize='trigram case_sensitive 0'
        );
        """)

        execute("""
        CREATE VIRTUAL TABLE IF NOT EXISTS fts_cjk USING fts5(
            entry_id UNINDEXED,
            session_id UNINDEXED,
            tokens,
            tokenize='unicode61'
        );
        """)
    }

    private nonisolated func execute(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private nonisolated func prepare(_ sql: String) -> OpaquePointer? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            if let stmt { sqlite3_finalize(stmt) }
            return nil
        }
        return stmt
    }

    private nonisolated func bindText(_ stmt: OpaquePointer?, index: Int32, value: String) {
        value.withCString { cStr in
            _ = sqlite3_bind_text(stmt, index, cStr, -1, sqliteTransientDestructor)
        }
    }

    private nonisolated func columnString(_ stmt: OpaquePointer?, index: Int32) -> String {
        guard let cStr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: cStr)
    }

    private nonisolated func fetchIndexedFiles() -> [String: (id: String, mtime: Double, fileSize: Int64)] {
        guard let stmt = prepare("SELECT filename, id, mtime, file_size FROM sessions;") else { return [:] }
        defer { sqlite3_finalize(stmt) }
        var result: [String: (id: String, mtime: Double, fileSize: Int64)] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            let filename = columnString(stmt, index: 0)
            let id = columnString(stmt, index: 1)
            let mtime = sqlite3_column_double(stmt, 2)
            let size = sqlite3_column_int64(stmt, 3)
            if !filename.isEmpty {
                result[filename] = (id, mtime, size)
            }
        }
        return result
    }

    /// Both keys have indexes. Check them before touching the unindexed session_id
    /// columns in the FTS tables, especially when importing a folder for the first time.
    private nonisolated func deleteMatchingSessionsLocked(filename: String, sessionID: String? = nil) {
        guard let stmt = prepare("SELECT id FROM sessions WHERE filename = ?1 OR id = ?2;") else { return }
        bindText(stmt, index: 1, value: filename)
        if let sessionID { bindText(stmt, index: 2, value: sessionID) }
        var matches: [String] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            matches.append(columnString(stmt, index: 0))
        }
        sqlite3_finalize(stmt)
        for id in matches { deleteSessionByIDLocked(id) }
    }

    private nonisolated func deleteSessionByIDLocked(_ sessionID: String) {
        for table in ["fts_trigram", "fts_cjk", "entries"] {
            if let stmt = prepare("DELETE FROM \(table) WHERE session_id = ?1;") {
                bindText(stmt, index: 1, value: sessionID)
                _ = sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
        if let stmt = prepare("DELETE FROM sessions WHERE id = ?1;") {
            bindText(stmt, index: 1, value: sessionID)
            _ = sqlite3_step(stmt)
            sqlite3_finalize(stmt)
        }
    }

    private nonisolated func upsertSessionLocked(
        _ session: TranscriptSession,
        filename: String,
        mtime: Double,
        fileSize: Int64
    ) {
        let sessionID = session.id.uuidString
        deleteMatchingSessionsLocked(filename: filename, sessionID: sessionID)

        let participants = session.participants
        let participantsByID = Dictionary(uniqueKeysWithValues: participants.map { ($0.id, $0) })
        let participantsText = participants.map(\.name).joined(separator: " ")
        let sortedEntries = session.entries.sorted { first, second in
            if first.startedAt != second.startedAt { return first.startedAt < second.startedAt }
            return !first.isOverlapSupplement && second.isOverlapSupplement
        }
        let starCount = sortedEntries.reduce(0) { $0 + ($1.starred ? 1 : 0) }
        let preview = sortedEntries.first.map {
            "\(session.participant(for: $0, using: participantsByID).name)：\($0.original)"
        } ?? session.interruptions?.first?.message ?? ""

        if let insertSession = prepare("""
            INSERT INTO sessions (
                id, filename, started_at, ended_at, title, engine, route,
                participants_text, entry_count, star_count, preview, mtime, file_size
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13);
        """) {
            bindText(insertSession, index: 1, value: sessionID)
            bindText(insertSession, index: 2, value: filename)
            sqlite3_bind_double(insertSession, 3, session.startedAt.timeIntervalSince1970)
            if let ended = session.endedAtForDisplay {
                sqlite3_bind_double(insertSession, 4, ended.timeIntervalSince1970)
            } else {
                sqlite3_bind_null(insertSession, 4)
            }
            bindText(insertSession, index: 5, value: session.title)
            bindText(insertSession, index: 6, value: session.engine)
            bindText(insertSession, index: 7, value: session.route)
            bindText(insertSession, index: 8, value: participantsText)
            sqlite3_bind_int64(insertSession, 9, Int64(sortedEntries.count))
            sqlite3_bind_int64(insertSession, 10, Int64(starCount))
            bindText(insertSession, index: 11, value: preview)
            sqlite3_bind_double(insertSession, 12, mtime)
            sqlite3_bind_int64(insertSession, 13, fileSize)
            _ = sqlite3_step(insertSession)
            sqlite3_finalize(insertSession)
        }

        let insertEntry = prepare("""
            INSERT INTO entries (
                id, session_id, seq, started_at, speaker, source_lang, target_lang,
                original, translation, is_starred, star_note
            ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11);
        """)
        let insertTrigram = prepare("INSERT INTO fts_trigram (entry_id, session_id, body) VALUES (?1, ?2, ?3);")
        let insertCJK = prepare("INSERT INTO fts_cjk (entry_id, session_id, tokens) VALUES (?1, ?2, ?3);")
        defer {
            if let insertEntry { sqlite3_finalize(insertEntry) }
            if let insertTrigram { sqlite3_finalize(insertTrigram) }
            if let insertCJK { sqlite3_finalize(insertCJK) }
        }

        // Index session-level metadata row so searches by custom title, speaker names, engine, or interruptions also hit FTS5.
        let interruptionsText = session.interruptions?.map(\.message).joined(separator: "\n") ?? ""
        let metaBody = [
            session.title,
            session.customTitle ?? "",
            participantsText,
            session.engine,
            session.route,
            interruptionsText
        ].filter { !$0.isEmpty }.joined(separator: "\n")

        if !metaBody.isEmpty {
            let metaID = "meta:\(sessionID)"
            if let insertTrigram {
                sqlite3_reset(insertTrigram)
                bindText(insertTrigram, index: 1, value: metaID)
                bindText(insertTrigram, index: 2, value: sessionID)
                bindText(insertTrigram, index: 3, value: metaBody.lowercased())
                _ = sqlite3_step(insertTrigram)
            }
            if let insertCJK {
                let metaTokens = Self.cjkTokens(for: metaBody)
                if !metaTokens.isEmpty {
                    sqlite3_reset(insertCJK)
                    bindText(insertCJK, index: 1, value: metaID)
                    bindText(insertCJK, index: 2, value: sessionID)
                    bindText(insertCJK, index: 3, value: metaTokens)
                    _ = sqlite3_step(insertCJK)
                }
            }
        }

        for (seq, entry) in sortedEntries.enumerated() {
            let entryID = entry.id.uuidString
            let speakerName = session.participant(for: entry, using: participantsByID).name
            let translation = entry.translation ?? ""
            let starNote = entry.starNote ?? ""

            if let insertEntry {
                sqlite3_reset(insertEntry)
                bindText(insertEntry, index: 1, value: entryID)
                bindText(insertEntry, index: 2, value: sessionID)
                sqlite3_bind_int64(insertEntry, 3, Int64(seq))
                sqlite3_bind_double(insertEntry, 4, entry.startedAt.timeIntervalSince1970)
                bindText(insertEntry, index: 5, value: speakerName)
                bindText(insertEntry, index: 6, value: entry.sourceLanguage.rawValue)
                bindText(insertEntry, index: 7, value: entry.targetLanguage.rawValue)
                bindText(insertEntry, index: 8, value: entry.original)
                bindText(insertEntry, index: 9, value: translation)
                sqlite3_bind_int64(insertEntry, 10, entry.starred ? 1 : 0)
                bindText(insertEntry, index: 11, value: starNote)
                _ = sqlite3_step(insertEntry)
            }

            var bodyParts: [String] = [speakerName, entry.original]
            if !translation.isEmpty { bodyParts.append(translation) }
            if !starNote.isEmpty { bodyParts.append(starNote) }
            let combinedBody = bodyParts.joined(separator: "\n")

            if let insertTrigram {
                sqlite3_reset(insertTrigram)
                bindText(insertTrigram, index: 1, value: entryID)
                bindText(insertTrigram, index: 2, value: sessionID)
                bindText(insertTrigram, index: 3, value: combinedBody.lowercased())
                _ = sqlite3_step(insertTrigram)
            }

            if let insertCJK {
                let tokens = Self.cjkTokens(for: combinedBody)
                if !tokens.isEmpty {
                    sqlite3_reset(insertCJK)
                    bindText(insertCJK, index: 1, value: entryID)
                    bindText(insertCJK, index: 2, value: sessionID)
                    bindText(insertCJK, index: 3, value: tokens)
                    _ = sqlite3_step(insertCJK)
                }
            }
        }
    }

    private nonisolated func queryCandidateSessionIDsLocked(for term: String) -> Set<String> {
        let lower = term.lowercased()
        let scalars = Array(lower.unicodeScalars)
        guard !scalars.isEmpty else { return [] }

        if scalars.count >= 3 {
            let matchExpr = "\"\(Self.escapeFTSPhrase(lower))\""
            return runFTSSessionQueryLocked(
                sql: "SELECT DISTINCT session_id FROM fts_trigram WHERE fts_trigram MATCH ?1;",
                matchExpression: matchExpr
            )
        }

        // 1–2 character term: route to `fts_cjk` using East Asian unigrams/bigrams + word prefixes.
        let clauses = Self.shortTermFTSClauses(for: lower)
        if !clauses.isEmpty {
            let matchExpr = clauses.joined(separator: " AND ")
            return runFTSSessionQueryLocked(
                sql: "SELECT DISTINCT session_id FROM fts_cjk WHERE fts_cjk MATCH ?1;",
                matchExpression: matchExpr
            )
        }

        // Pure 1-2 character punctuation fallback.
        var fallbackIDs: Set<String> = []
        if let stmt = prepare("""
            SELECT DISTINCT session_id FROM entries
            WHERE instr(lower(original), ?1) > 0 OR instr(lower(translation), ?1) > 0;
        """) {
            bindText(stmt, index: 1, value: lower)
            while sqlite3_step(stmt) == SQLITE_ROW {
                fallbackIDs.insert(columnString(stmt, index: 0))
            }
            sqlite3_finalize(stmt)
        }
        return fallbackIDs
    }

    private nonisolated func runFTSSessionQueryLocked(sql: String, matchExpression: String) -> Set<String> {
        guard let stmt = prepare(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: matchExpression)
        var ids: Set<String> = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = columnString(stmt, index: 0)
            if !id.isEmpty { ids.insert(id) }
        }
        return ids
    }

    private nonisolated static func escapeFTSPhrase(_ phrase: String) -> String {
        phrase.replacingOccurrences(of: "\"", with: "\"\"")
    }

    private nonisolated static func shortTermFTSClauses(for lower: String) -> [String] {
        var clauses: [String] = []
        var cjkRun: [Unicode.Scalar] = []
        var wordRun = String.UnicodeScalarView()

        func flushCJK() {
            guard !cjkRun.isEmpty else { return }
            if cjkRun.count == 1 {
                clauses.append("\"\(escapeFTSPhrase(String(cjkRun[0])))\"")
            } else {
                for i in 0..<(cjkRun.count - 1) {
                    var pair = String.UnicodeScalarView()
                    pair.append(cjkRun[i])
                    pair.append(cjkRun[i + 1])
                    clauses.append("\"\(escapeFTSPhrase(String(pair)))\"")
                }
            }
            cjkRun.removeAll(keepingCapacity: true)
        }

        func flushWord() {
            guard !wordRun.isEmpty else { return }
            clauses.append("\"\(escapeFTSPhrase(String(wordRun)))\"*")
            wordRun.removeAll(keepingCapacity: true)
        }

        for scalar in lower.unicodeScalars {
            if isEastAsianUnspacedScalar(scalar) {
                flushWord()
                cjkRun.append(scalar)
            } else if CharacterSet.alphanumerics.contains(scalar) {
                flushCJK()
                wordRun.append(scalar)
            } else {
                flushCJK()
                flushWord()
            }
        }
        flushCJK()
        flushWord()
        return clauses
    }

    private nonisolated func fetchSessionsLocked(ids: Set<String>) -> [IndexedSessionRow] {
        guard !ids.isEmpty else { return [] }
        let placeholders = (1...ids.count).map { "?\($0)" }.joined(separator: ", ")
        let sql = """
            SELECT id, started_at, title, engine, route, participants_text, preview
            FROM sessions
            WHERE id IN (\(placeholders))
            ORDER BY started_at DESC;
        """
        guard let stmt = prepare(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        for (idx, id) in ids.enumerated() {
            bindText(stmt, index: Int32(idx + 1), value: id)
        }
        var rows: [IndexedSessionRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(IndexedSessionRow(
                id: columnString(stmt, index: 0),
                startedAt: sqlite3_column_double(stmt, 1),
                title: columnString(stmt, index: 2),
                engine: columnString(stmt, index: 3),
                route: columnString(stmt, index: 4),
                participantsText: columnString(stmt, index: 5),
                preview: columnString(stmt, index: 6)
            ))
        }
        return rows
    }

    private nonisolated func fetchEntriesLocked(sessionID: String) -> [IndexedEntryRow] {
        let sql = """
            SELECT id, seq, speaker, original, translation, star_note
            FROM entries
            WHERE session_id = ?1
            ORDER BY seq ASC;
        """
        guard let stmt = prepare(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, index: 1, value: sessionID)
        var rows: [IndexedEntryRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(IndexedEntryRow(
                id: columnString(stmt, index: 0),
                seq: Int(sqlite3_column_int64(stmt, 1)),
                speaker: columnString(stmt, index: 2),
                original: columnString(stmt, index: 3),
                translation: columnString(stmt, index: 4),
                starNote: columnString(stmt, index: 5)
            ))
        }
        return rows
    }

    // MARK: - Snippet & Match Verification

    private nonisolated static func buildHit(
        sessionID: UUID,
        title: String,
        participantsText: String,
        engine: String,
        route: String,
        preview: String,
        entries: [IndexedEntryRow],
        terms: [String]
    ) -> TranscriptSearchHit? {
        let metadataText = [title, participantsText, engine, route, preview]
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        // Verify every query term occurs in the session (entries or metadata).
        for term in terms {
            let existsInEntries = entries.contains { row in
                row.original.localizedCaseInsensitiveContains(term)
                    || row.translation.localizedCaseInsensitiveContains(term)
                    || row.starNote.localizedCaseInsensitiveContains(term)
                    || row.speaker.localizedCaseInsensitiveContains(term)
            }
            if !existsInEntries && !metadataText.localizedCaseInsensitiveContains(term) {
                return nil
            }
        }

        let primaryTerm = terms[0]
        var totalMatchCount = 0
        var firstMatchedEntryID: UUID?
        var firstSnippetSource: (text: String, speaker: String?, term: String)?

        for row in entries {
            guard !Task.isCancelled else { return nil }
            var rowMatches = 0
            for term in terms {
                let origCount = countOccurrences(of: term, in: row.original)
                let transCount = row.translation == row.original ? 0 : countOccurrences(of: term, in: row.translation)
                let noteCount = countOccurrences(of: term, in: row.starNote)
                rowMatches += origCount + transCount + noteCount
                if origCount == 0 && transCount == 0 && noteCount == 0
                    && row.speaker.localizedCaseInsensitiveContains(term) {
                    rowMatches += 1
                }
            }

            if rowMatches > 0 {
                totalMatchCount += rowMatches
                if firstMatchedEntryID == nil, let entryUUID = UUID(uuidString: row.id) {
                    firstMatchedEntryID = entryUUID
                    if let matchedTerm = terms.first(where: { row.translation.localizedCaseInsensitiveContains($0) }) {
                        firstSnippetSource = (row.translation, row.speaker, matchedTerm)
                    } else if let matchedTerm = terms.first(where: { row.original.localizedCaseInsensitiveContains($0) }) {
                        firstSnippetSource = (row.original, row.speaker, matchedTerm)
                    } else if let matchedTerm = terms.first(where: { row.starNote.localizedCaseInsensitiveContains($0) }) {
                        firstSnippetSource = (row.starNote, row.speaker, matchedTerm)
                    } else {
                        let fallbackText = !row.translation.isEmpty ? row.translation : row.original
                        firstSnippetSource = (fallbackText, row.speaker, primaryTerm)
                    }
                }
            }
        }

        if totalMatchCount == 0 {
            for term in terms {
                totalMatchCount += max(1, countOccurrences(of: term, in: metadataText))
            }
        }

        let resolvedEntryID = firstMatchedEntryID
            ?? entries.first.flatMap { UUID(uuidString: $0.id) }
            ?? sessionID

        let snippetResult: (snippet: String, matchedSubstring: String)
        if let source = firstSnippetSource {
            snippetResult = makeContextualSnippet(
                in: source.text,
                matching: source.term,
                speaker: source.speaker
            )
        } else {
            let metaDisplay = !title.isEmpty ? title : preview
            snippetResult = makeContextualSnippet(
                in: metaDisplay,
                matching: primaryTerm,
                speaker: nil
            )
        }

        return TranscriptSearchHit(
            sessionID: sessionID,
            matchedEntryID: resolvedEntryID,
            matchCount: max(1, totalMatchCount),
            snippet: snippetResult.snippet,
            matchedTerm: snippetResult.matchedSubstring
        )
    }

    private nonisolated static func countOccurrences(of needle: String, in haystack: String) -> Int {
        guard !needle.isEmpty, !haystack.isEmpty else { return 0 }
        var count = 0
        var searchRange = haystack.startIndex..<haystack.endIndex
        while let found = haystack.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange) {
            count += 1
            if found.upperBound >= haystack.endIndex { break }
            searchRange = found.upperBound..<haystack.endIndex
        }
        return count
    }

    private nonisolated static func makeContextualSnippet(
        in rawText: String,
        matching term: String,
        speaker: String?,
        contextRadius: Int = 26
    ) -> (snippet: String, matchedSubstring: String) {
        let collapsed = rawText
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !collapsed.isEmpty else {
            return ("", term)
        }

        let speakerPrefix: String = {
            guard let speaker, !speaker.isEmpty else { return "" }
            return "\(speaker)："
        }()

        guard let range = collapsed.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) else {
            let clipped = collapsed.count > 64 ? String(collapsed.prefix(64)) + "…" : collapsed
            return (speakerPrefix + clipped, term)
        }

        let matchedSubstring = String(collapsed[range])
        let startOffset = collapsed.distance(from: collapsed.startIndex, to: range.lowerBound)
        let endOffset = collapsed.distance(from: collapsed.startIndex, to: range.upperBound)

        let windowStart = collapsed.index(collapsed.startIndex, offsetBy: max(0, startOffset - contextRadius))
        let windowEnd = collapsed.index(collapsed.startIndex, offsetBy: min(collapsed.count, endOffset + contextRadius))

        let leadingEllipsis = windowStart > collapsed.startIndex ? "…" : ""
        let trailingEllipsis = windowEnd < collapsed.endIndex ? "…" : ""
        let excerpt = String(collapsed[windowStart..<windowEnd])

        return ("\(speakerPrefix)\(leadingEllipsis)\(excerpt)\(trailingEllipsis)", matchedSubstring)
    }
}
