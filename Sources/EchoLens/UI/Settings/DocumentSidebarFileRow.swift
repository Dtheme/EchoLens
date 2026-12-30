import SwiftUI

struct DocumentSidebarFileRow: View {
    let document: DocumentTranslationView.QueuedDocument
    let showsFolder: Bool
    let isQueued: Bool
    let isActive: Bool
    let canRemove: Bool
    let onRemove: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: document.format.isSubtitle ? "captions.bubble" : "doc.text")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(EchoPanelPalette.iconInk)
                .frame(width: 24, height: 28)
                .background(EchoPanelPalette.controlFill, in: .rect(cornerRadius: 6))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(document.url.lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if showsFolder {
                    Text(verbatim: (document.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption)
                        .foregroundStyle(EchoPanelPalette.detailInk)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                HStack(spacing: 7) {
                    if !hasError && !isActive {
                        Text(document.format.badgeTitle)
                            .foregroundStyle(EchoPanelPalette.iconInk)
                    }
                    Text(subtitle)
                        .foregroundStyle(hasError ? EchoPanelPalette.warning : EchoPanelPalette.detailInk)
                }
                .font(.system(size: 11))
                .monospacedDigit()
                .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isHovered && canRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L10n.tr("移除"))
                .accessibilityLabel(L10n.tr("移除 %@", document.url.lastPathComponent))
            } else if isActive && document.completedSegments > 0 {
                ProgressView(value: document.progressFraction)
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                    .accessibilityLabel(L10n.tr("翻译进度"))
            } else if !isQueued && (document.isParsing || isActive) {
                ProgressView()
                    .controlSize(.small)
            } else if hasError {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(EchoPanelPalette.warning)
                    .accessibilityHidden(true)
            } else if document.isTranslated {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(EchoPanelPalette.liveDot)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .help(document.url.path)
        .accessibilityActions {
            if canRemove {
                Button(L10n.tr("移除 %@", document.url.lastPathComponent), action: onRemove)
            }
        }
    }

    private var hasError: Bool {
        document.parseFailure != nil || document.translationFailure != nil
    }

    private var subtitle: String {
        if let err = document.parseFailure ?? document.translationFailure {
            return err
        }
        if document.isParsing {
            return isQueued ? L10n.tr("等待解析…") : L10n.tr("解析中…")
        }
        let total = document.totalSegments
        if isActive {
            let progress = "\(document.completedSegments) / \(total)"
            guard let seconds = document.estimatedRemainingSeconds, seconds >= 1 else { return progress }
            let time = seconds >= 60 ? L10n.tr("%@ 分钟", "\(Int(ceil(seconds / 60)))") : L10n.tr("%@ 秒", "\(Int(ceil(seconds)))")
            return L10n.tr("%@ · 约剩 %@", progress, time)
        }
        if document.canExport && !document.isTranslated {
            return L10n.tr("已译 %@ / %@", "\(document.completedSegments)", "\(total)")
        }
        if let pages = document.ast?.pageCount {
            return L10n.tr("%@ 页", "\(pages)")
        }
        return document.format.isSubtitle ? L10n.tr("%@ 条字幕", "\(total)") : L10n.tr("%@ 段", "\(total)")
    }
}
