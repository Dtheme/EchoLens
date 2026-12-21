import CoreGraphics
import Foundation
import Vision

// MARK: - Layout-Aware Vision OCR

enum LayoutAwareOCR {
    struct RecognizedLine: Equatable, Sendable {
        let text: String
        /// Normalized bounding box in Vision's bottom-left coordinate space (`0...1`).
        let boundingBox: CGRect
        let confidence: Float

        init(text: String, boundingBox: CGRect, confidence: Float = 1.0) {
            self.text = text
            self.boundingBox = boundingBox
            self.confidence = confidence
        }
    }

    struct Paragraph: Equatable, Sendable {
        var text: String
        var lines: [RecognizedLine]
        let startsSection: Bool
    }

    struct RecognitionOutput: Equatable, Sendable {
        let text: String
        let lines: [RecognizedLine]
        let paragraphs: [Paragraph]

        var lineCount: Int { paragraphs.count }
    }

    enum RecognitionError: LocalizedError, Equatable, Sendable {
        case failed

        var errorDescription: String? {
            switch self {
            case .failed:
                return L10n.tr("画面文字识别失败，请重试。")
            }
        }
    }

    /// Runs Vision `.accurate` text recognition on `cgImage` without touching `NSPasteboard`.
    static func recognize(
        _ cgImage: CGImage,
        source: LanguageSelection = .auto,
        target: LanguageSelection = .auto
    ) async throws -> RecognitionOutput {
        try Task.checkCancellation()

        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        configureLanguages(on: &request, source: source, target: target)

        let observations: [RecognizedTextObservation]
        do {
            observations = try await request.perform(on: cgImage, orientation: .up)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            throw RecognitionError.failed
        }
        try Task.checkCancellation()

        let blocks = observations.compactMap { observation -> RecognizedLine? in
            let candidate = observation.topCandidates(1).first
            let rawText = candidate?.string ?? observation.transcript
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return nil }
            let box = observation.boundingBox.toImageCoordinates(CGSize(width: 1, height: 1), origin: .lowerLeft)
            let confidence = candidate?.confidence ?? observation.confidence
            return RecognizedLine(text: trimmed, boundingBox: box, confidence: confidence)
        }

