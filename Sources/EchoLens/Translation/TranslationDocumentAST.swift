import Foundation

// MARK: - AST Segment & Block Models

enum TranslationSegmentKind: Equatable, Sendable {
    case paragraph
    case heading(level: Int)
    case tableCell
    case listItem
    case header
    case footer
    case subtitleCue

    var badgeLabel: String? {
        switch self {
        case .paragraph, .subtitleCue:
            return nil
        case .heading:
            return L10n.tr("标题")
        case .tableCell:
            return L10n.tr("表格")
        case .listItem:
            return L10n.tr("列表")
        case .header:
            return L10n.tr("页眉")
        case .footer:
            return L10n.tr("页脚")
        }
    }

    var isHeading: Bool {
        if case .heading = self { return true }
        return false
    }

    var headingLevel: Int {
        if case .heading(let level) = self { return max(1, min(6, level)) }
        return 0
    }
}

struct TranslationDocumentBlock: Equatable, Sendable {
    var sourceText: String
    var translatedText: String
    var isHeading: Bool = false
    var headingLevel: Int = 0
    var isTableCell: Bool = false
    var isListItem: Bool = false
    var pageNumber: Int?
}

struct TranslationSegment: Identifiable, Equatable, Sendable {
    let id: Int
    let ordinal: Int
    let sourceText: String
    var translatedText: String?
    var engineTranslatedText: String?
    var isUserEdited: Bool = false

    var kind: TranslationSegmentKind
    var pageNumber: Int?
    var paragraphInPage: Int?
    var usedOCR: Bool = false
    var timeRangeLabel: String?
    var speaker: String?
    var preservedTagSummary: String?

    fileprivate var nonemptyTranslation: String? {
        guard let translatedText, !translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return translatedText
    }

    var effectiveTranslation: String { nonemptyTranslation ?? sourceText }

    fileprivate func exportText(for layout: DocumentOutputLayout) -> String? {
        layout.isBilingual ? nonemptyTranslation : effectiveTranslation
    }
}

enum TranslationDocumentASTError: LocalizedError, Equatable, Sendable {
    case unsupportedFileFormat(String)
    case fileTooLarge(maxMB: Int)
    case unreadableTextEncoding
    case unsupportedExportConversion(from: TranslationDocumentFormat, to: TranslationDocumentFormat)

    var errorDescription: String? {
        switch self {
        case .unsupportedFileFormat(let ext):
            return L10n.tr("暂不支持该文件格式（.%@）。", ext)
        case .fileTooLarge(let maxMB):
            return L10n.tr("文件过大，当前格式最大支持 %@ MB。", String(maxMB))
        case .unreadableTextEncoding:
            return L10n.tr("无法识别文本编码，请使用 UTF-8 或 UTF-16 编码保存后重试。")
        case .unsupportedExportConversion(let from, let to):
            return L10n.tr("不支持从 %@ 导出为 %@。", from.badgeTitle, to.badgeTitle)
        }
    }
}

// MARK: - Unified 9-Format Translation Document AST

struct TranslationDocumentAST: Sendable {
    fileprivate enum Backing: Sendable {
        case markdownOrText(tokens: [MarkdownToken], lineEnding: String, isMarkdown: Bool)
        case srt(tokens: [SRTToken], lineEnding: String)
        case vtt(tokens: [VTTToken], lineEnding: String)
        case ass(tokens: [ASSToken], lineEnding: String)
        case docx(archiveData: Data, locations: [OOXMLParagraphLocation])
        case structuredBlocks
    }

    fileprivate enum MarkdownToken: Sendable {
        case verbatim(String)
        case paragraph(segmentIDs: [Int], prefix: String, blockquotePrefix: String?, kind: TranslationSegmentKind)
        case tableRow(cells: [TableCellSlot], hasLeadingPipe: Bool, hasTrailingPipe: Bool)

        struct TableCellSlot: Sendable {
            let rawText: String
            let segmentID: Int?
        }
    }

    fileprivate enum SRTToken: Sendable {
        case verbatim(String)
        case cue(headerLines: [String], segmentID: Int)
    }

    fileprivate enum VTTToken: Sendable {
        case verbatim(String)
        case cue(
            headerLines: [String],
            voiceOpenTag: String,
            voiceCloseTag: String,
            segmentID: Int
        )
    }

    fileprivate enum ASSToken: Sendable {
        case verbatim(String)
        case dialogue(
            fixedPrefix: String,
            leadingOverrideTags: String,
            originalText: String,
            secondaryFontSize: Int,
            segmentID: Int
        )
    }

    let sourceFormat: TranslationDocumentFormat
    let originalFileExtension: String
    var segments: [TranslationSegment]
    var pageCount: Int?
    var ocrPageCount: Int
    private let backing: Backing

    private init(
        sourceFormat: TranslationDocumentFormat,
        originalFileExtension: String,
        segments: [TranslationSegment],
        pageCount: Int? = nil,
        ocrPageCount: Int = 0,
        backing: Backing
    ) {
        self.sourceFormat = sourceFormat
        self.originalFileExtension = originalFileExtension
        self.segments = segments
        self.pageCount = pageCount
        self.ocrPageCount = ocrPageCount
        self.backing = backing
    }

    // MARK: - Entry Points (URL / Data / Text)

    @concurrent
    static func parse(url: URL) async throws -> TranslationDocumentAST {
        try Task.checkCancellation()
        let ext = url.pathExtension.lowercased()
        guard let format = TranslationDocumentFormat(fileExtension: ext) else {
            throw TranslationDocumentASTError.unsupportedFileFormat(ext)
        }

        let data = try readSecurityScopedData(from: url, maxBytes: format.maximumFileBytes)
        return try await parse(data: data, format: format, fileExtension: ext)
    }

    static func parse(
        data: Data,
        format: TranslationDocumentFormat,
        fileExtension: String? = nil
    ) async throws -> TranslationDocumentAST {
        try Task.checkCancellation()
        guard data.count <= format.maximumFileBytes else {
            throw TranslationDocumentASTError.fileTooLarge(maxMB: format.maximumFileBytes / (1_024 * 1_024))
        }
        let resolvedExt = (fileExtension?.isEmpty == false) ? fileExtension!.lowercased() : format.rawValue

        switch format {
        case .pdf:
            let extracted = try await PDFDocumentCodec.extract(from: data)
            let segments = extracted.blocks.enumerated().map { idx, block in
                TranslationSegment(
                    id: idx,
                    ordinal: idx + 1,
                    sourceText: block.text,
                    kind: block.kind,
                    pageNumber: block.pageNumber,
                    paragraphInPage: block.paragraphInPage,
                    usedOCR: block.usedOCR
                )
            }
            return TranslationDocumentAST(
                sourceFormat: .pdf,
                originalFileExtension: resolvedExt,
                segments: segments,
                pageCount: extracted.pageCount,
                ocrPageCount: extracted.ocrPageCount,
                backing: .structuredBlocks
            )

        case .docx:
            let extracted = try OOXMLDocumentCodec.extractDocx(from: data)
            let segments = extracted.paragraphs.enumerated().map { idx, loc in
                TranslationSegment(
                    id: idx,
                    ordinal: idx + 1,
                    sourceText: loc.sourceText,
                    kind: loc.kind
                )
            }
            return TranslationDocumentAST(
                sourceFormat: .docx,
                originalFileExtension: resolvedExt,
                segments: segments,
                backing: .docx(archiveData: extracted.archiveData, locations: extracted.paragraphs)
            )

        case .doc, .rtf:
            let extracted = try OOXMLDocumentCodec.extractRichText(from: data, format: format)
            let segments = extracted.paragraphs.enumerated().map { idx, para in
                TranslationSegment(
                    id: idx,
                    ordinal: idx + 1,
                    sourceText: para.text,
                    kind: para.kind
                )
            }
            return TranslationDocumentAST(
                sourceFormat: format,
                originalFileExtension: resolvedExt,
                segments: segments,
                backing: .structuredBlocks
            )

        case .md, .txt, .srt, .vtt, .ass:
            let text = try decodeText(from: data)
            return try parse(text: text, format: format, fileExtension: resolvedExt)
        }
    }

