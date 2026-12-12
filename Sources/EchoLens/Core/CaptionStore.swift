import Foundation
import Observation

/// In-memory list of recent captions shown by the UI. Thread: main actor.
@MainActor
@Observable
final class CaptionStore {
    /// Recent captions in delivery order. Overlap supplements have a separate limit.
    private(set) var items: [Caption] = [] {
        didSet { revision &+= 1 }
    }
    /// Up to the 5 most recent finalized captions in chronological delivery order.
    private(set) var recentFinals: [Caption] = []
    private(set) var revision = 0
    /// Incremented whenever a caption becomes final (handy for UI triggers).
    private(set) var finalizedCount = 0
    /// Captions whose translation is currently receiving streamed tokens.
    private(set) var streamingIDs: Set<UUID> = []

    // The visible collection drives observation. Reindexing a full store after
    // eviction must not emit hundreds of extra notifications on the main actor.
    @ObservationIgnored private var indexByID: [UUID: Int] = [:]
    @ObservationIgnored private var supplementCount = 0
    private let maxItems = 300
    private let maxSupplements = 24

    /// Insert or update the caption for a transcript event. The event's
    /// `segmentID` is used as the caption id.
    @discardableResult
    func upsert(source: AudioSource, speaker: String, event: TranscriptEvent, target: SpeechLanguage,
                detectedSpeaker: CaptionSpeaker? = nil) -> Caption {
        let now = Date()
        if let idx = indexByID[event.segmentID] {
            var c = items[idx]
            if c.isFinal {
                return detectedSpeaker.flatMap { updateSpeaker(id: c.id, detectedSpeaker: $0) } ?? c
            }
            if let detectedSpeaker { c.detectedSpeaker = detectedSpeaker }
            c.original = event.text
            if c.sourceLanguage != event.language || c.targetLanguage != target {
                c.sourceLanguage = event.language
                c.targetLanguage = target
                c.translation = nil
                c.translationEngine = nil
                finishStreaming(for: c.id)
            }
            let becameFinal = !c.isFinal && event.isFinal
            c.isFinal = c.isFinal || event.isFinal
            c.updatedAt = now
            c.speechUpdatedAt = now
            items[idx] = c
            if becameFinal {
                finalizedCount += 1
                syncRecentFinals()
            }
            return c
        }
        let c = Caption(
            id: event.segmentID, source: source, speaker: speaker,
            original: event.text, translation: nil, translationEngine: nil,
            sourceLanguage: event.language, targetLanguage: target,
            isFinal: event.isFinal, startedAt: now, updatedAt: now, speechUpdatedAt: now,
            detectedSpeaker: detectedSpeaker
        )
        items.append(c)
        indexByID[c.id] = items.count - 1
        if event.isFinal { finalizedCount += 1 }
        var evictedFinalID: UUID?
        if items.count - supplementCount > maxItems,
           let evicted = items.firstIndex(where: { $0.isFinal && !$0.isOverlapSupplement })
            ?? items.firstIndex(where: { !$0.isOverlapSupplement }) {
            let removed = items.remove(at: evicted)
            indexByID.removeValue(forKey: removed.id)
            reindex(from: evicted)
            finishStreaming(for: removed.id)
            if removed.isFinal { evictedFinalID = removed.id }
        }
        if event.isFinal || (evictedFinalID != nil && recentFinals.contains(where: { $0.id == evictedFinalID })) {
            syncRecentFinals()
        }
        return c
    }

    @discardableResult
    func insertSupplement(_ caption: Caption) -> Bool {
        let hasTranslation = caption.translation.map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        guard caption.isOverlapSupplement, caption.isFinal,
              !caption.original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              hasTranslation || caption.sourceLanguage.matchesTranslationLanguage(caption.targetLanguage),
              indexByID[caption.id] == nil else { return false }
        items.append(caption)
        indexByID[caption.id] = items.count - 1
        finalizedCount += 1
        supplementCount += 1
        if supplementCount > maxSupplements,
           let oldest = items.firstIndex(where: \.isOverlapSupplement) {
            remove(id: items[oldest].id)
        }
        syncRecentFinals()
        return true
    }

