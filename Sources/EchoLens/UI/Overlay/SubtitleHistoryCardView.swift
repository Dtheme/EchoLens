import AppKit
import SwiftUI

/// Interactive scroll-back history card shown inside the subtitle bar when `⌥⌘P` or `⌥` hover unlocks it.
struct SubtitleHistoryCardView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let captions: [Caption]
    let captionRevision: Int
    let style: SubtitleStyle
    let maxCardHeight: CGFloat
    let streamingIDs: Set<UUID>
    let isPinned: Bool
    let isOptionHover: Bool
    let isExplicitInteractive: Bool
    let onTogglePin: () -> Void
    let onLayoutEdit: () -> Void
    let onClear: () -> Void
    let onLock: () -> Void

    @State private var isAutoFollow = true
    @State private var copiedID: UUID?
    @State private var resetCopyTask: Task<Void, Never>?
    @State private var contentHeight: CGFloat = 120

    var body: some View {
        let palette = SubtitleThemePalette(theme: style.theme)
        let maxScrollHeight = max(40, maxCardHeight - 38)

        VStack(spacing: 0) {
            toolbar(palette: palette)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)

            Rectangle()
                .fill(palette.dividerColor)
                .frame(height: 1)

            if captions.isEmpty {
                Text("暂无字幕")
                    .font(.callout)
                    .foregroundStyle(palette.metadataColor)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            } else {
                ScrollViewReader { proxy in
                    ZStack(alignment: .bottomTrailing) {
                        ScrollView(.vertical) {
                            LazyVStack(alignment: style.horizontalAlignment, spacing: 0) {
                                ForEach(captions) { caption in
                                    SubtitleHistoryRow(
                                        caption: caption,
                                        style: style,
                                        palette: palette,
                                        isStreaming: streamingIDs.contains(caption.id),
                                        isCopied: copiedID == caption.id
                                    ) {
                                        copyCaption(caption)
                                    }
                                    .overlay(alignment: .bottom) {
                                        if caption.id != captions.last?.id {
                                            Rectangle()
                                                .fill(palette.dividerColor)
                                                .frame(height: 1)
                                                .allowsHitTesting(false)
                                        }
                                    }
                                    .id(caption.id)
                                }

                                Color.clear
                                    .frame(height: 1)
                                    .id("bottom-anchor")
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 4)
                            .frame(maxWidth: .infinity, alignment: style.frameAlignment)
                            .onGeometryChange(for: CGFloat.self) { geo in
                                geo.size.height
                            } action: { newHeight in
                                if newHeight > 0 {
                                    contentHeight = newHeight
                                }
                            }
                        }
                        .frame(height: min(max(contentHeight, 44), maxScrollHeight))
                        .scrollIndicators(.automatic)
                        .defaultScrollAnchor(.bottom, for: .initialOffset)
                        .onAppear {
                            isAutoFollow = true
                        }
                        .onScrollPhaseChange { oldPhase, newPhase, context in
                            guard newPhase == .interacting ||
                                (newPhase == .idle && (oldPhase == .interacting || oldPhase == .decelerating)) else { return }
                            let geometry = context.geometry
                            isAutoFollow = geometry.contentSize.height + geometry.contentInsets.bottom <=
                                geometry.contentOffset.y + geometry.containerSize.height + 28
                        }
                        .onChange(of: contentHeight) { _, _ in
                            if isAutoFollow {
                                proxy.scrollTo("bottom-anchor", anchor: .bottom)
                            }
                        }
                        .onChange(of: captionRevision) { _, _ in
                            guard isAutoFollow else { return }
                            withAnimation(EchoTheme.gentleEase(reduceMotion: reduceMotion, duration: 0.2)) {
                                proxy.scrollTo("bottom-anchor", anchor: .bottom)
                            }
                        }

                        if !isAutoFollow {
                            Button {
                                isAutoFollow = true
                                withAnimation(EchoTheme.spring(reduceMotion: reduceMotion, duration: 0.28, bounce: 0.15)) {
                                    proxy.scrollTo("bottom-anchor", anchor: .bottom)
                                }
                            } label: {
                                Label("回到最新", systemImage: "arrow.down")
                                    .padding(.horizontal, 3)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .padding(10)
                            .transition(.opacity)
                        }
                    }
                }
            }
        }
        .background {
            SubtitleThemeBackground(
                theme: style.theme,
                opacity: style.opacity,
                shape: RoundedRectangle(cornerRadius: EchoTheme.subtitleCornerRadius, style: .continuous),
                showScrimForCinematic: true
            )
        }
        .environment(\.colorScheme, palette.isLight ? .light : .dark)
        .onDisappear {
            resetCopyTask?.cancel()
            resetCopyTask = nil
            copiedID = nil
        }
    }

    private func toolbar(palette: SubtitleThemePalette) -> some View {
        HStack(spacing: 4) {
            Text("字幕历史")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(palette.primaryTextColor(isFinal: true))
                .fixedSize()

            Spacer(minLength: 4)

            if isOptionHover {
                Text("松开 ⌥ 退出")
                    .font(.caption)
                    .foregroundStyle(palette.metadataColor)
                    .lineLimit(1)
                    .help("松开 Option 退出字幕历史")
            }

            toolbarButton(
                isPinned ? "取消固定字幕条" : "固定字幕条并点击穿透",
                symbol: isPinned ? "pin.fill" : "pin",
                action: onTogglePin
            )
            toolbarButton(
                "调整位置、宽度或高度",
                symbol: "arrow.up.left.and.arrow.down.right",
                shortcutHelp: isPinned
                    ? "取消固定后可调整尺寸"
                    : "调整位置、宽度或高度（\(HotkeyManager.shared.shortcut(for: .adjustSubtitleLayout).display)）",
                action: onLayoutEdit
            )
            .disabled(isPinned)
            toolbarButton("清空屏幕字幕", symbol: "trash", action: onClear)
                .disabled(captions.isEmpty)

            if isExplicitInteractive {
                toolbarButton(
                    "退出字幕历史",
                    symbol: "lock",
                    shortcutHelp: "退出字幕历史（\(HotkeyManager.shared.shortcut(for: .toggleSubtitleHistory).display)）",
                    action: onLock
                )
            }
        }
    }

    private func toolbarButton(
        _ title: String,
        symbol: String,
        shortcutHelp: String? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help(shortcutHelp ?? title)
    }

    private func copyCaption(_ caption: Caption) {
        let translation = caption.translation?.trimmingCharacters(in: .whitespacesAndNewlines)
        let content = translation.flatMap { $0.isEmpty ? nil : $0 } ?? caption.original
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(content, forType: .string)

        copiedID = caption.id
        resetCopyTask?.cancel()
        resetCopyTask = Task {
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            resetCopyTask = nil
            if copiedID == caption.id {
                copiedID = nil
            }
        }
    }
}

