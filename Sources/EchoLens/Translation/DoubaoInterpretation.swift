@preconcurrency import AVFoundation
import Foundation
import os
import Synchronization

struct DoubaoCaptionUpdate {
    let id: UUID
    let original: String
    let translation: String?
    let language: SpeechLanguage
    let isFinal: Bool
    let audioRange: Range<Double>?
}

struct DoubaoSubtitles {
    private struct Segment {
        let id = UUID()
        var start: Int?
        var finalStart: Int?
        var end: Int?
        var original = ""
        var translation = ""
        var originalFinished = false
        var translationFinished = false
        var detectedLanguage: SpeechLanguage?

        var audioRange: Range<Double>? {
            guard let audioStart = finalStart ?? start, let end, audioStart >= 0, end > audioStart else { return nil }
            return (Double(audioStart) / 1_000)..<(Double(end) / 1_000)
        }
    }

    let selection: LanguageSelection
    private var segments: [Segment] = []
    private var targetID: UUID?

    init(selection: LanguageSelection) {
        self.selection = selection
    }

    mutating func consume(_ response: DoubaoWire.Response) -> [DoubaoCaptionUpdate] {
        let text = response.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let index: Int
        switch response.event {
        case .sourceStart, .sourceText, .sourceEnd:
            if response.event == .sourceStart || segments.lastIndex(where: { !$0.originalFinished }) == nil {
                segments.append(Segment(start: response.startMilliseconds))
            }
            guard let originalIndex = segments.lastIndex(where: { !$0.originalFinished }) else { return [] }
            index = originalIndex
            if let start = response.startMilliseconds, segments[index].start == nil { segments[index].start = start }
            if !text.isEmpty { segments[index].original = text }
            let language = response.detectedLanguage?.lowercased().split(separator: "-").first
            if language == "zh" { segments[index].detectedLanguage = .chinese }
            if language == "en" { segments[index].detectedLanguage = .english }
            if response.event == .sourceEnd {
                segments[index].originalFinished = true
                segments[index].finalStart = response.startMilliseconds
                segments[index].end = response.endMilliseconds
            }
        case .translationStart, .translationText, .translationEnd:
            if let id = targetID, let current = segments.firstIndex(where: { $0.id == id }) {
                index = current
            } else if let start = response.startMilliseconds,
                      let match = segments.firstIndex(where: { !$0.translationFinished && ($0.start == start || $0.finalStart == start) }) {
                index = match
            } else {
                guard let oldest = segments.firstIndex(where: { !$0.translationFinished }) else { return [] }
                index = oldest
            }
            targetID = segments[index].id
            if !text.isEmpty { segments[index].translation = text }
            if response.event == .translationEnd {
                segments[index].translationFinished = true
                targetID = nil
            }
        default: return []
        }

        let segment = segments[index]
        let final = segment.originalFinished && segment.translationFinished
        if final { segments.remove(at: index) }
        var updates = update(for: segment, final: final).map { [$0] } ?? []
        if segments.count > 32 {
            let expired = segments.removeFirst()
            if let remaining = update(for: expired, final: expired.originalFinished) {
                updates.append(remaining)
            }
        }
        return updates
    }

    mutating func finish() -> [DoubaoCaptionUpdate] {
        let updates = segments.filter(\.originalFinished).compactMap { segment in
            var completed = segment
            if !completed.translationFinished { completed.translation = "" }
            return update(for: completed, final: true)
        }
        segments.removeAll()
        targetID = nil
        return updates
    }

    private func update(for segment: Segment, final: Bool) -> DoubaoCaptionUpdate? {
        guard !segment.original.isEmpty else { return nil }
        let language = selection.concrete ?? segment.detectedLanguage
            ?? LanguageArbiter.detectTextLanguage(segment.original, fallback: .chinese)
        return DoubaoCaptionUpdate(id: segment.id, original: segment.original,
                                   translation: segment.translation.isEmpty ? nil : segment.translation,
                                   language: language, isFinal: final, audioRange: segment.audioRange)
    }
}

/// One independently timed connection per enabled audio source.
@MainActor
final class DoubaoInterpretation {
    var onCaption: ((DoubaoCaptionUpdate) -> Void)?
    var onFailure: ((String) -> Void)?
    var speakerTimingIsValid: Bool { audio.speakerTimingIsValid }

    private let selection: LanguageSelection
    private let identifier = UUID()
    private let key: String
    nonisolated private let audio: DoubaoPCMInput
    private var subtitles: DoubaoSubtitles
    private var socket: URLSessionWebSocketTask?
    private var sender: Task<Void, Never>?
    private var receiver: Task<Void, Never>?
    private var stopping = false

