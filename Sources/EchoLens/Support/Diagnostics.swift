import Foundation
import Observation
import os

/// Unified `os.Logger` categories (`privacy: .public` so diagnostics show reliably in `log show` / Console.app).
enum EchoLog {
    static let audio = Logger(subsystem: "com.echolens.app", category: "audio")
    static let speech = Logger(subsystem: "com.echolens.app", category: "speech")
    static let translation = Logger(subsystem: "com.echolens.app", category: "translation")
    static let session = Logger(subsystem: "com.echolens.app", category: "session")
}

struct FinalTranslationTiming {
    let model: String
    let requestMs: Int
    let recognitionToPublishedMs: Int
    let prefetchLeadMs: Int?

    init(model: String, recognitionFinalAt: ContinuousClock.Instant,
         requestStartedAt: ContinuousClock.Instant, requestCompletedAt: ContinuousClock.Instant,
         publishedAt: ContinuousClock.Instant) {
        self.model = model
        requestMs = Self.milliseconds(requestStartedAt.duration(to: requestCompletedAt))
        recognitionToPublishedMs = Self.milliseconds(recognitionFinalAt.duration(to: publishedAt))
        prefetchLeadMs = requestStartedAt < recognitionFinalAt
            ? Self.milliseconds(requestStartedAt.duration(to: recognitionFinalAt)) : nil
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        let parts = duration.components
        return max(0, Int((Double(parts.seconds) * 1000 + Double(parts.attoseconds) / 1e15).rounded()))
    }
}

/// Live, lightweight runtime diagnostics surfaced in Settings › 音频 › 采集与识别诊断
/// and used to alert the user if an app (e.g. Chrome) is playing audio while the system tap reads silence.
@MainActor
@Observable
final class PipelineDiagnostics {
    static let shared = PipelineDiagnostics()

    var activeOutputApps: [String] = []
    var tapFormatSummary: String = "未启动"
    var tapSilentWarning: String?
    var micBuffersReceived: Int = 0
    var sysBuffersReceived: Int = 0
    var micEventsEmitted: Int = 0
    var sysEventsEmitted: Int = 0
    var micFinalsEmitted: Int = 0
    var sysFinalsEmitted: Int = 0
    var lastMicDB: Float = -120
    var lastSysDB: Float = -120
    var lastFinalTranslation: FinalTranslationTiming?
    var recentNotes: [String] = []

    private let maxNotes = 40
    private static let noteTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    private init() {}

    func resetSessionCounters() {
        tapSilentWarning = nil
        micBuffersReceived = 0
        sysBuffersReceived = 0
        micEventsEmitted = 0
        sysEventsEmitted = 0
        micFinalsEmitted = 0
        sysFinalsEmitted = 0
        lastMicDB = -120
        lastSysDB = -120
        lastFinalTranslation = nil
    }

    func appendNote(_ note: String) {
        recentNotes.append("[\(Self.noteTimeFormatter.string(from: Date()))] \(note)")
        if recentNotes.count > maxNotes {
            recentNotes.removeFirst(recentNotes.count - maxNotes)
        }
    }

    func formattedReport(state: AppState, includeDeviceAndEventDetails: Bool = true) -> String {
        let device = includeDeviceAndEventDetails ? " (\(state.currentRoute.deviceName))" : ""
        let microphoneLanguage = state.languageSelection(for: .microphone).displayName
        let systemLanguage = state.languageSelection(for: .system).displayName
        var lines: [String] = [
            "EchoLens 诊断报告",
            "运行状态: \(state.isRunning ? "运行中" : "已停止") | 路由: \(state.effectiveRoute.displayName)\(device) | 静音: \(state.outputIsMuted) | 静音看字幕: \(state.muteSystemOutputWhileRunning)",
            "麦克风: \(state.micEnabled ? "开" : "关") · \(microphoneLanguage) | buffers=\(micBuffersReceived) events=\(micEventsEmitted) finals=\(micFinalsEmitted) dBFS=\(String(format: "%.1f", lastMicDB))",
            "系统音频: \(state.systemEnabled ? "开" : "关") · \(systemLanguage) | format=\(tapFormatSummary) | buffers=\(sysBuffersReceived) events=\(sysEventsEmitted) finals=\(sysFinalsEmitted) dBFS=\(String(format: "%.1f", lastSysDB))",
            "翻译引擎: \(state.translationEngine.displayName) | 中文提前精译: \(state.prefetchCloudFinal ? "开启" : "关闭")",
        ]
        if includeDeviceAndEventDetails {
            lines.append("活跃发声应用: \(activeOutputApps.isEmpty ? "无" : activeOutputApps.joined(separator: ", "))")
        }
        if let timing = lastFinalTranslation {
            lines.append("最近终稿: \(timing.model) | 翻译=\(timing.requestMs) ms | ASR 定稿到发布=\(timing.recognitionToPublishedMs) ms | 提前量=\(timing.prefetchLeadMs.map { "\($0) ms" } ?? "未复用")")
        }
        if let warn = tapSilentWarning {
            lines.append(includeDeviceAndEventDetails ? "警告: \(warn)" : "警告: 检测到系统音频异常")
        }
        if includeDeviceAndEventDetails, !recentNotes.isEmpty {
            lines.append("--- 最近事件 ---")
            lines.append(contentsOf: recentNotes.suffix(15))
        }
        return lines.joined(separator: "\n")
    }
}
