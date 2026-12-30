import Foundation
import Testing
@testable import EchoLens

struct QuickActionSearchTests {
    @Test func blankQueryShowsOnlyCommandsAndShortCodesKeepTheirOrder() {
        let items = [item("/Downloads/季度预算.pdf"), item("/Applications/Xcode.app")]
        let commands: [QuickAction] = [
            .command(.shot), .command(.doc), .command(.history), .command(.check), .command(.settings)
        ]
        #expect(results(for: "  ", items: items) == commands)
        #expect(results(for: "S") == [.command(.shot), .command(.settings), .command(.history)])
        #expect(results(for: "j").isEmpty)
        #expect(results(for: "zzzzzz").isEmpty)
    }

    @Test(arguments: [
        ("截图", QuickAction.Command.shot), (" jp ", .shot), ("文档", .doc), ("Dc", .doc),
        ("WD", .doc), ("字幕", .doc), ("hs", .history), ("记录", .history), ("jl", .history),
        ("hq", .check), ("偏好", .settings), ("stgs", .settings)
    ])
    func matchesNamesAliasesAndOrderedSubsequences(_ query: String, _ command: QuickAction.Command) {
        #expect(results(for: query).contains(.command(command)))
    }

    @Test func commandRankDependsOnTheStrengthOfTheMatch() {
        for query in ["doc", "wd"] {
            let file = item("/Documents/\(query).pdf")
            let matches = results(for: query.uppercased(), items: [file])
            #expect(matches.first == .command(.doc))
            #expect(matches.contains(.local(file)))
        }
        let file = item("/Documents/dc.pdf")
        let matches = results(for: "dc", items: [file])
        #expect(matches.first == .local(file))
        #expect(matches.contains(.command(.doc)))
    }

    @Test func exactNamesOutrankPrefixesThenSubstringsAndOnlyCommandsAllowGaps() {
        let app = item("/Applications/Xcode.app")
        let exact = item("/Documents/Xcode.pdf", modified: 5)
        let prefix = item("/Documents/Xcode Guide.pdf", modified: 10)
        let fragment = item("/Documents/My Xcode Guide.pdf", modified: 20)
        let items = [fragment, prefix, exact, app]
        let expected = [app, exact, prefix, fragment].map(QuickAction.local)
        #expect(results(for: "  xCoDe  ", items: items) == expected)
        #expect(results(for: "XCODE.PDF", items: items) == [.local(exact)])
        #expect(results(for: "xcd", items: items).isEmpty)
    }

    @Test func usesApplicationDisplayNameAndBundleNameWithoutDuplicatingThePath() {
        let app = item("/System/Applications/Calculator.app", name: "计算器")
        for query in ["计算器", "cALcuLator"] {
            #expect(results(for: query, items: [app, app]) == [.local(app)])
        }
    }

    @Test func preservesDistinctPathsAndRanksByModificationTimeThenPath() {
        let recent = item("/Downloads/季度预算.pdf", modified: 20)
        let duplicate = item("/Documents/../Downloads/季度预算.pdf", modified: 20)
        let a = item("/Documents/A/季度预算.pdf", modified: 10)
        let b = item("/Documents/B/季度预算.pdf", modified: 10)
        let matches = results(for: "预算", items: [b, recent, a, duplicate])
        #expect(matches == [.local(recent), .local(a), .local(b)])
        #expect(Set(matches.map(\.id)).count == 3)
    }

    @Test func repeatedDisplayNamesKeepDistinctStemsAndAnUnambiguousOrder() {
        let a = item("/Applications/Preview.app", name: "预览")
        let b = item("/Other/Preview Beta.app", name: "预览")
        let same = item("/System/Applications/Preview.app", name: "预览")
        let items = [b, same, a].map(QuickAction.local)
        let expected = [a, same, b].map(QuickAction.local)
        #expect(QuickActionSearch.results(for: "ＰＲＥＶＩＥＷ", candidates: items) == expected)
        #expect(QuickActionSearch.results(for: "Preview Beta", candidates: items) == [.local(b)])
    }

    @Test func onlyTranslatableLocalFilesOfferEnqueue() {
        for ext in ["PDF", "docx", "Srt", "ssa", "markdown"] {
            #expect(QuickAction.local(item("/Documents/File.\(ext)")).canTranslate)
        }
        for path in ["/Downloads/File.xlsx", "/Downloads/Image.png", "/Applications/Xcode.app"] {
            #expect(!QuickAction.local(item(path)).canTranslate)
        }
        #expect(!QuickAction.command(.doc).canTranslate)
        #expect(!QuickAction.value(QuickValue(text: "3", icon: .calculator, description: "3")).canTranslate)
    }

    @Test(arguments: [
        ("", false), ("  ", false), ("s", false), ("1", false), ("a-", false),
        ("文", true), ("ab", true), ("a1", true), ("12", true)
    ])
    @MainActor func limitsLocalLookupsForShortQueries(_ query: String, _ shouldLookup: Bool) {
        #expect(LocalSearchPlugin(.files).accepts(query) == shouldLookup)
    }

    private func results(for text: String, items: [QuickLocalItem] = []) -> [QuickAction] {
        QuickActionSearch.results(for: text, candidates: items.map(QuickAction.local))
    }

    private func item(_ path: String, name: String? = nil, modified: TimeInterval? = nil) -> QuickLocalItem {
        let isApp = path.hasSuffix(".app")
        let url = URL(filePath: path, directoryHint: isApp ? .isDirectory : .notDirectory)
        return QuickLocalItem(url: url, name: name ?? url.lastPathComponent, isApplication: isApp,
                                    modified: modified.map { Date(timeIntervalSince1970: $0) })
    }
}
