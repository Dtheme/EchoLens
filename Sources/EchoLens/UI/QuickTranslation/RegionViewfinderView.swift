import AppKit
import Carbon
import CoreGraphics

// MARK: - Snapshot & Window Models

struct RegionWindowCandidate: Equatable, Sendable {
    let windowID: CGWindowID
    let ownerName: String
    let title: String
    /// Window bounds in AppKit global screen points (bottom-left origin).
    let frame: CGRect
}

struct RegionDisplaySnapshot: Sendable {
    let displayID: CGDirectDisplayID
    /// Display frame in AppKit global screen points (bottom-left origin).
    let screenFrame: CGRect
    /// Display visible frame in AppKit global screen points.
    let visibleFrame: CGRect
    let backingScaleFactor: CGFloat
    let cgImage: CGImage
}

// MARK: - Shared Multi-Display Viewfinder Session

@MainActor
final class RegionViewfinderSession {
    private struct WeakView {
        weak var value: RegionViewfinderView?
    }

    static let minimumFreeformDragDistance: CGFloat = 4
    static let minimumCaptureDimension: CGFloat = 6

    let windowCandidates: [RegionWindowCandidate]
    let isDarkAppearance: Bool

    var onCompleteSelection: ((CGRect) -> Void)?
    var onCancel: (() -> Void)?

    private(set) var cursorLocation: CGPoint
    private(set) var optionSuppressedSnap: Bool
    private(set) var isSpacePanning = false
    private(set) var dragAnchor: CGPoint?
    private(set) var dragCurrent: CGPoint?
    private var lastDragLocation: CGPoint?
    private(set) var isFreeformDragging = false
    private var views: [WeakView] = []
    private var isFinished = false

    init(
        windowCandidates: [RegionWindowCandidate],
        initialCursorLocation: CGPoint = NSEvent.mouseLocation,
        initialModifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags,
        isDarkAppearance: Bool
    ) {
        self.windowCandidates = windowCandidates
        self.cursorLocation = initialCursorLocation
        self.optionSuppressedSnap = initialModifiers.contains(.option)
        self.isDarkAppearance = isDarkAppearance
    }

    func attach(_ view: RegionViewfinderView) {
        views.removeAll { $0.value == nil || $0.value === view }
        views.append(WeakView(value: view))
    }

    var hoveredWindow: RegionWindowCandidate? {
        guard !isFreeformDragging, !optionSuppressedSnap else { return nil }
        return windowCandidates.first { $0.frame.contains(cursorLocation) }
    }

    var isWindowSnapActive: Bool {
        !isFreeformDragging && hoveredWindow != nil
    }

    var activeSelectionRect: CGRect? {
        if isFreeformDragging, let anchor = dragAnchor, let current = dragCurrent {
            return CGRect(
                x: min(anchor.x, current.x),
                y: min(anchor.y, current.y),
                width: abs(current.x - anchor.x),
                height: abs(current.y - anchor.y)
            )
        }
        return hoveredWindow?.frame
    }

    func updateCursor(_ globalPoint: CGPoint, modifierFlags: NSEvent.ModifierFlags) {
        guard !isFinished else { return }
        cursorLocation = globalPoint
        optionSuppressedSnap = modifierFlags.contains(.option)
        invalidateAll()
    }

    func updateModifierFlags(_ modifierFlags: NSEvent.ModifierFlags) {
        guard !isFinished else { return }
        let suppressed = modifierFlags.contains(.option)
        guard suppressed != optionSuppressedSnap else { return }
        optionSuppressedSnap = suppressed
        invalidateAll()
    }

    func beginDrag(at globalPoint: CGPoint, modifierFlags: NSEvent.ModifierFlags) {
        guard !isFinished else { return }
        cursorLocation = globalPoint
        optionSuppressedSnap = modifierFlags.contains(.option)
        dragAnchor = globalPoint
        dragCurrent = globalPoint
        lastDragLocation = globalPoint
        isFreeformDragging = false
        invalidateAll()
    }

