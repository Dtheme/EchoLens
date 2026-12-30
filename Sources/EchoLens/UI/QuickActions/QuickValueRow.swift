import SwiftUI

struct QuickValueRow: View {
    let value: QuickValue
    let selected: Bool
    var copied = false
    var logo: PluginLogo?
    let copy: () -> Void

    var body: some View {
        Button(action: copy) {
            QuickValueLabel(value: value, selected: selected, copied: copied, logo: logo)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("quick-value-result")
        .accessibilityLabel(value.description + ", " + L10n.tr(copied ? "已复制" : "复制结果"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(value.description + "  " + L10n.tr("复制结果"))
    }
}

struct QuickValueLabel: View {
    @Environment(\.quickPanelStyle) private var style
    let value: QuickValue
    let selected: Bool
    var copied = false
    var logo: PluginLogo?

    var body: some View {
        HStack(spacing: 10) {
            PluginLogoImage(logo: logo, size: 21) {
                QuickActionIconView(icon: value.icon, size: 21)
            }
            Text(verbatim: value.displayPrefix + value.text)
                .font(.system(size: style.fontSize + 1, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(style.text)
                .minimumScaleFactor(0.72)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if copied {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(style.accent)
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 40)
        .background(selected ? style.selection : .clear, in: .rect(cornerRadius: style.rowRadius))
        .contentShape(Rectangle())
    }
}
