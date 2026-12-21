import Foundation

/// Local, advisory checks only. Translation may legitimately reorder or reformat values.
enum TranslationReview {
    private enum Kind: CaseIterable {
        case link, email, variable, number

        var title: String {
            switch self {
            case .link: L10n.tr("链接差异")
            case .email: L10n.tr("邮箱差异")
            case .variable: L10n.tr("变量差异")
            case .number: L10n.tr("数字差异")
            }
        }
    }

    private struct Key: Hashable {
        let kind: Kind
        let value: String
    }

    private struct Item {
        let key: Key
        let display: String
    }

    static func warning(source: String, translation: String) -> String? {
        guard !translation.isEmpty, source != translation else { return nil }
        let original = items(in: source)
        let translated = items(in: translation)
        guard !original.isEmpty || !translated.isEmpty else { return nil }

        var balance: [Key: Int] = [:]
        for item in original { balance[item.key, default: 0] += 1 }
        for item in translated { balance[item.key, default: 0] -= 1 }
        guard balance.values.contains(where: { $0 != 0 }) else { return nil }

        // Prefer the first difference in reading order, independent of dictionary ordering.
        for kind in Kind.allCases {
            let missing = original.first { $0.key.kind == kind && balance[$0.key, default: 0] > 0 }
            let added = translated.first { $0.key.kind == kind && balance[$0.key, default: 0] < 0 }
            let title = kind.title
            switch (missing?.display, added?.display) {
            case let (before?, after?):
                return before == after ? title : "\(title) \(before) → \(after)"
            case let (before?, nil): return title + " · " + L10n.tr("缺少 %@", before)
            case let (nil, after?): return title + " · " + L10n.tr("新增 %@", after)
            case (nil, nil): continue
            }
        }
        return nil
    }

    private static let currency = #"(?:US\$|CN¥|[$€£¥₩]|USD|EUR|GBP|CNY|RMB|JPY|KRW|人民币|美元|欧元|英镑|日元|韩元)"#
    private static let amount = #"(?:[0-9]{1,3}(?:[.,'’\h][0-9]{3})+(?![0-9])(?:[.,][0-9]+)?|[0-9]+(?:[.,][0-9]+)?)"#
    private static let amounts = try? NSRegularExpression(pattern: amount)
    private static let specialMarkers = try? NSRegularExpression(
        pattern: #"[+−‰%@:{元-]|www\.|百分之|\#(currency)"#, options: .caseInsensitive
    )

    // Match opaque spans first so URL parameters and positional format indices never
    // enter the number comparison. The left boundary prevents rescanning a long word
    // for a missing @ from every position.
    private static let tokens: NSRegularExpression? = {
        let sign = #"(?<![0-9])[-+−]"#
        let format = #"(?<!%)%(?:[0-9]+\$)?[-+#]*[0-9]*(?:\.[0-9]+)?(?:hh|ll|[hljztL])?[@diuoxfegacsp]"#
        let patterns = [
            #"((?:https?://|www\.)[a-z0-9._~:/?#@!$&'()*+,;=%\[\]-]+)"#,
            #"((?<![a-z0-9_.+%-])[a-z0-9_.+%-]+@[a-z0-9.-]+\.[a-z]{2,})"#,
            #"(\{\{\h*[\w.-]+\h*\}\}|\$?\{[\w.-]+\}|\#(format))"#,
            // Captures 4–6: optional currency / percent prefix, value and suffix.
            #"(?:\#(sign)\h*)?(?:(\#(currency)|百分之)\h*(?:[-+−]\h*)?)?(\#(amount))(?:\h*((?!\#(format))%|‰|\#(currency)(?![a-z0-9])|元))?"#
        ]
        return try? NSRegularExpression(pattern: patterns.joined(separator: "|"), options: .caseInsensitive)
    }()

    private static let markers = CharacterSet(charactersIn: "0123456789０１２３４５６７８９:@{%：＠｛％wW")
    private static let punctuation = CharacterSet(charactersIn: ".,;:!?')]")

