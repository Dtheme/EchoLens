import Testing
@testable import EchoLens

struct TranslationDocumentTests {
    @Test func preservesSubtitleTimingAndNormalizesExtraBreaksInEachCue() async throws {
        let original = "1\r\n00:00:01,000 --> 00:00:03,000\r\nHello\r\n\r\n2\r\n00:00:04,000 --> 00:00:06,000\r\nMeeting notes\r\n"
        let output = try await TranslationDocument.translate(original, format: .srt) { text in
            text == "Hello" ? "你好\n\n欢迎" : "会议笔记"
        }
        #expect(output == "1\r\n00:00:01,000 --> 00:00:03,000\r\n你好\r\n欢迎\r\n\r\n2\r\n00:00:04,000 --> 00:00:06,000\r\n会议笔记\r\n")
        #expect(!TranslationDocument.languageSample(original, format: .srt).contains("00:"))
    }

    @Test func preservesMarkdownCodeFencesAndSplitsLongPassages() async throws {
        let longParagraph = String(repeating: "字", count: 2_600)
        let original = "Opening\n\n```swift\nprint(42)\n```\n\n" + longParagraph
        let output = try await TranslationDocument.translate(original, format: .md) { text in
            #expect(!text.contains("print(42)"))
            #expect(text.count <= 1_200)
            return text == "Opening" ? "开场" : String(text.count)
        }
        #expect(output == "开场\n\n```swift\nprint(42)\n```\n\n1200\n1200\n200")
    }

    @Test func languageSampleIgnoresEnglishFrontmatterAndCodeFencesInChineseMarkdown() {
        let markdown = """
        ---
        title: Weekly Engineering Update
        author: Platform Team
        tags: [swift, audio, release]
        ---

        ```swift
        struct SampleConfig {
            let endpoint = "https://example.invalid"
        }
        ```

        本周我们完成了实时字幕与批量文档翻译的稳定性优化。
        """
        let sample = TranslationDocument.languageSample(markdown, format: .md)
        #expect(!sample.contains("Weekly Engineering Update"))
        #expect(!sample.contains("SampleConfig"))
        #expect(sample.contains("本周我们完成了实时字幕"))
        #expect(LanguageArbiter.detectTextLanguage(sample, fallback: .english) == .chinese)
    }

    @Test func fourBacktickOuterFenceProtectsInnerThreeBacktickCodeBlock() async throws {
        let original = """
        Opening

        ````markdown
        ```swift
        let keptVerbatim = true
        ```
        ````

        Closing
        """
        let output = try await TranslationDocument.translate(original, format: .md) { text in
            #expect(!text.contains("keptVerbatim"))
            #expect(!text.contains("```swift"))
            return text == "Opening" ? "开场" : "结尾"
        }
        #expect(output == """
        开场

        ````markdown
        ```swift
        let keptVerbatim = true
        ```
        ````

        结尾
        """)
    }

    @Test func splitsLongChineseProseAtSentencePeriods() async throws {
        let sentence = String(repeating: "测", count: 349) + "。"
        let prose = String(repeating: sentence, count: 5) // 1,750 chars, 350 chars per sentence
        var receivedChunks: [String] = []
        let output = try await TranslationDocument.translate(prose, format: .txt) { chunk in
            receivedChunks.append(chunk)
            return chunk
        }

        #expect(receivedChunks.count == 2)
        #expect(receivedChunks[0].count == 1_050)
        #expect(receivedChunks[0].hasSuffix("。"))
        #expect(receivedChunks[1].count == 700)
        #expect(receivedChunks[1].hasSuffix("。"))
        #expect(output == receivedChunks.joined(separator: "\n"))
    }
}
