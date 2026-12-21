import Foundation

struct DocumentReadingIndex: Sendable {
    struct Entry: Identifiable, Equatable, Sendable {
        let segmentID: Int
        let title: String
        let level: Int

        var id: Int { segmentID }
    }

    private(set) var entries: [Entry] = []
    private var pages: [Int: Int] = [:]

    func firstSegment(onPage number: Int) -> Int? { pages[number] }

    private var locations: [Int: (position: Int, entryIndex: Int)] = [:]

    func position(for segmentID: Int) -> Int? {
        locations[segmentID]?.position
    }

    func entry(for segmentID: Int) -> Entry? {
        guard let location = locations[segmentID] else { return nil }
        return entries[location.entryIndex]
    }

    @concurrent
    static func build(_ segments: [TranslationSegment]) async throws -> Self {
        try Task.checkCancellation()
        var index = Self()
        index.locations.reserveCapacity(segments.count)
        var lastPage: Int?
        var lastMinute: String?
        var hasStructure = false

        for (position, segment) in segments.enumerated() {
            try Task.checkCancellation()
            if let page = segment.pageNumber, page > 0 {
                if page != lastPage {
                    index.pages[page] = segment.id
                    index.entries.append(Entry(segmentID: segment.id, title: L10n.tr("第 %@ 页", String(page)), level: 1))
                    lastPage = page
                }
                hasStructure = true
            } else if segment.kind == .subtitleCue, let minute = minuteLabel(segment.timeRangeLabel) {
                if minute != lastMinute {
                    index.entries.append(Entry(segmentID: segment.id, title: minute, level: 1))
                    lastMinute = minute
                }
                hasStructure = true
            } else if segment.kind.isHeading {
                let title = segment.sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
                index.entries.append(Entry(segmentID: segment.id, title: title, level: segment.kind.headingLevel))
                hasStructure = true
            } else if !hasStructure && position.isMultiple(of: 50) {
                let title = segment.kind == .subtitleCue
                    ? L10n.tr("第 %@ 条", String(segment.ordinal))
                    : L10n.tr("第 %@ 段", String(segment.ordinal))
                index.entries.append(Entry(segmentID: segment.id, title: title, level: 1))
            }
            index.locations[segment.id] = (position, index.entries.count - 1)
        }
        return index
    }

    @concurrent
    static func matches(_ segments: [TranslationSegment], query: String) async throws -> [Int] {
        try Task.checkCancellation()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        var matches: [Int] = []
        for segment in segments {
            try Task.checkCancellation()
            if segment.sourceText.localizedCaseInsensitiveContains(term)
                || segment.translatedText?.localizedCaseInsensitiveContains(term) == true {
                matches.append(segment.id)
            }
        }
        return matches
    }

    private static func minuteLabel(_ timing: String?) -> String? {
        guard let start = timing?.split(maxSplits: 1, whereSeparator: \.isWhitespace).first else { return nil }
        let parts = start.prefix { $0 != "." && $0 != "," }.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count),
              let hours = parts.count == 3 ? Int(parts[0]) : 0, hours >= 0,
              let minutes = Int(parts[parts.count - 2]), (0..<60).contains(minutes),
              let seconds = Int(parts[parts.count - 1]), (0..<60).contains(seconds) else { return nil }
        return String(format: "%02ld:%02ld:00", hours, minutes)
    }
}
