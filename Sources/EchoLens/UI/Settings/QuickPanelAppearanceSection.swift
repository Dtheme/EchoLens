import SwiftUI

struct QuickPanelAppearanceSection: View {
    @Environment(AppState.self) private var state
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var example = QuickPanelExample.translation

    private var appearance: QuickPanelAppearance.Values { state.quickPanelAppearance.current }
    private var dark: Bool { scheme == .dark }
    private var colors: QuickPanelColors { appearance.colors(dark: dark) }
    private var solid: Bool { reduceTransparency || contrast == .increased }

    var body: some View {
        @Bindable var preferences = state
        SettingsGroup(L10n.tr("Echo快译"), symbol: "character.textbox") {
            settingsPicker(L10n.tr("快译预览"), selection: $example, options: QuickPanelExample.allCases, label: \.title)
            Button {
                state.quickPanelAppearance = QuickPanelAppearance()
            } label: {
                Label(L10n.tr("恢复默认"), systemImage: "arrow.counterclockwise")
                    .labelStyle(.iconOnly)
                    .frame(width: 16)
            }
            .buttonStyle(EchoButtonStyle(.quiet))
            .help(L10n.tr("恢复快译默认外观"))
            .accessibilityLabel(L10n.tr("恢复快译默认外观"))
            .accessibilityIdentifier("quick-panel-reset")
            .disabled(state.quickPanelAppearance == QuickPanelAppearance())
        } content: {
            QuickPanelPreview(appearance: appearance, showsIcon: state.showQuickTranslationIcon, example: example)

            HStack(spacing: 7) {
                ForEach(QuickPanelTheme.allCases, id: \.self) { theme in
                    themeButton(theme)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L10n.tr("主题"))

            VStack(alignment: .leading, spacing: 6) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) {
                        colorWell(L10n.tr("背景颜色"), key: \.background)
                        Spacer(minLength: 10)
                        colorWell(L10n.tr("文字颜色"), key: \.text)
                        Spacer(minLength: 10)
                        colorWell(L10n.tr("强调色"), key: \.accent)
                    }
                    HStack(spacing: 6) {
                        colorWell(L10n.tr("背景颜色"), key: \.background, compact: true)
                        Spacer(minLength: 0)
                        colorWell(L10n.tr("文字颜色"), key: \.text, compact: true)
                        Spacer(minLength: 0)
                        colorWell(L10n.tr("强调色"), key: \.accent, compact: true)
                    }
                }
                if colors.legible(increased: contrast == .increased) != colors {
                    hint(L10n.tr("已自动增强对比度，保留你选的颜色。"))
                }
            }

            Divider()
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                settingsSliderRow(L10n.tr("背景不透明度"), value: $preferences.quickPanelAppearance.current.opacity,
                                    in: QuickPanelAppearance.opacityRange, step: 0.01,
                                    displayValue: "\(Int((appearance.opacity * 100).rounded()))%")
                    .disabled(solid)
                if solid {
                    hint(reduceTransparency ? L10n.tr("系统已开启「减少透明度」") : L10n.tr("系统已开启「增强对比度」"))
                        .gridCellColumns(2)
                        .gridCellUnsizedAxes(.horizontal)
                }
                settingsSliderRow(L10n.tr("圆角"), value: $preferences.quickPanelAppearance.current.cornerRadius,
                                    in: QuickPanelAppearance.radiusRange, step: 1,
                                    displayValue: "\(Int(appearance.cornerRadius)) pt")
                settingsSliderRow(L10n.tr("边框宽度"), value: $preferences.quickPanelAppearance.current.borderWidth,
                                    in: QuickPanelAppearance.borderRange, step: 0.5,
                                    displayValue: appearance.borderWidth.formatted() + " pt")
                settingsSliderRow(L10n.tr("字号"), value: $preferences.quickPanelAppearance.current.fontSize,
                                    in: QuickPanelAppearance.fontRange, step: 1,
                                    displayValue: "\(Int(appearance.fontSize)) pt")
            }
            .labeledContentStyle(SliderRowStyle())
            Toggle(L10n.tr("显示输入栏左侧的 Echo 图标"), isOn: $preferences.showQuickTranslationIcon)
                .accessibilityIdentifier("quick-translation-show-icon")
        }
    }

    private struct SliderRowStyle: LabeledContentStyle {
        func makeBody(configuration: Configuration) -> some View {
            GridRow {
                configuration.label.fixedSize()
                configuration.content.frame(maxWidth: .infinity, minHeight: 34, alignment: .trailing)
            }
        }
    }

    private func themeButton(_ theme: QuickPanelTheme) -> some View {
        let selected = state.quickPanelAppearance.theme == theme
        let sample = state.quickPanelAppearance.values(for: theme).colors(dark: dark)
            .legible(increased: contrast == .increased)
        let fill = QuickPanelColors.color(sample.background)
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        return Button {
            state.quickPanelAppearance.select(theme)
        } label: {
            VStack(spacing: 4) {
                HStack(spacing: 2) {
                    Text(verbatim: "Aa")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(QuickPanelColors.color(sample.text))
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    Spacer(minLength: 0)
                    ZStack {
                        if theme == .custom && state.quickPanelAppearance.custom == nil {
                            Circle().fill(AngularGradient(colors: [.red, .yellow, .green, .cyan, .blue, .purple, .red],
                                                          center: .center))
                        } else {
                            Circle().fill(QuickPanelColors.color(sample.accent))
                        }
                        if selected {
                            Image(systemName: "checkmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(fill)
                        }
                    }
                    .frame(width: 14, height: 14)
                }
                .padding(.horizontal, 6)
                .frame(height: 35)
                .background(fill, in: shape)
                .overlay { shape.strokeBorder(EchoPanelPalette.hairline) }
                .padding(3)
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 11)
                            .strokeBorder(EchoPanelPalette.liveDot, lineWidth: 2)
                    }
                }
                Text(theme.title)
                    .font(.system(size: 11, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .foregroundStyle(selected ? EchoPanelPalette.consoleTitle : EchoPanelPalette.detailInk)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(theme == .automatic ? L10n.tr("跟随系统") : theme.title)
        .accessibilityLabel(theme.title)
        .accessibilityIdentifier("quick-panel-theme-" + theme.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private func colorWell(_ title: String, key: WritableKeyPath<QuickPanelColors, Int>, compact: Bool = false) -> some View {
        let picker = ColorPicker(title, selection: Binding(
            get: { QuickPanelColors.color(colors[keyPath: key]) },
            set: { color in
                guard let rgb = QuickPanelColors.rgb(color) else { return }
                state.quickPanelAppearance.setColor(key, to: rgb, dark: dark)
            }
        ), supportsOpacity: false)
        .fixedSize()
        if compact {
            VStack(spacing: 4) {
                Text(title).font(.callout).accessibilityHidden(true)
                picker.labelsHidden()
            }
        } else {
            picker
        }
    }

    private func hint(_ message: String) -> some View {
        Text(message).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
