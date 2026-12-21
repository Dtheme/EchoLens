import AppKit
import SwiftUI

extension CaptionStore {
    var newestForPreview: Caption? {
        recent(limit: 1, finalOnly: false).last
    }
}

struct RecentCaptionsCard: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var copyFeedback: CopyFeedback?
    @State private var resetCopyTask: Task<Void, Never>?

    private struct CopyFeedback: Equatable {
        let captionID: UUID
        let attempt = UUID()
    }

    private var recentCaptions: [Caption] {
        Array(state.captions.recentFinals.reversed())
    }

    private var displayCaptions: [Caption] {
        guard state.isRunning, let previewID = state.captions.newestForPreview?.id else {
            return recentCaptions
        }
        return recentCaptions.filter { $0.id != previewID }
    }

    var body: some View {
        let captions = displayCaptions
        Group {
            if !captions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("最近字幕"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(EchoPanelPalette.detailInk)
                        .padding(.horizontal, 8)
                        .padding(.top, 5)
                        .accessibilityAddTraits(.isHeader)

                    VStack(spacing: 0) {
                        ForEach(captions) { caption in
                            if caption.id != captions.first?.id {
                                PanelHairline(leadingInset: 21, trailingInset: 8)
                            }
                            RecentCaptionRow(
                                caption: caption,
                                colorPreset: .forDetectedSpeaker(
                                    caption.detectedSpeaker,
                                    fallback: state.speakerColor(for: caption.source)
                                ),
                                copyAttempt: copyFeedback?.captionID == caption.id ? copyFeedback?.attempt : nil
                            ) {
                                copyCaption(caption)
                            }
                        }
                    }
                }
                .padding(6)
                .background(EchoPanelPalette.module, in: .rect(cornerRadius: PanelMetrics.groupRadius))
            }
        }
        .animation(reduceMotion ? nil : PanelMotion.change, value: captions.map(\.id))
        .onDisappear {
            resetCopyTask?.cancel()
            resetCopyTask = nil
            copyFeedback = nil
        }
    }

    private func copyCaption(_ caption: Caption) {
        let translation = caption.translation?.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = translation.flatMap { $0.isEmpty ? nil : $0 } ?? caption.original
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(content, forType: .string) else { return }

        let feedback = CopyFeedback(captionID: caption.id)
        copyFeedback = feedback
        resetCopyTask?.cancel()
        resetCopyTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, copyFeedback == feedback else { return }
            copyFeedback = nil
            resetCopyTask = nil
        }
    }
}

private struct RecentCaptionRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isPulsing = false

    let caption: Caption
    let colorPreset: SpeakerColorPreset
    let copyAttempt: UUID?
    let onTap: () -> Void

    private var isCopied: Bool { copyAttempt != nil }

    var body: some View {
        let translation = caption.translation?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasTranslation = translation?.isEmpty == false
        let rowShape = RoundedRectangle(cornerRadius: PanelMetrics.tileRadius)

        Button(action: onTap) {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(colorPreset.badgeForeground.opacity(0.9))
                    .frame(width: 5, height: 5)
                    .padding(.top, 5)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(caption.displaySpeakerName)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(EchoPanelPalette.detailInk)
                            .lineLimit(1)

                        Spacer()

                        trailingStatus
                    }

                    if let translation, hasTranslation {
                        Text(translation)
                            .font(.system(size: 14, weight: .medium))
                            .lineSpacing(2)
                            .foregroundStyle(EchoPanelPalette.consoleTitle)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    Text(caption.original)
                        .font(.system(size: hasTranslation ? 12 : 14, weight: hasTranslation ? .regular : .medium))
                        .lineSpacing(2)
                        .foregroundStyle(hasTranslation ? EchoPanelPalette.detailInk : EchoPanelPalette.consoleTitle)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(8)
            .background {
                ZStack {
                    rowShape
                        .fill(EchoPanelPalette.rowHover)
                        .opacity(isHovered ? 1 : 0)
                        .animation(reduceMotion ? nil : PanelMotion.feedback, value: isHovered)

                    rowShape
                        .fill(EchoPanelPalette.selectionFill)
                        .opacity(isCopied ? (!reduceMotion && isPulsing ? 0.86 : 0.35) : 0)
                        .animation(reduceMotion ? nil : PanelMotion.change, value: isCopied)
                }
            }
            .contentShape(rowShape)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .task(id: copyAttempt) {
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                isPulsing = isCopied && !reduceMotion
            }
            guard isPulsing else { return }
            try? await Task.sleep(for: .milliseconds(42))
            guard !Task.isCancelled else { return }
            withAnimation(PanelMotion.release) {
                isPulsing = false
            }
        }
        .accessibilityLabel(hasTranslation
            ? L10n.tr("%@：%@，译文：%@", caption.displaySpeakerName, caption.original, translation ?? "")
            : L10n.tr("%@：%@，暂无译文", caption.displaySpeakerName, caption.original))
        .accessibilityValue(isCopied ? L10n.tr("已复制") : "")
        .accessibilityHint(hasTranslation ? L10n.tr("复制译文") : L10n.tr("复制原文"))
        .help(hasTranslation ? L10n.tr("复制译文") : L10n.tr("复制原文"))
    }

    private var trailingStatus: some View {
        ZStack(alignment: .trailing) {
            Text(EchoFormatters.timeString(from: caption.startedAt))
                .font(.system(size: 11).monospacedDigit())
                .opacity(isHovered || isCopied ? 0 : 1)
                .accessibilityHidden(isHovered || isCopied)

            Image(systemName: "doc.on.doc")
                .font(.system(size: 11))
                .opacity(isHovered && !isCopied ? 1 : 0)
                .accessibilityHidden(true)

            HStack(spacing: 3) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .semibold))
                    .scaleEffect(!reduceMotion && isPulsing ? 0.78 : 1)

                Text(L10n.tr("已复制"))
                    .font(.system(size: 11, weight: .medium))
            }
            .opacity(isCopied ? 1 : 0)
            .accessibilityHidden(true)
        }
        .foregroundStyle(isCopied ? EchoPanelPalette.liveDot : EchoPanelPalette.detailInk)
        .fixedSize()
        .animation(reduceMotion ? nil : PanelMotion.feedback, value: isHovered)
        .animation(reduceMotion ? nil : PanelMotion.change, value: isCopied)
    }
}
