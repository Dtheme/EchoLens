import Foundation

enum QuickCalculator {
    enum Result: Equatable {
        case notExpression, incomplete
        case value(String, approximate: Bool)
        case invalid, divisionByZero, outOfRange, insufficientPrecision
    }

    struct Preview: Equatable {
        let result: Result
        let expression: String?
    }

    private static let locale = Locale(identifier: "en_US_POSIX")
    private static let symbols = "0123456789.()+-−*/×÷%"

    static func preview(_ input: String, precision: Int = 12) -> Preview? {
        let text = normalized(input)
        guard !text.contains(where: \.isNewline),
              text.wholeMatch(of: #/[0-9]{1,4}-[0-9]{2,4}-[0-9]{3,4}(-[0-9]{3,4})?/#) == nil else { return nil }
        let result = evaluateNormalized(text, precision: precision)
        if result != .notExpression { return Preview(result: result, expression: nil) }

        // In prose, leave dates, fractions, ranges and identifiers to the translator.
        guard text.count <= 256, text.contains(where: \.isLetter),
              text.firstMatch(of: #/[0-9][,_'’][0-9]/#) == nil else { return nil }
        var preview: Preview?
        let parts = text.split { !$0.isWhitespace && !symbols.contains($0) }
        for part in parts {
            guard part.contains(where: { "+*×÷".contains($0) }) || part.contains(" / ") || part.contains(" - ") else {
                continue
            }
            if part.startIndex > text.startIndex, part.first?.isWhitespace == false {
                let previous = text[text.index(before: part.startIndex)]
                if previous.isASCII && previous.isLetter { continue }
            }
            if part.endIndex < text.endIndex, part.last?.isWhitespace == false {
                let next = text[part.endIndex]
                if next.isASCII && next.isLetter { continue }
            }
            var expression = part.trimmingCharacters(in: .whitespaces)
            if expression.last == "." { expression.removeLast() }
            let value = evaluateNormalized(expression, precision: precision)
            guard case .value = value else { continue }
            guard preview == nil else { return nil }
            preview = Preview(result: value, expression: expression)
        }
        return preview
    }

    static func evaluate(_ input: String, precision: Int = 12) -> Result {
        evaluateNormalized(normalized(input), precision: precision)
    }

    private static func normalized(_ input: String) -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.folding(options: .widthInsensitive, locale: locale)
    }

    private static func evaluateNormalized(_ text: String, precision: Int) -> Result {
        guard text.dropFirst().contains(where: { "+-−*/×÷%".contains($0) }),
              text.contains(where: { $0.isASCII && $0.isNumber }),
              text.allSatisfy({ $0.isWhitespace || symbols.contains($0) }) else {
            return .notExpression
        }
        guard text.count <= 256 else { return .outOfRange }
        guard !isDate(text) else { return .notExpression }

        var parser = Parser(rest: text[...])
        do {
            let value = try parser.sum(depth: 0)
            guard parser.rest.isEmpty else { return .invalid }
            guard parser.hasOperation else { return .notExpression }
            return value.result(precision: precision)
        } catch Failure.incomplete {
            return .incomplete
        } catch Failure.divisionByZero {
            return .divisionByZero
        } catch Failure.outOfRange {
            return .outOfRange
        } catch {
            return .invalid
        }
    }

    private static func isDate(_ text: String) -> Bool {
        guard (8...10).contains(text.count),
              let separator = text.dropFirst(4).first, separator == "-" || separator == "/" else { return false }
        let parts = text.split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count <= 2, parts[2].count <= 2,
              parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]) else { return false }
        return DateComponents(year: year, month: month, day: day).isValidDate(in: Calendar(identifier: .gregorian))
    }

    private enum Failure: Error {
        case incomplete, invalid, divisionByZero, outOfRange
    }

    private struct Parser {
        var rest: Substring
        var hasOperation = false

        mutating func consume(_ symbols: String) -> Character? {
            rest = rest.drop(while: \.isWhitespace)
            guard let token = rest.first, symbols.contains(token) else { return nil }
            return rest.removeFirst()
        }

        mutating func sum(depth: Int) throws -> CalculatorNumber {
            var value = try product(depth: depth)
            while let op = consume("+-−") {
                let right = try product(depth: depth)
                value = try apply(op, value, right)
            }
            return value
        }

        mutating func product(depth: Int) throws -> CalculatorNumber {
            var value = try factor(depth: depth)
            while let op = consume("*/×÷") {
                let right = try factor(depth: depth)
                value = try apply(op, value, right)
            }
            return value
        }

        mutating func apply(_ op: Character, _ lhs: CalculatorNumber, _ rhs: CalculatorNumber) throws -> CalculatorNumber {
            hasOperation = true
            let value: CalculatorNumber
            switch op {
            case "+": value = lhs + rhs
            case "-", "−": value = lhs + -rhs
            case "*", "×": value = lhs * rhs
            case "/", "÷":
                guard let quotient = lhs.divided(by: rhs) else { throw Failure.divisionByZero }
                value = quotient
            default: throw Failure.invalid
            }
            guard value.inRange else { throw Failure.outOfRange }
            return value
        }

        mutating func factor(depth: Int) throws -> CalculatorNumber {
            let sign = consume("+-−")
            var value: CalculatorNumber
            if consume("(") != nil {
                guard depth < 16 else { throw Failure.outOfRange }
                value = try sum(depth: depth + 1)
                guard consume(")") != nil else { throw rest.isEmpty ? Failure.incomplete : Failure.invalid }
            } else {
                value = try number()
            }
            if consume("%") != nil {
                value = try apply("/", value, CalculatorNumber("100"))
            }
            return sign == "-" || sign == "−" ? -value : value
        }

        mutating func number() throws -> CalculatorNumber {
            guard !rest.isEmpty else { throw Failure.incomplete }
            let literal = rest.prefix { $0.isNumber || $0 == "." }
            guard !literal.isEmpty, literal.filter({ $0 == "." }).count <= 1 else { throw Failure.invalid }
            rest = rest.dropFirst(literal.count)
            if literal.last == "." { throw rest.isEmpty ? Failure.incomplete : Failure.invalid }

            let digits = literal.filter(\.isNumber).drop(while: { $0 == "0" })
            guard digits.count <= CalculatorNumber.digitLimit else { throw Failure.outOfRange }
            return CalculatorNumber(literal)
        }
    }
}
