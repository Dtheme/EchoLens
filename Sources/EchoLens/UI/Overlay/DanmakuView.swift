import AppKit
import Observation
import SwiftUI

struct DanmakuBullet: Identifiable {
    let id: UUID
    let source: AudioSource
    var speaker: String
    var detectedSpeaker: CaptionSpeaker?
    var original: String
    var translation: String?
    let lane: Int
    var spawnTime: TimeInterval
    // Keep motion independent of the lifetime used by Reduce Motion.
    var distanceOffset: CGFloat = 0
    var updatedAt: Date
    var estimatedWidth: CGFloat
    var pause: (time: TimeInterval, x: CGFloat)?
    var isOverlapSupplement = false

    var speakerLabel: String? {
        isOverlapSupplement ? L10n.tr("补译") : (detectedSpeaker == nil ? nil : speaker)
    }

    func elapsed(at now: TimeInterval) -> TimeInterval {
        max(0, (pause?.time ?? now) - spawnTime)
    }

    func leadingEdge(at now: TimeInterval, screenWidth: CGFloat, speed: Double) -> CGFloat {
        if let pause {
            return min(max(pause.x, 1 - estimatedWidth), screenWidth - 1)
        }
        return screenWidth - distanceOffset - CGFloat(elapsed(at: now)) * CGFloat(max(40, speed))
    }
}

@MainActor
@Observable
final class DanmakuStore {
    private(set) var bullets: [DanmakuBullet] = []
    private(set) var hoveredID: UUID?
    private(set) var pinnedID: UUID?
    var topMenuBarInset: CGFloat = 36
    var onHasBulletsChanged: ((Bool) -> Void)?
    fileprivate var typography = DanmakuTypography(fontStyle: .standard, fontSize: 26, showOriginal: true)

    @ObservationIgnored private(set) var seenFinalIDs: Set<UUID> = []
    private var currentScreenWidth: CGFloat = 1440
    fileprivate private(set) var currentSpeed: Double = 140
    private var pruneTask: Task<Void, Never>?
    private var lastHasBullets = false

    private let maxBullets = 40
    private let horizontalGap: CGFloat = 32

    func updateLayout(screenWidth: CGFloat, topMenuBarInset: CGFloat) {
        currentScreenWidth = screenWidth
        self.topMenuBarInset = topMenuBarInset
    }

    func reset() {
        bullets.removeAll()
        hoveredID = nil
        pinnedID = nil
        seenFinalIDs.removeAll()
        pruneTask?.cancel()
        pruneTask = nil
        notifyHasBulletsIfChanged()
    }

    private func notifyHasBulletsIfChanged() {
        let hasBullets = !bullets.isEmpty
        guard lastHasBullets != hasBullets else { return }
        lastHasBullets = hasBullets
        onHasBulletsChanged?(hasBullets)
    }

    func setHoveredBullet(_ id: UUID?) {
        guard hoveredID != id, id == nil || bullets.contains(where: { $0.id == id }) else { return }
        let previousID = hoveredID
        let now = Date.timeIntervalSinceReferenceDate
        hoveredID = id
        if let previousID, previousID != pinnedID { resume(previousID, at: now) }
        if let id { pause(id, at: now) }
    }

    func togglePin(for id: UUID) {
        guard bullets.contains(where: { $0.id == id }) else { return }
        let previousID = pinnedID
        let now = Date.timeIntervalSinceReferenceDate
        pinnedID = previousID == id ? nil : id
        if let previousID, previousID != hoveredID { resume(previousID, at: now) }
        if let pinnedID { pause(pinnedID, at: now) }
    }

    func bulletFrame(for id: UUID, screenSize: CGSize, speed: Double, lanes: Int, reduceMotion: Bool) -> CGRect? {
        guard let bullet = bullets.first(where: { $0.id == id }) else { return nil }
        return frame(for: bullet, screenSize: screenSize, speed: speed, lanes: lanes,
                     reduceMotion: reduceMotion, now: Date.timeIntervalSinceReferenceDate)
    }

