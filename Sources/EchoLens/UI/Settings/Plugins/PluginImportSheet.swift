import SwiftUI

struct PluginImportSheet: View {
    let session: PluginImportSession
    let chooseAgain: () -> Void
    let finish: (String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorSchemeContrast) private var contrast

    private var listHeight: CGFloat {
        max(102, min(336, CGFloat(session.folders.count) * 106 - 4))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                if session.phase == .review, session.hasCandidates, session.items.count > 1 {
                    Text(L10n.tr("已选 %@ 项", String(session.selection.count)))
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            if session.phase == .checking || session.phase == .installing {
                ProgressView(value: Double(session.count), total: Double(max(1, session.total)))
                    .frame(height: listHeight)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(session.items) { item in row(item) }
                    }
                    .padding(3)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(height: listHeight)
            }
            HStack(spacing: 12) {
                if session.phase == .review || session.hasErrors {
                    Button(L10n.tr("重新选择…"), action: chooseAgain)
                        .accessibilityIdentifier("plugin-review-choose")
                }
                Spacer()
                if session.phase == .finished {
                    Button(L10n.tr("完成")) { finish(nil) }.keyboardShortcut(.defaultAction)
                } else {
                    Button(session.phase == .review && !session.hasCandidates
                        ? L10n.tr("关闭") : L10n.tr("取消")) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityIdentifier("plugin-review-cancel")
                    if session.phase == .review && session.hasCandidates {
                        Button(actionTitle, action: apply)
                            .keyboardShortcut(session.needsTrust ? nil : .defaultAction)
                            .buttonStyle(.borderedProminent)
                            .disabled(session.selection.isEmpty)
                            .accessibilityIdentifier("plugin-review-apply")
                    }
                }
            }
            .disabled(session.phase == .installing)
        }
        .padding(22)
        .frame(width: 540)
        .background(EchoPanelPalette.surface)
        .interactiveDismissDisabled(session.phase == .installing)
        .task { if session.phase == .checking { await session.check() } }
    }

    private var title: String {
        switch session.phase {
        case .checking: L10n.tr("正在检查插件…")
        case .review:
            if session.hasCandidates { L10n.tr("确认插件") }
            else if session.hasErrors { L10n.tr("检查结果") }
            else { L10n.tr("已安装相同版本") }
        case .installing: L10n.tr("正在导入插件…")
        case .finished: L10n.tr("导入结果")
        }
    }

    private var actionTitle: String {
        if session.needsTrust { return session.containsNew ? L10n.tr("信任更新并导入") : L10n.tr("信任并更新") }
        if session.items.count == 1, let plan = session.items.first?.plan {
            if plan.repairsCopy { return L10n.tr("修复副本") }
            return plan.result == .updated ? L10n.tr("更新插件") : L10n.tr("导入插件")
        }
        if session.selected.allSatisfy({ $0.result == .updated }) { return L10n.tr("更新所选") }
        return L10n.tr("导入所选")
    }

    private func note(_ plan: PluginImportSession.Plan) -> String? {
        guard session.phase == .review else { return nil }
        switch plan.result {
        case .installed: return L10n.tr("新插件默认停用。导入后可在详情页查看用法并确认启用。")
        case .updated: return L10n.tr("更新会保留兼容的设置和启用状态。")
        case .unchanged: return nil
        }
    }

    private func issue(_ item: PluginImportSession.Item, conflict: Bool) -> (title: String, detail: String)? {
        if conflict { return (L10n.tr("选择冲突"), L10n.tr("与已选插件冲突，取消勾选另一项后可改选。")) }
        guard let error = item.error else { return nil }
        if error == .manifest && item.folder.pathExtension.lowercased() == "zip" {
            return (L10n.tr("需要解压"), L10n.tr("请先解压，再选择插件文件夹。"))
        }
        let title = switch error {
        case .package, .binary: L10n.tr("校验失败")
        case .packageVersion: L10n.tr("不支持的格式")
        case .manifest: L10n.tr("无效插件")
        case .conflict: L10n.tr("指令冲突")
        case .olderVersion: L10n.tr("版本较低")
        case .versionInUse: L10n.tr("版本冲突")
        case .changed: L10n.tr("文件已更改")
        default: L10n.tr("导入失败")
        }
        return (title, error.localizedDescription)
    }

    private func apply() {
        let trust = session.needsTrust
        Task {
            await session.apply(trustingUpdates: trust)
            guard session.phase == .finished, !session.hasErrors else { return }
            let added = session.successful
            let single = added.count == 1 && added.first?.plan?.result == .installed
            finish(single ? added.first?.installedID : nil)
        }
    }

    private func row(_ item: PluginImportSession.Item) -> some View {
        let selected = session.selection.contains(item.id)
        let conflict = session.conflicts(item)
        let reviewing = session.phase == .review
        let problem = issue(item, conflict: conflict)
        let manifest = item.plan?.manifest
        return HStack(spacing: 11) {
            if reviewing && item.canImport && session.items.count > 1 {
                Toggle(manifest?.title ?? "", isOn: Binding(
                    get: { selected }, set: { session.select(item, $0) }
                ))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(conflict)
                .accessibilityLabel(manifest?.title ?? "")
                .accessibilityIdentifier("plugin-include-" + (manifest?.id ?? ""))
            }
            if let manifest {
                PluginEmblem(manifest: manifest, size: 42)
            } else {
                Image(systemName: PluginPackage.accepts(item.folder) ? "shippingbox" :
                    (item.folder.pathExtension.lowercased() == "zip" ? "doc.zipper" : "folder")).font(.title)
                    .foregroundStyle(EchoPanelPalette.warning).frame(width: 42)
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: manifest?.title ?? item.folder.lastPathComponent)
                        .font(.headline).lineLimit(1).truncationMode(.middle)
                    if let plan = item.plan {
                        Text(verbatim: version(plan))
                            .font(.caption.monospacedDigit()).lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(EchoPanelPalette.secondaryText(contrast))
                    }
                }
                if let plan = item.plan {
                    Text(verbatim: plan.manifest.id)
                        .font(.caption).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(EchoPanelPalette.secondaryText(contrast))
                    Text(verbatim: plan.manifest.commands.map { "/" + $0.keyword }.joined(separator: "  "))
                        .font(.caption.monospaced()).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let problem {
                Text(problem.title).font(.callout.weight(.medium)).foregroundStyle(EchoPanelPalette.warning)
                    .lineLimit(2).layoutPriority(1)
                PluginHelpButton(label: problem.title, identifier: "plugin-review-issue", warning: true) {
                    VStack(alignment: .leading, spacing: 9) {
                        Text(verbatim: problem.title).font(.headline)
                        Text(verbatim: problem.detail)
                        Text(verbatim: item.folder.path).font(.callout).foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                }
            } else if let plan = item.plan {
                if let target = item.installedID ?? (plan.result == .unchanged ? plan.previous?.id : nil),
                   !reviewing || !session.hasCandidates {
                    Button { finish(target) } label: {
                        HStack(spacing: 4) {
                            Text(status(plan, installed: item.installedID != nil))
                            Image(systemName: "chevron.forward").font(.caption)
                        }
                    }
                    .buttonStyle(.plain)
                    .help(L10n.tr("插件详情"))
                    .accessibilityIdentifier("plugin-import-details-" + plan.manifest.id)
                } else if reviewing {
                    Text(status(plan, installed: false)).font(.callout.weight(.medium))
                        .foregroundStyle(EchoPanelPalette.liveDot).lineLimit(3)
                        .frame(maxWidth: 114, alignment: .trailing)
                        .multilineTextAlignment(.trailing)
                        .layoutPriority(1)
                } else {
                    Text(L10n.tr("已跳过")).font(.callout).foregroundStyle(.secondary)
                }
                PluginInformation(manifest: plan.manifest, digest: plan.digest, folder: item.folder,
                                  note: note(plan), incompatibleSettings: plan.incompatibleSettings,
                                  requiresTrust: reviewing && plan.requiresTrust)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 96)
        .background {
            if let manifest {
                PluginCover(art: PluginArtwork(icon: manifest.icon), compact: true)
            } else { EchoPanelPalette.controlFill }
        }
        .clipShape(.rect(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(selected && reviewing ? EchoPanelPalette.liveDot.opacity(0.55) : EchoPanelPalette.hairline)
                .allowsHitTesting(false)
        }
        .help(item.folder.path)
    }

    private func version(_ plan: PluginImportSession.Plan) -> String {
        if plan.result == .updated, !plan.repairsCopy, let old = plan.previous {
            return "v" + old.manifest.version + " → " + plan.manifest.version
        }
        return "v" + plan.manifest.version
    }

    private func status(_ plan: PluginImportSession.Plan, installed: Bool) -> String {
        if plan.result == .unchanged { return L10n.tr("已安装") }
        if installed { return plan.result == .updated ? L10n.tr("已更新") : L10n.tr("已导入") }
        if plan.repairsCopy { return L10n.tr("修复副本") }
        if plan.requiresTrust { return L10n.tr("更新并保持启用") }
        return plan.result == .updated ? L10n.tr("更新") : L10n.tr("新增")
    }
}
