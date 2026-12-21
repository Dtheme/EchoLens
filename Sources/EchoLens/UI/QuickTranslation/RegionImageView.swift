import SwiftUI

struct RegionRowSurface<Content: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovered = false

    let selected: Bool
    let type: AnchoredRegionTranslationModel.Row
    let onSelect: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        HStack(spacing: 0) {
            Button(action: onSelect) {
                Image(systemName: selected ? "checkmark.circle.fill" : type == .image ? "photo" : "text.alignleft")
                    .font(.system(size: selected ? 15 : 13, weight: .medium))
                    .foregroundStyle(selected ? EchoPanelPalette.liveDot : EchoPanelPalette.detailInk)
                    .frame(width: 34)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(type == .image ? L10n.tr("选择图片") : L10n.tr("选择译文"))
            .accessibilityAddTraits(selected ? .isSelected : [])
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
        .background(EchoPanelPalette.module, in: shape)
        .overlay {
            shape.strokeBorder(
                selected ? EchoPanelPalette.liveDot.opacity(contrast == .increased ? 1 : 0.8)
                    : hovered ? EchoPanelPalette.detailInk.opacity(0.4) : EchoPanelPalette.hairline,
                lineWidth: selected ? (contrast == .increased ? 2 : 1.3) : 0.6
            )
            .allowsHitTesting(false)
        }
        .onHover { hovered = $0 }
    }
}

struct RegionImageRow: View {
    let model: AnchoredRegionTranslationModel
    let original: QuickTranslationImage
    let height: CGFloat
    let onSelect: () -> Void
    let onTogglePreview: () -> Void

    var body: some View {
        let preview = model.displayedImage?.preview
        RegionRowSurface(selected: model.selectedRow == .image, type: .image, onSelect: onSelect) {
            Button(action: onSelect) {
                Image(decorative: preview ?? original.previewCGImage, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .clipShape(.rect(cornerRadius: 5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("region-translated-image")
            .accessibilityLabel(model.imageTitle)
            .accessibilityValue(model.imageNotice ?? (model.selectedRow == .image ? L10n.tr("已选中") : ""))
            .accessibilityAction(named: Text(L10n.tr("放大查看")), onTogglePreview)
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                onSelect()
                onTogglePreview()
            })
            .padding(.vertical, 6)
            .padding(.trailing, 8)
        }
        .frame(height: height)
    }
}

struct RegionImageViewer: View {
    private enum Zoom: CaseIterable {
        case fit, width, actual

        var title: String {
            switch self {
            case .fit: L10n.tr("适应窗口")
            case .width: L10n.tr("适宽")
            case .actual: L10n.tr("实际像素")
            }
        }
    }

    @Environment(\.displayScale) private var scale
    @State private var zoom: Zoom = .fit

    let model: AnchoredRegionTranslationModel
    let original: CGImage
    let onClose: () -> Void

    var body: some View {
        let translated = model.displayedImage
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Button(action: onClose) {
                    Label(model.imageTitle, systemImage: "chevron.backward")
                        .font(.system(size: 14, weight: .semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("返回结果"))
                Text(verbatim: "\(original.width) × \(original.height)")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(EchoPanelPalette.detailInk)
                Spacer(minLength: 4)
                if model.copiedRow == model.selectedRow {
                    Text(L10n.tr("已复制")).font(.system(size: 12)).foregroundStyle(EchoPanelPalette.liveDot)
                } else if let message = model.feedbackMessage ?? model.imageNotice {
                    Text(message).font(.system(size: 12)).foregroundStyle(EchoPanelPalette.warning).lineLimit(1)
                }
                ForEach(Zoom.allCases, id: \.self) { mode in
                    Button(mode.title) { zoom = mode }
                        .buttonStyle(QuickTranslationCommand(appearance: zoom == mode ? .selected : .quiet))
                }
            }
            GeometryReader { geometry in
                let viewport = geometry.size
                let fitWidth = viewport.width / CGFloat(original.width)
                let factor = zoom == .actual ? 1 / scale : zoom == .width ? fitWidth :
                    min(fitWidth, viewport.height / CGFloat(original.height))
                ScrollView([.horizontal, .vertical]) {
                    Image(decorative: translated.map { model.enlargedImage ?? $0.preview } ?? original, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: CGFloat(original.width) * factor, height: CGFloat(original.height) * factor)
                        .frame(minWidth: viewport.width, minHeight: viewport.height)
                        .contentShape(Rectangle())
                        .onTapGesture(count: 2, perform: onClose)
                        .accessibilityLabel(model.imageTitle)
                }
                .background(EchoPanelPalette.module)
                .clipShape(.rect(cornerRadius: 8))
            }
        }
        .padding(14)
        .foregroundStyle(EchoPanelPalette.consoleTitle)
        .background { EchoWorkspaceBackground() }
        .clipShape(.rect(cornerRadius: 15))
    }
}