        return layout(from: blocks, aspectRatio: CGFloat(cgImage.width) / CGFloat(cgImage.height))
    }

    private static func configureLanguages(
        on request: inout RecognizeTextRequest,
        source: LanguageSelection,
        target: LanguageSelection
    ) {
        let supported = request.supportedRecognitionLanguages

        func matchSupported(_ language: SpeechLanguage) -> [Locale.Language] {
            if language.isChinese {
                let identifiers = language.translationLanguage.maximalIdentifier.contains("Hant")
                    ? ["zh-Hant", "zh-Hans"]
                    : ["zh-Hans", "zh-Hant"]
                return identifiers.compactMap { id in
                    let candidate = Locale.Language(identifier: id)
                    return supported.first { $0.minimalIdentifier == candidate.minimalIdentifier }
                }
            }
            if let direct = supported.first(where: {
                $0.minimalIdentifier == language.translationLanguage.minimalIdentifier
            }) {
                return [direct]
            }
            if let fallback = supported.first(where: {
                SpeechLanguage(rawValue: $0.minimalIdentifier).map(language.matchesTranslationLanguage) == true
            }) {
                return [fallback]
            }
            return []
        }

        if let concrete = source.concrete {
            var prioritized = matchSupported(concrete)
            if !concrete.isEnglish {
                for english in matchSupported(.english) where !prioritized.contains(english) {
                    prioritized.append(english)
                }
            }
            if !prioritized.isEmpty {
                request.recognitionLanguages = prioritized
                request.automaticallyDetectsLanguage = false
                return
            }
        }

        request.automaticallyDetectsLanguage = true
        if let pair = source.bilingualPair, target.isAutomatic {
            var prioritized: [Locale.Language] = []
            for lang in pair.languages {
                for match in matchSupported(lang) where !prioritized.contains(match) {
                    prioritized.append(match)
                }
            }
            if !pair.contains(.english) {
                for english in matchSupported(.english) where !prioritized.contains(english) {
                    prioritized.append(english)
                }
            }
            if !prioritized.isEmpty {
                request.recognitionLanguages = prioritized
            }
        }
    }

    // MARK: - Pure Geometric Paragraph Reconstruction

    private struct TopDownBlock: Sendable {
        let text: String
        let lines: [RecognizedLine]
        let left: CGFloat
        let right: CGFloat
        let top: CGFloat
        let bottom: CGFloat

        var width: CGFloat { max(right - left, 1e-4) }
        var height: CGFloat { max(bottom - top, 1e-4) }
        var midY: CGFloat { (top + bottom) * 0.5 }
    }

    /// Reconstructs clean, human-readable paragraphs from Vision bottom-left normalized text lines.
    static func reconstructParagraphs(from blocks: [RecognizedLine]) -> String {
        layout(from: blocks).text
    }

    static func layout(from blocks: [RecognizedLine], aspectRatio: CGFloat = 1) -> RecognitionOutput {
        let normalized: [TopDownBlock] = blocks.compactMap { line in
            let cleaned = line.text
                .replacingOccurrences(of: "\r\n", with: " ")
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty else { return nil }
            let box = line.boundingBox.standardized
            let top = 1.0 - box.maxY
            let bottom = 1.0 - box.minY
            return TopDownBlock(
                text: cleaned,
                lines: [line],
                left: box.minX,
                right: box.maxX,
                top: min(top, bottom),
                bottom: max(top, bottom)
            )
        }
        let medianHeight = estimateMedianHeight(of: normalized)
        let sections = segmentSectionsAndColumns(normalized, medianHeight: medianHeight)
        let paragraphs = sections.flatMap {
            reconstructSingleColumn($0, medianHeight: medianHeight, aspectRatio: aspectRatio)
        }
        var text = ""
        for paragraph in paragraphs {
            if !text.isEmpty { text += paragraph.startsSection ? "\n\n" : "\n" }
            text += paragraph.text
        }
        return RecognitionOutput(text: text, lines: blocks, paragraphs: paragraphs)
    }

    private static func estimateMedianHeight(of blocks: [TopDownBlock]) -> CGFloat {
        let heights = blocks.map(\.height).sorted()
        guard !heights.isEmpty else { return 0.04 }
        let mid = heights.count / 2
        let raw: CGFloat
        if heights.count.isMultiple(of: 2) {
            raw = (heights[mid - 1] + heights[mid]) * 0.5
        } else {
            raw = heights[mid]
        }
        return max(raw, 1e-4)
    }

    /// Splits blocks into reading-order column groups (preserving any full-width spanning header/footer bands).
    private static func segmentSectionsAndColumns(
        _ blocks: [TopDownBlock],
        medianHeight: CGFloat
    ) -> [[TopDownBlock]] {
        guard blocks.count >= 2 else { return [blocks] }

        if let columns = splitByVerticalGutters(blocks, medianHeight: medianHeight) {
            return columns.flatMap { segmentSectionsAndColumns($0, medianHeight: medianHeight) }
        }

        // Check if leading/trailing full-width spanning titles sit above or below a multi-column body.
        let sortedByTop = blocks.sorted { $0.top < $1.top }
        let minX = sortedByTop.map(\.left).min() ?? 0
        let maxX = sortedByTop.map(\.right).max() ?? 1
        let totalSpan = max(maxX - minX, 1e-4)

        var leadingCount = 0
        while leadingCount < sortedByTop.count - 2 {
            let candidate = sortedByTop[leadingCount]
            let rest = sortedByTop[(leadingCount + 1)...]
            let restTop = rest.map(\.top).min() ?? candidate.bottom
            let isSpanning = candidate.width >= totalSpan * 0.62
            let isAboveRest = candidate.bottom <= restTop + medianHeight * 0.25
            guard isSpanning && isAboveRest else { break }
            leadingCount += 1
        }

        var trailingStart = sortedByTop.count
        while trailingStart - leadingCount > 2 {
            let candidate = sortedByTop[trailingStart - 1]
            let rest = sortedByTop[leadingCount..<(trailingStart - 1)]
            let restBottom = rest.map(\.bottom).max() ?? candidate.top
            let isSpanning = candidate.width >= totalSpan * 0.62
            let isBelowRest = candidate.top >= restBottom - medianHeight * 0.25
            guard isSpanning && isBelowRest else { break }
            trailingStart -= 1
        }

        if leadingCount > 0 || trailingStart < sortedByTop.count {
            let body = Array(sortedByTop[leadingCount..<trailingStart])
            if let bodyColumns = splitByVerticalGutters(body, medianHeight: medianHeight) {
                var result: [[TopDownBlock]] = []
                if leadingCount > 0 {
                    result.append(Array(sortedByTop[0..<leadingCount]))
                }
                for col in bodyColumns {
                    result.append(contentsOf: segmentSectionsAndColumns(col, medianHeight: medianHeight))
                }
                if trailingStart < sortedByTop.count {
                    result.append(Array(sortedByTop[trailingStart..<sortedByTop.count]))
                }
                return result
            }
        }

        return [blocks]
    }

    private static func splitByVerticalGutters(
        _ blocks: [TopDownBlock],
        medianHeight: CGFloat
    ) -> [[TopDownBlock]]? {
        guard blocks.count >= 2 else { return nil }

        typealias Interval = (start: CGFloat, end: CGFloat)
        let unsorted: [Interval] = blocks.map { block -> Interval in (start: block.left, end: block.right) }
        let intervals: [Interval] = unsorted.sorted { (lhs: Interval, rhs: Interval) -> Bool in
            if lhs.start == rhs.start { return lhs.end < rhs.end }
            return lhs.start < rhs.start
        }

        var merged: [(start: CGFloat, end: CGFloat)] = []
        for interval in intervals {
            if let last = merged.last, interval.start <= last.end {
                merged[merged.count - 1].end = max(last.end, interval.end)
            } else {
                merged.append(interval)
            }
        }
        guard merged.count >= 2 else { return nil }

        let minGutter = max(0.035, medianHeight * 0.85)
        var splitBoundaries: [CGFloat] = []

        for idx in 0..<(merged.count - 1) {
            let gap = merged[idx + 1].start - merged[idx].end
            guard gap >= minGutter else { continue }
            let boundary = (merged[idx].end + merged[idx + 1].start) * 0.5
            let leftGroup = blocks.filter { $0.right <= boundary }
            let rightGroup = blocks.filter { $0.left >= boundary }
            guard !leftGroup.isEmpty, !rightGroup.isEmpty else { continue }

            let leftMinTop = leftGroup.map(\.top).min() ?? 0
            let leftMaxBottom = leftGroup.map(\.bottom).max() ?? 0
            let rightMinTop = rightGroup.map(\.top).min() ?? 0
            let rightMaxBottom = rightGroup.map(\.bottom).max() ?? 0
            let verticalOverlap = min(leftMaxBottom, rightMaxBottom) - max(leftMinTop, rightMinTop)

            let isMultiLineColumn = (leftGroup.count >= 2 || rightGroup.count >= 2) && verticalOverlap > 0
            let isWideTwoColumnRow = verticalOverlap > 0 && gap >= max(0.08, medianHeight * 1.8)
            if isMultiLineColumn || isWideTwoColumnRow {
                splitBoundaries.append(boundary)
            }
        }

        guard !splitBoundaries.isEmpty else { return nil }

        var columns: [[TopDownBlock]] = Array(repeating: [], count: splitBoundaries.count + 1)
        for block in blocks {
            let center = (block.left + block.right) * 0.5
            let colIndex = splitBoundaries.firstIndex(where: { center < $0 }) ?? splitBoundaries.count
            columns[colIndex].append(block)
        }
        let nonEmpty = columns.filter { !$0.isEmpty }
        return nonEmpty.count >= 2 ? nonEmpty : nil
    }

    private static func reconstructSingleColumn(
        _ blocks: [TopDownBlock],
        medianHeight: CGFloat, aspectRatio: CGFloat
    ) -> [Paragraph] {
        let visualLines = mergeSameRowFragments(blocks, medianHeight: medianHeight, aspectRatio: aspectRatio)
        guard let first = visualLines.first else { return [] }

        var paragraphs: [Paragraph] = []
        var paragraph = Paragraph(text: first.text, lines: first.lines, startsSection: true)
        var previous = first

        var startsCaption = false
        for i in visualLines.indices.dropFirst() {
            let current = visualLines[i]
            // A logo between an aligned name and caption can repeat the start of the name.
            if current.right < previous.left, i + 1 < visualLines.count,
               current.bottom > visualLines[i + 1].top, current.top < previous.bottom,
               abs(previous.left - visualLines[i + 1].left) * aspectRatio < current.height * 0.5,
               current.lines.count == 1, current.lines[0].confidence < 0.7,
               current.text.count >= 2, current.text.allSatisfy(\.isLetter),
               previous.text.hasPrefix(current.text) {
                startsCaption = true
                continue
            }
            let verticalGap = current.top - previous.bottom
            let previousIsHeading = isHeadingLine(previous, medianHeight: medianHeight)
            let currentIsHeading = isHeadingLine(current, medianHeight: medianHeight)
            let currentIsBullet = isBulletOrListLine(current.text)
            let previousIsBullet = isBulletOrListLine(previous.text)

            let separateControls = current.midY - previous.midY < min(previous.height, current.height) * 0.5
            if startsCaption || separateControls || currentIsBullet || previousIsHeading || currentIsHeading
                || endsWithLeadInColon(previous.text) || verticalGap > medianHeight * 0.48 {
                paragraphs.append(paragraph)
                let list = currentIsBullet && previousIsBullet && verticalGap <= medianHeight * 1.25
                paragraph = Paragraph(text: current.text, lines: current.lines,
                                      startsSection: !list && verticalGap > medianHeight * 0.75)
            } else {
                paragraph.text = joinWrappedLines(paragraph.text, current.text)
                paragraph.lines.append(contentsOf: current.lines)
            }
            previous = current
            startsCaption = false
        }

        paragraphs.append(paragraph)
        return paragraphs
    }

    private static func mergeSameRowFragments(
        _ blocks: [TopDownBlock],
        medianHeight: CGFloat, aspectRatio: CGFloat
    ) -> [TopDownBlock] {
        let sorted = blocks.sorted {
            if abs($0.midY - $1.midY) <= min($0.height, $1.height) * 0.35 {
                return $0.left < $1.left
            }
            return $0.midY < $1.midY
        }

        var rows: [[TopDownBlock]] = []
        for block in sorted {
            if let lastIdx = rows.indices.last {
                let row = rows[lastIdx]
                let rowTop = row.map(\.top).min() ?? block.top
                let rowBottom = row.map(\.bottom).max() ?? block.bottom
                let rowMidY = (rowTop + rowBottom) * 0.5
                let rowHeight = max(rowBottom - rowTop, 1e-4)
                let sameRowY = abs(block.midY - rowMidY) <= min(rowHeight, block.height) * 0.45
                let overlapsHorizontally = row.contains { existing in
                    let overlap = min(existing.right, block.right) - max(existing.left, block.left)
                    return overlap > min(existing.width, block.width) * 0.3
                }
                if sameRowY && !overlapsHorizontally {
                    rows[lastIdx].append(block)
                    continue
                }
            }
            rows.append([block])
        }

        // A spanning heading can hide the gutter between two buttons. Compare distances in pixels.
        var groups: [[TopDownBlock]] = []
        for row in rows {
            var group: [TopDownBlock] = []
            for block in row.sorted(by: { $0.left < $1.left }) {
                if let last = group.last, (block.left - last.right) * aspectRatio > max(block.height, last.height) {
                    groups.append(group)
                    group = []
                }
                group.append(block)
            }
            if !group.isEmpty { groups.append(group) }
        }
        return groups.map { ordered in
            var combinedText = ordered[0].text
            for index in 1..<ordered.count {
                let prev = ordered[index - 1]
                let next = ordered[index]
                let gap = next.left - prev.right
                if let lastChar = combinedText.last, let firstChar = next.text.first,
                   (isCJKOrFullwidth(lastChar) && isCJKOrFullwidth(firstChar)) && gap < medianHeight * 0.4 {
                    combinedText += next.text
                } else {
                    combinedText += " " + next.text
                }
            }
            return TopDownBlock(
                text: combinedText,
                lines: ordered.flatMap(\.lines),
                left: ordered.map(\.left).min() ?? 0,
                right: ordered.map(\.right).max() ?? 0,
                top: ordered.map(\.top).min() ?? 0,
                bottom: ordered.map(\.bottom).max() ?? 0
            )
        }
    }

    private static func isHeadingLine(_ line: TopDownBlock, medianHeight: CGFloat) -> Bool {
        if line.height >= medianHeight * 1.32 { return true }
        let trimmed = line.text
        if trimmed.hasPrefix("#") {
            let hashes = trimmed.prefix { $0 == "#" }
            if (1...6).contains(hashes.count), trimmed.dropFirst(hashes.count).first == " " {
                return true
            }
        }
        return false
    }

    private static func endsWithLeadInColon(_ text: String) -> Bool {
        text.hasSuffix(":") || text.hasSuffix("：")
    }

    static func isBulletOrListLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let first = trimmed.first else { return false }

        // Direct single-character bullet symbols and circled numbers
        let singleCharBullets: Set<Character> = [
            "•", "‣", "◦", "▪", "▫", "●", "○", "■", "□", "◆", "◇", "▸", "▹", "✓", "✔"
        ]
        if singleCharBullets.contains(first) { return true }

        if let scalar = first.unicodeScalars.first?.value {
            // Circled numbers ①..⑳, parenthesized numbers ⑴..⒇, period numbers ⒈..⒛, black circled ❶..❿
            if (0x2460...0x249B).contains(scalar) || (0x2776...0x2793).contains(scalar) {
                return true
            }
        }

        // ASCII/dash markers requiring trailing whitespace: "- ", "* ", "+ ", "– ", "— ", "· "
        for prefix in ["- ", "* ", "+ ", "– ", "— ", "· "] where trimmed.hasPrefix(prefix) {
            return true
        }

        // Parenthesized / bracketed markers: "(1)", "（1）", "[1]"
        if trimmed.range(of: #"^[\(\（\[]\d{1,3}[\)\）\]]\s*\S"#, options: .regularExpression) != nil {
            return true
        }

        // Numbered list: "1. ", "2) ", "3、", "10. "
        if trimmed.range(of: #"^\d{1,3}([\.\)]\s+|、\s*)\S"#, options: .regularExpression) != nil {
            return true
        }

        // Alphabetic list: "a. ", "B) "
        if trimmed.range(of: #"^[A-Za-z][\.\)]\s+\S"#, options: .regularExpression) != nil {
            return true
        }

        // Chinese numeral list: "一、", "二、"
        if trimmed.range(of: #"^[一二三四五六七八九十]+、\S"#, options: .regularExpression) != nil {
            return true
        }

        return false
    }

    private static let preservedCompoundHyphenPrefixes: Set<String> = [
        "self", "well", "real", "zero", "high", "low", "full", "cross", "non"
    ]

    private static func joinWrappedLines(_ previous: String, _ next: String) -> String {
        guard let lastChar = previous.last, let firstChar = next.first else {
            return previous + next
        }

        // De-hyphenate wrapped English words ("architec-" + "ture" -> "architecture").
        if lastChar == "-" || lastChar == "\u{00AD}" || lastChar == "\u{2010}" {
            let withoutHyphen = String(previous.dropLast())
            if let beforeHyphen = withoutHyphen.last,
               isLatinLetter(beforeHyphen),
               isLatinLetter(firstChar),
               firstChar.isLowercase {
                let trailingToken = withoutHyphen
                    .split(whereSeparator: { !$0.isLetter })
                    .last
                    .map { $0.lowercased() } ?? ""
                if preservedCompoundHyphenPrefixes.contains(trailingToken) {
                    return withoutHyphen + "-" + next
                }
                return withoutHyphen + next
            }
            if isLatinLetter(firstChar) || firstChar.isNumber {
                return previous + next
            }
        }

        // Join wrapped CJK / fullwidth lines without spurious spaces.
        if isCJKOrFullwidth(lastChar) || isCJKOrFullwidth(firstChar) {
            return previous + next
        }

        // Join wrapped Latin / spaced-script lines with a single space.
        if lastChar.isWhitespace || firstChar.isWhitespace {
            return previous.trimmingCharacters(in: .whitespaces) + " " + next.trimmingCharacters(in: .whitespaces)
        }
        return previous + " " + next
    }

    private static func isLatinLetter(_ character: Character) -> Bool {
        guard character.isLetter, let scalar = character.unicodeScalars.first else { return false }
        return scalar.value < 0x0250
    }

    private static func isCJKOrFullwidth(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        let v = scalar.value
        switch v {
        case 0x2E80...0x2EFF,   // CJK Radicals Supplement
             0x3000...0x303F,   // CJK Symbols and Punctuation
             0x3040...0x309F,   // Hiragana
             0x30A0...0x30FF,   // Katakana
             0x31F0...0x31FF,   // Katakana Phonetic Extensions
             0x3400...0x4DBF,   // CJK Unified Ideographs Extension A
             0x4E00...0x9FFF,   // CJK Unified Ideographs
             0xF900...0xFAFF,   // CJK Compatibility Ideographs
             0xFE30...0xFE4F,   // CJK Compatibility Forms
             0xFF00...0xFFEF,   // Halfwidth and Fullwidth Forms
             0x20000...0x2FA1F: // CJK Unified Ideographs Extensions B..F
            return true
        case 0x2014, 0x2026, 0x2018, 0x2019, 0x201C, 0x201D:
            // Em-dash, ellipsis, curly quotes commonly adjacent to CJK without spacing
            return true
        default:
            return false
        }
    }
}

