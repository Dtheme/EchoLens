import CoreMedia
import Foundation
import Testing
@testable import EchoLens

@MainActor
struct MultilingualArbiterTests {
    // MARK: - 1. BilingualPair & LanguageSelection Contracts

    @Test func bilingualPairCanonicalizesOrderAndResolvesCounterparts() throws {
        let zhJa = try #require(BilingualPair(primary: .chinese, secondary: .japanese))
        let jaZh = try #require(BilingualPair(primary: .japanese, secondary: .chinese))
        #expect(zhJa == jaZh)
        #expect(zhJa == .chineseJapanese)
        #expect(zhJa.primary == .chinese)
        #expect(zhJa.secondary == .japanese)

        let enZh = try #require(BilingualPair(primary: .english, secondary: .chinese))
        #expect(enZh == .chineseEnglish)
        #expect(enZh.isDefaultChineseEnglish)
        #expect(!zhJa.isDefaultChineseEnglish)

        let britishEnglish = try #require(SpeechLanguage(rawValue: "en-GB"))
        #expect(BilingualPair(primary: .english, secondary: britishEnglish) == nil)

        #expect(BilingualPair.chineseJapanese.counterpart(of: .japanese) == .chinese)
        #expect(BilingualPair.chineseJapanese.counterpart(of: .chinese) == .japanese)
        #expect(BilingualPair.englishJapanese.counterpart(of: .japanese) == .english)
        #expect(BilingualPair.englishKorean.counterpart(of: .korean) == .english)
        #expect(BilingualPair.englishFrench.counterpart(of: .french) == .english)
        #expect(BilingualPair.englishGerman.counterpart(of: .german) == .english)
        #expect(BilingualPair.englishSpanish.counterpart(of: .spanish) == .english)
    }

    @Test func languageSelectionRawValueAndCodableRoundTrips() throws {
        #expect(LanguageSelection.bilingual(.chineseEnglish) == .auto)
        #expect(LanguageSelection.bilingual(.chineseEnglish).rawValue == "auto")

        let zhJa = LanguageSelection.bilingual(.chineseJapanese)
        #expect(zhJa.rawValue == "auto:zh-CN+ja-JP")
        #expect(LanguageSelection(rawValue: "auto:ja-JP+zh-CN") == zhJa)
        #expect(zhJa.isAutomatic)
        #expect(zhJa.requiredAssets == [.chinese, .japanese])

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let selections = BilingualPair.commonPresets.map(LanguageSelection.bilingual)
            + SpeechLanguage.tier1LiveLanguages.map(LanguageSelection.init(language:))

        for selection in selections {
            let encoded = try encoder.encode(selection)
            let decoded = try decoder.decode(LanguageSelection.self, from: encoded)
            #expect(decoded == selection)
        }
    }

    @Test func appStateResolvesBilingualAndDirectedTargetLanguages() throws {
        let suiteName = "EchoLensTests.Multilingual.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let state = AppState(defaults: defaults)
        state.liveLanguageScope = .bySource

        // 1. Bidirectional 中 ⇄ 日
        state.micLanguage = .bilingual(.chineseJapanese)
        state.micTargetLanguage = .auto
        #expect(state.targetLanguage(for: .microphone, recognizedAs: .chinese) == .japanese)
        #expect(state.targetLanguage(for: .microphone, recognizedAs: .japanese) == .chinese)

        // 2. Bidirectional 英 ⇄ 日 & 中 ⇄ 韩
        state.systemLanguage = .bilingual(.englishJapanese)
        state.systemTargetLanguage = .auto
        #expect(state.targetLanguage(for: .system, recognizedAs: .english) == .japanese)
        #expect(state.targetLanguage(for: .system, recognizedAs: .japanese) == .english)

        state.micLanguage = .bilingual(.chineseKorean)
        #expect(state.targetLanguage(for: .microphone, recognizedAs: .chinese) == .korean)
        #expect(state.targetLanguage(for: .microphone, recognizedAs: .korean) == .chinese)

        // 3. Directed 自动 (英/日) → 中文
        state.systemLanguage = .bilingual(.englishJapanese)
        state.systemTargetLanguage = .chinese
        #expect(state.targetLanguage(for: .system, recognizedAs: .english) == .chinese)
        #expect(state.targetLanguage(for: .system, recognizedAs: .japanese) == .chinese)

        let reloaded = AppState(defaults: defaults)
        #expect(reloaded.micLanguage == .bilingual(.chineseKorean))
        #expect(reloaded.systemLanguage == .bilingual(.englishJapanese))
        #expect(reloaded.systemTargetLanguage == .chinese)
    }

