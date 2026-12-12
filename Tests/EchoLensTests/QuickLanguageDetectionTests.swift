import Testing
@testable import EchoLens

struct QuickLanguageDetectionTests {
    @Test(arguments: [
        "见https://docs.example.org/reference/how-to-update?lang=en说明",
        "联系 product.engineering+translation@support.example.org",
        "官网 WWW.Example.org/releases/2026/december",
        "调用 `client.fetchResponse(for: request, timeout: 10)`",
        "例子\n```swift\nlet account = try await service.loadAccount()\n```"
    ])
    func technicalFragmentsDoNotReverseShortChineseProse(_ input: String) throws {
        let request = try QuickTextTranslation.request(input, from: .auto, to: .auto)
        #expect(request.source == .chinese)
        #expect(request.target == .english)
        #expect(request.text == input)
    }

    @Test(arguments: [
        "2026-12-08 · 12:30",
        "123 https://docs.example.org/help",
        "translation-team@example.org",
        "`request.payload`"
    ])
    func nonProseNeedsAManualDirection(_ input: String) throws {
        #expect(throws: QuickTextTranslation.ValidationError.undetectedLanguage) {
            _ = try QuickTextTranslation.request(input, from: .auto, to: .auto)
        }
        let request = try QuickTextTranslation.request(input, from: .english, to: .chinese)
        #expect(request.text == input)
    }

    @Test(arguments: [
        ("请把「ありがとうございます」翻译成中文。", SpeechLanguage.chinese),
        ("我们・明天出发", .chinese),
        ("「ありがとうございます」", .japanese),
        ("「我们」の意味を教えてください。", .japanese),
        ("ｶﾀｶﾅ", .japanese)
    ])
    func distinguishesExamplesFromTheLanguageOfTheSentence(_ input: String, _ language: SpeechLanguage) throws {
        let request = try QuickTextTranslation.request(input, from: .bilingual(.chineseJapanese), to: .auto)
        #expect(request.source == language)
        #expect(request.target == BilingualPair.chineseJapanese.counterpart(of: language))
        #expect(request.text == input)
    }

    @Test func shortTextUsesOnlySupportedLocalesAndPreservesGlyphWidth() throws {
        let english = try #require(SpeechLanguage(rawValue: "en-GB"))
        let request = try QuickTextTranslation.request("ＯＫ", from: .auto, to: .chinese, availableSources: [english])
        #expect(request.source == english)
        #expect(request.text == "ＯＫ")
        #expect(throws: QuickTextTranslation.ValidationError.unavailableDetectedLanguage) {
            _ = try QuickTextTranslation.request("Hi", from: .auto, to: .chinese, availableSources: [.french])
        }
    }

    @Test func shortDistinctScriptsRespectTheSelectedPair() throws {
        let request = try QuickTextTranslation.request("네", from: .auto, to: .chinese, availableSources: [.korean])
        #expect(request.source == .korean)
        #expect(throws: QuickTextTranslation.ValidationError.unsupportedLanguage) {
            _ = try QuickTextTranslation.request("네", from: .bilingual(.chineseJapanese), to: .auto)
        }
        #expect(throws: QuickTextTranslation.ValidationError.unsupportedLanguage) {
            _ = try QuickTextTranslation.request("はい", from: .auto, to: .auto)
        }
    }
}
