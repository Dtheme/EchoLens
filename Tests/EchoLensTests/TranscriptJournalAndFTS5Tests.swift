import Foundation
import Testing
@testable import EchoLens

@MainActor
struct TranscriptJournalAndFTS5Tests {
    @Test func longUnicodeTitlesExportWithoutSplittingEmojiOrOverwritingCollisions() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let family = "👨‍👩‍👧‍👦"
        var session = TranscriptSession(id: UUID(), startedAt: start, speakers: [], engine: "Apple",
                                        route: "耳机", entries: [caption("字幕", at: start)])
        session.customTitle = String(repeating: family, count: 60)
        let name = BatchSessionExporter.fileName(for: session, format: .srt)
        #expect(name.utf8.count <= 255)
        #expect(name.hasSuffix(family + ".srt"))
        let first = try BatchSessionExporter.export([session], format: .srt, to: .folder(folder))
        let second = try BatchSessionExporter.export([session], format: .srt, to: .folder(folder))
        #expect(first.exportedFiles != second.exportedFiles)
        #expect(second.exportedFiles.first?.lastPathComponent.hasSuffix(" (2).srt") == true)
    }

    // MARK: - Journal replay

    @Test func replayRebuildsEverySessionChangeAndToleratesATruncatedTail() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let id = UUID()
        let first = caption("我们需要在周五前敲定预算。", at: start.addingTimeInterval(1))
        var second = caption("APAC launch moves to January.", at: start.addingTimeInterval(4), language: .english)
        second.translation = "亚太区上线改至一月。"
        let url = folder.appending(path: "live.jsonl")
        let writer = TranscriptJournal.Writer(url: url)
        try writer.append([
            .header(.init(id: id, startedAt: start, speakers: [], engine: "Apple", route: "耳机", usesAudioSourceLabels: true)),
            .upsert(caption: first, status: .pending),
            .upsert(caption: second),
            .speaker(captionID: first.id, detectedSpeaker: CaptionSpeaker(ordinal: 2)),
            .star(captionID: second.id, starred: true, note: "  上线日期  "),
            .translation(captionID: first.id, translation: "We must lock the budget by Friday.", engine: "apple",
                         updatedAt: start.addingTimeInterval(3), status: nil),
            .title(customTitle: "Q1 规划")
        ])
        writer.close()
        // A crash mid-write leaves half a JSON object without its newline.
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"v":2,"op":"star","captionID":"#.utf8))
        try handle.close()

        let session = try #require(TranscriptJournal.replay(url: url))
        #expect(session.id == id)
        #expect(session.customTitle == "Q1 规划")
        #expect(session.entries.map(\.id) == [first.id, second.id])
        #expect(session.entries[0].detectedSpeaker == CaptionSpeaker(ordinal: 2))
        #expect(session.entries[0].translation == "We must lock the budget by Friday.")
        #expect(session.translationStatus(for: session.entries[0]) == nil)
        #expect(session.entries[1].starred)
        #expect(session.entries[1].starNote == "上线日期")
        #expect(session.endedAt == nil)
    }

    @Test func replayRejectsAJournalWithoutAReadableHeader() throws {
        let data = Data("not json\n".utf8) + (try TranscriptJournal.encodeEventLine(.end(endedAt: .now)))
        #expect(TranscriptJournal.replay(data: data) == nil)
        #expect(TranscriptJournal.replay(data: Data()) == nil)
        let header = TranscriptJournal.Event.header(.init(id: UUID(), startedAt: .now, speakers: [],
                                                          engine: "Apple", route: "耳机"))
        let outOfOrder = try TranscriptJournal.encodeEventLine(.end(endedAt: .now))
            + TranscriptJournal.encodeEventLine(header)
        #expect(TranscriptJournal.replay(data: outOfOrder) == nil)
    }

    // MARK: - Live journaling, sealing and crash recovery

    @Test func endingASessionSealsTheJournalAndLeavesOnlyTheCanonicalArchive() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        let line = caption("延期一周", at: start.addingTimeInterval(2))
        log.record(line)
        #expect(log.setStarred(true, note: "关键结论", for: line.id))
        #expect(log.isStarred(line.id))
        _ = try await waitForFile(withExtension: "jsonl", in: folder)

        log.endSession()

        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(!names.contains { $0.hasSuffix(".jsonl") })
        #expect(names.filter { $0.hasSuffix(".json") }.count == 1)
        #expect(names.filter { $0.hasSuffix(".md") }.count == 1)
        let stored = try #require(TranscriptLog.listHistory(in: folder).first?.session)
        #expect(stored.entries.first?.starred == true)
        #expect(stored.entries.first?.starNote == "关键结论")
    }

    @Test func aJournalLeftByACrashIsRecoveredButALiveJournalIsNot() async throws {
        let folder = try makeFolder()
        let crashed = try makeFolder()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: crashed)
        }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        log.beginSession(speakers: [], engine: "DeepSeek", route: "外放", at: start)
        let line = caption("来週の火曜日までに最終見積もりを提出してください。", at: start.addingTimeInterval(1), language: .japanese)
        log.record(line)
        log.setStarred(true, for: line.id)
        let journal = try await waitForFile(withExtension: "jsonl", in: folder)
        try await waitUntil { (try? String(contentsOf: journal, encoding: .utf8))?.contains("\"star\"") == true }

        // The recording session's journal is protected while it is live.
        #expect(TranscriptLog.recoverUnsealedJournals(in: folder) == 0)
        #expect(FileManager.default.fileExists(atPath: journal.path))

        // A copy of the same journal in another folder stands in for one orphaned by a crash.
        let orphan = crashed.appending(path: journal.lastPathComponent)
        try FileManager.default.copyItem(at: journal, to: orphan)
        let recovered = try TranscriptLog.listHistory(in: crashed)
        #expect(recovered.count == 1)
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
        let session = try #require(recovered.first?.session)
        #expect(session.id == log.current?.id)
        #expect(session.endedAt != nil)
        #expect(session.entries.first?.starred == true)
        let markdown = try String(contentsOf: orphan.deletingPathExtension().appendingPathExtension("md"), encoding: .utf8)
        #expect(markdown.contains("## ★ 重点摘录"))

        log.endSession()
    }

    @Test func aSessionWhoseOnlyCaptionWasRemovedLeavesNoFilesBehind() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date()
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        let line = caption("稍后删除", at: start)
        log.record(line)
        _ = try await waitForFile(withExtension: "jsonl", in: folder)
        log.remove(id: line.id)
        log.endSession()
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func replayDoesNotRestoreTheLastRemovedCaptionWhenRecordingContinues() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date()
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        defer { log.endSession() }
        let removed = caption("已撤回", at: start)
        let kept = caption("保留", at: start.addingTimeInterval(1))
        log.record(removed, translationStatus: .pending)
        log.remove(id: removed.id)
        log.record(kept)
        let journal = try await waitForFile(withExtension: "jsonl", in: folder)
        try await waitUntil { TranscriptJournal.replay(url: journal)?.entries.last?.id == kept.id }
        let restored = try #require(TranscriptJournal.replay(url: journal))
        #expect(restored.entries.map(\.id) == [kept.id])
        #expect(restored.translationStatuses == nil)
    }

    // MARK: - Stars and exports

    @Test func archivedStarsRoundTripAndUnstarredEntriesKeepLegacyJSON() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        var line = caption("Lock the Q1 localization budget.", at: start.addingTimeInterval(1), language: .english)
        line.translation = "敲定 Q1 本地化预算。"
        log.record(line)
        log.endSession()
        let summary = try #require(TranscriptLog.listHistory(in: folder).first?.summary)
        #expect(!(try String(contentsOf: summary.url, encoding: .utf8)).contains("isStarred"))

        let starred = try log.editArchive(in: summary, change: .star(captionID: line.id, starred: true, note: "预算"))
        #expect(starred.entries.first?.starred == true)
        let markdownURL = summary.url.deletingPathExtension().appendingPathExtension("md")
        let markdown = try String(contentsOf: markdownURL, encoding: .utf8)
        #expect(markdown.contains("## ★ 重点摘录"))
        #expect(markdown.contains("敲定 Q1 本地化预算。"))
        #expect(markdown.contains("## 对话记录"))

        let unstarred = try log.editArchive(in: summary, change: .star(captionID: line.id, starred: false, note: "预算"))
        #expect(unstarred.entries.first?.starNote == nil)
        let json = try String(contentsOf: summary.url, encoding: .utf8)
        #expect(!json.contains("isStarred") && !json.contains("starNote"))
        #expect(!(try String(contentsOf: markdownURL, encoding: .utf8)).contains("重点摘录"))

        #expect(throws: TranscriptArchiveEditError.self) {
            _ = try log.editArchive(in: summary, change: .star(captionID: UUID(), starred: true, note: nil))
        }
    }

    @Test func webVTTExportIsWellFormedAndEscapesCueText() throws {
        let start = Date(timeIntervalSince1970: 1_000)
        var first = caption("Use <b> & --> carefully", at: start.addingTimeInterval(0.25), language: .english)
        first.translation = "小心使用标记"
        first.speechUpdatedAt = start.addingTimeInterval(3)
        var session = TranscriptSession(id: UUID(), startedAt: start, speakers: [], engine: "Apple", route: "耳机",
                                        entries: [first, caption("第二句", at: start.addingTimeInterval(5))])
        session.customTitle = "评审"
        let vtt = TranscriptLog.vtt(for: session)

        #expect(vtt.hasPrefix("WEBVTT\n\nNOTE 评审\n\n1\n00:00:00.250 --> 00:00:03.000\n<v Speaker>小心使用标记\n"))
        #expect(vtt.contains("Use &lt;b&gt; &amp; → carefully"))
        #expect(vtt.contains("2\n00:00:05.000 --> 00:00:06.500\n<v Speaker>第二句\n\n"))
        let cueBodies = vtt.components(separatedBy: "\n\n").dropFirst(2)
        #expect(cueBodies.allSatisfy { body in body.isEmpty || body.components(separatedBy: "-->").count <= 2 })
    }

    @Test func concurrentExportsNeverReplaceAnotherSessionsFile() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let sessions = (0..<8).map { index in
            TranscriptSession(id: UUID(), startedAt: start, speakers: [], engine: "Apple", route: "耳机",
                              entries: [caption("Meeting \(index)", at: start)])
        }
        try await withThrowingTaskGroup(of: URL.self) { group in
            for session in sessions {
                group.addTask {
                    let result = try BatchSessionExporter.export([session], format: .srt, to: .folder(folder))
                    return try #require(result.exportedFiles.first)
                }
            }
            var urls = Set<URL>()
            for try await url in group { urls.insert(url) }
            #expect(urls.count == sessions.count)
            let contents = try urls.map { try String(contentsOf: $0, encoding: .utf8) }
            #expect(Set(contents) == Set(sessions.map { TranscriptExportFormat.srt.render(session: $0) }))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == sessions.count)
    }

    @Test func batchExportWritesCollisionSafeFilesAndAValidZipArchive() throws {
        let output = try makeFolder()
        defer { try? FileManager.default.removeItem(at: output) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var titled = TranscriptSession(id: UUID(), startedAt: start, speakers: [], engine: "Apple", route: "耳机",
                                       entries: [caption("第一场", at: start)])
        titled.customTitle = "周会 / 预算: 评审"
        let plain = TranscriptSession(id: UUID(), startedAt: start.addingTimeInterval(3_600), speakers: [], engine: "Apple",
                                      route: "耳机", entries: [caption("第二场", at: start.addingTimeInterval(3_600))])
        let empty = TranscriptSession(id: UUID(), startedAt: start, speakers: [], engine: "Apple", route: "耳机", entries: [])

        let folder = output.appending(path: "Loose")
        let firstRun = try BatchSessionExporter.export([titled, plain, empty], format: .srt, to: .folder(folder))
        #expect(firstRun.exportedFiles.count == 2)
        #expect(firstRun.skippedCount == 1)
        #expect(firstRun.exportedFiles.allSatisfy { !$0.lastPathComponent.contains("/") && !$0.lastPathComponent.contains(":") })
        let secondRun = try BatchSessionExporter.export([titled], format: .srt, to: .folder(folder))
        #expect(secondRun.exportedFiles.first?.lastPathComponent.contains(" (2).srt") == true)
        #expect(throws: BatchSessionExporter.ExportError.nothingToExport) {
            try BatchSessionExporter.export([empty], format: .vtt, to: .folder(folder))
        }

        let archive = output.appending(path: "会话.zip")
        let unrelated = output.appending(path: ".会话.zip.partial")
        try Data("untouched".utf8).write(to: unrelated)
        try BatchSessionExporter.export([titled, plain], format: .markdown, to: .zip(archive))
        #expect(try String(contentsOf: unrelated, encoding: .utf8) == "untouched")
        let unpacked = output.appending(path: "Unpacked")
        let unzip = Process()
        unzip.executableURL = URL(filePath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", archive.path, unpacked.path]
        try unzip.run()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)
        let bundle = unpacked.appending(path: "会话")
        let files = try FileManager.default.contentsOfDirectory(atPath: bundle.path).sorted()
        #expect(files.count == 2)
        #expect(files.allSatisfy { $0.hasSuffix(".md") })
        let contents = try files.map { try String(contentsOf: bundle.appending(path: $0), encoding: .utf8) }
        #expect(contents.contains { $0.contains("第一场") } && contents.contains { $0.contains("第二场") })
    }

    // MARK: - FTS5 index

    @Test func dualTokenizerSearchFindsShortCJKTermsKanaHangulAndEnglishSubstrings() throws {
        let folder = try makeFolder()
        defer {
            TranscriptIndexStore.releaseShared(for: folder)
            try? FileManager.default.removeItem(at: folder)
        }
        let budget = try archive(in: folder, at: 0, [
            caption("我们需要讨论季度预算，预算要下周确定。", at: .init(timeIntervalSince1970: 1_800_000_001)),
            caption("排期可能延期。", at: .init(timeIntervalSince1970: 1_800_000_002))
        ])
        let japanese = try archive(in: folder, at: 600, [
            caption("来週の火曜日までに最終見積もりを提出してください。", at: .init(timeIntervalSince1970: 1_800_000_601),
                    language: .japanese)
        ])
        let korean = try archive(in: folder, at: 1_200, [
            caption("이번 분기 예산을 확정해야 합니다.", at: .init(timeIntervalSince1970: 1_800_001_201), language: .korean)
        ])
        let english = try archive(in: folder, at: 1_800, [
            caption("We need to lock the Q1 Localization budget before Friday.", at: .init(timeIntervalSince1970: 1_800_001_801),
                    language: .english)
        ])

        let store = TranscriptIndexStore.shared(for: folder)
        store.syncWithDirectory()
        #expect(store.indexedSessionCount() == 4)

        let budgetHits = store.search("预算")
        #expect(budgetHits.map(\.sessionID) == [budget])
        #expect(budgetHits.first?.matchCount == 2)
        #expect(budgetHits.first?.snippet.contains("预算") == true)
        #expect(budgetHits.first?.matchedTerm == "预算")
        #expect(store.search("延期").map(\.sessionID) == [budget])
        #expect(store.search("最終見積もり").map(\.sessionID) == [japanese])
        #expect(store.search("예산").map(\.sessionID) == [korean])
        #expect(store.search("localization").map(\.sessionID) == [english])
        #expect(store.search("LOCALIZATION budget").map(\.sessionID) == [english])
        #expect(store.search("预算 延期").map(\.sessionID) == [budget])
        #expect(store.search("预算 Friday").isEmpty)
        #expect(store.search("   ").isEmpty)
    }

    @Test func indexSyncHealsAfterFilesAreAddedEditedOrRemovedOutsideTheApp() throws {
        let folder = try makeFolder()
        defer {
            TranscriptIndexStore.releaseShared(for: folder)
            try? FileManager.default.removeItem(at: folder)
        }
        let kept = try archive(in: folder, at: 0, [caption("保留的会议", at: .init(timeIntervalSince1970: 1_800_000_001))])
        let removed = try archive(in: folder, at: 60, [caption("将被删除的合同", at: .init(timeIntervalSince1970: 1_800_000_061))])
        let store = TranscriptIndexStore.shared(for: folder)
        store.syncWithDirectory()
        #expect(store.search("合同").map(\.sessionID) == [removed])

        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for file in files where file.lastPathComponent.contains(removed.uuidString) {
            try FileManager.default.removeItem(at: file)
        }
        let added = UUID()
        let start = Date(timeIntervalSince1970: 1_800_000_500)
        let legacy = TranscriptSession(id: added, startedAt: start, endedAt: start.addingTimeInterval(30), speakers: [],
                                       engine: "Apple", route: "耳机", entries: [caption("手动拷入的纳期记录", at: start)])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(legacy).write(to: folder.appending(path: "copied-in.json"))

        store.syncWithDirectory()
        #expect(store.indexedSessionCount() == 2)
        #expect(store.search("合同").isEmpty)
        #expect(store.search("纳期").map(\.sessionID) == [added])
        #expect(store.search("保留").map(\.sessionID) == [kept])
    }

    @Test func replacingAnIndexedSessionResolvesBothFilenameAndIDConflicts() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TranscriptIndexStore(directory: folder)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var a = TranscriptSession(id: UUID(), startedAt: start, speakers: [], engine: "Apple", route: "耳机",
                                  entries: [caption("旧标题", at: start)])
        let b = TranscriptSession(id: UUID(), startedAt: start, speakers: [], engine: "Apple", route: "耳机",
                                  entries: [caption("待替换", at: start)])
        store.upsertSession(a, fileURL: folder.appending(path: "a.json"))
        store.upsertSession(b, fileURL: folder.appending(path: "b.json"))
        a.entries = [caption("新标题", at: start)]
        store.upsertSession(a, fileURL: folder.appending(path: "b.json"))
        #expect(store.indexedSessionCount() == 1)
        #expect(store.search("旧标题").isEmpty)
        #expect(store.search("待替换").isEmpty)
        #expect(store.search("新标题").map(\.sessionID) == [a.id])
    }

    @Test func liveSearchRefreshesAfterLateTranslationAndRemovalWithoutRequeryingTheArchive() async throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TranscriptIndexStore(directory: folder)
        let log = TranscriptLog(storageDirectory: folder)
        defer { log.endSession() }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        var line = caption("待确认", at: start)
        log.record(line)
        let id = try #require(log.current?.id)
        let archive = HistorySearchResults.search("approve", archive: [], store: store)
        let before = await archive.includingLive(log.current)
        #expect(!before.matchingIDs.contains(id))
        line.translation = "Please approve this"
        log.updateTranslation(for: line)
        let after = await archive.includingLive(log.current)
        #expect(after.matchingIDs == [id])
        #expect(after.hits[id]?.matchedEntryID == line.id)
        let date = EchoFormatters.dateTimeString(from: start)
        let mixed = HistorySearchResults(query: "\(date) approve")
        #expect(await mixed.includingLive(log.current).matchingIDs == [id])
        log.remove(id: line.id)
        let removed = await archive.includingLive(log.current)
        #expect(removed.matchingIDs.isEmpty && removed.hits[id] == nil)
        #expect(archive.hits.isEmpty)
    }

    @Test func historySearchCombinesDateAndNotesWithShortFragmentsWithoutAnIndexHit() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = TranscriptIndexStore(directory: folder)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var line = caption("Localization", at: start, language: .english)
        line.applyStar(true, note: "周会纪要")
        let saved = TranscriptSession(id: UUID(), startedAt: start, speakers: [], engine: "Apple",
                                      route: "耳机", entries: [line])
        let summary = TranscriptSessionSummary(id: saved.id, url: folder.appending(path: "saved.json"),
                                              startedAt: start, endedAt: start, entryCount: 1, preview: line.original)
        let record = HistoryRecord(session: saved, summary: summary)
        #expect(record.starredCount == 1)
        let date = EchoFormatters.dateTimeString(from: start)
        let result = HistorySearchResults.search("\(date) ZA 周会", archive: [record], store: store)
        #expect(result.matchingIDs == [saved.id])
        #expect(result.hits.isEmpty)
        let changed = HistorySearchResults.search("其他", archive: [record], store: store)
        #expect(changed.matchingIDs.isEmpty)
    }

    @Test func savingAndEditingKeepAnOpenIndexCurrentWithoutCreatingOneInUnindexedFolders() throws {
        let unindexed = try makeFolder()
        let indexed = try makeFolder()
        defer {
            TranscriptIndexStore.releaseShared(for: indexed)
            try? FileManager.default.removeItem(at: unindexed)
            try? FileManager.default.removeItem(at: indexed)
        }
        _ = try archive(in: unindexed, at: 0, [caption("没有索引", at: .init(timeIntervalSince1970: 1_800_000_001))])
        #expect(!FileManager.default.fileExists(atPath: unindexed.appending(path: "index.sqlite").path))

        let store = TranscriptIndexStore.shared(for: indexed)
        let log = TranscriptLog(storageDirectory: indexed)
        let id = try archive(in: indexed, at: 0, [caption("预算评审", at: .init(timeIntervalSince1970: 1_800_000_001))], log: log)
        #expect(store.search("评审").map(\.sessionID) == [id])

        let summary = try #require(TranscriptLog.listHistory(in: indexed).first?.summary)
        try log.deleteSession(summary)
        #expect(store.search("评审").isEmpty)
        #expect(store.indexedSessionCount() == 0)
    }

    @Test func inMemorySearchMatchesLiveSessionsTheSameWay() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let session = TranscriptSession(id: UUID(), startedAt: start, speakers: [], engine: "Apple", route: "耳机",
                                        entries: [caption("讨论季度预算", at: start), caption("预算延期", at: start.addingTimeInterval(1))])
        let hit = TranscriptIndexStore.inMemorySearchHit(for: session, query: "预算")
        #expect(hit?.sessionID == session.id)
        #expect(hit?.matchCount == 2)
        #expect(TranscriptIndexStore.inMemorySearchHit(for: session, query: "合同") == nil)
    }

    @Test func cjkTokensIncludeUnigramsAndBigramsForEveryEastAsianScript() {
        let tokens = Set(TranscriptIndexStore.cjkTokens(for: "季度预算 API 納期 예산").split(separator: " ").map(String.init))
        #expect(tokens.isSuperset(of: ["季", "预算", "度预", "納期", "예산", "api"]))
    }

    // MARK: - Helpers

    private func makeFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "EchoLensFTS-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func caption(_ text: String, at date: Date, language: SpeechLanguage = .chinese) -> Caption {
        Caption(id: UUID(), source: .system, speaker: "Speaker", original: text, translation: nil, translationEngine: nil,
                sourceLanguage: language, targetLanguage: language.isEnglish ? .chinese : .english,
                isFinal: true, startedAt: date, updatedAt: date)
    }

    /// Records captions through a real `TranscriptLog` session so files match production output.
    @discardableResult
    private func archive(in folder: URL, at offset: TimeInterval, _ captions: [Caption],
                         log: TranscriptLog? = nil) throws -> UUID {
        let log = log ?? TranscriptLog(storageDirectory: folder)
        let start = Date(timeIntervalSince1970: 1_800_000_000 + offset)
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        let id = try #require(log.current?.id)
        for caption in captions { log.record(caption) }
        log.endSession()
        return id
    }

    private func waitForFile(withExtension ext: String, in folder: URL) async throws -> URL {
        var found: URL?
        try await waitUntil {
            found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
                .first { $0.pathExtension == ext }
            return found != nil
        }
        return try #require(found)
    }

    private func waitUntil(timeout: Duration = .seconds(3), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("Timed out waiting for condition")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
