import AppKit
import SwiftUI

enum PanelMetrics {
    static let outerPadding: CGFloat = 14
    static let rowInset: CGFloat = 4
    static let rowIconWidth: CGFloat = 18
    static let rowIconSpacing: CGFloat = 9
    static let footerHeight: CGFloat = 42
    static let maximumHeight: CGFloat = 736
    static let groupRadius: CGFloat = 15
    static let tileRadius: CGFloat = 11
}

enum PanelMotion {
    static let feedback = Animation.easeOut(duration: 0.13)
    static let press = Animation.easeOut(duration: 0.075)
    static let release = Animation.timingCurve(0.22, 0.61, 0.36, 1, duration: 0.18)
    static let change = Animation.easeInOut(duration: 0.20)
    static let material = Animation.timingCurve(0.37, 0, 0.63, 1, duration: 0.28)
}

struct MenuBarMaterial: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isTranslating: Bool

    var body: some View {
        ZStack {
            if !reduceTransparency {
                MenuBarBackdrop()
                    .opacity(isTranslating ? 1 : 0)
            }

            EchoPanelPalette.surface.opacity(reduceTransparency ? 1 : (isTranslating ? 0.86 : 0.96))
        }
        .animation(reduceMotion ? nil : PanelMotion.material, value: isTranslating)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct MenuBarBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

extension EchoSwitchStyle {
    static var menuBar: Self {
        Self(
            showsLabel: false,
            activeFill: EchoPanelPalette.switchFill,
            activeInk: EchoPanelPalette.switchInk,
            showsTrackOutline: false,
            showsPressFeedback: true
        )
    }
}

struct PanelHairline: View {
    @Environment(\.displayScale) private var displayScale
    var leadingInset: CGFloat = 0
    var trailingInset: CGFloat = 0
    var color: Color = EchoPanelPalette.hairline

    var body: some View {
        Rectangle()
            .fill(color)
            .frame(height: 1 / max(displayScale, 1))
            .padding(.leading, leadingInset)
            .padding(.trailing, trailingInset)
            .accessibilityHidden(true)
    }
}

private extension EnvironmentValues {
    @Entry var showsPanelShortcut = false
}

struct PanelShortcut: View {
    @Environment(\.showsPanelShortcut) private var showsShortcut
    let value: String

    var body: some View {
        Text(value)
            .font(.system(size: 11).monospacedDigit())
            .tracking(0.15)
            .foregroundStyle(EchoPanelPalette.shortcutInk)
            .opacity(showsShortcut ? 1 : 0)
            .lineLimit(1)
            .truncationMode(.middle)
            .accessibilityHidden(true)
    }
}

struct PanelControlButtonStyle: ButtonStyle {
    let cornerRadius: CGFloat
    var isSelected = false

    func makeBody(configuration: Configuration) -> some View {
        ControlLabel(configuration: configuration, cornerRadius: cornerRadius, isSelected: isSelected)
    }

    private struct ControlLabel: View {
        let configuration: Configuration
        let cornerRadius: CGFloat
        let isSelected: Bool
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .modifier(PanelControlSurface(
                    cornerRadius: cornerRadius,
                    isHovered: isHovered,
                    isPressed: configuration.isPressed,
                    isSelected: isSelected
                ))
                .onHover { isHovered = $0 }
        }
    }
}

struct PanelControlSurface: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused

    let cornerRadius: CGFloat
    let isHovered: Bool
    var isPressed = false
    var isSelected = false
    var focusInk = EchoPanelPalette.primaryFill
    var selectionFill = EchoPanelPalette.selectionFill

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius)
        let hovered = isEnabled && isHovered
        let pressed = isEnabled && isPressed
        let focused = isEnabled && isFocused

        content
            .environment(\.showsPanelShortcut, hovered || focused)
            .background {
                ZStack {
                    shape.fill(selectionFill).opacity(isSelected ? 1 : 0)
                    shape.fill(EchoPanelPalette.rowHover).opacity(hovered ? 1 : 0)
                    shape.fill(EchoPanelPalette.controlFill).opacity(pressed ? 1 : 0)
                }
                .allowsHitTesting(false)
            }
            .opacity(isEnabled ? (pressed ? 0.9 : 1) : 0.54)
            .scaleEffect(!reduceMotion && pressed ? 0.985 : 1)
            .overlay {
                shape.strokeBorder(focusInk, lineWidth: 1 / max(displayScale, 1))
                    .opacity(focused ? 1 : 0)
                    .animation(reduceMotion ? nil : PanelMotion.feedback, value: focused)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .animation(reduceMotion ? nil : PanelMotion.feedback, value: hovered)
            .animation(reduceMotion ? nil : PanelMotion.feedback, value: isSelected)
            .animation(reduceMotion ? nil : (pressed ? PanelMotion.press : PanelMotion.release), value: pressed)
    }
}

enum InlineValueDetail {
    case inline(String, tint: Color? = nil)
    case below(String, tint: Color? = nil)

    var text: String {
        switch self {
        case .inline(let text, _), .below(let text, _): text
        }
    }
}

struct InlineValueMenu<Content: View>: View {
    @Environment(\.isEnabled) private var isEnabled
    private let title: String
    private let selection: String
    private let detail: InlineValueDetail?
    private let tint: Color?
    private let leadingPadding: CGFloat
    private let content: Content

