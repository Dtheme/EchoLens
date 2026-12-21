import Accelerate
import CryptoKit
import Foundation
import OverlapONNXRuntime
import os

/// Separates a 2.56-second, 16 kHz mono window into two same-length PCM lanes.
/// The opt-in overlap worker owns this model and calls it off the capture thread.
final class OverlapSeparationModel: @unchecked Sendable {
    static let sampleRate = 16_000
    static let sampleCount = 40_960

    private static let revision = "da50e0fa7789356790994bc898290134fef5d42d"
    private static let digest = "22185d8e13bf5251c0eeab09e52099ac76c063cd9a5e5df1f5c242f535f6f151"
    private static let artifactSize = 20_154_131
    private static let artifact = URL(string:
        "https://huggingface.co/welcomyou/convtasnet-libri2mix-16k-onnx/resolve/\(revision)/convtasnet_16k.onnx"
    )!
    private struct VerifiedCache: Sendable {
        let url: URL
        let fileSize: Int
        let modificationDate: Date
    }

    private static let activeDownload = OSAllocatedUnfairLock<Task<URL, Error>?>(initialState: nil)
    private static let verifiedCache = OSAllocatedUnfairLock<VerifiedCache?>(initialState: nil)

    private let api: UnsafePointer<OrtApi>
    private let environment: OpaquePointer
    private let session: OpaquePointer
    private let memory: OpaquePointer
    private let inferenceLock = NSLock()

    static func load() async throws -> OverlapSeparationModel {
        let location = try await modelLocation()
        try Task.checkCancellation()
        return try OverlapSeparationModel(modelURL: location)
    }