    // MARK: - 2. MultilingualScriptAnalyzer & Constrained NLLanguageRecognizer

    @Test func scriptAnalyzerExtractsSinglePassUnicodeAndLexicalSignals() {
        let japanese = MultilingualScriptAnalyzer.analyze("来週のミーティングで半導体を議論します")
        #expect(japanese.hanIdeographs == 7)
        #expect(japanese.hiragana == 6)
        #expect(japanese.katakana == 6)
        #expect(japanese.japaneseDistinctiveKanji >= 3)

        let korean = MultilingualScriptAnalyzer.analyze("이번 API 배포는 내일입니다")
        #expect(korean.hangul == 10)
        #expect(korean.latinLetters == 3)
        #expect(korean.asciiLatinLetters == 3)

        let french = MultilingualScriptAnalyzer.analyze("C'est très important pour l'équipe avec vous")
        #expect(french.frenchElisions == 2)
        #expect(french.frenchDiacritics == 2)
        #expect(french.frenchFunctionWords >= 4)

        let german = MultilingualScriptAnalyzer.analyze("Wir müssen das Budget für nächste Straße prüfen")
        #expect(german.germanSharpS == 1)
        #expect(german.germanDiacritics >= 4)
        #expect(german.germanFunctionWords >= 3)

        let spanish = MultilingualScriptAnalyzer.analyze("¿Cómo está el equipo para la reunión?")
        #expect(spanish.spanishInvertedPunctuation == 1)
        #expect(spanish.spanishDiacritics >= 3)
        #expect(spanish.spanishFunctionWords >= 4)

        // Decomposed NFD combining accent support
        let decomposed = MultilingualScriptAnalyzer.analyze("re\u{0301}union")
        #expect(decomposed.latinLetters == 7)
        #expect(decomposed.europeanDiacritics == 1)
        #expect(decomposed.frenchDiacritics == 1)
    }

    @Test func constrainedNLRecognizerSeparatesSameScriptAndPureKanjiPairs() {
        let frScores = MultilingualScriptAnalyzer.constrainedLanguageScores(
            for: "Nous allons préparer le budget pour demain",
            pair: .englishFrench
        )
        #expect(frScores.secondaryScore > frScores.primaryScore)
        #expect(frScores.dominant == .french)

        let deScores = MultilingualScriptAnalyzer.constrainedLanguageScores(
            for: "Wir werden den Zeitplan mit dem Team besprechen",
            pair: .englishGerman
        )
        #expect(deScores.secondaryScore > deScores.primaryScore)
        #expect(deScores.dominant == .german)

        let esScores = MultilingualScriptAnalyzer.constrainedLanguageScores(
            for: "Vamos a revisar los resultados con el equipo",
            pair: .englishSpanish
        )
        #expect(esScores.secondaryScore > esScores.primaryScore)
        #expect(esScores.dominant == .spanish)

        #expect(LanguageArbiter.detectTextLanguage("半導体", in: .chineseJapanese) == .japanese)
        #expect(LanguageArbiter.detectTextLanguage("来週の予算", in: .chineseJapanese) == .japanese)
        #expect(LanguageArbiter.detectTextLanguage("我们明天的预算", in: .chineseJapanese) == .chinese)
    }

    // MARK: - 3. Chinese ⇄ Japanese Arbitration

