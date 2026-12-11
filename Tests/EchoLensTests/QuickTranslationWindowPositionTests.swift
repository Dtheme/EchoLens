import CoreGraphics
import Foundation
import Testing
@testable import EchoLens

struct QuickTranslationWindowPositionTests {
    @Test func remembersDisplayRelativeTopLeftWhenWindowSizeChanges() throws {
        let visibleFrame = CGRect(x: -1_440, y: 20, width: 1_440, height: 900)
        let windowFrame = CGRect(x: -1_200, y: 420, width: 620, height: 220)
        let position = try #require(QuickTranslationWindowPosition(windowFrame: windowFrame,
                                                                     visibleFrame: visibleFrame,
                                                                     displayID: 8))

        #expect(position.displayID == 8)
        #expect(position.origin(visibleFrame: visibleFrame, windowSize: windowFrame.size) == windowFrame.origin)
        #expect(position.origin(visibleFrame: visibleFrame, windowSize: CGSize(width: 620, height: 56))
                == CGPoint(x: -1_200, y: 584))

        let movedDisplay = visibleFrame.offsetBy(dx: 1_440, dy: 200)
        #expect(position.origin(visibleFrame: movedDisplay, windowSize: windowFrame.size)
                == CGPoint(x: 240, y: 620))
    }

    @Test func restoresWindowWithinASmallerVisibleFrame() throws {
        let position = try #require(QuickTranslationWindowPosition(
            windowFrame: CGRect(x: 800, y: 100, width: 500, height: 150),
            visibleFrame: CGRect(x: 0, y: 0, width: 1_400, height: 900),
            displayID: 1
        ))
        let smallerVisibleFrame = CGRect(x: -800, y: 40, width: 800, height: 620)

        #expect(position.origin(visibleFrame: smallerVisibleFrame, windowSize: CGSize(width: 500, height: 260))
                == CGPoint(x: -500, y: 40))
        #expect(position.origin(visibleFrame: smallerVisibleFrame, windowSize: CGSize(width: 900, height: 700))
                == smallerVisibleFrame.origin)
    }

    @Test func encodesAndRestoresTheLastPositionFromIsolatedPreferences() throws {
        let suite = "EchoLensTests.QuickTranslationWindowPosition.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let position = try #require(QuickTranslationWindowPosition(
            windowFrame: CGRect(x: 80, y: 90, width: 620, height: 56),
            visibleFrame: CGRect(x: 0, y: 0, width: 900, height: 600),
            displayID: 3
        ))

        position.save(to: defaults)
        #expect(QuickTranslationWindowPosition.load(from: defaults) == position)

        defaults.removePersistentDomain(forName: suite)
        #expect(QuickTranslationWindowPosition.load(from: defaults) == nil)
    }
}
