import SwiftUI

struct SubtitleDragHandle: View {
    static let size = CGSize(width: 50, height: 28)

    let onDragChanged: (NSPoint) -> Void
    let onDragEnded: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @GestureState private var isDragging = false

    var body: some View {
        let highlighted = isHovered || isDragging
        let hint = L10n.tr("拖动以移动字幕条")

        Image(nsImage: EchoBubbleIcon.outlined)
            .resizable()
            .foregroundStyle(.white)
            .opacity(highlighted ? 0 : 0.9)
            .overlay {
                Image(nsImage: EchoBubbleIcon.popoverHeader)
                    .resizable()
                    .opacity(highlighted ? 1 : 0)
            }
            .frame(width: 40, height: 20)
            .shadow(color: .black.opacity(0.8), radius: 1.5, y: 1)
            .scaleEffect(reduceMotion ? 1 : isDragging ? 0.96 : isHovered ? 1.12 : 1)
            .animation(EchoTheme.spring(reduceMotion: reduceMotion, duration: 0.22), value: isHovered)
            .animation(EchoTheme.gentleEase(reduceMotion: reduceMotion, duration: 0.12), value: isDragging)
            .frame(width: Self.size.width, height: Self.size.height)
            .contentShape(Rectangle())
            .pointerStyle(isDragging ? .grabActive : .grabIdle)
            .onHover { isHovered = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($isDragging) { _, dragging, _ in dragging = true }
                    .onChanged { _ in onDragChanged(NSEvent.mouseLocation) }
                    .onEnded { _ in onDragEnded() }
            )
            .help(hint)
            .accessibilityLabel(hint)
    }
}