    func bullet(at point: CGPoint, screenSize: CGSize, speed: Double, lanes: Int, reduceMotion: Bool) -> DanmakuBullet? {
        let now = Date.timeIntervalSinceReferenceDate
        func containsPoint(_ bullet: DanmakuBullet) -> Bool {
            frame(for: bullet, screenSize: screenSize, speed: speed, lanes: lanes,
                  reduceMotion: reduceMotion, now: now).contains(point)
        }
        for id in [hoveredID, pinnedID].compactMap({ $0 }) {
            if let bullet = bullets.first(where: { $0.id == id }), containsPoint(bullet) { return bullet }
        }
        return bullets.last(where: containsPoint)
    }

    fileprivate func frame(
        for bullet: DanmakuBullet, screenSize: CGSize, speed: Double, lanes: Int, reduceMotion: Bool, now: TimeInterval
    ) -> CGRect {
        let laneCount = max(1, lanes)
        let topMargin = max(36, topMenuBarInset + 12)
        let laneHeight = max(120, screenSize.height * 0.40 - topMargin) / CGFloat(laneCount)
        let x = reduceMotion
            ? max(24, (screenSize.width - bullet.estimatedWidth) / 2)
            : bullet.leadingEdge(at: now, screenWidth: screenSize.width, speed: speed)
        return CGRect(x: x, y: topMargin + CGFloat(bullet.lane % laneCount) * laneHeight,
                      width: bullet.estimatedWidth, height: typography.height(hasTranslation: bullet.translation != nil))
    }

    fileprivate func stackingOrder(for id: UUID) -> Double {
        if hoveredID == id { return 2 }
        return pinnedID == id ? 1 : 0
    }

    private func pause(_ id: UUID, at now: TimeInterval) {
        guard let index = bullets.firstIndex(where: { $0.id == id }), bullets[index].pause == nil else { return }
        let x = bullets[index].leadingEdge(at: now, screenWidth: currentScreenWidth, speed: currentSpeed)
        bullets[index].pause = (now, x)
    }

    private func resume(_ id: UUID, at now: TimeInterval) {
        guard let index = bullets.firstIndex(where: { $0.id == id }), let pause = bullets[index].pause else { return }
        let bullet = bullets[index]
        let x = bullet.leadingEdge(at: now, screenWidth: currentScreenWidth, speed: currentSpeed)
        bullets[index].distanceOffset = currentScreenWidth - x - CGFloat(bullet.elapsed(at: now)) * CGFloat(max(40, currentSpeed))
        bullets[index].spawnTime += max(0, now - pause.time)
        bullets[index].pause = nil
        ensurePruneLoop()
    }

    /// Seed existing final captions when switching into danmaku mode so old history doesn't flood the screen.
    func seedExisting(captions: [Caption]) {
        let cutoff = Date().addingTimeInterval(-1.5)
        for caption in captions where caption.isFinal && caption.updatedAt < cutoff {
            seenFinalIDs.insert(caption.id)
        }
    }

