import AppKit
import SwiftUI

/// Overlay root view hosted inside the Subtitle Bar NSPanel.
struct SubtitleBarView: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let onRequestPanelShow: () -> Void
    let onRequestPanelHide: () -> Void
    let onHoverFrameChange: (CGRect?) -> Void
    let onDragStart: () -> Void
    let onDragChanged: (NSPoint) -> Void
    let onDragEnded: () -> Void
    let onResizeStart: () -> Void
    let onResizeChanged: (NSPoint, Bool) -> Void
    let onResizeEnded: () -> Void

    @State private var isFadedOut = false
    @State private var fadeTask: Task<Void, Never>?
    @State private var fadeDeadline = ContinuousClock.now
    @State private var barFrame: CGRect = .zero

    private enum HoverCoordinateSpace: Hashable {
        case panel
    }

    private struct VisibilityKey: Equatable {
        let mode: DisplayMode
        let captionRevision: Int
        let isLayoutEditing: Bool
        let isPinned: Bool
        let isInteractive: Bool
        let isHoverActive: Bool
        let autoHideSeconds: Double
    }

    private static let sampleCaptions: [Caption] = [
        Caption(
            id: UUID(),
            source: .microphone,
            speaker: AudioSource.microphone.defaultSpeakerName,
            original: "我会在旧车站等你，直到天亮。",
            translation: "I’ll wait at the old station till dawn.",
            translationEngine: "apple",
            sourceLanguage: .chinese,
            targetLanguage: .english,
            isFinal: true,
            startedAt: Date().addingTimeInterval(-3),
            updatedAt: Date().addingTimeInterval(-2)
        ),
        Caption(
            id: UUID(),
            source: .system,
            speaker: AudioSource.system.defaultSpeakerName,
            original: "Leave a light on. I’ll walk if I have to.",
            translation: "留盏灯吧。就算得走路，我也会赶来。",
            translationEngine: "apple",
            sourceLanguage: .english,
            targetLanguage: .chinese,
            isFinal: true,
            startedAt: Date().addingTimeInterval(-1),
            updatedAt: Date()
        )
    ]

    static func previewCaptions(for state: AppState) -> [Caption] {
        sampleCaptions.suffix(max(1, state.subtitleMaxVisible)).map { sample in
            var caption = sample
            caption.speaker = state.speakerName(for: caption.source)
            return caption
        }
    }

    /// Latest `subtitleMaxVisible` captions, keeping all items when pinned or filtering gently by recent window.
    private var activeCaptions: [Caption] {
        let captions = state.captions.items
        let items = captions.filter { !$0.isOverlapSupplement }
        if items.isEmpty {
            return state.isLayoutEditing ? Self.previewCaptions(for: state) : Array(captions.suffix(1))
        }

        let maxVisible = max(1, min(6, state.subtitleMaxVisible))
        let supplemental = captions.last { $0.isOverlapSupplement }
            .flatMap { Date().timeIntervalSince($0.updatedAt) < 8 ? [$0] : nil } ?? []
        if state.subtitlePinned {
            return supplemental + items.suffix(maxVisible)
        }

        let latestAnyUpdate = items.lazy.map(\.updatedAt).max() ?? Date.distantPast
        let window = max(12.0, state.subtitleAutoHideSeconds * 2.0)
        let cutoff = latestAnyUpdate.addingTimeInterval(-window)
        let recent = items.reversed().lazy.filter { $0.updatedAt >= cutoff || !$0.isFinal }
        let picked = Array(recent.prefix(maxVisible)).reversed()

        if picked.isEmpty, state.isLayoutEditing {
            return Self.previewCaptions(for: state)
        }
        // BottomPinnedLayout fits the primary rows before the supplemental row above them.
        return supplemental + picked
    }

    private var visibilityKey: VisibilityKey {
        VisibilityKey(
            mode: state.displayMode,
            captionRevision: state.captions.revision,
            isLayoutEditing: state.isLayoutEditing,
            isPinned: state.subtitlePinned,
            isInteractive: state.isSubtitleScrollInteractive,
            isHoverActive: state.subtitleHoverActive,
            autoHideSeconds: state.subtitleAutoHideSeconds
        )
    }

    var body: some View {
        if state.displayMode != .subtitleBar {
            Color.clear
        } else {
            subtitleContent
        }
    }

    private var subtitleContent: some View {
        let style = SubtitleStyle(from: state)
        let isInteractiveMode = !state.isLayoutEditing
            && (state.subtitleInteractive || (state.optionHoverUnlocked && !state.captions.items.isEmpty))
        let displayed = isInteractiveMode ? [] : activeCaptions
        let shouldShow = state.keepsSubtitlePanelVisible || (!displayed.isEmpty && !isFadedOut)
        let canHover = !state.isLayoutEditing && !isInteractiveMode && shouldShow && !displayed.isEmpty
        let hoverFrame: CGRect? = canHover && !barFrame.isEmpty ? barFrame : nil
        let topPad: CGFloat = 6
        let bottomPad: CGFloat = 6

        return GeometryReader { geo in
            let maxAvailableHeight = max(1, geo.size.height - topPad - bottomPad)

            ZStack(alignment: .bottom) {
                if isInteractiveMode {
                    SubtitleHistoryCardView(
                        captions: state.captions.items,
                        captionRevision: state.captions.revision,
                        style: style,
                        maxCardHeight: maxAvailableHeight,
                        streamingIDs: state.captions.streamingIDs,
                        isPinned: state.subtitlePinned,
                        isOptionHover: state.optionHoverUnlocked && !state.subtitleInteractive,
                        isExplicitInteractive: state.subtitleInteractive,
                        onTogglePin: { OverlayController.shared.setSubtitlePinned(!state.subtitlePinned) },
                        onLayoutEdit: { OverlayController.shared.toggleLayoutEditing() },
                        onClear: { state.captions.clear() },
                        onLock: { OverlayController.shared.toggleInteractive() }
                    )
                    .transition(.opacity)
                } else if !displayed.isEmpty {
                    SubtitleCardView(
                        captions: displayed,
                        style: style,
                        isLayoutEditing: state.isLayoutEditing,
                        isDraggable: state.canDragSubtitleBar,
                        streamingIDs: state.captions.streamingIDs,
                        onFinishLayoutEditing: {
                            OverlayController.shared.toggleLayoutEditing()
                        },
                        onDragStart: onDragStart,
                        onDragChanged: onDragChanged,
                        onDragEnded: onDragEnded,
                        onResizeStart: onResizeStart,
                        onResizeChanged: onResizeChanged,
                        onResizeEnded: onResizeEnded
                    )
                    .opacity(shouldShow ? 1 : 0)
                    .animation(EchoTheme.gentleEase(reduceMotion: reduceMotion, duration: 0.35), value: shouldShow)
                }
            }
            .onGeometryChange(for: CGRect.self) { geo in
                geo.frame(in: .named(HoverCoordinateSpace.panel))
            } action: { frame in
                barFrame = frame
            }
            .padding(.top, topPad)
            .padding(.horizontal, 6)
            .padding(.bottom, bottomPad)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
        .coordinateSpace(.named(HoverCoordinateSpace.panel))
        .onChange(of: hoverFrame, initial: true) { _, frame in
            onHoverFrameChange(frame)
        }
        .onAppear {
            scheduleFadeIfNeeded()
        }
        .onChange(of: visibilityKey) { previous, current in
            if previous.autoHideSeconds != current.autoHideSeconds { cancelFade() }
            scheduleFadeIfNeeded()
        }
        .onDisappear {
            cancelFade()
            onHoverFrameChange(nil)
        }
    }

    private func scheduleFadeIfNeeded() {
        guard state.displayMode == .subtitleBar else {
            cancelFade()
            return
        }

        if state.keepsSubtitlePanelVisible {
            cancelFade()
            isFadedOut = false
            onRequestPanelShow()
            return
        }

        guard !state.captions.items.isEmpty else {
            cancelFade()
            isFadedOut = true
            onRequestPanelHide()
            return
        }

        let delay = max(3.0, min(30.0, state.subtitleAutoHideSeconds))
        fadeDeadline = .now + .seconds(delay)
        if isFadedOut {
            cancelFade()
            isFadedOut = false
        }
        guard fadeTask == nil else { return }
        onRequestPanelShow()

        fadeTask = Task {
            defer { if !Task.isCancelled { fadeTask = nil } }
            while !Task.isCancelled, ContinuousClock.now < fadeDeadline {
                try? await Task.sleep(until: fadeDeadline)
            }
            guard !Task.isCancelled, !state.subtitleHoverActive else { return }
            withAnimation(EchoTheme.gentleEase(reduceMotion: reduceMotion, duration: 0.55)) {
                isFadedOut = true
            }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, isFadedOut, !state.keepsSubtitlePanelVisible else { return }
            onRequestPanelHide()
        }
    }

    private func cancelFade() {
        fadeTask?.cancel()
        fadeTask = nil
    }
}
