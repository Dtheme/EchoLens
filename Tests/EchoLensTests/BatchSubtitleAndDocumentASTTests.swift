import AppKit
import CoreGraphics
import CoreText
import Foundation
import PDFKit
import Testing
@testable import EchoLens

struct BatchSubtitleAndDocumentASTTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_BENCHMARK"] == "1"))
    func batchPlanningBenchmark() {
        let inputs = (0..<50_000).map {
            TranslationSegment(id: $0, ordinal: $0 + 1, sourceText: "Subtitle text", kind: .subtitleCue)
        }
        let translator = BatchDocumentTranslator()
        var durations: [Duration] = []
        for _ in 0..<5 {
            let start = ContinuousClock.now
            let batches = translator.planBatches(for: inputs)
            durations.append(start.duration(to: .now))
            #expect(batches.count == 2_500)
            #expect(batches.last?.items.last?.globalSegmentID == 49_999)
        }
        print("Batch planning (50,000 segments, 2,500 batches) median: \(durations.sorted()[2])")
    }

    // MARK: - 1. Pure-Swift ZIP Archive (Store, Raw Deflate, UTF-8 Names, Data Descriptor, CRC32)

    @Test func pureSwiftZipRoundTripsStoreDeflateUTF8NamesAndDataDescriptors() throws {
        let xmlPayload = Data(String(repeating: "<w:p><w:r><w:t>EchoLens Studio</w:t></w:r></w:p>\n", count: 40).utf8)
        let binaryPNGHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01, 0x02, 0x03])
        let emptyData = Data()

        let original = OOXMLZipArchive(entries: [
            OOXMLZipEntry(path: "word/document.xml", data: xmlPayload, compressionMethod: .deflate),
            OOXMLZipEntry(path: "word/media/插图-01.png", data: binaryPNGHeader, compressionMethod: .store),
            OOXMLZipEntry(path: "word/empty.xml", data: emptyData, compressionMethod: .store)
        ])

        // Standard serialization
        let serializedStandard = try original.serialize()
        let unpackedStandard = try OOXMLZipArchive(data: serializedStandard)
        #expect(unpackedStandard.entries.count == 3)
        #expect(unpackedStandard.entry(at: "word/document.xml")?.data == xmlPayload)
        #expect(unpackedStandard.entry(at: "word/media/插图-01.png")?.data == binaryPNGHeader)
        #expect(unpackedStandard.entry(at: "word/empty.xml")?.data == emptyData)

        // Data Descriptor (bit 3) stream serialization
        let serializedDescriptor = try original.serialize(useDataDescriptor: true)
        let unpackedDescriptor = try OOXMLZipArchive(data: serializedDescriptor)
        #expect(unpackedDescriptor.entry(at: "word/document.xml")?.data == xmlPayload)
        #expect(unpackedDescriptor.entry(at: "word/media/插图-01.png")?.data == binaryPNGHeader)
    }

    // MARK: - 2. Real .docx Round-Trip (Translation Only: Tables, Drawings, Styles, Headers/Footers)

    @Test func docxTranslationOnlyPreservesTablesDrawingsStylesHeadersAndFooters() async throws {
        let sampleDocx = try Self.makeRichSampleDocxArchive()
        var ast = try await TranslationDocumentAST.parse(data: sampleDocx, format: .docx)

        // Expected translatable segments:
        // 0: Heading1 ("Architecture Overview")
        // 1: Styled body with inline <w:drawing> ("System diagram caption")
        // 2..5: 2x2 Table cells ("Module", "Latency", "Audio Tap", "12 ms")
        // 6: Numbered list item ("Zero timestamp drift")
        // 7: Header ("EchoLens Confidential")
        // 8: Footer ("Studio Edition")
        // Note: Pure <m:oMath> paragraph and whitespace-only paragraph must be skipped!
        #expect(ast.segments.count == 9)
        #expect(ast.segments[0].kind == .heading(level: 1))
        #expect(ast.segments[2].kind == .tableCell)
        #expect(ast.segments[6].kind == .listItem)
        #expect(ast.segments[7].kind == .header)
        #expect(ast.segments[8].kind == .footer)

        let dictionary: [String: String] = [
            "Architecture Overview": "架构总览",
            "System diagram caption": "系统架构图说明",
            "Module": "模块",
            "Latency": "延迟",
            "Audio Tap": "音频采集",
            "12 ms": "12 毫秒",
            "Zero timestamp drift": "零时间轴漂移",
            "EchoLens Confidential": "EchoLens 内部资料",
            "Studio Edition": "工作室版"
        ]
        for seg in ast.segments {
            ast.applyEngineTranslation(dictionary[seg.sourceText] ?? "译:\(seg.sourceText)", forSegmentID: seg.id)
        }

        let exportedData = try ast.exportData(as: .docx, layout: .translationOnly)
        let unpacked = try OOXMLZipArchive(data: exportedData)

        // Binary media & styles.xml must remain byte-for-byte intact
        #expect(unpacked.entry(at: "word/media/diagram.png")?.data == Data([0x89, 0x50, 0x4E, 0x47, 0xAA, 0xBB]))
        #expect(unpacked.entry(at: "word/styles.xml") != nil)

        let docXMLData = try #require(unpacked.entry(at: "word/document.xml")?.data)
        let xmlDoc = try XMLDocument(data: docXMLData, options: [.nodePreserveWhitespace])
        let xmlString = xmlDoc.xmlString

        // Verify translations replaced original text
        #expect(xmlString.contains("架构总览"))
        #expect(xmlString.contains("系统架构图说明"))
        #expect(xmlString.contains("音频采集"))
        #expect(xmlString.contains("零时间轴漂移"))
        #expect(!xmlString.contains(">Architecture Overview<"))

        // Verify <w:tbl>, <w:tc>, <w:drawing>, <m:oMath>, and bold <w:b/> are preserved
        #expect(try xmlDoc.nodes(forXPath: "//*[local-name()='tbl']").count == 1)
        #expect(try xmlDoc.nodes(forXPath: "//*[local-name()='tc']").count == 4)
        #expect(try xmlDoc.nodes(forXPath: "//*[local-name()='drawing']").count == 1)
        #expect(try xmlDoc.nodes(forXPath: "//*[local-name()='oMath']").count == 1)
        #expect(try xmlDoc.nodes(forXPath: "//*[local-name()='b']").isEmpty == false)

        // Verify header & footer XML parts were also translated
        let headerXML = String(decoding: try #require(unpacked.entry(at: "word/header1.xml")?.data), as: UTF8.self)
        let footerXML = String(decoding: try #require(unpacked.entry(at: "word/footer1.xml")?.data), as: UTF8.self)
        #expect(headerXML.contains("EchoLens 内部资料"))
        #expect(footerXML.contains("工作室版"))
    }

    // MARK: - 3. Real .docx Bilingual Mode (Cloned Siblings in Table Cells, No Duplicate <w:numPr>, Slate Color)

    @Test func docxBilingualTranslationFirstClonesSiblingsStripsDuplicateNumPrAndStylesSlateSecondary() async throws {
        let sampleDocx = try Self.makeRichSampleDocxArchive()
        var ast = try await TranslationDocumentAST.parse(data: sampleDocx, format: .docx)

        for seg in ast.segments {
            ast.applyEngineTranslation("【译】\(seg.sourceText)", forSegmentID: seg.id)
        }

        let exportedData = try ast.exportData(as: .docx, layout: .bilingualTranslationFirst)
        let unpacked = try OOXMLZipArchive(data: exportedData)
        let docXMLData = try #require(unpacked.entry(at: "word/document.xml")?.data)
        let xmlDoc = try XMLDocument(data: docXMLData, options: [.nodePreserveWhitespace])

        // 1. Every table cell <w:tc> originally had 1 <w:p>; in bilingual mode each <w:tc> must now have 2 sibling <w:p>s
        let tableCells = try xmlDoc.nodes(forXPath: "//*[local-name()='tc']")
        #expect(tableCells.count == 4)
        for cellNode in tableCells {
            let cellParagraphs = try cellNode.nodes(forXPath: "./*[local-name()='p']")
            #expect(cellParagraphs.count == 2)
            let firstText = cellParagraphs[0].stringValue ?? ""
            let secondText = cellParagraphs[1].stringValue ?? ""
            #expect(firstText.contains("【译】"))
            #expect(!secondText.contains("【译】"))
        }

        // 2. Numbered list <w:numPr> must NOT be duplicated on the cloned secondary paragraph
        let numPrNodes = try xmlDoc.nodes(forXPath: "//*[local-name()='numPr']")
        #expect(numPrNodes.count == 1)

        // 3. Embedded <w:drawing> must appear only ONCE (never duplicated on the secondary clone)
        let drawingNodes = try xmlDoc.nodes(forXPath: "//*[local-name()='drawing']")
        #expect(drawingNodes.count == 1)

        // 4. Secondary paragraphs must carry muted slate run color #5D6571
        let xmlString = xmlDoc.xmlString
        #expect(xmlString.contains("5D6571"))
    }

    // MARK: - 4. Legacy .rtf Extraction & Synthesized .docx / .rtf Cross-Export

    @Test func rtfExtractionAndCrossFormatDocxSynthesisRoundTrip() async throws {
        let mutable = NSMutableAttributedString()
        mutable.append(NSAttributedString(
            string: "Quarterly Product Roadmap\n",
            attributes: [.font: NSFont.systemFont(ofSize: 19, weight: .bold)]
        ))
        mutable.append(NSAttributedString(
            string: "We deliver studio-grade subtitle and document workflows.\n",
            attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .regular)]
        ))
        let rtfData = try #require(mutable.rtf(
            from: NSRange(location: 0, length: mutable.length),
            documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]
        ))

        var ast = try await TranslationDocumentAST.parse(data: rtfData, format: .rtf)
        #expect(ast.segments.count == 2)
        #expect(ast.segments[0].kind.isHeading)

        ast.applyEngineTranslation("季度产品路线图", forSegmentID: 0)
        ast.applyEngineTranslation("我们打造工作室级字幕与文档翻译工作流。", forSegmentID: 1)

        let exportedRTF = try ast.exportData(as: .rtf, layout: .bilingualOriginalFirst)
        let reparsedRTF = try await TranslationDocumentAST.parse(data: exportedRTF, format: .rtf)
        #expect(reparsedRTF.segments.contains { $0.sourceText.contains("季度产品路线图") })

        let synthesizedDocx = try ast.exportData(as: .docx, layout: .bilingualTranslationFirst)
        let reparsedDocx = try await TranslationDocumentAST.parse(data: synthesizedDocx, format: .docx)
        #expect(reparsedDocx.segments.contains { $0.sourceText.contains("季度产品路线图") })
        #expect(reparsedDocx.segments.contains { $0.sourceText.contains("Quarterly Product Roadmap") })
    }

    // MARK: - 5. Digital Vector PDF Round-Trip (De-Hyphenation, Page Number Filtering, Editorial PDF Export)

    @Test func digitalVectorPDFReconstructsParagraphsFiltersPageNumbersAndRendersEditorialMultiPagePDF() async throws {
        let vectorPDFData = try Self.makeTwoPageVectorPDF()
        var ast = try await TranslationDocumentAST.parse(data: vectorPDFData, format: .pdf)

        #expect(ast.pageCount == 2)
        #expect(ast.ocrPageCount == 0)
        #expect(ast.segments.allSatisfy { !$0.usedOCR })

        // Running page footers ("Page 1" and "- 2 -") must be filtered out
        let allSourceJoined = ast.segments.map { $0.sourceText }.joined(separator: "\n")
        #expect(!allSourceJoined.contains("Page 1"))
        #expect(!allSourceJoined.contains("- 2 -"))

        // Wrapped hyphenated word "trans-\nlation" on page 1 must be reconstructed as "translation"
        #expect(allSourceJoined.contains("realtime translation pipeline"))
        #expect(ast.segments.contains { $0.pageNumber == 1 })
        #expect(ast.segments.contains { $0.pageNumber == 2 })

        for seg in ast.segments {
            ast.applyEngineTranslation("精译段落 \(seg.ordinal)：支持多页排版与双语对照导出。", forSegmentID: seg.id)
        }

        // Export as Editorial Bilingual PDF and verify PDFKit loads it with extractable translated text
        let renderedPDFData = try ast.exportData(as: .pdf, layout: .bilingualTranslationFirst)
        let loadedPDF = try #require(PDFDocument(data: renderedPDFData))
        #expect(loadedPDF.pageCount >= 1)

        let extractedRenderedText = (0..<loadedPDF.pageCount)
            .compactMap { loadedPDF.page(at: $0)?.string }
            .joined(separator: "\n")
        #expect(extractedRenderedText.contains("精译段落 1"))
        #expect(extractedRenderedText.contains("1 / \(loadedPDF.pageCount)"))
    }

    // MARK: - 6. Digital 2-Column Academic PDF Reading Order

    @Test func digitalAcademicTwoColumnPDFReadsLeftColumnBeforeRightColumn() async throws {
        let twoColPDF = try Self.makeTwoColumnAcademicPDF()
        let extracted = try await PDFDocumentCodec.extract(from: twoColPDF)

        #expect(extracted.pageCount == 1)
        #expect(extracted.ocrPageCount == 0)

        let fullOrder = extracted.blocks.map { $0.text }.joined(separator: " | ")
        let leftIndex = try #require(fullOrder.range(of: "LeftAlpha")?.lowerBound)
        let rightIndex = try #require(fullOrder.range(of: "RightOmega")?.lowerBound)
        #expect(leftIndex < rightIndex)
    }

    // MARK: - 7. Scanned Raster-Image-Only PDF Automatic Vision OCR Fallback

    @Test func scannedRasterImagePDFTriggersAutomaticVisionOCRFallbackAndTranslates() async throws {
        let scannedPDFData = try Self.makeRasterImageOnlyScannedPDF(
            lines: [
                "EchoLens Optical Document Scanner",
                "Automatic Vision Recognition Fallback"
            ]
        )

        // Prove the input PDF has zero embedded vector text in PDFKit
        let rawInputPDF = try #require(PDFDocument(data: scannedPDFData))
        #expect(rawInputPDF.pageCount == 1)
        let rawVectorText = rawInputPDF.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #expect(rawVectorText.isEmpty)

        // Parse via AST -> must automatically trigger Vision OCR and mark usedOCR = true
        let ast = try await TranslationDocumentAST.parse(data: scannedPDFData, format: .pdf)
        #expect(ast.pageCount == 1)
        #expect(ast.ocrPageCount == 1)
        #expect(!ast.segments.isEmpty)
        #expect(ast.segments.allSatisfy { $0.usedOCR })

        let recognizedCombined = ast.segments.map { $0.sourceText }.joined(separator: " ")
        #expect(recognizedCombined.localizedCaseInsensitiveContains("Optical") || recognizedCombined.localizedCaseInsensitiveContains("Echo"))
        #expect(recognizedCombined.localizedCaseInsensitiveContains("Vision") || recognizedCombined.localizedCaseInsensitiveContains("Fallback"))

        // Run through BatchDocumentTranslator and export translated PDF
        let mockBackend = MockCloudBatchBackend { req in
            req.items.map { "<seg id=\"\($0.localID)\">【扫描件译文】\($0.sourceText)</seg>" }.joined(separator: "\n")
        }
        let translator = BatchDocumentTranslator(retryPolicy: .fastTest)
        let (translatedAST, _) = try await translator.translate(
            ast: ast,
            from: .english,
            to: .chinese,
            backend: mockBackend
        )
        let exportedPDF = try translatedAST.exportData(as: .pdf, layout: .translationOnly)
        let verifiedOutputPDF = try #require(PDFDocument(data: exportedPDF))
        #expect(verifiedOutputPDF.pageCount >= 1)
        #expect(verifiedOutputPDF.string?.contains("扫描件译文") == true)
    }

    // MARK: - 8. WebVTT (.vtt) Lossless AST (STYLE, NOTE, REGION, Cue Settings, <v Speaker>)

    @Test func webVTTPreservesStyleNoteCueSettingsAndExtractsVoiceSpeakerMetadata() throws {
        let vtt = """
        WEBVTT - Studio Keynote

        STYLE
        ::cue { color: #FAFAF8; }
        ::cue(v[voice="Alice"]) { color: #81CFE5; }

        NOTE Internal timing review
        Do not translate this comment block.

        REGION
        id:footer
        width:80%

        cue-intro
        00:01:08.400 --> 00:01:12.100 line:85% align:center
        <v Alice>Welcome to the architecture review.</v>

        00:01:13.000 --> 00:01:16.500 position:50%
        <v Dr. Bob>Let us inspect the pipeline.
        """

        var ast = try TranslationDocumentAST.parse(text: vtt, format: .vtt)
        #expect(ast.segments.count == 2)

        // Verify <v Speaker> was extracted as read-only metadata and stripped from sourceText
        #expect(ast.segments[0].speaker == "Alice")
        #expect(ast.segments[0].sourceText == "Welcome to the architecture review.")
        #expect(ast.segments[0].preservedTagSummary == "line:85% align:center")

        #expect(ast.segments[1].speaker == "Dr. Bob")
        #expect(ast.segments[1].sourceText == "Let us inspect the pipeline.")
        #expect(ast.segments[1].preservedTagSummary == "position:50%")

        // Verify languageSample excludes STYLE, NOTE, REGION, and WEBVTT header
        let sample = ast.languageSample()
        #expect(!sample.contains("::cue"))
        #expect(!sample.contains("Internal timing review"))

        ast.applyEngineTranslation("欢迎参加架构评审。", forSegmentID: 0)
        ast.applyEngineTranslation("让我们检查流水线。", forSegmentID: 1)

        let monoOut = try ast.exportString(as: .vtt, layout: .translationOnly)
        #expect(monoOut.contains("STYLE\n::cue { color: #FAFAF8; }"))
        #expect(monoOut.contains("NOTE Internal timing review\nDo not translate this comment block."))
        #expect(monoOut.contains("REGION\nid:footer"))
        #expect(monoOut.contains("cue-intro\n00:01:08.400 --> 00:01:12.100 line:85% align:center\n<v Alice>欢迎参加架构评审。</v>"))
        #expect(monoOut.contains("00:01:13.000 --> 00:01:16.500 position:50%\n<v Dr. Bob>让我们检查流水线。"))

        let bilingualOut = try ast.exportString(as: .vtt, layout: .bilingualTranslationFirst)
        #expect(bilingualOut.contains("<v Alice>欢迎参加架构评审。\nWelcome to the architecture review.</v>"))
    }

    // MARK: - 9. ASS / SSA Lossless AST (Dynamic Format, Commas, Override Tags, {\p1} Skip, Bilingual \N)

    @Test func assDynamicFormatColumnsCommasOverrideTagsDrawingSkipAndBilingualStyling() throws {
        #expect(TranslationDocumentFormat(fileExtension: "ssa") == .ass)
        #expect(TranslationDocumentFormat(fileExtension: "markdown") == .md)

        let ass = """
        [Script Info]
        Title: Cinema Screening
        PlayResX: 1920
        PlayResY: 1080

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour
        Style: MainTop, PingFang SC, 50, &H00FFFFFF

        [Fonts]
        fontname: custom_sub.ttf

        [Events]
        Format: Start, End, Style, Actor, Layer, Text
        Comment: 0:00:00.00,0:00:01.00,MainTop,Director,0,Director note, keep untouched!
        Dialogue: 0:00:01.00,0:00:03.00,MainTop,FX,0,{\\pos(400,300)\\p1}m 0 0 l 120 0 120 80 0 80{\\p0}
        Dialogue: 0:00:04.20,0:00:08.50,MainTop,Captain,0,{\\an8\\pos(960,980)\\fad(150,150)}Hold steady, team, wait for my signal!
        """

        var ast = try TranslationDocumentAST.parse(text: ass, format: .ass, fileExtension: "ssa")

        // Comment: and {\p1} drawing lines must be skipped; only the real Dialogue line is extracted!
        #expect(ast.segments.count == 1)
        #expect(ast.segments[0].speaker == "Captain")
        #expect(ast.segments[0].timeRangeLabel == "0:00:04.20 → 0:00:08.50")
        // Commas inside trailing Text must remain 100% intact and leading tags stripped
        #expect(ast.segments[0].sourceText == "Hold steady, team, wait for my signal!")

        ast.applyEngineTranslation("保持稳定，队员们，等我信号！", forSegmentID: 0)

        // Monolingual export
        let monoASS = try ast.exportString(as: .ass, layout: .translationOnly)
        #expect(monoASS.contains("Comment: 0:00:00.00,0:00:01.00,MainTop,Director,0,Director note, keep untouched!"))
        #expect(monoASS.contains("Dialogue: 0:00:01.00,0:00:03.00,MainTop,FX,0,{\\pos(400,300)\\p1}m 0 0 l 120 0 120 80 0 80{\\p0}"))
        #expect(monoASS.contains("Dialogue: 0:00:04.20,0:00:08.50,MainTop,Captain,0,{\\an8\\pos(960,980)\\fad(150,150)}保持稳定，队员们，等我信号！"))

        // Bilingual export: 80% of MainTop Fontsize 50 == 40 -> {\r\fs40\c&H9E958A&}
        let bilingualASS = try ast.exportString(as: .ass, layout: .bilingualTranslationFirst)
        #expect(bilingualASS.contains(
            "{\\an8\\pos(960,980)\\fad(150,150)}保持稳定，队员们，等我信号！\\N{\\r\\fs40\\c&H9E958A&}Hold steady, team, wait for my signal!"
        ))
        #expect(TranslationDocumentFormat.ass.preferredFileExtension(originalExtension: ast.originalFileExtension) == "ssa")
    }

    // MARK: - 10. SRT Bilingual Layouts & CRLF Line Endings

    @Test func srtBilingualLayoutsAndCRLFLineEndingsRoundTripLosslessly() throws {
        let srt = "1\r\n00:01:12,400 --> 00:01:15,800\r\n<i>Good evening, everyone.</i>\r\n\r\n2\r\n00:01:16,000 --> 00:01:19,200\r\nLet's begin.\r\n"
        var ast = try TranslationDocumentAST.parse(text: srt, format: .srt)
        #expect(ast.segments.count == 2)

        ast.applyEngineTranslation("<i>大家晚上好。</i>", forSegmentID: 0)
        ast.applyEngineTranslation("我们开始吧。", forSegmentID: 1)

        let transFirst = try ast.exportString(as: .srt, layout: .bilingualTranslationFirst)
        #expect(transFirst == "1\r\n00:01:12,400 --> 00:01:15,800\r\n<i>大家晚上好。</i>\r\n<i>Good evening, everyone.</i>\r\n\r\n2\r\n00:01:16,000 --> 00:01:19,200\r\n我们开始吧。\r\nLet's begin.\r\n")

        let origFirst = try ast.exportString(as: .srt, layout: .bilingualOriginalFirst)
        #expect(origFirst == "1\r\n00:01:12,400 --> 00:01:15,800\r\n<i>Good evening, everyone.</i>\r\n<i>大家晚上好。</i>\r\n\r\n2\r\n00:01:16,000 --> 00:01:19,200\r\nLet's begin.\r\n我们开始吧。\r\n")
    }

    // MARK: - 11. Markdown AST (Frontmatter, Fences, Math, Tables, Inline Post-Editing & Restore)

    @Test func markdownASTPreservesFrontmatterCodeFencesMathBlocksTablesAndInlinePostEditing() throws {
        let md = """
        ---
        title: Engine Spec
        version: 2.0
        ---

        # System Architecture

        $$
        \\mathcal{L}(\\theta) = \\sum_{i=1}^{N} \\log p(y_i | x_i)
        $$

        ````markdown
        ```swift
        let untouchedCode = 42
        ```
        ````

        | Feature | Status |
        | :--- | :---: |
        | Subtitle Sync | Ready |

        Final summary paragraph.
        """

        var ast = try TranslationDocumentAST.parse(text: md, format: .md)
        let sourceTexts = ast.segments.map { $0.sourceText }

        // Frontmatter, math block, 4-backtick code block, and table separator must NOT be in translatable segments
        #expect(!sourceTexts.contains { $0.contains("Engine Spec") })
        #expect(!sourceTexts.contains { $0.contains("\\mathcal{L}") })
        #expect(!sourceTexts.contains { $0.contains("untouchedCode") })
        #expect(!sourceTexts.contains { $0.contains(":---") })

        for seg in ast.segments {
            ast.applyEngineTranslation("初译:\(seg.sourceText)", forSegmentID: seg.id)
        }

        // Test inline post-editing and restore original translation
        let summaryID = try #require(ast.segments.last?.id)
        ast.updateUserTranslation("人工精校后的最终总结段落。", forSegmentID: summaryID)
        #expect(ast.segments[summaryID].isUserEdited)
        #expect(try ast.exportString(as: .md, layout: .translationOnly).contains("人工精校后的最终总结段落。"))

        ast.restoreEngineTranslation(forSegmentID: summaryID)
        #expect(!ast.segments[summaryID].isUserEdited)
        #expect(ast.segments[summaryID].translatedText == "初译:Final summary paragraph.")

        let exportedBilingual = try ast.exportString(as: .md, layout: .bilingualTranslationFirst)
        #expect(exportedBilingual.hasPrefix("---\ntitle: Engine Spec\nversion: 2.0\n---"))
        #expect(exportedBilingual.contains("# 初译:System Architecture\n\nSystem Architecture"))
        #expect(exportedBilingual.contains("\\mathcal{L}(\\theta)"))
        #expect(exportedBilingual.contains("let untouchedCode = 42"))
        #expect(exportedBilingual.contains("| :--- | :---: |"))
        #expect(exportedBilingual.contains("<br>"))
    }

    // MARK: - 12. BatchDocumentTranslator 4-Way Concurrency, Sliding-Window 3-Segment Context & Glossary

    @Test func batchTranslatorPassesSlidingWindow3SegmentContextSpeakerAndGlossaryConcurrently() async throws {
        let segments = (0..<10).map { idx in
            TranslationSegment(
                id: idx,
                ordinal: idx + 1,
                sourceText: "Utterance number \(idx)",
                kind: .subtitleCue,
                speaker: idx.isMultiple(of: 2) ? "Alice" : "Bob"
            )
        }

        let recorder = BatchRequestRecorder()
        let backend = MockCloudBatchBackend { request in
            await recorder.recordBatch(request)
            // Simulate out-of-order concurrent batch completion (later batches finish faster)
            if request.batchIndex == 0 {
                try await Task.sleep(for: .milliseconds(25))
            }
            return request.items.map { item in
                "<seg id=\"\(item.localID)\">译[\(item.globalSegmentID)]:\(item.sourceText)</seg>"
            }.joined(separator: "\n")
        }

        let translator = BatchDocumentTranslator(
            maxSegmentsPerBatch: 4,
            maxCharactersPerBatch: 1_600,
            contextWindowSize: 3,
            maxConcurrencyOverride: 4,
            retryPolicy: .fastTest
        )

        let report = try await translator.translateSegments(
            segments,
            from: .english,
            to: .chinese,
            glossary: "EchoLens = 回声透镜",
            backend: backend
        )

        #expect(report.batchCount == 3)
        #expect(report.tier0BatchCount == 3)
        #expect(report.tier1SalvageBatchCount == 0)
        #expect(report.tier2FallbackSegmentCount == 0)

        // Verify strict 1:1 alignment despite out-of-order concurrent completion
        #expect(report.translations.count == 10)
        for idx in 0..<10 {
            #expect(report.translations[idx] == "译[\(idx)]:Utterance number \(idx)")
        }

        let captured = await recorder.allBatches()
        #expect(captured.count == 3)

        let batch0 = try #require(captured.first { $0.batchIndex == 0 })
        let batch1 = try #require(captured.first { $0.batchIndex == 1 })
        let batch2 = try #require(captured.first { $0.batchIndex == 2 })

        // Preceding 3-segment read-only context verification
        #expect(batch0.precedingContext.isEmpty)
        #expect(batch1.precedingContext.map { $0.globalSegmentID } == [1, 2, 3])
        #expect(batch2.precedingContext.map { $0.globalSegmentID } == [5, 6, 7])

        // Glossary & speaker attributes must be injected into every batch prompt
        #expect(batch1.prompt.contains("EchoLens = 回声透镜"))
        #expect(batch1.prompt.contains("<context_readonly>"))
        #expect(batch1.prompt.contains("speaker=\"Alice\""))
    }

    // MARK: - 13. BatchDocumentTranslator Tier-1 Partial Salvage (LLM Drops <seg id="3">)

    @Test func batchTranslatorTier1PartialSalvageRetriesOnlyDroppedSegmentID3() async throws {
        let segments = (0..<5).map { idx in
            TranslationSegment(
                id: idx,
                ordinal: idx + 1,
                sourceText: "Line \(idx + 1)",
                kind: .subtitleCue
            )
        }

        let recorder = BatchRequestRecorder()
        let backend = MockCloudBatchBackend { request in
            await recorder.recordBatch(request)
            if !request.isTier1Salvage {
                // Tier 0: Deliberately drop <seg id="3">!
                return """
                <seg id="1">第一行</seg>
                <seg id="2">第二行</seg>
                <seg id="4">第四行</seg>
                <seg id="5">第五行</seg>
                """
            } else {
                // Tier 1 Salvage: Must only request ID 3!
                return "<seg id=\"3\">第三行（补救成功）</seg>"
            }
        }

        let translator = BatchDocumentTranslator(
            maxSegmentsPerBatch: 20,
            retryPolicy: .fastTest
        )
        let report = try await translator.translateSegments(
            segments,
            from: .english,
            to: .chinese,
            backend: backend
        )

        #expect(report.translations == [
            "第一行",
            "第二行",
            "第三行（补救成功）",
            "第四行",
            "第五行"
        ])
        #expect(report.tier1SalvageBatchCount == 1)
        #expect(report.tier2FallbackSegmentCount == 0)

        let requests = await recorder.allBatches()
        #expect(requests.count == 2)
        let salvageReq = try #require(requests.first { $0.isTier1Salvage })
        #expect(salvageReq.items.count == 1)
        #expect(salvageReq.items[0].localID == 3)
        #expect(salvageReq.items[0].globalSegmentID == 2)
    }

    // MARK: - 14. BatchDocumentTranslator Tier-2 Fallback + Transient HTTP 429 Jittered Backoff

    @Test func batchTranslatorTier2RecoversFromCompleteTagCorruptionAndTransient429RateLimits() async throws {
        let segments = (0..<5).map { idx in
            TranslationSegment(
                id: idx,
                ordinal: idx + 1,
                sourceText: "Clause \(idx + 1)",
                kind: .paragraph
            )
        }

        let attemptTracker = FaultInjectionCounter()
        let backend = MockCloudBatchBackend(
            onBatch: { _ in
                let callNumber = await attemptTracker.nextBatchAttempt()
                if callNumber == 1 {
                    // Simulate transient HTTP 429 rate-limit on first batch call
                    throw TranslatorError.http(429, "Too Many Requests")
                }
                // Return completely corrupted unstructured prose with zero valid <seg> tags
                return "Here is a merged summary without any XML tags at all."
            },
            onSingle: { singleReq in
                let singleAttempt = await attemptTracker.nextSingleAttempt(for: singleReq.globalSegmentID)
                if singleReq.globalSegmentID == 2 && singleAttempt == 1 {
                    // Simulate a transient network timeout during Tier-2 single-segment recovery
                    throw URLError(.timedOut)
                }
                return "单段兜底[\(singleReq.globalSegmentID + 1)]:\(singleReq.sourceText)"
            }
        )

        let translator = BatchDocumentTranslator(
            maxSegmentsPerBatch: 10,
            retryPolicy: .fastTest
        )
        let report = try await translator.translateSegments(
            segments,
            from: .english,
            to: .chinese,
            backend: backend
        )

        #expect(report.tier2FallbackSegmentCount == 5)
        #expect(report.translations == [
            "单段兜底[1]:Clause 1",
            "单段兜底[2]:Clause 2",
            "单段兜底[3]:Clause 3",
            "单段兜底[4]:Clause 4",
            "单段兜底[5]:Clause 5"
        ])
        #expect(await attemptTracker.batchAttempts() == 2)
    }

    @Test func fallbackUsesOriginalOffsetsAcrossUnevenBatchesAndSparseIDs() async throws {
        let ids = [101, 12, 43, 19, 67, 88]
        let segments = ids.enumerated().map { position, id in
            TranslationSegment(id: id, ordinal: position + 1,
                               sourceText: position == 2 ? String(repeating: "a", count: 140) : "Line \(id)",
                               kind: .subtitleCue)
        }
        let translator = BatchDocumentTranslator(maxCharactersPerBatch: 120, contextWindowSize: 2)
        #expect(translator.planBatches(for: segments).map { $0.items.count } == [2, 1, 3])
        let backend = MockCloudBatchBackend(onBatch: { request in
            guard !request.isTier1Salvage else { return "" }
            return request.items.filter { $0.localID != 2 }.map {
                "<seg id=\"\($0.localID)\">\($0.globalSegmentID)</seg>"
            }.joined()
        }, onSingle: { request in
            let expected = request.globalSegmentID == 12 ? [101] : [43, 19]
            #expect(request.precedingContext.map(\.globalSegmentID) == expected)
            return String(request.globalSegmentID)
        })
        let report = try await translator.translateSegments(segments, from: .english, to: .chinese, backend: backend)
        #expect(report.tier2FallbackSegmentCount == 2)
        #expect(report.translations == ids.map(String.init))
    }

    @Test func cancelledTranslationSkipsEvenSameLanguageProgress() async throws {
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let input = TranslationSegment(id: 0, ordinal: 1, sourceText: "Word", kind: .paragraph)
            return try await BatchDocumentTranslator().translateSegments(
                [input], from: .english, to: .english,
                backend: MockCloudBatchBackend { _ in "" },
                onProgress: { _ in Issue.record("Cancelled work must not publish progress") }
            )
        }
        await #expect(throws: CancellationError.self) { try await job.value }
    }

    @Test func standaloneASSDrawingStaysVerbatimAndMalformedStyleHasSafeFallback() throws {
        let drawing = #"Dialogue: 0:00:01.00,Main,{\p1}m 0 0 l 30 10{\p0}"#
        let text = """
        [V4+ Styles]
        Format: Name, Fontname, Fontsize
        Style: Main, PingFang SC, 1e100
        [Events]
        Format: Start, Style, Text
        \(drawing)
        Dialogue: 0:00:02.00,Main,Hello
        """
        var ast = try TranslationDocumentAST.parse(text: text, format: .ass)
        #expect(ast.segments.map(\.sourceText) == ["Hello"])
        ast.applyEngineTranslation("你好", forSegmentID: 0)
        let output = try ast.exportString(layout: .bilingualTranslationFirst)
        #expect(output.contains(drawing))
        #expect(output.contains(#"你好\N{\r\fs18"#))
    }

    @Test func compressedWordPartsMustMatchDeclaredSize() throws {
        let data = Data(repeating: 65, count: 4_096)
        let compressed = try OOXMLZipArchive.rawDeflate(data)
        for size in [data.count - 1, data.count + 1] {
            #expect(throws: OOXMLDocumentError.self) {
                try OOXMLZipArchive.rawInflate(compressed, expectedSize: size)
            }
        }
    }

    @Test func retranslationProtectsManualEditsForSameTargetOnly() throws {
        var ast = try TranslationDocumentAST.parse(text: "Sample", format: .txt)
        ast.applyEngineTranslation("样本", forSegmentID: 0)
        ast.updateUserTranslation("示例", forSegmentID: 0)
        ast.prepareForRetranslation(preservingEdits: true)
        ast.applyEngineTranslation("例子", forSegmentID: 0)
        #expect(ast.segments.first?.translatedText == "示例")
        #expect(ast.segments.first?.engineTranslatedText == "例子")
        ast.prepareForRetranslation(preservingEdits: false)
        ast.applyEngineTranslation("例", forSegmentID: 0)
        #expect(ast.segments.first?.translatedText == "例")
        #expect(ast.segments.first?.isUserEdited == false)
    }

    @Test func failedRetranslationKeepsNewExportChoice() throws {
        var ast = try TranslationDocumentAST.parse(text: "Word", format: .txt)
        ast.applyEngineTranslation("文字", forSegmentID: 0)
        let previous = DocumentTranslationView.QueuedDocument(
            url: URL(fileURLWithPath: "test.txt"), format: .txt, exportFormat: .txt,
            ast: ast, isParsing: false, completedSegments: 1, isTranslated: true
        )
        var doc = previous
        doc.ast?.prepareForRetranslation(preservingEdits: false)
        doc.completedSegments = 0
        doc.isTranslated = false
        doc.exportFormat = .pdf
        doc.restoreTranslation(from: previous)
        #expect(doc.exportFormat == .pdf)
        #expect(doc.canExport)
        #expect(doc.ast?.segments.first?.translatedText == "文字")
    }

    @Test func lateProgressAppliesItsTextWithoutMovingCounterBackwards() throws {
        let ast = try TranslationDocumentAST.parse(text: "First\n\nSecond", format: .txt)
        var doc = DocumentTranslationView.QueuedDocument(
            url: URL(fileURLWithPath: "test.txt"), format: .txt, exportFormat: .txt, ast: ast, isParsing: false
        )
        #expect(!doc.canExport)
        for id in [1, 1, 0] {
            doc.applyProgress(BatchTranslationProgress(
                completedSegments: id + 1, totalSegments: 2,
                updates: [.init(segmentID: id, translation: "译\(id)")],
                estimatedRemainingSeconds: id == 1 ? 0 : 5, tier1SalvageCount: 0, tier2FallbackCount: 0
            ))
            if id == 1 {
                // Stopping here would export just the second translation.
                #expect(doc.completedSegments == 1)
                #expect(doc.progressFraction == 0.5)
                #expect(doc.estimatedRemainingSeconds == nil)
            }
        }
        #expect(doc.progressFraction == 1)
        #expect(doc.estimatedRemainingSeconds == 0)
        #expect(doc.canExport)
        #expect(doc.ast?.segments.compactMap(\.translatedText) == ["译0", "译1"])
    }

    @Test func batchExportAvoidsCollisionsAndCancelledExportLeavesOriginalIntact() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stem = "sample" + L10n.tr("-译文")
        let existing = folder.appending(component: "\(stem).txt")
        try Data("existing".utf8).write(to: existing)
        var ast = try TranslationDocumentAST.parse(text: "Word", format: .txt)
        ast.applyEngineTranslation("文字", forSegmentID: 0)
        let doc = DocumentTranslationView.QueuedDocument(
            url: folder.appending(component: "sample.txt"), format: .txt, exportFormat: .txt,
            ast: ast, isParsing: false, completedSegments: 1, isTranslated: true
        )
        try await DocumentTranslationView.exportDocument(doc, layout: .translationOnly, to: folder, inFolder: true)
        let copy = folder.appending(component: "\(stem)-2.txt")
        #expect(try String(contentsOf: copy, encoding: .utf8) == "文字")
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await DocumentTranslationView.exportDocument(doc, layout: .translationOnly, to: existing, inFolder: false)
        }
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(try String(contentsOf: existing, encoding: .utf8) == "existing")
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }

    // MARK: - Test Fixtures & Helpers

    private static func makeRichSampleDocxArchive() throws -> Data {
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Default Extension="png" ContentType="image/png"/>
          <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
        </Types>
        """

        let rels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
        </Relationships>
        """

        let styles = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:style w:type="paragraph" w:styleId="Heading1"><w:name w:val="heading 1"/></w:style>
        </w:styles>
        """

        let header1 = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:p><w:r><w:t>EchoLens Confidential</w:t></w:r></w:p>
        </w:hdr>
        """

        let footer1 = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
          <w:p><w:r><w:t>Studio Edition</w:t></w:r></w:p>
        </w:ftr>
        """

        let documentXML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                    xmlns:m="http://schemas.openxmlformats.org/officeDocument/2006/math"
                    xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing">
          <w:body>
            <w:p>
              <w:pPr><w:pStyle w:val="Heading1"/></w:pPr>
              <w:r><w:rPr><w:b/><w:sz w:val="32"/></w:rPr><w:t>Architecture Overview</w:t></w:r>
            </w:p>
            <w:p>
              <w:r><w:drawing><wp:inline><wp:docPr id="1" name="Diagram"/></wp:inline></w:drawing></w:r>
              <w:r><w:rPr><w:b/></w:rPr><w:t>System diagram caption</w:t></w:r>
            </w:p>
            <w:p>
              <m:oMath><m:r><m:t>E=mc^2</m:t></m:r></m:oMath>
            </w:p>
            <w:p>
              <w:r><w:t>   </w:t></w:r>
            </w:p>
            <w:tbl>
              <w:tr>
                <w:tc><w:p><w:r><w:rPr><w:b/></w:rPr><w:t>Module</w:t></w:r></w:p></w:tc>
                <w:tc><w:p><w:r><w:rPr><w:b/></w:rPr><w:t>Latency</w:t></w:r></w:p></w:tc>
              </w:tr>
              <w:tr>
                <w:tc><w:p><w:r><w:t>Audio Tap</w:t></w:r></w:p></w:tc>
                <w:tc><w:p><w:r><w:t>12 ms</w:t></w:r></w:p></w:tc>
              </w:tr>
            </w:tbl>
            <w:p>
              <w:pPr><w:numPr><w:ilvl w:val="0"/><w:numId w:val="1"/></w:numPr></w:pPr>
              <w:r><w:t>Zero timestamp drift</w:t></w:r>
            </w:p>
          </w:body>
        </w:document>
        """

        let archive = OOXMLZipArchive(entries: [
            OOXMLZipEntry(path: "[Content_Types].xml", data: Data(contentTypes.utf8)),
            OOXMLZipEntry(path: "_rels/.rels", data: Data(rels.utf8)),
            OOXMLZipEntry(path: "word/styles.xml", data: Data(styles.utf8)),
            OOXMLZipEntry(path: "word/header1.xml", data: Data(header1.utf8)),
            OOXMLZipEntry(path: "word/footer1.xml", data: Data(footer1.utf8)),
            OOXMLZipEntry(path: "word/document.xml", data: Data(documentXML.utf8)),
            OOXMLZipEntry(path: "word/media/diagram.png", data: Data([0x89, 0x50, 0x4E, 0x47, 0xAA, 0xBB]), compressionMethod: .store)
        ])
        return try archive.serialize()
    }

    private static func makeTwoPageVectorPDF() throws -> Data {
        let pdfData = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: pdfData as CFMutableData))
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))

        func drawLine(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat, bold: Bool = false) {
            let font = NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
            let attr = NSAttributedString(
                string: text,
                attributes: [.font: font, .foregroundColor: NSColor.black]
            ) as CFAttributedString
            let ctLine = CTLineCreateWithAttributedString(attr)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(ctLine, ctx)
        }

        // Page 1: Heading, wrapped hyphenated paragraph ("trans-" + "lation"), second paragraph, running footer
        ctx.beginPDFPage(nil)
        drawLine("1. System Design Principles", x: 54, y: 760, size: 18, bold: true)
        drawLine("EchoLens implements a low-latency realtime trans-", x: 54, y: 716, size: 12)
        drawLine("lation pipeline for bilingual meetings and documents.", x: 54, y: 699, size: 12)
        drawLine("Second distinct paragraph separated by vertical leading.", x: 54, y: 660, size: 12)
        drawLine("Page 1", x: 280, y: 36, size: 10)
        ctx.endPDFPage()

        // Page 2: Body paragraph + "- 2 -" footer
        ctx.beginPDFPage(nil)
        drawLine("Chapter two validates bounded concurrency and self-healing alignment.", x: 54, y: 750, size: 12)
        drawLine("- 2 -", x: 282, y: 36, size: 10)
        ctx.endPDFPage()

        ctx.closePDF()
        return pdfData as Data
    }

    private static func makeTwoColumnAcademicPDF() throws -> Data {
        let pdfData = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: pdfData as CFMutableData))
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        let ctx = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))

        func drawLine(_ text: String, x: CGFloat, y: CGFloat, size: CGFloat = 11) {
            let attr = NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.systemFont(ofSize: size, weight: .regular),
                    .foregroundColor: NSColor.black
                ]
            ) as CFAttributedString
            let ctLine = CTLineCreateWithAttributedString(attr)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(ctLine, ctx)
        }

        ctx.beginPDFPage(nil)
        // Left column (x = 52)
        drawLine("LeftAlpha first column line one.", x: 52, y: 700)
        drawLine("Left column line two continues here.", x: 52, y: 683)
        drawLine("Left column line three analysis.", x: 52, y: 666)
        drawLine("Left column line four conclusion.", x: 52, y: 649)

        // Right column (x = 320) at identical vertical Y band
        drawLine("RightOmega second column line one.", x: 320, y: 700)
        drawLine("Right column line two continues.", x: 320, y: 683)
        drawLine("Right column line three evaluation.", x: 320, y: 666)
        drawLine("Right column line four summary.", x: 320, y: 649)
        ctx.endPDFPage()

        ctx.closePDF()
        return pdfData as Data
    }

    private static func makeRasterImageOnlyScannedPDF(lines: [String]) throws -> Data {
        let imgWidth = 1240
        let imgHeight = 1754
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapCtx = try #require(CGContext(
            data: nil,
            width: imgWidth,
            height: imgHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))

        bitmapCtx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        bitmapCtx.fill(CGRect(x: 0, y: 0, width: imgWidth, height: imgHeight))
        bitmapCtx.textMatrix = .identity

        let font = NSFont.systemFont(ofSize: 44, weight: .medium)
        var cursorY: CGFloat = CGFloat(imgHeight) - 220
        for line in lines {
            let attr = NSAttributedString(
                string: line,
                attributes: [.font: font, .foregroundColor: NSColor.black]
            ) as CFAttributedString
            let ctLine = CTLineCreateWithAttributedString(attr)
            bitmapCtx.textPosition = CGPoint(x: 96, y: cursorY)
            CTLineDraw(ctLine, bitmapCtx)
            cursorY -= 90
        }

        let rasterImage = try #require(bitmapCtx.makeImage())

        // Embed ONLY the raster bitmap image inside a PDFPage (zero vector text commands!)
        let pdfData = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: pdfData as CFMutableData))
        var mediaBox = CGRect(x: 0, y: 0, width: 595, height: 842)
        let pdfCtx = try #require(CGContext(consumer: consumer, mediaBox: &mediaBox, nil))
        pdfCtx.beginPDFPage(nil)
        pdfCtx.draw(rasterImage, in: mediaBox)
        pdfCtx.endPDFPage()
        pdfCtx.closePDF()

        return pdfData as Data
    }
}

