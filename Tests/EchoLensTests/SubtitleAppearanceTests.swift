import Foundation
import Testing
@testable import EchoLens

@MainActor
struct SubtitleAppearanceTests {
    @Test func invalidSavedAudioAndOverlayNumbersCannotReachIntegerFieldsOrLayout() throws {
        let suite = "EchoLens.Settings.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Double.nan, forKey: "echoSuppression")
        defaults.set(-Double.infinity, forKey: "overlayFontSize")
        defaults.set(2.0, forKey: "overlayOpacity")
        defaults.set(Double.nan, forKey: "subtitleAutoHideSeconds")
        defaults.set(Double.infinity, forKey: "danmakuSpeed")
        defaults.set(Int.max, forKey: "danmakuLanes")
        let first = AppState(defaults: defaults)
        #expect(first.echoSuppression == 0.6)
        #expect(first.overlayFontSize == SubtitleDefaults.fontSize)
        #expect(first.overlayOpacity == 1)
        #expect(first.subtitleAutoHideSeconds == 6)
        #expect(first.danmakuSpeed == 140)
        #expect(first.danmakuLanes == 10)
        defaults.set(-2.0, forKey: "echoSuppression")
        defaults.set(199.0, forKey: "overlayFontSize")
        defaults.set(0.0, forKey: "overlayOpacity")
        defaults.set(0, forKey: "danmakuLanes")
        defaults.set(-100.0, forKey: "danmakuSpeed")
        let second = AppState(defaults: defaults)
        #expect(second.echoSuppression == 0 && second.overlayFontSize == 42)
        #expect(second.overlayOpacity == 0)
        #expect(second.danmakuLanes == 2 && second.danmakuSpeed == 60)
    }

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