// MARK: - Heterogeneous Retina Multi-Screen Crop Math

enum RegionScreenGeometry {
    /// Converts a Quartz global rectangle (top-left origin of primary display, +Y downward)
    /// into an AppKit global rectangle (bottom-left origin of primary display, +Y upward).
    static func appKitRect(fromQuartzRect quartzRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        let std = quartzRect.standardized
        return CGRect(
            x: std.minX,
            y: primaryScreenHeight - std.maxY,
            width: std.width,
            height: std.height
        )
    }

    /// Converts an AppKit global selection `CGRect` (bottom-left global points) into an exact
    /// pixel `CGRect` inside a captured display `CGImage` (top-left pixels), clamping safely to image bounds.
    static func pixelCropRect(
        for selectionRect: CGRect,
        in screenFrame: CGRect,
        backingScaleFactor: CGFloat,
        imagePixelSize: CGSize
    ) -> CGRect? {
        guard screenFrame.width > 0,
              screenFrame.height > 0,
              backingScaleFactor > 0,
              imagePixelSize.width >= 1,
              imagePixelSize.height >= 1 else {
            return nil
        }

        let clipped = selectionRect.standardized.intersection(screenFrame.standardized)
        guard !clipped.isNull, !clipped.isEmpty, clipped.width > 0, clipped.height > 0 else {
            return nil
        }

        let expectedWidth = screenFrame.width * backingScaleFactor
        let expectedHeight = screenFrame.height * backingScaleFactor
        let scaleX = abs(imagePixelSize.width - expectedWidth) <= 2
            ? backingScaleFactor
            : (imagePixelSize.width / screenFrame.width)
        let scaleY = abs(imagePixelSize.height - expectedHeight) <= 2
            ? backingScaleFactor
            : (imagePixelSize.height / screenFrame.height)

        let localPointsMinX = clipped.minX - screenFrame.minX
        let localPointsMaxX = clipped.maxX - screenFrame.minX
        // Flip AppKit bottom-left Y into CGImage top-left Y.
        let localPointsMinYFromTop = screenFrame.maxY - clipped.maxY
        let localPointsMaxYFromTop = screenFrame.maxY - clipped.minY

        let epsilon: CGFloat = 1e-5
        let maxPixelX = floor(imagePixelSize.width)
        let maxPixelY = floor(imagePixelSize.height)

        let pxMinX = max(0, min(maxPixelX, floor(localPointsMinX * scaleX + epsilon)))
        let pxMinY = max(0, min(maxPixelY, floor(localPointsMinYFromTop * scaleY + epsilon)))
        let pxMaxX = max(pxMinX, min(maxPixelX, ceil(localPointsMaxX * scaleX - epsilon)))
        let pxMaxY = max(pxMinY, min(maxPixelY, ceil(localPointsMaxYFromTop * scaleY - epsilon)))

        let width = pxMaxX - pxMinX
        let height = pxMaxY - pxMinY
        guard width >= 1, height >= 1 else { return nil }

        return CGRect(x: pxMinX, y: pxMinY, width: width, height: height)
    }

