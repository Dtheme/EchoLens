import AppKit
import SwiftUI

// MARK: - Speaker Color Presets

extension SpeakerColorPreset {
    private static let detectedSpeakerPalette: [Self] = [.purple, .emerald, .coral, .indigo, .cyan, .pink, .blue, .amber]

    static func forDetectedSpeaker(_ speaker: CaptionSpeaker?, fallback: Self) -> Self {
        guard let ordinal = speaker?.ordinal, ordinal > 0 else { return fallback }
        return detectedSpeakerPalette[(ordinal - 1) % detectedSpeakerPalette.count]
    }

    var color: Color {
        switch self {
        case .blue:    return Color(red: 10.0 / 255.0, green: 132.0 / 255.0, blue: 255.0 / 255.0)  // #0A84FF
        case .cyan:    return Color(red: 50.0 / 255.0, green: 173.0 / 255.0, blue: 230.0 / 255.0)  // #32ADE6
        case .indigo:  return Color(red: 94.0 / 255.0, green: 92.0 / 255.0, blue: 230.0 / 255.0)   // #5E5CE6
        case .purple:  return Color(red: 191.0 / 255.0, green: 90.0 / 255.0, blue: 242.0 / 255.0)  // #BF5AF2
        case .amber:   return Color(red: 255.0 / 255.0, green: 179.0 / 255.0, blue: 64.0 / 255.0)  // #FFB340
        case .emerald: return Color(red: 48.0 / 255.0, green: 209.0 / 255.0, blue: 88.0 / 255.0)   // #30D158
        case .coral:   return Color(red: 255.0 / 255.0, green: 105.0 / 255.0, blue: 97.0 / 255.0)  // #FF6961
        case .pink:    return Color(red: 255.0 / 255.0, green: 55.0 / 255.0, blue: 95.0 / 255.0)   // #FF375F
        }
    }

    var badgeTint: Color {
        color.opacity(0.16)
    }

    private static let blueBadgeForeground = adaptiveInk(light: (0, 108, 230), dark: (10, 132, 255))
    private static let cyanBadgeForeground = adaptiveInk(light: (0, 122, 166), dark: (50, 173, 230))
    private static let indigoBadgeForeground = adaptiveInk(light: (72, 70, 200), dark: (125, 122, 255))
    private static let purpleBadgeForeground = adaptiveInk(light: (152, 50, 206), dark: (191, 90, 242))
    private static let amberBadgeForeground = adaptiveInk(light: (184, 110, 0), dark: (255, 179, 64))
    private static let emeraldBadgeForeground = adaptiveInk(light: (22, 142, 54), dark: (48, 209, 88))
    private static let coralBadgeForeground = adaptiveInk(light: (212, 62, 54), dark: (255, 105, 97))
    private static let pinkBadgeForeground = adaptiveInk(light: (210, 28, 68), dark: (255, 55, 95))

    /// Adaptive ink color for speaker badges on system surfaces (MenuBar, History).
    var badgeForeground: Color {
        switch self {
        case .blue:    return Self.blueBadgeForeground
        case .cyan:    return Self.cyanBadgeForeground
        case .indigo:  return Self.indigoBadgeForeground
        case .purple:  return Self.purpleBadgeForeground
        case .amber:   return Self.amberBadgeForeground
        case .emerald: return Self.emeraldBadgeForeground
        case .coral:   return Self.coralBadgeForeground
        case .pink:    return Self.pinkBadgeForeground
        }
    }

    /// Deep saturated ink guaranteed to remain crisp on `.lightGlass` regardless of macOS system appearance.
    var lightSurfaceInk: Color {
        switch self {
        case .blue:    return Color(red: 0.0 / 255.0, green: 102.0 / 255.0, blue: 224.0 / 255.0)
        case .cyan:    return Color(red: 0.0 / 255.0, green: 115.0 / 255.0, blue: 158.0 / 255.0)
        case .indigo:  return Color(red: 68.0 / 255.0, green: 66.0 / 255.0, blue: 196.0 / 255.0)
        case .purple:  return Color(red: 145.0 / 255.0, green: 45.0 / 255.0, blue: 198.0 / 255.0)
        case .amber:   return Color(red: 159.0 / 255.0, green: 93.0 / 255.0, blue: 0)
        case .emerald: return Color(red: 18.0 / 255.0, green: 123.0 / 255.0, blue: 48.0 / 255.0)
        case .coral:   return Color(red: 204.0 / 255.0, green: 56.0 / 255.0, blue: 48.0 / 255.0)
        case .pink:    return Color(red: 204.0 / 255.0, green: 24.0 / 255.0, blue: 64.0 / 255.0)
        }
    }

    var darkSurfaceInk: Color {
        if self == .indigo { return Color(red: 125.0 / 255.0, green: 122.0 / 255.0, blue: 1) }
        return color
    }

    private static func adaptiveInk(
        light: (CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat)
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let (r, g, b) = isDark ? dark : light
            return NSColor(srgbRed: r / 255.0, green: g / 255.0, blue: b / 255.0, alpha: 1.0)
        })
    }
}

// MARK: - Subtitle Style

/// Complete visual styling bundle for `SubtitleCardView` and Settings preview.
struct SubtitleStyle: Equatable, Sendable {
    var theme: SubtitleTheme = .darkGlass
    var fontStyle: SubtitleFontStyle = .standard
    var alignment: SubtitleAlignment = .leading
    var textOrder: SubtitleTextOrder = .originalAbove
    var fontSize: Double
    var opacity: Double
    var textColorRGB: Int?
    var showOriginal: Bool = true
    var micColor: SpeakerColorPreset = .blue
    var systemColor: SpeakerColorPreset = .amber