    init(selection: LanguageSelection, apiKey: String, speakerAudio: ((AVAudioPCMBuffer) -> Void)? = nil) {
        self.selection = selection
        key = apiKey
        audio = DoubaoPCMInput(maxBufferedPackets: 64, speakerAudio: speakerAudio)
        subtitles = DoubaoSubtitles(selection: selection)
    }

    func start() async throws {
        let connection = try await Self.connect(key: key, selection: selection, id: identifier)
        guard !stopping else {
            connection.cancel(with: .goingAway, reason: nil)
            return
        }
        socket = connection
        sender = Task { [weak self, audio, identifier] in
            do {
                let clock = ContinuousClock()
                var nextSend: ContinuousClock.Instant?
                var firstPacket = true
                for await packet in audio.packets {
                    if audio.overflowed { throw DoubaoWire.ProtocolError.audioBackpressure }
                    let now = clock.now
                    if let nextSend, now < nextSend {
                        try await clock.sleep(until: nextSend, tolerance: .milliseconds(3))
                    }
                    try Task.checkCancellation()
                    if audio.overflowed { throw DoubaoWire.ProtocolError.audioBackpressure }
                    nextSend = max(now.advanced(by: Duration.zero - .milliseconds(240)), nextSend ?? now)
                        .advanced(by: .milliseconds(75))
                    try await connection.send(.data(DoubaoWire.audio(packet, sessionID: identifier, firstPacket: firstPacket)))
                    firstPacket = false
                }
                try Task.checkCancellation()
                if audio.overflowed { throw DoubaoWire.ProtocolError.audioBackpressure }
                try await connection.send(.data(DoubaoWire.finish(sessionID: identifier)))
            } catch {
                self?.fail(error)
            }
        }
        receiver = Task { [weak self] in
            do {
                while !Task.isCancelled {
                    let response = try await Self.receive(connection)
                    switch response.event {
                    case .sessionFinished:
                        guard let self else { return }
                        guard self.stopping else { throw DoubaoWire.ProtocolError.connectionEnded }
                        let tail = self.subtitles.finish()
                        tail.forEach { self.onCaption?($0) }
                        return
                    case .sessionFailed, .sessionCanceled:
                        throw DoubaoWire.ProtocolError.rejected(response.status)
                    default: self?.receiveSubtitle(response)
                    }
                }
            } catch {
                self?.fail(error)
            }
        }
    }

    nonisolated func append(_ buffer: AVAudioPCMBuffer) {
        audio.append(buffer)
    }

    func stop() async {
        stopping = true
        audio.finish()
        guard let socket else { return }
        let deadline = Task {
            try await Task.sleep(for: .seconds(2))
            socket.cancel(with: .goingAway, reason: nil)
        }
        await receiver?.value
        deadline.cancel()
        socket.cancel(with: .normalClosure, reason: nil)
        sender?.cancel()
        await sender?.value
        self.socket = nil
        let tail = subtitles.finish()
        tail.forEach { self.onCaption?($0) }
    }

    func cancel() {
        stopping = true
        sender?.cancel()
        receiver?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
        audio.finish(discardTail: true)
        socket = nil
    }

    static func checkConnection(apiKey: String) async throws {
        let id = UUID()
        let socket = try await connect(key: apiKey, selection: .chinese, id: id)
        defer { socket.cancel(with: .normalClosure, reason: nil) }
        try await socket.send(.data(DoubaoWire.finish(sessionID: id)))
    }

    private func receiveSubtitle(_ response: DoubaoWire.Response) {
        let updates = subtitles.consume(response)
        updates.forEach { onCaption?($0) }
    }