private struct SubtitleHistoryRow: View {
    let caption: Caption
    let style: SubtitleStyle
    let palette: SubtitleThemePalette
    let isStreaming: Bool
    let isCopied: Bool
    let onCopy: () -> Void

    @State private var isHovered = false

    var body: some View {
        let hasTranslation = caption.translation?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        let primarySize = min(max(14, style.fontSize * 0.78), 22)

        Button(action: onCopy) {
            VStack(alignment: style.horizontalAlignment, spacing: 5) {
                HStack(spacing: 8) {
                    SubtitleSpeakerLabel(
                        speaker: caption.displaySpeakerName,
                        color: style.speakerColor(for: caption),
                        palette: palette,
                        showsNameInColor: caption.detectedSpeaker != nil
                    )

                    Text(EchoFormatters.timeString(from: caption.startedAt))
                        .monospacedDigit()

                    Text("\(caption.sourceLanguage.shortName) → \(caption.targetLanguage.shortName)")
                }
                .font(.system(size: 11))
                .foregroundStyle(palette.metadataColor)
                .frame(maxWidth: .infinity, alignment: style.frameAlignment)
                .padding(.trailing, 18)
                .padding(.leading, style.alignment == .center ? 18 : 0)
                .overlay(alignment: .trailing) {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.metadataColor)
                        .opacity(isCopied || isHovered ? 1 : 0)
                        .accessibilityHidden(true)
                }

                SubtitleCaptionText(caption: caption, style: style, fontSize: primarySize)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 10)
            .background {
                if isHovered {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(palette.dividerColor.opacity(0.58))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityHint(hasTranslation ? "复制译文" : "复制原文")
        .accessibilityValue(isCopied ? "已复制" : isStreaming ? "翻译中" : "")
    }
}