    @MainActor
    init(from state: AppState, maxFontSize: Double? = nil) {
        self.theme = state.subtitleTheme
        self.fontStyle = state.subtitleFontStyle
        self.alignment = state.subtitleAlignment
        self.textOrder = state.subtitleTextOrder
        self.fontSize = maxFontSize.map { min(state.overlayFontSize, $0) } ?? state.overlayFontSize
        self.opacity = state.overlayOpacity
        self.textColorRGB = state.subtitleTextColorRGB
        self.showOriginal = state.showOriginalText
        self.micColor = state.micSpeakerColor
        self.systemColor = state.systemSpeakerColor
    }

    init(
        theme: SubtitleTheme = .darkGlass,
        fontStyle: SubtitleFontStyle = .standard,
        alignment: SubtitleAlignment = .leading,
        textOrder: SubtitleTextOrder = .originalAbove,
        fontSize: Double = SubtitleDefaults.fontSize,
        opacity: Double = SubtitleDefaults.backgroundOpacity,
        textColorRGB: Int? = nil,
        showOriginal: Bool = true,
        micColor: SpeakerColorPreset = .blue,
        systemColor: SpeakerColorPreset = .amber
    ) {
        self.theme = theme
        self.fontStyle = fontStyle
        self.alignment = alignment
        self.textOrder = textOrder
        self.fontSize = fontSize
        self.opacity = opacity
        self.textColorRGB = textColorRGB
        self.showOriginal = showOriginal
        self.micColor = micColor
        self.systemColor = systemColor
    }

    func speakerColor(for caption: Caption) -> SpeakerColorPreset {
        .forDetectedSpeaker(caption.detectedSpeaker, fallback: caption.source == .microphone ? micColor : systemColor)
    }

    var horizontalAlignment: HorizontalAlignment {
        alignment == .center ? .center : .leading
    }

    var textAlignment: TextAlignment {
        alignment == .center ? .center : .leading
    }

    var frameAlignment: Alignment {
        alignment == .center ? .center : .leading
    }
}

// MARK: - AudioSource Color Helpers

extension AudioSource {
    @MainActor
    var accentColor: Color {
        AppState.shared.speakerColor(for: self).color
    }

    @MainActor
    var badgeForeground: Color {
        AppState.shared.speakerColor(for: self).badgeForeground
    }

    @MainActor
    var badgeTint: Color {
        AppState.shared.speakerColor(for: self).badgeTint
    }

    var shortBadgeSymbol: String {
        switch self {
        case .microphone: return "mic.fill"
        case .system: return "waveform"
        }
    }
}

// MARK: - Shared Design Tokens

enum EchoTheme {
    static let subtitleCornerRadius: CGFloat = 18
    @MainActor static let popoverWidth: CGFloat = {
        let tools: [HotkeyManager.Action] = [.quickTranslation, .regionQuickTranslation, .documentTranslation, .translationHistory]
        let columnWidth = tools.map { tool in
            let title = (tool.title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium)])
            let keys = (tool.defaultShortcut.display as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)])
            return ceil(title.width + keys.width) + 42
        }.max() ?? 0
        return min(540, max(432, 2 * columnWidth + 56))
    }()

    static func spring(reduceMotion: Bool, duration: Double = 0.32, bounce: Double = 0.22) -> Animation {
        reduceMotion
            ? .easeInOut(duration: 0.16)
            : .spring(duration: duration, bounce: bounce)
    }

    static func gentleEase(reduceMotion: Bool, duration: Double = 0.22) -> Animation {
        reduceMotion ? .linear(duration: 0.08) : .easeInOut(duration: duration)
    }
}

// MARK: - Formatting Helpers

enum EchoFormatters {
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private static let shortDateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    private static let hourMinuteFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f
    }()

    private static let fileTimestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return f
    }()

    static func timeString(from date: Date) -> String {
        timeFormatter.string(from: date)
    }

    static func dateTimeString(from date: Date) -> String {
        dateTimeFormatter.string(from: date)
    }

    static func shortDateTimeString(from date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return L10n.tr("今天 %@", hourMinuteFormatter.string(from: date))
        }
        if Calendar.current.isDateInYesterday(date) {
            return L10n.tr("昨天 %@", hourMinuteFormatter.string(from: date))
        }
        return shortDateTimeFormatter.string(from: date)
    }

    static func fileTimestampString(from date: Date) -> String {
        fileTimestampFormatter.string(from: date)
    }

    static func durationString(from start: Date, to end: Date?) -> String {
        let endTime = end ?? Date()
        let totalSeconds = max(0, Int(endTime.timeIntervalSince(start)))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return L10n.tr("%@小时%@分", "\(hours)", "\(minutes)")
        }
        if minutes > 0 {
            return L10n.tr("%@分%@秒", "\(minutes)", "\(seconds)")
        }
        return L10n.tr("%@秒", "\(seconds)")
    }
}

// MARK: - Screen Helpers

extension NSScreen {
    var displayID: UInt32? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    static func targetScreen(for screenID: UInt32?) -> NSScreen? {
        if let screenID,
           let matched = NSScreen.screens.first(where: { $0.displayID == screenID }) {
            return matched
        }
        return NSScreen.screens.first
    }
}
