import SwiftUI

struct EchoSlider: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.layoutDirection) private var layoutDirection
    @Environment(\.usesEchoWorkspacePalette) private var usesWorkspacePalette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool
    @GestureState private var isDragging = false
    @State private var focusActivity: UUID?
    @State private var pointerEditing = false
    @State private var pointerFocused = false
    @Binding private var value: Double

    private let range: ClosedRange<Double>
    private let step: Double
    private let label: String
    private let accessibilityValue: String?
    private let onEditingChanged: (Bool) -> Void
    private let thumbWidth: CGFloat = 14

    init(
        value: Binding<Double>,
        in range: ClosedRange<Double>,
        step: Double,
        label: String,
        accessibilityValue: String? = nil,
        onEditingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        _value = value
        self.range = range
        self.step = step
        self.label = label
        self.accessibilityValue = accessibilityValue
        self.onEditingChanged = onEditingChanged
    }

    var body: some View {
        GeometryReader { geometry in
            let travel = max(0, geometry.size.width - thumbWidth)
            let progress = (clamped(value) - range.lowerBound) / (range.upperBound - range.lowerBound)
            let position = travel * progress
            let accent = usesWorkspacePalette ? EchoPanelPalette.liveDot : EchoTheme.controlAccent
            let showsFocusPoint = isEnabled && isFocused && (isDragging || focusActivity != nil)
            let showsKeyboardRing = isEnabled && isFocused && !pointerFocused && !isDragging
            let focusedSage = Color(red: 0.27, green: 0.43, blue: 0.34)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                    .frame(height: 5)

                Capsule()
                    .fill(accent)
                    .frame(width: position + thumbWidth / 2, height: 5)

                Circle()
                    .fill(showsFocusPoint && usesWorkspacePalette ? focusedSage : accent)
                    .overlay {
                        Circle()
                            .fill(.white)
                            .frame(width: 4, height: 4)
                            .opacity(showsFocusPoint ? 1 : 0)
                    }
                    .frame(width: thumbWidth, height: thumbWidth)
                    .overlay {
                        Circle()
                            .strokeBorder(accent.opacity(0.78), lineWidth: 1)
                            .frame(width: thumbWidth + 4, height: thumbWidth + 4)
                            .opacity(showsKeyboardRing ? 1 : 0)
                    }
                    .animation(reduceMotion ? nil : PanelMotion.feedback, value: showsFocusPoint)
                    .animation(reduceMotion ? nil : PanelMotion.feedback, value: showsKeyboardRing)
                    .offset(x: layoutDirection == .leftToRight ? position : -position)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, dragging, _ in dragging = isEnabled }
                    .onChanged { drag in
                        guard isEnabled, travel > 0 else { return }
                        if !pointerEditing {
                            pointerFocused = true
                            pointerEditing = true
                            onEditingChanged(true)
                        }
                        if !isFocused { isFocused = true }
                        let x = layoutDirection == .leftToRight
                            ? drag.location.x
                            : geometry.size.width - drag.location.x
                        let progress = (x - thumbWidth / 2) / travel
                        setValue(range.lowerBound + progress * (range.upperBound - range.lowerBound))
                    }
                    .onEnded { _ in finishPointerEditing() }
            )
        }
        .frame(minWidth: 44, minHeight: 22, maxHeight: 22)
        .opacity(isEnabled ? 1 : 0.45)
        .focusable(isEnabled)
        .focused($isFocused)
        .focusEffectDisabled()
        .onChange(of: isFocused) { _, focused in
            if !focused {
                pointerFocused = false
                finishPointerEditing()
            }
            focusActivity = focused && isEnabled ? UUID() : nil
        }
        .onChange(of: isDragging) { _, dragging in
            if !dragging { finishPointerEditing() }
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { finishPointerEditing() }
        }
        .onDisappear {
            finishPointerEditing()
            pointerFocused = false
            focusActivity = nil
        }
        .task(id: isDragging ? nil : focusActivity) {
            guard !isDragging, let activity = focusActivity else { return }
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, focusActivity == activity else { return }
            focusActivity = nil
        }
        .onMoveCommand { direction in
            guard isEnabled else { return }
            switch direction {
            case .up:
                setValue(value + step)
            case .down:
                setValue(value - step)
            case .left:
                setValue(value + (layoutDirection == .leftToRight ? -step : step))
            case .right:
                setValue(value + (layoutDirection == .leftToRight ? step : -step))
            @unknown default:
                return
            }
            pointerFocused = false
            focusActivity = UUID()
        }
        .accessibilityRepresentation {
            let slider = Slider(value: $value, in: range, step: step) { Text(label) }
                .disabled(!isEnabled)
            if let accessibilityValue {
                slider.accessibilityValue(Text(accessibilityValue))
            } else {
                slider
            }
        }
    }

    private func finishPointerEditing() {
        guard pointerEditing else { return }
        pointerEditing = false
        onEditingChanged(false)
        if isEnabled && isFocused { focusActivity = UUID() }
    }

    private func setValue(_ proposedValue: Double) {
        let steps = ((clamped(proposedValue) - range.lowerBound) / step).rounded()
        let newValue = clamped(range.lowerBound + steps * step)
        if newValue != value {
            value = newValue
        }
    }

    private func clamped(_ value: Double) -> Double {
        min(max(value, range.lowerBound), range.upperBound)
    }
}

struct EchoStepper: View {
    @Environment(\.isEnabled) private var isEnabled
    @Binding private var value: Int

    private let range: ClosedRange<Int>
    private let label: String

    init(value: Binding<Int>, in range: ClosedRange<Int>, label: String) {
        _value = value
        self.range = range
        self.label = label
    }

    var body: some View {
        HStack(spacing: 0) {
            stepButton("minus", title: L10n.tr("减少%@", label), step: -1)
                .disabled(value <= range.lowerBound)

            Rectangle()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 1, height: 12)

            stepButton("plus", title: L10n.tr("增加%@", label), step: 1)
                .disabled(value >= range.upperBound)
        }
        .controlSize(.small)
        .buttonRepeatBehavior(.enabled)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
        .accessibilityRepresentation {
            Stepper(value: $value, in: range) { Text(label) }
                .disabled(!isEnabled)
        }
    }

    private func stepButton(_ symbol: String, title: String, step: Int) -> some View {
        Button {
            value = min(max(value + step, range.lowerBound), range.upperBound)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 12)
        }
        .buttonStyle(EchoButtonStyle(.quiet))
        .accessibilityLabel(title)
    }
}