    @Test func chineseJapaneseArbiterWinsOnKanaAndFastFlipsFromPureHan() async {
        let arbiter = DualTrackArbiter(pair: .chineseJapanese)
        var events: [TranscriptEvent] = []
        let onEvent: @MainActor @Sendable (TranscriptEvent) -> Void = { events.append($0) }

        // Utterance 1: Mixed Kanji + Kana immediately wins over zh-CN homophone hallucination.
        let u1 = timeRange(from: 0.0, to: 1.8)
        await arbiter.process(LanguageArbiter.Candidate(
            language: .chinese, text: "来修诺卡哟比尼开一", confidence: 0.32, isFinal: false,
            range: u1, receivedAt: 1.0
        ), onEvent: onEvent)
        await arbiter.process(LanguageArbiter.Candidate(
            language: .japanese, text: "来週の火曜日に会議があります", confidence: 0.91, isFinal: false,
            range: u1, receivedAt: 1.05
        ), onEvent: onEvent)
        #expect(events.last?.language == .japanese)
        #expect(events.last?.text == "来週の火曜日に会議があります")

        await arbiter.process(LanguageArbiter.Candidate(
            language: .japanese, text: "来週の火曜日に会議があります。", confidence: 0.93, isFinal: true,
            range: u1, receivedAt: 1.9
        ), onEvent: onEvent)

        // Utterance 2: Pure-Han onset on zh-CN immediately fast-flips once Kana appears on ja-JP.
        let u2 = timeRange(from: 3.0, to: 4.5)
        await arbiter.process(LanguageArbiter.Candidate(
            language: .chinese, text: "安心", confidence: 0.65, isFinal: false,
            range: u2, receivedAt: 3.3
        ), onEvent: onEvent)
        #expect(events.last?.language == .chinese)

        await arbiter.process(LanguageArbiter.Candidate(
            language: .japanese, text: "安心してください", confidence: 0.88, isFinal: false,
            range: u2, receivedAt: 3.5
        ), onEvent: onEvent)
        #expect(events.last?.language == .japanese)
        #expect(events.last?.text == "安心してください")

        await arbiter.process(LanguageArbiter.Candidate(
            language: .japanese, text: "安心してください。", confidence: 0.92, isFinal: true,
            range: u2, receivedAt: 4.6
        ), onEvent: onEvent)

        let finals = events.filter { $0.isFinal }
        #expect(finals.map { $0.language } == [.japanese, .japanese])
        #expect(finals.map { $0.text } == ["来週の火曜日に会議があります。", "安心してください。"])
    }

    @Test func chineseJapaneseArbiterDisambiguatesPureKanjiAndHoldsHysteresis() async {
        let arbiter = DualTrackArbiter(pair: .chineseJapanese)
        var events: [TranscriptEvent] = []
        let onEvent: @MainActor @Sendable (TranscriptEvent) -> Void = { events.append($0) }

        // 1. Hysteresis prevents flicker on identical neutral pure-Han 2-char onset.
        let u1 = timeRange(from: 0.0, to: 1.2)
        await arbiter.process(LanguageArbiter.Candidate(
            language: .chinese, text: "安全", confidence: 0.76, isFinal: false,
            range: u1, receivedAt: 0.6
        ), onEvent: onEvent)
        await arbiter.process(LanguageArbiter.Candidate(
            language: .japanese, text: "安全", confidence: 0.79, isFinal: false,
            range: u1, receivedAt: 0.65
        ), onEvent: onEvent)
        #expect(events.count == 1)
        #expect(events.last?.language == .chinese)

        await arbiter.process(LanguageArbiter.Candidate(
            language: .chinese, text: "安全第一。", confidence: 0.88, isFinal: true,
            range: u1, receivedAt: 1.2
        ), onEvent: onEvent)

        // 2. Pure-Kanji Japanese term ("半導体") with Shinjitai cue + acoustic confidence wins for Japanese.
        let u2 = timeRange(from: 2.0, to: 3.1)
        await arbiter.process(LanguageArbiter.Candidate(
            language: .chinese, text: "半导", confidence: 0.34, isFinal: false,
            range: u2, receivedAt: 2.5
        ), onEvent: onEvent)
        await arbiter.process(LanguageArbiter.Candidate(
            language: .japanese, text: "半導体", confidence: 0.90, isFinal: true,
            range: u2, receivedAt: 3.1
        ), onEvent: onEvent)

        let finals = events.filter { $0.isFinal }
        #expect(finals.last?.language == .japanese)
        #expect(finals.last?.text == "半導体")
    }

