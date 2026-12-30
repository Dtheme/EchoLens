import AppKit
import SwiftUI

extension QuickPanelColors {
    static func color(_ rgb: Int) -> Color {
        Color(.sRGB, red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }

    static func rgb(_ color: Color) -> Int? {
        guard let color = NSColor(color).usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> Int { Int((min(max(value, 0), 1) * 255).rounded()) }
        return byte(color.redComponent) << 16 | byte(color.greenComponent) << 8 | byte(color.blueComponent)
    }

    private static func luminance(_ rgb: Int) -> Double {
        func channel(_ byte: Int) -> Double {
            let value = Double(byte & 255) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(rgb >> 16) + 0.7152 * channel(rgb >> 8) + 0.0722 * channel(rgb)
    }

    var isDark: Bool { Self.luminance(background) < 0.179 }

    func contrast(with rgb: Int) -> Double {
        let base = Self.luminance(background)
        let ink = Self.luminance(rgb)
        return (max(base, ink) + 0.05) / (min(base, ink) + 0.05)
    }

    func legible(increased: Bool) -> Self {
        let fallback = isDark ? 0xFFFFFF : 0
        func adjusted(_ rgb: Int, minimum: Double) -> Int {
            contrast(with: rgb) >= minimum ? rgb : fallback
        }
        return Self(background: background, text: adjusted(text, minimum: increased ? 7 : 4.5),
                    accent: adjusted(accent, minimum: increased ? 4.5 : 3))
    }
}

struct QuickPanelStyle {
    var text = EchoPanelPalette.consoleTitle
    var detail = EchoPanelPalette.detailInk
    var icon = EchoPanelPalette.iconInk
    var previewText = EchoPanelPalette.consoleInk
    var focusInk = EchoPanelPalette.primaryFill
    var placeholder = EchoPanelPalette.placeholderInk
    var accent = EchoPanelPalette.liveDot
    var warning = EchoPanelPalette.warning
    var module = EchoPanelPalette.module
    var selection = EchoPanelPalette.selectionFill
    var radius: CGFloat = 15
    var fontSize: CGFloat = 17

    var cardRadius: CGFloat { max(0, radius - 4) }
    var rowRadius: CGFloat { min(16, max(0, radius - 7)) }
    var commandRadius: CGFloat { min(12, radius * 0.4) }

    init() {}

    init(appearance: QuickPanelAppearance.Values, colors: QuickPanelColors, increased: Bool) {
        radius = appearance.cornerRadius
        fontSize = appearance.fontSize
        if appearance.palette == nil {
            if increased {
                detail = text
                placeholder = text
            }
            return
        }
        let dark = colors.isDark
        let needsBacking = colors.contrast(with: colors.text) < 7
        let fullStrength = increased || needsBacking
        text = QuickPanelColors.color(colors.text)
        accent = QuickPanelColors.color(colors.accent)
        detail = text.opacity(fullStrength ? 1 : 0.80)
        previewText = detail
        icon = detail
        focusInk = accent
        placeholder = text.opacity(fullStrength ? 1 : 0.70)
        let warningRGB = dark ? 0xFFD4A0 : 0x763807
        warning = increased || colors.contrast(with: warningRGB) < 4.5 ? text : QuickPanelColors.color(warningRGB)
        if needsBacking {
            let backing = dark ? Color.black : Color.white
            module = backing.opacity(0.16)
            selection = backing.opacity(0.36)
        } else {
            module = (dark ? Color.white : Color.black).opacity(dark ? 0.08 : 0.055)
            selection = accent.opacity(dark ? 0.18 : 0.14)
        }
    }
}

extension EnvironmentValues {
    @Entry var quickPanelStyle = QuickPanelStyle()
}

struct QuickPanelSurface<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let appearance: QuickPanelAppearance.Values
    @ViewBuilder var content: Content

    var body: some View {
        let increased = contrast == .increased
        let colors = appearance.colors(dark: scheme == .dark).legible(increased: increased)
        let style = QuickPanelStyle(appearance: appearance, colors: colors, increased: increased)
        let opacity = reduceTransparency || increased ? 1 : appearance.opacity
        let shape = RoundedRectangle(cornerRadius: style.radius, style: .continuous)
        content
            .foregroundStyle(style.text)
            .tint(style.accent)
            .environment(\.quickPanelStyle, style)
            .environment(\.usesEchoWorkspacePalette, true)
            .environment(\.colorScheme, appearance.palette == nil ? scheme : (colors.isDark ? .dark : .light))
            .background {
                if appearance.palette == nil {
                    EchoWorkspaceBackground(surfaceOpacity: opacity)
                } else {
                    QuickPanelColors.color(colors.background).opacity(opacity)
                    if let grain = EchoSurfaceTexture.grain, !reduceTransparency {
                        Image(decorative: grain, scale: 2)
                            .resizable(resizingMode: .tile)
                            .interpolation(.none)
                            .opacity(0.46 * opacity)
                    }
                }
            }
            .clipShape(shape)
            .overlay {
                if appearance.borderWidth > 0 {
                    shape.strokeBorder(style.accent.opacity(increased ? 1 : 0.68), lineWidth: appearance.borderWidth)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
    }
}

struct QuickPanelHeader<Input: View, Controls: View>: View {
    let showsIcon: Bool
    @ViewBuilder var input: Input
    @ViewBuilder var controls: Controls

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if showsIcon { QuickTranslationGrip(height: 40) }
            input
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            HStack(spacing: 6) { controls }
                .fixedSize()
                .frame(height: 40)
        }
        .padding(.leading, showsIcon ? 8 : 16)
        .padding(.trailing, 12)
        .padding(.vertical, 8)
    }
}

struct QuickPanelCard<Content: View>: View {
    @Environment(\.quickPanelStyle) private var style
    var inset: CGFloat = 4
    var bottom: CGFloat = 6
    @ViewBuilder var content: Content

    var body: some View {
        content
            .padding(inset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(style.module, in: .rect(cornerRadius: style.cardRadius))
            .padding(.horizontal, 8)
            .padding(.bottom, bottom)
    }
}