    private init(modelURL: URL) throws {
        guard let api = OrtGetApiBase()?.pointee.GetApi?(UInt32(ORT_API_VERSION)) else {
            throw ModelError.runtimeUnavailable
        }
        let runtime = api.pointee
        var env: OpaquePointer?
        var options: OpaquePointer?
        var session: OpaquePointer?
        var memory: OpaquePointer?
        defer {
            if let options { runtime.ReleaseSessionOptions(options) }
            if let memory { runtime.ReleaseMemoryInfo(memory) }
            if let session { runtime.ReleaseSession(session) }
            if let env { runtime.ReleaseEnv(env) }
        }
        try Self.check(runtime.CreateEnv(ORT_LOGGING_LEVEL_WARNING, "EchoLens overlap", &env), using: runtime)
        try Self.check(runtime.CreateSessionOptions(&options), using: runtime)
        guard let loadedEnv = env, let sessionOptions = options else { throw ModelError.runtimeUnavailable }
        try Self.check(runtime.SetIntraOpNumThreads(sessionOptions, 2), using: runtime)
        try Self.check(runtime.SetInterOpNumThreads(sessionOptions, 1), using: runtime)
        try Self.check(runtime.SetSessionExecutionMode(sessionOptions, ORT_SEQUENTIAL), using: runtime)
        try Self.check(runtime.AddSessionConfigEntry(sessionOptions, "session.intra_op.allow_spinning", "0"), using: runtime)
        try Self.check(runtime.AddSessionConfigEntry(sessionOptions, "session.inter_op.allow_spinning", "0"), using: runtime)
        try Self.check(runtime.CreateSession(loadedEnv, modelURL.path, sessionOptions, &session), using: runtime)
        try Self.check(runtime.CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memory), using: runtime)
        guard let loadedSession = session, let loadedMemory = memory else {
            throw ModelError.runtimeUnavailable
        }
        self.api = api
        self.environment = loadedEnv
        self.session = loadedSession
        self.memory = loadedMemory
        env = nil
        session = nil
        memory = nil
    }

    deinit {
        api.pointee.ReleaseSession(session)
        api.pointee.ReleaseMemoryInfo(memory)
        api.pointee.ReleaseEnv(environment)
    }

    /// The raw model can return amplitudes well outside PCM range. A common
    /// gain restores the observed mixture's energy and bounds both lane peaks.
    /// The unobserved tail is zero-padded for inference and returned as silence.
    func separate(_ samples: [Float], observedSamples: Int? = nil) throws -> [[Float]] {
        let observed = observedSamples ?? Self.sampleCount
        guard samples.count == Self.sampleCount, (1...Self.sampleCount).contains(observed),
              samples.allSatisfy(\.isFinite) else {
            throw ModelError.invalidInput
        }
        var peak: Float = 0
        samples.withUnsafeBufferPointer { src in
            guard let srcBase = src.baseAddress else { return }
            vDSP_maxmgv(srcBase, 1, &peak, vDSP_Length(observed))
        }
        if peak == 0 {
            let silence = Array(repeating: Float.zero, count: Self.sampleCount)
            return [silence, silence]
        }
        var inputGain: Float = min(1, 1 / peak)
        var inputPowerFloat: Float = 0
        var input = [Float](repeating: 0, count: Self.sampleCount)
        samples.withUnsafeBufferPointer { src in
            guard let srcBase = src.baseAddress else { return }
            input.withUnsafeMutableBufferPointer { dst in
                guard let dstBase = dst.baseAddress else { return }
                vDSP_vsmul(srcBase, 1, &inputGain, dstBase, 1, vDSP_Length(observed))
                vDSP_svesq(dstBase, 1, &inputPowerFloat, vDSP_Length(observed))
            }
        }
        let inputPower = Double(inputPowerFloat)
        return try inferenceLock.withLock {
            try input.withUnsafeMutableBytes { bytes in
                try run(bytes, observed: observed, inputPower: inputPower)
            }
        }
    }

    private func run(_ input: UnsafeMutableRawBufferPointer, observed: Int, inputPower: Double) throws -> [[Float]] {
        let runtime = api.pointee
        let shape: [Int64] = [1, Int64(Self.sampleCount)]
        var inputTensor: OpaquePointer?
        var outputTensor: OpaquePointer?
        defer {
            if let inputTensor { runtime.ReleaseValue(inputTensor) }
            if let outputTensor { runtime.ReleaseValue(outputTensor) }
        }
        try Self.check(runtime.CreateTensorWithDataAsOrtValue(
            memory, input.baseAddress, input.count, shape, shape.count,
            ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputTensor
        ), using: runtime)
        guard inputTensor != nil else { throw ModelError.runtimeUnavailable }
        try "mixture".withCString { inputName in
            try "sources".withCString { outputName in
                let inputNames: [UnsafePointer<CChar>?] = [inputName]
                let outputNames: [UnsafePointer<CChar>?] = [outputName]
                try Self.check(runtime.Run(
                    session, nil, inputNames, [inputTensor], 1, outputNames, 1, &outputTensor
                ), using: runtime)
            }
        }
        guard let outputTensor else { throw ModelError.invalidOutput }
        return try readLanes(outputTensor, observed: observed, inputPower: inputPower)
    }

    private func readLanes(_ tensor: OpaquePointer, observed: Int, inputPower: Double) throws -> [[Float]] {
        let runtime = api.pointee
        var info: OpaquePointer?
        try Self.check(runtime.GetTensorTypeAndShape(tensor, &info), using: runtime)
        guard let info else { throw ModelError.invalidOutput }
        defer { runtime.ReleaseTensorTypeAndShapeInfo(info) }

        var elementType = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED
        var rank = 0
        try Self.check(runtime.GetTensorElementType(info, &elementType), using: runtime)
        try Self.check(runtime.GetDimensionsCount(info, &rank), using: runtime)
        guard elementType == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, rank == 3 else {
            throw ModelError.invalidOutput
        }
        var shape = [Int64](repeating: 0, count: rank)
        try Self.check(runtime.GetDimensions(info, &shape, rank), using: runtime)
        guard shape == [1, 2, Int64(Self.sampleCount)] else { throw ModelError.invalidOutput }

        var bytes: UnsafeMutableRawPointer?
        try Self.check(runtime.GetTensorMutableData(tensor, &bytes), using: runtime)
        guard let bytes else { throw ModelError.invalidOutput }
        let ptr = bytes.assumingMemoryBound(to: Float.self)
        let values = UnsafeBufferPointer(start: ptr, count: 2 * Self.sampleCount)
        guard values.allSatisfy(\.isFinite) else { throw ModelError.invalidOutput }

        let lane0Ptr = ptr
        let lane1Ptr = ptr.advanced(by: Self.sampleCount)
        let obsLen = vDSP_Length(observed)
        var power0: Float = 0
        var power1: Float = 0
        var peak0: Float = 0
        var peak1: Float = 0
        vDSP_svesq(lane0Ptr, 1, &power0, obsLen)
        vDSP_svesq(lane1Ptr, 1, &power1, obsLen)
        vDSP_maxmgv(lane0Ptr, 1, &peak0, obsLen)
        vDSP_maxmgv(lane1Ptr, 1, &peak1, obsLen)

        let power = Double(power0) + Double(power1)
        let peak = max(peak0, peak1)
        var gain: Float = (peak > 0 && power > 0) ? Float(min(sqrt(inputPower / power), 0.98 / Double(peak))) : 0

        var out0 = [Float](repeating: 0, count: Self.sampleCount)
        var out1 = [Float](repeating: 0, count: Self.sampleCount)
        if gain > 0 {
            out0.withUnsafeMutableBufferPointer { dst in
                if let dstBase = dst.baseAddress {
                    vDSP_vsmul(lane0Ptr, 1, &gain, dstBase, 1, obsLen)
                }
            }
            out1.withUnsafeMutableBufferPointer { dst in
                if let dstBase = dst.baseAddress {
                    vDSP_vsmul(lane1Ptr, 1, &gain, dstBase, 1, obsLen)
                }
            }
        }
        return [out0, out1]
    }

    private static func check(_ status: OpaquePointer?, using runtime: OrtApi) throws {
        guard let status else { return }
        defer { runtime.ReleaseStatus(status) }
        let message = runtime.GetErrorMessage(status).map { String(cString: $0) } ?? "ONNX Runtime"
        throw ModelError.inference(message)
    }

    private static func modelLocation() async throws -> URL {
        let task = activeDownload.withLock { pending in
            if let pending { return pending }
            let download = Task.detached(priority: .utility) {
                defer { activeDownload.withLock { $0 = nil } }
                return try await prepareArtifact()
            }
            pending = download
            return download
        }
        return try await task.value
    }

    private static func prepareArtifact() async throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let directory = support.appending(path: "EchoLens/OverlapModels", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let cached = directory.appending(path: "convtasnet-libri2mix-\(revision.prefix(12)).onnx")
        if isCachedArtifactValid(at: cached) { return cached }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        let client = URLSession(configuration: configuration)
        defer { client.finishTasksAndInvalidate() }
        let (temporary, response) = try await client.download(from: artifact)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw ModelError.downloadFailed
        }
        let bytes = try verifiedArtifact(at: temporary)
        try bytes.write(to: cached, options: .atomic)
        recordVerifiedCache(for: cached)
        return cached
    }

    private static func isCachedArtifactValid(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              values.isRegularFile == true,
              values.fileSize == artifactSize else {
            return false
        }
        if let modDate = values.contentModificationDate,
           verifiedCache.withLock({ $0?.url == url && $0?.fileSize == artifactSize && $0?.modificationDate == modDate }) {
            return true
        }
        guard (try? verifiedArtifact(at: url)) != nil else { return false }
        recordVerifiedCache(for: url)
        return true
    }

    private static func recordVerifiedCache(for url: URL) {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
              values.isRegularFile == true,
              let size = values.fileSize,
              let modDate = values.contentModificationDate else {
            return
        }
        verifiedCache.withLock { $0 = VerifiedCache(url: url, fileSize: size, modificationDate: modDate) }
    }

    private static func verifiedArtifact(at url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, values.fileSize == artifactSize else {
            throw ModelError.verificationFailed
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let checksum = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard data.count == artifactSize, checksum == digest else { throw ModelError.verificationFailed }
        return data
    }

    private enum ModelError: LocalizedError {
        case runtimeUnavailable, downloadFailed, verificationFailed, invalidInput, invalidOutput
        case inference(String)

        var errorDescription: String? {
            switch self {
            case .runtimeUnavailable: L10n.tr("本地语音分离引擎不可用。")
            case .downloadFailed: L10n.tr("无法下载本地语音分离模型。")
            case .verificationFailed: L10n.tr("本地语音分离模型校验失败。")
            case .invalidInput: L10n.tr("语音分离需要 2.56 秒的 16 kHz 单声道音频。")
            case .invalidOutput: L10n.tr("本地语音分离模型返回了无效音频。")
            case .inference(let message): message
            }
        }
    }
}
