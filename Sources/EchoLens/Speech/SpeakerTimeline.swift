struct SpeakerTimeline: Sendable {
    struct Turn: Sendable {
        let slot: Int
        let start: Double
        let end: Double
    }

    private static let retentionDuration = 50.0
    private static let timeTolerance = 0.000_001
    private static let maxTrailingDuration = 0.25

    private var turnsBySlot: [Int: [Turn]] = [:]
    private var streamStart = 0.0
    private(set) var analyzedThrough = 0.0

    mutating func append(_ turns: [Turn], streamStart: Double = 0, through: Double) {
        guard through.isFinite, through > analyzedThrough else { return }
        if streamStart > self.streamStart {
            self.streamStart = streamStart
            turnsBySlot.removeAll()
            analyzedThrough = max(streamStart, analyzedThrough)
        }
        let retainedFrom = max(0, through - Self.retentionDuration)
        let startOfBatch = max(analyzedThrough, retainedFrom)
        let stableTurns = turns.filter { $0.start.isFinite && $0.end.isFinite }.sorted { $0.start < $1.start }
        for turn in stableTurns {
            let start = max(turn.start, startOfBatch)
            let end = min(turn.end, through)
            guard start < end else { continue }
            appendTurn(Turn(slot: turn.slot, start: start, end: end))
        }

        analyzedThrough = through
        for slot in Array(turnsBySlot.keys) {
            guard let firstRecent = turnsBySlot[slot]?.firstIndex(where: { $0.end > retainedFrom }) else {
                turnsBySlot.removeValue(forKey: slot)
                continue
            }
            if firstRecent > 0 { turnsBySlot[slot]?.removeFirst(firstRecent) }
        }
    }

    func speaker(in range: Range<Double>, allowTrailing: Bool = false) -> Int? {
        let start = range.lowerBound
        let end = range.upperBound
        let duration = end - start
        guard start.isFinite, end.isFinite, duration > 0,
              start >= max(streamStart - Self.timeTolerance, analyzedThrough - Self.retentionDuration) else { return nil }

        let uncheckedTail = end - analyzedThrough
        let allowedTail = allowTrailing ? min(Self.maxTrailingDuration, 0.25 * duration) : Self.timeTolerance
        guard uncheckedTail <= allowedTail, start < analyzedThrough else { return nil }
        let analyzedEnd = min(end, analyzedThrough)

        // The edges of an ASR segment can contain preroll, silence, or part of an adjacent utterance.
        let edge = min(0.18, duration * 0.12)
        let coreStart = start + edge
        let coreEnd = min(analyzedEnd, end - edge)
        var bestSlot: Int?
        var bestScore = 0.0
        var secondScore = 0.0
        for (slot, turns) in turnsBySlot {
            var score = 0.0
            for turn in turns {
                if turn.end <= start { continue }
                if turn.start >= analyzedEnd { break }
                let covered = max(0, min(turn.end, analyzedEnd) - max(turn.start, start))
                let core = max(0, min(turn.end, coreEnd) - max(turn.start, coreStart))
                score += core + 0.35 * (covered - core)
            }
            if score > bestScore {
                secondScore = bestScore
                bestScore = score
                bestSlot = slot
            } else {
                secondScore = max(secondScore, score)
            }
        }

        guard bestScore >= max(0.26, duration * 0.28) else { return nil }
        let significantSecondSpeaker = max(0.20, min(0.45, bestScore * 0.30))
        return secondScore < significantSecondSpeaker ? bestSlot : nil
    }

    private mutating func appendTurn(_ turn: Turn) {
        if let index = turnsBySlot[turn.slot]?.indices.last,
           let previous = turnsBySlot[turn.slot]?[index],
           turn.start <= previous.end + Self.timeTolerance {
            turnsBySlot[turn.slot]?[index] = Turn(slot: turn.slot, start: previous.start, end: max(previous.end, turn.end))
        } else {
            turnsBySlot[turn.slot, default: []].append(turn)
        }
    }
}