    private static func items(in input: String) -> [Item] {
        guard input.rangeOfCharacter(from: markers) != nil, let tokens else { return [] }
        let normalized = input.folding(options: .widthInsensitive, locale: nil)
        let text = normalized as NSString
        let range = NSRange(location: 0, length: text.length)
        // Without any opaque token, sign or unit, only the numeric branch can match.
        let plainAmounts: NSRegularExpression?
        if let specialMarkers, specialMarkers.firstMatch(in: normalized, range: range) == nil {
            plainAmounts = amounts
        } else {
            plainAmounts = nil
        }
        var result: [Item] = []
        (plainAmounts ?? tokens).enumerateMatches(in: normalized, range: range) { match, _, _ in
            guard let match else { return }
            func field(_ index: Int) -> String? {
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : text.substring(with: range)
            }
            var display = text.substring(with: match.range)
            let key: Key
            if plainAmounts != nil {
                key = Key(kind: .number, value: canonicalNumber(display))
            } else if let link = field(1) {
                display = link.trimmingCharacters(in: punctuation)
                // Ignore only scheme/host casing. The rest of a URL may be case-sensitive.
                let authority = display.range(of: "://")?.upperBound ?? display.startIndex
                let path = display[authority...].firstIndex(where: { "/?#".contains($0) }) ?? display.endIndex
                key = Key(kind: .link, value: display[..<path].lowercased() + String(display[path...]))
            } else if let email = field(2) {
                key = Key(kind: .email, value: email.lowercased())
            } else if let variable = field(3) {
                key = Key(kind: .variable, value: variable.filter { !$0.isWhitespace })
            } else if let number = field(5) {
                let negative = display.contains("-") || display.contains("−")
                let unit = canonicalUnit(field(4) ?? field(6) ?? "")
                let value = canonicalNumber(number)
                key = Key(kind: .number, value: unit + (negative && value != "0" ? "-" : "") + value)
            } else {
                return
            }
            if display.count > 30 { display = String(display.prefix(16)) + "…" + String(display.suffix(10)) }
            result.append(Item(key: key, display: display))
        }
        return result
    }

    private static func canonicalUnit(_ unit: String) -> String {
        switch unit.uppercased() {
        case "$", "US$", "美元": return "USD"
        case "€", "欧元": return "EUR"
        case "£", "英镑": return "GBP"
        case "¥", "CN¥", "RMB", "人民币", "元": return "CNY"
        case "日元": return "JPY"
        case "₩", "韩元": return "KRW"
        case "百分之": return "%"
        default: return unit.uppercased()
        }
    }

    /// Work on the digit string to preserve precision for amounts and long identifiers.
    private static func canonicalNumber(_ input: String) -> String {
        // Keep significant zeros in identifiers but accept unpadded dates and times.
        if input.allSatisfy(\.isNumber) {
            return input.first == "0" && input.count == 2 ? String(input.dropFirst()) : input
        }
        let parts = input.split(whereSeparator: { $0 == "." || $0 == "," })
        var decimal = false
        if let last = parts.last, parts.count > 1 {
            let mixed = input.contains(".") && input.contains(",")
            // A single decimal point may denote three-place precision (e.g. 1.250 kg).
            // Flag a possible x1000 change rather than silently treating it as grouping.
            decimal = mixed || (parts.count == 2 && input.contains(".")) || last.count != 3
                || parts[0] == "0" || parts[0].count > 3
        }
        let whole = decimal ? parts.dropLast() : parts[...]
        let digits = whole.joined().filter(\.isNumber).drop(while: { $0 == "0" })
        var value = digits.isEmpty ? "0" : String(digits)
        if decimal, let last = parts.last {
            var fraction = last
            while fraction.last == "0" { fraction.removeLast() }
            if !fraction.isEmpty { value += "." + fraction }
        }
        return value
    }
}
