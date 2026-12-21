import Foundation
import Observation
import os
import Testing
@testable import EchoLens

@MainActor
struct CaptionTests {
    // ECHOLENS_BENCHMARK=1 swift test --filter echoMatchingBenchmark
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_BENCHMARK"] == "1"))
    func echoMatchingBenchmark() {
        let store = CaptionStore()
        for _ in 0..<300 {
            let event = TranscriptEvent(segmentID: UUID(), text: "这是最后一句演示用的重复中文原文，需要正常处理回声",
                                        isFinal: true, language: .chinese)
            store.upsert(source: .system, speaker: "系统音频", event: event, target: .english)
        }
        let clock = ContinuousClock()
        for window: TimeInterval in [0, 60] {
            for _ in 0..<3 {
                var matches = 0
                let elapsed = clock.measure {
                    for _ in 0..<100 {
                        if store.isLikelyEcho("我选择去参加后天上午的另一个会议", language: .chinese, window: window) {
                            matches += 1
                        }
                    }
                }
                #expect(matches == 0)
                print("100 echo checks, 300 \(window == 0 ? "expired" : "recent") captions: \(elapsed)")
            }
        }
    }

    @Test func finalCaptionRejectsDelayedVolatileUpdates() {
        let store = CaptionStore()
        let id = UUID()
        upsert("Recognized sentence", id: id, isFinal: true, in: store)
        store.setTranslation("最终译文", engine: "apple", for: id)
        upsert("Outdated preview", id: id, isFinal: false, in: store)

        #expect(store.caption(id: id)?.original == "Recognized sentence")
        #expect(store.caption(id: id)?.translation == "最终译文")
        #expect(store.finalizedCount == 1)
    }

    @Test func lateSpeakerAssignmentPreservesFinalCaptionTextTimingAndOrder() throws {
        let store = CaptionStore()
        let id = UUID()
        let otherID = UUID()
        upsert("Recognized sentence", id: id, isFinal: true, in: store)
        upsert("Next sentence", id: otherID, isFinal: true, in: store)
        store.setTranslation("最终译文", engine: "apple", for: id)
        let original = try #require(store.caption(id: id))
        #expect(original.displaySpeakerName == "Speaker")

        let speaker = CaptionSpeaker(ordinal: 2)
        let updated = try #require(store.updateSpeaker(id: id, detectedSpeaker: speaker))
        upsert("Outdated preview", id: id, isFinal: false, in: store)

        #expect(updated.displaySpeakerName == CaptionSpeaker(ordinal: 2).name)
        #expect(updated.original == original.original)
        #expect(updated.translation == original.translation)
        #expect(updated.speechUpdatedAt == original.speechUpdatedAt)
        #expect(updated.updatedAt == original.updatedAt)
        #expect(store.caption(id: id)?.detectedSpeaker == speaker)
        #expect(store.items.map(\.id) == [id, otherID])
        #expect(store.finalizedCount == 2)
    }

    @Test func retargetingAnActiveCaptionDropsTheOldTranslatedPreview() {
        let store = CaptionStore()
        let id = UUID()
        upsert("Please take a seat", id: id, isFinal: false, in: store)
        store.setTranslation("请坐", engine: "apple", for: id, isStreaming: true)
        let event = TranscriptEvent(segmentID: id, text: "Please take a seat.", isFinal: true, language: .english)
        let caption = store.upsert(source: .system, speaker: "Speaker", event: event, target: .japanese)
        #expect(caption.targetLanguage == .japanese)
        #expect(caption.translation == nil)
        #expect(caption.translationEngine == nil)
        #expect(!store.streamingIDs.contains(id))
    }

    @Test func evictsOldFinalsWhileKeepingTheActiveCaption() {
        let store = CaptionStore()
        let active = UUID()
        let firstFinal = UUID()
        upsert("Still speaking", id: active, isFinal: false, in: store)
        upsert("Old caption", id: firstFinal, isFinal: true, in: store)
        store.setTranslation("仍在翻译", engine: "custom", for: firstFinal, isStreaming: true)
        for _ in 0..<300 {
            upsert("A new caption", id: UUID(), isFinal: true, in: store)
        }

        #expect(store.items.count == 300)
        #expect(store.caption(id: active) != nil)
        #expect(store.caption(id: firstFinal) == nil)
        #expect(!store.streamingIDs.contains(firstFinal))
        store.removeVolatile()
        #expect(store.caption(id: active) == nil)
    }

    @Test func echoMatchingPreservesShortRepliesAndOtherLanguages() {
        let store = CaptionStore()
        upsert("Hello, that should work very well.", id: UUID(), isFinal: true, in: store)

        #expect(store.isLikelyEcho("that should work very well", language: .english))
        #expect(!store.isLikelyEcho("well", language: .english))
        #expect(!store.isLikelyEcho("that should work very well", language: .chinese))
        #expect(!store.isLikelyEcho("That should work only if we upgrade the controller", language: .english))
    }