    @Test func chineseJapaneseArbiterProtectsChineseSentenceFromJapaneseTrack() async {
        let arbiter = DualTrackArbiter(pair: .chineseJapanese)
        var events: [TranscriptEvent] = []
        let onEvent: @MainActor @Sendable (TranscriptEvent) -> Void = { events.append($0) }

        let u1 = timeRange(from: 0.0, to: 2.6)
        await arbiter.process(LanguageArbiter.Candidate(
            language: .chinese, text: "我们明天下午三点一起开会讨论预算", confidence: 0.92, isFinal: false,
            range: u1, receivedAt: 1.8
        ), onEvent: onEvent)
        // Low-confidence Japanese Kana phonetic guess finalizing prematurely mid-utterance must not steal or split Mandarin.
        await arbiter.process(LanguageArbiter.Candidate(
            language: .japanese, text: "ウォーメン", confidence: 0.22, isFinal: true,
            range: timeRange(from: 0.0, to: 0.9), receivedAt: 1.9
        ), onEvent: onEvent)
        #expect(events.filter { $0.isFinal }.isEmpty)

        await arbiter.process(LanguageArbiter.Candidate(
            language: .chinese, text: "我们明天下午三点一起开会讨论预算。", confidence: 0.94, isFinal: true,
            range: u1, receivedAt: 2.6
        ), onEvent: onEvent)

        let finals = events.filter { $0.isFinal }
        #expect(finals.map { $0.language } == [.chinese])
        #expect(finals.map { $0.text } == ["我们明天下午三点一起开会讨论预算。"])
    }

    // MARK: - 4. Korean & Japanese Cross-Script Code-Switching Arbitration

    @Test func koreanArbitersHandleHangulFastFlipAndEmbeddedEnglishTerms() async {
        let enKoArbiter = DualTrackArbiter(pair: .englishKorean)
        var events: [TranscriptEvent] = []
        let onEvent: @MainActor @Sendable (TranscriptEvent) -> Void = { events.append($0) }

        let u1 = timeRange(from: 0.0, to: 2.0)
        await enKoArbiter.process(LanguageArbiter.Candidate(
            language: .english, text: "Even API pay", confidence: 0.36, isFinal: false,
            range: u1, receivedAt: 0.9
        ), onEvent: onEvent)
        await enKoArbiter.process(LanguageArbiter.Candidate(
            language: .korean, text: "이번 API 배포는", confidence: 0.90, isFinal: false,
            range: u1, receivedAt: 1.0
        ), onEvent: onEvent)
        #expect(events.last?.language == .korean)
        #expect(events.last?.text == "이번 API 배포는")

        await enKoArbiter.process(LanguageArbiter.Candidate(
            language: .korean, text: "이번 API 배포는 내일 진행합니다.", confidence: 0.93, isFinal: true,
            range: u1, receivedAt: 2.0
        ), onEvent: onEvent)

        // Follow-up English utterance in the same en ⇄ ko session
        let u2 = timeRange(from: 3.0, to: 5.0)
        await enKoArbiter.process(LanguageArbiter.Candidate(
            language: .english, text: "Let's check the deployment status with our team.", confidence: 0.92, isFinal: true,
            range: u2, receivedAt: 5.0
        ), onEvent: onEvent)

        let finals = events.filter { $0.isFinal }
        #expect(finals.map { $0.language } == [.korean, .english])

        // zh ⇄ ko arbitration
        let zhKoArbiter = DualTrackArbiter(pair: .chineseKorean)
        var zhKoFinals: [TranscriptEvent] = []
        let recordZhKo: @MainActor @Sendable (TranscriptEvent) -> Void = {
            if $0.isFinal { zhKoFinals.append($0) }
        }
        await zhKoArbiter.process(LanguageArbiter.Candidate(
            language: .korean, text: "오늘 회의 자료를 공유해 주세요.", confidence: 0.91, isFinal: true,
            range: timeRange(from: 0.0, to: 1.8), receivedAt: 1.8
        ), onEvent: recordZhKo)
        #expect(zhKoFinals.map { $0.language } == [.korean])
    }

    @Test func englishJapaneseArbiterPreservesCodeSwitchedTechnicalJapanese() async {
        let arbiter = DualTrackArbiter(pair: .englishJapanese)
        var finals: [TranscriptEvent] = []
        let recordFinal: @MainActor @Sendable (TranscriptEvent) -> Void = {
            if $0.isFinal { finals.append($0) }
        }
        await arbiter.process(LanguageArbiter.Candidate(
            language: .japanese, text: "この API のレスポンスは非常に速いです。", confidence: 0.91, isFinal: true,
            range: timeRange(from: 0.0, to: 2.2), receivedAt: 2.2
        ), onEvent: recordFinal)

        #expect(finals.map { $0.language } == [.japanese])
        #expect(finals.map { $0.text } == ["この API のレスポンスは非常に速いです。"])
    }

