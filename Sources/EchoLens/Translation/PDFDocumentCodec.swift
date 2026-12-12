import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Vision

// MARK: - Errors & Models

enum PDFDocumentError: LocalizedError, Equatable, Sendable {
    case fileTooLarge(maxMB: Int)
    case tooManyPages(maxPages: Int)
    case unreadablePDF
    case encryptedPDF
    case renderingFailed

    var errorDescription: String? {
        switch self {
        case .fileTooLarge(let maxMB):
            return "PDF 文件过大，单个文件最大支持 \(maxMB) MB。"
        case .tooManyPages(let maxPages):
            return "PDF 页数超出上限，最多支持 \(maxPages) 页。"
        case .unreadablePDF:
            return "无法打开或解析该 PDF 文件。"
        case .encryptedPDF:
            return "该 PDF 已加密锁定，请先解除密码保护后再翻译。"
        case .renderingFailed:
            return "生成排版 PDF 文件失败。"
        }
    }
}

struct ExtractedPDFBlock: Equatable, Sendable {
    let pageNumber: Int
    let paragraphInPage: Int
    let text: String
    let kind: TranslationSegmentKind
    let usedOCR: Bool
}

struct ExtractedPDFPageSummary: Equatable, Sendable {
    let pageNumber: Int
    let usedOCR: Bool
    let blockCount: Int
}

struct ExtractedPDFDocument: Equatable, Sendable {
    let pageCount: Int
    let ocrPageCount: Int
    let pages: [ExtractedPDFPageSummary]
    let blocks: [ExtractedPDFBlock]
}

// MARK: - PDF Extractor (Digital Layout + Vision OCR) & Editorial CoreText Renderer

enum PDFDocumentCodec {
    static let maxFileBytes = 30 * 1_024 * 1_024
    static let maxPageCount = 200
    private static let minimumDigitalMeaningfulChars = 16
    private static let ocrRasterScale: CGFloat = 2.4
    private static let maxRasterPixelDimension = 3_600

    // MARK: - Dual-Mode PDF Extraction

    static func extract(from data: Data) async throws -> ExtractedPDFDocument {
        guard data.count <= maxFileBytes else {
            throw PDFDocumentError.fileTooLarge(maxMB: maxFileBytes / (1_024 * 1_024))
        }
        guard let pdf = PDFDocument(data: data) else {
            throw PDFDocumentError.unreadablePDF
        }
        if pdf.isLocked {
            throw PDFDocumentError.encryptedPDF
        }

        let totalPages = pdf.pageCount
        guard totalPages <= maxPageCount else {
            throw PDFDocumentError.tooManyPages(maxPages: maxPageCount)
        }
        guard totalPages > 0 else {
            return ExtractedPDFDocument(pageCount: 0, ocrPageCount: 0, pages: [], blocks: [])
        }

        struct RawPageExtraction {
            let pageNumber: Int
            let bounds: CGRect
            let lines: [PositionedLine]
            let usedOCR: Bool
        }

        var rawPages: [RawPageExtraction] = []
        rawPages.reserveCapacity(totalPages)
        var ocrCount = 0

        for pageIndex in 0..<totalPages {
            try Task.checkCancellation()
            guard let page = pdf.page(at: pageIndex) else { continue }
            let bounds = effectivePageBounds(for: page)
            let digitalLines = extractDigitalLines(from: page, pageBounds: bounds)
            let meaningfulChars = countMeaningfulCharacters(in: digitalLines.map(\.text))

            if meaningfulChars >= minimumDigitalMeaningfulChars {
                rawPages.append(
                    RawPageExtraction(
                        pageNumber: pageIndex + 1,
                        bounds: bounds,
                        lines: digitalLines,
                        usedOCR: false
                    )
                )
            } else {
                try Task.checkCancellation()
                let ocrLines = try await performVisionOCROnPage(page, pageBounds: bounds)
                if !ocrLines.isEmpty || meaningfulChars == 0 {
                    ocrCount += 1
                    rawPages.append(
                        RawPageExtraction(
                            pageNumber: pageIndex + 1,
                            bounds: bounds,
                            lines: ocrLines,
                            usedOCR: true
                        )
                    )
                } else {
                    rawPages.append(
                        RawPageExtraction(
                            pageNumber: pageIndex + 1,
                            bounds: bounds,
                            lines: digitalLines,
                            usedOCR: false
                        )
                    )
                }
            }
        }

        // Detect cross-page repetitive running headers/footers across >= 3 pages
        let repetitiveMarginSignatures = detectRepetitiveRunningMargins(
            pages: rawPages.map { ($0.bounds, $0.lines) }
        )

        var allBlocks: [ExtractedPDFBlock] = []
        var pageSummaries: [ExtractedPDFPageSummary] = []
        pageSummaries.reserveCapacity(rawPages.count)

        for rawPage in rawPages {
            try Task.checkCancellation()
            let filteredLines = filterHeadersAndFooters(
                lines: rawPage.lines,
                pageBounds: rawPage.bounds,
                repetitiveSignatures: repetitiveMarginSignatures
            )
            let logicalParagraphs = reconstructPageParagraphs(
                lines: filteredLines,
                pageBounds: rawPage.bounds
            )

            var pageBlockCount = 0
            for (idx, para) in logicalParagraphs.enumerated() {
                let cleaned = para.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { continue }
                pageBlockCount += 1
                allBlocks.append(
                    ExtractedPDFBlock(
                        pageNumber: rawPage.pageNumber,
                        paragraphInPage: idx + 1,
                        text: cleaned,
                        kind: para.kind,
                        usedOCR: rawPage.usedOCR
                    )
                )
            }

            pageSummaries.append(
                ExtractedPDFPageSummary(
                    pageNumber: rawPage.pageNumber,
                    usedOCR: rawPage.usedOCR,
                    blockCount: pageBlockCount
                )
            )
        }

        return ExtractedPDFDocument(
            pageCount: totalPages,
            ocrPageCount: ocrCount,
            pages: pageSummaries,
            blocks: allBlocks
        )
    }

