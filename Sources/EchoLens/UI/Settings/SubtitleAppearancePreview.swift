import SwiftUI

struct SubtitleAppearancePreview: View {
    @Environment(AppState.self) private var state
    let fontSizeDraft: Double?
    let danmaku: Bool
    private let height: CGFloat = 212

    var body: some View {
        let captions = SubtitleBarView.previewCaptions(for: state)
        Group {
            if danmaku {
                ScrollingSample(captions: captions)
            } else {
                ScrollView {
                    SubtitleCardView(captions: captions, style: style, isLayoutEditing: false)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 620)
                        .padding(14)
                        .frame(maxWidth: .infinity, minHeight: height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .frame(height: height)
        .background {
            HStack(spacing: 0) {
                Color(red: 241 / 255, green: 237 / 255, blue: 228 / 255)
                Color(red: 32 / 255, green: 37 / 255, blue: 34 / 255)
            }
            .accessibilityHidden(true)
        }
        .clipShape(.rect(cornerRadius: PanelMetrics.tileRadius))
    }

    private var style: SubtitleStyle {
        var style = SubtitleStyle(from: state)
        style.fontSize = fontSizeDraft ?? style.fontSize
        return style
    }
}

private struct ScrollingSample: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @State private var visible = false
    @State private var start = Date.now
    @State private var offset: CGFloat = 0

    let captions: [Caption]

    var body: some View {
        let lanes = max(2, state.danmakuLanes)
        let speed = state.danmakuSpeed
        let paused = reduceMotion || !visible || activeState == .inactive
        let typography = DanmakuTypography(fontStyle: state.subtitleFontStyle, fontSize: state.overlayFontSize,
                                           showOriginal: state.showOriginalText)
        GeometryReader { geometry in
            let size = geometry.size
            let laneHeight = size.height / CGFloat(lanes)
            ForEach(1..<lanes, id: \.self) { row in
                Rectangle().fill(.gray.opacity(0.24)).frame(height: 1)
                    .offset(y: laneHeight * CGFloat(row))
                    .accessibilityHidden(true)
            }
            ForEach(Array(captions.enumerated()), id: \.element.id) { index, caption in
                let width = typography.width(original: caption.original, translation: caption.translation, speakerLabel: nil)
                let height = typography.height(hasTranslation: caption.translation != nil)
                let scale = min(1, (size.width - 22) / width, size.height * 0.4 / height)
                let y = max(height * scale / 2 + 6, laneHeight / 2)
                let bullet = DanmakuBullet(id: caption.id, source: caption.source, speaker: caption.speaker,
                                           original: caption.original, translation: caption.translation,
                                           lane: index, spawnTime: 0, updatedAt: caption.updatedAt, estimatedWidth: width)
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: paused)) { tick in
                    let path = size.width + width * scale
                    let shift = index == 0 ? 0.42 : 0.58
                    let distance = offset + max(0, tick.date.timeIntervalSince(start)) * speed
                    let x = size.width + width * scale / 2 - (distance + path * shift).truncatingRemainder(dividingBy: path)
                    DanmakuCaptionView(bullet: bullet, colorPreset: state.speakerColor(for: caption.source),
                                       typography: typography, theme: state.subtitleTheme, opacity: state.overlayOpacity,
                                       textColorRGB: state.subtitleTextColorRGB, reduceMotion: reduceMotion)
                        .fixedSize()
                        .scaleEffect(scale)
                        .position(x: paused ? size.width / 2 : x, y: index == 0 ? y : size.height - y)
                }
            }
        }
        .padding(10)
        .allowsHitTesting(false)
        .onScrollVisibilityChange(threshold: 0.1) { visible = $0 }
        .onChange(of: speed) { previous, _ in
            let now = Date.now
            offset += now.timeIntervalSince(start) * previous
            start = now
        }
    }
}
