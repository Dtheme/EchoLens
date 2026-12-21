import AppKit
import SwiftUI

extension SubtitleFontStyle {
    var swiftUIDesign: Font.Design {
        switch self {
        case .standard: return .default
        case .rounded: return .rounded
        case .serif: return .serif
        }
    }

    func nativeFont(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let systemFont = NSFont.systemFont(ofSize: size, weight: weight)
        let design: NSFontDescriptor.SystemDesign

        switch self {
        case .standard: return systemFont
        case .rounded: design = .rounded
        case .serif: design = .serif
        }

        guard let descriptor = systemFont.fontDescriptor.withDesign(design) else { return systemFont }
        return NSFont(descriptor: descriptor, size: size) ?? systemFont
    }
}

struct SubtitleThemePalette {
    let theme: SubtitleTheme
    var textColorRGB: Int? = nil

    var isLight: Bool { theme == .lightGlass }

    private let warmWhite = Color(red: 0.96, green: 0.947, blue: 0.917)
    private let ink = Color(red: 0.15, green: 0.17, blue: 0.18)

    private var customTextColor: Color? {
        textColorRGB.map { rgb in
            Color(.sRGB, red: Double(rgb >> 16 & 0xFF) / 255,
                  green: Double(rgb >> 8 & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
        }
    }

    func primaryTextColor(isFinal: Bool) -> Color {
        if let customTextColor { return customTextColor.opacity(isFinal ? 1 : 0.95) }
        if isLight { return ink.opacity(isFinal ? 1 : 0.9) }
        if theme == .highContrast { return .white }
        return warmWhite.opacity(isFinal ? 1 : 0.95)
    }

    func secondaryTextColor(isFinal: Bool) -> Color {
        if let customTextColor { return customTextColor.opacity(isFinal ? 0.84 : 0.78) }
        if theme == .highContrast { return .white }
        return (isLight ? ink : warmWhite).opacity(isFinal ? 0.94 : 0.88)
    }

    var metadataColor: Color {
        (isLight ? ink : warmWhite).opacity(0.90)
    }

    // Zero explicitly hides the background. Otherwise honor the system preference
    // at render time without overwriting the user's saved slider value.
    static func backgroundStrength(_ opacity: Double, reduceTransparency: Bool) -> Double {
        guard opacity > 0 else { return 0 }
        return reduceTransparency ? 1 : min(opacity, 1)
    }

    var dividerColor: Color {
        isLight ? .black.opacity(0.12) : .white.opacity(0.15)
    }

    var surfaceColor: Color {
        switch theme {
        case .lightGlass: return Color(red: 0.97, green: 0.956, blue: 0.924)
        case .darkGlass: return Color(red: 0.104, green: 0.121, blue: 0.133)
        case .highContrast: return Color(white: 0.035)
        case .cinematic: return Color(red: 0.10, green: 0.116, blue: 0.126)
        }
    }
}

struct SubtitleThemeBackground<Surface: InsettableShape>: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let theme: SubtitleTheme
    let opacity: Double
    let shape: Surface
    var showScrimForCinematic = false

    var body: some View {
        let strength = SubtitleThemePalette.backgroundStrength(opacity, reduceTransparency: reduceTransparency)
        let palette = SubtitleThemePalette(theme: theme)

        if strength > 0, theme != .cinematic || showScrimForCinematic {
            ZStack {
                if !reduceTransparency && (theme == .darkGlass || theme == .lightGlass) {
                    shape.fill(.regularMaterial)
                }

                shape.fill(palette.surfaceColor.opacity(surfaceOpacity))
                if theme != .cinematic {
                    shape.strokeBorder(palette.dividerColor, lineWidth: 1)
                }
            }
            .opacity(strength)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var surfaceOpacity: Double {
        if reduceTransparency || theme == .highContrast { return 1 }
        return theme == .cinematic ? 0.84 : 0.95
    }
}

struct SubtitleSpeakerLabel: View {
    let speaker: String
    let color: SpeakerColorPreset
    let palette: SubtitleThemePalette
    let showsNameInColor: Bool

    private var nameColor: Color {
        guard showsNameInColor else { return palette.metadataColor }
        return palette.isLight ? color.lightSurfaceInk : color.darkSurfaceInk
    }

    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(color.color)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)

            Text(speaker)
                .font(.system(size: 11, weight: showsNameInColor ? .medium : .regular))
                .foregroundStyle(nameColor)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }
}

struct SubtitleCaptionText: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let caption: Caption
    let style: SubtitleStyle
    let fontSize: CGFloat
    var lineLimit: Int? = nil