    /// Crops `cgImage` using AppKit global `selectionRect` and display geometry.
    static func cropImage(
        _ cgImage: CGImage,
        selectionRect: CGRect,
        screenFrame: CGRect,
        backingScaleFactor: CGFloat
    ) -> CGImage? {
        let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
        guard let pixelRect = pixelCropRect(
            for: selectionRect,
            in: screenFrame,
            backingScaleFactor: backingScaleFactor,
            imagePixelSize: imageSize
        ) else {
            return nil
        }
        return cgImage.cropping(to: pixelRect)
    }
}

// MARK: - Deterministic Four-Quadrant Edge Placement

enum RegionPopoverPlacement {
    static func permissionGuide(size: CGSize, beside settings: CGRect, in visible: CGRect) -> CGRect {
        let safe = visible.insetBy(dx: 12, dy: 12)
        let right = settings.maxX + 12
        // On narrow screens overlap the sidebar, keeping the permission switches unobstructed.
        let left = max(safe.minX, min(settings.minX - size.width - 12, safe.maxX - size.width))
        let x = right + size.width <= safe.maxX ? max(safe.minX, right) : left
        let y = max(safe.minY, min(settings.midY - size.height / 2, safe.maxY - size.height))
        return CGRect(origin: CGPoint(x: x.rounded(), y: y.rounded()), size: size)
    }