    func updateDrag(to globalPoint: CGPoint, modifierFlags: NSEvent.ModifierFlags) {
        guard !isFinished, let anchor = dragAnchor else { return }
        cursorLocation = globalPoint
        optionSuppressedSnap = modifierFlags.contains(.option)

        if !isFreeformDragging {
            let distance = hypot(globalPoint.x - anchor.x, globalPoint.y - anchor.y)
            if distance >= Self.minimumFreeformDragDistance {
                isFreeformDragging = true
            }
        }

        if isFreeformDragging && isSpacePanning, let previous = lastDragLocation, let current = dragCurrent {
            let dx = globalPoint.x - previous.x
            let dy = globalPoint.y - previous.y
            dragAnchor = CGPoint(x: anchor.x + dx, y: anchor.y + dy)
            dragCurrent = CGPoint(x: current.x + dx, y: current.y + dy)
        } else {
            dragCurrent = globalPoint
        }

        lastDragLocation = globalPoint
        invalidateAll()
    }

    func endDrag(at globalPoint: CGPoint, modifierFlags: NSEvent.ModifierFlags) {
        guard !isFinished else { return }
        cursorLocation = globalPoint
        optionSuppressedSnap = modifierFlags.contains(.option)

        defer {
            dragAnchor = nil
            dragCurrent = nil
            lastDragLocation = nil
            isFreeformDragging = false
            isSpacePanning = false
        }

        if isFreeformDragging, let anchor = dragAnchor {
            let rect = CGRect(
                x: min(anchor.x, globalPoint.x),
                y: min(anchor.y, globalPoint.y),
                width: abs(globalPoint.x - anchor.x),
                height: abs(globalPoint.y - anchor.y)
            )
            if rect.width >= Self.minimumCaptureDimension && rect.height >= Self.minimumCaptureDimension {
                finish(with: rect)
            } else {
                invalidateAll()
            }
            return
        }

        // Single click (< 4pt drag distance): capture snapped window if one is under cursor.
        if let snapped = hoveredWindow,
           snapped.frame.width >= Self.minimumCaptureDimension,
           snapped.frame.height >= Self.minimumCaptureDimension {
            finish(with: snapped.frame)
        } else {
            invalidateAll()
        }
    }

    @discardableResult
    func handleKeyDown(keyCode: UInt16) -> Bool {
        guard !isFinished else { return true }
        switch Int(keyCode) {
        case kVK_Escape:
            cancel()
            return true
        case kVK_Space:
            if !isSpacePanning {
                isSpacePanning = true
                invalidateAll()
            }
            return true
        default:
            return false
        }
    }

    @discardableResult
    func handleKeyUp(keyCode: UInt16) -> Bool {
        guard !isFinished else { return true }
        if Int(keyCode) == kVK_Space {
            if isSpacePanning {
                isSpacePanning = false
                invalidateAll()
            }
            return true
        }
        return false
    }

    func cancel() {
        guard !isFinished else { return }
        isFinished = true
        onCancel?()
    }

    private func finish(with selectionRect: CGRect) {
        guard !isFinished else { return }
        isFinished = true
        onCompleteSelection?(selectionRect)
    }

    private func invalidateAll() {
        for entry in views {
            entry.value?.needsDisplay = true
        }
    }
}

// MARK: - Non-Activating Fullscreen Viewfinder Panel

final class RegionViewfinderPanel: NSPanel {
    let snapshot: RegionDisplaySnapshot
    private let session: RegionViewfinderSession

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(snapshot: RegionDisplaySnapshot, session: RegionViewfinderSession) {
        self.snapshot = snapshot
        self.session = session
        super.init(
            contentRect: snapshot.screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        title = "区域截屏快译取景器"
        setAccessibilityLabel("区域截屏快译取景器")
        level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)) + 1)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        ignoresMouseEvents = false
        animationBehavior = .none

        let view = RegionViewfinderView(snapshot: snapshot, session: session)
        contentView = view
        session.attach(view)
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .keyDown:
            if session.handleKeyDown(keyCode: event.keyCode) { return }
        case .keyUp:
            if session.handleKeyUp(keyCode: event.keyCode) { return }
        case .flagsChanged:
            session.updateModifierFlags(event.modifierFlags)
        case .rightMouseDown:
            session.cancel()
            return
        default:
            break
        }
        super.sendEvent(event)
    }
}

// MARK: - 120Hz CoreGraphics Optical Viewfinder Canvas

