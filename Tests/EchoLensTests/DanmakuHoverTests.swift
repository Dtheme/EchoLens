import Foundation
import Testing
@testable import EchoLens

@MainActor
struct DanmakuHoverTests {
    private let width: CGFloat = 320
    private let speed: Double = 320

    @Test func changingSpeedPreservesPositionAndOnlyAffectsFutureTravel() throws {
        let caption = makeCaption()
        let store = DanmakuStore()
        defer { store.reset() }

        func sync(at time: TimeInterval, speed: Double) {
            store.sync(captions: [caption], screenWidth: width, speed: speed, lanes: 2,
                       showOriginal: true, fontSize: 26, fontStyle: .standard, now: time)
        }
        sync(at: 100, speed: 60)
        sync(at: 102, speed: 320)
        store.pruneOffscreen(screenWidth: width, speed: 320, reduceMotion: false, now: 102)
        let fast = try #require(store.bullets.first)
        #expect(fast.leadingEdge(at: 102, screenWidth: width, speed: 320) == 200)
        #expect(fast.leadingEdge(at: 102.5, screenWidth: width, speed: 320) == 40)

        sync(at: 102.5, speed: 80)
        let slow = try #require(store.bullets.first)
        #expect(slow.leadingEdge(at: 102.5, screenWidth: width, speed: 80) == 40)
        #expect(slow.leadingEdge(at: 103, screenWidth: width, speed: 80) == 0)

        store.pruneOffscreen(screenWidth: width, speed: 80, reduceMotion: true, now: 106.5)
        #expect(store.bullets.count == 1)
        store.pruneOffscreen(screenWidth: width, speed: 80, reduceMotion: true, now: 106.6)
        #expect(store.bullets.isEmpty)
    }

    @Test func rollingHistoryBoundsDeduplicationWithoutReplayingRetainedCaptions() {
        let retained = makeCaption()
        let store = makeStore(with: [retained])
        defer { store.reset() }
        for _ in 0..<150 {
            store.pruneOffscreen(screenWidth: width, speed: speed, reduceMotion: false,
                                 now: Date.timeIntervalSinceReferenceDate + 10)
            let next = makeCaption()
            store.sync(captions: [retained, next], screenWidth: width, speed: speed, lanes: 2,
                       showOriginal: true, fontSize: 26, fontStyle: .standard)
            #expect(store.bullets.map(\.id) == [next.id])
        }
        #expect(store.seenFinalIDs.count <= 41)
        #expect(store.seenFinalIDs.contains(retained.id))
    }

    @Test func hoveringPausesTheBulletAndLeavingResumesFromTheSamePosition() throws {
        let caption = makeCaption()
        let store = makeStore(with: [caption])
        defer { store.reset() }
        store.setHoveredBullet(caption.id)
        let paused = try #require(store.bullets.first)
        let now = Date.timeIntervalSinceReferenceDate
        let pausedX = paused.leadingEdge(at: now, screenWidth: width, speed: speed)

        #expect(store.hoveredID == caption.id)
        #expect(paused.leadingEdge(at: now + 1, screenWidth: width, speed: speed) == pausedX)
        #expect(paused.leadingEdge(at: now + 1, screenWidth: width, speed: 80) == pausedX)

        let resumeSpeed = 80.0
        store.sync(captions: [caption], screenWidth: width, speed: resumeSpeed, lanes: 2,
                   showOriginal: true, fontSize: 26, fontStyle: .standard)
        let beforeResume = Date.timeIntervalSinceReferenceDate
        store.setHoveredBullet(nil)
        let afterResume = Date.timeIntervalSinceReferenceDate
        let resumed = try #require(store.bullets.first)
        let resumedX = resumed.leadingEdge(at: afterResume, screenWidth: width, speed: resumeSpeed)

        #expect(store.hoveredID == nil)
        #expect(resumed.leadingEdge(at: beforeResume, screenWidth: width, speed: resumeSpeed) >= pausedX - 0.001)
        #expect(resumedX <= pausedX + 1)
        #expect(resumed.leadingEdge(at: afterResume + 1, screenWidth: width, speed: resumeSpeed) < resumedX)
    }

