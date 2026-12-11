import AppKit
import Foundation
import UniformTypeIdentifiers

enum TranscriptExportFormat: String, CaseIterable, Identifiable {
    case markdown
    case plainText
    case srt
    case vtt

    var id: String { rawValue }

    var title: String {
        switch self {
        case .markdown: return "Markdown (.md)"
        case .plainText: return "纯文本 (.txt)"
        case .srt: return "SRT 字幕 (.srt)"
        case .vtt: return "WebVTT 字幕 (.vtt)"
        }
    }

    var fileExtension: String {
        switch self {
        case .markdown: return "md"
        case .plainText: return "txt"
        case .srt: return "srt"
        case .vtt: return "vtt"
        }
    }

    /// Subtitle formats need at least one caption to produce a meaningful file.
    var isSubtitle: Bool { self == .srt || self == .vtt }

    var contentType: UTType {
        switch self {
        case .markdown:
            return UTType(filenameExtension: "md") ?? .plainText
        case .plainText:
            return .plainText
        case .srt:
            return UTType(filenameExtension: "srt") ?? .plainText
        case .vtt:
            return UTType(filenameExtension: "vtt") ?? .plainText
        }
    }

    nonisolated func render(session: TranscriptSession) -> String {
        switch self {
        case .markdown: return TranscriptLog.markdown(for: session)
        case .plainText: return TranscriptLog.plainText(for: session)
        case .srt: return TranscriptLog.srt(for: session)
        case .vtt: return TranscriptLog.vtt(for: session)
        }
    }
}

@MainActor
enum SessionExporter {
    static func export(session: TranscriptSession, format: TranscriptExportFormat) throws {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.allowedContentTypes = [format.contentType]

        panel.nameFieldStringValue = "EchoLens_\(EchoFormatters.fileTimestampString(from: session.startedAt)).\(format.fileExtension)"
        panel.title = "导出会话记录"
        panel.message = "选择保存\(format.title)文件的位置"

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let content = format.render(session: session)
        try content.write(to: url, atomically: true, encoding: .utf8)
    }

    static func reveal(url: URL?) {
        if let url, FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSWorkspace.shared.open(TranscriptLog.directory)
        }
    }
}
