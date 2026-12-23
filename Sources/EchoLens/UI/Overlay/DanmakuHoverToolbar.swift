import SwiftUI

struct DanmakuHoverToolbar: View {
    static let size = CGSize(width: 108, height: 34)

    let store: DanmakuStore
    let onTogglePin: () -> Void
    let onCopy: () -> Void
    let onSwitchToSubtitle: () -> Void

    var body: some View {
        let isPinned = store.hoveredID != nil && store.hoveredID == store.pinnedID

        HStack(spacing: 4) {
            OverlayToolbarButton(
                title: isPinned ? L10n.tr("取消固定弹幕") : L10n.tr("固定这条弹幕"),
                symbol: isPinned ? "pin.fill" : "pin",
                isSelected: isPinned,
                action: onTogglePin
            )
            OverlayToolbarButton(title: L10n.tr("复制字幕"), symbol: "doc.on.doc", action: onCopy)
            OverlayToolbarButton(title: L10n.tr("切换到字幕条"), symbol: DisplayMode.subtitleBar.symbolName, action: onSwitchToSubtitle)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .controlSize(.small)
        .background {
            SubtitleThemeBackground(theme: .darkGlass, opacity: 1, shape: RoundedRectangle(cornerRadius: 9))
        }
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("弹幕操作"))
    }
}

struct SubtitleHoverToolbar: View {
    static let size = CGSize(width: 326, height: 36)

    let state: AppState
    let onLayoutEdit: () -> Void
    let onOpenHistory: () -> Void

    var body: some View {
        let theme = state.subtitleTheme
        let isPinned = state.subtitlePinned
        let showsOriginal = state.showOriginalText
        @Bindable var settings = state

        HStack(spacing: 5) {
            EchoSegmentedPicker(
                L10n.tr("字幕显示模式"),
                selection: $settings.displayMode,
                options: DisplayMode.allCases,
                optionTitle: \.displayName
            )

            Rectangle()
                .fill(.primary.opacity(0.15))
                .frame(width: 1, height: 16)
                .accessibilityHidden(true)

            HStack(spacing: 3) {
                let latest = state.captions.recentFinals.last
                let isStarred = latest?.starred == true
                OverlayToolbarButton(
                    title: isStarred ? L10n.tr("取消重点标记") : L10n.tr("将最新一句标记为重点"),
                    symbol: isStarred ? "star.fill" : "star",
                    isSelected: isStarred
                ) {
                    guard let latest else { return }
                    let starred = !latest.starred
                    state.captions.setStarred(starred, note: latest.starNote, for: latest.id)
                    TranscriptLog.shared.setStarred(starred, note: latest.starNote, for: latest.id)
                }
                .disabled(latest == nil)
                OverlayToolbarButton(
                    title: isPinned ? L10n.tr("取消固定字幕条") : L10n.tr("固定位置并保持字幕显示"),
                    symbol: isPinned ? "pin.fill" : "pin",
                    isSelected: isPinned
                ) {
                    OverlayController.shared.setSubtitlePinned(!isPinned)
                }
                OverlayToolbarButton(
                    title: showsOriginal ? L10n.tr("隐藏原文") : L10n.tr("显示原文"),
                    symbol: "text.alignleft",
                    isSelected: showsOriginal
                ) {
                    state.showOriginalText.toggle()
                }
                OverlayToolbarButton(title: L10n.tr("查看字幕历史"), symbol: "clock.arrow.circlepath", action: onOpenHistory)
                OverlayToolbarButton(
                    title: isPinned ? L10n.tr("取消固定后可调整位置、宽度或高度") : L10n.tr("调整位置、宽度或高度"),
                    symbol: "arrow.up.left.and.arrow.down.right",
                    action: onLayoutEdit
                )
                .disabled(isPinned)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .controlSize(.small)
        .background {
            SubtitleThemeBackground(
                theme: theme,
                opacity: 1,
                shape: RoundedRectangle(cornerRadius: 9),
                showScrimForCinematic: true
            )
        }
        .environment(\.colorScheme, theme == .lightGlass ? .light : .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.tr("字幕条操作"))
    }
}

private struct OverlayToolbarButton: View {
    let title: String
    let symbol: String
    var isSelected = false
    let action: () -> Void

    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 14, height: 24)
        }
        .buttonStyle(EchoButtonStyle(isSelected ? .selected : .filled))
        .focused($isFocused)
        .onHover { isHovered = $0 }
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isFocused ? EchoTheme.controlAccent : .primary.opacity(isHovered ? 0.24 : 0), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
