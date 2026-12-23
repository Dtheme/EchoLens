import CoreGraphics
import Foundation
import Testing
@testable import EchoLens

struct OverlayLayoutTests {
    @MainActor
    @Test func subtitleContentPassesThroughMouseEventsUntilEditingOrBrowsingHistory() throws {
        let suite = "EchoLensTests.OverlayLayout.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = AppState(defaults: defaults)
        state.displayMode = .subtitleBar
        #expect(state.canDragSubtitleBar)
        #expect(!state.subtitleContentAcceptsMouse)

        state.subtitleHoverActive = true
        #expect(!state.subtitleContentAcceptsMouse)

        state.subtitlePinned = true
        #expect(!state.canDragSubtitleBar)
        #expect(!state.subtitleContentAcceptsMouse)

        state.subtitlePinned = false
        state.isLayoutEditing = true
        #expect(state.canDragSubtitleBar)
        #expect(state.subtitleContentAcceptsMouse)

        state.isLayoutEditing = false
        state.optionHoverUnlocked = true
        #expect(!state.canDragSubtitleBar)
        #expect(state.subtitleContentAcceptsMouse)

        state.optionHoverUnlocked = false
        state.subtitleInteractive = true
        #expect(!state.canDragSubtitleBar)
        #expect(state.subtitleContentAcceptsMouse)

        state.displayMode = .danmaku
        #expect(!state.canDragSubtitleBar)
        #expect(!state.subtitleContentAcceptsMouse)
    }

    @MainActor
    @Test func subtitleHandleFollowsTheTopLeftAndStaysClearOfTheToolbar() {
        let screen = CGRect(x: -1440, y: 40, width: 1440, height: 860)
        let content = CGRect(x: -1120, y: 100, width: 800, height: 130)
        let frames = OverlayLayoutMath.subtitleControlFrames(for: content, inside: screen, showsHandle: true)
        #expect(frames.handle.minX == content.minX)
        #expect(frames.handle.midY > content.maxY)
        #expect(frames.toolbar.maxX == content.maxX)
        #expect(frames.toolbar.minY >= content.maxY)

        for y in [48, 400, 762] {
            let narrow = CGRect(x: -360, y: y, width: 348, height: 130)
            let controls = OverlayLayoutMath.subtitleControlFrames(for: narrow, inside: screen, showsHandle: true)
            #expect(screen.contains(controls.handle))
            #expect(screen.contains(controls.toolbar))
            #expect(!controls.handle.intersects(controls.toolbar))
            #expect(!narrow.intersects(controls.toolbar))
        }

        let nearDock = CGRect(x: -1100, y: -20, width: 800, height: 56)
        let low = OverlayLayoutMath.subtitleControlFrames(for: nearDock, inside: screen, showsHandle: true)
        #expect(screen.contains(low.handle))
        #expect(screen.contains(low.toolbar))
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
