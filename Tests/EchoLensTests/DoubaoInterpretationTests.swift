import AVFoundation
import Foundation
import Testing
@testable import EchoLens

struct DoubaoInterpretationTests {
    @Test func writesOneStreamingWaveHeaderInOfficialBinaryDataField() throws {
        let id = UUID()
        let pcm = Data([0, 0xFF])
        let first = DoubaoWire.audio(pcm, sessionID: id, firstPacket: true)
        let later = DoubaoWire.audio(pcm, sessionID: id)
        let tagAndSize = Data([0x72, 46]) // Audio.binary_data = field 14, 44-byte header plus PCM.
        let start = try #require(first.range(of: tagAndSize + Data("RIFF".utf8))).lowerBound + 2
        #expect(first.subdata(in: (start + 8)..<(start + 16)) == Data("WAVEfmt ".utf8))
        #expect(first.subdata(in: (start + 20)..<(start + 36)) ==
            Data([1, 0, 1, 0, 0x80, 0x3E, 0, 0, 0, 0x7D, 0, 0, 2, 0, 16, 0]))
        #expect(first.subdata(in: (start + 36)..<(start + 40)) == Data("data".utf8))
        #expect(first.suffix(2) == pcm)
        #expect(later.suffix(4) == Data([0x72, 2, 0, 0xFF]))
        #expect(later.range(of: Data("RIFF".utf8)) == nil)
    }

    @Test func decodesSourceFinalWithItsDetectedLanguage() throws {
        let bytes = Data([0x10, 0x8C, 0x05, 0x22, 5] + Array("Hello".utf8)
                         + [0x28, 0x64, 0x30, 0xAC, 0x02, 0x52, 2] + Array("en".utf8))
        let message = try DoubaoWire.decode(bytes)
        #expect(message.event == .sourceEnd)
        #expect(message.text == "Hello")
        #expect(message.startMilliseconds == 100)
        #expect(message.endMilliseconds == 300)
        #expect(message.detectedLanguage == "en")
        #expect(throws: DoubaoWire.ProtocolError.self) {
            try DoubaoWire.decode(Data([0x22, 0x7F, 0x01]))
        }
    }

    @Test func retainsTheFinalSourceAudioRangeWhenTranslationHasDifferentTiming() throws {
        var subtitles = DoubaoSubtitles(selection: .english)
        _ = subtitles.consume(.init(event: .sourceStart, startMilliseconds: 80))
        let draft = try #require(subtitles.consume(.init(event: .sourceText, text: "Hello")).first)
        #expect(draft.audioRange == nil)
        let source = try #require(subtitles.consume(.init(event: .sourceEnd, text: "Hello.",
                                                         startMilliseconds: 100, endMilliseconds: 780)).first)
        #expect(source.audioRange == 0.1..<0.78)
        _ = subtitles.consume(.init(event: .translationStart, startMilliseconds: 80))
        let final = try #require(subtitles.consume(.init(event: .translationEnd, text: "你好。",
                                                        startMilliseconds: 800, endMilliseconds: 1_250)).first)
        #expect(final.isFinal)
        #expect(final.id == draft.id)
        #expect(final.audioRange == source.audioRange)
    }

    @Test func leavesIncompleteOrReversedSourceRangesUnavailable() throws {
        var subtitles = DoubaoSubtitles(selection: .english)
        let missing = try #require(subtitles.consume(.init(event: .sourceEnd, text: "First.",
                                                          endMilliseconds: 250)).first)
        let reversed = try #require(subtitles.consume(.init(event: .sourceEnd, text: "Second.",
                                                           startMilliseconds: 600, endMilliseconds: 500)).first)
        #expect(missing.audioRange == nil)
        #expect(reversed.audioRange == nil)
    }

    @Test func pairsTwoOverlappingBilingualSegmentsUsingSourceTime() throws {
        var subtitles = DoubaoSubtitles(selection: .auto)
        let first = try #require(subtitles.consume(.init(event: .sourceEnd, text: "The first line.",
                                                        startMilliseconds: 100, detectedLanguage: "en")).first)
        let second = try #require(subtitles.consume(.init(event: .sourceEnd, text: "第二句。",
                                                         startMilliseconds: 500, detectedLanguage: "zh")).first)
        #expect(first.id != second.id)
        #expect(!first.isFinal && !second.isFinal)

        let partial = try #require(subtitles.consume(.init(event: .translationText, text: "The second",
                                                          startMilliseconds: 500)).first)
        let finalized = try #require(subtitles.consume(.init(event: .translationEnd, text: "The second line.",
                                                            startMilliseconds: 500)).first)
        #expect(partial.id == second.id)
        #expect(partial.translation == "The second")
        #expect(!partial.isFinal)
        #expect(finalized.id == second.id && finalized.isFinal)
        #expect(finalized.original == "第二句。")
        #expect(finalized.translation == "The second line.")
        #expect(finalized.language == .chinese)

        let outstanding = try #require(subtitles.finish().first)
        #expect(outstanding.id == first.id)
        #expect(outstanding.original == "The first line.")
        #expect(outstanding.language == .english)
        #expect(outstanding.isFinal)
    }

    @Test func discardsUnfinishedSourceTextAtClose() {
        var subtitles = DoubaoSubtitles(selection: .english)
        #expect(subtitles.consume(.init(event: .sourceText, text: "Unfinished")).count == 1)
        #expect(subtitles.finish().isEmpty)
    }

    @Test func sendsEightyMillisecondPacketsAndRejectsAudioAfterCancellation() async throws {
        let input = DoubaoPCMInput()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let samples = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        samples.frameLength = 960
        let channel = try #require(samples.floatChannelData?.pointee)
        for frame in 0..<Int(samples.frameLength) { channel[frame] = 0.1 }

        for _ in 0..<5 { input.append(samples) }
        input.finish(discardTail: true)
        for _ in 0..<4 { input.append(samples) }

        var sizes: [Int] = []
        for await packet in input.packets { sizes.append(packet.count) }
        #expect(sizes == [2_560])
    }

    @Test func droppingBufferedAudioWhileFinishingInvalidatesSpeakerTiming() throws {
        let input = DoubaoPCMInput()
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let samples = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960))
        samples.frameLength = 960
        let channel = try #require(samples.floatChannelData?.pointee)
        for frame in 0..<960 { channel[frame] = 0.1 }
        for _ in 0..<65 { input.append(samples) }
        #expect(input.speakerTimingIsValid)
        input.finish()
        #expect(!input.speakerTimingIsValid)
        #expect(!input.overflowed)
    }

    @Test func compactsPendingBufferAcrossManyOddSizedChunksWithExactByteContinuity() async throws {
        let chunkFrames = 333
        let chunkCount = 550
        let input = DoubaoPCMInput(maxBufferedPackets: 256)
        let format = try #require(
            AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true)
        )
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunkFrames)))
        buffer.frameLength = AVAudioFrameCount(chunkFrames)
        let samples = try #require(buffer.int16ChannelData?.pointee)

        var expectedBytes = Data()
        expectedBytes.reserveCapacity(chunkFrames * chunkCount * MemoryLayout<Int16>.size)
        var nextSample: Int16 = 0

        for _ in 0..<chunkCount {
            for frame in 0..<chunkFrames {
                let value = nextSample
                samples[frame] = value
                var littleEndian = value.littleEndian
                withUnsafeBytes(of: &littleEndian) { expectedBytes.append(contentsOf: $0) }
                nextSample = nextSample == Int16.max ? 0 : nextSample + 1
            }
            input.append(buffer)
        }

        #expect(input.pendingStartIndex < 16_384)
        #expect(!input.overflowed)
        #expect(input.speakerTimingIsValid)

        input.finish()
        var actualBytes = Data()
        for await packet in input.packets {
            actualBytes.append(packet)
        }
        #expect(actualBytes == expectedBytes)
    }

    @Test func matchesTranslationKeyedBySourceEndFinalStartTimestamp() throws {
        var subtitles = DoubaoSubtitles(selection: .auto)
        _ = subtitles.consume(.init(event: .sourceStart, startMilliseconds: 100))
        let first = try #require(subtitles.consume(.init(
            event: .sourceEnd, text: "First sentence.", startMilliseconds: 120, endMilliseconds: 500, detectedLanguage: "en"
        )).first)
        _ = subtitles.consume(.init(event: .sourceStart, startMilliseconds: 450))
        let second = try #require(subtitles.consume(.init(
            event: .sourceEnd, text: "第二句。", startMilliseconds: 480, endMilliseconds: 900, detectedLanguage: "zh"
        )).first)

        let partial = try #require(subtitles.consume(.init(
            event: .translationText, text: "Second", startMilliseconds: 480
        )).first)
        let final = try #require(subtitles.consume(.init(
            event: .translationEnd, text: "Second sentence.", startMilliseconds: 480
        )).first)

        #expect(first.id != second.id)
        #expect(partial.id == second.id)
        #expect(final.id == second.id)
        #expect(final.original == "第二句。")
        #expect(final.translation == "Second sentence.")
        #expect(final.isFinal)
    }
}
