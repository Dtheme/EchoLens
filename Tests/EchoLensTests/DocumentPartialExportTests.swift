import Foundation
import PDFKit
import Testing
@testable import EchoLens

struct DocumentPartialExportTests {
    @Test(arguments: DocumentOutputLayout.allCases)
    func subtitlesKeepUntranslatedCuesIntact(_ layout: DocumentOutputLayout) throws {
        let samples: [(TranslationDocumentFormat, String, String)] = [
            (.srt, "1\r\n00:00:00,000 --> 00:00:01,000\r\nEcho\r\n\r\n",
             "2\r\n00:00:01,000 --> 00:00:02,000\r\n<i>Pending</i>\r\nline two"),
            (.vtt, "WEBVTT\n\n00:00.000 --> 00:01.000\nEcho\n\n",
             "00:01.000 --> 00:02.000 align:start\n<v Alice>Pending\nline two</v>"),
            (.ass, "[Events]\nFormat: Start, End, Text\nDialogue: 0:00:00.00,0:00:01.00,Echo\n",
             #"Dialogue: 0:00:01.00,0:00:02.00,{\an8}Pending\hline\ntwo"#)
        ]
        for (format, first, pending) in samples {
            var ast = try TranslationDocumentAST.parse(text: first + pending, format: format)
            try #require(ast.segments.count == 2)
            ast.applyEngineTranslation("Echo", forSegmentID: 0)
            let output = try ast.exportString(layout: layout)
            #expect(output.hasSuffix(pending))
            #expect(output.components(separatedBy: "Pending").count == 2)
            #expect(output.components(separatedBy: "Echo").count == (layout.isBilingual ? 3 : 2))
        }
    }

    @Test(arguments: DocumentOutputLayout.allCases)
    func markdownAndTextRetainMissingPartsOfSplitParagraphsAndTables(_ layout: DocumentOutputLayout) throws {
        let paragraph = String(repeating: "X", count: 1_200) + "PendingTail"
        let markdown = "# Heading\n\n\(paragraph)\n\n| Left | PendingCell |\n\n> PendingQuote"
        var ast = try TranslationDocumentAST.parse(text: markdown, format: .md)
        try #require(ast.segments.count == 6)
        ast.applyEngineTranslation("Heading", forSegmentID: 0)
        ast.applyEngineTranslation("Translated", forSegmentID: 1)
        ast.updateUserTranslation("Edited", forSegmentID: 3)
        ast.applyEngineTranslation(" \t", forSegmentID: 5)
        for format in [TranslationDocumentFormat.md, .txt] {
            let output = try ast.exportString(as: format, layout: layout)
            for marker in ["PendingTail", "PendingCell", "PendingQuote", "Translated", "Edited"] {
                #expect(output.components(separatedBy: marker).count == 2)
            }
            #expect(output.components(separatedBy: "Heading").count == (layout.isBilingual ? 3 : 2))
            if format == .md {
                #expect(output.contains("> PendingQuote"))
                #expect(output.contains("| PendingCell |"))
            }
        }
    }

    @Test(arguments: DocumentOutputLayout.allCases)
    func richTextAndPDFDistinguishIdenticalTranslationsFromMissingOnes(_ layout: DocumentOutputLayout) async throws {
        var ast = try TranslationDocumentAST.parse(text: "Echo\n\nPending", format: .rtf)
        ast.applyEngineTranslation("Echo", forSegmentID: 0)
        let expected = layout.isBilingual ? ["Echo", "Echo", "Pending"] : ["Echo", "Pending"]
        for format in [TranslationDocumentFormat.rtf, .docx] {
            let data = try ast.exportData(as: format, layout: layout)
            let parsed = try await TranslationDocumentAST.parse(data: data, format: format)
            #expect(parsed.segments.map(\.sourceText) == expected)
        }
        let original = try ast.exportData(as: .docx, layout: .translationOnly)
        var docx = try await TranslationDocumentAST.parse(data: original, format: .docx)
        docx.applyEngineTranslation("Echo", forSegmentID: 0)
        let native = try docx.exportData(as: .docx, layout: layout)
        let parsed = try await TranslationDocumentAST.parse(data: native, format: .docx)
        #expect(parsed.segments.map(\.sourceText) == expected)

        let data = try ast.exportData(as: .pdf, layout: layout)
        let text = try #require(PDFDocument(data: data)?.string)
        #expect(text.components(separatedBy: "Pending").count == 2)
        #expect(text.components(separatedBy: "Echo").count == (layout.isBilingual ? 3 : 2))
    }
}