    func sync(
        captions: [Caption],
        screenWidth: CGFloat,
        speed: Double,
        lanes: Int,
        showOriginal: Bool,
        fontSize: Double,
        fontStyle: SubtitleFontStyle,
        now: TimeInterval = Date.timeIntervalSinceReferenceDate
    ) {
        if typography.fontStyle != fontStyle || typography.fontSize != fontSize || typography.showOriginal != showOriginal {
            typography = DanmakuTypography(fontStyle: fontStyle, fontSize: fontSize, showOriginal: showOriginal)
            for index in bullets.indices {
                bullets[index].estimatedWidth = typography.width(
                    original: bullets[index].original,
                    translation: bullets[index].translation,
                    speakerLabel: bullets[index].speakerLabel
                )
            }
        }

        if captions.isEmpty {
            if !bullets.isEmpty || !seenFinalIDs.isEmpty {
                reset()
            }
            return
        }

        defer { notifyHasBulletsIfChanged() }

        currentScreenWidth = screenWidth
        if currentSpeed != speed {
            let delta = CGFloat(max(40, currentSpeed) - max(40, speed))
            for index in bullets.indices where bullets[index].pause == nil {
                let age = bullets[index].elapsed(at: now)
                bullets[index].distanceOffset += CGFloat(age) * delta
            }
            currentSpeed = speed
        }

        // CaptionStore supplies a rolling window. Amortize cleanup across evictions
        // instead of rebuilding the ID set for every streamed translation token.
        if seenFinalIDs.count > max(maxBullets, captions.count * 2) {
            seenFinalIDs.formIntersection(captions.lazy.map(\.id))
            seenFinalIDs.formUnion(bullets.lazy.map(\.id))
        }
        let laneCount = max(1, lanes)
        if bullets.contains(where: \.isOverlapSupplement) {
            let stillPresent = Set(captions.lazy.filter(\.isOverlapSupplement).map(\.id))
            let removed = Set(bullets.lazy.filter {
                $0.isOverlapSupplement && !stillPresent.contains($0.id)
            }.map(\.id))
            bullets.removeAll { removed.contains($0.id) }
            if let hoveredID, removed.contains(hoveredID) { self.hoveredID = nil }
            if let pinnedID, removed.contains(pinnedID) { self.pinnedID = nil }
        }

        for caption in captions where caption.isFinal {
            let index = bullets.firstIndex(where: { $0.id == caption.id })
            guard index != nil || !seenFinalIDs.contains(caption.id) else { continue }

            let speaker = caption.displaySpeakerName
            if let index {
                guard bullets[index].updatedAt != caption.updatedAt
                        || bullets[index].detectedSpeaker != caption.detectedSpeaker
                        || bullets[index].speaker != speaker
                else { continue }
                let original = Self.singleLine(caption.original)
                let translation = caption.translation.map(Self.singleLine).flatMap { $0.isEmpty ? nil : $0 }
                let speakerLabel = caption.isOverlapSupplement ? L10n.tr("补译") : (caption.detectedSpeaker == nil ? nil : speaker)
                let textOrSpeakerChanged = bullets[index].original != original
                    || bullets[index].translation != translation
                    || bullets[index].speaker != speaker
                    || bullets[index].detectedSpeaker != caption.detectedSpeaker
                bullets[index].updatedAt = caption.updatedAt
                if textOrSpeakerChanged {
                    bullets[index].original = original
                    bullets[index].translation = translation
                    bullets[index].speaker = speaker
                    bullets[index].detectedSpeaker = caption.detectedSpeaker
                    bullets[index].estimatedWidth = typography.width(original: original, translation: translation, speakerLabel: speakerLabel)
                }
            } else {
                let original = Self.singleLine(caption.original)
                let translation = caption.translation.map(Self.singleLine).flatMap { $0.isEmpty ? nil : $0 }
                let speakerLabel = caption.isOverlapSupplement ? L10n.tr("补译") : (caption.detectedSpeaker == nil ? nil : speaker)
                let width = typography.width(original: original, translation: translation, speakerLabel: speakerLabel)
                if caption.isOverlapSupplement, now - caption.updatedAt.timeIntervalSinceReferenceDate > 6 {
                    seenFinalIDs.insert(caption.id)
                    continue
                }
                guard !caption.isOverlapSupplement || bullets.count < maxBullets,
                      let lane = allocateLane(
                    now: now,
                    screenWidth: screenWidth,
                    speed: speed,
                    laneCount: laneCount, needsFreeLane: caption.isOverlapSupplement
                ) else { continue }
                seenFinalIDs.insert(caption.id)
                let bullet = DanmakuBullet(
                    id: caption.id,
                    source: caption.source,
                    speaker: speaker,
                    detectedSpeaker: caption.detectedSpeaker,
                    original: original,
                    translation: translation,
                    lane: lane,
                    spawnTime: now,
                    updatedAt: caption.updatedAt,
                    estimatedWidth: width,
                    isOverlapSupplement: caption.isOverlapSupplement
                )
                bullets.append(bullet)
                if bullets.count > maxBullets,
                   let oldestMoving = bullets.firstIndex(where: { $0.isOverlapSupplement && $0.pause == nil })
                    ?? bullets.firstIndex(where: { $0.pause == nil }) {
                    bullets.remove(at: oldestMoving)
                }
                ensurePruneLoop()
            }
        }
    }

