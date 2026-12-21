import Foundation
import Testing
@testable import EchoLens

@MainActor
struct TranslationWorkflowTests {
    private let original = "Push the changes"
    private var request: QuickTextTranslation.Request {
        .init(text: original, source: .english, target: .chinese)
    }

    @Test func savedPhrasesSurviveRestartAndStayScopedToTheExactRequest() throws {
        let suite = "EchoLensTests.SavedPhrases.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let book = QuickPhrasebook(defaults: defaults)
        #expect(book.entries.isEmpty)
        try book.save(request, translation: "提交更改")
        let id = try #require(book.entries.first?.id)
        try book.save(request, translation: "  推送更改  ")
        #expect(book.entries.count == 1)
        #expect(book.entries.first?.id == id)
        let restored = QuickPhrasebook(defaults: defaults)
        #expect(restored.entry(for: request)?.translation == "推送更改")
        #expect(restored.entry(for: .init(text: original.lowercased(), source: .english, target: .chinese)) == nil)
        #expect(restored.entry(for: .init(text: original, source: .english, target: .japanese)) == nil)
        #expect(restored.entry(for: .init(text: original + ".", source: .english, target: .chinese)) == nil)
        restored.enabled = false
        #expect(QuickPhrasebook(defaults: defaults).lookup(request, engine: .apple) == nil)
        try restored.remove(id)
        #expect(QuickPhrasebook(defaults: defaults).entries.isEmpty)
    }

    @Test func badEntriesCannotOverwriteExistingPhrases() throws {
        let suite = "EchoLensTests.SavedPhrases.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let book = QuickPhrasebook(defaults: defaults)
        try book.save(request, translation: "推送更改")
        #expect(throws: QuickPhrasebook.SaveError.empty) { try book.save(request, translation: " \n ") }
        #expect(throws: QuickPhrasebook.SaveError.tooLong) {
            try book.save(request, translation: String(repeating: "长", count: 1_001))
        }
        #expect(book.entries.first?.translation == "推送更改")
        defaults.set(Data([0xFF]), forKey: "quickTranslation.savedPhrases.v1")
        let damaged = QuickPhrasebook(defaults: defaults)
        #expect(throws: QuickPhrasebook.SaveError.invalidData) {
            try damaged.save(request, translation: "新译文")
        }
        #expect(defaults.data(forKey: "quickTranslation.savedPhrases.v1") == Data([0xFF]))
    }

    @Test func quickAndRegionReuseExplicitCorrectionWithoutCallingProvider() async throws {
        let suite = "EchoLensTests.SavedPhrases.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(defaults: defaults)
        state.quickSourceLanguage = .english
        state.quickTargetLanguage = .chinese
        try state.quickPhrasebook.save(request, translation: "推送更改")
        let cloud = try await QuickTextTranslation.translate(
            "  \(original)\n", from: .english, to: .chinese, state: state,
            engine: .custom, useSavedPhrases: true
        )
        #expect(cloud.isSavedPhrase && cloud.text == "推送更改")

        let quick = QuickTranslationModel(state: state)
        quick.didPaste(original)
        let region = AnchoredRegionTranslationModel(state: state)
        region.sourceText = original
        region.translateEditedTextNow()
        let deadline = ContinuousClock.now + .seconds(2)
        while (quick.isTranslating || region.isTranslating) && ContinuousClock.now < deadline { await Task.yield() }
        #expect(quick.result?.isSavedPhrase == true)
        #expect(region.result?.isSavedPhrase == true)
        #expect(region.result?.text == quick.result?.text)
        quick.clear()
        #expect(quick.undoClear())
        #expect(quick.result?.providerLabel == L10n.tr("常用译法"))
        quick.clear()
        try state.quickPhrasebook.save(request, translation: "推送更新")
        #expect(quick.undoClear())
        #expect(quick.result?.text == "推送更新")
        #expect(region.result?.text == "推送更新")
        state.quickPhrasebook.enabled = false
        #expect(quick.result == nil && region.result == nil)
        state.quickPhrasebook.enabled = true
        let saved = try #require(state.quickPhrasebook.entry(for: request))
        try state.quickPhrasebook.remove(saved.id)
        #expect(quick.result == nil && region.result == nil)
        #expect(!quick.isTranslating && !region.isTranslating)
        #expect(quick.needsManualTranslation)
    }

    @Test func documentReviewSurfacesDroppedSubtitleTags() async throws {
        var segment = TranslationSegment(id: 42, ordinal: 1, sourceText: "<i>Hello</i>", translatedText: "你好", kind: .subtitleCue)
        var review = try await DocumentReview.scan([segment])
        #expect(review.warnings[42] == L10n.tr("字幕标记差异"))
        segment.translatedText = "<i>你好</i>"
        review.recheck(segment)
        #expect(review.flagged.isEmpty)
    }

    @Test func documentReviewKeepsOrderAndRechecksOnlyAffectedRows() async throws {
        let good = TranslationSegment(id: 8, ordinal: 1, sourceText: "Paid $12", translatedText: "已付 $12", kind: .subtitleCue)
        var bad = TranslationSegment(id: 3, ordinal: 2, sourceText: "Save 25%", translatedText: "节省 52%", kind: .subtitleCue)
        let missing = TranslationSegment(id: 19, ordinal: 3, sourceText: "Next", kind: .subtitleCue)
        var report = try await DocumentReview.scan([good, bad, missing])
        #expect(report.flagged.map(\.id) == [3, 19])
        #expect(report.warnings[3]?.contains("25%") == true)
        #expect(report.warnings[19] == L10n.tr("缺少译文"))
        bad.translatedText = "节省 60%"
        report.recheck(bad)
        #expect(report.warnings[3]?.contains("60%") == true)
        bad.translatedText = "节省 25%"
        report.recheck(bad)
        #expect(report.flagged.map(\.id) == [19])
        #expect(report.warnings[3] == nil)
    }
}