    @State private var isHovered = false

    init(
        _ title: String,
        selection: String,
        detail: InlineValueDetail? = nil,
        tint: Color? = nil,
        leadingPadding: CGFloat = 7,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.selection = selection
        self.detail = detail
        self.tint = tint
        self.leadingPadding = leadingPadding
        self.content = content()
    }

    var body: some View {
        let hovered = isEnabled && isHovered
        Menu {
            content
        } label: {
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 6) {
                    Text(selection)
                        .font(.system(size: 13))
                        .foregroundStyle(tint ?? (hovered ? EchoPanelPalette.liveDot : EchoPanelPalette.consoleTitle))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .truncationMode(.middle)
                        .layoutPriority(1)

                    if case let .inline(text, color)? = detail {
                        detailText(text, tint: color)
                    }

                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(tint ?? (hovered ? EchoPanelPalette.liveDot : EchoPanelPalette.consoleInk))
                        .frame(width: 8)
                        .accessibilityHidden(true)
                }

                if case let .below(text, color)? = detail {
                    detailText(text, tint: color)
                        .padding(.trailing, 14)
                }
            }
            .padding(.leading, leadingPadding)
            .padding(.trailing, 5)
            .padding(.vertical, 2)
            .frame(minHeight: 26)
            .modifier(PanelControlSurface(cornerRadius: 6, isHovered: isHovered))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityValue(detail.map { L10n.tr("%@，%@", selection, $0.text) } ?? selection)
    }

    private func detailText(_ text: String, tint: Color?) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(tint ?? EchoPanelPalette.detailInk)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}

struct MicroIconToggle: View {
    let symbol: String
    let isOn: Bool
    let help: String
    let accessibilityLabel: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: isOn ? .semibold : .regular))
                .foregroundStyle(isOn ? EchoPanelPalette.liveDot : EchoPanelPalette.iconInk)
                .frame(width: 26, height: 26)
        }
        .buttonStyle(PanelControlButtonStyle(cornerRadius: 5, isSelected: isOn))
        .help(help)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct MicroLevelMeter: View {
    @Environment(AppState.self) private var state
    let source: AudioSource

    private static let heights: [CGFloat] = [3, 4, 6, 8, 7, 9, 10, 8, 6, 4]

    // Only this leaf subscribes to sample changes. A gated mic never adds a row.
    var body: some View {
        let gated = source == .microphone && state.micGated
        let unavailable = state.audioSourceIssues[source] != nil || state.audioSourcesRecovering.contains(source)
        Group {
            if unavailable {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(EchoPanelPalette.warning)
                    .accessibilityLabel(L10n.tr("音频不可用"))
                    .help(L10n.tr("音频不可用"))
            } else if gated && !state.isCapturePaused {
                Image(systemName: "waveform.slash")
                    .foregroundStyle(EchoPanelPalette.consoleInk)
                    .accessibilityLabel(L10n.tr("回声抑制中"))
                    .help(L10n.tr("回声抑制中"))
            } else {
                meter
            }
        }
        .font(.system(size: 11, weight: .medium))
        .frame(width: 38, height: 12, alignment: .trailing)
    }

    private var meter: some View {
        let live = !state.isCapturePaused && !state.isStopping
        let level = live ? (source == .microphone ? state.micLevel : state.systemLevel) : 0
        let input = level.isFinite ? min(max(Double(level), 0), 1) : 0
        let amount = CGFloat(pow(input, 1.25)) * CGFloat(Self.heights.count)
        return Canvas { context, size in
            for (index, height) in Self.heights.enumerated() {
                var bar = CGRect(x: CGFloat(index) * 4, y: size.height - height, width: 2, height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(EchoPanelPalette.detailInk.opacity(0.22)))
                let fraction = min(max(amount - CGFloat(index), 0), 1)
                if fraction > 0 {
                    bar.size.height = height * fraction
                    bar.origin.y = size.height - bar.height
                    let tint = index >= 8 ? EchoPanelPalette.warning : EchoPanelPalette.liveDot
                    context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(tint))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct PanelNotice: View {
    let symbol: String
    let tint: Color
    let message: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: PanelMetrics.rowIconSpacing) {
            Image(systemName: symbol)
                .font(.system(size: 12))
                .foregroundStyle(tint)
                .frame(width: PanelMetrics.rowIconWidth)
                .padding(.top, 1.5)
                .accessibilityHidden(true)

            Text(message)
                .font(.system(size: 13))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(PanelControlButtonStyle(cornerRadius: 4))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(EchoPanelPalette.iconInk)
                    .underline()
                    .fixedSize()
            }

            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(3)
                }
                .buttonStyle(PanelControlButtonStyle(cornerRadius: 4))
                .accessibilityLabel(L10n.tr("关闭提示"))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
        .transition(.opacity)
    }
}

struct PanelFooterButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        FooterLabel(configuration: configuration)
    }

    private struct FooterLabel: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12))
                .foregroundStyle(isEnabled && isHovered ? EchoPanelPalette.consoleTitle : EchoPanelPalette.consoleInk)
                .padding(.horizontal, 8)
                .frame(height: 28)
                .modifier(PanelControlSurface(
                    cornerRadius: 5,
                    isHovered: isHovered,
                    isPressed: configuration.isPressed
                ))
                .onHover { isHovered = $0 }
        }
    }
}