    // MARK: - Editorial Multi-Page CoreText PDF Typesetter

    static func renderPDF(
        blocks: [TranslationDocumentBlock],
        layout: DocumentOutputLayout,
        title: String? = nil
    ) throws -> Data {
        let pageWidth: CGFloat = 595.28   // A4 width (pt)
        let pageHeight: CGFloat = 841.89  // A4 height (pt)
        let margin: CGFloat = 54.0
        let bottomMargin: CGFloat = 58.0
        let contentTop = pageHeight - margin
        let contentBottom = bottomMargin
        let maxContentHeight = contentTop - contentBottom

        let primaryX = margin
        let primaryWidth = pageWidth - margin * 2
        let secondaryIndent: CGFloat = 11.0
        let secondaryX = margin + secondaryIndent
        let secondaryWidth = primaryWidth - secondaryIndent

        struct RenderItem {
            let attributed: NSAttributedString
            let isHeading: Bool
            let isSecondary: Bool
            let spacingAfter: CGFloat
        }

        var items: [RenderItem] = []
        items.reserveCapacity(blocks.count * (layout == .translationOnly ? 1 : 2) + 1)

        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            items.append(
                RenderItem(
                    attributed: styledAttributedString(text: title, isHeading: true, isSecondary: false),
                    isHeading: true,
                    isSecondary: false,
                    spacingAfter: 14
                )
            )
        }

        for block in blocks {
            try Task.checkCancellation()
            let source = block.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            let translatedRaw = block.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            let translated = translatedRaw.isEmpty ? source : translatedRaw
            guard !source.isEmpty || !translated.isEmpty else { continue }

            switch layout {
            case .translationOnly:
                items.append(
                    RenderItem(
                        attributed: styledAttributedString(
                            text: translated,
                            isHeading: block.isHeading,
                            isSecondary: false
                        ),
                        isHeading: block.isHeading,
                        isSecondary: false,
                        spacingAfter: block.isHeading ? 8 : 11
                    )
                )

            case .bilingualTranslationFirst:
                let hasDistinctSecondary = !source.isEmpty && source != translated
                items.append(
                    RenderItem(
                        attributed: styledAttributedString(
                            text: translated,
                            isHeading: block.isHeading,
                            isSecondary: false
                        ),
                        isHeading: block.isHeading,
                        isSecondary: false,
                        spacingAfter: hasDistinctSecondary ? 4 : 11
                    )
                )
                if hasDistinctSecondary {
                    items.append(
                        RenderItem(
                            attributed: styledAttributedString(
                                text: source,
                                isHeading: false,
                                isSecondary: true
                            ),
                            isHeading: false,
                            isSecondary: true,
                            spacingAfter: 12
                        )
                    )
                }

            case .bilingualOriginalFirst:
                let hasDistinctSecondary = !translated.isEmpty && source != translated
                items.append(
                    RenderItem(
                        attributed: styledAttributedString(
                            text: source,
                            isHeading: block.isHeading,
                            isSecondary: false
                        ),
                        isHeading: block.isHeading,
                        isSecondary: false,
                        spacingAfter: hasDistinctSecondary ? 4 : 11
                    )
                )
                if hasDistinctSecondary {
                    items.append(
                        RenderItem(
                            attributed: styledAttributedString(
                                text: translated,
                                isHeading: false,
                                isSecondary: true
                            ),
                            isHeading: false,
                            isSecondary: true,
                            spacingAfter: 12
                        )
                    )
                }
            }
        }

