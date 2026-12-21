import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// The preview and PNG use the same placements, measured in original crop pixels.
struct RegionTranslationImage: Sendable {
    static let maximumParagraphs = 180

    enum Failure: Error, Equatable {
        case alignment, background, crowded, rendering, unchanged
        case review(String)

        var message: String {
            switch self {
            case .alignment: L10n.tr("文字位置无法对应，仅显示原图")
            case .background: L10n.tr("背景较复杂，仅显示原图")
            case .crowded: L10n.tr("译文排不下，仅显示原图")
            case .rendering: L10n.tr("无法生成译图，仅显示原图")
            case .unchanged: L10n.tr("译文与原文相同，仅显示原图")
            case .review(let warning): L10n.tr("请核对%@", warning)
            }
        }
    }

    private struct Patch: Sendable {
        let erase: [CGRect]
        let background: CGColor
        let color: CGColor
        let bold: Bool
        let fontSize: CGFloat
        let runs: [(text: String, baseline: CGPoint)]
    }

    let preview: CGImage
    let retainedCount: Int
    private let original: CGImage
    private let patches: [Patch]

    @concurrent
    static func prepare(
        image: CGImage, paragraphs: [LayoutAwareOCR.Paragraph], source: String, translation: String
    ) async throws -> Self {
        try Task.checkCancellation()
        func blocks(_ value: String) -> [String] {
            value.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        let originals = blocks(source), targets = blocks(translation)
        guard !paragraphs.isEmpty, paragraphs.count <= maximumParagraphs,
              originals.count == paragraphs.count, targets.count == paragraphs.count,
              image.height > 0, image.width <= 40_000_000 / image.height else {
            if let warning = TranslationReview.warning(source: source, translation: translation) {
                throw Failure.review(warning)
            }
            throw Failure.alignment
        }

        guard targets != paragraphs.map(\.text) else { throw Failure.unchanged }
        // Check values per paragraph. A full-text check would miss two prices swapping columns.
        let edits = zip(originals, paragraphs).count { $0.0 != $0.1.text }
        for (index, block) in paragraphs.enumerated() {
            try Task.checkCancellation()
            let source = originals[index]
            if source != block.text, edits > 1 {
                let prefix = source.commonPrefix(with: block.text)
                let suffix = String(source.reversed()).commonPrefix(with: String(block.text.reversed()))
                guard !paragraphs.contains(where: { $0.text == source }),
                      (prefix.count + suffix.count) * 2 >= max(source.count, block.text.count)
                else { throw Failure.alignment }
            }
            if let warning = TranslationReview.warning(source: source, translation: targets[index]) {
                throw Failure.review(warning)
            }
        }
        let canvas = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let groups = try paragraphs.map { block -> [CGRect] in
            guard !block.lines.isEmpty else { throw Failure.alignment }
            return try block.lines.map { line in
                let box = line.boundingBox
                let rect = CGRect(x: box.minX * canvas.width, y: (1 - box.maxY) * canvas.height,
                                  width: box.width * canvas.width, height: box.height * canvas.height)
                    .intersection(canvas)
                guard !rect.isEmpty else { throw Failure.alignment }
                return rect
            }
        }
        let bounds = groups.map { $0.reduce(CGRect.null) { $0.union($1) } }
        let heights = groups.flatMap { $0.map(\.height) }.sorted()
        guard let typical = heights.dropFirst(heights.count / 2).first else { throw Failure.alignment }

        try Task.checkCancellation()
        let pixels = try Sample(image: image)
        var patches: [Patch] = []
        var occupied = bounds
        var retained: [Failure] = []
        for (index, block) in paragraphs.enumerated() {
            try Task.checkCancellation()
            var target = targets[index]
            if block.text == target { continue }
            guard block.lines.allSatisfy({ $0.confidence >= 0.25 }),
                  groups[index].allSatisfy({ $0.height >= 6 && $0.width > 1 }) else {
                retained.append(.alignment)
                continue
            }
            var boxes = groups[index][...]
            // OCR can join a logo, an app name and a caption. Leave unchanged labels in place.
            while boxes.count > 1 {
                let label = block.lines[boxes.startIndex].text
                guard !label.isEmpty, label.count <= 32, !label.contains(where: \.isWhitespace),
                      target.hasPrefix(label), target.dropFirst(label.count).first?.isWhitespace == true else { break }
                target = target.dropFirst(label.count).trimmingCharacters(in: .whitespaces)
                occupied.append(boxes.removeFirst())
            }
            let area = boxes.reduce(CGRect.null) { $0.union($1) }
            var rect = area
            let line = block.lines[boxes.startIndex]
            var sourceLine = line.text
            if boxes.count == 1, let first = sourceLine.first,
               first.isSymbol || (line.confidence < 0.6 && !first.isASCII && !first.isNumber),
               let body = pixels.excludingLeadingIcon(in: rect) {
                rect = body
                boxes[boxes.startIndex] = body
                sourceLine = sourceLine.dropFirst().trimmingCharacters(in: .whitespaces)
                if target.first == first, target.count > 1, !first.isLetter {
                    target = target.dropFirst().trimmingCharacters(in: .whitespaces)
                }
            }
            let height = boxes.map(\.height).sorted()[boxes.count / 2]
            let inset = max(1, (height * 0.06).rounded())
            let erase = boxes.map { $0.insetBy(dx: -inset, dy: -inset).integral.intersection(canvas) }
            guard !occupied.enumerated().contains(where: { i, other in
                i != index && rect.insetBy(dx: -inset, dy: -inset).intersects(other)
            }) else {
                retained.append(.alignment)
                continue
            }
            guard let colors = pixels.colors(in: rect, erasing: erase) else {
                retained.append(.background)
                continue
            }
            let bold = colors.heavy || (height > typical * 1.24 && rect.width < height * 22)
            // The last glyph can bleed beyond the OCR box. Look for obstacles outside the erase area.
            let edges = rect.insetBy(dx: -inset, dy: 0).integral.intersection(canvas)
            var space = pixels.availableSpace(around: edges, height: height, background: colors.background,
                                              canvas: canvas)
            // Adjacent labels may both expand. Neither gets to use the other's half of the gap.
            for (i, other) in occupied.enumerated() where i != index && rect.minY < other.maxY && rect.maxY > other.minY {
                let share: CGFloat = i < index ? 1 : 0.5
                if other.minX >= rect.maxX { space.right = min(space.right, (other.minX - rect.maxX) * share) }
                if other.maxX <= rect.minX { space.left = min(space.left, (rect.minX - other.maxX) * share) }
            }
            let sharesLeadingEdge = bounds.contains { other in
                abs(other.minX - rect.minX) < height * 0.5 && abs(other.midX - rect.midX) > height
                    && abs(other.midY - rect.midY) < height * 5
            }
            let centered = rect == area && !sharesLeadingEdge && boxes.count == 1 && abs(space.left - space.right) < height * 0.6
                && (space.left < height * 4 || abs(rect.midX - canvas.midX) < height)
            let usable = CGRect(x: centered ? rect.minX - space.left : rect.minX, y: rect.minY,
                                width: rect.width + space.right + (centered ? space.left : 0), height: rect.height)
            let layout = typeset(target, in: usable, centered: centered, height: height, bold: bold,
                                 original: boxes.count == 1 ? sourceLine : nil, originalWidth: rect.width) {
                pixels.wrappingArea(for: usable, height: height, background: colors.background,
                                    avoiding: occupied, canvas: canvas)
            }
            guard let layout else {
                retained.append(.crowded)
                continue
            }
            occupied[index] = bounds[index].union(usable).union(layout.frame)
            patches.append(Patch(erase: erase, background: colors.background.cgColor,
                                 color: colors.ink.cgColor, bold: bold,
                                 fontSize: layout.size, runs: layout.runs))
        }
        guard !patches.isEmpty else { throw retained.first ?? Failure.unchanged }
        let preview = try draw(image: image, patches: patches, limit: 1024)
        return Self(preview: preview, retainedCount: retained.count, original: image, patches: patches)
    }

    @concurrent
    func fullSize() async throws -> CGImage {
        try Task.checkCancellation()
        if preview.width == original.width, preview.height == original.height { return preview }
        return try Self.draw(image: original, patches: patches, limit: max(original.width, original.height))
    }

    @concurrent
    func png(fullSize prepared: CGImage? = nil) async throws -> Data {
        let bitmap: CGImage
        if let prepared { bitmap = prepared } else { bitmap = try await fullSize() }
        try Task.checkCancellation()
        let buffer = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(buffer, UTType.png.identifier as CFString, 1, nil)
        else { throw Failure.rendering }
        CGImageDestinationAddImage(writer, bitmap, nil)
        guard CGImageDestinationFinalize(writer) else { throw Failure.rendering }
        return buffer as Data
    }

    private static func attributes(_ size: CGFloat, bold: Bool, ink: CGColor) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular),
         NSAttributedString.Key(kCTForegroundColorAttributeName as String): ink]
    }

    private static func typeset(
        _ text: String, in rect: CGRect, centered: Bool, height: CGFloat, bold: Bool,
        original: String?, originalWidth: CGFloat, wrap: () -> CGRect
    ) -> (size: CGFloat, frame: CGRect, runs: [(String, CGPoint)])? {
        let minimum = max(min(10, height), height * 0.64)
        var size = height * 1.04
        // Vision's box includes line padding. Estimate the original point size from the glyph advances.
        if let original, originalWidth > height * 2 {
            let line = NSAttributedString(string: original, attributes: attributes(size, bold: bold, ink: .black))
            let width = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(line), nil, nil, nil)
            if width > originalWidth { size = max(minimum, height * 0.74, size * originalWidth / width) }
        }
        var expanded: CGRect?
        while size >= minimum {
            let string = NSAttributedString(string: text, attributes: attributes(size, bold: bold, ink: .black))
            let typesetter = CTTypesetterCreateWithAttributedString(string)
            if size > minimum {
                let width = CTLineGetTypographicBounds(CTLineCreateWithAttributedString(string), nil, nil, nil)
                if width > rect.width, width < rect.width * 1.15 {
                    size = max(minimum, size * rect.width / width * 0.99)
                    continue
                }
            }
            var offset = 0
            var runs: [(String, CGPoint)] = []
            let step = size * 1.22
            var bottom: CGFloat = 0
            while offset < string.length {
                let count = CTTypesetterSuggestLineBreak(typesetter, offset, rect.width)
                guard count > 0 else { break }
                let line = CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: count))
                let ink = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
                guard !ink.isEmpty, ink.width <= rect.width + 0.5 else { break }
                let x = (centered ? rect.midX - ink.midX : rect.minX - ink.minX)
                let baseline = (runs.first?.1.y ?? ink.maxY) + CGFloat(runs.count) * step
                bottom = baseline - ink.minY
                if bottom > rect.height * 1.04 {
                    if expanded == nil && !runs.isEmpty { expanded = wrap() }
                    guard let expanded, bottom <= expanded.height else { break }
                }
                let range = NSRange(location: offset, length: count)
                runs.append(((text as NSString).substring(with: range), CGPoint(x: x, y: baseline)))
                offset += count
            }
            if offset == string.length {
                let top: CGFloat
                if let expanded, bottom > rect.height {
                    top = min(max(expanded.minY, rect.midY - bottom / 2), expanded.maxY - bottom)
                } else {
                    top = rect.minY + min((rect.height - bottom) / 2, max(0, (height - bottom) / 2))
                }
                let frame = CGRect(x: rect.minX, y: top, width: rect.width, height: bottom)
                return (size, frame, runs.map { ($0.0, CGPoint(x: $0.1.x, y: $0.1.y + top)) })
            }
            if size == minimum { break }
            size = max(minimum, size * 0.9)
        }
        return nil
    }

    private static func bitmap(_ image: CGImage, limit: Int) throws -> CGContext {
        let scale = min(1, CGFloat(limit) / CGFloat(max(image.width, image.height)))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw Failure.rendering }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context
    }

    private static func draw(image: CGImage, patches: [Patch], limit: Int) throws -> CGImage {
        try Task.checkCancellation()
        let context = try bitmap(image, limit: limit)
        let height = CGFloat(image.height)
        context.scaleBy(x: CGFloat(context.width) / CGFloat(image.width), y: CGFloat(context.height) / height)
        for patch in patches {
            try Task.checkCancellation()
            context.setFillColor(patch.background)
            for rect in patch.erase {
                context.fill(CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height))
            }
        }
        for patch in patches {
            let attrs = attributes(patch.fontSize, bold: patch.bold, ink: patch.color)
            for run in patch.runs {
                let line = CTLineCreateWithAttributedString(NSAttributedString(string: run.text, attributes: attrs))
                context.textPosition = CGPoint(x: run.baseline.x, y: height - run.baseline.y)
                CTLineDraw(line, context)
            }
        }
        guard let result = context.makeImage() else { throw Failure.rendering }
        return result
    }

    // Read only a bounded raster, with top-left origin like the OCR layout above.
    private struct Sample {
        struct Color {
            let r, g, b: Int
            var bucket: Int { (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3) }
            var cgColor: CGColor {
                CGColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
            }
            func distance(to other: Color) -> Int {
                max(abs(r - other.r), abs(g - other.g), abs(b - other.b))
            }
        }

        let raster: CGContext
        let scaleX, scaleY: CGFloat

        init(image: CGImage) throws {
            raster = try bitmap(image, limit: 2048)
            scaleX = CGFloat(raster.width) / CGFloat(image.width)
            scaleY = CGFloat(raster.height) / CGFloat(image.height)
        }

        private func pixel(_ x: CGFloat, _ y: CGFloat) -> Color {
            let column = max(0, min(raster.width - 1, Int(x * scaleX)))
            let row = max(0, min(raster.height - 1, Int(y * scaleY)))
            let p = raster.data!.assumingMemoryBound(to: UInt8.self) + row * raster.bytesPerRow + column * 4
            return Color(r: Int(p[0]), g: Int(p[1]), b: Int(p[2]))
        }

        // A small square glyph separated by a wide blank column is often a toolbar icon.
        func excludingLeadingIcon(in rect: CGRect) -> CGRect? {
            let h = rect.height
            guard rect.width > 4 * h, h * scaleY >= 10 else { return nil }
            let paper = pixel(rect.minX, rect.minY - 1 / scaleY)
            var first: CGFloat?, last: CGFloat?
            for x in stride(from: rect.minX, to: rect.minX + h * 2.3, by: 1 / scaleX) {
                let visible = stride(from: rect.minY, to: rect.maxY, by: 1 / scaleY).contains {
                    paper.distance(to: pixel(x, $0)) > 32
                }
                guard visible else { continue }
                if let first, let last, x - last > h * 0.46,
                   last - first >= h * 0.55, last - first <= h * 1.25 {
                    return CGRect(x: x, y: rect.minY, width: rect.maxX - x, height: h)
                }
                if first == nil { first = x }
                last = x
            }
            return nil
        }

        func colors(in rect: CGRect, erasing boxes: [CGRect]) -> (background: Color, ink: Color, heavy: Bool)? {
            var histogram: [Int: Int] = [:]
            var samples: [Color] = []
            let strideX = max(1 / scaleX, rect.width / 96)
            let strideY = max(1 / scaleY, rect.height / 48)
            for y in stride(from: rect.minY, to: rect.maxY, by: strideY) {
                for x in stride(from: rect.minX, to: rect.maxX, by: strideX) {
                    let color = pixel(x, y)
                    histogram[color.bucket, default: 0] += 1
                    samples.append(color)
                }
            }
            guard let common = histogram.max(by: { $0.value < $1.value })?.key,
                  var paper = samples.first(where: { $0.bucket == common }) else { return nil }
            var flatRim = false
            for box in boxes {
                var rim: [Color] = []
                rim.reserveCapacity(128)
                for i in 0 ..< 32 {
                    let x = box.minX + (CGFloat(i) + 0.5) / 32 * box.width
                    let y = box.minY + (CGFloat(i) + 0.5) / 32 * box.height
                    rim.append(contentsOf: [pixel(x, box.minY), pixel(x, box.maxY), pixel(box.minX, y), pixel(box.maxX, y)])
                }
                // Dense, bold labels can contain more foreground than background.
                if boxes.count == 1, rim.count(where: { paper.distance(to: $0) <= 8 }) >= 122 {
                    flatRim = true
                } else if boxes.count == 1 {
                    let edge = Color(r: rim.map(\.r).sorted()[64], g: rim.map(\.g).sorted()[64],
                                     b: rim.map(\.b).sorted()[64])
                    if rim.count(where: { edge.distance(to: $0) <= 8 }) >= 122 {
                        paper = edge
                        flatRim = true
                    }
                }
                guard rim.count(where: { paper.distance(to: $0) <= 18 }) >= 87 else { return nil }
            }
            var near = 0, ink = paper, contrast = 0
            for sample in samples {
                let distance = paper.distance(to: sample)
                if distance <= 12 { near += 1 }
                if distance > contrast { ink = sample; contrast = distance }
            }
            guard contrast >= 36 else { return nil }
            let dense = near * 100 < samples.count * 43
            if dense {
                guard flatRim, near * 100 >= samples.count * 25, contrast >= 80,
                      samples.allSatisfy({ sample in
                          let r = sample.r - paper.r, g = sample.g - paper.g, b = sample.b - paper.b
                          return max(r, g, b) - min(r, g, b) <= 30
                      }) else { return nil }
            }
            let solid = samples.count { paper.distance(to: $0) * 4 > contrast * 3 }
            return (paper, ink, dense || solid * 100 > samples.count * 27)
        }

        // Only borrow contiguous blank rows. Neighbours share the gap, and the erase mask never grows.
        func wrappingArea(for rect: CGRect, height: CGFloat, background: Color,
                          avoiding neighbours: [CGRect], canvas: CGRect) -> CGRect {
            var above = min(height * 1.5, rect.minY)
            var below = min(height * 1.5, canvas.maxY - rect.maxY)
            for other in neighbours where other.minX < rect.maxX && other.maxX > rect.minX {
                if other.maxY <= rect.minY { above = min(above, (rect.minY - other.maxY) / 2) }
                if other.minY >= rect.maxY { below = min(below, (other.minY - rect.maxY) / 2) }
            }
            let (up, down) = margins(around: rect, horizontal: false, limits: (above, below),
                                     height: height, background: background)
            return CGRect(x: rect.minX, y: rect.minY - up, width: rect.width, height: rect.height + up + down)
        }

        func availableSpace(around rect: CGRect, height: CGFloat, background: Color, canvas: CGRect)
            -> (left: CGFloat, right: CGFloat) {
            let limits = (min(height * 14, rect.minX), min(height * 14, canvas.maxX - rect.maxX))
            return margins(around: rect, horizontal: true, limits: limits, height: height, background: background)
        }

        // Walk whole rows or columns of the bounded sample so a thin divider stops the expansion.
        private func margins(around rect: CGRect, horizontal: Bool, limits: (CGFloat, CGFloat),
                             height: CGFloat, background: Color) -> (CGFloat, CGFloat) {
            let scale = horizontal ? scaleX : scaleY
            let start = horizontal ? rect.minX : rect.minY
            let end = horizontal ? rect.maxX : rect.maxY
            let length = horizontal ? raster.width : raster.height
            let first = max(0, Int(horizontal ? rect.minY * scaleY : rect.minX * scaleX))
            let last = min(horizontal ? raster.height : raster.width,
                           Int(ceil(horizontal ? rect.maxY * scaleY : rect.maxX * scaleX)))
            let step = horizontal ? 4 : raster.bytesPerRow
            let crossStep = horizontal ? raster.bytesPerRow : 4
            let bytes = raster.data!.assumingMemoryBound(to: UInt8.self)
            let padding = max(1, height * 0.12)
            func margin(_ edge: CGFloat, direction: Int, limit: CGFloat) -> CGFloat {
                var position = direction > 0 ? Int(ceil(edge * scale)) : Int(floor(edge * scale)) - 1
                while position >= 0 && position < length {
                    let boundary = direction > 0 ? position : position + 1
                    let distance = abs(CGFloat(boundary) / scale - edge)
                    if distance >= limit { break }
                    var offset = position * step + first * crossStep
                    for _ in first ..< last {
                        let pixel = Color(r: Int(bytes[offset]), g: Int(bytes[offset + 1]), b: Int(bytes[offset + 2]))
                        if background.distance(to: pixel) > 10 { return max(0, distance - padding) }
                        offset += crossStep
                    }
                    position += direction
                }
                return max(0, limit - padding)
            }
            return (margin(start, direction: -1, limit: limits.0), margin(end, direction: 1, limit: limits.1))
        }
    }
}
