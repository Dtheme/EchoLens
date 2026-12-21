import AppKit
import SwiftUI

struct ScreenCapturePermissionGuide: View {
    let access: AnchoredRegionTranslationModel.ScreenAccess
    let openSettings: () -> Void
    let retry: () -> Void
    let applicationURL: URL?
    @State private var hovering = false
    private var granted: Bool { access == .granted }
    private var openedSettings: Bool { access != .needed }

    private var instruction: String {
        switch access {
        case .needed: L10n.tr("已在列表中？打开 EchoLens 旁的开关。")
        case .waiting: L10n.tr("打开 EchoLens 旁的开关。无法拖入时，用「＋」添加。")
        case .checkFailed: L10n.tr("未检测到权限。若已开启，请确认授权的是当前版本，再重启 EchoLens。")
        case .granted: ""
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if granted {
                Label(L10n.tr("已允许 EchoLens 录屏"), systemImage: "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(EchoPanelPalette.liveDot)
                    .padding(.horizontal, 6)
            } else if let applicationURL {
                applicationRow(applicationURL)
            } else {
                Text(L10n.tr("在「隐私与安全性 › 录屏与系统录音」中打开 EchoLens。"))
                    .font(.system(size: 13))
                    .padding(.horizontal, 6)
            }

            if !granted, applicationURL != nil {
                Text(instruction)
                    .font(.system(size: 12))
                    .foregroundStyle(EchoPanelPalette.detailInk)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }

            HStack(spacing: 6) {
                Spacer()
                if !granted {
                    Button(L10n.tr("打开系统设置…"), action: openSettings)
                        .buttonStyle(QuickTranslationCommand(appearance: openedSettings ? .quiet : .prominent))
                }
                if granted || openedSettings {
                    Button(granted ? L10n.tr("开始截屏") : L10n.tr("重新检测"), action: retry)
                        .buttonStyle(QuickTranslationCommand(appearance: .prominent))
                }
            }
        }
        .padding(4)
    }

    private func applicationRow(_ url: URL) -> some View {
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        return HStack(spacing: 10) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text("EchoLens")
                    .font(.system(size: 14, weight: .semibold))
                Text(L10n.tr("拖到「录屏与系统录音」列表"))
                    .font(.system(size: 12))
                    .foregroundStyle(EchoPanelPalette.detailInk)
            }
            Spacer(minLength: 4)
            Image(systemName: "hand.draw")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(hovering ? EchoPanelPalette.liveDot : EchoPanelPalette.detailInk)
        }
        .padding(.leading, 9)
        .padding(.trailing, 14)
        .padding(.vertical, 9)
        .background(hovering ? EchoPanelPalette.selectionFill : EchoPanelPalette.module, in: .rect(cornerRadius: 11))
        .overlay {
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(hovering ? EchoPanelPalette.liveDot : EchoPanelPalette.hairline,
                              style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            ApplicationDragSource(url: url, icon: icon, onClick: openSettings)
        }
        .onHover { hovering = $0 }
        .help(url.path)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.tr("EchoLens，可拖到录屏与系统录音列表"))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(L10n.tr("打开系统设置"))
        .accessibilityAction { openSettings() }
        .accessibilityAction(named: L10n.tr("在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        .contextMenu {
            Button(L10n.tr("在访达中显示")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }
}

struct ApplicationDragSource: NSViewRepresentable {
    let url: URL
    let icon: NSImage
    let onClick: () -> Void

    func makeNSView(context: Context) -> DragView { DragView() }

    func updateNSView(_ view: DragView, context: Context) {
        view.source = self
    }

    func draggingItem(at point: CGPoint) -> NSDraggingItem {
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(CGRect(x: point.x - 24, y: point.y - 24, width: 48, height: 48), contents: icon)
        return item
    }

    final class DragView: NSView, NSDraggingSource {
        var source: ApplicationDragSource?
        private var start: CGPoint?

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

        override func mouseDown(with event: NSEvent) {
            start = event.locationInWindow
        }

        override func mouseDragged(with event: NSEvent) {
            guard let source, let start else { return }
            let point = event.locationInWindow
            guard hypot(point.x - start.x, point.y - start.y) >= 3 else { return }
            self.start = nil
            let item = source.draggingItem(at: convert(point, from: nil))
            beginDraggingSession(with: [item], event: event, source: self)
        }

        override func mouseUp(with event: NSEvent) {
            defer { start = nil }
            if start != nil, bounds.contains(convert(event.locationInWindow, from: nil)) {
                source?.onClick()
            }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext)
            -> NSDragOperation {
            context == .outsideApplication ? [.copy, .link, .generic] : []
        }
    }
}