    // MARK: - 5. Shared-Latin Arbitration (en ⇄ fr, en ⇄ de, en ⇄ es)

    @Test func sharedLatinEnglishFrenchArbiterHoldsCognateHysteresisThenFlips() async {
        let arbiter = DualTrackArbiter(pair: .englishFrench)
        var events: [TranscriptEvent] = []
        let onEvent: @MainActor @Sendable (TranscriptEvent) -> Void = { events.append($0) }

        let u1 = timeRange(from: 0.0, to: 2.5)
        // 1-word cognate "Information": active track holds steady under 0.09 hysteresis.
        await arbiter.process(LanguageArbiter.Candidate(
            language: .english, text: "Information", confidence: 0.72, isFinal: false,
            range: u1, receivedAt: 0.5
        ), onEvent: onEvent)
        await arbiter.process(LanguageArbiter.Candidate(
            language: .french, text: "Information", confidence: 0.75, isFinal: false,
            range: u1, receivedAt: 0.55
        ), onEvent: onEvent)
        #expect(events.count == 1)
        #expect(events.last?.language == .english)

        // Once 2–4 words establish French grammar & diacritics, flips cleanly to fr-FR!
        await arbiter.process(LanguageArbiter.Candidate(
            language: .english, text: "Information important poor", confidence: 0.44, isFinal: false,
            range: u1, receivedAt: 1.3
        ), onEvent: onEvent)
        await arbiter.process(LanguageArbiter.Candidate(
            language: .french, text: "Information importante pour l'équipe", confidence: 0.90, isFinal: false,
            range: u1, receivedAt: 1.35
        ), onEvent: onEvent)
        #expect(events.last?.language == .french)
        #expect(events.last?.text == "Information importante pour l'équipe")

        await arbiter.process(LanguageArbiter.Candidate(
            language: .french, text: "Information importante pour l'équipe.", confidence: 0.92, isFinal: true,
            range: u1, receivedAt: 2.5
        ), onEvent: onEvent)
        #expect(events.last?.isFinal == true)
        #expect(events.last?.language == .french)
    }

    @Test func sharedLatinEnglishGermanAndEnglishSpanishArbitersDisambiguateAccurately() async {
        // 1. English ⇄ German with cognate "Moment" onset
        let deArbiter = DualTrackArbiter(pair: .englishGerman)
        var deEvents: [TranscriptEvent] = []
        let recordDe: @MainActor @Sendable (TranscriptEvent) -> Void = { deEvents.append($0) }
        let u1 = timeRange(from: 0.0, to: 2.6)
        await deArbiter.process(LanguageArbiter.Candidate(
            language: .english, text: "Moment", confidence: 0.73, isFinal: false,
            range: u1, receivedAt: 0.4
        ), onEvent: recordDe)
        await deArbiter.process(LanguageArbiter.Candidate(
            language: .german, text: "Moment", confidence: 0.76, isFinal: false,
            range: u1, receivedAt: 0.45
        ), onEvent: recordDe)
        #expect(deEvents.count == 1)
        #expect(deEvents.last?.language == .english)

        await deArbiter.process(LanguageArbiter.Candidate(
            language: .german, text: "Moment mal, wir müssen das für morgen prüfen.", confidence: 0.91, isFinal: true,
            range: u1, receivedAt: 2.6
        ), onEvent: recordDe)
        #expect(deEvents.last?.language == .german)
        #expect(deEvents.last?.isFinal == true)

        // 2. English ⇄ Spanish bidirectional utterances
        let esArbiter = DualTrackArbiter(pair: .englishSpanish)
        var esFinals: [TranscriptEvent] = []
        let collectFinal: @MainActor @Sendable (TranscriptEvent) -> Void = {
            if $0.isFinal { esFinals.append($0) }
        }

        let s1 = timeRange(from: 0.0, to: 2.3)
        await esArbiter.process(LanguageArbiter.Candidate(
            language: .english, text: "Como esta el", confidence: 0.35, isFinal: false,
            range: s1, receivedAt: 1.0
        ), onEvent: collectFinal)
        await esArbiter.process(LanguageArbiter.Candidate(
            language: .spanish, text: "¿Cómo está el equipo para la reunión de mañana?", confidence: 0.92, isFinal: true,
            range: s1, receivedAt: 2.3
        ), onEvent: collectFinal)

        let s2 = timeRange(from: 3.5, to: 5.8)
        await esArbiter.process(LanguageArbiter.Candidate(
            language: .spanish, text: "De tim wil", confidence: 0.31, isFinal: false,
            range: s2, receivedAt: 4.5
        ), onEvent: collectFinal)
        await esArbiter.process(LanguageArbiter.Candidate(
            language: .english, text: "The team will review this proposal with our partners.", confidence: 0.92, isFinal: true,
            range: s2, receivedAt: 5.8
        ), onEvent: collectFinal)

        #expect(esFinals.map { $0.language } == [.spanish, .english])
    }

