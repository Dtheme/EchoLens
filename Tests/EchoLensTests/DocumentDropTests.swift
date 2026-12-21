import AppKit
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct DocumentDropTests {
    @Test func droppingFilesAppendsOnlyNewDocumentsInOrder() {
        let base = URL(fileURLWithPath: "/tmp", isDirectory: true)
        let urls = ["book.md", "01.srt", "paper.pdf"].map { base.appendingPathComponent($0) }
        var queue = [DocumentTranslationView.QueuedDocument]()
        #expect(DocumentTranslationView.append([urls[0]], to: &queue) == nil)
        let report = DocumentTranslationView.append(
            [urls[1], urls[0], urls[1], base.appendingPathComponent("folder.txt", isDirectory: true),
             base.appendingPathComponent("unsupported.png"), urls[2]], to: &queue
        )
        #expect(queue.map(\.url) == urls)
        #expect(report == L10n.tr("%@ 个文件格式不支持", "2") + L10n.tr("，") + L10n.tr("已跳过 %@ 个重复文件", "2"))
        let overflow = DocumentTranslationView.append(
            (1...30).map { base.appendingPathComponent("\($0).txt") }, to: &queue
        )
        #expect(queue.count == 30)
        #expect(overflow == L10n.tr("队列上限为 30 个文件，另有 %@ 个未添加", "3"))
    }

    @Test func nativeSidebarDropWhenEnabled() async throws {
        guard let dir = ProcessInfo.processInfo.environment["ECHOLENS_DOCUMENT_SNAPSHOT"] else { return }
        _ = NSApplication.shared
        let output = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let sample = temp.appendingPathComponent("新增文档.md")
        try "# Example\n\nAdded by drag and drop.".write(to: sample, atomically: true, encoding: .utf8)
        let suite = "EchoLensTests.FileDrop.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        var ast = try TranslationDocumentAST.parse(text: "# A rainy day\n\nThe first drop landed on my notebook.", format: .md)
        ast.applyEngineTranslation("下雨天", forSegmentID: 0)
        ast.applyEngineTranslation("第一滴雨落在我的笔记本上。", forSegmentID: 1)
        let files = ["沿岸手记.md", "航行记录.md"].map {
            DocumentTranslationView.QueuedDocument(
                url: output.appendingPathComponent($0), format: .md, exportFormat: .md,
                ast: ast, isParsing: false, completedSegments: 2, resolvedPairLabel: "英 → 中", isTranslated: true
            )
        }
        let frame = NSRect(x: 0, y: 0, width: 1110, height: 600)
        let view = NSHostingView(rootView: DocumentTranslationView(documents: files).environment(state)
            .environment(\.colorScheme, .light).frame(width: frame.width, height: frame.height))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = view
        defer { window.contentView = nil }
        view.frame = frame
        func snapshot(_ name: String) async throws -> Data {
            try await Task.sleep(for: .milliseconds(120))
            view.layoutSubtreeIfNeeded()
            let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: rep)
            let png = try #require(rep.representation(using: .png, properties: [:]))
            try png.write(to: output.appendingPathComponent("reader_drop_\(name).png"))
            // The reader builds its outline asynchronously. Compare only the drop target.
            let pixels = try #require(rep.cgImage)
            let sidebar = try #require(pixels.cropping(to: CGRect(
                x: 0, y: 0, width: 224 * CGFloat(pixels.width) / frame.width, height: CGFloat(pixels.height)
            )))
            return try #require(NSBitmapImageRep(cgImage: sidebar).representation(using: .png, properties: [:]))
        }
        let initial = try await snapshot("initial")
        let info = FileDrag(window: window, file: sample)
        defer { info.draggingPasteboard.releaseGlobally() }
        func destination(in node: NSView) -> NSView? {
            if node.registeredDraggedTypes.contains(NSPasteboard.PasteboardType("public.item")),
               node.bounds.contains(node.convert(info.draggingLocation, from: nil)) { return node }
            for child in node.subviews {
                if let target = destination(in: child) { return target }
            }
            return nil
        }
        let target = try #require(destination(in: view))
        let accepted = target.draggingEntered(info)
        let highlight = try await snapshot("highlight")
        target.draggingExited(info)
        let exit = try await snapshot("exit")
        info.draggingLocation = NSPoint(x: 100, y: 516)
        let rowTarget = try #require(destination(in: view))
        let rowAccepted = rowTarget.draggingEntered(info)
        let row = try await snapshot("row")
        let ready = rowTarget.prepareForDragOperation(info)
        let performed = rowTarget.performDragOperation(info)
        rowTarget.concludeDragOperation(info)
        let added = try await snapshot("added")
        #expect(ready)
        #expect(initial != highlight)
        #expect(initial == exit)
        #expect(highlight == row)
        #expect(added != initial && added != row)
        #expect(accepted.contains(.copy))
        #expect(rowAccepted.contains(.copy))
        #expect(performed)
    }
}

@MainActor
private final class FileDrag: NSObject, NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingSourceOperationMask: NSDragOperation = [.copy, .generic]
    var draggingLocation = NSPoint(x: 100, y: 240)
    var draggedImageLocation: NSPoint { draggingLocation }
    nonisolated var draggedImage: NSImage? { nil }
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingSource: Any? { nil }
    let draggingSequenceNumber = 333
    var draggingFormation: NSDraggingFormation = .none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight = .none

    init(window: NSWindow, file: URL) {
        draggingDestinationWindow = window
        super.init()
        draggingPasteboard.writeObjects([file as NSURL])
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions = [], for view: NSView?,
                                classes: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
        var stop: ObjCBool = false
        for (idx, object) in (draggingPasteboard.readObjects(forClasses: classes, options: searchOptions) ?? []).enumerated() {
            if let writer = object as? NSPasteboardWriting { block(NSDraggingItem(pasteboardWriter: writer), idx, &stop) }
            if stop.boolValue { break }
        }
    }
}
