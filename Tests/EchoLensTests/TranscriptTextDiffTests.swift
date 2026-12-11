import Testing
@testable import EchoLens

struct TranscriptTextDiffTests {
    @Test func placesReplacementImmediatelyAfterRemovedText() {
        let runs = TranscriptTextDiff.runs(from: "今天发货，运费六元。", to: "明天发货，运费九元。")

        #expect(runs == [
            .init(kind: .removed, text: "今"),
            .init(kind: .inserted, text: "明"),
            .init(kind: .unchanged, text: "天发货，运费"),
            .init(kind: .removed, text: "六"),
            .init(kind: .inserted, text: "九"),
            .init(kind: .unchanged, text: "元。")
        ])
    }

    @Test func displaysChangedWordsWithoutInterleavingTheirLetters() {
        let runs = TranscriptTextDiff.runs(from: "Meet on Tuesday.", to: "Meet on Thursday.")

        #expect(runs == [
            .init(kind: .unchanged, text: "Meet on "),
            .init(kind: .removed, text: "Tuesday"),
            .init(kind: .inserted, text: "Thursday"),
            .init(kind: .unchanged, text: ".")
        ])
    }

    @Test func preservesExtendedGraphemeClusters() {
        let runs = TranscriptTextDiff.runs(from: "A 👩🏽‍💻 e\u{301}。", to: "A 👨🏻‍💻 e\u{301}！")

        #expect(runs.filter { $0.kind == .removed }.map(\.text) == ["👩🏽‍💻", "。"])
        #expect(runs.filter { $0.kind == .inserted }.map(\.text) == ["👨🏻‍💻", "！"])
        #expect(runs.contains(.init(kind: .unchanged, text: " e\u{301}")))
    }

    @Test func preservesExactCodeUnitsForBothVersions() {
        let original = "Café。"
        let revised = "Cafe\u{301}。"
        let runs = TranscriptTextDiff.runs(from: original, to: revised)

        #expect(Array(runs.filter { $0.kind != .inserted }.map(\.text).joined().utf8) == Array(original.utf8))
        #expect(Array(runs.filter { $0.kind != .removed }.map(\.text).joined().utf8) == Array(revised.utf8))
    }

    @Test(arguments: [
        ["", ""], ["", "新增"], ["删除", ""], ["原样\n", "原样\n"],
        ["Red, green and blue.", "Red and blue!"],
        ["A room. A room. A room.", "A hall. A room. A room 2."],
        ["The old note could be red, or blue.", "The new note is red and green."]
    ])
    func bothTextsCanBeRecovered(_ pair: [String]) {
        let runs = TranscriptTextDiff.runs(from: pair[0], to: pair[1])

        #expect(runs.filter { $0.kind != .inserted }.map(\.text).joined() == pair[0])
        #expect(runs.filter { $0.kind != .removed }.map(\.text).joined() == pair[1])
        #expect(runs.allSatisfy { !$0.text.isEmpty })
        for (before, after) in zip(runs, runs.dropFirst()) {
            #expect(before.kind != after.kind)
            #expect(before.kind != .inserted || after.kind != .removed)
        }
    }

    @Test func keepsSharedMiddleOfLongTranscript() {
        let shared = String(repeating: "The transcript can stay unchanged.\n", count: 500)
        let original = "甲" + shared + "乙"
        let revised = "丙" + shared + "丁"
        let runs = TranscriptTextDiff.runs(from: original, to: revised)

        #expect(runs.contains(.init(kind: .unchanged, text: shared)))
        #expect(runs.filter { $0.kind != .inserted }.map(\.text).joined() == original)
        #expect(runs.filter { $0.kind != .removed }.map(\.text).joined() == revised)
    }

    @Test func boundsRunCountOnLargeReplacements() {
        let original = "稿" + String(repeating: "甲", count: 20_000) + "。"
        let revised = "稿" + String(repeating: "乙", count: 20_000) + "。"
        let runs = TranscriptTextDiff.runs(from: original, to: revised)

        #expect(runs.map(\.kind) == [.unchanged, .removed, .inserted, .unchanged])
        #expect(runs.filter { $0.kind != .inserted }.map(\.text).joined() == original)
        #expect(runs.filter { $0.kind != .removed }.map(\.text).joined() == revised)
    }

    @Test func keepsIntactSentencesWhenChangesExceedSearchBudget() {
        let shared = "发货时间保持不变。\nThis line stays unchanged."
        let original = String(repeating: "甲", count: 300) + "。" + shared + "\n原稿"
        let revised = String(repeating: "乙", count: 300) + "。" + shared + "\n修订"
        let runs = TranscriptTextDiff.runs(from: original, to: revised)

        #expect(runs.contains { $0.kind == .unchanged && $0.text.contains(shared) })
        #expect(runs.filter { $0.kind != .inserted }.map(\.text).joined() == original)
        #expect(runs.filter { $0.kind != .removed }.map(\.text).joined() == revised)
        #expect(zip(runs, runs.dropFirst()).allSatisfy { $0.kind != $1.kind })
    }
}
