import CoreGraphics
import Foundation
import Testing
@testable import EchoLens

struct OverlayLayoutTests {
    @MainActor
    @Test func subtitleDraggingIsAvailableUntilPinnedOrBrowsingHistory() throws {
        let suite = "EchoLensTests.OverlayLayout.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = AppState(defaults: defaults)
        state.displayMode = .subtitleBar
        #expect(state.canDragSubtitleBar)

        state.subtitlePinned = true
        #expect(!state.canDragSubtitleBar)

        state.subtitlePinned = false
        state.subtitleInteractive = true
        #expect(!state.canDragSubtitleBar)

        state.subtitleInteractive = false
        state.displayMode = .danmaku
        #expect(!state.canDragSubtitleBar)
    }

    @MainActor
    @Test func pinnedSubtitlePanelWaitsForCaptionsUnlessExplicitlyOpened() throws {
        let suite = "EchoLensTests.OverlayVisibility.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = AppState(defaults: defaults)
        state.displayMode = .subtitleBar
        state.subtitlePinned = true
        #expect(!state.keepsSubtitlePanelVisible)

        state.isRunning = true
        state.subtitleHoverActive = true
        state.optionHoverUnlocked = true
        #expect(!state.keepsSubtitlePanelVisible)
        state.subtitleHoverActive = false
        state.optionHoverUnlocked = false

        state.subtitleInteractive = true
        #expect(state.keepsSubtitlePanelVisible)
        state.subtitleInteractive = false
        state.isLayoutEditing = true
        #expect(state.keepsSubtitlePanelVisible)
        state.isLayoutEditing = false

        state.captions.upsert(
            source: .microphone,
            speaker: AudioSource.microphone.defaultSpeakerName,
            event: TranscriptEvent(segmentID: UUID(), text: "Good morning", isFinal: false, language: .english),
            target: .chinese
        )
        #expect(state.keepsSubtitlePanelVisible)
        state.captions.clear()
        #expect(!state.keepsSubtitlePanelVisible)
    }

    @Test func heightHandleKeepsTheWidthAndTopEdge() {
        let frame = CGRect(x: 150, y: 100, width: 600, height: 220)
        let screen = CGRect(x: 0, y: 0, width: 1200, height: 800)

        let resized = OverlayLayoutMath.resizedSubtitleFrame(
            from: frame,
            delta: CGSize(width: 50, height: -80),
            heightOnly: true,
            inside: screen
        )

        #expect(resized == CGRect(x: 150, y: 20, width: 600, height: 300))
        #expect(resized.maxY == frame.maxY)
    }

    @Test func heightHandleStopsAtTheScreenBottomWithoutMovingTheTop() {
        let frame = CGRect(x: 100, y: -80, width: 480, height: 200)
        let screen = CGRect(x: 0, y: -120, width: 1200, height: 800)

        let resized = OverlayLayoutMath.resizedSubtitleFrame(
            from: frame,
            delta: CGSize(width: 1000, height: -1000),
            heightOnly: true,
            inside: screen
        )

        #expect(resized == CGRect(x: 100, y: -112, width: 480, height: 232))
        #expect(resized.maxY == frame.maxY)
    }

    @Test func cornerHandleStillChangesBothDimensionsAndClampsToTheScreen() {
        let frame = CGRect(x: 700, y: 100, width: 400, height: 180)
        let screen = CGRect(x: 0, y: 0, width: 1200, height: 800)

        let resized = OverlayLayoutMath.resizedSubtitleFrame(
            from: frame,
            delta: CGSize(width: 800, height: -800),
            inside: screen
        )

        #expect(resized == CGRect(x: 88, y: 8, width: 1104, height: 400))
    }
}
