import AppKit
import SwiftUI

enum EchoPanelPalette {
    private static func adaptive(
        light: (CGFloat, CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let (r, g, b, a) = isDark ? dark : light
            return NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
        })
    }

    static let surface = adaptive(light: (246, 245, 239, 1), dark: (26, 29, 29, 1))
    static let rimTint = adaptive(light: (237, 237, 231, 1), dark: (26, 29, 29, 1))
    static let console = adaptive(light: (229, 230, 224, 0.98), dark: (48, 53, 51, 0.96))
    static let module = adaptive(light: (232, 233, 228, 0.92), dark: (45, 48, 47, 0.92))
    static let channel = adaptive(light: (247, 247, 241, 0.85), dark: (59, 63, 61, 0.88))
    static let controlFill = adaptive(light: (60, 65, 58, 0.075), dark: (232, 233, 223, 0.10))
    static let selectionFill = adaptive(light: (74, 99, 79, 0.16), dark: (168, 200, 174, 0.17))
    static let hairline = adaptive(light: (67, 73, 64, 0.12), dark: (204, 211, 199, 0.12))
    static let rowHover = adaptive(light: (54, 66, 57, 0.08), dark: (228, 233, 223, 0.105))
    static let iconInk = adaptive(light: (71, 80, 71, 1), dark: (192, 201, 189, 1))
    static let detailInk = adaptive(light: (83, 90, 82, 1), dark: (180, 186, 176, 1))
    static let placeholderInk = adaptive(light: (102, 109, 101, 1), dark: (140, 146, 138, 1))
    static let shortcutInk = detailInk

    static func secondaryText(_ contrast: ColorSchemeContrast) -> Color {
        contrast == .increased ? consoleTitle : detailInk
    }

    static let liveDot = adaptive(light: (54, 107, 79, 1), dark: (168, 200, 174, 1))
    static let warning = adaptive(light: (136, 83, 27, 1), dark: (223, 182, 128, 1))
    static let meterInk = adaptive(light: (78, 105, 85, 1), dark: (193, 200, 187, 1))

    static let consoleTitle = adaptive(light: (38, 43, 39, 1), dark: (240, 238, 232, 1))
    static let consoleInk = adaptive(light: (81, 90, 81, 1), dark: (193, 197, 189, 1))
    static let consoleDivider = hairline
    static let primaryFill = adaptive(light: (54, 62, 55, 1), dark: (230, 227, 217, 1))
    static let primaryHoverFill = adaptive(light: (40, 49, 42, 1), dark: (247, 245, 237, 1))
    static let primaryInk = adaptive(light: (249, 248, 242, 1), dark: (38, 41, 37, 1))
    static let switchFill = adaptive(light: (205, 219, 205, 1), dark: (74, 92, 80, 1))
    static let switchInk = adaptive(light: (49, 86, 65, 1), dark: (226, 235, 222, 1))

    // The active transcript has its own stable contrast over either desktop appearance.
    static let transcript = Color(nsColor: NSColor(srgbRed: 19 / 255, green: 22 / 255, blue: 20 / 255, alpha: 1))
    static let transcriptTitle = Color(nsColor: NSColor(srgbRed: 248 / 255, green: 245 / 255, blue: 235 / 255, alpha: 1))
    static let transcriptInk = Color(nsColor: NSColor(srgbRed: 190 / 255, green: 195 / 255, blue: 186 / 255, alpha: 1))
}

enum EchoSurfaceTexture {
    static let grain: CGImage? = {
        let size = 96
        var seed: UInt32 = 6421
        var pixels = [UInt8]()
        pixels.reserveCapacity(size * size * 4)
        for _ in 0..<(size * size) {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let value: UInt8 = seed >> 31 == 0 ? 0 : 255
            let alpha = UInt8((seed >> 20) % 12)
            pixels.append(contentsOf: [value, value, value, alpha])
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }()
}

struct EchoWorkspaceBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var surfaceOpacity: Double = 0.94

    var body: some View {
        ZStack {
            if !reduceTransparency {
                Rectangle().fill(.regularMaterial)
                    .opacity(min(1, surfaceOpacity / 0.94))
            }

            EchoPanelPalette.surface.opacity(reduceTransparency ? 1 : surfaceOpacity)

            if let grain = EchoSurfaceTexture.grain {
                Image(decorative: grain, scale: 2)
                    .resizable(resizingMode: .tile)
                    .interpolation(.none)
                    .opacity(0.46)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    @Entry var usesEchoWorkspacePalette = false
}

extension View {
    func echoWorkspaceStyle() -> some View {
        foregroundStyle(EchoPanelPalette.consoleTitle)
            .tint(EchoPanelPalette.liveDot)
            .environment(\.usesEchoWorkspacePalette, true)
            .background { EchoWorkspaceBackground() }
    }
}
