import Testing
@testable import EchoLens

struct DocumentReadingIndexTests {
    @Test func headingLevelsAndDuplicateTitlesKeepDistinctAnchors() async throws {
        let ast = try TranslationDocumentAST.parse(text: """
        # Overview

        First section.

        ## Details

        More detail.

        ## Details
        """, format: .md)
        let index = try await DocumentReadingIndex.build(ast.segments)
        #expect(index.entries.map(\.title) == ["Overview", "Details", "Details"])
        #expect(index.entries.map(\.level) == [1, 2, 2])
        #expect(index.entries.map(\.id) == [0, 2, 4])
        #expect(index.entry(for: 3)?.segmentID == 2)
        #expect(index.entry(for: 4)?.segmentID == 4)
    }

    @Test func sparsePageSelectionUsesSegmentIDsAndVisiblePositions() async throws {
        let segments = [
            TranslationSegment(id: 7, ordinal: 8, sourceText: "One", kind: .heading(level: 1), pageNumber: 3),
            TranslationSegment(id: 12, ordinal: 13, sourceText: "Two", kind: .paragraph, pageNumber: 3),
            TranslationSegment(id: 19, ordinal: 20, sourceText: "Three", kind: .paragraph, pageNumber: 6)
        ]
        let index = try await DocumentReadingIndex.build(segments)
        #expect(index.entries.map(\.title) == [L10n.tr("第 %@ 页", "3"), L10n.tr("第 %@ 页", "6")])
        #expect(index.entries.map(\.id) == [7, 19])
        #expect(index.entry(for: 12)?.segmentID == 7)
        #expect(index.position(for: 12) == 1)
        #expect(index.firstSegment(onPage: 3) == 7)
        #expect(index.firstSegment(onPage: 4) == nil)
        #expect(index.firstSegment(onPage: 6) == 19)
        #expect(index.position(for: 0) == nil)
        #expect(index.entry(for: 0) == nil)
    }

    @Test func subtitleAnchorsUseStartMinuteAcrossSRTWebVTTAndASS() async throws {
        let labels = [
            "00:00:58,900 → 00:01:00,000",
            "00:59.900 → 01:02.000",
            "01:03.100 → 01:07.300",
            "1:01:12.45 → 1:01:14.20",
            "unavailable"
        ]
        let segments = labels.enumerated().map { id, label in
            TranslationSegment(id: id, ordinal: 8, sourceText: "Cue", kind: .subtitleCue, timeRangeLabel: label)
        }
        let index = try await DocumentReadingIndex.build(segments)
        #expect(index.entries.map(\.title) == ["00:00:00", "00:01:00", "01:01:00"])
        #expect(index.entries.map(\.segmentID) == [0, 2, 3])
        #expect(index.entry(for: 4)?.segmentID == 3)
    }

    @Test func plainTextHasRegularAnchorsAndEmptyDocumentsHaveNone() async throws {
        let empty = try await DocumentReadingIndex.build([])
        #expect(empty.entries.isEmpty)
        #expect(empty.entry(for: 0) == nil)
        let segments = (0..<101).map {
            TranslationSegment(id: $0, ordinal: $0 + 1, sourceText: "Line", kind: .paragraph)
        }
        let index = try await DocumentReadingIndex.build(segments)
        #expect(index.entries.map(\.segmentID) == [0, 50, 100])
        #expect(index.entry(for: 99)?.segmentID == 50)
        #expect(index.position(for: 100) == 100)
    }

    @Test func searchIncludesCurrentBilingualTextOnceInDocumentOrder() async throws {
        let segments = [
            TranslationSegment(id: 9, ordinal: 10, sourceText: "Echo ECHO", translatedText: "echo", kind: .paragraph),
            TranslationSegment(id: 5, ordinal: 6, sourceText: "搜索", translatedText: "Search",
                               engineTranslatedText: "Echo", isUserEdited: true, kind: .paragraph),
            TranslationSegment(id: 6, ordinal: 7, sourceText: "回声", translatedText: "An Echo", kind: .paragraph),
            TranslationSegment(id: 17, ordinal: 18, sourceText: "ECHO", kind: .paragraph)
        ]
        let english = try await DocumentReadingIndex.matches(segments, query: "  eChO\n")
        let chinese = try await DocumentReadingIndex.matches(segments, query: "搜索")
        let empty = try await DocumentReadingIndex.matches(segments, query: "\n  ")
        #expect(english == [9, 6, 17])
        #expect(chinese == [5])
        #expect(empty.isEmpty)
    }

    @Test func cancelledTasksDoNotReturnStaleResults() async {
        let build = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DocumentReadingIndex.build([])
        }
        let search = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await DocumentReadingIndex.matches([], query: "")
        }
        await #expect(throws: CancellationError.self) { try await build.value }
        await #expect(throws: CancellationError.self) { try await search.value }
    }
}
