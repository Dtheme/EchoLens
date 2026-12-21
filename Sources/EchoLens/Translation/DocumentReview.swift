import Foundation

/// A snapshot of the rows needing attention. Recheck only the edited row after a correction.
struct DocumentReview: Sendable {
    private(set) var flagged: [TranslationSegment] = []
    private(set) var warnings: [Int: String] = [:]

    @concurrent
    static func scan(_ segments: [TranslationSegment]) async throws -> DocumentReview {
        var result = DocumentReview()
        for segment in segments {
            try Task.checkCancellation()
            guard let message = message(for: segment) else { continue }
            result.flagged.append(segment)
            result.warnings[segment.id] = message
        }
        return result
    }

    mutating func recheck(_ segment: TranslationSegment) {
        let index = flagged.firstIndex(where: { $0.id == segment.id })
        if let message = Self.message(for: segment) {
            warnings[segment.id] = message
            if let index {
                flagged[index] = segment
            } else {
                let next = flagged.firstIndex { $0.ordinal > segment.ordinal } ?? flagged.endIndex
                flagged.insert(segment, at: next)
            }
        } else if let index {
            flagged.remove(at: index)
            warnings[segment.id] = nil
        }
    }

    private static func message(for segment: TranslationSegment) -> String? {
        guard let text = segment.translatedText, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return L10n.tr("缺少译文")
        }
        if segment.kind == .subtitleCue, !BatchDocumentTranslator.preservesSubtitleTags(text, source: segment.sourceText) {
            return L10n.tr("字幕标记差异")
        }
        return TranslationReview.warning(source: segment.sourceText, translation: text)
    }
}