    @Test func aPinnedBulletSurvivesTheEndOfHoverAndOffscreenPruning() throws {
        let pinned = makeCaption()
        let passing = makeCaption()
        let store = makeStore(with: [pinned, passing])
        defer { store.reset() }

        store.setHoveredBullet(pinned.id)
        store.togglePin(for: pinned.id)
        store.setHoveredBullet(nil)
        store.pruneOffscreen(screenWidth: width, speed: speed, reduceMotion: false,
                            now: Date.timeIntervalSinceReferenceDate + 2)

        #expect(store.hoveredID == nil)
        #expect(store.pinnedID == pinned.id)
        #expect(store.bullets.map(\.id) == [pinned.id])
        let remaining = try #require(store.bullets.first)
        let now = Date.timeIntervalSinceReferenceDate
        #expect(remaining.elapsed(at: now + 1) == remaining.elapsed(at: now))

        let screenSize = CGSize(width: width, height: 800)
        let frame = try #require(store.bulletFrame(for: pinned.id, screenSize: screenSize, speed: speed,
                                                   lanes: 2, reduceMotion: true))
        let selected = store.bullet(at: CGPoint(x: frame.midX, y: frame.midY), screenSize: screenSize,
                                    speed: speed, lanes: 2, reduceMotion: true)
        #expect(selected?.id == pinned.id)
    }

    @Test func pinningAnotherBulletReleasesThePreviousPin() throws {
        let first = makeCaption()
        let second = makeCaption()
        let store = makeStore(with: [first, second])
        defer { store.reset() }

        store.setHoveredBullet(first.id)
        store.togglePin(for: first.id)
        store.setHoveredBullet(second.id)
        store.togglePin(for: second.id)

        let previous = try #require(store.bullets.first(where: { $0.id == first.id }))
        let current = try #require(store.bullets.first(where: { $0.id == second.id }))
        let now = Date.timeIntervalSinceReferenceDate
        #expect(store.pinnedID == second.id)
        #expect(previous.elapsed(at: now + 1) > previous.elapsed(at: now))
        #expect(current.elapsed(at: now + 1) == current.elapsed(at: now))

        store.togglePin(for: second.id)
        let stillHovered = try #require(store.bullets.first(where: { $0.id == second.id }))
        #expect(store.pinnedID == nil)
        #expect(stillHovered.elapsed(at: now + 1) == stillHovered.elapsed(at: now))
    }

    @Test func speakerAttributionUpdatesAnExistingBulletAndItsHitArea() throws {
        var caption = makeCaption()
        let store = makeStore(with: [caption])
        defer { store.reset() }
        let original = try #require(store.bullets.first)
        #expect(original.speakerLabel == nil)
        store.togglePin(for: caption.id)

        let speaker = CaptionSpeaker(ordinal: 2)
        caption.detectedSpeaker = speaker
        store.sync(captions: [caption], screenWidth: width, speed: speed, lanes: 2,
                   showOriginal: true, fontSize: 26, fontStyle: .standard)

        let updated = try #require(store.bullets.first)
        #expect(store.bullets.count == 1)
        #expect(store.pinnedID == caption.id)
        #expect(updated.speakerLabel == speaker.name)
        #expect(updated.estimatedWidth > original.estimatedWidth)
    }

    @Test func detectedSpeakerColorsStayStableAcrossCaptureSources() {
        let first = CaptionSpeaker(ordinal: 1)
        let second = CaptionSpeaker(ordinal: 2)
        let third = CaptionSpeaker(ordinal: 3)

        #expect(SpeakerColorPreset.forDetectedSpeaker(first, fallback: .blue) == .purple)
        #expect(SpeakerColorPreset.forDetectedSpeaker(first, fallback: .amber) == .purple)
        #expect(SpeakerColorPreset.forDetectedSpeaker(second, fallback: .amber) == .emerald)
        #expect(SpeakerColorPreset.forDetectedSpeaker(third, fallback: .amber) == .coral)
        #expect(SpeakerColorPreset.forDetectedSpeaker(nil, fallback: .amber) == .amber)
    }

    @Test func anOverlapSupplementOnlyUsesAnAvailableLane() {
        let original = makeCaption()
        var supplement = makeCaption()
        supplement.overlapSupplement = true
        let store = DanmakuStore()
        defer { store.reset() }

        store.sync(captions: [original, supplement], screenWidth: width, speed: speed, lanes: 1,
                   showOriginal: true, fontSize: 26, fontStyle: .standard)
        #expect(store.bullets.map(\.id) == [original.id])
        store.sync(captions: [original, supplement], screenWidth: width, speed: speed, lanes: 2,
                   showOriginal: true, fontSize: 26, fontStyle: .standard)
        #expect(store.bullets.map(\.id) == [original.id, supplement.id])
    }

    @Test func onHasBulletsChangedTransitionsAcrossSpawnPruneAndPin() throws {
        let store = DanmakuStore()
        defer { store.reset() }

        var transitions: [Bool] = []
        store.onHasBulletsChanged = { transitions.append($0) }

        let first = makeCaption()
        store.sync(captions: [first], screenWidth: width, speed: speed, lanes: 2,
                   showOriginal: true, fontSize: 26, fontStyle: .standard)
        #expect(transitions == [true])

        let second = makeCaption()
        store.sync(captions: [first, second], screenWidth: width, speed: speed, lanes: 2,
                   showOriginal: true, fontSize: 26, fontStyle: .standard)
        #expect(transitions == [true])

        store.togglePin(for: first.id)
        store.pruneOffscreen(screenWidth: width, speed: speed, reduceMotion: false,
                             now: Date.timeIntervalSinceReferenceDate + 10)
        #expect(store.bullets.map(\.id) == [first.id])
        #expect(transitions == [true])

        store.togglePin(for: first.id)
        store.pruneOffscreen(screenWidth: width, speed: speed, reduceMotion: false,
                             now: Date.timeIntervalSinceReferenceDate + 20)
        #expect(store.bullets.isEmpty)
        #expect(transitions == [true, false])
    }

    @Test func syncSkipsUnchangedUpdatedAtAndUpdatesWhenTranslationOrTimestampChanges() throws {
        let baseDate = Date(timeIntervalSinceReferenceDate: 1_000_000)
        var caption = Caption(
            id: UUID(),
            source: .system,
            speaker: "Speaker",
            original: "Hi",
            translation: nil,
            translationEngine: nil,
            sourceLanguage: .english,
            targetLanguage: .chinese,
            isFinal: true,
            startedAt: baseDate,
            updatedAt: baseDate
        )
        let store = makeStore(with: [caption])
        defer { store.reset() }

        let initial = try #require(store.bullets.first)
        #expect(initial.updatedAt == baseDate)

        caption.original = "Hi with stale timestamp that should be skipped"
        store.sync(captions: [caption], screenWidth: width, speed: speed, lanes: 2,
                   showOriginal: true, fontSize: 26, fontStyle: .standard)
        let skipped = try #require(store.bullets.first)
        #expect(skipped.original == "Hi")
        #expect(skipped.estimatedWidth == initial.estimatedWidth)

        let updatedDate = baseDate.addingTimeInterval(1)
        caption.original = "Hi"
        caption.translation = "你好，这是一个更长的译文内容"
        caption.updatedAt = updatedDate
        store.sync(captions: [caption], screenWidth: width, speed: speed, lanes: 2,
                   showOriginal: true, fontSize: 26, fontStyle: .standard)
        let updated = try #require(store.bullets.first)
        #expect(updated.updatedAt == updatedDate)
        #expect(updated.translation == "你好，这是一个更长的译文内容")
        #expect(updated.estimatedWidth > initial.estimatedWidth)
    }

    @Test func shortDateTimeStringFormatsTodayAndYesterdayWithoutCorruption() throws {
        let calendar = Calendar.current
        let now = Date()
        let todayText = EchoFormatters.shortDateTimeString(from: now)
        #expect(todayText.hasPrefix("今天 "))
        let todayParts = todayText.dropFirst("今天 ".count).split(separator: ":", omittingEmptySubsequences: false)
        #expect(todayParts.count == 2)
        #expect(todayParts.allSatisfy { $0.count == 2 && $0.allSatisfy { ch in ch.isASCII && ch.isNumber } })

        let yesterday = try #require(calendar.date(byAdding: .day, value: -1, to: now))
        let yesterdayText = EchoFormatters.shortDateTimeString(from: yesterday)
        #expect(yesterdayText.hasPrefix("昨天 "))
        let yesterdayParts = yesterdayText.dropFirst("昨天 ".count).split(separator: ":", omittingEmptySubsequences: false)
        #expect(yesterdayParts.count == 2)
        #expect(yesterdayParts.allSatisfy { $0.count == 2 && $0.allSatisfy { ch in ch.isASCII && ch.isNumber } })
    }

    private func makeStore(with captions: [Caption]) -> DanmakuStore {
        let store = DanmakuStore()
        store.sync(captions: captions, screenWidth: width, speed: speed, lanes: 2,
                   showOriginal: true, fontSize: 26, fontStyle: .standard)
        return store
    }

    private func makeCaption() -> Caption {
        let now = Date()
        return Caption(id: UUID(), source: .system, speaker: "Speaker", original: "A", translation: nil,
                       translationEngine: nil, sourceLanguage: .english, targetLanguage: .chinese,
                       isFinal: true, startedAt: now, updatedAt: now)
    }
}
