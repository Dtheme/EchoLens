import SwiftUI

extension EchoTheme {
    static let controlAccent = Color(red: 0.10, green: 0.36, blue: 0.79)
}

struct EchoButtonStyle: ButtonStyle {
    enum Appearance {
        case quiet, filled, selected, prominent
    }

    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.usesEchoWorkspacePalette) private var usesWorkspacePalette
    private let appearance: Appearance

    init(_ appearance: Appearance = .filled) {
        self.appearance = appearance
    }

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        let compact = controlSize == .small || controlSize == .mini
        if usesWorkspacePalette {
            WorkspaceLabel(configuration: configuration, appearance: appearance, compact: compact)
        } else {
            standardLabel(configuration, compact: compact)
        }
    }

    private func standardLabel(_ configuration: Configuration, compact: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: compact ? 6 : 7)
        return configuration.label
            .font(.callout.weight(.medium))
            .foregroundStyle(ink(for: configuration.role))
            .padding(.horizontal, compact ? 8 : 10)
            .frame(minHeight: compact ? 22 : 27)
            .background(fill, in: shape)
            .overlay {
                shape.fill(.primary.opacity(configuration.isPressed ? 0.14 : 0))
                    .overlay { shape.strokeBorder(outline, lineWidth: 1) }
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .opacity(isEnabled ? 1 : 0.45)
    }

    private struct WorkspaceLabel: View {
        let configuration: Configuration
        let appearance: Appearance
        let compact: Bool
        @State private var isHovered = false

        var body: some View {
            let radius: CGFloat = compact ? 6 : 8
            let prominent = appearance == .prominent
            let ink: Color = if prominent { EchoPanelPalette.primaryInk }
                else if configuration.role == .destructive { .red }
                else if appearance == .quiet { EchoPanelPalette.detailInk }
                else { EchoPanelPalette.consoleTitle }
            let fill: Color = if prominent { EchoPanelPalette.primaryFill }
                else if appearance == .filled { EchoPanelPalette.controlFill }
                else { .clear }

            configuration.label
                .font(.callout.weight(.medium))
                .foregroundStyle(ink)
                .padding(.horizontal, compact ? 8 : 10)
                .frame(minHeight: compact ? 22 : 28)
                .background(fill, in: .rect(cornerRadius: radius))
                .modifier(PanelControlSurface(
                    cornerRadius: radius,
                    isHovered: isHovered,
                    isPressed: configuration.isPressed,
                    isSelected: appearance == .selected,
                    focusInk: ink.opacity(0.78)
                ))
                .onHover { isHovered = $0 }
        }
    }

    private var fill: Color {
        switch appearance {
        case .quiet: .clear
        case .filled: .primary.opacity(0.065)
        case .selected: EchoTheme.controlAccent.opacity(0.24)
        case .prominent: EchoTheme.controlAccent
        }
    }

    private var outline: Color {
        switch appearance {
        case .quiet, .prominent: .clear
        case .filled: .primary.opacity(0.12)
        case .selected: EchoTheme.controlAccent.opacity(0.45)
        }
    }

    private func ink(for role: ButtonRole?) -> Color {
        if appearance == .prominent { return .white }
        if role == .destructive { return .red }
        return appearance == .quiet ? .secondary : .primary
    }
}

struct EchoSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.usesEchoWorkspacePalette) private var usesWorkspacePalette

    var showsLabel = true
    var activeFill = EchoTheme.controlAccent
    var activeInk = Color.white
    var showsTrackOutline = true
    var showsPressFeedback = false

    func makeBody(configuration: Configuration) -> some View {
        switchButton(configuration)
            .accessibilityRepresentation {
                Toggle(isOn: configuration.$isOn) { configuration.label }
                    .toggleStyle(.switch)
            }
    }

    @ViewBuilder
    private func switchButton(_ configuration: Configuration) -> some View {
        let button = Button {
            configuration.isOn.toggle()
        } label: {
            switchLabel(configuration)
        }
        if showsPressFeedback || usesWorkspacePalette {
            button.buttonStyle(SwitchPressStyle(style: self, toggle: configuration))
        } else {
            button.buttonStyle(.plain)
        }
    }

    private func switchLabel(_ configuration: Configuration, isPressed: Bool = false) -> some View {
        HStack(spacing: 0) {
            if showsLabel {
                configuration.label
                    .foregroundStyle(.primary)
                Spacer(minLength: 12)
            }
            track(isOn: configuration.isOn, isPressed: isEnabled && isPressed)
                .frame(minHeight: 24)
                .opacity(isEnabled ? 1 : 0.45)
        }
        .contentShape(Rectangle())
    }

    private func track(isOn: Bool, isPressed: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        let onFill = usesWorkspacePalette ? EchoPanelPalette.switchFill : activeFill
        let onInk = usesWorkspacePalette ? EchoPanelPalette.switchInk : activeInk
        return ZStack {
            shape.fill(isOn ? onFill : .primary.opacity(0.1))
            if !isOn && showsTrackOutline && !usesWorkspacePalette {
                shape.strokeBorder(.primary.opacity(0.18), lineWidth: 1)
            }

            Image(systemName: isOn ? "checkmark" : "minus")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(isOn ? onInk : .secondary)
                .frame(width: 14)
                .offset(x: isOn ? -9 : 9)

            RoundedRectangle(cornerRadius: 5)
                .fill(isOn ? onInk : Color.primary.opacity(0.72))
                .frame(width: 14, height: 14)
                .scaleEffect(isPressed && !reduceMotion ? 0.90 : 1)
                .opacity(isPressed && reduceMotion ? 0.76 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isPressed)
                .offset(x: isOn ? 9 : -9)
        }
        .frame(width: 38, height: 20)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: isOn)
        .accessibilityHidden(true)
    }

    private struct SwitchPressStyle: ButtonStyle {
        let style: EchoSwitchStyle
        let toggle: ToggleStyleConfiguration

        func makeBody(configuration: Configuration) -> some View {
            style.switchLabel(toggle, isPressed: configuration.isPressed)
        }
    }
}

