import Foundation

enum DoubaoWire {
    static let endpoint = TranslationEngine.doubao.defaultBaseURL
    static let resourceID = "volc.service_type.10053"

    enum Event: UInt64 {
        case startSession = 100
        case finishSession = 102
        case sessionStarted = 150
        case sessionCanceled = 151
        case sessionFinished = 152
        case sessionFailed = 153
        case audio = 200
        case sourceStart = 650
        case sourceText = 651
        case sourceEnd = 652
        case translationStart = 653
        case translationText = 654
        case translationEnd = 655
    }

    struct Response {
        var event: Event?
        var text = ""
        var startMilliseconds: Int?
        var endMilliseconds: Int?
        var detectedLanguage: String?
        var status: Int?
    }

    enum ProtocolError: LocalizedError {
        case unreadableMessage
        case connectionTimeout
        case connectionEnded
        case audioBackpressure
        case rejected(Int?)

        var errorDescription: String? {
            switch self {
            case .unreadableMessage: return L10n.tr("无法解析豆包同传的服务响应。")
            case .connectionTimeout: return L10n.tr("连接豆包同传超时。")
            case .connectionEnded: return L10n.tr("豆包同传连接已断开。")
            case .audioBackpressure: return L10n.tr("同传连接跟不上音频。请检查网络后重新开始。")
            case .rejected(let status):
                return status.map { L10n.tr("豆包同传拒绝此会话（错误 %@）。请检查 API Key 与服务权限。", String($0)) }
                    ?? L10n.tr("豆包同传拒绝此会话。请检查 API Key 与服务权限。")
            }
        }
    }

    static func start(sessionID: UUID, selection: LanguageSelection) -> Data {
        let source = selection.concrete.map { $0 == .chinese ? "zh" : "en" } ?? "zhen"
        let target = selection.concrete.map { $0 == .chinese ? "en" : "zh" } ?? "zhen"

        var parameters = Encoder()
        parameters.string(1, "s2t")
        parameters.string(2, source)
        parameters.string(3, target)
        if selection == .auto { parameters.integer(6, 1) }

        var message = request(.startSession, sessionID: sessionID)
        message.bytes(4, sourceAudio().data)
        message.bytes(6, parameters.data)
        return message.data
    }

    static func audio(_ pcm: Data, sessionID: UUID, firstPacket: Bool = false) -> Data {
        var audio = sourceAudio()
        audio.bytes(14, firstPacket ? waveHeader + pcm : pcm)
        var message = request(.audio, sessionID: sessionID)
        message.bytes(4, audio.data)
        return message.data
    }

    private static func sourceAudio() -> Encoder {
        var audio = Encoder()
        audio.string(4, "wav")
        audio.string(5, "raw")
        audio.integer(7, 16_000)
        audio.integer(8, 16)
        audio.integer(9, 1)
        return audio
    }

    private static let waveHeader: Data = {
        func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
            var littleEndian = value.littleEndian
            withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
        }
        // Live capture cannot know the final RIFF or data chunk sizes up front.
        var header = Data("RIFF".utf8)
        append(UInt32.max, to: &header)
        header.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16), to: &header)
        append(UInt16(1), to: &header) // Linear PCM.
        append(UInt16(1), to: &header)
        append(UInt32(16_000), to: &header)
        append(UInt32(32_000), to: &header)
        append(UInt16(2), to: &header)
        append(UInt16(16), to: &header)
        header.append(contentsOf: "data".utf8)
        append(UInt32.max, to: &header)
        return header
    }()

    static func finish(sessionID: UUID) -> Data {
        request(.finishSession, sessionID: sessionID).data
    }

    private static func request(_ event: Event, sessionID: UUID) -> Encoder {
        var metadata = Encoder()
        metadata.string(6, sessionID.uuidString)
        var message = Encoder()
        message.bytes(1, metadata.data)
        message.integer(2, event.rawValue)
        return message
    }

    static func decode(_ data: Data) throws -> Response {
        var result = Response()
        var reader = Decoder(data: data)
        while let field = try reader.next() {
            switch (field.number, field.value) {
            case (1, .bytes(let metadata)):
                var reader = Decoder(data: metadata)
                while let field = try reader.next() {
                    if case (3, .integer(let status)) = (field.number, field.value) {
                        result.status = Int(exactly: status)
                    }
                }
            case (2, .integer(let event)): result.event = Event(rawValue: event)
            case (4, .bytes(let text)):
                guard let value = String(data: text, encoding: .utf8) else { throw ProtocolError.unreadableMessage }
                result.text = value
            case (5, .integer(let start)): result.startMilliseconds = Int32(exactly: start).map(Int.init)
            case (6, .integer(let end)): result.endMilliseconds = Int32(exactly: end).map(Int.init)
            case (10, .bytes(let language)): result.detectedLanguage = String(data: language, encoding: .utf8)
            default: break
            }
        }
        return result
    }

    private struct Encoder {
        var data = Data()

        mutating func string(_ field: UInt64, _ value: String) {
            bytes(field, Data(value.utf8))
        }

        mutating func bytes(_ field: UInt64, _ value: Data) {
            appendVarint(field << 3 | 2)
            appendVarint(UInt64(value.count))
            data.append(value)
        }

        mutating func integer(_ field: UInt64, _ value: UInt64) {
            appendVarint(field << 3)
            appendVarint(value)
        }

        private mutating func appendVarint(_ number: UInt64) {
            var value = number
            while value >= 128 {
                data.append(UInt8(truncatingIfNeeded: value) | 0x80)
                value >>= 7
            }
            data.append(UInt8(value))
        }
    }

    private struct Decoder {
        enum Value {
            case integer(UInt64)
            case bytes(Data)
            case skipped
        }

        let data: Data
        var offset = 0

        mutating func next() throws -> (number: UInt64, value: Value)? {
            guard offset < data.count else { return nil }
            let tag = try varint()
            let field = tag >> 3
            guard field > 0 else { throw ProtocolError.unreadableMessage }
            switch tag & 7 {
            case 0: return (field, .integer(try varint()))
            case 1: _ = try advance(8)
            case 2:
                guard let count = Int(exactly: try varint()) else { throw ProtocolError.unreadableMessage }
                return (field, .bytes(data[try advance(count)]))
            case 5: _ = try advance(4)
            default: throw ProtocolError.unreadableMessage
            }
            return (field, .skipped)
        }

        private mutating func advance(_ count: Int) throws -> Range<Int> {
            guard count <= data.count - offset else { throw ProtocolError.unreadableMessage }
            let begin = offset
            offset += count
            return (data.startIndex + begin)..<(data.startIndex + offset)
        }

        private mutating func varint() throws -> UInt64 {
            var value: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                let byte = data[try advance(1).lowerBound]
                if shift == 63 && byte > 1 { throw ProtocolError.unreadableMessage }
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
            }
            throw ProtocolError.unreadableMessage
        }
    }
}