final class RegionViewfinderView: NSView {
    static let reticleCursor: NSCursor = {
        let size = NSSize(width: 23, height: 23)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let outerColor = NSColor(srgbRed: 0.055, green: 0.067, blue: 0.086, alpha: 0.85).cgColor
            let innerColor = NSColor.white.withAlphaComponent(0.96).cgColor

            func strokeCrosshair(lineWidth: CGFloat, color: CGColor) {
                ctx.saveGState()
                ctx.setStrokeColor(color)
                ctx.setLineWidth(lineWidth)
                ctx.setLineCap(.round)
                // Four crisp arms leaving a 3pt optical center aperture
                ctx.move(to: CGPoint(x: center.x - 9.5, y: center.y))
                ctx.addLine(to: CGPoint(x: center.x - 3.0, y: center.y))
                ctx.move(to: CGPoint(x: center.x + 3.0, y: center.y))
                ctx.addLine(to: CGPoint(x: center.x + 9.5, y: center.y))
                ctx.move(to: CGPoint(x: center.x, y: center.y - 9.5))
                ctx.addLine(to: CGPoint(x: center.x, y: center.y - 3.0))
                ctx.move(to: CGPoint(x: center.x, y: center.y + 3.0))
                ctx.addLine(to: CGPoint(x: center.x, y: center.y + 9.5))
                ctx.strokePath()
                ctx.restoreGState()
            }

            strokeCrosshair(lineWidth: 2.2, color: outerColor)
            strokeCrosshair(lineWidth: 1.0, color: innerColor)

            ctx.setFillColor(innerColor)
            ctx.fillEllipse(in: CGRect(x: center.x - 0.75, y: center.y - 0.75, width: 1.5, height: 1.5))
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: 11.5, y: 11.5))
    }()

    private static let instructionText = "单击选窗口 · 拖拽框选 · Esc 取消"

    private let snapshot: RegionDisplaySnapshot
    private let session: RegionViewfinderSession
    private var trackingAreaRef: NSTrackingArea?

    init(snapshot: RegionDisplaySnapshot, session: RegionViewfinderSession) {
        self.snapshot = snapshot
        self.session = session
        super.init(frame: NSRect(origin: .zero, size: snapshot.screenFrame.size))
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef {
            removeTrackingArea(trackingAreaRef)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: Self.reticleCursor)
    }

    override func cursorUpdate(with event: NSEvent) {
        Self.reticleCursor.set()
    }

    override func mouseEntered(with event: NSEvent) {
        Self.reticleCursor.set()
        session.updateCursor(globalPoint(for: event), modifierFlags: event.modifierFlags)
    }

    override func mouseMoved(with event: NSEvent) {
        Self.reticleCursor.set()
        session.updateCursor(globalPoint(for: event), modifierFlags: event.modifierFlags)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        Self.reticleCursor.set()
        session.beginDrag(at: globalPoint(for: event), modifierFlags: event.modifierFlags)
    }

    override func mouseDragged(with event: NSEvent) {
        Self.reticleCursor.set()
        session.updateDrag(to: globalPoint(for: event), modifierFlags: event.modifierFlags)
    }

    override func mouseUp(with event: NSEvent) {
        session.endDrag(at: globalPoint(for: event), modifierFlags: event.modifierFlags)
    }

    override func rightMouseDown(with event: NSEvent) {
        session.cancel()
    }

    override func keyDown(with event: NSEvent) {
        if !session.handleKeyDown(keyCode: event.keyCode) {
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if !session.handleKeyUp(keyCode: event.keyCode) {
            super.keyUp(with: event)
        }
    }

    override func flagsChanged(with event: NSEvent) {
        session.updateModifierFlags(event.modifierFlags)
    }

    private func globalPoint(for event: NSEvent) -> CGPoint {
        guard let window else { return NSEvent.mouseLocation }
        return window.convertPoint(toScreen: event.locationInWindow)
    }

    private func localRect(fromGlobal rect: CGRect) -> CGRect {
        CGRect(
            x: rect.minX - snapshot.screenFrame.minX,
            y: rect.minY - snapshot.screenFrame.minY,
            width: rect.width,
            height: rect.height
        )
    }

    private func localPoint(fromGlobal point: CGPoint) -> CGPoint {
        CGPoint(
            x: point.x - snapshot.screenFrame.minX,
            y: point.y - snapshot.screenFrame.minY
        )
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = max(window?.backingScaleFactor ?? snapshot.backingScaleFactor, 1.0)
        let hairline = 1.0 / scale

        // 1. Crisp 1:1 frozen display snapshot.
        ctx.saveGState()
        ctx.interpolationQuality = .none
        ctx.draw(snapshot.cgImage, in: bounds)
        ctx.restoreGState()

        let globalSelection = session.activeSelectionRect
        let clippedGlobalSelection = globalSelection?.intersection(snapshot.screenFrame)
        let activeLocal: CGRect? = {
            guard let clipped = clippedGlobalSelection,
                  !clipped.isNull, !clipped.isEmpty,
                  clipped.width > 0.5, clipped.height > 0.5 else {
                return nil
            }
            return localRect(fromGlobal: clipped)
        }()

        // 2. ViewfinderVeil (#0E1116 @ 22% light / 30% dark) with even-odd 100% un-dimmed aperture cutout.
        let veilAlpha: CGFloat = session.isDarkAppearance ? 0.30 : 0.22
        let veilColor = NSColor(srgbRed: 14.0 / 255.0, green: 17.0 / 255.0, blue: 22.0 / 255.0, alpha: veilAlpha).cgColor

        ctx.saveGState()
        ctx.setFillColor(veilColor)
        if let activeLocal {
            let path = CGMutablePath()
            path.addRect(bounds)
            if session.isWindowSnapActive {
                path.addRoundedRect(in: activeLocal, cornerWidth: 6, cornerHeight: 6)
            } else {
                path.addRect(activeLocal)
            }
            ctx.addPath(path)
            ctx.fillPath(using: .evenOdd)
        } else {
            ctx.fill(bounds)
        }
        ctx.restoreGState()

        // 3. Subtle optical guide ticks around cursor on the active display when idle or freeform dragging.
        if snapshot.screenFrame.contains(session.cursorLocation) {
            drawCursorGuide(at: localPoint(fromGlobal: session.cursorLocation), hairline: hairline, in: ctx)
        }

        // 4. Dual-contrast reticle border + monospaced dimension pill.
        if let activeLocal, let fullSelection = globalSelection {
            drawReticleBorder(around: activeLocal, hairline: hairline, in: ctx)

            // Render dimension pill on the display containing the selection's top-left/bottom-left anchor or center.
            let anchorProbe = CGPoint(
                x: min(max(fullSelection.minX + 4, fullSelection.minX), fullSelection.maxX),
                y: min(max(fullSelection.minY + 4, fullSelection.minY), fullSelection.maxY)
            )
            let centerProbe = CGPoint(x: fullSelection.midX, y: fullSelection.midY)
            if snapshot.screenFrame.contains(anchorProbe) || snapshot.screenFrame.contains(centerProbe) {
                drawDimensionPill(
                    fullSelection: fullSelection,
                    localSelection: activeLocal,
                    hairline: hairline,
                    in: ctx
                )
            }
        }

        // 5. Quiet bottom instruction capsule on the screen containing the cursor.
        if snapshot.screenFrame.contains(session.cursorLocation) {
            drawInstructionCapsule(avoiding: activeLocal, hairline: hairline, in: ctx)
        }
    }

    private func drawCursorGuide(at point: CGPoint, hairline: CGFloat, in ctx: CGContext) {
        guard !session.isWindowSnapActive else { return }
        ctx.saveGState()
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
        ctx.setLineWidth(hairline)
        let span: CGFloat = 22
        let gap: CGFloat = 11
        ctx.move(to: CGPoint(x: point.x - span, y: point.y))
        ctx.addLine(to: CGPoint(x: point.x - gap, y: point.y))
        ctx.move(to: CGPoint(x: point.x + gap, y: point.y))
        ctx.addLine(to: CGPoint(x: point.x + span, y: point.y))
        ctx.move(to: CGPoint(x: point.x, y: point.y - span))
        ctx.addLine(to: CGPoint(x: point.x, y: point.y - gap))
        ctx.move(to: CGPoint(x: point.x, y: point.y + gap))
        ctx.addLine(to: CGPoint(x: point.x, y: point.y + span))
        ctx.strokePath()
        ctx.restoreGState()
    }

    private func drawReticleBorder(around rect: CGRect, hairline: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        if session.isWindowSnapActive {
            // SteelAccent (#315C87 light / #A4C8EE dark) 1.5pt highlight + crisp inner white hairline
            let accentColor = session.isDarkAppearance
                ? NSColor(srgbRed: 164.0 / 255.0, green: 200.0 / 255.0, blue: 238.0 / 255.0, alpha: 0.96)
                : NSColor(srgbRed: 49.0 / 255.0, green: 92.0 / 255.0, blue: 135.0 / 255.0, alpha: 0.96)

            let outerRect = rect.insetBy(dx: -0.75, dy: -0.75)
            let outerPath = CGPath(roundedRect: outerRect, cornerWidth: 6.75, cornerHeight: 6.75, transform: nil)
            ctx.setStrokeColor(accentColor.cgColor)
            ctx.setLineWidth(1.5)
            ctx.addPath(outerPath)
            ctx.strokePath()

            let innerRect = rect.insetBy(dx: hairline * 0.5, dy: hairline * 0.5)
            if innerRect.width > 2, innerRect.height > 2 {
                let innerPath = CGPath(roundedRect: innerRect, cornerWidth: 5.5, cornerHeight: 5.5, transform: nil)
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.88).cgColor)
                ctx.setLineWidth(hairline)
                ctx.addPath(innerPath)
                ctx.strokePath()
            }
        } else {
            // Dual-contrast 1 / displayScale optical reticle border (#FFFFFF inner + dark outer hairline)
            let outerRect = rect.insetBy(dx: -hairline * 0.5, dy: -hairline * 0.5)
            ctx.setStrokeColor(NSColor(srgbRed: 14.0 / 255.0, green: 17.0 / 255.0, blue: 22.0 / 255.0, alpha: 0.78).cgColor)
            ctx.setLineWidth(hairline)
            ctx.stroke(outerRect)

            let innerRect = rect.insetBy(dx: hairline * 0.5, dy: hairline * 0.5)
            if innerRect.width > 1, innerRect.height > 1 {
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.96).cgColor)
                ctx.setLineWidth(hairline)
                ctx.stroke(innerRect)
            }

            // Subtle 6pt optical rangefinder corner ticks
            if rect.width >= 20, rect.height >= 20 {
                let tick: CGFloat = 6
                ctx.setStrokeColor(NSColor.white.cgColor)
                ctx.setLineWidth(max(1.0, hairline * 2.0))
                ctx.setLineCap(.square)

                // Bottom-left
                ctx.move(to: CGPoint(x: rect.minX, y: rect.minY + tick))
                ctx.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
                ctx.addLine(to: CGPoint(x: rect.minX + tick, y: rect.minY))
                // Bottom-right
                ctx.move(to: CGPoint(x: rect.maxX - tick, y: rect.minY))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + tick))
                // Top-left
                ctx.move(to: CGPoint(x: rect.minX, y: rect.maxY - tick))
                ctx.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
                ctx.addLine(to: CGPoint(x: rect.minX + tick, y: rect.maxY))
                // Top-right
                ctx.move(to: CGPoint(x: rect.maxX - tick, y: rect.maxY))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
                ctx.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - tick))
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }

    private func drawDimensionPill(
        fullSelection: CGRect,
        localSelection: CGRect,
        hairline: CGFloat,
        in ctx: CGContext
    ) {
        let widthInt = max(1, Int(fullSelection.width.rounded()))
        let heightInt = max(1, Int(fullSelection.height.rounded()))
        let dimensionText: String
        if session.isWindowSnapActive,
           let owner = session.hoveredWindow?.ownerName.trimmingCharacters(in: .whitespacesAndNewlines),
           !owner.isEmpty {
            dimensionText = "\(owner)  ·  \(widthInt) × \(heightInt)"
        } else {
            dimensionText = "\(widthInt) × \(heightInt)"
        }

        let font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        let inkColor = NSColor(srgbRed: 239.0 / 255.0, green: 242.0 / 255.0, blue: 246.0 / 255.0, alpha: 0.98)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: inkColor
        ]
        let textSize = (dimensionText as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 8.5
        let padY: CGFloat = 4.0
        let pillSize = CGSize(width: ceil(textSize.width + padX * 2), height: ceil(textSize.height + padY * 2))

        let localVisible = localRect(fromGlobal: snapshot.visibleFrame).insetBy(dx: 8, dy: 8)
        let gap: CGFloat = 6
        var pillX = min(max(localSelection.minX, localVisible.minX), max(localVisible.minX, localVisible.maxX - pillSize.width))
        var pillY = localSelection.maxY + gap
        if pillY + pillSize.height > localVisible.maxY {
            pillY = localSelection.minY - gap - pillSize.height
        }
        if pillY < localVisible.minY {
            // Inside top-left corner for fullscreen windows
            pillX = max(localVisible.minX, localSelection.minX + 10)
            pillY = min(localVisible.maxY - pillSize.height, localSelection.maxY - pillSize.height - 10)
        }

        let pillRect = CGRect(origin: CGPoint(x: pillX, y: pillY), size: pillSize)
        drawOpticalCapsule(
            in: pillRect,
            cornerRadius: 5.5,
            fill: NSColor(srgbRed: 24.0 / 255.0, green: 27.0 / 255.0, blue: 32.0 / 255.0, alpha: 0.88),
            border: NSColor.white.withAlphaComponent(0.18),
            hairline: hairline,
            ctx: ctx
        )

        let textOrigin = CGPoint(
            x: pillRect.minX + (pillRect.width - textSize.width) * 0.5,
            y: pillRect.minY + (pillRect.height - textSize.height) * 0.5
        )
        (dimensionText as NSString).draw(at: textOrigin, withAttributes: attrs)
    }

    private func drawInstructionCapsule(avoiding activeLocal: CGRect?, hairline: CGFloat, in ctx: CGContext) {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let inkColor = NSColor(srgbRed: 239.0 / 255.0, green: 242.0 / 255.0, blue: 246.0 / 255.0, alpha: 0.94)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: inkColor
        ]
        let textSize = (Self.instructionText as NSString).size(withAttributes: attrs)
        let padX: CGFloat = 14
        let padY: CGFloat = 6.5
        let capsuleSize = CGSize(width: ceil(textSize.width + padX * 2), height: ceil(textSize.height + padY * 2))

        let localVisible = localRect(fromGlobal: snapshot.visibleFrame)
        let x = localVisible.midX - capsuleSize.width * 0.5
        var y = max(localVisible.minY + 28, 36)
        var capsuleRect = CGRect(origin: CGPoint(x: x, y: y), size: capsuleSize)

        if let activeLocal, activeLocal.intersects(capsuleRect.insetBy(dx: -8, dy: -8)) {
            let topCandidateY = localVisible.maxY - capsuleSize.height - 24
            let topRect = CGRect(origin: CGPoint(x: x, y: topCandidateY), size: capsuleSize)
            if !activeLocal.intersects(topRect.insetBy(dx: -8, dy: -8)) {
                y = topCandidateY
                capsuleRect = topRect
            } else if session.isFreeformDragging {
                // Hide instruction capsule only while user actively drags directly underneath both positions.
                return
            }
        }

        drawOpticalCapsule(
            in: capsuleRect,
            cornerRadius: capsuleRect.height * 0.5,
            fill: NSColor(srgbRed: 22.0 / 255.0, green: 25.0 / 255.0, blue: 30.0 / 255.0, alpha: 0.86),
            border: NSColor.white.withAlphaComponent(0.16),
            hairline: hairline,
            ctx: ctx
        )

        let textOrigin = CGPoint(
            x: capsuleRect.minX + (capsuleRect.width - textSize.width) * 0.5,
            y: capsuleRect.minY + (capsuleRect.height - textSize.height) * 0.5
        )
        (Self.instructionText as NSString).draw(at: textOrigin, withAttributes: attrs)
    }

    private func drawOpticalCapsule(
        in rect: CGRect,
        cornerRadius: CGFloat,
        fill: NSColor,
        border: NSColor,
        hairline: CGFloat,
        ctx: CGContext
    ) {
        ctx.saveGState()
        let path = CGPath(
            roundedRect: rect,
            cornerWidth: min(cornerRadius, rect.width * 0.5),
            cornerHeight: min(cornerRadius, rect.height * 0.5),
            transform: nil
        )
        ctx.setFillColor(fill.cgColor)
        ctx.addPath(path)
        ctx.fillPath()

        let strokeRect = rect.insetBy(dx: hairline * 0.5, dy: hairline * 0.5)
        if strokeRect.width > 1, strokeRect.height > 1 {
            let strokePath = CGPath(
                roundedRect: strokeRect,
                cornerWidth: min(cornerRadius, strokeRect.width * 0.5),
                cornerHeight: min(cornerRadius, strokeRect.height * 0.5),
                transform: nil
            )
            ctx.setStrokeColor(border.cgColor)
            ctx.setLineWidth(hairline)
            ctx.addPath(strokePath)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}