    @discardableResult
    func updateSpeaker(id: UUID, detectedSpeaker: CaptionSpeaker?) -> Caption? {
        guard let idx = indexByID[id] else { return nil }
        if items[idx].detectedSpeaker != detectedSpeaker {
            var c = items[idx]
            c.detectedSpeaker = detectedSpeaker
            items[idx] = c
            if c.isFinal {
                updateRecentFinalIfPresent(c)
            }
        }
        return items[idx]
    }

    @discardableResult
    func setStarred(_ starred: Bool, note: String? = nil, for id: UUID) -> Caption? {
        guard let idx = indexByID[id] else { return nil }
        let normalizedStarred: Bool? = starred ? true : nil
        let normalizedNote: String? = {
            guard starred, let raw = note?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
                return nil
            }
            return raw
        }()
        if items[idx].isStarred != normalizedStarred || items[idx].starNote != normalizedNote {
            var c = items[idx]
            c.isStarred = normalizedStarred
            c.starNote = normalizedNote
            items[idx] = c
            if c.isFinal {
                updateRecentFinalIfPresent(c)
            }
        }
        return items[idx]
    }

    @discardableResult
    func toggleStar(for id: UUID) -> Caption? {
        guard let idx = indexByID[id] else { return nil }
        return setStarred(!items[idx].starred, note: items[idx].starNote, for: id)
    }

    func setTranslation(_ text: String?, engine: String, for id: UUID, isStreaming: Bool = false) {
        guard let idx = indexByID[id] else { return }
        let effectiveEngine = text == nil ? nil : engine
        let effectiveStreaming = isStreaming && text != nil
        let wasStreaming = streamingIDs.contains(id)
        var c = items[idx]
        if c.translation == text, c.translationEngine == effectiveEngine, wasStreaming == effectiveStreaming {
            return
        }
        c.translation = text
        c.translationEngine = effectiveEngine
        c.updatedAt = Date()
        items[idx] = c
        if wasStreaming != effectiveStreaming {
            if effectiveStreaming { streamingIDs.insert(id) }
            else { streamingIDs.remove(id) }
        }
        if c.isFinal {
            updateRecentFinalIfPresent(c)
        }
    }

    func finishStreaming(for id: UUID) {
        if streamingIDs.contains(id) { streamingIDs.remove(id) }
    }

    func restoreTranslation(from caption: Caption) {
        guard let index = indexByID[caption.id] else { return }
        if items[index].translation != caption.translation
            || items[index].translationEngine != caption.translationEngine {
            var c = items[index]
            c.translation = caption.translation
            c.translationEngine = caption.translationEngine
            items[index] = c
            if c.isFinal {
                updateRecentFinalIfPresent(c)
            }
        }
        finishStreaming(for: caption.id)
    }

    func removeVolatile() {
        var removedAny = false
        for item in items where !item.isFinal {
            finishStreaming(for: item.id)
            indexByID.removeValue(forKey: item.id)
            removedAny = true
        }
        guard removedAny else { return }
        items.removeAll { !$0.isFinal }
        reindex(from: 0)
    }

    func remove(id: UUID) {
        guard let idx = indexByID.removeValue(forKey: id) else { return }
        let removed = items.remove(at: idx)
        if removed.isOverlapSupplement { supplementCount -= 1 }
        reindex(from: idx)
        finishStreaming(for: id)
        if removed.isFinal && recentFinals.contains(where: { $0.id == id }) {
            syncRecentFinals()
        }
    }

    func caption(id: UUID) -> Caption? {
        let snapshot = items
        return indexByID[id].map { snapshot[$0] }
    }

    func captions(before id: UUID) -> ArraySlice<Caption> {
        let snapshot = items
        guard let index = indexByID[id] else { return [] }
        return snapshot[..<index]
    }

    func latest(for source: AudioSource) -> Caption? {
        items.last { $0.source == source }
    }

    func recent(limit: Int, finalOnly: Bool = false) -> [Caption] {
        guard limit > 0 else { return [] }
        guard finalOnly else { return Array(items.suffix(limit)) }
        return limit == 5 ? recentFinals : computeRecentFinals(limit: limit)
    }

    func clear() {
        items.removeAll()
        indexByID.removeAll()
        supplementCount = 0
        streamingIDs.removeAll()
        if !recentFinals.isEmpty {
            recentFinals.removeAll()
        }
    }

    private func reindex(from startIndex: Int) {
        let snapshot = items
        for idx in startIndex..<snapshot.count {
            indexByID[snapshot[idx].id] = idx
        }
    }

    private func computeRecentFinals(limit: Int = 5) -> [Caption] {
        var result: [Caption] = []
        result.reserveCapacity(min(limit, items.count))
        for item in items.reversed() where item.isFinal {
            result.append(item)
            if result.count == limit { break }
        }
        result.reverse()
        return result
    }

    private func syncRecentFinals() {
        let updated = computeRecentFinals()
        if recentFinals != updated {
            recentFinals = updated
        }
    }

    private func updateRecentFinalIfPresent(_ caption: Caption) {
        if let idx = recentFinals.firstIndex(where: { $0.id == caption.id }),
           recentFinals[idx] != caption {
            recentFinals[idx] = caption
        }
    }

    /// Heuristic: is `text` (heard on the microphone) most likely the speaker
    /// output leaking back in? Compares with system-audio captions from the
    /// last `window` seconds. Only effective when both streams use the same
    /// recognition language; cross-language echo is handled by `EchoGuard`.
    func isLikelyEcho(_ text: String, language: SpeechLanguage, window: TimeInterval = 5) -> Bool {
        let minBigrams = (language.usesUnspacedWords || language.isKorean) ? 3 : 4
        let a = Self.bigrams(text)
        guard a.count >= minBigrams else { return false }
        let cutoff = Date().addingTimeInterval(-window)
        let required = max(minBigrams, a.count - a.count / 5) // ceil(80% of the mic bigrams)
        for c in items.reversed() {
            // A draft can be updated out of order. Skip stale entries before
            // any Locale work, but keep looking for earlier active drafts.
            guard !c.isOverlapSupplement, c.source == .system,
                  (c.speechUpdatedAt ?? c.updatedAt) >= cutoff,
                  c.sourceLanguage == language || c.sourceLanguage.matchesTranslationLanguage(language) else { continue }
            let b = Self.bigrams(c.original)
            guard b.count >= required else { continue }
            var overlap = 0
            for gram in a where b.contains(gram) {
                overlap += 1
                if overlap >= required { return true }
            }
        }
        return false
    }

    private static func bigrams(_ s: String) -> Set<UInt64> {
        var set = Set<UInt64>()
        set.reserveCapacity(min(128, s.utf8.count))
        var previous: UInt32?
        func append(_ scalar: UInt32) {
            if let previous {
                set.insert((UInt64(previous) << 32) | UInt64(scalar))
            }
            previous = scalar
        }
        for ch in s where ch.isLetter || ch.isNumber {
            if let ascii = ch.asciiValue {
                let lower = (ascii >= 65 && ascii <= 90) ? (ascii &+ 32) : ascii
                append(UInt32(lower))
            } else if ch.unicodeScalars.count == 1,
                      let scalar = ch.unicodeScalars.first,
                      !scalar.properties.isCased {
                append(scalar.value)
            } else {
                for scalar in ch.lowercased().unicodeScalars {
                    append(scalar.value)
                }
            }
        }
        return set
    }
}
