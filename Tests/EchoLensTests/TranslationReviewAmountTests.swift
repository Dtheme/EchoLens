import Testing
@testable import EchoLens

struct TranslationReviewAmountTests {
    @Test(arguments: [
        ("Items 09, 00 and 01", "第 9、0、1 项"),
        ("120 and 120", "120"),
        ("Order 000 and 007", "订单 0 和 7"),
        ("12.054 / 1’200,50", "1 200.5 和 12,054"),
        ("Revision １２３４５６．５０", "第 123456.5 版"),
        ("Code 123456789012345678901234567890123456", "编号 123456789012345678901234567890123457")
    ])
    func plainAmountsMatchTheFullTokenScan(_ original: String, _ translation: String) {
        let plain = TranslationReview.warning(source: original, translation: translation)
        let withPlaceholder = TranslationReview.warning(source: "{id} " + original, translation: "{id} " + translation)
        #expect(plain == withPlaceholder)
    }

    @Test(arguments: [
        ("WWW.example.org/A", "WWW.example.org/B", L10n.tr("链接差异")),
        ("｛item｝", "｛items｝", L10n.tr("变量差异")),
        ("１２元", "12", L10n.tr("数字差异")),
        ("12‰", "12%", L10n.tr("数字差异")),
        ("−12", "12", L10n.tr("数字差异")),
        ("12usd", "12", L10n.tr("数字差异"))
    ])
    func nonNumericTokensStillTakePrecedence(_ original: String, _ translation: String, _ kind: String) {
        #expect(TranslationReview.warning(source: original, translation: translation)?.hasPrefix(kind) == true)
    }
}
