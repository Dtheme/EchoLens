import SwiftUI

struct PluginHelpButton<Content: View>: View {
    let label: String
    let identifier: String
    var symbol = "exclamationmark.circle"
    var warning = false
    @ViewBuilder let content: Content
    @State private var showing = false

    var body: some View {
        Button { showing.toggle() } label: {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .foregroundStyle(warning ? EchoPanelPalette.warning : EchoPanelPalette.consoleInk)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
        .popover(isPresented: $showing) {
            ViewThatFits(in: .vertical) {
                content.fixedSize(horizontal: false, vertical: true)
                ScrollView { content }
            }
            .frame(width: 310, alignment: .leading)
            .frame(maxHeight: 420)
            .padding(18)
        }
    }
}

struct PluginInformation: View {
    let manifest: PluginManifest
    let digest: String
    var folder: URL?
    var note: String?
    var incompatibleSettings: [String] = []
    var requiresTrust = false

    var body: some View {
        PluginHelpButton(label: L10n.tr("插件详情"), identifier: "plugin-information-" + manifest.id,
                         symbol: folder == nil ? "info.circle" : "exclamationmark.circle",
                         warning: requiresTrust || !incompatibleSettings.isEmpty) {
            information
        }
    }

    private var information: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: manifest.title + "  " + manifest.version).font(.headline)
            Text(verbatim: manifest.id).fixedSize(horizontal: false, vertical: true)
            if let note {
                Text(note).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            if let folder {
                Text(verbatim: folder.path).font(.callout).lineLimit(3).truncationMode(.middle)
                Text(verbatim: manifest.commands.map { "/" + $0.keyword }.joined(separator: "  "))
                    .font(.callout.monospaced()).fixedSize(horizontal: false, vertical: true)
                if manifest.commands.contains(where: { $0.browserAction != nil }) {
                    Text(L10n.tr("也可直接键入中文指令，按回车在默认浏览器中打开。"))
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            if !incompatibleSettings.isEmpty {
                Text(L10n.tr("无法保留的设置")).font(.headline).foregroundStyle(EchoPanelPalette.warning)
                Text(verbatim: incompatibleSettings.joined(separator: "\n"))
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
            }
            Text(PluginDetailView.warning).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: "SHA-256  " + digest)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .textSelection(.enabled)
    }
}