    @Test func echoMatchingChecksTimeAndLocaleWithoutLosingUnicodeOrTheOverlapBoundary() throws {
        let store = CaptionStore()
        upsert("ÉCOLE... Café", id: UUID(), isFinal: true, in: store)
        let englishUK = try #require(SpeechLanguage(rawValue: "en-GB"))
        #expect(store.isLikelyEcho("école café", language: englishUK))
        #expect(!store.isLikelyEcho("école café", language: englishUK, window: -1))

        upsert("ABCDE", id: UUID(), isFinal: true, in: store)
        #expect(store.isLikelyEcho("abcdef", language: .english))   // 4 of 5 bigrams
        #expect(!store.isLikelyEcho("abcdefg", language: .english)) // 4 of 6

        let text = "今天下午的会议"
        store.upsert(source: .system, speaker: "系统音频",
                     event: TranscriptEvent(segmentID: UUID(), text: text, isFinal: true, language: .chinese),
                     target: .english)
        let traditional = try #require(SpeechLanguage(rawValue: "zh-TW"))
        #expect(!store.isLikelyEcho(text, language: traditional))
    }

    @Test func supplementsKeepPrimaryCaptionsAndDoNotBecomeEchoEvidence() throws {
        let store = CaptionStore()
        let primaryID = UUID()
        upsert("Primary original", id: primaryID, isFinal: true, in: store)
        store.setTranslation("主字幕译文", engine: "apple", for: primaryID)
        let primary = try #require(store.caption(id: primaryID))
        var collision = primary
        collision.overlapSupplement = true
        collision.original = "Should never replace the primary"
        #expect(!store.insertSupplement(collision))

        let now = Date.now
        let recovered = "The courier has already arrived at the building."
        let supplement = Caption(id: UUID(), source: .system, speaker: "系统音频", original: recovered,
                                 sourceLanguage: .english, targetLanguage: .english, isFinal: true,
                                 startedAt: now, updatedAt: now, overlapSupplement: true)
        #expect(store.insertSupplement(supplement))
        #expect(!store.isLikelyEcho(recovered, language: .english))
        #expect(store.caption(id: primaryID) == primary)
        #expect(store.items.map(\.id) == [primary.id, supplement.id])
        store.remove(id: supplement.id)
        #expect(store.items == [primary])
    }

    @Test func indexLookupRemainsConsistentAcrossEvictionsRemovalsAndSupplementCaps() throws {
        let store = CaptionStore()
        let active = UUID()
        upsert("Active volatile", id: active, isFinal: false, in: store)
        store.setTranslation("进行中", engine: "apple", for: active, isStreaming: true)

        var insertedFinals: [UUID] = []
        for idx in 0..<305 {
            let id = UUID()
            insertedFinals.append(id)
            upsert("Final \(idx)", id: id, isFinal: true, in: store)
        }
        #expect(store.caption(id: active) != nil)
        for evictedID in insertedFinals.prefix(6) {
            #expect(store.caption(id: evictedID) == nil)
        }

        let now = Date.now
        var supplementIDs: [UUID] = []
        for idx in 0..<26 {
            let id = UUID()
            supplementIDs.append(id)
            let supplement = Caption(
                id: id, source: .system, speaker: "系统音频", original: "Supplement \(idx)",
                translation: "补译 \(idx)", translationEngine: "apple",
                sourceLanguage: .english, targetLanguage: .chinese,
                isFinal: true, startedAt: now, updatedAt: now, overlapSupplement: true
            )
            #expect(store.insertSupplement(supplement))
        }
        #expect(store.caption(id: supplementIDs[0]) == nil)
        #expect(store.caption(id: supplementIDs[1]) == nil)
        #expect(store.caption(id: supplementIDs[25]) != nil)

        let middleID = insertedFinals[150]
        store.remove(id: middleID)
        #expect(store.caption(id: middleID) == nil)

        store.removeVolatile()
        #expect(store.caption(id: active) == nil)
        #expect(!store.streamingIDs.contains(active))

        for item in store.items {
            #expect(store.caption(id: item.id) == item)
        }
        #expect(store.captions(before: middleID).isEmpty)
        #expect(store.captions(before: supplementIDs[25]).map(\.id) == store.items.dropLast().map(\.id))

        store.remove(id: supplementIDs[10])
        for _ in 0..<5 {
            upsert("Another caption", id: UUID(), isFinal: true, in: store)
        }
        #expect(store.items.count == 323)
        #expect(store.items.count(where: \.isOverlapSupplement) == 23)
        store.clear()
        for _ in 0..<301 {
            upsert("Fresh session", id: UUID(), isFinal: true, in: store)
        }
        #expect(store.items.count == 300)
    }