    func pruneOffscreen(
        screenWidth: CGFloat, speed: Double, reduceMotion: Bool,
        now: TimeInterval = Date.timeIntervalSinceReferenceDate
    ) {
        bullets.removeAll { bullet in
            guard bullet.pause == nil else { return false }
            if reduceMotion {
                return bullet.elapsed(at: now) > 6.5
            }
            let x = bullet.leadingEdge(at: now, screenWidth: screenWidth, speed: speed)
            return x + bullet.estimatedWidth + 60 < 0
        }
        if !bullets.contains(where: { $0.pause == nil }) {
            pruneTask?.cancel()
            pruneTask = nil
        }
        notifyHasBulletsIfChanged()
    }

    private func ensurePruneLoop() {
        guard pruneTask == nil else { return }
        pruneTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(450))
                guard let self, !Task.isCancelled else { return }
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                self.pruneOffscreen(
                    screenWidth: self.currentScreenWidth,
                    speed: self.currentSpeed,
                    reduceMotion: reduceMotion
                )
            }
        }
    }

    private func allocateLane(
        now: TimeInterval,
        screenWidth: CGFloat,
        speed: Double,
        laneCount: Int,
        needsFreeLane: Bool
    ) -> Int? {
        var bestFallbackLane = 0
        var bestFallbackRightEdge = CGFloat.greatestFiniteMagnitude

        for lane in 0..<laneCount {
            let rightEdge = bullets.lazy.filter { $0.lane % laneCount == lane }.map {
                $0.leadingEdge(at: now, screenWidth: screenWidth, speed: speed) + $0.estimatedWidth
            }.max() ?? -.infinity
            if rightEdge + horizontalGap <= screenWidth {
                return lane
            }
            if rightEdge < bestFallbackRightEdge {
                bestFallbackRightEdge = rightEdge
                bestFallbackLane = lane
            }
        }
        return needsFreeLane ? nil : bestFallbackLane
    }

    private static func singleLine(_ text: String) -> String {
        guard text.contains(where: \.isNewline) else {
            return text.trimmingCharacters(in: .whitespaces)
        }
        return text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

fileprivate struct DanmakuTypography {
    static let padding: CGFloat = 12
    static let markerSize: CGFloat = 6
    static let spacing: CGFloat = 8
    static let lineSpacing: CGFloat = 3
    static let verticalPadding: CGFloat = 6

    let fontStyle: SubtitleFontStyle
    let fontSize: Double
    let showOriginal: Bool
    let primaryFont: NSFont
    let originalFont: NSFont
    let speakerFont: NSFont
    let primaryLineHeight: CGFloat
    let originalLineHeight: CGFloat

    init(fontStyle: SubtitleFontStyle, fontSize: Double, showOriginal: Bool) {
        self.fontStyle = fontStyle
        self.fontSize = fontSize
        self.showOriginal = showOriginal

        let primarySize = max(15, min(28, fontSize * 0.82))
        primaryFont = fontStyle.nativeFont(size: primarySize, weight: .medium)
        originalFont = fontStyle.nativeFont(size: max(12, primarySize * 0.70), weight: .regular)
        speakerFont = .systemFont(ofSize: 11, weight: .medium)
        primaryLineHeight = ceil(primaryFont.ascender - primaryFont.descender + primaryFont.leading)
        originalLineHeight = ceil(originalFont.ascender - originalFont.descender + originalFont.leading)
    }

    func width(original: String, translation: String?, speakerLabel: String?) -> CGFloat {
        let primaryWidth = (translation ?? original).size(withAttributes: [.font: primaryFont]).width
        let originalWidth = showOriginal && translation != nil
            ? original.size(withAttributes: [.font: originalFont]).width
            : 0
        let speakerWidth = speakerLabel.map { $0.size(withAttributes: [.font: speakerFont]).width + Self.spacing } ?? 0
        return ceil(max(primaryWidth, originalWidth) + Self.padding * 2 + Self.markerSize + Self.spacing + speakerWidth)
    }

    func height(hasTranslation: Bool) -> CGFloat {
        primaryLineHeight + Self.verticalPadding * 2
            + (showOriginal && hasTranslation ? Self.lineSpacing + originalLineHeight : 0)
    }
}

// MARK: - Danmaku Overlay View

struct DanmakuView: View {
    @Environment(AppState.self) private var state
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let store: DanmakuStore

    var body: some View {
        GeometryReader { geo in
            let hasMovingBullets = store.bullets.contains { $0.pause == nil }
            TimelineView(.animation(paused: !hasMovingBullets || reduceMotion)) { context in
                let now = context.date.timeIntervalSinceReferenceDate

                ZStack(alignment: .topLeading) {
                    ForEach(store.bullets) { bullet in
                        let frame = store.frame(for: bullet, screenSize: geo.size, speed: store.currentSpeed,
                                                lanes: state.danmakuLanes, reduceMotion: reduceMotion, now: now)
                        if frame.maxX > 0 && frame.minX < geo.size.width {
                            DanmakuCaptionView(
                                bullet: bullet,
                                colorPreset: .forDetectedSpeaker(bullet.detectedSpeaker, fallback: state.speakerColor(for: bullet.source)),
                                typography: store.typography,
                                theme: state.subtitleTheme,
                                opacity: state.overlayOpacity,
                                textColorRGB: state.subtitleTextColorRGB,
                                reduceMotion: reduceMotion
                            )
                            .fixedSize()
                            .offset(x: frame.minX, y: frame.minY)
                            .zIndex(store.stackingOrder(for: bullet.id))
                        }
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            }
        }
        .ignoresSafeArea()
    }
}

private struct DanmakuCaptionView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let bullet: DanmakuBullet
    let colorPreset: SpeakerColorPreset
    let typography: DanmakuTypography
    let theme: SubtitleTheme
    let opacity: Double
    let textColorRGB: Int?
    let reduceMotion: Bool

    var body: some View {
        let palette = SubtitleThemePalette(theme: theme, textColorRGB: textColorRGB)
        let shape = RoundedRectangle(cornerRadius: 8)
        let strength = SubtitleThemePalette.backgroundStrength(opacity, reduceTransparency: reduceTransparency)

        HStack(spacing: DanmakuTypography.spacing) {
            Circle()
                .fill(colorPreset.color)
                .frame(width: DanmakuTypography.markerSize, height: DanmakuTypography.markerSize)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: DanmakuTypography.lineSpacing) {
                Text(bullet.translation ?? bullet.original)
                    .font(Font(typography.primaryFont))
                    .foregroundStyle(palette.primaryTextColor(isFinal: true))
                    .lineLimit(1)
                    .contentTransition(.opacity)

                if typography.showOriginal && bullet.translation != nil {
                    Text(bullet.original)
                        .font(Font(typography.originalFont))
                        .foregroundStyle(palette.secondaryTextColor(isFinal: true))
                        .lineLimit(1)
                }
            }

            if let speakerLabel = bullet.speakerLabel {
                Text(speakerLabel)
                    .font(Font(typography.speakerFont))
                    .foregroundStyle(palette.isLight ? colorPreset.lightSurfaceInk : colorPreset.darkSurfaceInk)
                    .lineLimit(1)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, DanmakuTypography.padding)
        .padding(.vertical, DanmakuTypography.verticalPadding)
        .background {
            if strength > 0 {
                ZStack {
                    shape.fill(palette.surfaceColor)
                    if theme != .cinematic {
                        shape.strokeBorder(palette.dividerColor, lineWidth: 1)
                    }
                }
                .opacity(strength)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(bullet.speaker)
        .animation(EchoTheme.gentleEase(reduceMotion: reduceMotion), value: bullet.translation)
    }
}