    static func parse(
        text: String,
        format: TranslationDocumentFormat,
        fileExtension: String? = nil
    ) throws -> TranslationDocumentAST {
        try Task.checkCancellation()
        let resolvedExt = (fileExtension?.isEmpty == false) ? fileExtension!.lowercased() : format.rawValue
        let cleanedBOM = text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text
        let lineEnding = cleanedBOM.contains("\r\n") ? "\r\n" : "\n"

        switch format {
        case .srt:
            return try parseSRT(cleanedBOM, lineEnding: lineEnding, fileExtension: resolvedExt)
        case .vtt:
            return try parseVTT(cleanedBOM, lineEnding: lineEnding, fileExtension: resolvedExt)
        case .ass:
            return try parseASS(cleanedBOM, lineEnding: lineEnding, fileExtension: resolvedExt)
        case .md:
            return try parseMarkdownOrText(cleanedBOM, lineEnding: lineEnding, isMarkdown: true, fileExtension: resolvedExt)
        case .txt:
            return try parseMarkdownOrText(cleanedBOM, lineEnding: lineEnding, isMarkdown: false, fileExtension: resolvedExt)
        case .pdf, .docx, .doc, .rtf:
            // Text fallback for synthetic tests
            let ast = try parseMarkdownOrText(cleanedBOM, lineEnding: lineEnding, isMarkdown: false, fileExtension: resolvedExt)
            return TranslationDocumentAST(
                sourceFormat: format,
                originalFileExtension: resolvedExt,
                segments: ast.segments,
                backing: .structuredBlocks
            )
        }
    }

    // MARK: - Language Sampling & Segment Editing

    func languageSample(maxCharacters: Int = 800) -> String {
        var collected = ""
        for segment in segments {
            let trimmed = segment.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            if !collected.isEmpty { collected += "\n" }
            collected += trimmed
            if collected.count >= maxCharacters {
                return String(collected.prefix(maxCharacters))
            }
        }
        return collected
    }

    var translatedSegmentCount: Int {
        segments.count { $0.nonemptyTranslation != nil }
    }

    var isFullyTranslated: Bool {
        !segments.isEmpty && translatedSegmentCount == segments.count
    }

    mutating func prepareForRetranslation(preservingEdits: Bool) {
        for index in segments.indices {
            segments[index].engineTranslatedText = nil
            if !preservingEdits || !segments[index].isUserEdited {
                segments[index].translatedText = nil
                segments[index].isUserEdited = false
            }
        }
    }

    mutating func applyEngineTranslation(_ text: String, forSegmentID id: Int) {
        guard segments.indices.contains(id) else { return }
        segments[id].engineTranslatedText = text
        if !segments[id].isUserEdited {
            segments[id].translatedText = text
        }
    }

    mutating func updateUserTranslation(_ text: String, forSegmentID id: Int) {
        guard segments.indices.contains(id) else { return }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        segments[id].translatedText = trimmed
        segments[id].isUserEdited = (trimmed != segments[id].engineTranslatedText)
    }

    mutating func restoreEngineTranslation(forSegmentID id: Int) {
        guard segments.indices.contains(id) else { return }
        if let engineText = segments[id].engineTranslatedText {
            segments[id].translatedText = engineText
        }
        segments[id].isUserEdited = false
    }

    // MARK: - Export & Re-Serialization

    func exportString(
        as targetFormat: TranslationDocumentFormat? = nil,
        layout: DocumentOutputLayout
    ) throws -> String {
        let format = targetFormat ?? sourceFormat.defaultExportFormat
        guard !format.isBinaryContainer else {
            throw TranslationDocumentASTError.unsupportedExportConversion(from: sourceFormat, to: format)
        }
        let data = try exportData(as: format, layout: layout)
        return String(decoding: data, as: UTF8.self)
    }

    func exportData(
        as targetFormat: TranslationDocumentFormat? = nil,
        layout: DocumentOutputLayout,
        documentTitle: String? = nil
    ) throws -> Data {
        try Task.checkCancellation()
        let target = targetFormat ?? sourceFormat.defaultExportFormat
        guard sourceFormat.supportedExportFormats.contains(target) else {
            throw TranslationDocumentASTError.unsupportedExportConversion(from: sourceFormat, to: target)
        }

        // Lossless native format serializers
        switch (backing, target) {
        case (.docx(let archiveData, let locations), .docx):
            var translations: [Int: String] = [:]
            translations.reserveCapacity(segments.count)
            for segment in segments {
                translations[segment.id] = segment.translatedText
            }
            return try OOXMLDocumentCodec.renderDocx(
                archiveData: archiveData,
                locations: locations,
                translationsByIndex: translations,
                layout: layout
            )

        case (.srt(let tokens, let lineEnding), .srt):
            return Data(renderSRT(tokens: tokens, lineEnding: lineEnding, layout: layout).utf8)

        case (.vtt(let tokens, let lineEnding), .vtt):
            return Data(renderVTT(tokens: tokens, lineEnding: lineEnding, layout: layout).utf8)

        case (.ass(let tokens, let lineEnding), .ass):
            return Data(renderASS(tokens: tokens, lineEnding: lineEnding, layout: layout).utf8)

        case (.markdownOrText(let tokens, let lineEnding, true), .md):
            return Data(renderMarkdownOrText(tokens: tokens, lineEnding: lineEnding, layout: layout).utf8)

        case (.markdownOrText(let tokens, let lineEnding, false), .txt):
            return Data(renderMarkdownOrText(tokens: tokens, lineEnding: lineEnding, layout: layout).utf8)

        default:
            break
        }

        // Cross-format document export via structured blocks
        let blocks = buildDocumentBlocks(layout: layout)
        switch target {
        case .pdf:
            return try PDFDocumentCodec.renderPDF(blocks: blocks, layout: layout, title: documentTitle)
        case .docx:
            return try OOXMLDocumentCodec.synthesizeDocx(blocks: blocks, layout: layout, title: documentTitle)
        case .rtf:
            return try OOXMLDocumentCodec.synthesizeRTF(blocks: blocks, layout: layout)
        case .md:
            return Data(renderBlocksAsMarkdown(blocks: blocks, layout: layout).utf8)
        case .txt:
            return Data(renderBlocksAsPlainText(blocks: blocks, layout: layout).utf8)
        case .doc, .srt, .vtt, .ass:
            throw TranslationDocumentASTError.unsupportedExportConversion(from: sourceFormat, to: target)
        }
    }

