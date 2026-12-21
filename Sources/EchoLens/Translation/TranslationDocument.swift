import Foundation
import UniformTypeIdentifiers

enum TranslationDocumentFormat: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case pdf, docx, doc, rtf, md, txt, srt, vtt, ass

    static let supportedFileExtensions: [String] = [
        "pdf", "docx", "doc", "rtf", "md", "markdown", "txt", "srt", "vtt", "ass", "ssa"
    ]

    var id: String { rawValue }

    init?(fileExtension ext: String) {
        let normalized = ext
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch normalized {
        case "pdf": self = .pdf
        case "docx": self = .docx
        case "doc": self = .doc
        case "rtf": self = .rtf
        case "md", "markdown": self = .md
        case "txt", "text": self = .txt
        case "srt": self = .srt
        case "vtt", "webvtt": self = .vtt
        case "ass", "ssa": self = .ass
        default: return nil
        }
    }

    var badgeTitle: String {
        switch self {
        case .pdf: return "PDF"
        case .docx: return "DOCX"
        case .doc: return "DOC"
        case .rtf: return "RTF"
        case .md: return "MD"
        case .txt: return "TXT"
        case .srt: return "SRT"
        case .vtt: return "VTT"
        case .ass: return "ASS"
        }
    }

    var isSubtitle: Bool {
        switch self {
        case .srt, .vtt, .ass: return true
        default: return false
        }
    }

    var isBinaryContainer: Bool {
        switch self {
        case .pdf, .docx, .doc, .rtf: return true
        default: return false
        }
    }

    var maximumFileBytes: Int {
        isBinaryContainer ? 30 * 1_024 * 1_024 : 10 * 1_024 * 1_024
    }

    var defaultExportFormat: Self {
        self == .doc ? .docx : self
    }

    var supportedExportFormats: [Self] {
        switch self {
        case .pdf:
            return [.pdf, .docx, .md, .txt]
        case .docx:
            return [.docx, .pdf, .md, .txt]
        case .doc:
            return [.docx, .rtf, .pdf, .md, .txt]
        case .rtf:
            return [.rtf, .docx, .pdf, .md, .txt]
        case .md:
            return [.md, .pdf, .docx, .txt]
        case .txt:
            return [.txt, .pdf, .docx, .md]
        case .srt:
            return [.srt]
        case .vtt:
            return [.vtt]
        case .ass:
            return [.ass]
        }
    }

    func exportMenuTitle(sourceFormat: Self, originalExtension: String? = nil) -> String {
        switch self {
        case .pdf:
            return "PDF (.pdf)"
        case .docx:
            return "Word (.docx)"
        case .doc:
            return "Word (.doc)"
        case .rtf:
            return "RTF (.rtf)"
        case .md:
            return "Markdown (.md)"
        case .txt:
            return L10n.tr("纯文本 (.txt)")
        case .srt:
            return "SRT (.srt)"
        case .vtt:
            return "WebVTT (.vtt)"
        case .ass:
            let ext = (originalExtension?.lowercased() == "ssa") ? "ssa" : "ass"
            return "\(ext.uppercased()) (.\(ext))"
        }
    }

    func preferredFileExtension(originalExtension: String? = nil) -> String {
        if let orig = originalExtension?.lowercased() {
            if self == .ass && orig == "ssa" { return "ssa" }
            if self == .md && orig == "markdown" { return "markdown" }
        }
        return rawValue
    }

    var contentType: UTType {
        switch self {
        case .pdf:
            return .pdf
        case .rtf:
            return .rtf
        case .txt:
            return .plainText
        default:
            return UTType(filenameExtension: rawValue) ?? .data
        }
    }

    static var allowedOpenContentTypes: [UTType] {
        var types: [UTType] = [.pdf, .rtf, .plainText]
        for ext in supportedFileExtensions {
            if let ut = UTType(filenameExtension: ext), !types.contains(ut) {
                types.append(ut)
            }
        }
        return types
    }
}

enum DocumentOutputLayout: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case translationOnly
    case bilingualTranslationFirst
    case bilingualOriginalFirst

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .translationOnly:
            return L10n.tr("仅译文")
        case .bilingualTranslationFirst:
            return L10n.tr("译文在上")
        case .bilingualOriginalFirst:
            return L10n.tr("原文在上")
        }
    }

    var compactDisplayName: String {
        displayName
    }

    var isBilingual: Bool {
        self != .translationOnly
    }
}

enum TranslationDocument {
    static func languageSample(_ original: String, format: TranslationDocumentFormat) -> String {
        let lines = normalized(original).components(separatedBy: "\n")
        let samples: [String]
        switch format {
        case .srt:
            samples = lines.filter { !$0.contains(" --> ") && Int($0) == nil }
        case .txt, .pdf, .docx, .doc, .rtf:
            samples = lines
        case .md:
            var startIndex = 0
            if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
               let closeIndex = lines.dropFirst().firstIndex(where: {
                   let t = $0.trimmingCharacters(in: .whitespaces)
                   return t == "---" || t == "..."
               }) {
                startIndex = lines.index(after: closeIndex)
            }
            var filtered: [String] = []
            var fence: (marker: Character, count: Int)?
            for line in lines[startIndex...] {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if updateFence(&fence, trimmed: trimmed) || fence != nil {
                    continue
                }
                filtered.append(line)
            }
            samples = filtered
        case .vtt, .ass:
            if let ast = try? TranslationDocumentAST.parse(text: original, format: format) {
                return ast.languageSample(maxCharacters: 800)
            }
            samples = lines
        }
        return String(samples.joined(separator: "\n").prefix(800))
    }

