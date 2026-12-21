import Foundation
import Testing
@testable import EchoLens

@MainActor
struct TranscriptTests {
    @Test func successiveSessionsKeepSeparateFilesAndTranslations() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let now = Date(timeIntervalSince1970: 1_800_000_000.125)

        for text in ["第一段", "第二段"] {
            log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: now)
            var caption = example(original: text, at: now)
            log.record(caption)
            caption.translation = "Translation"
            log.record(caption)
            log.endSession()
        }

        let sessions = try TranscriptLog.listHistory(in: folder).map(\.session)
        #expect(sessions.count == 2)
        #expect(Set(sessions.flatMap(\.entries).map(\.original)) == ["第一段", "第二段"])
        #expect(sessions.allSatisfy { $0.startedAt == now && $0.entries.first?.translation == "Translation" })
    }

    @Test func subtitleExportKeepsSpeechTimingAndValidCueLines() {
        let now = Date(timeIntervalSince1970: 1000)
        var first = example(original: "First\n\nline", at: now.addingTimeInterval(0.125))
        first.translation = "第一段\n\n字幕"
        first.speechUpdatedAt = now.addingTimeInterval(2.5)
        first.updatedAt = now.addingTimeInterval(15)
        let second = example(original: "Second", at: now.addingTimeInterval(4))
        let session = TranscriptSession(id: UUID(), startedAt: now, speakers: [], engine: "Apple",
                                        route: "耳机", entries: [second, first])
        let srt = TranscriptLog.srt(for: session)

        #expect(srt.hasPrefix("1\n00:00:00,125 --> 00:00:02,500\nSpeaker：第一段\n字幕\nFirst\nline\n\n"))
        #expect(srt.hasSuffix("2\n00:00:04,000 --> 00:00:05,500\nSpeaker：Second\n\n"))
    }

    @Test func legacyTranscriptsStillLoadAndDelete() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let now = Date(timeIntervalSince1970: 1000)
        let session = TranscriptSession(id: UUID(), startedAt: now, speakers: [], engine: "Apple",
                                        route: "耳机", entries: [example(original: "旧记录", at: now)])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let file = folder.appending(path: "legacy.json")
        try encoder.encode(session).write(to: file)
        let summary = try #require(TranscriptLog.listHistory(in: folder).first?.summary)
        let restored = try #require(TranscriptLog.load(file))

        #expect(restored.entries.first?.original == "旧记录")
        #expect(restored.entries.first?.speechUpdatedAt == nil)
        #expect(restored.entries.first?.recordedOriginal == nil)
        #expect(restored.entries.first?.translationNeedsRefresh == false)
        try TranscriptLog.delete(summary)
        try TranscriptLog.delete(summary)
        #expect(try TranscriptLog.listHistory(in: folder).isEmpty)
    }

    @Test func lateTranslationDoesNotWriteToNewSession() {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let now = Date()
        var caption = example(original: "之前的会话内容", at: now)
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: now)
        log.record(caption)
        log.endSession()
        log.beginSession(speakers: [], engine: "Apple", route: "耳机")
        caption.translation = "Translation"
        log.updateTranslation(for: caption)
        #expect(log.current?.entries.isEmpty == true)
    }

    @Test func savingStartsAtOptInAndKeepsCaptionsInSpeechOrder() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date().addingTimeInterval(-10)
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)

        let first = example(original: "First", at: start.addingTimeInterval(1))
        var second = example(original: "Second", at: start.addingTimeInterval(2))
        log.record(second)
        log.record(example(original: "Before opt-in", at: start.addingTimeInterval(-1)))
        log.record(first)
        second.translation = "第二句"
        log.updateTranslation(for: second)
        #expect(log.current?.entries.map(\.original) == ["First", "Second"])
        log.endSession()

        let saved = try #require(TranscriptLog.listHistory(in: folder).first?.session)
        #expect(saved.entries.map(\.original) == ["First", "Second"])
        #expect(saved.entries.last?.translation == "第二句")
        #expect(TranscriptLog.plainText(for: saved).components(separatedBy: "\n\n").first?.hasSuffix("Speaker：First") == true)
    }

    @Test func removingTheLastCaptionClearsItsJSONAndMarkdownCopies() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date()
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        let caption = example(original: "撤回的字幕", at: start)
        log.record(caption)
        log.remove(id: caption.id)
        log.endSession()

        #expect(log.persistenceError == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func interruptedSessionsAndCorruptFilesAreReportableTogether() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date(timeIntervalSince1970: 1000)
        var caption = example(original: "保留的字幕", at: start)
        caption.speechUpdatedAt = start.addingTimeInterval(3)
        caption.updatedAt = start.addingTimeInterval(10)
        let session = TranscriptSession(id: UUID(), startedAt: start, speakers: [], engine: "Apple",
                                        route: "耳机", entries: [caption])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(session).write(to: folder.appending(path: "interrupted.json"))
        try Data("{".utf8).write(to: folder.appending(path: "damaged.json"))

        let result = try TranscriptLog.readHistory(in: folder)
        let restored = try #require(result.sessions.first)
        #expect(result.unreadableCount == 1)
        #expect(restored.session.endedAt == nil)
        #expect(restored.session.endedAtForDisplay == caption.speechUpdatedAt)
        #expect(restored.summary.endedAt == caption.speechUpdatedAt)
    }

    @Test func deletionRejectsCurrentSessionAndStaleFileIdentity() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date()
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        let current = try #require(log.current)
        let active = TranscriptSessionSummary(id: current.id, url: folder.appending(path: "live.json"),
                                              startedAt: start, endedAt: nil, entryCount: 0, preview: "")
        #expect(throws: TranscriptDeletionError.self) { try log.deleteSession(active) }

        log.record(example(original: "一条字幕", at: start))
        log.endSession()
        let saved = try #require(TranscriptLog.listHistory(in: folder).first?.summary)
        let stale = TranscriptSessionSummary(id: UUID(), url: saved.url, startedAt: start, endedAt: nil,
                                             entryCount: 0, preview: "")
        #expect(throws: TranscriptDeletionError.self) { try log.deleteSession(stale) }
        #expect(TranscriptLog.load(saved.url)?.id == saved.id)
        try log.deleteSession(saved)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func legacyParticipantNamesCanBeRenamedAndAssignedWithoutChangingCapturedNames() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date(timeIntervalSince1970: 1000)
        let speakers = AudioSource.allCases.map { source in
            SpeakerInfo(source: source, name: source == .microphone ? "发言者A" : "发言者B",
                        language: .english, targetLanguage: .chinese)
        }
        let first = example(original: "First", at: start, source: .microphone, speaker: "发言者A")
        let second = example(original: "Second", at: start.addingTimeInterval(2), speaker: "发言者B")
        let third = example(original: "Third", at: start.addingTimeInterval(4), source: .microphone, speaker: "发言者A")
        let legacy = TranscriptSession(id: UUID(), startedAt: start, speakers: speakers, engine: "Apple",
                                       route: "耳机", entries: [first, second, third])
        let url = folder.appending(path: "legacy.json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(legacy).write(to: url)

        let log = TranscriptLog(storageDirectory: folder)
        let archived = try #require(TranscriptLog.listHistory(in: folder).first)
        let originalIDs = archived.session.participants.map(\.id)
        let renamed = try log.editSpeaker(in: archived.summary, change: .rename(id: originalIDs[0], name: " 主持人 "))
        #expect(renamed.participants.map(\.id) == originalIDs)
        #expect(renamed.participant(for: first).name == "主持人")
        #expect(renamed.nextParticipantName == CaptionSpeaker(ordinal: 3).name)

        let added = try log.editSpeaker(in: archived.summary, change: .add(captionID: third.id, name: renamed.nextParticipantName))
        let thirdID = try #require(added.participants.last?.id)
        #expect(added.participant(for: third).id == thirdID)
        _ = try log.editSpeaker(in: archived.summary, change: .assign(captionID: second.id, speakerID: thirdID))
        _ = try log.editSpeaker(in: archived.summary, change: .rename(id: thirdID, name: "访客"))

        let result = try #require(TranscriptLog.load(url))
        #expect(result.participants.map(\.id) == originalIDs + [thirdID])
        #expect(result.participants.map(\.name) == ["主持人", "发言者B", "访客"])
        #expect(result.entries.map(\.speaker) == ["发言者A", "发言者B", "发言者A"])
        let lookup = result.participantsByID
        #expect(result.entries.map { result.participant(for: $0, using: lookup).name } == ["主持人", "访客", "访客"])
        #expect(try TranscriptLog.listHistory(in: folder).first?.summary.preview == "主持人：First")
        let markdown = try String(contentsOf: url.deletingPathExtension().appendingPathExtension("md"), encoding: .utf8)
        #expect(markdown == TranscriptLog.markdown(for: result))
        #expect(markdown.contains("主持人**"))
        #expect(TranscriptLog.plainText(for: result).contains("访客：Second"))
        #expect(TranscriptLog.srt(for: result).contains("访客：Third"))
    }

    @Test func sourceLabelsRemainDistinctFromMultipleNamedSpeakersOnTheSameInput() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date(timeIntervalSince1970: 1_000)
        let microphone = AudioSource.microphone
        let sourceAlias = "线上会议"
        let sources = AudioSource.allCases.map { source in
            SpeakerInfo(source: source, name: source == microphone ? sourceAlias : source.defaultSpeakerName,
                        language: .english, targetLanguage: .chinese)
        }
        let first = example(original: "First", at: start, source: microphone, speaker: sourceAlias)
        let second = example(original: "Second", at: start.addingTimeInterval(2), source: microphone, speaker: sourceAlias)
        log.beginSession(speakers: sources, engine: "Apple", route: "耳机", at: start)
        log.record(first)
        log.record(second)
        log.endSession()

        let (summary, session) = try #require(TranscriptLog.listHistory(in: folder).first)
        #expect(session.usesAudioSourceLabels == true)
        #expect(session.participants.allSatisfy { $0.isSourceLabel })
        #expect(session.nextParticipantName == CaptionSpeaker(ordinal: 1).name)
        #expect(session.participant(for: first).name == sourceAlias)
        let sourceID = session.participant(for: first).id
        let firstNamed = try log.editSpeaker(in: summary, change: .add(captionID: first.id, name: session.nextParticipantName))
        let firstSpeaker = firstNamed.participant(for: first)
        #expect(firstNamed.nextParticipantName == CaptionSpeaker(ordinal: 2).name)
        let bothNamed = try log.editSpeaker(in: summary, change: .add(captionID: second.id, name: firstNamed.nextParticipantName))
        let secondSpeaker = bothNamed.participant(for: second)
        #expect(firstSpeaker.id != secondSpeaker.id)
        #expect(!firstSpeaker.isSourceLabel && !secondSpeaker.isSourceLabel)
        _ = try log.editSpeaker(in: summary, change: .rename(id: firstSpeaker.id, name: "主持人"))
        let renamed = try log.editSpeaker(in: summary, change: .rename(id: secondSpeaker.id, name: "来宾"))
        #expect(renamed.participant(for: first).name == "主持人")
        #expect(renamed.participant(for: second).name == "来宾")
        let restored = try log.editSpeaker(in: summary, change: .assign(captionID: first.id, speakerID: sourceID))
        #expect(restored.participant(for: first).isSourceLabel)
        #expect(restored.participant(for: first).name == sourceAlias)
        #expect(restored.participant(for: second).name == "来宾")
        let relabeled = try log.editSpeaker(in: summary, change: .rename(id: sourceID, name: "会议录音"))
        #expect(relabeled.participant(for: first).isSourceLabel)
        #expect(relabeled.participant(for: first).name == "会议录音")
        #expect(relabeled.entries.first?.speaker == sourceAlias)
    }

    @Test func appStateUsesSourceDefaultsAndPreservesExistingCustomAliases() throws {
        let suiteName = "EchoLensTests.SourceAliases.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let initial = AppState(defaults: defaults)
        #expect(initial.speakerName(for: .microphone) == AudioSource.microphone.displayName)
        #expect(initial.speakerName(for: .system) == AudioSource.system.displayName)

        defaults.set("发言者A", forKey: "micSpeakerName")
        defaults.set("发言者B", forKey: "systemSpeakerName")
        let migrated = AppState(defaults: defaults)
        #expect(migrated.speakerName(for: .microphone) == AudioSource.microphone.displayName)
        #expect(migrated.speakerName(for: .system) == AudioSource.system.displayName)

        defaults.set("桌面麦克风", forKey: "micSpeakerName")
        defaults.set("会议", forKey: "systemSpeakerName")
        let custom = AppState(defaults: defaults)
        #expect(custom.speakerName(for: .microphone) == "桌面麦克风")
        #expect(custom.speakerName(for: .system) == "会议")
    }

    @Test func detectedSpeakersOnTheSameSourceRenameAsStableGroups() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let time = Date(timeIntervalSince1970: 1_000)
        let sourceAlias = "线上会议"
        let speakerA = CaptionSpeaker(ordinal: 1)
        let speakerB = CaptionSpeaker(ordinal: 2)
        let source = SpeakerInfo(source: .system, name: sourceAlias, language: .english, targetLanguage: .chinese)
        let first = example(original: "Opening", at: time, speaker: sourceAlias)
        var second = example(original: "Reply", at: time.addingTimeInterval(1), speaker: sourceAlias)
        var third = example(original: "Follow-up", at: time.addingTimeInterval(2), speaker: sourceAlias)
        let unrecognized = example(original: "Unknown", at: time.addingTimeInterval(3), speaker: sourceAlias)
        second.detectedSpeaker = speakerB
        third.detectedSpeaker = speakerA

        log.beginSession(speakers: [source], engine: "Apple", route: "耳机", at: time)
        for caption in [first, second, third, unrecognized] { log.record(caption) }
        log.updateSpeaker(id: first.id, detectedSpeaker: speakerA)
        var staleTranslation = first
        staleTranslation.detectedSpeaker = speakerB
        staleTranslation.translation = "开场"
        log.updateTranslation(for: staleTranslation)
        log.endSession()

        let (summary, session) = try #require(TranscriptLog.listHistory(in: folder).first)
        #expect(session.entries.map(\.detectedSpeaker) == [speakerA, speakerB, speakerA, nil])
        #expect(session.entries.first?.translation == "开场")
        let firstSaved = try #require(session.entries.first)
        let firstParticipant = session.participant(for: firstSaved)
        #expect(firstParticipant.name == speakerA.name)
        #expect(firstParticipant.id == session.participant(for: third).id)
        #expect(firstParticipant.id != session.participant(for: second).id)
        #expect(!firstParticipant.isSourceLabel)
        #expect(session.participant(for: unrecognized).isSourceLabel)

        let renamed = try log.editSpeaker(in: summary, change: .rename(id: firstParticipant.id, name: "主持人"))
        let known = renamed.participantsByID
        #expect(renamed.entries.map { renamed.participant(for: $0, using: known).name } == ["主持人", speakerB.name, "主持人", sourceAlias])
        #expect(renamed.entries.map(\.speaker) == Array(repeating: sourceAlias, count: 4))
        #expect(known[firstParticipant.id]?.detectedSpeaker == speakerA)
        #expect(TranscriptLog.markdown(for: renamed).contains("主持人**"))
        #expect(TranscriptLog.plainText(for: renamed).contains("主持人：Follow-up"))
    }

    @Test func supplementaryCaptionsKeepTheirProvenanceAndNeverReplacePrimaryText() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let now = Date(timeIntervalSince1970: 1_000)
        log.beginSession(speakers: [], engine: "Apple", route: "外放", at: now)
        var primary = example(original: "Primary", at: now)
        primary.translation = "主译文"
        var supplement = example(original: "Supplement", at: now)
        supplement.translation = "补译文"
        supplement.overlapSupplement = true
        log.record(supplement)
        log.record(primary)
        var collision = primary
        collision.overlapSupplement = true
        collision.translation = "不应覆盖"
        log.record(collision)
        log.endSession()

        let session = try #require(TranscriptLog.listHistory(in: folder).first?.session)
        #expect(session.entries.map(\.id) == [primary.id, supplement.id])
        #expect(session.entries.map(\.translation) == ["主译文", "补译文"])
        #expect(session.entries.map(\.isOverlapSupplement) == [false, true])
        #expect(TranscriptLog.plainText(for: session).contains("\(TranscriptLog.supplementReviewLabel)：Supplement"))
        #expect(TranscriptLog.markdown(for: session).contains(TranscriptLog.supplementReviewLabel))
        #expect(TranscriptLog.srt(for: session).contains("\(TranscriptLog.supplementReviewLabel)：补译文"))
    }

    @Test func unresolvedTranslationStateSurvivesStopAndClearsWhenTextIsAvailable() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date(timeIntervalSince1970: 1_000)
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)

        var finished = example(original: "A final result will arrive", at: start)
        let failed = example(original: "This phrase had an error", at: start.addingTimeInterval(1))
        let stopped = example(original: "This phrase was unfinished", at: start.addingTimeInterval(2))
        var sameLanguage = example(original: "Same-language original", at: start.addingTimeInterval(3))
        sameLanguage.targetLanguage = .english
        log.record(finished, translationStatus: .pending)
        log.record(failed, translationStatus: .pending)
        log.record(stopped, translationStatus: .pending)
        log.record(sameLanguage, translationStatus: .pending)
        log.setTranslationStatus(.unavailable, for: failed.id)

        let live = try #require(log.current)
        #expect(live.translationStatus(for: finished) == .pending)
        #expect(live.translationStatus(for: failed) == .unavailable)
        #expect(live.translationStatus(for: sameLanguage) == nil)
        #expect(TranscriptLog.markdown(for: live).contains(TranscriptTranslationStatus.pending.title))

        finished.translation = "已返回的译文"
        log.updateTranslation(for: finished)
        log.setTranslationStatus(.unavailable, for: finished.id)
        log.endSession()

        let (summary, archived) = try #require(TranscriptLog.listHistory(in: folder).first)
        #expect(archived.entries.map { archived.translationStatus(for: $0) } == [nil, .unavailable, .unavailable, nil])
        #expect(archived.entries.map(\.translation) == ["已返回的译文", nil, nil, nil])
        #expect(TranscriptLog.markdown(for: archived).contains(TranscriptTranslationStatus.unavailable.title))
        #expect(!TranscriptLog.markdown(for: archived).contains(TranscriptTranslationStatus.pending.title))
        #expect(TranscriptLog.plainText(for: archived).contains("This phrase had an error\n　　（\(TranscriptTranslationStatus.unavailable.title)）"))
        #expect(TranscriptLog.srt(for: archived).contains("This phrase was unfinished\n（\(TranscriptTranslationStatus.unavailable.title)）"))

        let originalFailed = try #require(archived.entries.first { $0.id == failed.id })
        let corrected = try log.editArchive(in: summary, change: .segment(
            previous: originalFailed, original: originalFailed.original, translation: "手工校订的译文", translationEngine: nil
        ))
        let correctedCaption = try #require(corrected.entries.first { $0.id == failed.id })
        #expect(corrected.translationStatus(for: correctedCaption) == nil)
        #expect(correctedCaption.translation == "手工校订的译文")
        #expect(corrected.translationStatus(for: stopped) == .unavailable)
    }

    @Test func aCoverageGapWithNoSubtitlesIsStillSavedAndExported() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date(timeIntervalSince1970: 1_000)
        let gapStart = start.addingTimeInterval(2)
        let gapEnd = start.addingTimeInterval(7)
        let message = "检测到多人重叠，未取得补译。"
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        log.recordInterruption(source: .system, message: message, at: gapStart, through: gapEnd)
        log.endSession()

        let (summary, session) = try #require(TranscriptLog.listHistory(in: folder).first)
        let gap = try #require(session.interruptions?.first)
        #expect(session.entries.isEmpty)
        #expect(session.hasRecordContent)
        #expect(gap.timestamp == gapStart)
        #expect(gap.endTimestamp == gapEnd)
        #expect(summary.preview == message)
        let time = DateFormatter()
        time.dateFormat = "HH:mm:ss"
        let timeRange = "\(time.string(from: gapStart)) 至 \(time.string(from: gapEnd))"
        #expect(TranscriptLog.markdown(for: session).contains("\(timeRange)] \(AudioSource.system.displayName) · \(message)"))
        #expect(TranscriptLog.plainText(for: session).contains("\(timeRange)] \(AudioSource.system.displayName) · \(message)"))
        #expect(TranscriptLog.srt(for: session).isEmpty)
    }

    @Test func anUnconfirmedRecognitionDraftKeepsItsTextAndBothStatusLabels() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date(timeIntervalSince1970: 1_000)
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        let confirmed = example(original: "Confirmed speech", at: start)
        var draft = example(original: "This was interrupted", at: start.addingTimeInterval(1))
        draft.recognitionIncomplete = true
        log.record(confirmed)
        log.record(draft, translationStatus: .unavailable)
        log.endSession()

        let session = try #require(TranscriptLog.listHistory(in: folder).first?.session)
        #expect(session.entries.map(\.recognitionIncomplete) == [nil, true])
        #expect(session.entries.map(\.original) == ["Confirmed speech", "This was interrupted"])
        #expect(session.translationStatus(for: draft) == .unavailable)
        for exported in [TranscriptLog.markdown(for: session), TranscriptLog.plainText(for: session), TranscriptLog.srt(for: session)] {
            #expect(exported.components(separatedBy: Caption.recognitionIncompleteLabel).count == 2)
            #expect(exported.contains(TranscriptTranslationStatus.unavailable.title))
            #expect(exported.contains("This was interrupted"))
        }
    }

    @Test func invalidSpeakerEditsAndMarkdownFailuresLeaveTheArchiveUnchanged() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date()
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        let caption = example(original: "Recorded", at: start)
        log.record(caption)
        log.endSession()
        let archived = try #require(TranscriptLog.listHistory(in: folder).first)
        let speakerID = try #require(archived.session.participants.first?.id)
        #expect(throws: TranscriptSpeakerEditError.self) {
            try log.editSpeaker(in: archived.summary, change: .rename(id: speakerID, name: "  "))
        }
        #expect(throws: TranscriptSpeakerEditError.self) {
            try log.editSpeaker(in: archived.summary, change: .add(captionID: caption.id, name: "speaker"))
        }
        #expect(throws: TranscriptSpeakerEditError.self) {
            try log.editSpeaker(in: archived.summary, change: .assign(captionID: UUID(), speakerID: speakerID))
        }
        #expect(throws: TranscriptSpeakerEditError.self) {
            try log.editSpeaker(in: archived.summary, change: .assign(captionID: caption.id, speakerID: "missing"))
        }

        let json = archived.summary.url
        let previous = try Data(contentsOf: json)
        let markdown = json.deletingPathExtension().appendingPathExtension("md")
        try FileManager.default.removeItem(at: markdown)
        try FileManager.default.createDirectory(at: markdown, withIntermediateDirectories: false)
        #expect(throws: (any Error).self) {
            try log.editSpeaker(in: archived.summary, change: .rename(id: speakerID, name: "主持人"))
        }
        #expect(try Data(contentsOf: json) == previous)
    }

    @Test func markdownKeepsRecognizedTextInsideQuotes() {
        let now = Date(timeIntervalSince1970: 1000)
        let caption = example(original: "First line\n![image](https://example.invalid/image)\n<script>", at: now)
        let session = TranscriptSession(id: UUID(), startedAt: now, speakers: [], engine: "a|b",
                                        route: "耳机", entries: [caption])
        let markdown = TranscriptLog.markdown(for: session)
        #expect(markdown.contains("| 翻译引擎 | a\\|b |"))
        #expect(markdown.contains("> First line\n> !\\[image\\](https://example.invalid/image)\n> &lt;script&gt;"))
    }

    @Test func archiveCorrectionsPreserveTimingAndRejectStaleChanges() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        let caption = example(original: "Wrong phrase", at: start.addingTimeInterval(2))
        log.record(caption)
        log.recordInterruption(source: .microphone, message: "正在恢复采集", at: start.addingTimeInterval(3))
        log.endSession()

        let saved = try #require(TranscriptLog.listHistory(in: folder).first)
        let previous = try #require(saved.session.entries.first)
        _ = try log.editArchive(in: saved.summary, change: .title("项目会议"))
        _ = try log.editArchive(in: saved.summary, change: .star(captionID: previous.id, starred: true, note: "议程"))
        _ = try log.editArchive(in: saved.summary, change: .segment(
            previous: previous, original: "Correct phrase", translation: "校订结果", translationEngine: "apple"
        ))
        #expect(throws: TranscriptArchiveEditError.segmentChanged) {
            try log.editArchive(in: saved.summary, change: .segment(
                previous: previous, original: "Stale edit", translation: "旧版本", translationEngine: nil
            ))
        }

        let reopened = try #require(TranscriptLog.load(saved.summary.url))
        let corrected = try #require(reopened.entries.first)
        #expect(reopened.title == "项目会议")
        #expect(corrected.startedAt == previous.startedAt)
        #expect(corrected.updatedAt == previous.updatedAt)
        #expect(corrected.starred)
        #expect(corrected.starNote == "议程")
        #expect(corrected.translationEngine == "apple")
        #expect(reopened.interruptions?.first?.message == "正在恢复采集")
        #expect(TranscriptLog.plainText(for: reopened).contains("Correct phrase"))
        #expect(TranscriptLog.srt(for: reopened).contains("校订结果"))
        let markdown = try String(contentsOf: saved.summary.url.deletingPathExtension().appendingPathExtension("md"), encoding: .utf8)
        #expect(markdown.contains("项目会议"))
        #expect(markdown.contains("正在恢复采集"))
        #expect(markdown.contains("校订结果"))
    }

    @Test func archiveOriginalCorrectionsKeepTheRecordedTextAcrossEdits() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var caption = example(original: "Meet on Tuesday", at: start)
        caption.translation = "星期二见"
        caption.translationEngine = "apple"
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        log.record(caption)
        log.endSession()

        let (summary, archived) = try #require(TranscriptLog.listHistory(in: folder).first)
        let previous = try #require(archived.entries.first)
        let updated = try log.editArchive(in: summary, change: .segment(
            previous: previous, original: "Meet on Thursday", translation: "星期二见", translationEngine: nil
        ))
        let edited = try #require(updated.entries.first)
        #expect(edited.translationEngine == "apple")
        #expect(edited.translationNeedsRefresh)

        _ = try log.editArchive(in: summary, change: .segment(
            previous: edited, original: "Meet on Friday", translation: "星期五见", translationEngine: "apple"
        ))
        let reopened = try #require(TranscriptLog.load(summary.url))
        let retranslated = try #require(reopened.entries.first)
        #expect(retranslated.original == "Meet on Friday")
        #expect(retranslated.recordedOriginal == "Meet on Tuesday")
        #expect(retranslated.translation == "星期五见")
        #expect(!retranslated.translationNeedsRefresh)
        #expect(!TranscriptLog.plainText(for: reopened).contains("Meet on Tuesday"))

        let restored = try log.editArchive(in: summary, change: .segment(
            previous: retranslated, original: "Meet on Tuesday", translation: "星期五见", translationEngine: nil
        ))
        #expect(restored.entries.first?.recordedOriginal == nil)
        #expect(restored.entries.first?.translationNeedsRefresh == true)
    }

    @Test func retranslationRefreshesMatchingTextAndRejectsStaleEdits() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var caption = example(original: "See you tomorrow.", at: start)
        caption.translation = "明天见"
        caption.translationEngine = "apple"
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        log.record(caption)
        log.endSession()
        let (summary, archived) = try #require(TranscriptLog.listHistory(in: folder).first)

        func save(_ previous: Caption, original: String, engine: String? = nil) throws -> Caption {
            let updated = try log.editArchive(in: summary, change: .segment(
                previous: previous, original: original, translation: "明天见", translationEngine: engine
            ))
            return try #require(updated.entries.first)
        }

        let previous = try #require(archived.entries.first)
        let edited = try save(previous, original: "See you tomorrow!")
        let restored = try save(edited, original: "See you tomorrow.")
        #expect(!restored.translationNeedsRefresh)

        let stale = try save(restored, original: "See you tomorrow!")
        let refreshed = try save(stale, original: stale.original, engine: "deepseek")
        #expect(stale.translationNeedsRefresh)
        #expect(!refreshed.translationNeedsRefresh)
        #expect(refreshed.translationEngine == "deepseek")
        #expect(throws: TranscriptArchiveEditError.segmentChanged) {
            try save(stale, original: "See you next week!")
        }
    }

    @Test func batchCleanupNeverDeletesAnActiveRecording() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        log.record(example(original: "Saved", at: start))
        log.endSession()
        let saved = try #require(TranscriptLog.listHistory(in: folder).first?.summary)
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start.addingTimeInterval(60))

        let active = try #require(log.current)
        let activeSummary = TranscriptSessionSummary(id: active.id, url: saved.url, startedAt: active.startedAt,
                                                     endedAt: nil, entryCount: 0, preview: "")
        #expect(throws: TranscriptDeletionError.stillRecording) { try log.deleteSessions([saved, activeSummary]) }
        #expect(FileManager.default.fileExists(atPath: saved.url.path))

        try log.deleteSessions([saved])
        #expect(!FileManager.default.fileExists(atPath: saved.url.path))
        #expect(!FileManager.default.fileExists(atPath: saved.url.deletingPathExtension().appendingPathExtension("md").path))
        #expect(log.current?.id == active.id)
        log.endSession()
    }

    @Test func retentionUsesStrictCalendarCutoffAndLegacySpeechEndAfterRestart() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appending(path: "Archive")
        let trash = folder.appending(path: "Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let log = TranscriptLog(storageDirectory: archive) { file in
            let destination = trash.appending(path: file.lastPathComponent)
            try FileManager.default.moveItem(at: file, to: destination)
            return destination
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 12, hour: 12)))
        let cutoff = try #require(TranscriptRetentionPolicy.sevenDays.cutoff(at: now, calendar: calendar))
        #expect(now.timeIntervalSince(cutoff) == (7 * 24 - 1) * 3_600)
        let startedAt = cutoff.addingTimeInterval(-600)
        try retentionFixture(named: "expired", in: archive, start: startedAt, end: cutoff.addingTimeInterval(-1))
        try retentionFixture(named: "boundary", in: archive, start: startedAt, end: cutoff)
        try retentionFixture(named: "recent", in: archive, start: startedAt, end: cutoff.addingTimeInterval(1))
        try retentionFixture(named: "legacy", in: archive, start: startedAt, end: nil,
                             speechEnd: cutoff.addingTimeInterval(-1), hasMarkdown: false)
        try retentionFixture(named: "legacy-recent", in: archive, start: startedAt, end: nil,
                             speechEnd: cutoff.addingTimeInterval(1))
        let corrupt = archive.appending(path: "corrupt.json")
        try Data("incomplete".utf8).write(to: corrupt)
        let corruptMarkdown = archive.appending(path: "corrupt.md")
        try Data("retain".utf8).write(to: corruptMarkdown)

        let index = TranscriptIndexStore.shared(for: archive)
        defer { TranscriptIndexStore.releaseShared(for: archive) }
        index.syncWithDirectory()
        #expect(index.indexedSessionCount() == 5)
        #expect(index.search("expired").count == 1)
        #expect(try await log.previewRetention(.forever, at: now, calendar: calendar) == 0)
        #expect(try await log.applyRetention(.forever, at: now, calendar: calendar).trashedCount == 0)
        #expect(try await log.previewRetention(.sevenDays, at: now, calendar: calendar) == 2)
        let result = try await log.applyRetention(.sevenDays, at: now, calendar: calendar)
        #expect(result.trashedCount == 2)
        #expect(result.failedCount == 0)
        #expect(index.indexedSessionCount() == 3)
        #expect(index.search("expired").isEmpty)
        #expect(index.search("legacy").count == 1)
        #expect(log.lastRetentionResult?.trashedCount == 2)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: trash.path)) == ["expired.json", "expired.md", "legacy.json"])
        #expect(Set(try TranscriptLog.listHistory(in: archive).map { $0.summary.url.lastPathComponent })
                == ["boundary.json", "recent.json", "legacy-recent.json"])
        #expect(FileManager.default.fileExists(atPath: corrupt.path))
        #expect(FileManager.default.fileExists(atPath: corruptMarkdown.path))
    }

    @Test func retentionProtectsBothActiveAndPendingFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = TranscriptLog(storageDirectory: folder) { _ in throw CocoaError(.fileWriteNoPermission) }
        let start = Date(timeIntervalSince1970: 1_000)
        let now = Date.now.addingTimeInterval(10 * 86_400)
        log.beginSession(speakers: [], engine: "Apple", route: "耳机", at: start)
        let id = try #require(log.current?.id)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let base = "\(formatter.string(from: start))-\(id.uuidString)"
        let failedMarkdown = folder.appending(path: "\(base).md")
        try FileManager.default.createDirectory(at: failedMarkdown, withIntermediateDirectories: true)
        log.record(example(original: "未完成", at: start))

        #expect(try await log.previewRetention(.sevenDays, at: now) == 0)
        #expect(try await log.applyRetention(.sevenDays, at: now).failedCount == 0)
        log.endSession()

        #expect(log.unsavedSessions.first?.id == id)
        let stored = try #require(TranscriptLog.listHistory(in: folder).first)
        #expect(stored.session.id == id)
        #expect(try await log.previewRetention(.sevenDays, at: now) == 0)
        #expect(try await log.applyRetention(.sevenDays, at: now).failedCount == 0)
        #expect(FileManager.default.fileExists(atPath: stored.summary.url.path))
    }

    @Test func retentionRestoresMarkdownOnFailureAndReportsActualPartialResults() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = folder.appending(path: "Archive")
        let trash = folder.appending(path: "Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let log = TranscriptLog(storageDirectory: archive) { file in
            if ["restore.json", "partial.json"].contains(file.lastPathComponent) {
                throw CocoaError(.fileWriteNoPermission)
            }
            let destination = trash.appending(path: file.lastPathComponent)
            try FileManager.default.moveItem(at: file, to: destination)
            return file.lastPathComponent == "partial.md" ? nil : destination
        }
        let start = Date(timeIntervalSince1970: 1_000)
        for name in ["done", "restore", "partial"] {
            try retentionFixture(named: name, in: archive, start: start, end: start)
        }

        let result = try await log.applyRetention(.ninetyDays)
        #expect(result.trashedCount == 1)
        #expect(result.failedCount == 2)
        #expect(result.partialCount == 1)
        #expect(result.failureMessage?.hasPrefix(L10n.tr("Markdown 已移到废纸篓，JSON 仍在归档中。%@", "")) == true)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: archive.path)) == ["restore.md", "restore.json", "partial.json"])
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: trash.path)) == ["done.md", "done.json", "partial.md"])
    }

    @Test func cancelledRetentionDoesNotMoveFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date(timeIntervalSince1970: 1_000)
        try retentionFixture(named: "expired", in: folder, start: start, end: start)
        let log = TranscriptLog(storageDirectory: folder) { _ in throw CocoaError(.fileWriteNoPermission) }
        let cleanup = Task { try await log.applyRetention(.sevenDays) }
        cleanup.cancel()
        await #expect(throws: CancellationError.self) { try await cleanup.value }
        #expect(log.lastRetentionResult == nil)
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: "expired.json").path))
    }

    @Test func failedRetentionScanPublishesAnErrorWithoutClaimingDeletion() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data("keep".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let log = TranscriptLog(storageDirectory: file)

        await #expect(throws: CocoaError.self) { try await log.applyRetention(.sevenDays) }
        #expect(log.lastRetentionResult?.trashedCount == 0)
        #expect(log.lastRetentionResult?.failureMessage?.hasPrefix(L10n.tr("无法读取会话归档。%@", "")) == true)
        #expect(try String(contentsOf: file, encoding: .utf8) == "keep")
    }

    private func retentionFixture(named name: String, in directory: URL, start: Date, end: Date?,
                                  speechEnd: Date? = nil, hasMarkdown: Bool = true) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var caption = example(original: name, at: start)
        caption.speechUpdatedAt = speechEnd
        let session = TranscriptSession(id: UUID(), startedAt: start, endedAt: end, speakers: [], engine: "Apple",
                                        route: "耳机", entries: [caption])
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(session).write(to: directory.appending(path: "\(name).json"))
        if hasMarkdown {
            try Data("\(name) markdown".utf8).write(to: directory.appending(path: "\(name).md"))
        }
    }

    @Test func storageWriteFailureKeepsTheSessionAvailableForRetry() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let log = TranscriptLog(storageDirectory: file)
        log.beginSession(speakers: [], engine: "Apple", route: "耳机")
        log.record(example(original: "Caption", at: Date()))
        log.endSession()
        #expect(log.persistenceError != nil)
        #expect(log.unsavedSessions.first?.entries.first?.original == "Caption")

        try FileManager.default.removeItem(at: file)
        await log.retryUnsavedSessions()
        #expect(log.persistenceError == nil)
        #expect(log.unsavedSessions.isEmpty)
        #expect(try TranscriptLog.listHistory(in: file).first?.session.entries.first?.original == "Caption")
    }

    private func example(original: String, at date: Date, source: AudioSource = .system, speaker: String = "Speaker") -> Caption {
        Caption(id: UUID(), source: source, speaker: speaker, original: original,
                sourceLanguage: .english, targetLanguage: .chinese, isFinal: true,
                startedAt: date, updatedAt: date)
    }
}
