import SwiftUI

struct PluginLogoPicker: View {
    let plugin: QuickActionPlugin
    let plugins: QuickActionPlugins
    @State private var choosing = false
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        Group {
            if plugin.logo == nil {
                Button { choosing = true } label: { emblem }
            } else {
                Menu {
                    Button(L10n.tr("更换插件图标…"), systemImage: "photo") { choosing = true }
                    Button(L10n.tr("恢复默认图标"), systemImage: "arrow.counterclockwise") { save(nil) }
                } label: {
                    emblem
                }
                .menuStyle(.button)
                .menuIndicator(.hidden)
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(saving)
        .help(L10n.tr("更换插件图标…"))
        .accessibilityLabel(L10n.tr("更换插件图标…"))
        .accessibilityIdentifier("plugin-logo-" + plugin.id)
        .fileImporter(isPresented: $choosing, allowedContentTypes: PluginLogo.types) { result in
            switch result {
            case .success(let url): save(url)
            case .failure(let failure): error = failure.localizedDescription
            }
        }
        .alert(L10n.tr("无法更改插件图标"), isPresented: Binding(
            get: { error != nil }, set: { if !$0 { error = nil } }
        )) {
            Button(L10n.tr("关闭"), role: .cancel) {}
        } message: { Text(verbatim: error ?? "") }
    }

    private var emblem: some View {
        PluginEmblem(plugin: plugin, size: 54)
            .overlay(alignment: .bottomTrailing) {
                Group {
                    if saving { ProgressView().controlSize(.mini) }
                    else { Image(systemName: "pencil").font(.system(size: 11, weight: .semibold)) }
                }
                .frame(width: 20, height: 20)
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().strokeBorder(EchoPanelPalette.hairline))
                .offset(x: 3, y: 3)
            }
            .contentShape(Rectangle())
    }

    private func save(_ url: URL?) {
        guard !saving else { return }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await plugins.setLogo(from: url, for: plugin)
            } catch CocoaError.fileReadCorruptFile {
                error = L10n.tr("请选择不超过 20 MB、6,400 万像素的 PNG、JPEG、HEIC 或 WebP 图片。")
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
