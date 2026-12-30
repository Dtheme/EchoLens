// Each digit comes from a literal or a percent sign in a length-limited expression.
// Keep fractions exact until display so cancellation and zero divisors stay reliable.
struct CalculatorNumber {
    static let digitLimit = 38
    private let numerator: Magnitude
    private let denominator: Magnitude
    private let negative: Bool

    init(_ literal: Substring) {
        let places = literal.lastIndex(of: ".").map { literal.distance(from: $0, to: literal.endIndex) - 1 } ?? 0
        self.init(Magnitude(literal.reversed().compactMap(\.wholeNumberValue)), .one.shifted(places), false)
    }

    private init(_ numerator: Magnitude, _ denominator: Magnitude, _ negative: Bool) {
        self.numerator = numerator
        self.denominator = numerator.isZero ? .one : denominator
        self.negative = !numerator.isZero && negative
    }

    var isZero: Bool { numerator.isZero }
    var inRange: Bool {
        numerator.count < denominator.count + Self.digitLimit || numerator < denominator.shifted(Self.digitLimit)
    }

    static prefix func - (value: Self) -> Self {
        Self(value.numerator, value.denominator, !value.negative)
    }

    static func + (a: Self, b: Self) -> Self {
        let left = a.numerator * b.denominator
        let right = b.numerator * a.denominator
        let divisor = a.denominator * b.denominator
        if a.negative == b.negative { return Self(left + right, divisor, a.negative) }
        if left < right { return Self(right - left, divisor, b.negative) }
        return Self(left - right, divisor, a.negative)
    }

    static func * (a: Self, b: Self) -> Self {
        Self(a.numerator * b.numerator, a.denominator * b.denominator, a.negative != b.negative)
    }

    func divided(by other: Self) -> Self? {
        guard !other.isZero else { return nil }
        return Self(numerator * other.denominator, denominator * other.numerator, negative != other.negative)
    }

    func result(precision: Int) -> QuickCalculator.Result {
        guard !isZero else { return .value("0", approximate: false) }
        let shift = max(0, numerator.count - denominator.count)
        let wholeDigits = shift + (numerator < denominator.shifted(shift) ? 0 : 1)
        let scale = min(max(0, precision), 12, Self.digitLimit - wholeDigits)
        guard scale >= 0 else { return .outOfRange }

        var remainder = numerator.shifted(scale)
        var digits = [Int](repeating: 0, count: max(wholeDigits, 1) + scale)
        for place in digits.indices.reversed() {
            let unit = denominator.shifted(place)
            while remainder >= unit {
                remainder = remainder - unit
                digits[place] += 1
            }
            if remainder.isZero { break }
        }
        let rounded = remainder + remainder >= denominator ? Magnitude(digits) + .one : Magnitude(digits)
        guard !rounded.isZero else { return precision < 12 ? .insufficientPrecision : .outOfRange }
        guard rounded.count <= Self.digitLimit + scale else { return .outOfRange }
        var text = rounded.digits.reversed().map(String.init).joined()
        if scale > 0 {
            if text.count <= scale { text = String(repeating: "0", count: scale + 1 - text.count) + text }
            text.insert(".", at: text.index(text.endIndex, offsetBy: -scale))
            while text.last == "0" { text.removeLast() }
            if text.last == "." { text.removeLast() }
        }
        return .value(negative ? "-" + text : text, approximate: !remainder.isZero)
    }

    // Least significant digit first. Zero has no digits.
    private struct Magnitude: Comparable {
        static let one = Self([1])
        private(set) var digits: [Int]
        var isZero: Bool { digits.isEmpty }
        var count: Int { digits.count }

        init(_ digits: [Int]) {
            self.digits = digits
            while self.digits.last == 0 { self.digits.removeLast() }
        }

        func shifted(_ places: Int) -> Self {
            if isZero || places == 0 { return self }
            return Self(Array(repeating: 0, count: places) + digits)
        }

        static func < (a: Self, b: Self) -> Bool {
            if a.count != b.count { return a.count < b.count }
            return a.digits.reversed().lexicographicallyPrecedes(b.digits.reversed())
        }

        static func + (a: Self, b: Self) -> Self {
            var sum = [Int](repeating: 0, count: max(a.count, b.count) + 1)
            for i in 0..<(sum.count - 1) {
                if i < a.count { sum[i] += a.digits[i] }
                if i < b.count { sum[i] += b.digits[i] }
                if sum[i] >= 10 { sum[i] -= 10; sum[i + 1] += 1 }
            }
            return Self(sum)
        }

        static func - (a: Self, b: Self) -> Self {
            var difference = a.digits
            for i in difference.indices {
                if i < b.count { difference[i] -= b.digits[i] }
                if difference[i] < 0 { difference[i] += 10; difference[i + 1] -= 1 }
            }
            return Self(difference)
        }

        static func * (a: Self, b: Self) -> Self {
            if a.isZero || b.isZero { return Self([]) }
            if a == .one { return b }
            if b == .one { return a }
            var product = [Int](repeating: 0, count: a.count + b.count)
            for i in a.digits.indices {
                for j in b.digits.indices {
                    let value = product[i + j] + a.digits[i] * b.digits[j]
                    product[i + j] = value % 10
                    product[i + j + 1] += value / 10
                }
            }
            return Self(product)
        }
    }
}
