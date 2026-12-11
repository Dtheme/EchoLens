import SwiftUI

struct CloudGlossaryField: View {
    private struct Preset: Identifiable, Codable {
        let id: UUID
        let name: String
        let text: String
    }

    @Binding var text: String
    @AppStorage("cloudGlossaryPresets") private var presetData = Data()
    @FocusState private var isFocused: Bool
    @State private var showsSave = false
    @State private var name = ""
    @State private var deleting: Preset?
    @State private var presets: [Preset] = []

    private var selected: Preset? { presets.first { $0.text == text } }
    private var cleanedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text("术语与背景")
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: 0)

                glossaryMenu
                    .frame(maxWidth: 240, alignment: .trailing)

                Text("\(text.count) / 500 字")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(text.count > 500 ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .fixedSize(horizontal: true, vertical: false)
            }

            TextField(
                "术语与背景",
                text: $text,
                prompt: Text("每行一条，例如 发布计划 → release plan"),
                axis: .vertical
            )
            .labelsHidden()
            .lineLimit(3...6)
            .echoTextField(focus: $isFocused)
            .accessibilityLabel("术语与背景")
            .onChange(of: isFocused) { _, focused in
                if !focused {
                    clampIfNeeded()
                }
            }
            .onDisappear(perform: clampIfNeeded)

            if text.count > 500 {
                Text("超出 500 字的部分将在离开输入框时截断")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .background(EchoPanelPalette.channel, in: .rect(cornerRadius: PanelMetrics.tileRadius))
        .onAppear { syncPresets() }
        .onChange(of: presetData) { _, _ in syncPresets() }
        .sheet(isPresented: $showsSave) { saveSheet }
        .alert("删除术语库？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("取消", role: .cancel) { deleting = nil }
            Button("删除", role: .destructive) {
                if let deleting { store(presets.filter { $0.id != deleting.id }) }
                deleting = nil
            }
        } message: {
            if let deleting { Text(deleting.name) }
        }
    }

    private var glossaryMenu: some View {
        EchoMenu("术语库", selection: selected?.name ?? "术语库") {
            ForEach(presets) { preset in
                Button(preset.name) { text = preset.text }
            }
            if !presets.isEmpty { Divider() }
            Button("保存为术语库…") {
                name = ""
                showsSave = true
            }
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            if let selected {
                Button("删除当前术语库…", role: .destructive) { deleting = selected }
            }
        }
    }

    private var saveSheet: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("保存术语库").font(.headline)
            TextField("名称", text: $name).echoTextField()
            HStack {
                Spacer()
                Button("取消") { showsSave = false }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    clampIfNeeded()
                    store(presets + [Preset(id: UUID(), name: cleanedName, text: text)])
                    showsSave = false
                }
                .buttonStyle(EchoButtonStyle(.prominent))
                .keyboardShortcut(.defaultAction)
                .disabled(cleanedName.isEmpty || presets.contains { $0.name.caseInsensitiveCompare(cleanedName) == .orderedSame })
            }
            .buttonStyle(EchoButtonStyle())
        }
        .padding(19)
        .frame(width: 342)
        .echoWorkspaceStyle()
    }

    private func syncPresets() {
        presets = (try? JSONDecoder().decode([Preset].self, from: presetData)) ?? []
    }

    private func store(_ newPresets: [Preset]) {
        if let data = try? JSONEncoder().encode(newPresets) {
            presets = newPresets
            presetData = data
        }
    }

    private func clampIfNeeded() {
        if text.count > 500 {
            text = String(text.prefix(500))
        }
    }
}
