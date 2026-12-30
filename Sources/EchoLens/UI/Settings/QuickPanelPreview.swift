import SwiftUI

enum QuickPanelExample: CaseIterable {
    case translation, search, calculation

    var title: String {
        switch self {
        case .translation: L10n.tr("翻译")
        case .search: L10n.tr("搜索")
        case .calculation: L10n.tr("计算")
        }
    }

    var input: String {
        switch self {
        case .translation: L10n.tr("快译示例原文")
        case .search: "hist"
        case .calculation: "(128 + 72) × 0.85"
        }
    }
}

struct QuickPanelPreview: View {
    let appearance: QuickPanelAppearance.Values
    let showsIcon: Bool
    let example: QuickPanelExample

    var body: some View {
        QuickPanelSurface(appearance: appearance) {
            ExampleContent(example: example, showsIcon: showsIcon)
        }
        .frame(maxWidth: 620)
        .fixedSize(horizontal: false, vertical: true)
        .shadow(color: .black.opacity(0.18), radius: 12, y: 6)
        .shadow(color: .black.opacity(0.09), radius: 1, y: 1)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, minHeight: 178)
        .background { Landscape() }
        .clipShape(.rect(cornerRadius: PanelMetrics.tileRadius))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("快译预览"))
        .accessibilityValue(example.title + " · " + example.input)
        .accessibilityIdentifier("quick-panel-preview")
    }

    private struct ExampleContent: View {
        @Environment(\.quickPanelStyle) private var style
        @State private var compact = false
        let example: QuickPanelExample
        let showsIcon: Bool

        var body: some View {
            VStack(spacing: 0) {
                QuickPanelHeader(showsIcon: showsIcon) {
                    HStack(spacing: 8) {
                        if example == .search {
                            Text(verbatim: "/")
                                .font(.system(size: style.fontSize + 2, weight: .semibold))
                                .foregroundStyle(style.accent)
                        }
                        Text(verbatim: example.input)
                            .font(.system(size: style.fontSize))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                } controls: {
                    if example == .search {
                        toolLabel { Text(verbatim: "esc") }
                    } else {
                        Text(verbatim: "/")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(style.detail)
                            .padding(.horizontal, 8)
                        toolLabel {
                            Text(L10n.tr("快译示例方向"))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .semibold))
                        }
                    }
                }

                switch example {
                case .translation:
                    QuickPanelCard(inset: 0) {
                        HStack(alignment: .top, spacing: 6) {
                            Text(L10n.tr("快译示例译文"))
                                .font(.system(size: style.fontSize, weight: .medium))
                                .frame(maxWidth: .infinity, minHeight: style.fontSize + 5, alignment: .leading)
                                .padding(.top, 2)
                            Image(systemName: "bookmark")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(style.icon)
                                .frame(width: 34, height: 26)
                        }
                        .modifier(QuickResultInsets())
                    }
                case .calculation:
                    QuickPanelCard {
                        QuickValueLabel(value: QuickValue(text: "170", icon: .calculator, description: "170"),
                                        selected: true)
                    }
                case .search:
                    QuickPanelCard(bottom: 7) {
                        QuickActionLabel(title: QuickAction.Command.history.title, detail: "/history",
                                         selected: true, compact: compact) {
                            Image(systemName: "clock.arrow.circlepath").font(.system(size: 16))
                        }
                        .padding(.horizontal, 10)
                        .background(style.selection, in: .rect(cornerRadius: style.rowRadius))
                    }
                }
            }
            .onGeometryChange(for: Bool.self, of: { $0.size.width < 500 }) { compact = $0 }
        }

        private func toolLabel(@ViewBuilder _ label: () -> some View) -> some View {
            HStack(spacing: 6, content: label)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 8)
                .frame(minHeight: 26)
                .background(style.selection, in: .rect(cornerRadius: style.commandRadius))
        }
    }

    private struct Landscape: View {
        var body: some View {
            Canvas { context, size in
                func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    CGPoint(x: x * size.width, y: y * size.height)
                }
                let color = QuickPanelColors.color
                let bounds = Path(CGRect(origin: .zero, size: size))
                context.fill(bounds, with: .linearGradient(
                    Gradient(colors: [color(0x8BACBE), color(0xFBE1B9), color(0xE3C3A2)]),
                    startPoint: point(0, -0.20), endPoint: point(0.12, 0.97)))
                let sun = point(0.77, 0.16)
                context.fill(bounds, with: .radialGradient(
                    Gradient(colors: [color(0xFFE3A5), color(0xF8B99A).opacity(0.6), .clear]),
                    center: sun, startRadius: 0, endRadius: size.width * 0.45))
                context.fill(Path(ellipseIn: CGRect(x: sun.x - 12, y: sun.y - 12, width: 24, height: 24)),
                             with: .color(color(0xFFF4D3)))
                func ridge(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ end: CGFloat,
                           _ light: Int, _ dark: Int) {
                    var path = Path()
                    path.move(to: point(0, a))
                    path.addCurve(to: point(0.52, c), control1: point(0.19, b), control2: point(0.34, c))
                    path.addCurve(to: point(1, end), control1: point(0.68, c), control2: point(0.84, d))
                    path.addLine(to: point(1, 1))
                    path.addLine(to: point(0, 1))
                    path.closeSubpath()
                    context.fill(path, with: .linearGradient(Gradient(colors: [color(light), color(dark)]),
                                                           startPoint: point(0, 0.32), endPoint: point(1, 0.78)))
                }
                ridge(0.18, 0.00, 0.48, 0.40, 0.21, 0x7B9DA3, 0xC99F92)
                ridge(0.31, 0.04, 0.68, 0.17, 0.38, 0x4F878C, 0xA48786)
                ridge(0.45, 0.52, 0.81, 0.70, 0.29, 0x386D77, 0x476977)
                ridge(0.58, 0.76, 0.92, 0.92, 0.80, 0x204957, 0x4E8287)
                ridge(0.93, 0.98, 0.89, 0.77, 0.61, 0x102F39, 0x235454)
            }
            .overlay {
                if let grain = EchoSurfaceTexture.grain {
                    Image(decorative: grain, scale: 2)
                        .resizable(resizingMode: .tile).interpolation(.none)
                }
            }
        }
    }
}
