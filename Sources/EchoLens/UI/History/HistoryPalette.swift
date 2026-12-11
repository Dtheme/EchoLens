import AppKit
import SwiftUI

enum HistoryPalette {
    static let canvas = adaptive(light: 0xECEDE7, dark: 0x222625)
    static let rail = adaptive(light: 0xF0F0E9, dark: 0x292D2B)
    static let paper = adaptive(light: 0xFAF9F3, dark: 0x303432)
    static let ink = EchoPanelPalette.consoleTitle
    static let sourceInk = EchoPanelPalette.consoleInk
    static let muted = EchoPanelPalette.detailInk
    static let line = adaptive(light: 0xD9DCD2, dark: 0x434A44)
    static let accent = EchoPanelPalette.liveDot
    static let accentWash = adaptive(light: 0xDEE8DC, dark: 0x394941)
    static let editorFill = adaptive(light: 0xEFF1E9, dark: 0x363E38)
    static let editorCaret = EchoPanelPalette.liveDot
    static let revisionWash = adaptive(light: 0xE5EFE8, dark: 0x303D35)
    /// Bookmark ribbon for starred utterances (same family as the amber speaker ink).
    static let bookmark = adaptive(light: 0x9E6B1E, dark: 0xE7BA75)
    static let bookmarkWash = adaptive(light: 0xF3EADB, dark: 0x3A3226)

    private static let blueSpeakerInk = adaptive(light: 0x245899, dark: 0x9ABDFA)
    private static let cyanSpeakerInk = adaptive(light: 0x126176, dark: 0x81CFE5)
    private static let indigoSpeakerInk = adaptive(light: 0x493E97, dark: 0xB9ABF8)
    private static let purpleSpeakerInk = adaptive(light: 0x6F3A8C, dark: 0xD7ABEA)
    private static let amberSpeakerInk = adaptive(light: 0x79531E, dark: 0xE7BA75)
    private static let emeraldSpeakerInk = adaptive(light: 0x2F624D, dark: 0x95D6AE)
    private static let coralSpeakerInk = adaptive(light: 0x8F483B, dark: 0xF1AA9D)
    private static let pinkSpeakerInk = adaptive(light: 0x8D4162, dark: 0xF0B1CB)

    static func speakerInk(_ preset: SpeakerColorPreset) -> Color {
        switch preset {
        case .blue: blueSpeakerInk
        case .cyan: cyanSpeakerInk
        case .indigo: indigoSpeakerInk
        case .purple: purpleSpeakerInk
        case .amber: amberSpeakerInk
        case .emerald: emeraldSpeakerInk
        case .coral: coralSpeakerInk
        case .pink: pinkSpeakerInk
        }
    }

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        })
    }
}
