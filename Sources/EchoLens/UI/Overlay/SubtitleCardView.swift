import AppKit
import SwiftUI

/// Shared by the live subtitle overlay and the Settings preview.
struct SubtitleCardView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let captions: [Caption]
    let style: SubtitleStyle
    let isLayoutEditing: Bool
    var isDraggable = false
    var streamingIDs: Set<UUID> = []
    var onFinishLayoutEditing: (() -> Void)? = nil
    var onDragStart: (() -> Void)? = nil
    var onDragChanged: ((NSPoint) -> Void)? = nil
    var onDragEnded: (() -> Void)? = nil
    var onResizeStart: (() -> Void)? = nil
    var onResizeChanged: ((NSPoint, Bool) -> Void)? = nil
    var onResizeEnded: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 4) {
            if isLayoutEditing, let onFinishLayoutEditing {
                Button(L10n.tr("完成调整"), action: onFinishLayoutEditing)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(5)
                    .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 8))
                    .environment(\.colorScheme, .dark)
                    .help(L10n.tr("完成布局调整（%@）", HotkeyManager.shared.shortcut(for: .adjustSubtitleLayout).display))
                    .fixedSize(horizontal: false, vertical: true)
            }

            subtitleCard
        }
    }

    private var subtitleCard: some View {
        let shape = RoundedRectangle(cornerRadius: EchoTheme.subtitleCornerRadius, style: .continuous)
        return BottomPinnedLayout(spacing: 14) {
            ForEach(captions) { caption in
                SubtitleCaptionRow(
                    caption: caption,
                    style: style,
                    isStreaming: streamingIDs.contains(caption.id)
                )
                .transition(.opacity)
            }
        }
        .clipped()
        .padding(.horizontal, 16)
        .padding(.trailing, isLayoutEditing ? 24 : 0)
        .padding(.top, isLayoutEditing ? 16 : 12)
        .padding(.bottom, isLayoutEditing ? 20 : 12)
        .frame(maxWidth: .infinity, alignment: style.frameAlignment)
        .background {
            SubtitleThemeBackground(
                theme: style.theme,
                opacity: style.opacity,
                shape: shape,
                showScrimForCinematic: isLayoutEditing
            )
        }
        .overlay {
            if isLayoutEditing {
                shape.strokeBorder(Color.accentColor, lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(shape)
        .gesture(layoutDragGesture, isEnabled: isLayoutEditing || isDraggable)
        .overlay(alignment: .bottom) {
            if isLayoutEditing {
                resizeHandle(heightOnly: true)
                    .padding(.bottom, 2)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if isLayoutEditing {
                resizeHandle(heightOnly: false)
                    .padding(8)
            }
        }
        .animation(EchoTheme.gentleEase(reduceMotion: reduceMotion, duration: 0.2), value: captions.map(\.id))
    }

    private func resizeHandle(heightOnly: Bool) -> some View {
        ResizeHandleView(
            heightOnly: heightOnly,
            onStart: onResizeStart,
            onChanged: onResizeChanged,
            onEnded: onResizeEnded
        )
    }

    private var layoutDragGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { _ in
                onDragStart?()
                onDragChanged?(NSEvent.mouseLocation)
            }
            .onEnded { _ in
                onDragEnded?()
            }
    }
}

private struct SubtitleCaptionRow: View {
    let caption: Caption
    let style: SubtitleStyle
    let isStreaming: Bool

    private static let speakerWidth: CGFloat = {
        let font = NSFont.systemFont(ofSize: 11)
        let width = AudioSource.allCases.map { ($0.displayName as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(108, max(64, ceil(width) + 12))
    }()

    private var speaker: some View {
        SubtitleSpeakerLabel(
            speaker: caption.isOverlapSupplement ? Caption.overlapSupplementLabel : caption.displaySpeakerName,
            color: style.speakerColor(for: caption),
            palette: SubtitleThemePalette(theme: style.theme),
            showsNameInColor: caption.detectedSpeaker != nil
        )
    }

    var body: some View {
        ViewThatFits(in: .vertical) {
            readingSurface { fullRow }
            readingSurface {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    speaker.frame(width: Self.speakerWidth, alignment: .leading)
                    SubtitleCaptionText(caption: caption, style: style, fontSize: min(style.fontSize, 24), lineLimit: 2)
                }
            }
            readingSurface { compactRow(lineLimit: 2, maxFontSize: 23) }
            readingSurface { compactRow(lineLimit: 1, maxFontSize: 28) }
        }
        .frame(maxWidth: style.theme == .cinematic ? 860 : .infinity, alignment: style.frameAlignment)
        .frame(maxWidth: .infinity, alignment: style.frameAlignment)
        .accessibilityElement(children: .combine)
        .accessibilityValue(isStreaming ? L10n.tr("翻译中") : caption.isFinal ? "" : L10n.tr("识别中"))
    }

    private var fullRow: some View {
        let text = SubtitleCaptionText(caption: caption, style: style, fontSize: style.fontSize, lineLimit: 3)
        return Group {
            if style.alignment == .center {
                VStack(spacing: 4) {
                    speaker
                    text
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    speaker.frame(width: Self.speakerWidth, alignment: .leading)
                    text
                }
            }
        }
    }

    private func compactRow(lineLimit: Int, maxFontSize: CGFloat) -> some View {
        var compactStyle = style
        compactStyle.showOriginal = false
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle()
                .fill(style.speakerColor(for: caption).color)
                .frame(width: 6, height: 6)
                .accessibilityLabel(caption.displaySpeakerName)

            if caption.isOverlapSupplement {
                Text(Caption.overlapSupplementLabel)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(SubtitleThemePalette(theme: style.theme).secondaryTextColor(isFinal: true))
            }

            SubtitleCaptionText(caption: caption, style: compactStyle, fontSize: min(style.fontSize, maxFontSize), lineLimit: lineLimit)
        }
    }

    @ViewBuilder
    private func readingSurface<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        if style.theme == .cinematic {
            content()
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background {
                    SubtitleThemeBackground(
                        theme: .cinematic,
                        opacity: style.opacity,
                        shape: RoundedRectangle(cornerRadius: 8),
                        showScrimForCinematic: true
                    )
                }
        } else {
            content()
        }
    }
}

private struct ResizeHandleView: View {
    let heightOnly: Bool
    var onStart: (() -> Void)?
    var onChanged: ((NSPoint, Bool) -> Void)?
    var onEnded: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        let hint = heightOnly ? L10n.tr("拖动调整字幕条高度") : L10n.tr("拖动调整字幕条宽度和高度")
        Image(systemName: heightOnly ? "arrow.up.and.down" : "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: heightOnly ? 28 : 24, height: heightOnly ? 16 : 24)
            .background(
                Color(white: isHovered ? 0.25 : 0.12),
                in: RoundedRectangle(cornerRadius: 6)
            )
            .contentShape(Rectangle())
            .overlay {
                CursorRectView(cursor: heightOnly ? .resizeUpDown : .crosshair)
            }
            .onHover { hovering in
                isHovered = hovering
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { _ in
                        onStart?()
                        onChanged?(NSEvent.mouseLocation, heightOnly)
                    }
                    .onEnded { _ in
                        onEnded?()
                    }
            )
            .help(hint)
            .accessibilityLabel(hint)
    }
}

private struct CursorRectView: NSViewRepresentable {
    let cursor: NSCursor

    func makeNSView(context: Context) -> CursorView {
        CursorView(cursor: cursor)
    }

    func updateNSView(_ nsView: CursorView, context: Context) {
        if nsView.cursor !== cursor {
            nsView.cursor = cursor
            nsView.window?.invalidateCursorRects(for: nsView)
        }
    }

    final class CursorView: NSView {
        var cursor: NSCursor

        init(cursor: NSCursor) {
            self.cursor = cursor
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func resetCursorRects() {
            super.resetCursorRects()
            addCursorRect(bounds, cursor: cursor)
        }
    }
}