    static func translate(
        _ original: String,
        format: TranslationDocumentFormat,
        translate: (String) async throws -> String
    ) async throws -> String {
        if format == .vtt || format == .ass {
            var ast = try TranslationDocumentAST.parse(text: original, format: format)
            for idx in ast.segments.indices {
                try Task.checkCancellation()
                let translated = try await translatePassages(ast.segments[idx].sourceText, translate: translate)
                ast.applyEngineTranslation(translated, forSegmentID: ast.segments[idx].id)
            }
            return try ast.exportString(as: format, layout: .translationOnly)
        }

        let lineEnding = original.contains("\r\n") ? "\r\n" : "\n"
        let lines = normalized(original).components(separatedBy: "\n")
        var output: [String] = []
        var paragraph: [String] = []
        var fence: (marker: Character, count: Int)?

        func flush() async throws {
            guard !paragraph.isEmpty else { return }
            let block = paragraph
            paragraph.removeAll(keepingCapacity: true)
            if format == .srt {
                guard let timeIndex = block.firstIndex(where: isSubtitleTime),
                      block.indices.contains(timeIndex + 1) else {
                    output.append(contentsOf: block)
                    return
                }
                output.append(contentsOf: block.prefix(through: timeIndex))
                let text = block.dropFirst(timeIndex + 1).joined(separator: "\n")
                let result = try await translatePassages(text, translate: translate)
                output.append(contentsOf: normalized(result).components(separatedBy: "\n").filter {
                    !$0.trimmingCharacters(in: .whitespaces).isEmpty
                })
            } else {
                let text = block.joined(separator: "\n")
                output.append(try await translatePassages(text, translate: translate))
            }
        }

        for line in lines {
            try Task.checkCancellation()
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if format == .md, updateFence(&fence, trimmed: trimmed) {
                try await flush()
                output.append(line)
            } else if fence != nil {
                output.append(line)
            } else if trimmed.isEmpty {
                try await flush()
                output.append(line)
            } else {
                paragraph.append(line)
            }
        }
        try await flush()
        return normalized(output.joined(separator: "\n")).replacingOccurrences(of: "\n", with: lineEnding)
    }

    static func parseFence(_ trimmed: String) -> (marker: Character, count: Int, rest: Substring)? {
        guard let marker = trimmed.first, marker == "`" || marker == "~" else { return nil }
        let end = trimmed.firstIndex(where: { $0 != marker }) ?? trimmed.endIndex
        let count = trimmed.distance(from: trimmed.startIndex, to: end)
        guard count >= 3 else { return nil }
        return (marker, count, trimmed[end...])
    }

    static func updateFence(_ fence: inout (marker: Character, count: Int)?, trimmed: String) -> Bool {
        guard let parsed = parseFence(trimmed) else { return false }
        if let open = fence {
            guard parsed.marker == open.marker, parsed.count >= open.count,
                  parsed.rest.allSatisfy({ $0.isWhitespace }) else {
                return false
            }
            fence = nil
            return true
        }
        if parsed.marker == "`", parsed.rest.contains("`") {
            return false
        }
        fence = (parsed.marker, parsed.count)
        return true
    }

    static func splitLongPassage(_ text: String, maxChunkLength: Int = 1_200) -> [String] {
        var chunks: [String] = []
        var remainder = text[...]
        while !remainder.isEmpty {
            let limit = remainder.index(remainder.startIndex, offsetBy: maxChunkLength, limitedBy: remainder.endIndex)
                ?? remainder.endIndex
            var end = limit
            if limit < remainder.endIndex {
                let window = remainder[..<limit]
                let minOffset = min(500, maxChunkLength / 2)
                let minSplit = remainder.index(remainder.startIndex, offsetBy: minOffset, limitedBy: limit) ?? remainder.startIndex
                let candidateRange = window[minSplit...]
                if let delimiter = candidateRange.lastIndex(where: { $0.isWhitespace })
                    ?? candidateRange.lastIndex(where: { "。\n！？".contains($0) })
                    ?? candidateRange.lastIndex(where: { "；，、".contains($0) }) {
                    end = remainder.index(after: delimiter)
                }
            }
            let chunk = remainder[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !chunk.isEmpty {
                chunks.append(chunk)
            }
            remainder = remainder[end...]
        }
        return chunks
    }

    private static func translatePassages(_ text: String, translate: (String) async throws -> String) async throws -> String {
        var translated: [String] = []
        for chunk in splitLongPassage(text, maxChunkLength: 1_200) {
            try Task.checkCancellation()
            translated.append(try await translate(chunk))
        }
        return translated.joined(separator: "\n")
    }

    static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    static func isSubtitleTime(_ line: String) -> Bool {
        line.range(
            of: #"^\s*\d+:\d{2}:\d{2}[,.]\d{3}\s+-->\s+\d+:\d{2}:\d{2}[,.]\d{3}"#,
            options: .regularExpression
        ) != nil
    }
}