    private var palette: SubtitleThemePalette { SubtitleThemePalette(theme: style.theme, textColorRGB: style.textColorRGB) }
    private var lineSpacing: CGFloat { max(2, round(fontSize * 0.12)) }

    private var textShadow: Color {
        guard style.textColorRGB == nil else { return .clear }
        let strength = SubtitleThemePalette.backgroundStrength(style.opacity, reduceTransparency: reduceTransparency)
        return (palette.isLight ? Color.white : Color.black).opacity(max(0, 0.8 - strength))
    }

    var body: some View {
        let original = caption.original
        let translation = caption.translation?.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: style.horizontalAlignment, spacing: lineSpacing + 1) {
            if let translation, !translation.isEmpty {
                if style.showOriginal && style.textOrder == .originalAbove {
                    originalText(original)
                }
                primaryText(translation)
                if style.showOriginal && style.textOrder == .translationAbove {
                    originalText(original)
                }
            } else {
                primaryText(original)
            }
        }
        .multilineTextAlignment(style.textAlignment)
        .shadow(color: textShadow, radius: 0.9, y: 0.5)
    }

    private func primaryText(_ text: String) -> some View {
        Text(text)
            .font(.system(
                size: fontSize,
                weight: style.theme == .highContrast ? .semibold : .medium,
                design: style.fontStyle.swiftUIDesign
            ))
            .foregroundStyle(palette.primaryTextColor(isFinal: caption.isFinal))
            .lineSpacing(lineSpacing)
            .lineLimit(lineLimit)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func originalText(_ text: String) -> some View {
        Text(text)
            .font(.system(
                size: max(12, fontSize * 0.75),
                weight: .regular,
                design: style.fontStyle.swiftUIDesign
            ))
            .foregroundStyle(palette.secondaryTextColor(isFinal: caption.isFinal))
            .lineSpacing(lineSpacing)
            .lineLimit(lineLimit.map { max(1, $0 - 1) })
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Keeps complete rows at the bottom and gives the newest row a compact height when necessary.
struct BottomPinnedLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = fittedSizes(proposal: proposal, subviews: subviews)
        let height = sizes.reduce(0) { $0 + $1.height } + CGFloat(max(0, sizes.count - 1)) * spacing
        return CGSize(width: proposal.width ?? sizes.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = fittedSizes(proposal: ProposedViewSize(bounds.size), subviews: subviews)
        var bottom = bounds.maxY

        for (index, row) in subviews.reversed().enumerated() {
            if index < sizes.count {
                let height = sizes[index].height
                row.place(
                    at: CGPoint(x: bounds.minX, y: bottom),
                    anchor: .bottomLeading,
                    proposal: ProposedViewSize(width: bounds.width, height: height)
                )
                bottom -= height + spacing
            } else {
                row.place(
                    at: CGPoint(x: bounds.minX, y: bounds.minY),
                    anchor: .bottomLeading,
                    proposal: ProposedViewSize(width: bounds.width, height: nil)
                )
            }
        }
    }

    private func fittedSizes(proposal: ProposedViewSize, subviews: Subviews) -> [CGSize] {
        var sizes: [CGSize] = []
        var remaining = proposal.height ?? .infinity
        for row in subviews.reversed() {
            var size = row.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
            if sizes.isEmpty && size.height > remaining {
                size = row.sizeThatFits(ProposedViewSize(width: proposal.width, height: remaining))
                size.height = min(size.height, remaining)
            }
            guard size.height <= remaining else { break }
            sizes.append(size)
            remaining -= size.height + spacing
        }
        return sizes
    }
}