// MARK: - Swift 6 Strict-Concurrency Mock Backends & Recorders

private struct MockCloudBatchBackend: BatchTranslationBackend {
    let onBatch: @Sendable (StructuredBatchRequest) async throws -> String
    let onSingle: @Sendable (SingleSegmentRequest) async throws -> String

    var supportsStructuredBatching: Bool { true }
    var defaultMaxConcurrency: Int { 4 }

    init(
        onBatch: @escaping @Sendable (StructuredBatchRequest) async throws -> String,
        onSingle: @escaping @Sendable (SingleSegmentRequest) async throws -> String = { req in
            "单段:\(req.sourceText)"
        }
    ) {
        self.onBatch = onBatch
        self.onSingle = onSingle
    }

    func translateStructuredBatch(_ request: StructuredBatchRequest) async throws -> String {
        try await onBatch(request)
    }

    func translateSingleSegment(_ request: SingleSegmentRequest) async throws -> String {
        try await onSingle(request)
    }
}

private actor BatchRequestRecorder {
    private var batches: [StructuredBatchRequest] = []

    func recordBatch(_ request: StructuredBatchRequest) {
        batches.append(request)
    }

    func allBatches() -> [StructuredBatchRequest] {
        batches
    }
}

private actor FaultInjectionCounter {
    private var totalBatchCalls = 0
    private var singleCallsBySegment: [Int: Int] = [:]

    func nextBatchAttempt() -> Int {
        totalBatchCalls += 1
        return totalBatchCalls
    }

    func nextSingleAttempt(for segmentID: Int) -> Int {
        let next = singleCallsBySegment[segmentID, default: 0] + 1
        singleCallsBySegment[segmentID] = next
        return next
    }

    func batchAttempts() -> Int {
        totalBatchCalls
    }
}
