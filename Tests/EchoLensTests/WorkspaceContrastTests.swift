import AppKit
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct WorkspaceContrastTests {
    @Test func textContrastsWithItsCompositedBackground() throws {
        for name in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            let increased = name == .accessibilityHighContrastAqua || name == .accessibilityHighContrastDarkAqua
            let detail = EchoPanelPalette.secondaryText(increased ? .increased : .standard)
            appearance.performAsCurrentDrawingAppearance {
                let surface = rgb(EchoPanelPalette.surface)
                let module = rgb(EchoPanelPalette.module, over: surface)
                let selected = rgb(EchoPanelPalette.selectionFill, over: module)
                let console = rgb(EchoPanelPalette.console, over: surface)
                let accentWash = rgb(HistoryPalette.accentWash)
                let samples: [(String, Color, [CGFloat])] = [
                    ("placeholder", EchoPanelPalette.placeholderInk, surface),
                    ("description", EchoPanelPalette.detailInk, module),
                    ("selected description", detail, selected),
                    ("selected key", EchoPanelPalette.shortcutInk, selected),
                    ("console", EchoPanelPalette.consoleInk, console),
                    ("accent", EchoPanelPalette.liveDot, module),
                    ("warning", EchoPanelPalette.warning, module),
                    ("history description", detail, accentWash),
                    ("history accent", HistoryPalette.accent, accentWash),
                    ("action", EchoPanelPalette.primaryInk, rgb(EchoPanelPalette.primaryFill)),
                ]
                for (label, color, background) in samples {
                    let ink = luminance(rgb(color, over: background))
                    let paper = luminance(background)
                    let ratio = (max(ink, paper) + 0.05) / (min(ink, paper) + 0.05)
                    #expect(ratio >= 4.5, "\(name.rawValue) \(label)")
                    if label == "selected description", increased {
                        #expect(ratio >= 7, "\(name.rawValue) \(label)")
                    }
                }
            }
        }
    }

    private func rgb(_ color: Color, over base: [CGFloat] = [0, 0, 0]) -> [CGFloat] {
        guard let srgb = NSColor(color).usingColorSpace(.sRGB) else {
            Issue.record("sRGB conversion failed")
            return base
        }
        let alpha = srgb.alphaComponent
        return zip([srgb.redComponent, srgb.greenComponent, srgb.blueComponent], base).map {
            $0 * alpha + $1 * (1 - alpha)
        }
    }

    private func luminance(_ channels: [CGFloat]) -> CGFloat {
        let linear = channels.map { $0 < 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
    }
}