    // MARK: - 6. Sanitization, ClauseTracker & Engine Capabilities

    @Test func sanitizeASRTextCollapsesKanaAndHangulLoopsWithoutManglingValidGrammar() {
        #expect(LanguageArbiter.sanitizeASRText("ああああああ", language: .japanese) == "")
        #expect(LanguageArbiter.sanitizeASRText("ですですですですです", language: .japanese) == "")
        #expect(LanguageArbiter.sanitizeASRText("네네네네네네", language: .korean) == "")
        #expect(LanguageArbiter.sanitizeASRText("今日はあああああいい天気ですね", language: .japanese) == "今日はああいい天気ですね")
        #expect(LanguageArbiter.sanitizeASRText("コーーーーーーヒーを飲みます", language: .japanese) == "コーヒーを飲みます")
        #expect(LanguageArbiter.sanitizeASRText("知らなかった、暖かかったですね。", language: .japanese) == "知らなかった、暖かかったですね。")
        #expect(LanguageArbiter.sanitizeASRText("こんにちは 、 世界 。 「 テスト 」", language: .japanese) == "こんにちは、世界。「テスト」")
    }

    @Test func clauseTrackerSegmentsMultilingualPunctuationWithoutBreakingNumbers() {
        // Japanese touten (、) and maru (。)
        var jaTracker = ClauseTracker(segmentID: UUID(), language: .japanese)
        let jaUpdate = jaTracker.update(with: "来週の火曜日に会議がありますので、資料を準備してください。よろしくお願いします")
        #expect(jaUpdate.committed == ["来週の火曜日に会議がありますので、", "資料を準備してください。"])
        #expect(jaUpdate.tail == "よろしくお願いします")

        // Korean spaced eojeols
        var koTracker = ClauseTracker(segmentID: UUID(), language: .korean)
        let koUpdate = koTracker.update(with: "안녕하세요, 오늘 회의를 시작하겠습니다. 질문 있으신가요")
        #expect(koUpdate.committed == ["안녕하세요,", "오늘 회의를 시작하겠습니다."])
        #expect(koUpdate.tail == "질문 있으신가요")

        // French narrow/regular spaced punctuation + European decimal comma 9,30
        var frTracker = ClauseTracker(segmentID: UUID(), language: .french)
        let frUpdate = frTracker.update(with: "Comment allez-vous\u{202F}? Le train part à 9,30 ; tout est prêt !")
        #expect(frUpdate.committed == ["Comment allez-vous ?", "Le train part à 9,30 ;", "tout est prêt !"])
        #expect(frUpdate.tail.isEmpty)

        // Spanish opening ¿ / ¡ boundaries
        var esTracker = ClauseTracker(segmentID: UUID(), language: .spanish)
        let esUpdate = esTracker.update(
            with: "Vamos a revisar el presupuesto ahora ¿tienen alguna pregunta? ¡Muchas gracias!"
        )
        #expect(esUpdate.committed == [
            "Vamos a revisar el presupuesto ahora",
            "¿tienen alguna pregunta?",
            "¡Muchas gracias!"
        ])
        #expect(esUpdate.tail.isEmpty)
    }

    @Test func doubaoCapabilityGateAndQuickTranslationSupportCustomBilingualPairs() throws {
        // Doubao strictly supports zh ⇄ en only
        #expect(LanguageCapabilities.doubaoSupports(source: .auto, target: .auto))
        #expect(LanguageCapabilities.doubaoSupports(source: .chinese, target: .english))
        #expect(LanguageCapabilities.doubaoSupports(source: .english, target: .chinese))
        #expect(LanguageCapabilities.doubaoSupports(source: .chinese, target: .auto))
        #expect(LanguageCapabilities.doubaoSupports(source: .english, target: .auto))

        #expect(!LanguageCapabilities.doubaoSupports(source: .bilingual(.chineseJapanese), target: .auto))
        #expect(!LanguageCapabilities.doubaoSupports(source: .bilingual(.englishKorean), target: .auto))
        #expect(!LanguageCapabilities.doubaoSupports(source: .japanese, target: .chinese))
        #expect(!LanguageCapabilities.doubaoSupports(source: .korean, target: .english))
        #expect(!LanguageCapabilities.doubaoSupports(source: .french, target: .chinese))
        #expect(!LanguageCapabilities.doubaoSupports(source: .german, target: .english))
        #expect(!LanguageCapabilities.doubaoSupports(source: .spanish, target: .chinese))
        #expect(!LanguageCapabilities.doubaoSupports(source: .chinese, target: .japanese))
        #expect(!LanguageCapabilities.doubaoSupports(source: .auto, target: .chinese))

        // Preferred multilingual engine selection
        let suiteName = "EchoLensTests.EngineFallback.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let state = AppState(defaults: defaults)
        state.translationEngine = .doubao

        let unconfiguredFallback = LanguageCapabilities.preferredMultilingualEngine(in: state) { _, _ in nil }
        #expect(unconfiguredFallback == .apple)

        let configuredFallback = LanguageCapabilities.preferredMultilingualEngine(in: state) { engine, _ in
            engine == .deepseek ? "sk-test-deepseek" : nil
        }
        #expect(configuredFallback == .deepseek)

        // QuickTextTranslation with custom bilingual pairs
        let jaToZh = try QuickTextTranslation.request(
            "来週の火曜日に会議があります。",
            from: .bilingual(.chineseJapanese),
            to: .auto
        )
        #expect(jaToZh.source == .japanese)
        #expect(jaToZh.target == .chinese)

        let zhToJa = try QuickTextTranslation.request(
            "我们明天会把更新发给团队。",
            from: .bilingual(.chineseJapanese),
            to: .auto
        )
        #expect(zhToJa.source == .chinese)
        #expect(zhToJa.target == .japanese)

        let frToEn = try QuickTextTranslation.request(
            "Bonjour, nous allons commencer la réunion avec vous.",
            from: .bilingual(.englishFrench),
            to: .auto
        )
        #expect(frToEn.source == .french)
        #expect(frToEn.target == .english)

        #expect(throws: QuickTextTranslation.ValidationError.unsupportedLanguage) {
            _ = try QuickTextTranslation.request(
                "안녕하세요, 오늘 회의를 시작하겠습니다.",
                from: .bilingual(.chineseJapanese),
                to: .auto
            )
        }
    }

    @Test func cloudTranslatorSystemPromptAdaptsToMultilingualInterpretationRegister() throws {
        let translator = CloudTranslator(
            engine: .custom,
            config: .init(baseURL: "https://example.invalid/v1", model: "test-model"),
            apiKey: "test-key"
        )
        let jaRequest = try translator.makeChatRequest(
            trimmedText: "ご確認いただけますでしょうか。",
            from: .japanese,
            to: .chinese,
            context: [],
            options: .init(glossary: "Orion → 猎户座"),
            stream: false,
            timeout: 1
        )
        let body = try #require(jaRequest.httpBody)
        let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let messages = try #require(payload["messages"] as? [[String: String]])
        let system = try #require(messages.first { $0["role"] == "system" }?["content"])

        #expect(system.contains("Japanese (日本語)"))
        #expect(system.contains("Simplified Chinese"))
        #expect(system.contains("keigo/honorifics"))
        #expect(system.contains("Orion → 猎户座"))
    }

    private func timeRange(from start: Double, to end: Double) -> CMTimeRange {
        CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 1000),
            end: CMTime(seconds: end, preferredTimescale: 1000)
        )
    }
}
