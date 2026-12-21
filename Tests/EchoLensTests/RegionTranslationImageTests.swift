import AppKit
import Carbon
import CoreText
import Foundation
import Testing
@testable import EchoLens

@MainActor
struct RegionTranslationImageTests {
    private func example(dark: Bool = false, width: Int = 1600) throws -> CGImage {
        let ctx = try #require(CGContext(data: nil, width: width, height: width * 9 / 16, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.scaleBy(x: CGFloat(width) / 1600, y: CGFloat(width) / 1600)
        func paint(_ rgb: Int) -> CGColor {
            CGColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                    blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
        let paper = paint(dark ? 0x1C262A : 0xFCFAF6)
        let ink = paint(dark ? 0xF3F1E8 : 0x202C34)
        let accent = paint(dark ? 0x97C5B9 : 0x006655)
        ctx.setFillColor(paper)
        ctx.fill(CGRect(x: 0, y: 0, width: 1600, height: 900))
        ctx.setFillColor(accent)
        ctx.fill(CGRect(x: 96, y: 787, width: 90, height: 10))
        func draw(_ text: String, x: CGFloat = 96, y: CGFloat, size: CGFloat,
                  weight: NSFont.Weight = .regular, color: CGColor? = nil) {
            let string = NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: NSColor(cgColor: color ?? ink)!
            ])
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(string), ctx)
        }
        draw("Visitor information", y: 647, size: 92, weight: .bold)
        draw("Last entry is at 4:30 p.m.", y: 494, size: 54)
        draw("Your ticket includes access to all galleries.", y: 406, size: 54)
        ctx.setFillColor(accent)
        ctx.addPath(CGPath(roundedRect: CGRect(x: 96, y: 110, width: 370, height: 112),
                           cornerWidth: 56, cornerHeight: 56, transform: nil))
        ctx.fillPath()
        draw("Book tickets", x: 151, y: 149, size: 44, weight: .medium, color: paper)
        return try #require(ctx.makeImage())
    }

    @Test func previewAndFullResolutionPNGRetainLayout() async throws {
        for dark in [false, true] {
            let image = try example(dark: dark)
            let output = try await LayoutAwareOCR.recognize(image, source: .english, target: .chinese)
            let prepared = try await RegionTranslationImage.prepare(
                image: image, paragraphs: output.paragraphs, source: output.text, translation: translation
            )
            #expect(prepared.preview.width == 1024)
            let full = try await prepared.fullSize()
            #expect(full.width == image.width && full.height == image.height)
            let png = try await prepared.png(fullSize: full)
            let decoded = try #require(NSBitmapImageRep(data: png))
            #expect(decoded.pixelsWide == image.width && decoded.pixelsHigh == image.height)
            let before = NSBitmapImageRep(cgImage: image)
            for (x, y) in [(128, 109), (1100, 850), (120, 725)] {
                let a = try #require(decoded.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let b = try #require(before.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                #expect(abs(a.greenComponent - b.greenComponent) < 0.015)
            }
            if let dir = ProcessInfo.processInfo.environment["ECHOLENS_REGION_SNAPSHOT"] {
                let path = URL(fileURLWithPath: dir, isDirectory: true)
                try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
                let name = dark ? "dark" : "light"
                try png.write(to: path.appendingPathComponent("translated-\(name).png"))
                try before.representation(using: .png, properties: [:])?.write(to: path.appendingPathComponent("original-\(name).png"))
            }
            let reread = try await LayoutAwareOCR.recognize(full, source: .chinese, target: .english)
            let heading = try #require(reread.lines.first { $0.text.contains("参观须知") })
            let button = try #require(reread.lines.first { $0.text.contains("门票") })
            #expect(abs(heading.boundingBox.minX - 96 / 1600.0) < 0.015)
            #expect(abs(heading.boundingBox.midY - 0.75) < 0.025)
            #expect(abs(button.boundingBox.midX - 281 / 1600.0) < 0.025)
            #expect(abs(button.boundingBox.midY - 166 / 900.0) < 0.025)
            #expect(!reread.text.contains("Visitor"))
        }
    }

    @Test func cardAndClipboardRespectSmallAnd4KCrops() async throws {
        let layout = try await LayoutAwareOCR.recognize(example(), source: .english, target: .chinese)
        for width in [800, 3840] {
            let image = try example(width: width)
            let result = try await RegionTranslationImage.prepare(
                image: image, paragraphs: layout.paragraphs, source: layout.text, translation: translation
            )
            #expect(result.preview.width == min(width, 1024))
            let png = try await result.png()
            let bitmap = try #require(NSBitmapImageRep(data: png))
            #expect(bitmap.pixelsWide == width && bitmap.pixelsHigh == width * 9 / 16)
        }
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition())
    }

    private let translation = "参观须知\n\n最晚入馆时间为下午 4:30。\n持票可参观所有展厅。\n\n预订门票"

    private func capturedModel(image: CGImage, defaults: UserDefaults) async throws -> AnchoredRegionTranslationModel {
        let state = AppState(defaults: defaults)
        state.quickSourceLanguage = .english
        state.quickTargetLanguage = .chinese
        try #require(state.chooseQuickTranslationEngine(.apple))
        let source = try await LayoutAwareOCR.recognize(image, source: .english, target: .chinese)
        try state.quickPhrasebook.save(
            .init(text: source.text, source: .english, target: .chinese), translation: translation
        )
        let model = AnchoredRegionTranslationModel(state: state)
        model.beginCaptureSession(croppedImage: image, scale: 2)
        return model
    }

    @Test func rejectCrossedPricesAndMergedControls() async throws {
        let image = try example()
        typealias Line = LayoutAwareOCR.RecognizedLine
        let layout = LayoutAwareOCR.layout(from: [
            Line(text: "Choose a plan", boundingBox: CGRect(x: 0.05, y: 0.75, width: 0.9, height: 0.09)),
            Line(text: "Basic $18", boundingBox: CGRect(x: 0.1, y: 0.50, width: 0.3, height: 0.06)),
            Line(text: "Pro $80", boundingBox: CGRect(x: 0.6, y: 0.50, width: 0.24, height: 0.06))
        ], aspectRatio: 1.8)
        #expect(layout.paragraphs.map(\.text) == ["Choose a plan", "Basic $18", "Pro $80"])
        let swapped = "选择订阅方案\n基础版 $80\n专业版 $18"
        #expect(TranslationReview.warning(source: layout.text, translation: swapped) == nil)
        await #expect(throws: RegionTranslationImage.Failure.review(L10n.tr("数字差异") + " $18 → $80")) {
            try await RegionTranslationImage.prepare(
                image: image, paragraphs: layout.paragraphs, source: layout.text, translation: swapped
            )
        }
        await #expect(throws: RegionTranslationImage.Failure.alignment) {
            try await RegionTranslationImage.prepare(
                image: image, paragraphs: layout.paragraphs, source: layout.text,
                translation: "选择订阅方案，基础版 $18，专业版 $80"
            )
        }
        await #expect(throws: RegionTranslationImage.Failure.alignment) {
            try await RegionTranslationImage.prepare(
                image: image, paragraphs: layout.paragraphs, source: "Choose a plan\nPro $80\nBasic $18",
                translation: swapped
            )
        }

        let sameRow = LayoutAwareOCR.layout(from: [
            Line(text: "Save your changes to this computer", boundingBox: CGRect(x: 0.1, y: 0.68, width: 0.8, height: 0.1)),
            Line(text: "Continue", boundingBox: CGRect(x: 0.65, y: 0.30, width: 0.16, height: 0.10)),
            Line(text: "Cancel", boundingBox: CGRect(x: 0.47, y: 0.31, width: 0.12, height: 0.10))
        ], aspectRatio: 3)
        #expect(sameRow.paragraphs.suffix(2).map(\.text) == ["Cancel", "Continue"])
    }

    private func pixels(_ image: CGImage, _ region: CGRect) throws -> Data {
        let crop = try #require(image.cropping(to: region))
        return try #require(NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:]))
    }

    @Test func longerEnglishUsesBlankRowsWithoutTouchingAdjacentContent() async throws {
        let context = try #require(CGContext(
            data: nil, width: 900, height: 160, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(gray: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 160))
        let lines = ["请在入口出示您的门票。", "参观须知"]
        let blocks = lines.enumerated().map { i, text in
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                .font: NSFont.systemFont(ofSize: 27), .foregroundColor: NSColor.white
            ]))
            let y = CGFloat(108 - i * 78)
            context.textPosition = CGPoint(x: 40, y: y)
            CTLineDraw(line, context)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            return LayoutAwareOCR.RecognizedLine(text: text, boundingBox: CGRect(
                x: 40 / 900, y: (y - 7) / 160, width: width / 900, height: 34 / 160
            ))
        }
        let layout = LayoutAwareOCR.layout(from: blocks, aspectRatio: 900 / 160)
        let input = try #require(context.makeImage())
        let sentence = "Please have your admission ticket ready to show the attendant when you arrive at the main entrance."
        let full = try await RegionTranslationImage.prepare(
            image: input, paragraphs: layout.paragraphs, source: layout.text, translation: sentence + "\nVisitor information"
        )
        #expect(full.retainedCount == 0)
        let result = try await LayoutAwareOCR.recognize(full.preview, source: .english, target: .chinese)
        #expect(result.lines.count >= 3)
        #expect(result.text.contains("ticket") && result.text.contains("entrance") && result.text.contains("Visitor"))
        #expect(result.lines.allSatisfy { abs($0.boundingBox.minX * 900 - 40) < 10 })

        let partial = try await RegionTranslationImage.prepare(
            image: input, paragraphs: layout.paragraphs, source: layout.text,
            translation: sentence + "\n" + String(repeating: "Long caption ", count: 60)
        )
        #expect(partial.retainedCount == 1)
        let png = try await partial.png()
        let decoded = try #require(NSBitmapImageRep(data: png)?.cgImage)
        let lower = CGRect(x: 0, y: 92, width: 900, height: 68)
        #expect(try pixels(input, lower) == pixels(decoded, lower))

        context.setFillColor(gray: 0.85, alpha: 1)
        for y in [95, 138] { context.fill(CGRect(x: 0, y: y, width: 900, height: 2)) }
        let bordered = try #require(context.makeImage())
        await #expect(throws: RegionTranslationImage.Failure.crowded) {
            try await RegionTranslationImage.prepare(
                image: bordered, paragraphs: layout.paragraphs, source: layout.text, translation: sentence + "\n" + lines[1]
            )
        }
        // A one-pixel divider just outside the erase mask must stop horizontal expansion too.
        let edge = (blocks[0].boundingBox.maxX * 900).rounded()
        context.fill(CGRect(x: edge + 3, y: 98, width: 1, height: 39))
        let divided = try #require(context.makeImage())
        await #expect(throws: RegionTranslationImage.Failure.crowded) {
            try await RegionTranslationImage.prepare(
                image: divided, paragraphs: layout.paragraphs, source: layout.text,
                translation: "Please show your ticket at the entrance.\n" + lines[1]
            )
        }
    }

    @Test func badgeBetweenNameAndCaptionDoesNotBecomePartOfTheInstruction() {
        typealias Line = LayoutAwareOCR.RecognizedLine
        let heading = Line(text: "设置访问权限", boundingBox: CGRect(x: 0.1, y: 0.52, width: 0.55, height: 0.08))
        let name = Line(text: "NotePad", boundingBox: CGRect(x: 0.18, y: 0.146, width: 0.067, height: 0.05))
        let badge = Line(text: "Note", boundingBox: CGRect(x: 0.13, y: 0.119, width: 0.03, height: 0.044), confidence: 0.5)
        let caption = Line(text: "拖到列表中", boundingBox: CGRect(x: 0.18, y: 0.071, width: 0.157, height: 0.06))
        let output = LayoutAwareOCR.layout(from: [heading, badge, name, caption], aspectRatio: 3.74)
        #expect(output.paragraphs.map(\.text) == [heading.text, name.text, caption.text])
        #expect(output.lines.contains(badge))

        let distinct = Line(text: "Save", boundingBox: badge.boundingBox, confidence: 0.5)
        let controls = LayoutAwareOCR.layout(from: [heading, distinct, name, caption], aspectRatio: 3.74)
        #expect(controls.text.contains(distinct.text))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_LOCAL_PROBE"] == "1"))
    func applePreservesStandaloneNamesInScreenshotOrder() async throws {
        guard await AppleTranslator.status(from: .chinese, to: .english) == .installed else { return }
        let output = try await AppleTranslator().translate(
            "NotePad\n拖到列表中\nNotePad", from: .chinese, to: .english, context: [],
            options: .init(isWrittenText: true, preserveParagraphs: true)
        )
        let lines = output.split(whereSeparator: \.isNewline)
        try #require(lines.count == 3)
        #expect(lines.first == "NotePad" && lines.last == "NotePad")
        #expect(lines[1].contains(where: \.isASCII) && !lines[1].contains("拖到"))
    }

    @Test func nestedLabelsKeepIconsNamesAndSurroundingControls() async throws {
        typealias Line = LayoutAwareOCR.RecognizedLine
        for dark in [false, true] {
            let context = try #require(CGContext(
                data: nil, width: 720, height: 250, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.setFillColor(gray: dark ? 0.11 : 0.97, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 720, height: 250))
            context.setFillColor(gray: dark ? 0.18 : 0.9, alpha: 1)
            context.fill(CGRect(x: 32, y: 24, width: 656, height: 104))
            context.setFillColor(red: 0.29, green: 0.38, blue: 0.81, alpha: 1)
            let icon = CGRect(x: 62, y: 176, width: 24, height: 22)
            context.fill(icon)
            context.fill(CGRect(x: 56, y: 44, width: 66, height: 66))
            context.fill(CGRect(x: 620, y: 66, width: 28, height: 28))
            context.fill(CGRect(x: 640, y: 176, width: 22, height: 22))
            func draw(_ text: String, x: CGFloat, y: CGFloat, bold: Bool, badge: Bool = false) -> CGRect {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                    .font: NSFont.systemFont(ofSize: badge ? 16 : 22, weight: bold ? .bold : .regular),
                    .foregroundColor: dark || badge ? NSColor.white : NSColor.black
                ]))
                context.textPosition = CGPoint(x: x, y: y)
                CTLineDraw(line, context)
                return CTLineGetBoundsWithOptions(line, .useGlyphPathBounds).offsetBy(dx: x, dy: y).integral
            }
            func line(_ text: String, _ box: CGRect, confidence: Float = 1) -> Line {
                Line(text: text, boundingBox: box.applying(.init(scaleX: 1 / 720, y: 1 / 250)), confidence: confidence)
            }
            let title = "截屏翻译需要录屏权限"
            let caption = "拖到列表中以启用此功能"
            let header = draw(title, x: 103, y: 180, bold: true)
            let name = draw("NotePad", x: 150, y: 93, bold: true)
            let logo = draw("Note", x: 69, y: 71, bold: true, badge: true)
            let body = draw(caption, x: 150, y: 58, bold: false)
            var titleBox = icon.union(header)
            titleBox.size.width -= 1
            let blocks: [LayoutAwareOCR.Paragraph] = [
                .init(text: "▣" + title, lines: [line("▣" + title, titleBox, confidence: 0.3)], startsSection: true),
                .init(text: "NotePad Note" + caption, lines: [
                    line("NotePad", name), line("Note", logo), line(caption, body)
                ], startsSection: true)
            ]
            let image = try #require(context.makeImage())
            let source = blocks.map(\.text).joined(separator: "\n")
            let translation = "Screen recording permission is required for translation.\nNotePad Note Drag into the list to enable this feature."
            let result = try await RegionTranslationImage.prepare(
                image: image, paragraphs: blocks, source: source, translation: translation
            )
            #expect(result.retainedCount == 0)
            for safe in [CGRect(x: 0, y: 0, width: 96, height: 250), CGRect(x: 0, y: 124, width: 140, height: 126),
                         CGRect(x: 144, y: 129, width: 260, height: 37), CGRect(x: 620, y: 0, width: 100, height: 250)] {
                #expect(try pixels(image, safe) == pixels(result.preview, safe))
            }
            for changed in [CGRect(x: 101, y: 30, width: 240, height: 62), CGRect(x: 150, y: 170, width: 235, height: 50),
                            CGRect(x: 390, y: 30, width: 160, height: 62)] {
                #expect(try pixels(image, changed) != pixels(result.preview, changed))
            }
            let echoed = try await RegionTranslationImage.prepare(
                image: image, paragraphs: blocks, source: source, translation: "▣ " + translation
            )
            let expected = try await result.png()
            let actual = try await echoed.png()
            #expect(actual == expected)
        }
    }

    @Test func unsafeBackdropsLowConfidenceAndOverflowRemainTextOnly() async throws {
        let image = try example()
        let layout = try await LayoutAwareOCR.recognize(image, source: .english, target: .chinese)
        let header = try #require(layout.paragraphs.first)
        let line = try #require(header.lines.first)
        let uncertain = LayoutAwareOCR.layout(from: [
            .init(text: header.text, boundingBox: line.boundingBox, confidence: 0.1)
        ])
        await #expect(throws: RegionTranslationImage.Failure.alignment) {
            try await RegionTranslationImage.prepare(
                image: image, paragraphs: uncertain.paragraphs, source: uncertain.text, translation: "参观须知"
            )
        }
        let otherBlocks = Array(layout.paragraphs.dropFirst())
        let partial = try await RegionTranslationImage.prepare(
            image: image, paragraphs: uncertain.paragraphs + otherBlocks, source: layout.text, translation: translation
        )
        #expect(partial.retainedCount == 1)
        let full = try await partial.fullSize()
        let title = CGRect(x: 0, y: 125, width: image.width, height: 170)
        #expect(try pixels(image, title) == pixels(full, title))
        await #expect(throws: RegionTranslationImage.Failure.crowded) {
            try await RegionTranslationImage.prepare(
                image: image, paragraphs: [header], source: header.text, translation: String(repeating: "未能排下的长标题", count: 80)
            )
        }
        let context = try #require(CGContext(
            data: nil, width: 800, height: 450, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        for x in 0 ..< 80 {
            context.setFillColor(gray: CGFloat(x % 10) / 10, alpha: 1)
            context.fill(CGRect(x: x * 10, y: 0, width: 10, height: 450))
        }
        let texture = try #require(context.makeImage())
        await #expect(throws: RegionTranslationImage.Failure.background) {
            try await RegionTranslationImage.prepare(
                image: texture, paragraphs: [header], source: header.text, translation: "参观须知"
            )
        }
    }

    @Test func capturedImageSelectionIsExplicitAndNeverCopiesStaleResults() async throws {
        let suite = "EchoLensTests.RegionCopy.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = try await capturedModel(image: example(), defaults: defaults)
        defer { model.didDismiss() }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let revision = board.changeCount
        #expect(model.selectedRow == .text)
        model.select(.image)
        model.copySelection(to: board)
        #expect(board.changeCount == revision)
        try await waitUntil { model.translatedImage != nil || model.imageFailure != nil }
        try #require(model.translatedImage != nil)
        #expect(model.selectedRow == .image)
        #expect(model.result?.isSavedPhrase == true)
        #expect(board.changeCount == revision)
        var copied = 0
        model.copySelection(to: board) { copied += 1 }
        model.select(.text)
        model.copySelection(to: board) { copied += 1 }
        #expect(copied == 1)
        #expect(board.string(forType: .string) == translation)
        #expect(!QuickTranslationClipboard.allowsAutomaticImport(from: board))
        board.clearContents()
        board.setString(translation, forType: .string)
        #expect(QuickTranslationClipboard.allowsAutomaticImport(from: board))
        model.select(.image)
        model.copySelection(to: board) { copied += 1 }
        try await waitUntil { !model.isCopyingImage }
        #expect(copied == 2)
        let png = try #require(board.data(forType: .png))
        let bitmap = try #require(NSBitmapImageRep(data: png))
        #expect(bitmap.pixelsWide == 1600 && bitmap.pixelsHigh == 900)
        #expect(NSImage(pasteboard: board) != nil)
        #expect(!QuickTranslationClipboard.allowsAutomaticImport(from: board))
        guard case .image(let explicitPaste) = try QuickTranslationClipboard.read(from: board) else {
            Issue.record("The user can still paste the PNG explicitly")
            return
        }
        #expect(explicitPaste.cgImage.width == 1600)
        #expect(board.string(forType: .string) == nil)
        model.copySelection(to: board) { copied += 1 }
        board.clearContents()
        board.setString("External copy", forType: .string)
        try await waitUntil { !model.isCopyingImage }
        #expect(copied == 2)
        #expect(board.string(forType: .string) == "External copy")
        model.copySelection(to: board) { copied += 1 }
        let oldRequest = try #require(model.result?.request(for: model.sourceText))
        try model.phrasebook.save(oldRequest, translation: "New result")
        #expect(model.translatedImage == nil)
        model.refreshImage()
        try await waitUntil { model.imageFailure != nil }
        #expect(model.selectedRow == .text)
        model.select(.image)
        #expect(model.selectedRow == .text)
        #expect(AnchoredRegionTranslationView.Layout(model: model).imageHeight == 0)
        #expect(copied == 2)
        let warning = try #require(TranslationReview.warning(source: oldRequest.text, translation: "New result"))
        #expect(model.imageFailure == .review(warning))
        #expect(model.copyTranslation(to: board))
        #expect(board.string(forType: .string) == "New result")
        model.didEditSourceText("Original changed", isComposing: true)
        #expect(model.translatedImage == nil && model.result == nil)
        model.didDismiss()
        #expect(model.enlargedImage == nil && model.thumbnail == nil)
    }

    @Test func originalPreviewAndBothResultRowsFitCompactAndStandardCards() async throws {
        let suite = "EchoLensTests.RegionLayout.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = try await capturedModel(image: example(), defaults: defaults)
        defer { model.didDismiss() }
        try await waitUntil { model.translatedImage != nil }
        let original = try #require(model.thumbnail?.previewCGImage)
        for size in [CGSize(width: 320, height: 240), CGSize(width: 480, height: 496)] {
            model.cardLimit = size
            for expanded in [false, true] {
                if expanded != model.isSourceDrawerExpanded { model.toggleSourceDrawer() }
                let layout = AnchoredRegionTranslationView.Layout(model: model, sourceHeight: 132, measuredText: 400)
                #expect(layout.headerHeight >= 44 && layout.headerHeight <= 110)
                #expect(layout.textHeight >= 44 && layout.imageHeight >= 36)
                #expect(layout.height <= size.height)
                #expect((layout.editorHeight > 0) == expanded)
                #expect(model.thumbnail?.previewCGImage === original)
                #expect(model.displayedImage?.preview !== original)
            }
        }
    }

    @Test func inlineEditingPreservesFocusAndDoesNotReplaceTheSavedPhrase() async throws {
        _ = NSApplication.shared
        let suite = "EchoLensTests.RegionEdit.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = try await capturedModel(image: example(), defaults: defaults)
        defer { model.didDismiss() }
        try await waitUntil { model.translatedImage != nil }
        let old = try #require(model.translatedImage)
        let panel = AnchoredRegionTranslationPanel(size: NSSize(width: 480, height: 496))
        let card = AnchoredRegionTranslationView(model: model, onClose: {}, onRecapture: {}, onConfirmCopyAndClose: {})
        let host = OverlayHostingView(rootView: card)
        host.sizingOptions = []
        panel.contentView = host
        defer { panel.contentView = nil }
        host.layoutSubtreeIfNeeded()
        func textView(_ view: NSView, id: String) -> NSTextView? {
            if let editor = view as? NSTextView, editor.accessibilityIdentifier() == id {
                return editor
            }
            return view.subviews.lazy.compactMap { textView($0, id: id) }.first
        }
        let editor = try #require(textView(host, id: "region-translation-output"))
        #expect(editor.acceptsFirstMouse(for: nil))
        try #require(editor.isEditable && panel.makeFirstResponder(editor))
        let blankLine = NSRange(location: 5, length: 0)
        editor.setSelectedRange(blankLine)
        editor.insertText("补充", replacementRange: blankLine)
        #expect(model.isEditingTranslation)
        let paragraphStyle = try #require(editor.textStorage?.attribute(
            .paragraphStyle, at: blankLine.location, effectiveRange: nil) as? NSParagraphStyle)
        #expect(paragraphStyle.maximumLineHeight == 0)
        editor.breakUndoCoalescing()
        try #require(editor.undoManager?.canUndo == true)
        editor.undoManager?.undo()
        try await waitUntil { !model.isEditingTranslation && editor.string == translation }
        #expect(model.translatedImage?.preview === old.preview)
        editor.setSelectedRange(NSRange(location: 0, length: 4))
        #expect(!model.isEditingTranslation)
        #expect(editor.string == translation)

        let up = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber,
            context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: UInt16(kVK_UpArrow)
        ))
        panel.onSelect = model.select
        let originalRange = editor.selectedRange()
        editor.setMarkedText("can", selectedRange: NSRange(location: 3, length: 0), replacementRange: originalRange)
        #expect(editor.hasMarkedText())
        #expect(!panel.handleShortcut(up))
        editor.insertText("入馆须知", replacementRange: editor.markedRange())
        try await waitUntil { model.translationDraft?.hasPrefix("入馆须知") == true }
        host.layoutSubtreeIfNeeded()
        #expect(panel.firstResponder === editor)
        #expect(!panel.handleShortcut(up))
        #expect(model.result?.text == translation)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        #expect(!model.copyTranslation(to: board))

        model.translationDraft = nil
        host.layoutSubtreeIfNeeded()
        try await waitUntil { editor.string == translation }
        #expect(model.translatedImage?.preview === old.preview)
        editor.insertText("购票须知", replacementRange: originalRange)
        try await waitUntil { model.translationDraft?.hasPrefix("购票须知") == true }
        model.finishTranslationEdit()
        #expect(model.translatedImage == nil)
        #expect(model.copyTranslation(to: board))
        #expect(board.string(forType: .string)?.hasPrefix("购票须知") == true)
        try await waitUntil { model.translatedImage != nil }
        #expect(model.translatedImage?.preview !== old.preview)
        #expect(model.phrasebook.entries.first?.translation == translation)

        model.toggleSourceDrawer()
        host.layoutSubtreeIfNeeded()
        let source = try #require(textView(host, id: "region-ocr-source-editor"))
        #expect(source.acceptsFirstMouse(for: nil))
        try #require(source.isEditable && panel.makeFirstResponder(source))
        #expect(!panel.handleShortcut(up))
        source.insertText("Museum", replacementRange: NSRange(location: 0, length: 7))
        #expect(model.sourceText.hasPrefix("Museum"))
        #expect(model.result == nil && model.translatedImage == nil)
    }

    @Test func recaptureInvalidatesPendingZoomAndCopyAndRestoresTextSelection() async throws {
        let suite = "EchoLensTests.RegionRecapture.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let image = try example()
        let model = try await capturedModel(image: image, defaults: defaults)
        try await waitUntil { model.translatedImage != nil }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        model.select(.image)
        model.previewSize = CGSize(width: 960, height: 640)
        model.updateZoom()
        model.copySelection(to: board)
        #expect(model.isCopyingImage)
        model.beginCaptureSession(croppedImage: image, scale: 1)
        #expect(model.previewSize == nil)
        #expect(model.selectedRow == .text && !model.isCopyingImage)
        #expect(model.translatedImage == nil && model.enlargedImage == nil)
        try await waitUntil { model.result != nil }
        #expect(model.copyTranslation(to: board))
        model.didDismiss()
        try await Task.sleep(for: .milliseconds(60))
        #expect(board.string(forType: .string) == translation)
        #expect(board.data(forType: .png) == nil)
        #expect(model.enlargedImage == nil && model.translatedImage == nil && model.imageFailure == nil)
    }

    @Test func keyboardSelectionAndEditing() throws {
        _ = NSApplication.shared
        let panel = AnchoredRegionTranslationPanel(size: NSSize(width: 480, height: 240))
        var row: AnchoredRegionTranslationModel.Row = .text
        var copied: [AnchoredRegionTranslationModel.Row] = []
        panel.onSelect = { row = $0 }
        panel.onConfirm = { copied.append(row) }
        panel.onCopySelection = { copied.append(row) }
        panel.onCopyTranslation = { copied.append(.text) }
        func key(_ code: Int, _ modifiers: NSEvent.ModifierFlags = [], repeating: Bool = false) throws -> Bool {
            let event = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: repeating, keyCode: UInt16(code)
            ))
            return panel.handleShortcut(event)
        }
        #expect(try key(kVK_Return))
        #expect(try key(kVK_UpArrow, [.numericPad, .function]))
        #expect(try key(kVK_UpArrow))
        #expect(try key(kVK_ANSI_C, .command))
        #expect(try key(kVK_ANSI_C, [.command, .shift]))
        #expect(try key(kVK_ANSI_KeypadEnter))
        #expect(try key(kVK_Return, repeating: true))
        #expect(try key(kVK_DownArrow))
        #expect(try key(kVK_Return))
        #expect(copied == [.text, .image, .text, .image, .text])

        var actions: [String] = []
        panel.onToggleSourceDrawer = { actions.append("edit") }
        panel.onTogglePreview = { actions.append("preview") }
        panel.onEscape = { actions.append("escape") }
        #expect(try key(kVK_ANSI_E, .command))
        #expect(try key(kVK_Space))
        #expect(try key(kVK_Escape))
        #expect(actions == ["edit", "preview", "escape"])

        let editor = NSTextView(frame: panel.contentView!.bounds)
        panel.contentView = editor
        try #require(panel.makeFirstResponder(editor))
        #expect(try !key(kVK_UpArrow))
        #expect(try !key(kVK_DownArrow))
        #expect(try !key(kVK_ANSI_C, .command))
        #expect(try !key(kVK_Return))
        #expect(try !key(kVK_Space))
        editor.string = "selected text"
        editor.isEditable = false
        editor.setSelectedRange(NSRange(location: 0, length: 8))
        #expect(try !key(kVK_ANSI_C, .command))
        #expect(try key(kVK_UpArrow))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_REGION_SNAPSHOT"] != nil))
    func rendersCards() async throws {
        _ = NSApplication.shared
        let dir = try #require(ProcessInfo.processInfo.environment["ECHOLENS_REGION_SNAPSHOT"])
        let folder = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let suite = "EchoLensTests.RegionImages.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for dark in [false, true] {
            let model = try await capturedModel(image: example(dark: dark), defaults: defaults)
            defer { model.didDismiss() }
            try await waitUntil { model.translatedImage != nil || model.imageFailure != nil }
            try #require(model.translatedImage != nil)
            func snapshot(_ label: String) async throws {
                let view = AnchoredRegionTranslationView(
                    model: model, onClose: {}, onRecapture: {}, onConfirmCopyAndClose: {}
                )
                let filename = "\(label)-\(dark ? "dark" : "light").png"
                try await MenuBarPanelSnapshotTests().renderSnapshot(
                    view, width: model.previewSize?.width ?? model.cardLimit.width,
                    appearanceName: dark ? .darkAqua : .aqua, to: folder.appendingPathComponent(filename)
                )
            }
            try await snapshot("text")
            model.select(.image)
            try await snapshot("image")
            model.comparingOriginal = true
            try await snapshot("comparison")
            model.comparingOriginal = false
            model.toggleSourceDrawer()
            try await snapshot("editor")
            model.toggleSourceDrawer()
            model.editTranslation(translation.replacingOccurrences(of: "参观", with: "入馆"), composing: false)
            try await snapshot("inline")
            model.translationDraft = nil
            model.previewSize = CGSize(width: 960, height: 640)
            model.updateZoom()
            try await waitUntil { model.enlargedImage != nil }
            try await snapshot("viewer")
            model.previewSize = nil
            model.updateZoom()
            model.editTranslation("参观须知，最晚入馆时间为下午 4:30，持票可参观所有展厅。", composing: false)
            model.finishTranslationEdit()
            try await waitUntil { model.imageFailure == .alignment }
            try await snapshot("unavailable")
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_REGION_BENCHMARK"] == "1"))
    func installedPairLatency() async throws {
        guard await AppleTranslator.status(from: .english, to: .chinese) == .installed else { return }
        let suite = "EchoLensTests.RegionBenchmark.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.quickSourceLanguage = .english
        state.quickTargetLanguage = .chinese
        try #require(state.chooseQuickTranslationEngine(.apple))
        let model = AnchoredRegionTranslationModel(state: state)
        let image = try example()
        _ = try await LayoutAwareOCR.recognize(image, source: .english, target: .chinese)
        var times: [Double] = [], previews: [Double] = [], pngs: [Double] = []
        func elapsed(_ start: ContinuousClock.Instant) -> Double {
            let time = start.duration(to: .now).components
            return Double(time.seconds) * 1000 + Double(time.attoseconds) / 1e15
        }
        func report(_ step: String, _ values: [Double]) {
            let sorted = values.sorted()
            print("Region \(step) (ms, n=\(sorted.count)) P50", sorted[sorted.count / 2 - 1],
                  "P95", sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1])
        }
        for i in 0 ... 40 {
            let start = ContinuousClock.now
            model.beginCaptureSession(croppedImage: image, scale: 2)
            while model.isRecognizingOCR || model.isTranslating, ContinuousClock.now < start + .seconds(10) {
                try await Task.sleep(for: .milliseconds(1))
            }
            let ms = elapsed(start)
            let result = try #require(model.result)
            if i == 0 {
                print("Region text cold", ms, result.text.debugDescription)
            } else {
                times.append(ms)
            }
            model.didDismiss()
        }
        report("text", times)
        for _ in 1 ... 20 {
            model.beginCaptureSession(croppedImage: image, scale: 2)
            try await waitUntil { model.result != nil }
            let start = ContinuousClock.now
            try await waitUntil { model.translatedImage != nil || model.imageFailure != nil }
            let rendered = try #require(model.translatedImage)
            previews.append(elapsed(start))
            let encode = ContinuousClock.now
            _ = try await rendered.png()
            pngs.append(elapsed(encode))
            model.didDismiss()
        }
        report("text to preview", previews)
        report("full PNG", pngs)

        let source = "Buy tickets\n\n$18\n\n$80\n\nBuy tickets"
        let request = try QuickTextTranslation.request(source, from: .english, to: .chinese)
        let repeated = try await QuickTextTranslation.translate(
            request, state: state, engine: .apple, useSavedPhrases: false, preserveParagraphs: true
        )
        let lines = repeated.text.split(whereSeparator: \.isNewline)
        try #require(lines.count == 4)
        #expect(lines.first == lines.last && lines[1].contains("18") && lines[2].contains("80"))
    }
}
