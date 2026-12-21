import Foundation
import Testing
@testable import EchoLens

struct TranslationReviewTests {
    @Test(arguments: [
        ("18% of 1,250.00", "１，２５０ 的 １８ ％"),
        ("USD 1,234.50 and €2.000,75", "2 000,75 欧元以及 1’234.5 美元"),
        ("−￥１５，０００.００", "人民币 -15 000"),
        ("-0.005 and +0.10", "0,1 和 −0,005"),
        ("2026-01-09", "2026年1月9日"),
        ("About 54%", "约百分之54"),
        ("Go to https://Example.org/Pay?a=42.", "见 https://example.org/Pay?a=42。"),
        ("Email user+42@EXAMPLE.org.", "请联系 user+42@example.org"),
        ("{{ person.name }}: {name}, %s, %@, %1$lld / %2$.2f",
         "%2$.2f / %1$lld，%@、%s，{name} 和 {{person.name}}"),
        ("30 %s", "%s 有 30 个"),
        ("Hi there", "你好")
    ])
    func equivalentValuesCanMoveOrChangeFormat(_ original: String, _ translation: String) {
        #expect(TranslationReview.warning(source: original, translation: translation) == nil)
    }

    @Test(arguments: [
        ("Only 18%", "仅 80%", L10n.tr("数字差异") + " 18% → 80%"),
        ("USD 190", "190 欧元", L10n.tr("数字差异")),
        ("12.50", "12.05", L10n.tr("数字差异")),
        ("1.250 kg", "1250 公斤", L10n.tr("数字差异")),
        ("Order 00123", "订单 123", L10n.tr("数字差异")),
        ("-12", "12", L10n.tr("数字差异")),
        ("15%", "15", L10n.tr("数字差异")),
        ("18 / 18 / 20", "18 / 20", L10n.tr("缺少 %@", "18")),
        ("6 weeks", "6 至 8 周", L10n.tr("新增 %@", "8")),
        ("12345678901234567890", "12345678901234567891", L10n.tr("数字差异")),
        ("https://example.org/Report?id=100", "https://example.org/report?id=101", L10n.tr("链接差异")),
        ("a@demo.net", "b@demo.net", L10n.tr("邮箱差异")),
        ("{name} {name}", "{name}", L10n.tr("缺少 %@", "{name}")),
        ("{{name}}", "{name}", L10n.tr("变量差异")),
        ("%s %@", "%@ %@", L10n.tr("变量差异") + " %s → %@"),
        ("%1$lld", "%2$lld", L10n.tr("变量差异"))
    ])
    func changesAreFlaggedByKindAndMultiplicity(_ original: String, _ translation: String, _ message: String) throws {
        let result = try #require(TranslationReview.warning(source: original, translation: translation))
        #expect(result.contains(message))
    }

    @Test func longLinksAreAbbreviatedAndLargeSamplesDoNotLoseTheTail() throws {
        let text = String(repeating: "account", count: 2_000)
        let warning = try #require(TranslationReview.warning(
            source: "\(text) https://example.org/\(text)/123",
            translation: "\(text) https://example.org/\(text)/456"
        ))
        #expect(warning.hasPrefix(L10n.tr("链接差异")))
        #expect(warning.count < 80)
    }
}
