import AppKit
import SwiftUI

struct AppearanceSettingsTab: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var screens: [NSScreen] = NSScreen.screens
    @State private var fontSizeDraft: Double?

    var body: some View {
        @Bindable var bindableState = state

        SettingsPane {
            SettingsGroup {
                SubtitleAppearancePreview(fontSizeDraft: fontSizeDraft)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(L10n.tr("字幕条预览"))
            }

            SettingsGroup(L10n.tr("字幕样式")) {
                sliderRow(L10n.tr("译文字号"), value: fontSize, in: 16...42, step: 1,
                          displayValue: "\(Int(fontSize.wrappedValue)) pt",
                          onEditingChanged: fontSizeEditingChanged)
                sliderRow(L10n.tr("背景不透明度"), value: $bindableState.overlayOpacity, in: 0...1.0, step: 0.02,
                          displayValue: "\(Int((state.overlayOpacity * 100).rounded()))%")
                if reduceTransparency {
                    Text(L10n.tr("系统已开启「减少透明度」"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                LabeledContent(L10n.tr("主题")) {
                    ViewThatFits(in: .horizontal) {
                        EchoSegmentedPicker(L10n.tr("主题"), selection: $bindableState.subtitleTheme,
                                            options: SubtitleTheme.allCases, optionTitle: \.displayName)
                            .fixedSize(horizontal: true, vertical: false)

                        EchoMenuPicker(L10n.tr("主题"), selection: $bindableState.subtitleTheme,
                                       options: SubtitleTheme.allCases, optionTitle: \.displayName)
                    }
                }

                LabeledContent(L10n.tr("字体")) {
                    EchoSegmentedPicker(L10n.tr("字体"), selection: $bindableState.subtitleFontStyle,
                                        options: SubtitleFontStyle.allCases, optionTitle: \.displayName)
                }
                .help(L10n.tr("应用于字幕条和弹幕。"))

                LabeledContent(L10n.tr("对齐")) {
                    EchoSegmentedPicker(L10n.tr("对齐"), selection: $bindableState.subtitleAlignment,
                                        options: SubtitleAlignment.allCases, optionTitle: \.displayName)
                }

                LabeledContent(L10n.tr("原文与译文顺序")) {
                    EchoMenuPicker(L10n.tr("原文与译文顺序"), selection: $bindableState.subtitleTextOrder,
                                   options: SubtitleTextOrder.allCases, optionTitle: \.displayName)
                }

                LabeledContent(L10n.tr("文字颜色")) {
                    HStack(spacing: 10) {
                        Button(L10n.tr("恢复主题默认")) {
                            state.subtitleTextColorRGB = nil
                        }
                        .disabled(state.subtitleTextColorRGB == nil)
                        .fixedSize()

                        ColorPicker(L10n.tr("字幕文字颜色"), selection: subtitleTextColor, supportsOpacity: false)
                            .labelsHidden()
                    }
                }
                .help(L10n.tr("同时应用于字幕条与弹幕"))

                Toggle(L10n.tr("显示原文"), isOn: $bindableState.showOriginalText)
            }

            SettingsGroup(L10n.tr("音源颜色")) {
                SourceColorPickerRow(
                    title: AudioSource.microphone.displayName,
                    selection: $bindableState.micSpeakerColor
                )

                SourceColorPickerRow(
                    title: AudioSource.system.displayName,
                    selection: $bindableState.systemSpeakerColor
                )
            }

            SettingsGroup(L10n.tr("字幕显示")) {
                Toggle(L10n.tr("固定字幕条"), isOn: Binding(
                    get: { state.subtitlePinned },
                    set: { OverlayController.shared.setSubtitlePinned($0) }
                ))
                .help(L10n.tr("固定位置并保持字幕显示"))

                LabeledContent(L10n.tr("字幕条数")) {
                    HStack(spacing: 10) {
                        Text("\(state.subtitleMaxVisible)")
                            .monospacedDigit()
                            .frame(minWidth: 34, alignment: .trailing)
                            .foregroundStyle(.secondary)
                        EchoStepper(value: $bindableState.subtitleMaxVisible, in: 1...6, label: L10n.tr("字幕条数"))
                    }
                }

                sliderRow(L10n.tr("自动隐藏"), value: $bindableState.subtitleAutoHideSeconds, in: 3...30, step: 1,
                          displayValue: L10n.tr("%@ 秒", "\(Int(state.subtitleAutoHideSeconds))"))
                    .disabled(state.subtitlePinned)
                    .help(L10n.tr("取消固定后可调整。"))
            }

            SettingsGroup(L10n.tr("弹幕")) {
                sliderRow(L10n.tr("滚动速度"), value: $bindableState.danmakuSpeed, in: 60...320, step: 10,
                          displayValue: "\(Int(state.danmakuSpeed)) pt/s")

                LabeledContent(L10n.tr("轨道数")) {
                    HStack(spacing: 10) {
                        Text(L10n.tr("%@ 行", "\(state.danmakuLanes)"))
                            .monospacedDigit()
                            .frame(minWidth: 34, alignment: .trailing)
                            .foregroundStyle(.secondary)
                        EchoStepper(value: $bindableState.danmakuLanes, in: 2...10, label: L10n.tr("轨道数"))
                    }
                }
            }

            SettingsGroup(L10n.tr("屏幕与位置")) {
                LabeledContent(L10n.tr("显示屏幕")) {
                    EchoMenuPicker(L10n.tr("显示屏幕"), selection: $bindableState.overlayScreenID,
                                   options: screenOptions, optionTitle: screenName)
                        .help(screenName(state.overlayScreenID))
                }

                HStack(spacing: 10) {
                    Button(state.isLayoutEditing ? L10n.tr("完成调整") : L10n.tr("调整位置与大小")) {
                        OverlayController.shared.toggleLayoutEditing()
                    }
                    .help(HotkeyManager.shared.shortcut(for: .adjustSubtitleLayout).display)

                    Spacer()

                    Button(L10n.tr("重置位置")) {
                        state.overlayFrame = nil
                    }
                    .disabled(state.overlayFrame == nil)
                }
            }
        }
        .onAppear {
            screens = NSScreen.screens
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens
        }
    }

    private var fontSize: Binding<Double> {
        Binding(
            get: { fontSizeDraft ?? state.overlayFontSize },
            set: { size in
                if fontSizeDraft != nil {
                    fontSizeDraft = size
                } else {
                    state.overlayFontSize = size
                }
            }
        )
    }

    private func fontSizeEditingChanged(_ isEditing: Bool) {
        if isEditing {
            fontSizeDraft = state.overlayFontSize
        } else if let size = fontSizeDraft {
            if size != state.overlayFontSize {
                state.overlayFontSize = size
            }
            fontSizeDraft = nil
        }
    }

    private var screenOptions: [UInt32?] {
        let connected = screens.compactMap(\.displayID)
        var options: [UInt32?] = [nil]
        if let selected = state.overlayScreenID, !connected.contains(selected) {
            options.append(selected)
        }
        options.append(contentsOf: connected.map(Optional.some))
        return options
    }

    private var subtitleTextColor: Binding<Color> {
        Binding(
            get: {
                SubtitleThemePalette(theme: state.subtitleTheme, textColorRGB: state.subtitleTextColorRGB)
                    .primaryTextColor(isFinal: true)
            },
            set: { color in
                guard let color = NSColor(color).usingColorSpace(.sRGB) else { return }
                func byte(_ component: CGFloat) -> Int {
                    Int((min(max(component, 0), 1) * 255).rounded())
                }
                state.subtitleTextColorRGB = byte(color.redComponent) << 16
                    | byte(color.greenComponent) << 8 | byte(color.blueComponent)
            }
        )
    }

    private func screenName(_ id: UInt32?) -> String {
        guard let id else { return L10n.tr("主屏幕（自动）") }
        guard let screen = screens.first(where: { $0.displayID == id }) else {
            return L10n.tr("显示器已断开，暂用主屏幕")
        }
        return "\(screen.localizedName) (\(Int(screen.frame.width))×\(Int(screen.frame.height)))"
    }

    private func sliderRow(
        _ title: String,
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double,
        displayValue: String,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) -> some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                EchoSlider(value: value, in: range, step: step, label: title,
                           accessibilityValue: displayValue, onEditingChanged: onEditingChanged)
                    .frame(minWidth: 84, idealWidth: 150, maxWidth: 240)

                Text(displayValue)
                    .font(.subheadline.monospacedDigit())
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(minWidth: 58, alignment: .trailing)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct SubtitleAppearancePreview: View {
    @Environment(AppState.self) private var state

    let fontSizeDraft: Double?
    private let viewportHeight: CGFloat = 248

    var body: some View {
        var style = SubtitleStyle(from: state)
        style.fontSize = fontSizeDraft ?? style.fontSize

        return ScrollView {
            SubtitleCardView(
                captions: SubtitleBarView.previewCaptions(for: state),
                style: style,
                isLayoutEditing: false
            )
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 620)
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: viewportHeight)
        }
        .frame(height: viewportHeight)
        .scrollBounceBehavior(.basedOnSize)
        .background {
            HStack(spacing: 0) {
                Color(red: 241 / 255, green: 237 / 255, blue: 228 / 255)
                Color(red: 32 / 255, green: 37 / 255, blue: 34 / 255)
            }
            .accessibilityHidden(true)
        }
        .clipShape(.rect(cornerRadius: PanelMetrics.tileRadius))
    }
}

private struct SourceColorPickerRow: View {
    let title: String
    @Binding var selection: SpeakerColorPreset

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                selectionLabel.fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 8)

                HStack(spacing: 7) {
                    swatches
                }
                .fixedSize(horizontal: true, vertical: false)
            }

            VStack(alignment: .leading, spacing: 8) {
                selectionLabel
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 24, maximum: 24), spacing: 7)],
                    alignment: .leading,
                    spacing: 7
                ) {
                    swatches
                }
            }
        }
    }

    private var selectionLabel: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(selection.displayName)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var swatches: some View {
        ForEach(SpeakerColorPreset.allCases) { preset in
            let isSelected = selection == preset
            Button {
                selection = preset
            } label: {
                ZStack {
                    Circle()
                        .fill(preset.color)
                        .frame(width: 18, height: 18)

                    if isSelected {
                        Circle()
                            .strokeBorder(Color.primary, lineWidth: 2)
                            .frame(width: 24, height: 24)
                        }
                }
                .frame(width: 24, height: 24)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(preset.displayName)
            .accessibilityLabel("\(title) \(preset.displayName)")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
    }
}
