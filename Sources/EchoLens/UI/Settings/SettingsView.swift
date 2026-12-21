import SwiftUI

enum SettingsSection: String, CaseIterable, Identifiable {
    case general
    case shortcuts
    case audio
    case language
    case translation
    case appearance

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return L10n.tr("通用")
        case .shortcuts: return L10n.tr("快捷键")
        case .audio: return L10n.tr("音频")
        case .language: return L10n.tr("语言")
        case .translation: return L10n.tr("翻译")
        case .appearance: return L10n.tr("外观")
        }
    }

    var systemImage: String? {
        switch self {
        case .general: return "gearshape"
        case .shortcuts: return "keyboard"
        case .audio: return "waveform"
        case .language: return "character.bubble"
        case .translation: return "globe"
        case .appearance: return nil
        }
    }
}

struct SettingsView: View {
    @Binding var selection: SettingsSection
    @FocusState private var focusedSection: SettingsSection?

    var body: some View {
        HStack(spacing: 0) {
            sidebar

            VStack(alignment: .leading, spacing: 0) {
                Text(selection.title)
                    .font(.system(size: 26, weight: .semibold))
                    .tracking(-0.3)
                    .accessibilityAddTraits(.isHeader)
                    .settingsColumn()
                    .padding(.top, 25)
                    .padding(.bottom, 18)

                Group {
                    switch selection {
                    case .general: GeneralSettingsTab(settingsSection: $selection)
                    case .shortcuts: ShortcutSettings()
                    case .audio: AudioSettingsTab()
                    case .language: LanguageSettingsTab()
                    case .translation: TranslationSettingsTab()
                    case .appearance: AppearanceSettingsTab()
                    }
                }
                .toggleStyle(EchoSwitchStyle())
                .buttonStyle(EchoButtonStyle())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 660, minHeight: 420)
        .echoWorkspaceStyle()
    }

    private var sidebar: some View {
        VStack(spacing: 5) {
            ForEach(SettingsSection.allCases) { section in
                let selected = selection == section
                Button {
                    selection = section
                    focusedSection = section
                } label: {
                    HStack(spacing: 10) {
                        Group {
                            if let systemImage = section.systemImage {
                                Image(systemName: systemImage)
                            } else {
                                Image(nsImage: EchoBubbleIcon.appearance)
                                    .renderingMode(.template)
                            }
                        }
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 20)
                        .foregroundStyle(selected ? EchoPanelPalette.liveDot : EchoPanelPalette.iconInk)
                        .accessibilityHidden(true)

                        Text(section.title)
                            .font(.system(size: 13, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? EchoPanelPalette.consoleTitle : EchoPanelPalette.consoleInk)
                    }
                    .padding(.horizontal, 11)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                }
                .buttonStyle(PanelControlButtonStyle(cornerRadius: 9, isSelected: selected))
                .focused($focusedSection, equals: section)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .onKeyPress(.upArrow) { moveSelection(from: section, by: -1) }
                .onKeyPress(.downArrow) { moveSelection(from: section, by: 1) }
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 23)
        .frame(width: 164)
        .background(EchoPanelPalette.module.opacity(0.55))
        .onChange(of: selection) { _, section in
            if focusedSection != nil { focusedSection = section }
        }
    }

    private func moveSelection(from section: SettingsSection, by offset: Int) -> KeyPress.Result {
        let sections = SettingsSection.allCases
        guard let index = sections.firstIndex(of: section), sections.indices.contains(index + offset) else {
            return .ignored
        }
        let next = sections[index + offset]
        selection = next
        focusedSection = next
        return .handled
    }
}

struct SettingsPane<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 19) {
                content
            }
            .settingsColumn()
            .padding(.top, 3)
            .padding(.bottom, 27)
        }
        .labeledContentStyle(SettingsValueRowStyle())
        .disclosureGroupStyle(SettingsDisclosureStyle())
    }
}

struct SettingsDisclosureStyle: DisclosureGroupStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                configuration.isExpanded.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.forward")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 11)
                        .accessibilityHidden(true)

                    configuration.label
                }
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            }
            .buttonStyle(PanelControlButtonStyle(cornerRadius: 7))
            .accessibilityValue(Text(configuration.isExpanded ? L10n.tr("已展开") : L10n.tr("已收起")))

            if configuration.isExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    configuration.content
                }
            }
        }
    }
}

extension View {
    func settingsColumn() -> some View {
        frame(maxWidth: 900, alignment: .leading)
            .padding(.horizontal, 26)
            .frame(maxWidth: .infinity)
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String?
    let content: Content

    init(_ title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let title {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }
            content
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(EchoPanelPalette.module, in: .rect(cornerRadius: PanelMetrics.groupRadius))
    }
}

private struct SettingsValueRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        SettingsValueRowLayout {
            VStack(alignment: .leading) { configuration.label }
            VStack(alignment: .leading) { configuration.content }
        }
    }
}

struct SettingsValueRowLayout: Layout {
    private let horizontalSpacing: CGFloat = 14
    private let verticalSpacing: CGFloat = 7

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let row = measure(width: proposal.width, subviews: subviews)
        let height = row.stacked
            ? row.label.height + verticalSpacing + row.value.height
            : max(row.label.height, row.value.height)
        return CGSize(width: row.width, height: max(34, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let row = measure(width: bounds.width, subviews: subviews)
        if row.stacked {
            let valueY = bounds.minY + row.label.height + verticalSpacing
            subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(row.label))
            subviews[1].place(at: CGPoint(x: bounds.minX, y: valueY), anchor: .topLeading, proposal: ProposedViewSize(row.value))
        } else {
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(row.label))
            subviews[1].place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: ProposedViewSize(row.value))
        }
    }

    private func measure(
        width proposedWidth: CGFloat?, subviews: Subviews
    ) -> (width: CGFloat, label: CGSize, value: CGSize, stacked: Bool) {
        let label = subviews[0].sizeThatFits(.unspecified)
        let value = subviews[1].sizeThatFits(.unspecified)
        let idealWidth = label.width + horizontalSpacing + value.width
        guard let proposedWidth, proposedWidth.isFinite else { return (idealWidth, label, value, false) }
        let width = max(proposedWidth, 0)
        if width >= idealWidth {
            let proposal = ProposedViewSize(width: width - label.width - horizontalSpacing, height: nil)
            return (width, label, subviews[1].sizeThatFits(proposal), false)
        }
        let proposal = ProposedViewSize(width: width, height: nil)
        return (width, subviews[0].sizeThatFits(proposal), subviews[1].sizeThatFits(proposal), true)
    }
}
