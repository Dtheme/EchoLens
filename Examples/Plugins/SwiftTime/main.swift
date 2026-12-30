import Foundation

struct Request: Decodable {
    let version: Int
    let command: String
    let query: String
    let language: String
    let settings: [String: String]?
}

struct Item: Encodable {
    let text: String
    let subtitle: String
}

struct Response: Encodable {
    let version = 1
    var items: [Item] = []
    var message: String?
}

enum InputError: Error {
    case invalid, skipped, repeated
}

struct TimeTools {
    let chinese: Bool
    let settings: [String: String]

    private var defaultZone: TimeZone {
        guard let value = settings["zone"], value != "local" else { return .current }
        return TimeZone(identifier: value) ?? .current
    }

    func label(_ zh: String, _ en: String) -> String { chinese ? zh : en }

    func convert(_ request: Request) -> Response {
        do {
            let query = request.query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard query.unicodeScalars.count <= 8_000 else { throw InputError.invalid }
            switch request.command {
            case "ts": return Response(items: try timestamps(query))
            case "date": return Response(items: try arithmetic(query))
            default: throw InputError.invalid
            }
        } catch InputError.skipped {
            return Response(message: label("该时区的这个时间不存在，请调整日期或时间。",
                                           "This local time does not exist. Choose another time."))
        } catch InputError.repeated {
            return Response(message: label("夏令时回拨导致时间重复，请指定偏移量，例如 -04:00。",
                                           "This time occurs twice. Specify an offset such as -04:00."))
        } catch {
            if request.command == "date" {
                return Response(message: label("试试 今天 +7天、2026-12-31 +5bd 或 2026-01-01 .. 2026-02-01",
                                               "Try today +7d, 2026-12-31 +5bd or 2026-01-01 .. 2026-02-01"))
            }
            return Response(message: label("输入秒、毫秒、now，或日期时间，例如 2023-11-15 06:13:20 +08:00",
                                           "Enter seconds, milliseconds, now or a date like 2023-11-15 06:13:20 +08:00"))
        }
    }

    private func timestamps(_ query: String) throws -> [Item] {
        let (source, zone) = try splitZone(query)
        let milliseconds: Int64
        let isNumeric: Bool
        if let number = captures(#"^([+-]?[0-9]{1,15})(?:\.([0-9]{1,3}))?(ms|s)?$"#, source) {
            let digits = number[0].filter(\.isNumber)
            let ms = number[2] == "ms" || (number[2].isEmpty && digits.count > 10 && number[1].isEmpty)
            guard let value = Int64(number[0]), !ms || number[1].isEmpty else { throw InputError.invalid }
            let fraction = Int64((number[1] + "000").prefix(3)) ?? 0
            milliseconds = ms ? value : value * 1000 + (source.hasPrefix("-") ? -fraction : fraction)
            isNumeric = true
        } else {
            milliseconds = Int64((try localDate(source, in: zone).timeIntervalSince1970 * 1000).rounded())
            isNumeric = false
        }
        let date = Date(timeIntervalSince1970: Double(milliseconds) / 1000)
        guard inRange(date, in: .gmt), inRange(date, in: zone) else { throw InputError.invalid }
        let fraction = milliseconds % 1000
        let format = fraction == 0 ? "yyyy-MM-dd HH:mm:ss" : "yyyy-MM-dd HH:mm:ss.SSS"
        let seconds = milliseconds / 1000 - (fraction < 0 ? 1 : 0)
        var numbers = [
            Item(text: "\(seconds)", subtitle: label("Unix 秒", "Unix seconds")),
            Item(text: "\(milliseconds)", subtitle: label("Unix 毫秒", "Unix milliseconds"))
        ]
        if settings["unit"] == "ms" { numbers.swapAt(0, 1) }
        if fraction != 0 {
            let sign = milliseconds < 0 ? "-" : ""
            let precise = sign + "\(abs(milliseconds) / 1000)." + String(format: "%03d", abs(fraction))
            numbers.append(Item(text: precise, subtitle: label("秒，含小数", "Fractional seconds")))
        }
        var dates = [Item(text: display(date, format, zone), subtitle: zone.identifier)]
        let offset = zone.secondsFromGMT(for: date)
        let localOffset = TimeZone.current.secondsFromGMT(for: date)
        if offset != localOffset && inRange(date, in: .current) {
            dates.append(Item(text: display(date, format, .current), subtitle: label("本地时间", "Local time")))
        }
        if offset != 0 && localOffset != 0 {
            dates.append(Item(text: display(date, format, .gmt), subtitle: "UTC"))
        }
        if settings["iso"] != "false" {
            dates.append(Item(text: display(date, "yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", .gmt), subtitle: "ISO 8601"))
        }
        return isNumeric ? dates + numbers : numbers + dates
    }