        // Pass 1: Paginate frames with CoreText CTFramesetter so total page count N is known
        struct PlacedFrame {
            let ctFrame: CTFrame
            let rect: CGRect
            let isSecondary: Bool
        }

        var pages: [[PlacedFrame]] = []
        var currentPage: [PlacedFrame] = []
        var cursorY = contentTop

        func flushPage() {
            if !currentPage.isEmpty {
                pages.append(currentPage)
                currentPage.removeAll(keepingCapacity: true)
            }
            cursorY = contentTop
        }

        for item in items {
            try Task.checkCancellation()
            let totalUTF16 = item.attributed.length
            guard totalUTF16 > 0 else { continue }

            // Prevent orphan headings near the bottom margin
            if item.isHeading && !currentPage.isEmpty && (cursorY - contentBottom) < 68 {
                flushPage()
            }

            let framesetter = CTFramesetterCreateWithAttributedString(item.attributed as CFAttributedString)
            let frameX = item.isSecondary ? secondaryX : primaryX
            let frameWidth = item.isSecondary ? secondaryWidth : primaryWidth

            var offset = 0
            while offset < totalUTF16 {
                try Task.checkCancellation()
                var availableHeight = cursorY - contentBottom
                if availableHeight < 24 && !currentPage.isEmpty {
                    flushPage()
                    availableHeight = maxContentHeight
                }

                let remainingRange = CFRange(location: offset, length: totalUTF16 - offset)
                var fitRange = CFRange(location: 0, length: 0)
                let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
                    framesetter,
                    remainingRange,
                    nil,
                    CGSize(width: frameWidth, height: availableHeight),
                    &fitRange
                )

                if fitRange.length == 0 {
                    if !currentPage.isEmpty {
                        flushPage()
                        continue
                    }
                    // Single oversized glyph fallback on an empty page to guarantee progress
                    fitRange = CFRange(location: offset, length: min(1, totalUTF16 - offset))
                }

                let frameHeight = min(availableHeight, max(18, ceil(suggested.height) + 2))
                let rect = CGRect(
                    x: frameX,
                    y: cursorY - frameHeight,
                    width: frameWidth,
                    height: frameHeight
                )
                let path = CGPath(rect: rect, transform: nil)
                let frame = CTFramesetterCreateFrame(
                    framesetter,
                    CFRange(location: offset, length: fitRange.length),
                    path,
                    nil
                )
                let visible = CTFrameGetVisibleStringRange(frame)
                let consumed = visible.length > 0 ? visible.length : fitRange.length

                currentPage.append(
                    PlacedFrame(
                        ctFrame: frame,
                        rect: rect,
                        isSecondary: item.isSecondary
                    )
                )

                offset += consumed
                cursorY -= frameHeight

                if offset < totalUTF16 {
                    flushPage()
                } else {
                    cursorY -= item.spacingAfter
                }
            }
        }

        if !currentPage.isEmpty || pages.isEmpty {
            pages.append(currentPage)
        }

        // Pass 2: Draw pages into in-memory PDF Data
        let pdfData = NSMutableData()
        guard let consumer = CGDataConsumer(data: pdfData as CFMutableData) else {
            throw PDFDocumentError.renderingFailed
        }
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)
        guard let ctx = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            throw PDFDocumentError.renderingFailed
        }

        let totalPageCount = pages.count
        let accentBarColor = CGColor(
            srgbRed: 0x5D / 255.0,
            green: 0x65 / 255.0,
            blue: 0x71 / 255.0,
            alpha: 0.45
        )
        let paperWhite = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)

        for (pageIdx, placedFrames) in pages.enumerated() {
            if Task.isCancelled {
                ctx.closePDF()
                throw CancellationError()
            }
            ctx.beginPDFPage(nil)
            ctx.setFillColor(paperWhite)
            ctx.fill(mediaBox)

            for placed in placedFrames {
                if placed.isSecondary {
                    ctx.setFillColor(accentBarColor)
                    let barRect = CGRect(
                        x: margin + 0.5,
                        y: placed.rect.minY + 3,
                        width: 2.0,
                        height: max(6, placed.rect.height - 6)
                    )
                    ctx.fill(barRect)
                }
                ctx.textMatrix = .identity
                CTFrameDraw(placed.ctFrame, ctx)
            }

            // Bottom monospaced page number ("1 / N")
            let footerString = "\(pageIdx + 1) / \(totalPageCount)"
            let footerAttr = NSAttributedString(
                string: footerString,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
                    .foregroundColor: NSColor(
                        srgbRed: 0x6E / 255.0,
                        green: 0x77 / 255.0,
                        blue: 0x81 / 255.0,
                        alpha: 1
                    )
                ]
            )
            let footerLine = CTLineCreateWithAttributedString(footerAttr as CFAttributedString)
            let footerWidth = CGFloat(CTLineGetTypographicBounds(footerLine, nil, nil, nil))
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: (pageWidth - footerWidth) / 2.0, y: 26.0)
            CTLineDraw(footerLine, ctx)

            ctx.endPDFPage()
        }

        ctx.closePDF()
        return pdfData as Data
    }

    // MARK: - Internal Geometry & OCR Helpers

    private struct PositionedLine: Equatable {
        var text: String
        var bounds: CGRect
        var isTitleHint: Bool = false

        var minX: CGFloat { bounds.minX }
        var maxX: CGFloat { bounds.maxX }
        var minY: CGFloat { bounds.minY }
        var maxY: CGFloat { bounds.maxY }
        var midY: CGFloat { bounds.midY }
        var width: CGFloat { bounds.width }
        var height: CGFloat { max(1, bounds.height) }
    }

    private struct LogicalParagraph {
        let text: String
        let kind: TranslationSegmentKind
    }

    private static func effectivePageBounds(for page: PDFPage) -> CGRect {
        let crop = page.bounds(for: .cropBox)
        if crop.width > 10 && crop.height > 10 {
            return crop
        }
        let media = page.bounds(for: .mediaBox)
        if media.width > 10 && media.height > 10 {
            return media
        }
        return CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
    }

    private static func extractDigitalLines(from page: PDFPage, pageBounds: CGRect) -> [PositionedLine] {
        let rawPageString = page.string ?? ""
        let pageStringCharCount = countMeaningfulCharacters(in: [rawPageString])

        // Primary: character-geometry extractor that splits wide column gutters (> 4.5% page width)
        // even when two columns share identical Y baselines on academic PDFs.
        if pageStringCharCount >= minimumDigitalMeaningfulChars, page.numberOfCharacters > 0 {
            let charLines = extractCharacterBoundLines(
                from: page,
                rawString: rawPageString,
                pageBounds: pageBounds
            )
            if countMeaningfulCharacters(in: charLines.map(\.text)) >= minimumDigitalMeaningfulChars {
                return mergeSameBaselineAdjacentFragments(charLines, pageWidth: pageBounds.width)
            }
        }

        // Secondary fallback: PDFSelection.selectionsByLine()
        var extracted: [PositionedLine] = []
        if let fullSelection = page.selection(for: pageBounds.insetBy(dx: -4, dy: -4)) {
            for lineSelection in fullSelection.selectionsByLine() {
                guard let raw = lineSelection.string else { continue }
                let cleaned = normalizeInlineWhitespace(raw)
                guard !cleaned.isEmpty else { continue }
                let lineBounds = lineSelection.bounds(for: page)
                extracted.append(PositionedLine(text: cleaned, bounds: lineBounds))
            }
        }

        if countMeaningfulCharacters(in: extracted.map(\.text)) < minimumDigitalMeaningfulChars,
           pageStringCharCount >= minimumDigitalMeaningfulChars {
            extracted = extractSyntheticLinesFallback(rawString: rawPageString, pageBounds: pageBounds)
        }

        return mergeSameBaselineAdjacentFragments(extracted, pageWidth: pageBounds.width)
    }

    private static func extractCharacterBoundLines(
        from page: PDFPage,
        rawString: String,
        pageBounds: CGRect
    ) -> [PositionedLine] {
        let nsString = rawString as NSString
        let length = min(nsString.length, page.numberOfCharacters)
        guard length > 0 else { return [] }

        let columnGutterSplitThreshold = max(24.0, pageBounds.width * 0.045)
        var lines: [PositionedLine] = []
        var currentChars = ""
        var currentBounds: CGRect?
        var lastVisibleGlyphBounds: CGRect?

        func flushLine() {
            let cleaned = normalizeInlineWhitespace(currentChars)
            if !cleaned.isEmpty, let rect = currentBounds, rect.width > 0, rect.height > 0 {
                lines.append(PositionedLine(text: cleaned, bounds: rect))
            }
            currentChars.removeAll(keepingCapacity: true)
            currentBounds = nil
            lastVisibleGlyphBounds = nil
        }

        for idx in 0..<length {
            let unicharVal = nsString.character(at: idx)
            if unicharVal == 0x0A || unicharVal == 0x0D {
                flushLine()
                continue
            }

            let isSpace = unicharVal == 0x20 || unicharVal == 0x09 || unicharVal == 0x00A0
            // `page.characterBounds(at:)` indexes glyphs without the synthetic line breaks in `page.string`,
            // so it drifts by one character per line. A one-character selection shares `page.string`'s index
            // space, which keeps every glyph's geometry paired with the right character.
            let charBounds = isSpace
                ? .zero
                : page.selection(for: NSRange(location: idx, length: 1))?.bounds(for: page) ?? .zero
            let hasValidBounds = charBounds.width > 0.1 && charBounds.height > 0.1
                && charBounds.minX.isFinite && charBounds.minY.isFinite

            if !isSpace && hasValidBounds, let prevGlyph = lastVisibleGlyphBounds {
                let baselineJump = abs(charBounds.midY - prevGlyph.midY) > max(5.5, prevGlyph.height * 0.65)
                let carriageReturn = charBounds.maxX < prevGlyph.minX - 4.0
                let columnGutterJump = (charBounds.minX - prevGlyph.maxX) > columnGutterSplitThreshold
                if baselineJump || carriageReturn || columnGutterJump {
                    flushLine()
                }
            }

            currentChars += nsString.substring(with: NSRange(location: idx, length: 1))
            if !isSpace && hasValidBounds {
                currentBounds = currentBounds.map { $0.union(charBounds) } ?? charBounds
                lastVisibleGlyphBounds = charBounds
            }
        }
        flushLine()
        return lines
    }

    private static func extractSyntheticLinesFallback(
        rawString: String,
        pageBounds: CGRect
    ) -> [PositionedLine] {
        let rawLines = rawString
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var y = pageBounds.maxY - 54
        return rawLines.compactMap { line in
            let trimmed = normalizeInlineWhitespace(line)
            guard !trimmed.isEmpty else {
                y -= 18
                return nil
            }
            defer { y -= 16 }
            return PositionedLine(
                text: trimmed,
                bounds: CGRect(x: pageBounds.minX + 54, y: y, width: pageBounds.width - 108, height: 12)
            )
        }
    }

    private static func performVisionOCROnPage(_ page: PDFPage, pageBounds: CGRect) async throws -> [PositionedLine] {
        guard let cgImage = rasterizePageForOCR(page, pageBounds: pageBounds) else {
            return []
        }

        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        let observations = try await request.perform(on: cgImage)
        try Task.checkCancellation()

        var lines: [PositionedLine] = []
        lines.reserveCapacity(observations.count)

        for obs in observations where obs.confidence >= 0.15 {
            let candidate = obs.topCandidates(1).first?.string ?? obs.transcript
            let cleaned = normalizeInlineWhitespace(candidate)
            guard !cleaned.isEmpty else { continue }

            let rectInSize = obs.boundingBox.toImageCoordinates(pageBounds.size, origin: .lowerLeft)
            let pageRect = rectInSize.offsetBy(dx: pageBounds.minX, dy: pageBounds.minY)
            lines.append(
                PositionedLine(
                    text: cleaned,
                    bounds: pageRect,
                    isTitleHint: obs.isTitle
                )
            )
        }

        return mergeSameBaselineAdjacentFragments(lines, pageWidth: pageBounds.width)
    }

    private static func rasterizePageForOCR(_ page: PDFPage, pageBounds: CGRect) -> CGImage? {
        let maxDim = max(pageBounds.width, pageBounds.height)
        guard maxDim > 0 else { return nil }
        let clampedScale = min(ocrRasterScale, CGFloat(maxRasterPixelDimension) / maxDim)
        let pixelWidth = max(1, Int((pageBounds.width * clampedScale).rounded(.up)))
        let pixelHeight = max(1, Int((pageBounds.height * clampedScale).rounded(.up)))

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                  data: nil,
                  width: pixelWidth,
                  height: pixelHeight,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }

        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))

        ctx.saveGState()
        ctx.scaleBy(
            x: CGFloat(pixelWidth) / pageBounds.width,
            y: CGFloat(pixelHeight) / pageBounds.height
        )
        ctx.translateBy(x: -pageBounds.minX, y: -pageBounds.minY)
        page.draw(with: .cropBox, to: ctx)
        ctx.restoreGState()

        return ctx.makeImage()
    }

    private static func mergeSameBaselineAdjacentFragments(
        _ lines: [PositionedLine],
        pageWidth: CGFloat
    ) -> [PositionedLine] {
        guard lines.count > 1 else { return lines }
        let sorted = lines.sorted { lhs, rhs in
            if abs(lhs.midY - rhs.midY) > min(lhs.height, rhs.height) * 0.45 {
                return lhs.midY > rhs.midY
            }
            return lhs.minX < rhs.minX
        }

        let maxHorizontalJoinGap = max(14, pageWidth * 0.024)
        var merged: [PositionedLine] = []
        merged.reserveCapacity(sorted.count)

        for line in sorted {
            if var last = merged.last,
               abs(last.midY - line.midY) <= min(last.height, line.height) * 0.45,
               line.minX >= last.minX,
               (line.minX - last.maxX) <= maxHorizontalJoinGap {
                let separator = needsSpaceBetween(last.text, and: line.text) ? " " : ""
                last.text += separator + line.text
                last.bounds = last.bounds.union(line.bounds)
                last.isTitleHint = last.isTitleHint || line.isTitleHint
                merged[merged.count - 1] = last
            } else {
                merged.append(line)
            }
        }
        return merged
    }

    // MARK: - Header / Footer & Page Number Filtering

    private static func detectRepetitiveRunningMargins(
        pages: [(bounds: CGRect, lines: [PositionedLine])]
    ) -> Set<String> {
        guard pages.count >= 3 else { return [] }
        let threshold = max(3, Int(ceil(Double(pages.count) * 0.6)))
        var counts: [String: Int] = [:]

        for (bounds, lines) in pages {
            var seenOnPage: Set<String> = []
            for line in lines where isInMarginBand(line, pageBounds: bounds) && line.text.count <= 80 {
                let sig = runningMarginSignature(line.text)
                if !sig.isEmpty && seenOnPage.insert(sig).inserted {
                    counts[sig, default: 0] += 1
                }
            }
        }
        return Set(counts.compactMap { $0.value >= threshold ? $0.key : nil })
    }

    private static func filterHeadersAndFooters(
        lines: [PositionedLine],
        pageBounds: CGRect,
        repetitiveSignatures: Set<String>
    ) -> [PositionedLine] {
        lines.filter { line in
            let inMargin = isInMarginBand(line, pageBounds: pageBounds)
            if inMargin && isStandalonePageNumber(line.text) {
                return false
            }
            if inMargin && line.text.count <= 80 && repetitiveSignatures.contains(runningMarginSignature(line.text)) {
                return false
            }
            return true
        }
    }

    private static func isInMarginBand(_ line: PositionedLine, pageBounds: CGRect) -> Bool {
        let topThreshold = pageBounds.maxY - pageBounds.height * 0.12
        let bottomThreshold = pageBounds.minY + pageBounds.height * 0.12
        return line.minY >= topThreshold || line.maxY <= bottomThreshold
    }

    private static func isStandalonePageNumber(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 28 else { return false }
        let patterns = [
            #"^\d{1,4}$"#,
            #"^[-–—]\s*\d{1,4}\s*[-–—]$"#,
            #"^(?i:page|p\.)\s*\d{1,4}(?:\s*(?:/|of)\s*\d{1,4})?$"#,
            #"^\d{1,4}\s*/\s*\d{1,4}$"#,
            #"^第\s*\d{1,4}\s*页(?:\s*/\s*共?\s*\d{1,4}\s*页?)?$"#
        ]
        return patterns.contains { trimmed.range(of: $0, options: .regularExpression) != nil }
    }

    private static func runningMarginSignature(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"\d+"#, with: "#", options: .regularExpression)
            .lowercased()
    }

    // MARK: - 2-Column Academic Detection & Logical Paragraph Reconstruction

    private static func reconstructPageParagraphs(
        lines: [PositionedLine],
        pageBounds: CGRect
    ) -> [LogicalParagraph] {
        guard !lines.isEmpty else { return [] }
        let medianHeight = computeMedianHeight(of: lines)

        if let columns = splitTwoColumnLayoutIfPresent(lines: lines, pageBounds: pageBounds, medianHeight: medianHeight) {
            var output: [LogicalParagraph] = []
            output.append(contentsOf: reconstructLinearRegion(columns.topSpanning, medianHeight: medianHeight))
            output.append(contentsOf: reconstructLinearRegion(columns.leftColumn, medianHeight: medianHeight))
            output.append(contentsOf: reconstructLinearRegion(columns.rightColumn, medianHeight: medianHeight))
            output.append(contentsOf: reconstructLinearRegion(columns.bottomSpanning, medianHeight: medianHeight))
            return output
        }

        return reconstructLinearRegion(lines, medianHeight: medianHeight)
    }

    private struct TwoColumnPartition {
        let topSpanning: [PositionedLine]
        let leftColumn: [PositionedLine]
        let rightColumn: [PositionedLine]
        let bottomSpanning: [PositionedLine]
    }

    private static func splitTwoColumnLayoutIfPresent(
        lines: [PositionedLine],
        pageBounds: CGRect,
        medianHeight: CGFloat
    ) -> TwoColumnPartition? {
        guard lines.count >= 6 else { return nil }
        let midX = pageBounds.midX
        let gutterTolerance = pageBounds.width * 0.025

        var spanning: [PositionedLine] = []
        var left: [PositionedLine] = []
        var right: [PositionedLine] = []
        var ambiguousCount = 0

        for line in lines {
            if line.maxX <= midX + gutterTolerance && line.minX < midX - gutterTolerance {
                left.append(line)
            } else if line.minX >= midX - gutterTolerance && line.maxX > midX + gutterTolerance {
                right.append(line)
            } else if line.width > pageBounds.width * 0.46 {
                spanning.append(line)
            } else {
                ambiguousCount += 1
            }
        }

        guard left.count >= 3,
              right.count >= 3,
              ambiguousCount <= max(1, lines.count / 10),
              let leftMinY = left.map(\.minY).min(),
              let leftMaxY = left.map(\.maxY).max(),
              let rightMinY = right.map(\.minY).min(),
              let rightMaxY = right.map(\.maxY).max() else {
            return nil
        }

        let verticalOverlap = min(leftMaxY, rightMaxY) - max(leftMinY, rightMinY)
        guard verticalOverlap > medianHeight * 2.5 else {
            return nil
        }

        let columnTopY = max(leftMaxY, rightMaxY)
        var topSpanning: [PositionedLine] = []
        var bottomSpanning: [PositionedLine] = []
        for span in spanning {
            if span.midY >= columnTopY - medianHeight * 0.8 {
                topSpanning.append(span)
            } else {
                bottomSpanning.append(span)
            }
        }

        return TwoColumnPartition(
            topSpanning: sortTopToBottom(topSpanning),
            leftColumn: sortTopToBottom(left),
            rightColumn: sortTopToBottom(right),
            bottomSpanning: sortTopToBottom(bottomSpanning)
        )
    }

    private static func sortTopToBottom(_ lines: [PositionedLine]) -> [PositionedLine] {
        lines.sorted { lhs, rhs in
            if abs(lhs.midY - rhs.midY) > min(lhs.height, rhs.height) * 0.45 {
                return lhs.midY > rhs.midY
            }
            return lhs.minX < rhs.minX
        }
    }

    private static func reconstructLinearRegion(
        _ rawLines: [PositionedLine],
        medianHeight: CGFloat
    ) -> [LogicalParagraph] {
        let lines = sortTopToBottom(rawLines)
        guard !lines.isEmpty else { return [] }

        let regionMinX = lines.map(\.minX).min() ?? 0
        let regionMaxX = lines.map(\.maxX).max() ?? 500
        let regionSpan = max(80, regionMaxX - regionMinX)

        var paragraphs: [LogicalParagraph] = []
        var currentText = ""
        var currentKind: TranslationSegmentKind = .paragraph
        var previousLine: PositionedLine?

        func flushCurrent() {
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                paragraphs.append(LogicalParagraph(text: trimmed, kind: currentKind))
            }
            currentText = ""
            currentKind = .paragraph
            previousLine = nil
        }

        for line in lines {
            let lineIsHeading = isLikelyHeading(line, medianHeight: medianHeight)
            let lineIsBullet = isListBulletLine(line.text)

            if let prev = previousLine {
                let verticalGap = prev.minY - line.maxY
                let prevIsHeading: Bool
                if case .heading = currentKind { prevIsHeading = true } else { prevIsHeading = false }

                let prevShortEnd = (regionMaxX - prev.maxX) > max(medianHeight * 3.0, regionSpan * 0.22)
                    && endsWithTerminalPunctuation(prev.text)
                let indentedNewPara = (line.minX - regionMinX) > medianHeight * 1.15
                    && endsWithTerminalPunctuation(prev.text)
                let largeGap = verticalGap > max(medianHeight * 0.72, 6.5)

                if prevIsHeading || lineIsHeading || lineIsBullet || largeGap || prevShortEnd || indentedNewPara {
                    flushCurrent()
                }
            }

            if currentText.isEmpty {
                currentText = line.text
                if lineIsHeading {
                    currentKind = .heading(level: line.height >= medianHeight * 1.55 ? 1 : 2)
                } else if lineIsBullet {
                    currentKind = .listItem
                } else {
                    currentKind = .paragraph
                }
            } else {
                currentText = joinWrappedLines(currentText, line.text)
            }
            previousLine = line
        }

        flushCurrent()
        return paragraphs
    }

    private static func isLikelyHeading(_ line: PositionedLine, medianHeight: CGFloat) -> Bool {
        if line.isTitleHint && line.text.count <= 140 {
            return true
        }
        if line.height >= medianHeight * 1.24
            && line.text.count <= 120
            && !line.text.hasSuffix(",")
            && !line.text.hasSuffix(";")
            && !line.text.hasSuffix("，") {
            return true
        }
        return false
    }

    private static func isListBulletLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.range(
            of: #"^(?:[•·▪▸\-*]|\(\d{1,2}\)|\d{1,2}[.)、]|[①②③④⑤⑥⑦⑧⑨⑩])\s+\S"#,
            options: .regularExpression
        ) != nil
    }

    private static func endsWithTerminalPunctuation(_ text: String) -> Bool {
        guard let last = text.trimmingCharacters(in: .whitespaces).last else { return false }
        return ".!?。！？:：\"”’）)]".contains(last)
    }

    private static func joinWrappedLines(_ upper: String, _ lower: String) -> String {
        let trimmedUpper = upper.trimmingCharacters(in: .whitespaces)
        let trimmedLower = lower.trimmingCharacters(in: .whitespaces)
        guard !trimmedUpper.isEmpty else { return trimmedLower }
        guard !trimmedLower.isEmpty else { return trimmedUpper }

        // De-hyphenate wrapped English words: "trans-" + "lation" -> "translation"
        if trimmedUpper.hasSuffix("-"),
           trimmedUpper.count >= 2,
           let beforeHyphen = trimmedUpper.dropLast().last,
           beforeHyphen.isASCII && beforeHyphen.isLetter,
           let firstLower = trimmedLower.first,
           firstLower.isASCII && firstLower.isLowercase {
            return String(trimmedUpper.dropLast()) + trimmedLower
        }

        if needsSpaceBetween(trimmedUpper, and: trimmedLower) {
            return trimmedUpper + " " + trimmedLower
        }
        return trimmedUpper + trimmedLower
    }

    private static func needsSpaceBetween(_ left: String, and right: String) -> Bool {
        guard let last = left.unicodeScalars.last,
              let first = right.unicodeScalars.first else {
            return false
        }
        if isCJKScalar(last) && isCJKScalar(first) {
            return false
        }
        if CharacterSet.whitespacesAndNewlines.contains(last) || CharacterSet.whitespacesAndNewlines.contains(first) {
            return false
        }
        return true
    }

    private static func isCJKScalar(_ scalar: Unicode.Scalar) -> Bool {
        let v = scalar.value
        return (0x2E80...0x9FFF).contains(v)
            || (0xAC00...0xD7AF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0xFE30...0xFE4F).contains(v)
            || (0xFF00...0xFFEF).contains(v)
            || (0x3000...0x303F).contains(v)
            || (0x20000...0x2FA1F).contains(v)
    }

    private static func computeMedianHeight(of lines: [PositionedLine]) -> CGFloat {
        let heights = lines.map(\.height).filter { $0 > 2 && $0 < 120 }.sorted()
        guard !heights.isEmpty else { return 12 }
        return heights[heights.count / 2]
    }

    private static func normalizeInlineWhitespace(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"[ \t\u{00A0}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func countMeaningfulCharacters(in strings: [String]) -> Int {
        var total = 0
        for str in strings {
            for scalar in str.unicodeScalars {
                if !CharacterSet.whitespacesAndNewlines.contains(scalar)
                    && !CharacterSet.controlCharacters.contains(scalar) {
                    total += 1
                }
            }
        }
        return total
    }

    // MARK: - Editorial CoreText Typography Styling

    private static func styledAttributedString(
        text: String,
        isHeading: Bool,
        isSecondary: Bool
    ) -> NSAttributedString {
        let fontSize: CGFloat = isHeading ? 16.0 : (isSecondary ? 10.75 : 11.5)
        let fontWeight: NSFont.Weight = isHeading ? .semibold : .regular
        let font = NSFont.systemFont(ofSize: fontSize, weight: fontWeight)

        let paragraphStyle = NSMutableParagraphStyle()
        let lineHeight = fontSize * (isHeading ? 1.38 : 1.55)
        paragraphStyle.minimumLineHeight = lineHeight
        paragraphStyle.maximumLineHeight = lineHeight
        paragraphStyle.lineBreakMode = .byWordWrapping

        let color: NSColor
        if isSecondary {
            color = NSColor(srgbRed: 0x5D / 255.0, green: 0x65 / 255.0, blue: 0x71 / 255.0, alpha: 1.0)
        } else if isHeading {
            color = NSColor(srgbRed: 0x1A / 255.0, green: 0x1D / 255.0, blue: 0x20 / 255.0, alpha: 1.0)
        } else {
            color = NSColor(srgbRed: 0x24 / 255.0, green: 0x27 / 255.0, blue: 0x2A / 255.0, alpha: 1.0)
        }

        return NSAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: color,
                .paragraphStyle: paragraphStyle
            ]
        )
    }
}
