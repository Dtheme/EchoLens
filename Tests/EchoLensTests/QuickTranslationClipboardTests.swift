import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import EchoLens

@MainActor
struct QuickTranslationClipboardTests {
    @Test func generatedTextCarriesItsOwnImportExclusionAndInvalidCopiesPreserveClipboard() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.setString("previous", forType: .string))
        #expect(!QuickTranslationClipboard.copyGeneratedText("  \n", to: board))
        #expect(board.string(forType: .string) == "previous")
        try #require(QuickTranslationClipboard.copyGeneratedText("Report", to: board))
        #expect(!QuickTranslationClipboard.allowsAutomaticImport(types: board.types ?? []))
        guard case .text(let text) = try QuickTranslationClipboard.read(from: board) else {
            Issue.record("Manual paste must remain available")
            return
        }
        #expect(text == "Report")
        board.clearContents()
        try #require(board.setString("Report", forType: .string))
        #expect(QuickTranslationClipboard.allowsAutomaticImport(from: board))
    }

    @Test func regionAndCalculationCopiesKeepIndependentPasteboardRevisions() throws {
        let region = NSPasteboard.withUniqueName()
        let calculation = NSPasteboard.withUniqueName()
        defer { region.releaseGlobally(); calculation.releaseGlobally() }
        try #require(QuickTranslationClipboard.copyGeneratedText("image translation", to: region))
        try #require(QuickTranslationClipboard.copyGeneratedText("170", to: calculation))
        #expect(!QuickTranslationClipboard.allowsAutomaticImport(from: region))
        #expect(!QuickTranslationClipboard.allowsAutomaticImport(from: calculation))
        region.clearContents()
        #expect(QuickTranslationClipboard.allowsAutomaticImport(from: region))
        #expect(!QuickTranslationClipboard.allowsAutomaticImport(from: calculation))
    }

    @Test func calculationIsExcludedOnlyUntilTheClipboardChanges() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(QuickTranslationClipboard.copyGeneratedText("170", to: board))
        #expect(!QuickTranslationClipboard.allowsAutomaticImport(from: board))
        #expect(board.string(forType: .string) == "170")
        guard case .text(let value) = try QuickTranslationClipboard.read(from: board) else {
            Issue.record("Manual paste should still work")
            return
        }
        #expect(value == "170")
        board.clearContents()
        try #require(board.setString("170", forType: .string))
        #expect(QuickTranslationClipboard.allowsAutomaticImport(from: board))
    }

    @Test func protectedClipboardTextIsOnlyReadByExplicitImport() throws {
        let item = NSPasteboardItem()
        #expect(try QuickTranslationClipboard.read(from: item) == nil)
        item.setString("Copied sample", forType: .string)
        item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))

        #expect(!QuickTranslationClipboard.allowsAutomaticImport(types: item.types))
        guard case .text(let value) = try QuickTranslationClipboard.read(from: item) else {
            Issue.record("Explicit import should read the copied text")
            return
        }
        #expect(value == "Copied sample")
    }

    @Test func clipboardImageTakesPrecedenceAndProducesABoundedPreview() throws {
        let png = try imageData(width: 4_096, height: 128)
        let item = NSPasteboardItem()
        item.setString("Image attachment", forType: .string)
        item.setData(png, forType: .png)

        guard case .image(let image) = try QuickTranslationClipboard.read(from: item) else {
            Issue.record("The copied image should take precedence over its textual representation")
            return
        }
        #expect(image.cgImage.width == 3_072)
        #expect(image.cgImage.height == 96)

        let damaged = NSPasteboardItem()
        damaged.setData(Data([0x01, 0x02]), forType: .png)
        #expect(throws: QuickTranslationClipboard.ReadError.self) {
            try QuickTranslationClipboard.read(from: damaged)
        }
    }

    @Test func clipboardFileURLsOnlyLoadLocalImages() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        try imageData(width: 80, height: 60).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        guard case .image(let image) = try QuickTranslationClipboard.read(from: item) else {
            Issue.record("An image file copied locally should open as an image")
            return
        }
        #expect(image.cgImage.width == 80)

        let remote = NSPasteboardItem()
        remote.setString("file://server.invalid/example.png", forType: .fileURL)
        #expect(try QuickTranslationClipboard.read(from: remote) == nil)
    }

    @Test func largeImageGeneratesCompactPreviewWhilePreservingOCRIdentity() throws {
        let rawCGImage = try makeCGImage(width: 4_096, height: 3_072)
        let wrapped = QuickTranslationImage(cgImage: rawCGImage)
        #expect(wrapped.cgImage === rawCGImage)
        #expect(wrapped.previewCGImage.width == 512)
        #expect(wrapped.previewCGImage.height == 384)
        #expect(max(wrapped.previewCGImage.width, wrapped.previewCGImage.height) <= 512)

        let png = try imageData(width: 4_096, height: 3_072)
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        guard case .image(let decoded) = try QuickTranslationClipboard.read(from: item) else {
            Issue.record("Expected clipboard PNG to decode as image")
            return
        }
        #expect(decoded.cgImage.width == 3_072)
        #expect(decoded.cgImage.height == 2_304)
        #expect(max(decoded.previewCGImage.width, decoded.previewCGImage.height) <= 512)
    }

    @Test func readAsyncDecodesLargePNGAndRejectsConcealedAutomaticImport() async throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }

        let png = try imageData(width: 4_096, height: 3_072)
        let imageItem = NSPasteboardItem()
        imageItem.setData(png, forType: .png)
        try #require(pasteboard.writeObjects([imageItem]))

        guard case .image(let decoded) = try await QuickTranslationClipboard.readAsync(from: pasteboard) else {
            Issue.record("Expected async reader to decode PNG image")
            return
        }
        #expect(decoded.cgImage.width == 3_072)
        #expect(decoded.cgImage.height == 2_304)
        #expect(max(decoded.previewCGImage.width, decoded.previewCGImage.height) <= 512)

        pasteboard.clearContents()
        let concealedItem = NSPasteboardItem()
        concealedItem.setString("Sensitive password", forType: .string)
        concealedItem.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        try #require(pasteboard.writeObjects([concealedItem]))

        #expect(!QuickTranslationClipboard.allowsAutomaticImport(from: pasteboard))

        let suite = "EchoLens.QuickClipboardAsync.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.quickTranslationAutoImport = true
        let model = QuickTranslationModel(state: state)
        model.loadClipboardIfEmpty(from: pasteboard)
        #expect(!model.hasDraft)
        #expect(model.input.isEmpty)

        guard case .text(let explicitText) = try await QuickTranslationClipboard.readAsync(from: pasteboard) else {
            Issue.record("Explicit async read should still decode text when invoked directly")
            return
        }
        #expect(explicitText == "Sensitive password")
    }

    @Test func asyncReaderFallsBackAfterDamagedPreferredFormat() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let item = NSPasteboardItem()
        item.setData(Data([1, 2]), forType: .png)
        let bitmap = NSBitmapImageRep(cgImage: try makeCGImage(width: 32, height: 16))
        item.setData(try #require(bitmap.tiffRepresentation), forType: .tiff)
        try #require(board.writeObjects([item]))
        #expect(QuickTranslationClipboard.containsImage(in: board))
        guard case .image(let image) = try await QuickTranslationClipboard.readAsync(from: board) else {
            Issue.record("Valid TIFF should be used when the PNG is corrupt")
            return
        }
        #expect(image.cgImage.width == 32)
    }

    @Test func editingOrReplacingClipboardDuringImportCannotOverwriteTheDraft() async throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        try #require(board.setData(try imageData(width: 64, height: 48), forType: .png))
        let model = QuickTranslationModel(recognizeImage: { _ in
            Issue.record("Superseded image should not reach recognition")
            return ""
        })
        model.didPasteClipboard(from: board)
        #expect(model.isImportingImage)
        model.didEditFromKeyboard("new draft", isComposing: true)
        #expect(!model.isImportingImage)
        #expect(model.image == nil)
        model.didPasteClipboard(from: board)
        board.clearContents()
        board.setString("replacement", forType: .string)
        let deadline = ContinuousClock.now + .seconds(2)
        while model.isImportingImage && ContinuousClock.now < deadline { await Task.yield() }
        #expect(!model.isImportingImage)
        #expect(model.input == "new draft")
        #expect(model.image == nil)
        #expect(model.failure == nil)
    }

    private func makeCGImage(width: Int, height: Int) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(context.makeImage())
    }

    private func imageData(width: Int, height: Int) throws -> Data {
        let image = try makeCGImage(width: width, height: height)
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}