    func buildDocumentBlocks(layout: DocumentOutputLayout = .translationOnly) -> [TranslationDocumentBlock] {
        // Merge sub-chunked markdown/text paragraph segments back into logical blocks
        if case .markdownOrText(let tokens, _, _) = backing {
            var blocks: [TranslationDocumentBlock] = []
            for token in tokens {
                switch token {
                case .verbatim(let raw):
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        blocks.append(
                            TranslationDocumentBlock(
                                sourceText: trimmed,
                                translatedText: ""
                            )
                        )
                    }
                case .paragraph(let ids, _, _, let kind):
                    let sources = ids.compactMap { segments.indices.contains($0) ? segments[$0].sourceText : nil }
                    let translations = ids.compactMap { segments.indices.contains($0) ? segments[$0].exportText(for: layout) : nil }
                    guard !sources.isEmpty else { continue }
                    blocks.append(
                        TranslationDocumentBlock(
                            sourceText: sources.joined(separator: "\n"),
                            translatedText: translations.joined(separator: "\n"),
                            isHeading: kind.isHeading,
                            headingLevel: kind.headingLevel,
                            isListItem: kind == .listItem
                        )
                    )
                case .tableRow(let cells, _, _):
                    let sourceRow = cells.map { cell in
                        if let id = cell.segmentID, segments.indices.contains(id) {
                            return segments[id].sourceText
                        }
                        return cell.rawText
                    }.joined(separator: " | ")
                    let translations = cells.map { cell -> String? in
                        if let id = cell.segmentID, segments.indices.contains(id) {
                            return segments[id].exportText(for: layout)
                        }
                        return layout.isBilingual ? nil : cell.rawText
                    }
                    let translatedRow = translations.contains { $0 != nil }
                        ? translations.map { $0 ?? "" }.joined(separator: " | ") : ""
                    blocks.append(
                        TranslationDocumentBlock(
                            sourceText: sourceRow,
                            translatedText: translatedRow,
                            isTableCell: true
                        )
                    )
                }
            }
            return blocks
        }

