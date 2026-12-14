import SwiftUI

struct DocumentImportView: View {
    let chooseFiles: () -> Void
    private let documents = ["PDF", "DOC", "DOCX", "RTF", "Markdown", "TXT"]
    private let subtitles = ["SRT", "VTT", "ASS", "SSA"]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: -22) {
                folio("A", translation: false)
                    .rotationEffect(.degrees(-10)).offset(y: 4)
                folio("文", translation: true).rotationEffect(.degrees(8))
            }
            .accessibilityHidden(true)
            .padding(.bottom, 36)
            Text("拖入文档或字幕").font(.system(size: 26, weight: .semibold))
                .foregroundStyle(EchoPanelPalette.consoleTitle)
            Text("逐段对照原文与译文，校订后导出单语或双语文件。")
                .font(.system(size: 14)).foregroundStyle(EchoPanelPalette.detailInk)
                .padding(.top, 10).padding(.bottom, 24)
            Button(action: chooseFiles) {
                Label("选择文件…", systemImage: "folder").padding(.horizontal, 14).padding(.vertical, 3)
            }
            .buttonStyle(EchoButtonStyle(.prominent)).controlSize(.large)
            ViewThatFits(in: .horizontal) {
                formatTags(documents + subtitles)
                VStack(spacing: 7) {
                    formatTags(documents)
                    formatTags(subtitles)
                }
            }
            .padding(.horizontal, 32)
            .padding(.top, 28)
            Text("支持批量添加，最多 30 个文件").padding(.top, 12)
        }
        .font(.callout)
        .foregroundStyle(EchoPanelPalette.detailInk)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func formatTags(_ names: [String]) -> some View {
        HStack(spacing: 7) {
            ForEach(names, id: \.self) { name in
                Text(name)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(EchoPanelPalette.iconInk)
                    .padding(.horizontal, 9)
                    .frame(height: 23)
                    .background(EchoPanelPalette.controlFill.opacity(0.68), in: .rect(cornerRadius: 6))
                    .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(EchoPanelPalette.hairline) }
            }
        }.fixedSize()
    }

    private func folio(_ glyph: String, translation: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(glyph).font(.system(size: 31, weight: .medium, design: .serif))
            ForEach(0..<4, id: \.self) { line in
                Capsule().opacity(0.42).frame(width: line == 3 ? 41 : 68, height: 3)
            }
        }
        .padding(16)
        .foregroundStyle(translation ? EchoPanelPalette.switchInk : EchoPanelPalette.consoleInk)
        .background(translation ? EchoPanelPalette.switchFill : EchoPanelPalette.surface, in: .rect(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).stroke(EchoPanelPalette.hairline) }
        .shadow(color: .black.opacity(0.13), radius: 9, y: 6)
    }
}

struct DocumentFileDrop: ViewModifier {
    let add: ([URL]) -> Void
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .overlay {
                if targeted { DocumentDropHighlight() }
            }
            .dropDestination(for: URL.self) { urls, _ in
                targeted = false
                add(urls)
            }
            .onDropSessionUpdated { session in
                let active = session.phase == .entering || session.phase == .active
                if targeted != active { targeted = active }
            }
    }
}

struct DocumentDropHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12)
            .fill(EchoPanelPalette.selectionFill.opacity(0.7))
            .strokeBorder(EchoPanelPalette.liveDot.opacity(0.88), lineWidth: 1.5)
            .padding(5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