    private func fail(_ error: Error) {
        guard !stopping, !Task.isCancelled else { return }
        stopping = true
        audio.finish()
        socket?.cancel(with: .goingAway, reason: nil)
        sender?.cancel()
        receiver?.cancel()
        onFailure?(error.localizedDescription)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    private static func connect(key: String, selection: LanguageSelection, id: UUID) async throws -> URLSessionWebSocketTask {
        guard let url = URL(string: DoubaoWire.endpoint) else { throw DoubaoWire.ProtocolError.connectionEnded }
        var request = URLRequest(url: url, timeoutInterval: 7)
        request.setValue(key, forHTTPHeaderField: "X-Api-Key")
        request.setValue(DoubaoWire.resourceID, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(id.uuidString, forHTTPHeaderField: "X-Api-Connect-Id")
        let socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 1_048_576
        socket.resume()

        return try await withTaskCancellationHandler {
            do {
                try await withThrowingTaskGroup(of: Void.self) { group in
                    group.addTask {
                        try await socket.send(.data(DoubaoWire.start(sessionID: id, selection: selection)))
                        while true {
                            try Task.checkCancellation()
                            let response = try await receive(socket)
                            if response.event == .sessionStarted { return }
                            if response.event == .sessionFailed || response.event == .sessionCanceled {
                                throw DoubaoWire.ProtocolError.rejected(response.status)
                            }
                            if response.event == .sessionFinished { throw DoubaoWire.ProtocolError.connectionEnded }
                        }
                    }
                    group.addTask {
                        try await Task.sleep(for: .seconds(6))
                        socket.cancel(with: .goingAway, reason: nil)
                        throw DoubaoWire.ProtocolError.connectionTimeout
                    }
                    defer { group.cancelAll() }
                    _ = try await group.next()
                }
                try Task.checkCancellation()
                return socket
            } catch {
                socket.cancel(with: .goingAway, reason: nil)
                throw error
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    nonisolated private static func receive(_ socket: URLSessionWebSocketTask) async throws -> DoubaoWire.Response {
        guard case .data(let data) = try await socket.receive() else {
            throw DoubaoWire.ProtocolError.unreadableMessage
        }
        return try DoubaoWire.decode(data)
    }
}

final class DoubaoPCMInput: @unchecked Sendable {
    private struct State {
        var converter: AVAudioConverter?
        var buffer: AVAudioPCMBuffer?
        var pending = Data()
        var finished = false
        var overflowed = false
    }

    private static let packetSize = 2_560  // 80 ms, 16 kHz, 16-bit, mono
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)!
    let packets: AsyncStream<Data>
    private let continuation: AsyncStream<Data>.Continuation
    private let speakerAudio: ((AVAudioPCMBuffer) -> Void)?
    private let speakerClockIsValid = Atomic<Bool>(true)
    var overflowed: Bool { state.withLock { $0.overflowed } }
    var speakerTimingIsValid: Bool { speakerClockIsValid.load(ordering: .relaxed) }
    var pendingStartIndex: Int { state.withLock { $0.pending.startIndex } }

    init(maxBufferedPackets: Int = 16, speakerAudio: ((AVAudioPCMBuffer) -> Void)? = nil) {
        self.speakerAudio = speakerAudio
        (packets, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(max(1, maxBufferedPackets)))
    }

    func append(_ input: AVAudioPCMBuffer) {
        let convertedOutput: AVAudioPCMBuffer? = state.withLock { state in
            guard !state.finished, input.frameLength > 0, input.format.sampleRate > 0 else { return nil }
            if state.converter?.inputFormat != input.format {
                state.converter = AVAudioConverter(from: input.format, to: format)
                state.converter?.primeMethod = .none
                state.buffer = nil
            }
            let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * format.sampleRate / input.format.sampleRate) + 32)
            if (state.buffer?.frameCapacity ?? 0) < capacity {
                state.buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity)
            }
            guard let converter = state.converter, let output = state.buffer else { return nil }
            output.frameLength = 0
            var receivedInput = false
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, result in
                result.pointee = receivedInput ? .noDataNow : .haveData
                defer { receivedInput = true }
                return receivedInput ? nil : input
            }
            guard status != .error, let samples = output.int16ChannelData?.pointee else { return nil }
            state.pending.append(UnsafeBufferPointer(start: UnsafeRawPointer(samples).assumingMemoryBound(to: UInt8.self),
                                                      count: Int(output.frameLength) * MemoryLayout<Int16>.size))
            while state.pending.count >= Self.packetSize {
                if case .dropped = continuation.yield(Data(state.pending.prefix(Self.packetSize))) {
                    speakerClockIsValid.store(false, ordering: .relaxed)
                    state.overflowed = true
                    state.finished = true
                    state.pending = Data()
                    continuation.finish()
                    return output
                }
                state.pending.removeFirst(Self.packetSize)
                if state.pending.isEmpty {
                    state.pending = Data()
                } else if state.pending.startIndex >= 16_384 {
                    state.pending = Data(state.pending)
                }
            }
            return output
        }
        if let convertedOutput {
            speakerAudio?(convertedOutput)
        }
    }

    func finish(discardTail: Bool = false) {
        state.withLock { state in
            guard !state.finished else { return }
            state.finished = true
            if !discardTail, !state.pending.isEmpty, case .dropped = continuation.yield(Data(state.pending)) {
                speakerClockIsValid.store(false, ordering: .relaxed)
            }
            state.pending = Data()
            continuation.finish()
        }
    }
}
