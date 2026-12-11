import SwiftUI

struct HistoryGlyph: View {
    enum Kind {
        case search, close, chevronDown
    }

    let kind: Kind
    let size: CGFloat

    init(_ kind: Kind, size: CGFloat = 16) {
        self.kind = kind
        self.size = size
    }

    var body: some View {
        Outline(kind: kind)
            .stroke(style: StrokeStyle(lineWidth: 1.35 * size / 16, lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    private struct Outline: Shape {
        let kind: Kind

        func path(in rect: CGRect) -> Path {
            var path = Path()

            func line(from x: CGFloat, _ y: CGFloat, to endX: CGFloat, _ endY: CGFloat) {
                path.move(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: endX, y: endY))
            }

            switch kind {
            case .search:
                path.addEllipse(in: CGRect(x: 2.4, y: 2.3, width: 7.9, height: 7.9))
                line(from: 9.4, 9.4, to: 13.5, 13.5)
            case .close:
                line(from: 4.2, 4.2, to: 11.8, 11.8)
                line(from: 11.8, 4.2, to: 4.2, 11.8)
            case .chevronDown:
                path.addLines([
                    CGPoint(x: 3.8, y: 6.1),
                    CGPoint(x: 8, y: 10.3),
                    CGPoint(x: 12.2, y: 6.1)
                ])
            }

            return path.applying(CGAffineTransform(
                a: rect.width / 16, b: 0, c: 0, d: rect.height / 16, tx: rect.minX, ty: rect.minY
            ))
        }
    }
}
