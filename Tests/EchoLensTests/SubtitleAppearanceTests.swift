import Foundation
import Testing
@testable import EchoLens

@MainActor
struct SubtitleAppearanceTests {
    @Test func reducedTransparencyRespectsExplicitlyHiddenBackground() {
        #expect(SubtitleThemePalette.backgroundStrength(0, reduceTransparency: true) == 0)
        #expect(SubtitleThemePalette.backgroundStrength(0.5, reduceTransparency: true) == 1)
        #expect(SubtitleThemePalette.backgroundStrength(0.5, reduceTransparency: false) == 0.5)
        #expect(SubtitleThemePalette.backgroundStrength(-0.1, reduceTransparency: false) == 0)
        #expect(SubtitleThemePalette.backgroundStrength(1.1, reduceTransparency: false) == 1)
    }

    @Test func transparentBackgroundAndBlackTextSurviveReload() throws {
        let suite = "EchoLensTests.SubtitleAppearance.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let state = AppState(defaults: defaults)
        #expect(state.overlayFontSize == 24)
        #expect(state.overlayOpacity == 0.5)
        #expect(SubtitleStyle().fontSize == 24)
        #expect(SubtitleStyle().opacity == 0.5)
        #expect(state.subtitleTextColorRGB == nil)

        state.overlayFontSize = 31
        state.overlayOpacity = 0
        state.subtitleTextColorRGB = 0

        let restored = AppState(defaults: defaults)
        #expect(SubtitleStyle(from: restored).fontSize == 31)
        #expect(SubtitleStyle(from: restored).opacity == 0)
        #expect(SubtitleStyle(from: restored).textColorRGB == 0)

        restored.subtitleTextColorRGB = nil
        #expect(AppState(defaults: defaults).subtitleTextColorRGB == nil)
    }
}