    @Test func recentFinalsIgnoresVolatileChurnAndTracksFinalUpdatesAndDeletions() throws {
        let store = CaptionStore()
        var finalIDs: [UUID] = []
        for idx in 1...6 {
            let id = UUID()
            finalIDs.append(id)
            upsert("Sentence \(idx)", id: id, isFinal: true, in: store)
        }
        #expect(store.recentFinals.map(\.id) == Array(finalIDs.suffix(5)))
        #expect(store.recentFinals == store.recent(limit: 5, finalOnly: true))

        let volatileID = UUID()
        let snapshotBeforeVolatile = store.recentFinals
        upsert("Volatile draft 1", id: volatileID, isFinal: false, in: store)
        upsert("Volatile draft 2", id: volatileID, isFinal: false, in: store)
        store.setTranslation("草稿", engine: "apple", for: volatileID, isStreaming: true)
        #expect(store.recentFinals == snapshotBeforeVolatile)

        upsert("Volatile promoted", id: volatileID, isFinal: true, in: store)
        #expect(store.recentFinals.map(\.id) == Array(finalIDs.dropFirst(2)) + [volatileID])
        #expect(store.recentFinals == store.recent(limit: 5, finalOnly: true))

        store.setTranslation("定稿译文", engine: "apple", for: volatileID)
        let speaker = CaptionSpeaker(ordinal: 3)
        _ = store.updateSpeaker(id: volatileID, detectedSpeaker: speaker)
        #expect(store.recentFinals.last?.translation == "定稿译文")
        #expect(store.recentFinals.last?.detectedSpeaker == speaker)

        store.remove(id: volatileID)
        #expect(store.recentFinals.map(\.id) == Array(finalIDs.suffix(5)))
        #expect(store.recentFinals == store.recent(limit: 5, finalOnly: true))

        let earlierVolatile = UUID()
        upsert("Earlier volatile", id: earlierVolatile, isFinal: false, in: store)
        store.removeVolatile()
        #expect(store.recentFinals.map(\.id) == Array(finalIDs.suffix(5)))
    }

    @Test func setTranslationNoOpDoesNotIncrementRevision() {
        let store = CaptionStore()
        let id = UUID()
        upsert("Hello world", id: id, isFinal: true, in: store)

        store.setTranslation("你好世界", engine: "apple", for: id, isStreaming: false)
        let revAfterFirst = store.revision
        store.setTranslation("你好世界", engine: "apple", for: id, isStreaming: false)
        #expect(store.revision == revAfterFirst)

        store.setTranslation("你好世界", engine: "apple", for: id, isStreaming: true)
        #expect(store.revision == revAfterFirst + 1)

        let emptyID = UUID()
        upsert("Another line", id: emptyID, isFinal: true, in: store)
        let revBeforeNil = store.revision
        store.setTranslation(nil, engine: "apple", for: emptyID, isStreaming: true)
        #expect(store.revision == revBeforeNil)
    }

    @Test func endingAStreamWithTheSameTextKeepsAllFinalSnapshotsInSync() {
        let store = CaptionStore()
        let id = UUID()
        upsert("Hello", id: id, isFinal: true, in: store)
        store.setTranslation("你好", engine: "cloud", for: id, isStreaming: true)
        store.setTranslation("你好", engine: "cloud", for: id)
        #expect(store.streamingIDs.isEmpty)
        #expect(store.recentFinals == store.items)
        #expect(store.recent(limit: 1, finalOnly: true) == store.recentFinals)
    }

    @Test func observationTracksInsertionsAndOnlyRealStreamingTransitions() {
        let store = CaptionStore()
        let id = UUID()
        let inserted = OSAllocatedUnfairLock(initialState: false)
        _ = withObservationTracking { store.caption(id: id) } onChange: {
            inserted.withLock { $0 = true }
        }
        upsert("Hello", id: id, isFinal: true, in: store)
        #expect(inserted.withLock { $0 })

        store.setTranslation("你", engine: "cloud", for: id, isStreaming: true)
        let changed = OSAllocatedUnfairLock(initialState: false)
        _ = withObservationTracking { store.streamingIDs } onChange: {
            changed.withLock { $0 = true }
        }
        store.setTranslation("你好", engine: "cloud", for: id, isStreaming: true)
        store.finishStreaming(for: UUID())
        #expect(!changed.withLock { $0 })
        store.finishStreaming(for: id)
        #expect(changed.withLock { $0 })
    }

    @Test func echoMatchingCatchesFourCharacterChineseEchoesWhilePreservingShortReplies() {
        let store = CaptionStore()
        let echoID = UUID()
        store.upsert(
            source: .system,
            speaker: "系统音频",
            event: TranscriptEvent(segmentID: echoID, text: "好的，没有问题，听得到吗？", isFinal: true, language: .chinese),
            target: .english
        )

        #expect(store.isLikelyEcho("没有问题", language: .chinese))
        #expect(store.isLikelyEcho("听得到吗", language: .chinese))
        #expect(!store.isLikelyEcho("好的", language: .chinese))
        #expect(!store.isLikelyEcho("没问题", language: .chinese))
    }

    private func upsert(_ text: String, id: UUID, isFinal: Bool, in store: CaptionStore) {
        let event = TranscriptEvent(segmentID: id, text: text, isFinal: isFinal, language: .english)
        store.upsert(source: .system, speaker: "Speaker", event: event, target: .chinese)
    }
}
