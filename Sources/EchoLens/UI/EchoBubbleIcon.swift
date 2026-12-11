import AppKit
import CoreText

@MainActor
enum EchoBubbleIcon {
    static let outlined = makeImage(style: .outlined)
    static let filled = makeImage(style: .filled)
    static let popoverHeader = makeImage(width: 42, style: .brand)
    static let appearance = makeImage(width: 28, style: .outlined)
    static let emptyTranscript = makeImage(width: 56, style: .outlined)

    private enum Style: Sendable {
        case outlined, filled, brand
    }

    private static func makeImage(width: CGFloat = 34, style: Style) -> NSImage {
        let size = CGSize(width: width, height: width / 2)
        let canvas = CGSize(width: 34, height: 17)
        let bubbleBounds = CGRect(origin: .zero, size: canvas).insetBy(dx: 1.5, dy: 1.5)

        let image = NSImage(size: size, flipped: true) { @Sendable rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }

            context.saveGState()
            context.translateBy(x: rect.minX, y: rect.minY)
            context.scaleBy(x: rect.width / canvas.width, y: rect.height / canvas.height)
            let ink = CGColor(gray: 0, alpha: 1)
            context.setFillColor(ink)

            let bubble = bubblePath(in: bubbleBounds)
            let mark = wordmarkPath(in: bubbleBounds)
            context.addPath(bubble)
            switch style {
            case .brand:
                context.setFillColor(CGColor(srgbRed: 216.0 / 255, green: 250.0 / 255,
                                             blue: 118.0 / 255, alpha: 1))
                context.fillPath()
                context.setFillColor(CGColor(srgbRed: 35.0 / 255, green: 25.0 / 255,
                                             blue: 66.0 / 255, alpha: 1))
                context.addPath(mark)
                context.fillPath()
            case .filled:
                context.addPath(mark)
                context.fillPath(using: .evenOdd)
            case .outlined:
                context.setStrokeColor(ink)
                context.setLineWidth(1.5)
                context.setLineJoin(.round)
                context.strokePath()
                context.addPath(mark)
                context.fillPath()
            }
            context.restoreGState()
            return true
        }
        image.isTemplate = style != .brand
        return image
    }

    private nonisolated static func bubblePath(in bounds: CGRect) -> CGPath {
        let radius = bounds.height / 2
        let leftCenter = CGPoint(x: bounds.minX + radius, y: bounds.midY)
        let rightCenter = CGPoint(x: bounds.maxX - radius, y: bounds.midY)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: leftCenter.x, y: bounds.minY))
        path.addLine(to: CGPoint(x: rightCenter.x, y: bounds.minY))
        path.addArc(center: rightCenter, radius: radius,
                    startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
        path.addLine(to: CGPoint(x: bounds.minX, y: bounds.maxY))
        path.addLine(to: CGPoint(x: bounds.minX, y: bounds.midY))
        path.addArc(center: leftCenter, radius: radius,
                    startAngle: .pi, endAngle: 3 * .pi / 2, clockwise: false)
        path.closeSubpath()
        return path
    }

    private nonisolated static func wordmarkPath(in bounds: CGRect) -> CGPath {
        let font = CTFontCreateWithName("AvenirNext-Bold" as CFString, 12, nil)
        let text = NSAttributedString(string: "Echo", attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            .kern: -0.32
        ])
        let line = CTLineCreateWithAttributedString(text)
        let path = CGMutablePath()

        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            for index in 0..<CTRunGetGlyphCount(run) {
                let range = CFRange(location: index, length: 1)
                var glyph: CGGlyph = 0
                var position = CGPoint.zero
                CTRunGetGlyphs(run, range, &glyph)
                CTRunGetPositions(run, range, &position)
                if let outline = CTFontCreatePathForGlyph(font, glyph, nil) {
                    path.addPath(outline, transform: CGAffineTransform(translationX: position.x, y: position.y))
                }
            }
        }

        let ink = path.boundingBoxOfPath
        let scale = min(24 / ink.width, 8.5 / ink.height)
        var transform = CGAffineTransform(
            a: scale, b: 0, c: 0, d: -scale,
            tx: bounds.midX - ink.midX * scale,
            ty: bounds.midY + ink.midY * scale
        )
        return path.copy(using: &transform) ?? path
    }
}
