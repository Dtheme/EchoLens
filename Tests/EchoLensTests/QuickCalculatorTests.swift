import Testing
@testable import EchoLens

struct QuickCalculatorTests {
    @Test(arguments: [
        ("Total: 128 × 2", "128 × 2", "256"),
        ("合计（128＋72）＊0.85元", "(128+72)*0.85", "170"),
        ("费用为 12 + 8 美元", "12 + 8", "20"),
        ("Split 24 / 3 equally", "24 / 3", "8"),
        ("The total is 2 + 3.", "2 + 3", "5"),
        ("The subtotal is 10 + 2.50.", "10 + 2.50", "12.5")
    ])
    func recognizesOneUnambiguousExpressionInText(_ input: String, _ expression: String, _ value: String) throws {
        let preview = try #require(QuickCalculator.preview(input))
        #expect(preview.expression == expression)
        #expect(preview.result == .value(value, approximate: false))
    }

    @Test(arguments: [
        "Meet on 2026-12-29", "use 1/2 cup", "3-5 days", "v1.2.3", "Xcode-16.3",
        "15% off", "1+2.txt", "file1+2.txt", "a1+2b", "Total: 1+", "A: 1+2, B: 3+4",
        "hello\n1+2", "0.1.0", "订单号 029-1234-5678", "1-800-555-0100",
        "Total: 1,000 + 20 USD", "合计 5 + 1,200 元", "Preis: 2,50 + 1", "Cost 1_000 + 2",
        "A: 1+2. B: 4+5", "Open 1+2.txt", "Amount: 1 + 2.."
    ])
    func skipsAmbiguousInlineCandidates(_ input: String) {
        #expect(QuickCalculator.preview(input) == nil)
    }

    @Test(arguments: [
        "", " ", "doc", "计算器", "2026", "-12", "3.14", "(-3)", "1.2.3",
        "2026-12-29", "2024/2/29", " 2026/12/29 ", "2026-12-29.pdf",
        "Xcode-16.3", "100%计划.xlsx", "1+2.txt", "1+2;echo 3"
    ])
    func leavesOrdinarySearchesAlone(_ input: String) {
        #expect(QuickCalculator.evaluate(input) == .notExpression)
    }

    @Test(arguments: [
        ("1+2*3", "7"), ("(128 + 72) * 0.85", "170"), ("10-3-2", "5"),
        ("12/4", "3"), ("24 / 3 × 2", "16"), ("(-3+5)×4", "8"),
        ("1 - (-2)", "3"), ("5*−2", "-10"), ("-12 ÷ +4", "-3"),
        ("0.1+0.2", "0.3"), ("0.9 - .90", "0"), ("1.250 * 0.4", "0.5"),
        ("15%", "0.15"), ("200 × 15%", "30"), ("200+15%", "200.15"),
        ("-(10+15)%", "-0.25"), ("2026 - 12 - 29", "1985"),
        ("2025-02-29", "1994"), ("10000000000000001-10000000000000000", "1")
    ])
    func evaluatesCompleteExpressions(_ input: String, _ output: String) {
        #expect(QuickCalculator.evaluate(input) == .value(output, approximate: false))
    }

    @Test func reducedPrecisionNeverOffersZeroForANonzeroValue() {
        for precision in [2, 4, 6, 8, 12] {
            let divisor = "1" + String(repeating: "0", count: precision + 1)
            let expected: QuickCalculator.Result = precision < 12 ? .insufficientPrecision : .outOfRange
            #expect(QuickCalculator.evaluate("1/" + divisor, precision: precision) == expected)
            #expect(QuickCalculator.evaluate("-1/" + divisor, precision: precision) == expected)
            #expect(QuickCalculator.evaluate("0/" + divisor, precision: precision) == .value("0", approximate: false))
        }
    }

    @Test func roundsOnlyTheFinalResult() {
        #expect(QuickCalculator.evaluate("1/3") == .value("0.333333333333", approximate: true))
        #expect(QuickCalculator.evaluate("-2/3") == .value("-0.666666666667", approximate: true))
        #expect(QuickCalculator.evaluate("1/1000000000000") == .value("0.000000000001", approximate: false))
        #expect(QuickCalculator.evaluate("1/10000000000000") == .outOfRange)
        #expect(QuickCalculator.evaluate("1/10000000000000*10") == .value("0.000000000001", approximate: false))
        let large = "1" + String(repeating: "0", count: 37)
        #expect(QuickCalculator.evaluate(large + "+0.01") == .value(large, approximate: true))
    }

    @Test func repeatingFractionsAndLargeCancellationsKeepTheirExactValue() {
        let large = "1" + String(repeating: "0", count: 37)
        for number in ["1", "10", "98765", large] {
            #expect(QuickCalculator.evaluate("(\(number)/3)*3-\(number)") == .value("0", approximate: false))
            #expect(QuickCalculator.evaluate("(\(number)+0.01)-\(number)") == .value("0.01", approximate: false))
            #expect(QuickCalculator.evaluate("\(number)-(\(number)+0.01)") == .value("-0.01", approximate: false))
        }
        #expect(QuickCalculator.evaluate("1/(1/3*3-1)") == .divisionByZero)
        #expect(QuickCalculator.evaluate("1/3+1/3+1/3") == .value("1", approximate: false))
        #expect(QuickCalculator.evaluate("-1/8", precision: 2) == .value("-0.13", approximate: true))
        #expect(QuickCalculator.evaluate("1/8", precision: 2) == .value("0.13", approximate: true))
    }

    @Test(arguments: ["12+", "1 - ", "5 * -", "4 / (", "1+2.", "(1+2", "1+."])
    func waitsForTheNextToken(_ input: String) {
        #expect(QuickCalculator.evaluate(input) == .incomplete)
    }

    @Test(arguments: ["1+2)", "1+()", "1..2*3", "2××3", "1+2 3", "7%%", "1+2(3)", "2 / * 5"])
    func rejectsInvalidExpressions(_ input: String) {
        #expect(QuickCalculator.evaluate(input) == .invalid)
    }

    @Test(arguments: ["1/0", "0 ÷ -0", "2/(5-5)"])
    func detectsDivisionByZero(_ input: String) {
        #expect(QuickCalculator.evaluate(input) == .divisionByZero)
    }

    @Test func boundsApplyOnlyToExpressions() {
        let nested = String(repeating: "(", count: 16) + "1+2" + String(repeating: ")", count: 16)
        #expect(QuickCalculator.evaluate(nested) == .value("3", approximate: false))
        #expect(QuickCalculator.evaluate("(\(nested))") == .outOfRange)

        let expression = String(repeating: "1+", count: 127) + "10"
        #expect(QuickCalculator.evaluate(expression) == .value("137", approximate: false))
        #expect(QuickCalculator.evaluate(expression + "0") == .outOfRange)
        #expect(QuickCalculator.evaluate(expression + ".pdf") == .notExpression)

        let large = String(repeating: "9", count: 38)
        #expect(QuickCalculator.evaluate(large + "1+1") == .outOfRange)
        #expect(QuickCalculator.evaluate(large + "*" + large) == .outOfRange)
    }
}
