import SwiftUI
import Testing
@testable import EchoLens

@MainActor
struct DocumentReadingTests {
    @Test func layoutAdaptsToWindowAndReadingSize() {
        #expect(DocumentReadingMode.parallel.resolved(width: 1180, hasTranslation: true, fontSize: 17) == .parallel)
        #expect(DocumentReadingMode.parallel.resolved(width: 790, hasTranslation: true, fontSize: 17) == .interleaved)
        #expect(DocumentReadingMode.parallel.resolved(width: 950, hasTranslation: true, fontSize: 22) == .interleaved)
        #expect(DocumentReadingMode.translation.resolved(width: 720, hasTranslation: true, fontSize: 20) == .translation)
        #expect(DocumentReadingMode.translation.resolved(width: 720, hasTranslation: false, fontSize: 20) == .original)
    }

    @Test func readingEndFollowsTheViewportEvenWhenSeveralParagraphsFit() {
        var geometry = ScrollGeometry(
            contentOffset: CGPoint(x: 0, y: 350), contentSize: CGSize(width: 800, height: 1000),
            contentInsets: EdgeInsets(top: 42, leading: 0, bottom: 16, trailing: 0),
            containerSize: CGSize(width: 800, height: 600)
        )
        #expect(!DocumentReader.isAtEnd(geometry))
        geometry.contentOffset.y = 351.5
        #expect(DocumentReader.isAtEnd(geometry))
        geometry.contentOffset.y = 416
        #expect(DocumentReader.isAtEnd(geometry))
        geometry.contentSize.height += 32
        #expect(DocumentReader.isAtEnd(geometry))
        geometry.contentOffset.y = 460
        #expect(DocumentReader.isAtEnd(geometry))
        geometry.contentOffset.y = -42
        #expect(!DocumentReader.isAtEnd(geometry))
        geometry.contentSize.height = 500
        #expect(DocumentReader.isAtEnd(geometry))
        geometry.contentSize.height = 0
        #expect(!DocumentReader.isAtEnd(geometry))
    }

    @Test func readingStylesPreserveExportAndHighlightEveryMatch() throws {
        let raw = "**Rain** and `RAIN` [报告](https://example.org)"
        let rendered = DocumentProse.render(raw, markdown: true, query: "rain")
        #expect(String(rendered.characters) == "Rain and RAIN 报告")
        #expect(rendered.runs.allSatisfy { $0.link == nil })
        #expect(rendered.runs.filter { $0.backgroundColor != nil }.count == 2)
        #expect(String(DocumentProse.render(raw, markdown: false, query: "").characters) == raw)
        var ast = try TranslationDocumentAST.parse(text: raw, format: .md)
        ast.applyEngineTranslation("雨", forSegmentID: 0)
        #expect(try ast.exportString(layout: .bilingualOriginalFirst).contains(raw))
    }

    @Test func caretUsesTheClickedCharacterInTheEditableTranslation() {
        let plain = "A quiet 🚢 crossing.\n第二行靠岸。"
        let offset = (plain as NSString).range(of: "靠岸").location
        #expect(DocumentProse.sourceOffset(offset, displayed: plain, source: plain) == offset)
        #expect(DocumentProse.sourceOffset(0, displayed: plain, source: plain) == 0)
        #expect(DocumentProse.sourceOffset(0, displayed: "", source: plain) == plain.utf16.count)

        let source = "第一滴**雨**落在了我 `笔记本` 上唯一的[空白](https://example.org)方格里。"
        let rendered = String(DocumentProse.render(source, markdown: true, query: "").characters)
        for character in ["雨", "记", "唯", "白", "格"] {
            let clicked = (rendered as NSString).range(of: character).location
            let expected = (source as NSString).range(of: character).location
            #expect(DocumentProse.sourceOffset(clicked, displayed: rendered, source: source) == expected)
        }
    }

    @Test func reviewFindsNewlyIntroducedIssuesWithoutReordering() async throws {
        var first = TranslationSegment(id: 9, ordinal: 1, sourceText: "12%", translatedText: "12%", kind: .paragraph)
        let last = TranslationSegment(id: 5, ordinal: 2, sourceText: "13%", translatedText: "15%", kind: .paragraph)
        var review = try await DocumentReview.scan([first, last])
        first.translatedText = "11%"
        review.recheck(first)
        #expect(review.flagged.map(\.id) == [9, 5])
        first.translatedText = "12%"
        review.recheck(first)
        #expect(review.flagged.map(\.id) == [5])
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["ECHOLENS_LOCAL_PROBE"] == "1"))
    func installedEnglishDocumentRoundtrip() async throws {
        guard await AppleTranslator.status(from: .english, to: .chinese) == .installed else {
            print("Local document benchmark skipped, no language pair installed")
            return
        }
        let ast = try TranslationDocumentAST.parse(
            text: "# At the pier\n\nThe ferry will arrive in ten minutes.\n\nPlease keep your ticket.",
            format: .md
        )
        let result = try await BatchDocumentTranslator().translate(
            ast: ast, from: .english, to: .chinese, backend: AppleBatchTranslationBackend()
        )
        #expect(result.ast.segments.count == 3)
        #expect(result.ast.segments.allSatisfy { $0.translatedText?.isEmpty == false })
        let text = try result.ast.exportString(layout: .bilingualOriginalFirst)
        #expect(text.contains("Please keep your ticket."))
        #expect(text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) })
        print("Local document benchmark: \(text)")
    }
}
