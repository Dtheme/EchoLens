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
            .accessibilityLabel(type == .image ? "选择图片" : "选择译文")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .help(type == .image ? "选择译图（↑）" : "选择译文（↓）")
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
            .accessibilityLabel(model.imageTitle)
            .accessibilityValue(model.imageNotice ?? (model.selectedRow == .image ? "已选中" : ""))
            .accessibilityAction(named: Text("放大查看"), onTogglePreview)
            .help(preview == nil ? "双击放大" : "双击放大，按住 ⌥ 对照原图")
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

struct RegionImageViewer<CopyButton: View>: View {
    private enum Zoom: String, CaseIterable { case fit = "适应窗口", width = "适宽", actual = "实际像素" }
    @Environment(\.displayScale) private var scale
    @State private var zoom: Zoom = .fit

    let model: AnchoredRegionTranslationModel
    let original: CGImage
    let onClose: () -> Void
    @ViewBuilder let copyButton: () -> CopyButton

    var body: some View {
        let translated = model.displayedImage
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text(model.imageTitle)
                    .font(.system(size: 14, weight: .semibold))
                Text(verbatim: "\(original.width) × \(original.height)")
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(EchoPanelPalette.detailInk)
                Spacer()
                ForEach(Zoom.allCases, id: \.self) { mode in
                    Button(mode.rawValue) { zoom = mode }
                        .buttonStyle(QuickTranslationCommand(appearance: zoom == mode ? .selected : .quiet))
                }
                Button(action: onClose) { Image(systemName: "xmark") }
                    .buttonStyle(QuickTranslationCommand())
                    .help("返回结果（Esc）")
                    .accessibilityLabel("返回结果")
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
                        .accessibilityLabel(model.imageTitle)
                }
                .background(EchoPanelPalette.module)
                .clipShape(.rect(cornerRadius: 8))
            }
            HStack {
                Text(model.feedbackMessage ?? model.imageNotice ?? "按住 ⌥ 对照原图　·　↑↓ 选择复制内容")
                    .font(.system(size: 12))
                    .foregroundStyle(EchoPanelPalette.detailInk)
                Spacer()
                copyButton()
            }
        }
        .padding(14)
        .foregroundStyle(EchoPanelPalette.consoleTitle)
        .background { EchoWorkspaceBackground() }
        .clipShape(.rect(cornerRadius: 15))
    }
}