struct EchoMenu<Content: View>: View {
    private let title: String
    private let selection: String?
    private let content: Content

    init(_ title: String, selection: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.selection = selection
        self.content = content()
    }

    var body: some View {
        Menu {
            content
        } label: {
            HStack(spacing: 7) {
                Text(selection ?? title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(EchoButtonStyle())
        .accessibilityLabel(title)
        .accessibilityValue(selection ?? "")
    }
}

struct EchoMenuPicker<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [Value]
    let allowsReselection: Bool
    let optionTitle: (Value) -> String

    init(_ title: String, selection: Binding<Value>, options: [Value],
         allowsReselection: Bool = false, optionTitle: @escaping (Value) -> String) {
        self.title = title
        self._selection = selection
        self.options = options
        self.allowsReselection = allowsReselection
        self.optionTitle = optionTitle
    }

    var body: some View {
        EchoMenu(title, selection: optionTitle(selection)) {
            ForEach(options, id: \.self) { option in
                Button {
                    if allowsReselection || selection != option { selection = option }
                } label: {
                    if selection == option {
                        Label(optionTitle(option), systemImage: "checkmark")
                    } else {
                        Text(optionTitle(option))
                    }
                }
                .accessibilityAddTraits(selection == option ? .isSelected : [])
            }
        }
    }
}

struct EchoSegmentedPicker<Value: Hashable>: View {
    @Environment(\.layoutDirection) private var layoutDirection
    @FocusState private var focusedOption: Value?

    let title: String
    @Binding var selection: Value
    let options: [Value]
    let optionTitle: (Value) -> String

    init(_ title: String, selection: Binding<Value>, options: [Value], optionTitle: @escaping (Value) -> String) {
        self.title = title
        self._selection = selection
        self.options = options
        self.optionTitle = optionTitle
    }

    var body: some View {
        HStack(spacing: 1) {
            ForEach(options, id: \.self) { option in
                let isSelected = selection == option
                Button {
                    if !isSelected { selection = option }
                } label: {
                    Text(optionTitle(option))
                        .fixedSize()
                }
                .buttonStyle(EchoButtonStyle(isSelected ? .selected : .quiet))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .focused($focusedOption, equals: option)
                .onKeyPress(.leftArrow) { move(from: option, by: layoutDirection == .leftToRight ? -1 : 1) }
                .onKeyPress(.rightArrow) { move(from: option, by: layoutDirection == .leftToRight ? 1 : -1) }
            }
        }
        .padding(2)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    private func move(from option: Value, by offset: Int) -> KeyPress.Result {
        guard let index = options.firstIndex(of: option), options.indices.contains(index + offset) else {
            return .ignored
        }
        let next = options[index + offset]
        selection = next
        focusedOption = next
        return .handled
    }
}

extension View {
    func echoTextField(focus: FocusState<Bool>.Binding? = nil) -> some View {
        modifier(EchoTextFieldChrome(focus: focus))
    }
}

private struct EchoTextFieldChrome: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorSchemeContrast) private var contrast
    @FocusState private var isFocused: Bool

    let focus: FocusState<Bool>.Binding?

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 7)
        let fieldFocus = focus ?? $isFocused
        let focused = isEnabled && fieldFocus.wrappedValue
        let border = Color.primary.opacity(contrast == .increased ? 0.6 : 0.13)

        content
            .textFieldStyle(.plain)
            .focused(fieldFocus)
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background {
                shape.fill(.primary.opacity(0.05))
                    .contentShape(shape)
                    .onTapGesture {
                        if isEnabled { fieldFocus.wrappedValue = true }
                    }
                    .accessibilityHidden(true)
            }
            .overlay {
                shape.strokeBorder(focused ? Color(nsColor: .keyboardFocusIndicatorColor) : border,
                                   lineWidth: focused ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }
}