        return segments.map { segment in
            TranslationDocumentBlock(
                sourceText: segment.sourceText,
                translatedText: segment.nonemptyTranslation ?? "",
                isHeading: segment.kind.isHeading,
                headingLevel: segment.kind.headingLevel,
                isTableCell: segment.kind == .tableCell,
                isListItem: segment.kind == .listItem,
                pageNumber: segment.pageNumber
            )
        }
    }

    // MARK: - .srt Parser & Renderer

    private static func parseSRT(
        _ raw: String,
        lineEnding: String,
        fileExtension: String
    ) throws -> TranslationDocumentAST {
        let lines = TranslationDocument.normalized(raw).components(separatedBy: "\n")
        var tokens: [SRTToken] = []
        var segments: [TranslationSegment] = []
        var currentBlock: [String] = []

        func flushBlock() {
            guard !currentBlock.isEmpty else { return }
            let block = currentBlock
            currentBlock.removeAll(keepingCapacity: true)

            guard let timeIdx = block.firstIndex(where: TranslationDocument.isSubtitleTime),
                  block.indices.contains(timeIdx + 1) else {
                tokens.append(.verbatim(block.joined(separator: "\n")))
                return
            }

            let headerLines = Array(block.prefix(through: timeIdx))
            let payloadLines = Array(block.dropFirst(timeIdx + 1))
            let sourceText = payloadLines.joined(separator: "\n")
            guard !sourceText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                tokens.append(.verbatim(block.joined(separator: "\n")))
                return
            }

            let cueOrdinal = headerLines.first.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
                ?? (segments.count + 1)
            let timeDisplay = formatArrowTimestamp(headerLines[timeIdx])
            let inlineTag = extractInlineTagBadge(from: sourceText)

            let segID = segments.count
            segments.append(
                TranslationSegment(
                    id: segID,
                    ordinal: cueOrdinal,
                    sourceText: sourceText,
                    kind: .subtitleCue,
                    timeRangeLabel: timeDisplay,
                    preservedTagSummary: inlineTag
                )
            )
            tokens.append(.cue(headerLines: headerLines, segmentID: segID))
        }

        for line in lines {
            try Task.checkCancellation()
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flushBlock()
                tokens.append(.verbatim(line))
            } else {
                currentBlock.append(line)
            }
        }
        flushBlock()

        return TranslationDocumentAST(
            sourceFormat: .srt,
            originalFileExtension: fileExtension,
            segments: segments,
            backing: .srt(tokens: tokens, lineEnding: lineEnding)
        )
    }

    private func renderSRT(
        tokens: [SRTToken],
        lineEnding: String,
        layout: DocumentOutputLayout
    ) -> String {
        var outputLines: [String] = []
        for token in tokens {
            switch token {
            case .verbatim(let raw):
                outputLines.append(raw)
            case .cue(let headerLines, let segmentID):
                outputLines.append(contentsOf: headerLines)
                let segment = segments[segmentID]
                guard let translated = segment.nonemptyTranslation else {
                    outputLines.append(segment.sourceText)
                    continue
                }
                switch layout {
                case .translationOnly:
                    let cleanLines = TranslationDocument.normalized(translated)
                        .components(separatedBy: "\n")
                        .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    outputLines.append(contentsOf: cleanLines)
                case .bilingualTranslationFirst:
                    outputLines.append(collapseSubtitleLine(translated))
                    outputLines.append(collapseSubtitleLine(segment.sourceText))
                case .bilingualOriginalFirst:
                    outputLines.append(collapseSubtitleLine(segment.sourceText))
                    outputLines.append(collapseSubtitleLine(translated))
                }
            }
        }
        return outputLines.joined(separator: "\n").replacingOccurrences(of: "\n", with: lineEnding)
    }

    // MARK: - .vtt (WebVTT) Parser & Renderer

    private static let vttTiming = try? NSRegularExpression(pattern:
        #"^\s*((?:\d+:)?\d{2}:\d{2}\.\d{3})\s*-->\s*((?:\d+:)?\d{2}:\d{2}\.\d{3})(.*)$"#
    )
    private static let vttVoice = try? NSRegularExpression(pattern:
        #"^(\s*<v(?:\.[^>\s]+)*\s+([^>]+)>)([\s\S]*)$"#
    )

    private static func parseVTT(
        _ raw: String,
        lineEnding: String,
        fileExtension: String
    ) throws -> TranslationDocumentAST {
        let lines = TranslationDocument.normalized(raw).components(separatedBy: "\n")
        var tokens: [VTTToken] = []
        var segments: [TranslationSegment] = []
        var currentBlock: [String] = []

        func isVerbatimVTTBlock(_ firstTrimmed: String) -> Bool {
            if firstTrimmed == "WEBVTT" || firstTrimmed.hasPrefix("WEBVTT ") || firstTrimmed.hasPrefix("WEBVTT\t") {
                return true
            }
            for keyword in ["NOTE", "STYLE", "REGION"] {
                if firstTrimmed == keyword
                    || firstTrimmed.hasPrefix(keyword + " ")
                    || firstTrimmed.hasPrefix(keyword + "\t") {
                    return true
                }
            }
            return false
        }

        func flushBlock() {
            guard !currentBlock.isEmpty else { return }
            let block = currentBlock
            currentBlock.removeAll(keepingCapacity: true)

            let firstTrimmed = block[0].trimmingCharacters(in: .whitespaces)
            if isVerbatimVTTBlock(firstTrimmed) {
                tokens.append(.verbatim(block.joined(separator: "\n")))
                return
            }

            guard let timing = parseVTTTiming(in: block), block.indices.contains(timing.index + 1) else {
                tokens.append(.verbatim(block.joined(separator: "\n")))
                return
            }

            let headerLines = Array(block.prefix(through: timing.index))
            let rawPayload = block.dropFirst(timing.index + 1).joined(separator: "\n")
            guard !rawPayload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                tokens.append(.verbatim(block.joined(separator: "\n")))
                return
            }

            let voice = extractVTTVoiceSpan(rawPayload)
            let cleanSource = voice.body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanSource.isEmpty else {
                tokens.append(.verbatim(block.joined(separator: "\n")))
                return
            }

            let segID = segments.count
            segments.append(
                TranslationSegment(
                    id: segID,
                    ordinal: segID + 1,
                    sourceText: cleanSource,
                    kind: .subtitleCue,
                    timeRangeLabel: timing.timeLabel,
                    speaker: voice.speaker,
                    preservedTagSummary: timing.settings
                )
            )
            tokens.append(
                .cue(
                    headerLines: headerLines,
                    voiceOpenTag: voice.openTag,
                    voiceCloseTag: voice.closeTag,
                    segmentID: segID
                )
            )
        }

        for line in lines {
            try Task.checkCancellation()
            if line.trimmingCharacters(in: .whitespaces).isEmpty {
                flushBlock()
                tokens.append(.verbatim(line))
            } else {
                currentBlock.append(line)
            }
        }
        flushBlock()

        return TranslationDocumentAST(
            sourceFormat: .vtt,
            originalFileExtension: fileExtension,
            segments: segments,
            backing: .vtt(tokens: tokens, lineEnding: lineEnding)
        )
    }

    private static func parseVTTTiming(in block: [String]) -> (index: Int, timeLabel: String, settings: String?)? {
        for (index, line) in block.enumerated() {
            guard let match = vttTiming?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) else { continue }
            guard let start = Range(match.range(at: 1), in: line),
                  let end = Range(match.range(at: 2), in: line),
                  let settingsRange = Range(match.range(at: 3), in: line) else {
                return (index, formatArrowTimestamp(line), nil)
            }
            let settings = line[settingsRange].trimmingCharacters(in: .whitespaces)
            return (index, "\(line[start]) → \(line[end])", settings.isEmpty ? nil : settings)
        }
        return nil
    }

    private static func extractVTTVoiceSpan(
        _ payload: String
    ) -> (openTag: String, closeTag: String, speaker: String?, body: String) {
        guard let match = vttVoice?.firstMatch(in: payload, range: NSRange(payload.startIndex..., in: payload)),
              let openRange = Range(match.range(at: 1), in: payload),
              let speakerRange = Range(match.range(at: 2), in: payload),
              let restRange = Range(match.range(at: 3), in: payload) else {
            return ("", "", nil, payload)
        }

        let openTag = String(payload[openRange])
        let speaker = payload[speakerRange].trimmingCharacters(in: .whitespacesAndNewlines)
        var body = String(payload[restRange])
        var closeTag = ""

        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedBody.lowercased().hasSuffix("</v>") {
            if let closeRange = body.range(of: "</v>", options: [.caseInsensitive, .backwards]) {
                closeTag = String(body[closeRange])
                body.removeSubrange(closeRange)
            }
        }
        return (openTag, closeTag, speaker.isEmpty ? nil : speaker, body)
    }

    private func renderVTT(
        tokens: [VTTToken],
        lineEnding: String,
        layout: DocumentOutputLayout
    ) -> String {
        var outputLines: [String] = []
        for token in tokens {
            switch token {
            case .verbatim(let raw):
                outputLines.append(raw)
            case .cue(let headerLines, let voiceOpenTag, let voiceCloseTag, let segmentID):
                outputLines.append(contentsOf: headerLines)
                let segment = segments[segmentID]
                guard let translated = segment.nonemptyTranslation else {
                    outputLines.append(voiceOpenTag + segment.sourceText + voiceCloseTag)
                    continue
                }
                switch layout {
                case .translationOnly:
                    let normalizedLines = TranslationDocument.normalized(translated)
                        .components(separatedBy: "\n")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                        .joined(separator: "\n")
                    outputLines.append("\(voiceOpenTag)\(normalizedLines)\(voiceCloseTag)")
                case .bilingualTranslationFirst:
                    let primary = collapseSubtitleLine(translated)
                    let secondary = collapseSubtitleLine(segment.sourceText)
                    outputLines.append("\(voiceOpenTag)\(primary)\n\(secondary)\(voiceCloseTag)")
                case .bilingualOriginalFirst:
                    let primary = collapseSubtitleLine(segment.sourceText)
                    let secondary = collapseSubtitleLine(translated)
                    outputLines.append("\(voiceOpenTag)\(primary)\n\(secondary)\(voiceCloseTag)")
                }
            }
        }
        return outputLines.joined(separator: "\n").replacingOccurrences(of: "\n", with: lineEnding)
    }

    // MARK: - .ass / .ssa Parser & Renderer

    private static func parseASS(
        _ raw: String,
        lineEnding: String,
        fileExtension: String
    ) throws -> TranslationDocumentAST {
        enum Section {
            case other
            case scriptInfo
            case styles
            case events
        }

        let lines = TranslationDocument.normalized(raw).components(separatedBy: "\n")
        var currentSection: Section = .other
        var playResY: Double?

        // Style parsing state
        var styleColumns: [String] = ["name", "fontname", "fontsize"]
        var styleFontSizes: [String: Double] = [:]

        // Events Format parsing state (standard 10-column default if Format line omitted)
        var eventColumns: [String] = [
            "layer", "start", "end", "style", "name", "marginl", "marginr", "marginv", "effect", "text"
        ]

        var tokens: [ASSToken] = []
        tokens.reserveCapacity(lines.count)
        var segments: [TranslationSegment] = []

        for line in lines {
            try Task.checkCancellation()
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                let header = trimmed.lowercased()
                switch header {
                case "[script info]":
                    currentSection = .scriptInfo
                case "[v4+ styles]", "[v4 styles]", "[v4+styles]":
                    currentSection = .styles
                case "[events]":
                    currentSection = .events
                default:
                    currentSection = .other
                }
                tokens.append(.verbatim(line))
                continue
            }

            switch currentSection {
            case .scriptInfo:
                if let colonIdx = trimmed.firstIndex(of: ":") {
                    let key = trimmed[..<colonIdx].trimmingCharacters(in: .whitespaces).lowercased()
                    let val = trimmed[trimmed.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
                    if key == "playresy", let resY = Double(val), resY > 0 {
                        playResY = resY
                    }
                }
                tokens.append(.verbatim(line))

            case .styles:
                if let payload = stripASSPrefix(trimmed, keyword: "Format:") {
                    let cols = payload.split(separator: ",").map {
                        $0.trimmingCharacters(in: .whitespaces).lowercased()
                    }
                    if !cols.isEmpty { styleColumns = cols }
                } else if let payload = stripASSPrefix(trimmed, keyword: "Style:") {
                    let fields = payload.split(separator: ",", omittingEmptySubsequences: false).map {
                        $0.trimmingCharacters(in: .whitespaces)
                    }
                    let nameIdx = styleColumns.firstIndex(of: "name") ?? 0
                    let sizeIdx = styleColumns.firstIndex(of: "fontsize") ?? 2
                    if fields.indices.contains(nameIdx),
                       fields.indices.contains(sizeIdx),
                       let fontSize = Double(fields[sizeIdx]), fontSize > 0 {
                        styleFontSizes[fields[nameIdx]] = fontSize
                    }
                }
                tokens.append(.verbatim(line))

            case .events:
                if let payload = stripASSPrefix(trimmed, keyword: "Format:") {
                    let cols = payload.split(separator: ",").map {
                        $0.trimmingCharacters(in: .whitespaces).lowercased()
                    }
                    if cols.count >= 2 {
                        eventColumns = cols
                    }
                    tokens.append(.verbatim(line))
                    continue
                }

                // Preserve Comment:, Picture:, Sound:, Movie:, Command:, and blank lines byte-for-byte
                guard isASSDialogueLine(line),
                      let split = splitASSDialogueLine(line, columnCount: eventColumns.count) else {
                    tokens.append(.verbatim(line))
                    continue
                }

                // Skip ASS vector drawing commands ({\p1}...{\p0})
                if isASSVectorDrawing(split.rawText) {
                    tokens.append(.verbatim(line))
                    continue
                }

                let tagExtraction = splitASSLeadingOverrideTags(split.rawText)
                let cleanSource = decodeASSDialogueBody(tagExtraction.remainder)
                guard !cleanSource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    tokens.append(.verbatim(line))
                    continue
                }

                // Dynamic column metadata lookup
                let startIdx = eventColumns.firstIndex(of: "start")
                let endIdx = eventColumns.firstIndex(of: "end")
                let styleIdx = eventColumns.firstIndex(of: "style")
                let speakerIdx = eventColumns.firstIndex(of: "name") ?? eventColumns.firstIndex(of: "actor")

                let startVal = startIdx.flatMap { split.fields.indices.contains($0) ? split.fields[$0] : nil }
                let endVal = endIdx.flatMap { split.fields.indices.contains($0) ? split.fields[$0] : nil }
                let timeLabel: String? = if let s = startVal, let e = endVal { "\(s) → \(e)" } else { nil }

                let styleName = styleIdx.flatMap { split.fields.indices.contains($0) ? split.fields[$0] : nil } ?? "Default"
                let rawSpeaker = speakerIdx.flatMap { split.fields.indices.contains($0) ? split.fields[$0] : nil }?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let speaker = (rawSpeaker?.isEmpty == false && rawSpeaker?.lowercased() != "ntp") ? rawSpeaker : nil

                let fallbackFontSize = playResY.map { max(16.0, ($0 * 0.042).rounded()) } ?? 22.0
                let baseFontSize = styleFontSizes[styleName]
                    ?? styleFontSizes["Default"]
                    ?? styleFontSizes.values.first
                    ?? fallbackFontSize
                let secondaryFontSize = max(10, Int(exactly: (baseFontSize * 0.80).rounded()) ?? 18)

                let tagBadge = summarizeASSOverrideTag(tagExtraction.leadingTags)
                let segID = segments.count
                segments.append(
                    TranslationSegment(
                        id: segID,
                        ordinal: segID + 1,
                        sourceText: cleanSource,
                        kind: .subtitleCue,
                        timeRangeLabel: timeLabel,
                        speaker: speaker,
                        preservedTagSummary: tagBadge
                    )
                )
                tokens.append(
                    .dialogue(
                        fixedPrefix: split.fixedPrefix,
                        leadingOverrideTags: tagExtraction.leadingTags,
                        originalText: split.rawText,
                        secondaryFontSize: secondaryFontSize,
                        segmentID: segID
                    )
                )

            case .other:
                tokens.append(.verbatim(line))
            }
        }

        return TranslationDocumentAST(
            sourceFormat: .ass,
            originalFileExtension: fileExtension,
            segments: segments,
            backing: .ass(tokens: tokens, lineEnding: lineEnding)
        )
    }

    private static func stripASSPrefix(_ line: String, keyword: String) -> String? {
        guard line.count >= keyword.count else { return nil }
        let prefixEnd = line.index(line.startIndex, offsetBy: keyword.count)
        guard line[..<prefixEnd].caseInsensitiveCompare(keyword) == .orderedSame else { return nil }
        return String(line[prefixEnd...]).trimmingCharacters(in: .whitespaces)
    }

    private static func isASSDialogueLine(_ line: String) -> Bool {
        let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
        guard trimmed.count >= 9 else { return false }
        let prefixEnd = trimmed.index(trimmed.startIndex, offsetBy: 9)
        return trimmed[..<prefixEnd].caseInsensitiveCompare("Dialogue:") == .orderedSame
    }

    private static func splitASSDialogueLine(
        _ line: String,
        columnCount: Int
    ) -> (fixedPrefix: String, fields: [String], rawText: String)? {
        guard columnCount >= 2,
              let colonIdx = line.firstIndex(of: ":") else { return nil }

        let fixedCommasNeeded = columnCount - 1
        var fields: [String] = []
        fields.reserveCapacity(fixedCommasNeeded)

        var fieldStart = line.index(after: colonIdx)
        var cursor = fieldStart
        var commasFound = 0

        while cursor < line.endIndex && commasFound < fixedCommasNeeded {
            if line[cursor] == "," {
                let value = line[fieldStart..<cursor].trimmingCharacters(in: .whitespaces)
                fields.append(value)
                commasFound += 1
                fieldStart = line.index(after: cursor)
            }
            cursor = line.index(after: cursor)
        }

        guard commasFound == fixedCommasNeeded else { return nil }
        let fixedPrefix = String(line[..<fieldStart])
        let rawText = String(line[fieldStart...])
        return (fixedPrefix, fields, rawText)
    }

    private static func isASSVectorDrawing(_ rawText: String) -> Bool {
        rawText.range(of: #"\{[^}]*\\p[1-9]\d*(?:\\[^}]*)?\}"#, options: .regularExpression) != nil
    }

    private static func splitASSLeadingOverrideTags(_ rawText: String) -> (leadingTags: String, remainder: String) {
        var cursor = rawText.startIndex
        while cursor < rawText.endIndex && rawText[cursor] == "{" {
            guard let closeBrace = rawText[cursor...].firstIndex(of: "}") else { break }
            cursor = rawText.index(after: closeBrace)
        }
        return (String(rawText[..<cursor]), String(rawText[cursor...]))
    }

    private static func decodeASSDialogueBody(_ rawBody: String) -> String {
        let normalizedBreaks = rawBody
            .replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\n", with: "\n")
            .replacingOccurrences(of: "\\h", with: " ")
        // If body has only override tags and no visible characters, treat as empty
        let withoutInlineTags = normalizedBreaks.replacingOccurrences(
            of: #"\{[^}]*\}"#,
            with: "",
            options: .regularExpression
        )
        if withoutInlineTags.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return ""
        }
        return normalizedBreaks
    }

    private static func summarizeASSOverrideTag(_ tag: String) -> String? {
        guard !tag.isEmpty else { return nil }
        if tag.count <= 18 { return tag }
        if let anMatch = tag.range(of: #"\\an\d"#, options: .regularExpression) {
            return "{\(tag[anMatch])…}"
        }
        if tag.contains("\\pos(") {
            return "{\\pos…}"
        }
        return String(tag.prefix(15)) + "…}"
    }

    private func renderASS(
        tokens: [ASSToken],
        lineEnding: String,
        layout: DocumentOutputLayout
    ) -> String {
        var outputLines: [String] = []
        outputLines.reserveCapacity(tokens.count)

        for token in tokens {
            switch token {
            case .verbatim(let raw):
                outputLines.append(raw)
            case .dialogue(let fixedPrefix, let leadingTags, let originalText, let secondaryFontSize, let segmentID):
                let segment = segments[segmentID]
                guard let translated = segment.nonemptyTranslation else {
                    outputLines.append(fixedPrefix + originalText)
                    continue
                }
                let secondaryStyleTag = "{\\r\\fs\(secondaryFontSize)\\c&H9E958A&}"

                let renderedPayload: String
                switch layout {
                case .translationOnly:
                    let multiLineASS = TranslationDocument.normalized(translated)
                        .components(separatedBy: "\n")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                        .joined(separator: "\\N")
                    renderedPayload = "\(leadingTags)\(multiLineASS)"

                case .bilingualTranslationFirst:
                    let primary = collapseSubtitleLine(translated)
                    let secondary = collapseSubtitleLine(segment.sourceText)
                    renderedPayload = "\(leadingTags)\(primary)\\N\(secondaryStyleTag)\(secondary)"

                case .bilingualOriginalFirst:
                    let primary = collapseSubtitleLine(segment.sourceText)
                    let secondary = collapseSubtitleLine(translated)
                    renderedPayload = "\(leadingTags)\(primary)\\N\(secondaryStyleTag)\(secondary)"
                }

                outputLines.append(fixedPrefix + renderedPayload)
            }
        }
        return outputLines.joined(separator: "\n").replacingOccurrences(of: "\n", with: lineEnding)
    }

    // MARK: - .md & .txt Parser & Renderer

    private static func parseMarkdownOrText(
        _ raw: String,
        lineEnding: String,
        isMarkdown: Bool,
        fileExtension: String
    ) throws -> TranslationDocumentAST {
        let lines = TranslationDocument.normalized(raw).components(separatedBy: "\n")
        var tokens: [MarkdownToken] = []
        var segments: [TranslationSegment] = []

        var index = 0
        // 1. Preserve YAML Frontmatter at top of Markdown
        if isMarkdown,
           lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let closeIdx = lines.dropFirst().firstIndex(where: {
               let t = $0.trimmingCharacters(in: .whitespaces)
               return t == "---" || t == "..."
           }) {
            let frontmatter = lines[0...closeIdx].joined(separator: "\n")
            tokens.append(.verbatim(frontmatter))
            index = closeIdx + 1
        }

        var paragraphBuffer: [String] = []
        var codeFence: (marker: Character, count: Int)?
        var fenceBuffer: [String] = []
        var inMathBlock = false
        var mathBuffer: [String] = []

        func appendSegment(source: String, kind: TranslationSegmentKind) -> [Int] {
            let subChunks = TranslationDocument.splitLongPassage(source, maxChunkLength: 1_200)
            var ids: [Int] = []
            for chunk in subChunks {
                let id = segments.count
                segments.append(
                    TranslationSegment(
                        id: id,
                        ordinal: id + 1,
                        sourceText: chunk,
                        kind: kind
                    )
                )
                ids.append(id)
            }
            return ids
        }

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let blockLines = paragraphBuffer
            paragraphBuffer.removeAll(keepingCapacity: true)
            let joined = blockLines.joined(separator: "\n")

            if isMarkdown && isPureInlineCodeOrSymbolOnly(joined) {
                tokens.append(.verbatim(joined))
                return
            }

            if isMarkdown, blockLines.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).hasPrefix(">") }) {
                let stripped = blockLines.map { line -> String in
                    let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
                    guard trimmed.first == ">" else { return line }
                    let after = trimmed.dropFirst()
                    return after.first == " " ? String(after.dropFirst()) : String(after)
                }.joined(separator: "\n")
                if stripped.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    tokens.append(.verbatim(joined))
                } else {
                    let ids = appendSegment(source: stripped, kind: .paragraph)
                    tokens.append(.paragraph(segmentIDs: ids, prefix: "", blockquotePrefix: "> ", kind: .paragraph))
                }
                return
            }

            let kind: TranslationSegmentKind = isMarkdown && isMarkdownListLine(blockLines[0]) ? .listItem : .paragraph
            let ids = appendSegment(source: joined, kind: kind)
            tokens.append(.paragraph(segmentIDs: ids, prefix: "", blockquotePrefix: nil, kind: kind))
        }

        while index < lines.count {
            try Task.checkCancellation()
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            index += 1

            // Active code fence
            if isMarkdown {
                if codeFence != nil {
                    fenceBuffer.append(line)
                    if TranslationDocument.updateFence(&codeFence, trimmed: trimmed), codeFence == nil {
                        tokens.append(.verbatim(fenceBuffer.joined(separator: "\n")))
                        fenceBuffer.removeAll(keepingCapacity: true)
                    }
                    continue
                }
                if !inMathBlock, TranslationDocument.updateFence(&codeFence, trimmed: trimmed) {
                    flushParagraph()
                    fenceBuffer = [line]
                    continue
                }

                // Display math block $$ ... $$
                if inMathBlock {
                    mathBuffer.append(line)
                    if trimmed.hasSuffix("$$") {
                        tokens.append(.verbatim(mathBuffer.joined(separator: "\n")))
                        mathBuffer.removeAll(keepingCapacity: true)
                        inMathBlock = false
                    }
                    continue
                }
                if trimmed == "$$" || (trimmed.hasPrefix("$$") && !trimmed.dropFirst(2).contains("$$")) {
                    flushParagraph()
                    mathBuffer = [line]
                    inMathBlock = true
                    continue
                }
                if trimmed.hasPrefix("$$") && trimmed.hasSuffix("$$") && trimmed.count >= 4 {
                    flushParagraph()
                    tokens.append(.verbatim(line))
                    continue
                }
            }

            // Blank line
            if trimmed.isEmpty {
                flushParagraph()
                tokens.append(.verbatim(line))
                continue
            }

            if isMarkdown {
                // Horizontal rule or HTML comment line
                if isMarkdownHorizontalRule(trimmed)
                    || (trimmed.hasPrefix("<!--") && trimmed.hasSuffix("-->")) {
                    flushParagraph()
                    tokens.append(.verbatim(line))
                    continue
                }

                // Markdown table separator row (| :--- | :---: | ---: |)
                if isMarkdownTableSeparatorRow(trimmed) {
                    flushParagraph()
                    tokens.append(.verbatim(line))
                    continue
                }

                // Markdown table data row
                if isMarkdownTableDataRow(trimmed) {
                    flushParagraph()
                    let parsedRow = parseMarkdownTableRow(line, appendSegment: { cellText in
                        let id = segments.count
                        segments.append(
                            TranslationSegment(
                                id: id,
                                ordinal: id + 1,
                                sourceText: cellText,
                                kind: .tableCell
                            )
                        )
                        return id
                    })
                    tokens.append(parsedRow)
                    continue
                }

                // ATX Heading (# .. ######)
                if let heading = parseMarkdownHeading(line) {
                    flushParagraph()
                    if isPureInlineCodeOrSymbolOnly(heading.body) {
                        tokens.append(.verbatim(line))
                    } else {
                        let kind = TranslationSegmentKind.heading(level: heading.level)
                        let ids = appendSegment(source: heading.body, kind: kind)
                        tokens.append(.paragraph(segmentIDs: ids, prefix: heading.prefix, blockquotePrefix: nil, kind: kind))
                    }
                    continue
                }
            }

            paragraphBuffer.append(line)
        }

        if !fenceBuffer.isEmpty {
            tokens.append(.verbatim(fenceBuffer.joined(separator: "\n")))
        }
        if !mathBuffer.isEmpty {
            tokens.append(.verbatim(mathBuffer.joined(separator: "\n")))
        }
        flushParagraph()

        return TranslationDocumentAST(
            sourceFormat: isMarkdown ? .md : .txt,
            originalFileExtension: fileExtension,
            segments: segments,
            backing: .markdownOrText(tokens: tokens, lineEnding: lineEnding, isMarkdown: isMarkdown)
        )
    }

    private func renderMarkdownOrText(
        tokens: [MarkdownToken],
        lineEnding: String,
        layout: DocumentOutputLayout
    ) -> String {
        var output: [String] = []
        output.reserveCapacity(tokens.count)

        for token in tokens {
            switch token {
            case .verbatim(let raw):
                output.append(raw)

            case .paragraph(let ids, let prefix, let blockquotePrefix, _):
                let sourceJoined = ids.map { segments[$0].sourceText }.joined(separator: "\n")
                let translatedJoined = ids.compactMap { segments[$0].exportText(for: layout) }.joined(separator: "\n")

                func decorate(_ body: String, withHeadingPrefix: Bool) -> String {
                    let effectivePrefix = withHeadingPrefix ? prefix : ""
                    if let bq = blockquotePrefix {
                        return TranslationDocument.normalized(body)
                            .components(separatedBy: "\n")
                            .map { bq + $0 }
                            .joined(separator: "\n")
                    }
                    return effectivePrefix + body
                }

                guard !translatedJoined.isEmpty else {
                    output.append(decorate(sourceJoined, withHeadingPrefix: true))
                    continue
                }
                switch layout {
                case .translationOnly:
                    output.append(decorate(translatedJoined, withHeadingPrefix: true))
                case .bilingualTranslationFirst:
                    let primary = decorate(translatedJoined, withHeadingPrefix: true)
                    let secondary = decorate(sourceJoined, withHeadingPrefix: false)
                    let joiner = blockquotePrefix != nil ? "\n>\n" : "\n\n"
                    output.append(primary + joiner + secondary)
                case .bilingualOriginalFirst:
                    let primary = decorate(sourceJoined, withHeadingPrefix: true)
                    let secondary = decorate(translatedJoined, withHeadingPrefix: false)
                    let joiner = blockquotePrefix != nil ? "\n>\n" : "\n\n"
                    output.append(primary + joiner + secondary)
                }

            case .tableRow(let cells, let hasLeadingPipe, let hasTrailingPipe):
                let renderedCells = cells.map { cell -> String in
                    guard let id = cell.segmentID, let text = segments[id].nonemptyTranslation else { return cell.rawText }
                    let seg = segments[id]
                    let trans = collapseSubtitleLine(text)
                        .replacingOccurrences(of: "|", with: "\\|")
                    let orig = collapseSubtitleLine(seg.sourceText)
                        .replacingOccurrences(of: "|", with: "\\|")
                    switch layout {
                    case .translationOnly:
                        return " \(trans) "
                    case .bilingualTranslationFirst:
                        return " \(trans) <br> \(orig) "
                    case .bilingualOriginalFirst:
                        return " \(orig) <br> \(trans) "
                    }
                }
                let leading = hasLeadingPipe ? "|" : ""
                let trailing = hasTrailingPipe ? "|" : ""
                output.append(leading + renderedCells.joined(separator: "|") + trailing)
            }
        }

        return output.joined(separator: "\n").replacingOccurrences(of: "\n", with: lineEnding)
    }

    // MARK: - Structured Blocks -> Markdown / Plain Text Export

    private func renderBlocksAsMarkdown(
        blocks: [TranslationDocumentBlock],
        layout: DocumentOutputLayout
    ) -> String {
        var chunks: [String] = []
        chunks.reserveCapacity(blocks.count)

        for block in blocks {
            let source = block.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            let translated = block.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? source
                : block.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty || !translated.isEmpty else { continue }

            let headingHashes = block.isHeading
                ? String(repeating: "#", count: max(1, min(6, block.headingLevel == 0 ? 2 : block.headingLevel))) + " "
                : ""

            switch block.translatedText.isEmpty ? .translationOnly : layout {
            case .translationOnly:
                chunks.append(headingHashes + translated)
            case .bilingualTranslationFirst:
                let quotedSource = source.components(separatedBy: "\n").map { "> \($0)" }.joined(separator: "\n")
                chunks.append("\(headingHashes)\(translated)\n\n\(quotedSource)")
            case .bilingualOriginalFirst:
                let quotedTrans = translated.components(separatedBy: "\n").map { "> \($0)" }.joined(separator: "\n")
                chunks.append("\(headingHashes)\(source)\n\n\(quotedTrans)")
            }
        }
        return chunks.joined(separator: "\n\n") + (chunks.isEmpty ? "" : "\n")
    }

    private func renderBlocksAsPlainText(
        blocks: [TranslationDocumentBlock],
        layout: DocumentOutputLayout
    ) -> String {
        var chunks: [String] = []
        chunks.reserveCapacity(blocks.count)

        for block in blocks {
            let source = block.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            let translated = block.translatedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? source
                : block.translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !source.isEmpty || !translated.isEmpty else { continue }

            switch block.translatedText.isEmpty ? .translationOnly : layout {
            case .translationOnly:
                chunks.append(translated)
            case .bilingualTranslationFirst:
                chunks.append("\(translated)\n\(source)")
            case .bilingualOriginalFirst:
                chunks.append("\(source)\n\(translated)")
            }
        }
        return chunks.joined(separator: "\n\n") + (chunks.isEmpty ? "" : "\n")
    }

    // MARK: - Markdown / Subtitle Micro-Helpers

    private static func parseMarkdownHeading(_ line: String) -> (level: Int, prefix: String, body: String)? {
        let leadingSpaces = line.prefix(while: { $0 == " " })
        guard leadingSpaces.count <= 3 else { return nil }
        let rest = line.dropFirst(leadingSpaces.count)
        let hashes = rest.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count) else { return nil }
        let afterHashes = rest.dropFirst(hashes.count)
        guard afterHashes.first == " " || afterHashes.first == "\t" else { return nil }
        let body = afterHashes.drop(while: { $0 == " " || $0 == "\t" })
        guard !body.isEmpty else { return nil }
        let prefixEnd = line.index(line.endIndex, offsetBy: -body.count)
        return (hashes.count, String(line[..<prefixEnd]), String(body))
    }

    private static func isMarkdownHorizontalRule(_ trimmed: String) -> Bool {
        guard let marker = trimmed.first(where: { !$0.isWhitespace }),
              marker == "-" || marker == "*" || marker == "_" else { return false }
        var count = 0
        for character in trimmed where !character.isWhitespace {
            guard character == marker else { return false }
            count += 1
        }
        return count >= 3
    }

    private static func isMarkdownTableSeparatorRow(_ trimmed: String) -> Bool {
        guard trimmed.contains("|") && trimmed.contains("-") else { return false }
        return trimmed.range(
            of: #"^\|?(?:\s*:?-{2,}:?\s*\|)+\s*(?::?-{2,}:?\s*)?$"#,
            options: .regularExpression
        ) != nil
    }

    private static func isMarkdownTableDataRow(_ trimmed: String) -> Bool {
        trimmed.hasPrefix("|") && trimmed.hasSuffix("|") && trimmed.count >= 3
    }

    private static func parseMarkdownTableRow(
        _ line: String,
        appendSegment: (String) -> Int
    ) -> MarkdownToken {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let hasLeading = trimmed.hasPrefix("|")
        let hasTrailing = trimmed.hasSuffix("|")
        var inner = trimmed[...]
        if hasLeading { inner = inner.dropFirst() }
        if hasTrailing && !inner.isEmpty { inner = inner.dropLast() }

        let rawCells = inner.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        let slots = rawCells.map { rawCell -> MarkdownToken.TableCellSlot in
            let clean = rawCell.trimmingCharacters(in: .whitespaces)
            if clean.isEmpty || isPureInlineCodeOrSymbolOnly(clean) {
                return .init(rawText: rawCell, segmentID: nil)
            }
            let id = appendSegment(clean)
            return .init(rawText: rawCell, segmentID: id)
        }
        return .tableRow(cells: slots, hasLeadingPipe: hasLeading, hasTrailingPipe: hasTrailing)
    }

    private static func isMarkdownListLine(_ line: String) -> Bool {
        line.range(of: #"^\s*(?:[-*+]|\d+[.)])\s+\S"#, options: .regularExpression) != nil
    }

    private static func isPureInlineCodeOrSymbolOnly(_ text: String) -> Bool {
        var strippedCode = text
        if text.utf8.contains(UInt8(ascii: "`")) {
            strippedCode = text.replacingOccurrences(of: #"`+[^`]*`+"#, with: "", options: .regularExpression)
        }
        if strippedCode.utf8.contains(UInt8(ascii: "$")) {
            strippedCode = strippedCode.replacingOccurrences(of: #"\$\$[^$]+\$\$"#, with: "", options: .regularExpression)
        }
        return !strippedCode.unicodeScalars.contains(where: { CharacterSet.letters.contains($0) })
    }

    private static func formatArrowTimestamp(_ line: String) -> String {
        let parts = line.components(separatedBy: "-->")
        guard parts.count >= 2 else { return line.trimmingCharacters(in: .whitespaces) }
        let start = parts[0].trimmingCharacters(in: .whitespaces)
        let end = parts[1].trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: { $0.isWhitespace })
            .first.map(String.init) ?? parts[1].trimmingCharacters(in: .whitespaces)
        return "\(start) → \(end)"
    }

    private static func extractInlineTagBadge(from text: String) -> String? {
        if let braceMatch = text.range(of: #"\{\\[^}]+\}"#, options: .regularExpression) {
            return String(text[braceMatch])
        }
        if let htmlMatch = text.range(of: #"<[a-zA-Z][^>]*>"#, options: .regularExpression) {
            return String(text[htmlMatch])
        }
        return nil
    }

    private func collapseSubtitleLine(_ text: String) -> String {
        TranslationDocument.normalized(text)
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    // MARK: - File I/O & Text Encoding Detection

    private static func readSecurityScopedData(from url: URL, maxBytes: Int) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else {
            throw TranslationDocumentASTError.fileTooLarge(maxMB: maxBytes / (1_024 * 1_024))
        }
        return data
    }

    static func decodeText(from data: Data) throws -> String {
        if data.isEmpty { return "" }
        if data.starts(with: [0xEF, 0xBB, 0xBF]),
           let utf8 = String(data: data.dropFirst(3), encoding: .utf8) {
            return utf8
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if (data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])),
           let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        let gb18030Raw = CFStringConvertEncodingToNSStringEncoding(
            CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
        )
        let gbEncoding = String.Encoding(rawValue: gb18030Raw)
        if let gbText = String(data: data, encoding: gbEncoding) {
            return gbText
        }
        throw TranslationDocumentASTError.unreadableTextEncoding
    }
}