    /// Places a floating translation card around `selectionRect` within `visibleFrame` (AppKit bottom-left coordinates):
    /// 1. Below `selectionRect` aligned to `selectionRect.minX` (clamped horizontally);
    /// 2. Above `selectionRect` if below lacks vertical room;
    /// 3. Right or Left of `selectionRect` aligned to top edge if tall vertical column has room beside it;
    /// 4. Inset Bottom-Right of `visibleFrame` (`16pt` margin) for fullscreen / near-fullscreen selections.
    static func place(
        cardSize: CGSize,
        around selectionRect: CGRect,
        in visibleFrame: CGRect,
        gap: CGFloat = 10,
        margin: CGFloat = 12
    ) -> CGRect {
        let selection = selectionRect.standardized
        let visible = visibleFrame.standardized
        let insetX = min(margin, max(0, (visible.width - cardSize.width) * 0.5))
        let insetY = min(margin, max(0, (visible.height - cardSize.height) * 0.5))
        let safe = visible.insetBy(dx: insetX, dy: insetY)

        func clampX(_ preferredX: CGFloat) -> CGFloat {
            let maxX = max(safe.minX, safe.maxX - cardSize.width)
            return min(max(preferredX, safe.minX), maxX)
        }

        func clampY(_ preferredY: CGFloat) -> CGFloat {
            let maxY = max(safe.minY, safe.maxY - cardSize.height)
            return min(max(preferredY, safe.minY), maxY)
        }

        // 1. Below selectionRect (in AppKit coordinates, smaller Y is lower on screen).
        let belowY = selection.minY - gap - cardSize.height
        if belowY >= safe.minY && belowY + cardSize.height <= safe.maxY {
            return CGRect(
                x: clampX(selection.minX),
                y: belowY,
                width: cardSize.width,
                height: cardSize.height
            )
        }

        // 2. Above selectionRect.
        let aboveY = selection.maxY + gap
        if aboveY >= safe.minY && aboveY + cardSize.height <= safe.maxY {
            return CGRect(
                x: clampX(selection.minX),
                y: aboveY,
                width: cardSize.width,
                height: cardSize.height
            )
        }

        // 3. Right or Left of selectionRect, aligned to selectionRect's top edge.
        let sideY = clampY(selection.maxY - cardSize.height)

        let rightX = selection.maxX + gap
        if rightX >= safe.minX && rightX + cardSize.width <= safe.maxX {
            return CGRect(
                x: rightX,
                y: sideY,
                width: cardSize.width,
                height: cardSize.height
            )
        }

        let leftX = selection.minX - gap - cardSize.width
        if leftX >= safe.minX && leftX + cardSize.width <= safe.maxX {
            return CGRect(
                x: leftX,
                y: sideY,
                width: cardSize.width,
                height: cardSize.height
            )
        }

        // 4. Fullscreen / near-fullscreen fallback: Inset Bottom-Right of visibleFrame (16pt margin).
        let fallbackMargin: CGFloat = 16
        let fallbackX = max(visible.minX, visible.maxX - fallbackMargin - cardSize.width)
        let fallbackY = max(visible.minY, min(visible.minY + fallbackMargin, visible.maxY - cardSize.height))
        return CGRect(
            x: fallbackX,
            y: fallbackY,
            width: cardSize.width,
            height: cardSize.height
        )
    }
}