    private func splitZone(_ input: String) throws -> (String, TimeZone) {
        let aliases = ["北京时间": "Asia/Shanghai", "北京": "Asia/Shanghai", "上海": "Asia/Shanghai",
                       "东京": "Asia/Tokyo", "纽约": "America/New_York", "伦敦": "Europe/London"]
        if let space = input.lastIndex(of: " ") {
            let suffix = String(input[input.index(after: space)...])
            // Foundation normalizes invalid minute fields in GMT identifiers.
            let offset = suffix.range(of: #"^(GMT|UTC)[+-]"#, options: .regularExpression) != nil
            let hoursOnly = suffix.range(of: #"^(GMT|UTC)[+-](0?[0-9]|1[0-4])$"#, options: .regularExpression) != nil
            if (!offset || hoursOnly), let zone = TimeZone(identifier: aliases[suffix] ?? suffix) {
                return (String(input[..<space]).trimmingCharacters(in: .whitespaces), zone)
            }
        }
        if input.hasSuffix("Z") {
            return (String(input.dropLast()).trimmingCharacters(in: .whitespaces), .gmt)
        }
        if let parts = captures(#"^(.+?)\s*(?:UTC|GMT)?([+-])([0-9]{2}):?([0-9]{2})$"#, input),
           let hours = Int(parts[2]), let minutes = Int(parts[3]), minutes < 60, hours * 60 + minutes <= 840,
           let zone = TimeZone(secondsFromGMT: (hours * 60 + minutes) * (parts[1] == "-" ? -60 : 60)) {
            return (parts[0], zone)
        }
        return (input, defaultZone)
    }

    private func localDate(_ source: String, in zone: TimeZone) throws -> Date {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = zone
        switch source.lowercased() {
        case "now", "现在": return Date()
        case "today", "今天": return calendar.startOfDay(for: Date())
        case "tomorrow", "明天": return try add(1, .day, to: calendar.startOfDay(for: Date()), in: calendar)
        case "yesterday", "昨天": return try add(-1, .day, to: calendar.startOfDay(for: Date()), in: calendar)
        default: break
        }
        let pattern = #"^([0-9]{4})[-/]([0-9]{1,2})[-/]([0-9]{1,2})(?:[ Tt]([0-9]{1,2}):([0-9]{2})(?::([0-9]{2})(?:\.([0-9]{1,3}))?)?)?$"#
        guard !source.contains("-") || !source.contains("/"),
              let parts = captures(pattern, source) else { throw InputError.invalid }
        let fields = parts.prefix(6).map { Int($0) ?? 0 }
        let canonical = String(format: "%04d-%02d-%02d %02d:%02d:%02d", arguments: fields)
        let parser = formatter("yyyy-MM-dd HH:mm:ss", .gmt)
        guard fields[0] > 0, let civil = parser.date(from: canonical),
              parser.string(from: civil) == canonical else { throw InputError.invalid }

        // A local clock reading can map to zero or two instants at a DST transition.
        let offsets = Set([-129_600.0, 0, 129_600].map { zone.secondsFromGMT(for: civil.addingTimeInterval($0)) })
        let matches = offsets.compactMap { offset -> Date? in
            let instant = civil.addingTimeInterval(-Double(offset))
            return zone.secondsFromGMT(for: instant) == offset ? instant : nil
        }
        guard let instant = matches.first else { throw InputError.skipped }
        guard matches.count == 1 else { throw InputError.repeated }
        let ms = Double((parts[6] + "000").prefix(3)) ?? 0
        return instant.addingTimeInterval(ms / 1000)
    }

    private func arithmetic(_ query: String) throws -> [Item] {
        let zone = defaultZone
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = zone
        let dates = query.components(separatedBy: "..").map { $0.trimmingCharacters(in: .whitespaces) }
        if dates.count == 2 {
            let start = calendar.startOfDay(for: try localDate(dates[0], in: zone))
            let end = calendar.startOfDay(for: try localDate(dates[1], in: zone))
            guard let days = calendar.dateComponents([.day], from: start, to: end).day else { throw InputError.invalid }
            var weekdays = abs(days) / 7 * 5
            for n in 0..<(abs(days) % 7) {
                let date = try add(n, .day, to: min(start, end), in: calendar)
                if isWeekday(date, calendar) { weekdays += 1 }
            }
            return [
                Item(text: "\(days)", subtitle: label("相隔天数", "Days apart")),
                Item(text: "\(weekdays)", subtitle: label("周一至周五，不计结束日", "Weekdays, end excluded"))
            ]
        }

        let pattern = #"^(.+?)\s*([+-])\s*([0-9]{1,4})\s*(bd|mo|d|w|y|天|周|月|年|工作日)$"#
        var date: Date
        if let parts = captures(pattern, query.lowercased()), let amount = Int(parts[2]) {
            date = try localDate(parts[0], in: zone)
            let sign = parts[1] == "+" ? 1 : -1
            switch parts[3] {
            case "bd", "工作日":
                let weeks = max(0, amount - 1) / 5
                date = try add(weeks * 7 * sign, .day, to: date, in: calendar)
                var left = amount - weeks * 5
                while left > 0 {
                    date = try add(sign, .day, to: date, in: calendar)
                    if isWeekday(date, calendar) { left -= 1 }
                }
            case "mo", "月": date = try addMonths(amount * sign, to: date, in: zone)
            case "y", "年": date = try addMonths(amount * sign * 12, to: date, in: zone)
            case "w", "周": date = try add(amount * sign * 7, .day, to: date, in: calendar)
            default: date = try add(amount * sign, .day, to: date, in: calendar)
            }
        } else {
            date = try localDate(query, in: zone)
        }
        guard inRange(date, in: zone) else { throw InputError.invalid }
        return [
            Item(text: display(date, "yyyy-MM-dd", zone), subtitle: display(date, "EEEE", zone)),
            Item(text: display(date, "YYYY-'W'ww", zone), subtitle: label("ISO 周", "ISO week")),
            Item(text: display(date, "D", zone),
                 subtitle: label("年内第几天", "Day of year"))
        ]
    }

    private func isWeekday(_ date: Date, _ calendar: Calendar) -> Bool {
        (2...6).contains(calendar.component(.weekday, from: date))
    }

    private func addMonths(_ months: Int, to date: Date, in zone: TimeZone) throws -> Date {
        let parts = display(date, "yyyy-MM-dd", zone).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { throw InputError.invalid }
        let index = (parts[0] - 1) * 12 + parts[1] - 1 + months
        guard (0..<(9999 * 12)).contains(index) else { throw InputError.invalid }
        let year = index / 12 + 1
        let month = index % 12 + 1
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let length = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
        let target = String(format: "%04d-%02d-%02d", year, month, min(parts[2], length))
        return try localDate(target, in: zone)
    }

    private func add(_ amount: Int, _ part: Calendar.Component, to date: Date, in calendar: Calendar) throws -> Date {
        guard let value = calendar.date(byAdding: part, value: amount, to: date) else { throw InputError.invalid }
        return value
    }

    private func inRange(_ date: Date, in zone: TimeZone) -> Bool {
        let local = date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))
        return (-62_135_596_800..<253_402_300_800).contains(local)
    }

    private func formatter(_ format: String, _ zone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: format == "EEEE" && chinese ? "zh_Hans" : "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .iso8601)
        formatter.timeZone = zone
        formatter.dateFormat = format
        // Use the same Gregorian rules on both sides of the historical 1582 cutover.
        formatter.gregorianStartDate = Date(timeIntervalSince1970: -70_000_000_000)
        return formatter
    }

    private func display(_ date: Date, _ format: String, _ zone: TimeZone) -> String {
        formatter(format, zone).string(from: date)
    }

    private func captures(_ pattern: String, _ text: String) -> [String]? {
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            guard let range = Range(match.range(at: index), in: text) else { return "" }
            return String(text[range])
        }
    }
}

let input = FileHandle.standardInput.readDataToEndOfFile()
guard let request = try? JSONDecoder().decode(Request.self, from: input), request.version == 1 else { exit(2) }
let response = TimeTools(chinese: request.language.hasPrefix("zh"), settings: request.settings ?? [:]).convert(request)
FileHandle.standardOutput.write(try JSONEncoder().encode(response))
