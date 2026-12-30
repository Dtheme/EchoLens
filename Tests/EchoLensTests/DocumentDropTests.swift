import AppKit
import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct DocumentDropTests {
    @Test func closeWarningProtectsRunningWorkAndPartialOutputUntilExport() throws {
        let ast = try TranslationDocumentAST.parse(text: "First\n\nSecond", format: .txt)
        var doc = DocumentTranslationView.QueuedDocument(
            url: URL(filePath: "/tmp/example.txt"), format: .txt, exportFormat: .txt, ast: ast, isParsing: false
        )
        func warning(busy: Bool = false, editing: Bool = false) -> String? {
            DocumentTranslationView.closeWarning(for: [doc], busy: busy, editing: editing)
        }
        #expect(warning() == nil)
        #expect(warning(busy: true) != nil)
        #expect(warning(editing: true) != nil)
        let previous = doc
        doc.applyProgress(.init(completedSegments: 1, totalSegments: 2,
                                updates: [.init(segmentID: 0, translation: "一")],
                                estimatedRemainingSeconds: 2, tier1SalvageCount: 0, tier2FallbackCount: 0))
        #expect(doc.canExport && warning() != nil)
        #expect(warning() != warning(busy: true))
        doc.hasUnexportedChanges = false
        #expect(warning() == nil)
        doc.hasUnexportedChanges = true
        doc.restoreTranslation(from: previous)
        #expect(warning() == nil)
    }

    @Test func nearLimitDocumentNamesKeepSuffixAndExtensionWhenExportedTwice() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var ast = try TranslationDocumentAST.parse(text: "Word", format: .txt)
        ast.applyEngineTranslation("文字", forSegmentID: 0)
        let source = folder.appending(component: String(repeating: "a", count: 250) + ".txt")
        try Data("original".utf8).write(to: source)
        let doc = DocumentTranslationView.QueuedDocument(
            url: source, format: .txt, exportFormat: .txt, ast: ast, isParsing: false, completedSegments: 1,
            isTranslated: true
        )
        for _ in 0..<2 {
            try await DocumentTranslationView.exportDocument(doc, layout: .translationOnly, to: folder, inFolder: true)
        }
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(names.count == 3)
        #expect(names.contains(where: { $0.hasSuffix(L10n.tr("-译文") + "-2.txt") }))
        #expect(try String(contentsOf: source, encoding: .utf8) == "original")
    }

    @Test func quickImportAndFileDropShareAStandardizedDocumentIdentity() {
        let base = URL(filePath: "/tmp/DocumentQueue", directoryHint: .isDirectory)
        let original = base.appending(path: "report.md")
        let alternate = base.appending(path: "sub/../report.md")
        let other = base.appending(path: "other/report.md")
        var queue = [DocumentTranslationView.QueuedDocument]()
        #expect(DocumentTranslationView.append([original], to: &queue) == nil)
        let report = DocumentTranslationView.append([alternate, other], to: &queue)
        #expect(queue.map(\.url) == [original, other])
        #expect(report == L10n.tr("已跳过 %@ 个重复文件", "1"))
    }

    @Test func confirmationKeepsTheOriginalFilesEvenWhenAnotherImportArrives() throws {
        let first = URL(filePath: "/tmp/a/report.md")
        let second = URL(filePath: "/tmp/b/report.md")
        let new = URL(filePath: "/tmp/added.srt")
        let remote = try #require(URL(string: "file://other-host/manual.md"))
        var queue = [DocumentTranslationView.QueuedDocument]()
        let report = DocumentTranslationView.append([second, first, new, remote], to: &queue)
        #expect(report == L10n.tr("%@ 个文件格式不支持", "1"))
        #expect(DocumentTranslationView.confirmedIndices(for: [first], in: queue) == [1])
        #expect(DocumentTranslationView.confirmedIndices(for: [first, second], in: queue) == [1, 0])
        queue.removeFirst()
        #expect(DocumentTranslationView.confirmedIndices(for: [first, second], in: queue) == nil)
        #expect(DocumentTranslationView.confirmedIndices(for: [], in: queue) == nil)
    }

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

    @Test func quickImportsDrainOnceAndKeepExistingWork() throws {
        let suite = "EchoLensTests.DocumentImports.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        let base = FileManager.default.temporaryDirectory
        let urls = ["draft.md", "one.srt", "two.pdf"].map { base.appendingPathComponent($0) }

        state.pendingDocumentImports.append(urls[0])
        state.pendingDocumentImports.append(urls[1])
        var queue = [DocumentTranslationView.QueuedDocument]()
        #expect(DocumentTranslationView.append(state.takePendingDocumentImports(), to: &queue) == nil)
        try #require(queue.map(\.url) == Array(urls.prefix(2)))
        #expect(state.takePendingDocumentImports().isEmpty)

        queue[0].hasUnexportedChanges = true
        queue[1].completedSegments = 3
        state.pendingDocumentImports.append(contentsOf: [urls[0], urls[2]])
        let report = DocumentTranslationView.append(state.takePendingDocumentImports(), to: &queue)
        #expect(report == L10n.tr("已跳过 %@ 个重复文件", "1"))
        try #require(queue.map(\.url) == urls)
        #expect(queue[0].hasUnexportedChanges)
        #expect(queue[1].completedSegments == 3)
        #expect(queue[2].isParsing && !queue[2].isTranslated && queue[2].setup == nil)
        #expect(state.pendingDocumentImports.isEmpty)
    }

    @Test func documentWindowConsumesPendingImportsOnCreationAndWhileOpen() async throws {
        _ = NSApplication.shared
        let suite = "EchoLensTests.ImportWindow.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = ["first.md", "second.md", "third.md"].map { directory.appending(path: $0) }
        for url in files { try "# Sample".write(to: url, atomically: true, encoding: .utf8) }
        state.pendingDocumentImports = [files[0]]
        let view = NSHostingView(rootView: DocumentTranslationView().environment(state))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1110, height: 600),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        defer { window.contentView = nil }
        func checkDelivery() async throws {
            let deadline = ContinuousClock.now + .seconds(3)
            while !state.pendingDocumentImports.isEmpty, .now < deadline {
                view.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            try #require(state.pendingDocumentImports.isEmpty)
        }
        try await checkDelivery()
        state.pendingDocumentImports.append(contentsOf: files.dropFirst())
        try await checkDelivery()
        state.pendingDocumentImports.append(files[0])
        try await checkDelivery()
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
        let target = try #require(info.destination(in: view))
        let accepted = target.draggingEntered(info)
        let highlight = try await snapshot("highlight")
        target.draggingExited(info)
        let exit = try await snapshot("exit")
        info.draggingLocation = NSPoint(x: 100, y: 516)
        let rowTarget = try #require(info.destination(in: view))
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
final class FileDrag: NSObject, NSDraggingInfo {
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

    func destination(in node: NSView) -> NSView? {
        if node.registeredDraggedTypes.contains(NSPasteboard.PasteboardType("public.item")),
           node.bounds.contains(node.convert(draggingLocation, from: nil)) { return node }
        for child in node.subviews {
            if let target = destination(in: child) { return target }
        }
        return nil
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
