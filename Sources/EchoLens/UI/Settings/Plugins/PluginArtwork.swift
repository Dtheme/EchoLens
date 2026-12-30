import SwiftUI

enum PluginArtwork {
    case calculator, files, applications, clock, globe, code, extensionKit

    init(_ plugin: QuickActionPlugin) {
        switch plugin.icon {
        case .calculator: self = .calculator
        case .fileSearch: self = .files
        case .applicationSearch: self = .applications
        case .system: self = Self(icon: plugin.external?.manifest.icon)
        }
    }

    init(icon: String?) {
        self = switch icon {
        case "clock": .clock
        case "globe": .globe
        case "code": .code
        default: .extensionKit
        }
    }

    var tint: Color {
        switch self {
        case .calculator: Color(red: 0.48, green: 0.74, blue: 0.48)
        case .files: Color(red: 0.34, green: 0.69, blue: 0.80)
        case .applications: Color(red: 0.92, green: 0.65, blue: 0.30)
        case .clock: Color(red: 0.94, green: 0.54, blue: 0.39)
        case .globe: Color(red: 0.34, green: 0.57, blue: 0.98)
        case .code: Color(red: 0.63, green: 0.52, blue: 0.92)
        case .extensionKit: EchoPanelPalette.liveDot
        }
    }

    var symbol: String {
        switch self {
        case .clock: "clock"
        case .globe: "globe"
        case .code: "chevron.left.forwardslash.chevron.right"
        default: "puzzlepiece.extension"
        }
    }
}

struct PluginEmblem: View {
    @Environment(\.colorScheme) private var scheme
    let art: PluginArtwork
    var icon: QuickActionIcon?
    var logo: PluginLogo?
    let size: CGFloat

    init(plugin: QuickActionPlugin, size: CGFloat) {
        self.art = PluginArtwork(plugin)
        self.logo = plugin.logo
        self.icon = plugin.external == nil ? plugin.icon : nil
        self.size = size
    }

    init(manifest: PluginManifest, size: CGFloat) {
        self.art = PluginArtwork(icon: manifest.icon)
        self.size = size
    }

    var body: some View {
        let dark = scheme == .dark
        let shape = RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
        ZStack {
            shape.fill(dark ? EchoPanelPalette.channel : Color.white)
            shape.fill(LinearGradient(colors: [art.tint.opacity(0.12), art.tint.opacity(dark ? 0.24 : 0.34)],
                                      startPoint: .topLeading, endPoint: .bottomTrailing))
            shape.strokeBorder(
                LinearGradient(colors: [.white.opacity(dark ? 0.32 : 0.88), .black.opacity(0.08)],
                               startPoint: .top, endPoint: .bottom), lineWidth: 1
            )
            PluginLogoImage(logo: logo, size: size) {
                if let icon {
                    QuickActionIconView(icon: icon, size: size * 0.61)
                } else {
                    Image(systemName: art.symbol)
                        .font(.system(size: size * 0.48, weight: .medium))
                        .foregroundStyle(dark ? art.tint.mix(with: .white, by: 0.48) : art.tint.mix(with: .black, by: 0.39))
                }
            }
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(dark ? 0.19 : 0.075), radius: 4, y: 3)
        .accessibilityHidden(true)
    }
}

struct PluginCover: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    let art: PluginArtwork
    let compact: Bool

    var body: some View {
        let dark = scheme == .dark
        ZStack {
            EchoPanelPalette.surface
            Color.white.opacity(dark ? 0.048 : 0.46)
            RadialGradient(colors: [art.tint.opacity(dark ? 0.30 : 0.33), .clear],
                           center: .topLeading, startRadius: 18, endRadius: compact ? 138 : 186)
            if contrast != .increased {
                motif
                    .mask(alignment: .topLeading) {
                        LinearGradient(colors: [.black, .black.opacity(0.55), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: compact ? 83 : 158, height: compact ? 140 : 85)
                            .mask(LinearGradient(colors: [.black, .black, .clear],
                                                 startPoint: .top, endPoint: .bottom))
                    }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var motif: some View {
        Canvas { context, size in
            var path = Path()
            let center = CGPoint(x: 42, y: 42)
            context.translateBy(x: center.x, y: center.y)
            switch art {
            case .calculator, .code:
                context.rotate(by: .degrees(art == .code ? 26 : -14))
                for n in -12...12 {
                    let p = CGFloat(n * 12)
                    path.move(to: CGPoint(x: p, y: -152))
                    path.addLine(to: CGPoint(x: p, y: 152))
                    if art == .calculator {
                        path.move(to: CGPoint(x: -152, y: p))
                        path.addLine(to: CGPoint(x: 152, y: p))
                    }
                }
            case .files, .applications, .extensionKit:
                for n in 0..<11 {
                    let w = CGFloat(62 + n * 11)
                    let h = art == .files ? w * 0.79 : w
                    let shape = Path(roundedRect: CGRect(x: -w / 2, y: -h / 2, width: w, height: h),
                                     cornerRadius: w * 0.24)
                    path.addPath(shape, transform: .init(rotationAngle: .pi / 180 * CGFloat(art == .files ? -12 : n * 5)))
                }
            case .clock, .globe:
                for n in 0..<10 {
                    let r = CGFloat(31 + n * 7)
                    path.addEllipse(in: CGRect(x: -r, y: -r, width: r * 2, height: r * 2))
                }
                if art == .clock {
                    for n in 0..<60 {
                        let angle = Double(n) * .pi / 30
                        let radius = n.isMultiple(of: 5) ? 67.0 : 53.0
                        path.move(to: CGPoint(x: cos(angle) * 35, y: sin(angle) * 35))
                        path.addLine(to: CGPoint(x: cos(angle) * radius, y: sin(angle) * radius))
                    }
                }
            }
            context.stroke(path, with: .color(art.tint.opacity(0.48)), lineWidth: 0.8)
        }
    }
}
