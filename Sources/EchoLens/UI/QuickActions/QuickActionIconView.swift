import SwiftUI

struct PluginLogoImage<Fallback: View>: View {
    let logo: PluginLogo?
    let size: CGFloat
    @ViewBuilder let fallback: () -> Fallback

    var body: some View {
        if let image = logo?.image {
            Image(decorative: image, scale: 1)
                .resizable().scaledToFit()
                .frame(width: size, height: size)
                .clipShape(.rect(cornerRadius: size * 0.27))
        } else if let logo {
            fallback().task(id: logo.file) { await logo.loadIfNeeded() }
        } else {
            fallback()
        }
    }
}

struct QuickActionIconView: View {
    @Environment(\.quickPanelStyle) private var style
    let icon: QuickActionIcon
    let size: CGFloat

    var body: some View {
        Group {
            switch icon {
            case .system(let name):
                Image(systemName: name)
                    .font(.system(size: size * 0.72, weight: .medium))
                    .foregroundStyle(style.accent)
            case .calculator:
                glyph(drawCalculator)
            case .fileSearch:
                glyph(drawFileSearch)
            case .applicationSearch:
                glyph(drawAppSearch)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func glyph(_ draw: @escaping (inout GraphicsContext) -> Void) -> some View {
        Canvas { context, bounds in
            context.scaleBy(x: bounds.width / 24, y: bounds.height / 24)
            draw(&context)
        }
    }

    private func drawCalculator(in context: inout GraphicsContext) {
        let ink = GraphicsContext.Shading.color(style.accent)
        var grid = Path()
        grid.move(to: CGPoint(x: 12, y: 2))
        grid.addLine(to: CGPoint(x: 12, y: 22))
        grid.move(to: CGPoint(x: 2, y: 12))
        grid.addLine(to: CGPoint(x: 22, y: 12))
        context.stroke(grid, with: .color(style.accent.opacity(0.65)),
                       style: StrokeStyle(lineWidth: 1.25, lineCap: .round))

        var signs = Path()
        for (x, y, dx, dy) in [(6.0, 6.0, 2.55, 0.0), (6, 6, 0, 2.55), (18, 6, 2.5, 0),
                               (6, 18, 2.0, 2.0), (6, 18, 2.0, -2.0), (18, 18, 2.55, 0)] {
            signs.move(to: CGPoint(x: x - dx, y: y - dy))
            signs.addLine(to: CGPoint(x: x + dx, y: y + dy))
        }
        context.stroke(signs, with: ink, style: StrokeStyle(lineWidth: 1.85, lineCap: .round))
        for y in [15.2, 20.8] {
            context.fill(Path(ellipseIn: CGRect(x: 16.9, y: y - 1.1, width: 2.2, height: 2.2)), with: ink)
        }
    }

    private func drawFileSearch(in context: inout GraphicsContext) {
        var path = Path()
        path.move(to: CGPoint(x: 10, y: 19.2))
        path.addLine(to: CGPoint(x: 4.1, y: 19.2))
        path.addQuadCurve(to: CGPoint(x: 1.8, y: 16.9), control: CGPoint(x: 1.8, y: 19.2))
        path.addLine(to: CGPoint(x: 1.8, y: 5.9))
        path.addQuadCurve(to: CGPoint(x: 4.1, y: 3.6), control: CGPoint(x: 1.8, y: 3.6))
        path.addLine(to: CGPoint(x: 8.3, y: 3.6))
        path.addCurve(to: CGPoint(x: 12.1, y: 6), control1: CGPoint(x: 10, y: 3.6), control2: CGPoint(x: 10, y: 6))
        path.addLine(to: CGPoint(x: 18.7, y: 6))
        path.addQuadCurve(to: CGPoint(x: 21, y: 8.3), control: CGPoint(x: 21, y: 6))
        path.addLine(to: CGPoint(x: 21, y: 10))
        path.move(to: CGPoint(x: 1.8, y: 8.6))
        path.addLine(to: CGPoint(x: 21, y: 8.6))
        drawSearch(path, lens: CGRect(x: 12, y: 11.6, width: 8.25, height: 8.25), in: &context)
    }

    private func drawAppSearch(in context: inout GraphicsContext) {
        var tiles = Path()
        for origin in [CGPoint(x: 2.5, y: 2.5), CGPoint(x: 13.5, y: 2.5), CGPoint(x: 2.5, y: 13.5)] {
            let tile = CGRect(origin: origin, size: CGSize(width: 7.5, height: 7.5))
            tiles.addRoundedRect(in: tile, cornerSize: CGSize(width: 2, height: 2))
        }
        drawSearch(tiles, lens: CGRect(x: 13.25, y: 13.25, width: 6.6, height: 6.6), in: &context)
    }

    private func drawSearch(_ base: Path, lens: CGRect, in context: inout GraphicsContext) {
        var path = base
        path.addEllipse(in: lens)
        let inset = lens.width * 0.15
        path.move(to: CGPoint(x: lens.maxX - inset, y: lens.maxY - inset))
        path.addLine(to: CGPoint(x: lens.maxX + 2.1, y: lens.maxY + 2.1))
        context.stroke(path, with: .color(style.accent),
                       style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
    }
}
