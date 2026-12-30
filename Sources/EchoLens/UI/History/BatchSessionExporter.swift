import AppKit
import Darwin
import Foundation
import UniformTypeIdentifiers

/// Exports several sessions at once, either as loose files in a folder or as one `.zip` archive.
///
/// File names are deterministic (`EchoLens_<start>_<title>.<ext>`) and collision-safe, so exporting
/// the same selection twice into one folder never overwrites earlier files.
enum BatchSessionExporter {
    enum Destination: Sendable {
        case folder(URL)
        case zip(URL)
    }

    enum ExportError: LocalizedError, Equatable {
        case nothingToExport
        case archiveFailed(String)

        var errorDescription: String? {
            switch self {
            case .nothingToExport: L10n.tr("所选会话没有可导出的内容。")
            case .archiveFailed(let detail): L10n.tr("压缩包生成失败：%@", detail)
            }
        }
    }

    struct Result: Equatable, Sendable {
        var exportedFiles: [URL] = []
        var skippedCount = 0
    }

    /// Writes the sessions and returns every file that was produced.
    /// Subtitle formats skip sessions that have no captions (they would produce empty cue files).
    @discardableResult
    nonisolated static func export(
        _ sessions: [TranscriptSession],
        format: TranscriptExportFormat,
        to destination: Destination,
        fileManager: FileManager = .default
    ) throws -> Result {
        let exportable = sessions.filter { format.isSubtitle ? !$0.entries.isEmpty : $0.hasRecordContent }
        guard !exportable.isEmpty else { throw ExportError.nothingToExport }
        var result = Result(skippedCount: sessions.count - exportable.count)

        switch destination {
        case .folder(let folder):
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            result.exportedFiles = try writeFiles(exportable, format: format, into: folder, fileManager: fileManager)
        case .zip(let archive):
            let staging = fileManager.temporaryDirectory.appending(path: "EchoLensExport-\(UUID().uuidString)")
            let bundleName = archive.deletingPathExtension().lastPathComponent
            let bundle = staging.appending(path: bundleName.isEmpty ? L10n.tr("EchoLens 会话记录") : bundleName)
            defer { try? fileManager.removeItem(at: staging) }
            try fileManager.createDirectory(at: bundle, withIntermediateDirectories: true)
            _ = try writeFiles(exportable, format: format, into: bundle, fileManager: fileManager)
            try zip(folder: bundle, to: archive, fileManager: fileManager)
            result.exportedFiles = [archive]
        }
        return result
    }

    /// Lets the user pick a destination, then exports. Returns `nil` when the panel is cancelled.
    @MainActor
    static func presentExport(_ sessions: [TranscriptSession], format: TranscriptExportFormat, asZip: Bool) async throws -> Result? {
        let stamp = EchoFormatters.fileTimestampString(from: .now)
        let destination: Destination
        if asZip {
            let panel = NSSavePanel()
            panel.canCreateDirectories = true
            panel.allowedContentTypes = [.zip]
            panel.nameFieldStringValue = L10n.tr("EchoLens_%@场会话_%@.zip", "\(sessions.count)", stamp)
            panel.title = L10n.tr("导出为压缩包")
            panel.message = L10n.tr("%@ 场会话将以%@打包", "\(sessions.count)", format.title)
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            destination = .zip(url)
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            panel.prompt = L10n.tr("导出到此处")
            panel.title = L10n.tr("导出到文件夹")
            panel.message = L10n.tr("%@ 场会话将分别保存为%@", "\(sessions.count)", format.title)
            guard panel.runModal() == .OK, let folder = panel.url else { return nil }
            destination = .folder(folder)
        }
        let result = try await Task.detached(priority: .userInitiated) {
            try export(sessions, format: format, to: destination)
        }.value
        NSWorkspace.shared.activateFileViewerSelecting(result.exportedFiles)
        return result
    }

    // MARK: - Naming

    nonisolated static func fileName(for session: TranscriptSession, format: TranscriptExportFormat) -> String {
        var base = "EchoLens_\(EchoFormatters.fileTimestampString(from: session.startedAt))"
        if let title = session.customTitle.map(sanitizedTitle), !title.isEmpty {
            base += "_\(title)"
        }
        return exportFilename(stem: base, suffix: "." + format.fileExtension)
    }

    private nonisolated static func sanitizedTitle(_ title: String) -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.newlines).union(.controlCharacters)
            .subtracting(CharacterSet(charactersIn: "\u{200C}\u{200D}"))
        let cleaned = title.unicodeScalars.map { forbidden.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        return String(cleaned.prefix(60))
    }

    private nonisolated static func uniqueURL(for name: String, in folder: URL, taken: inout Set<String>,
                                              fileManager: FileManager) -> URL {
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = name
        var counter = 2
        while taken.contains(candidate.lowercased()) || fileManager.fileExists(atPath: folder.appending(path: candidate).path) {
            candidate = exportFilename(stem: stem, suffix: " (\(counter)).\(ext)")
            counter += 1
        }
        taken.insert(candidate.lowercased())
        return folder.appending(path: candidate)
    }

    private nonisolated static func writeFiles(_ sessions: [TranscriptSession], format: TranscriptExportFormat,
                                               into folder: URL, fileManager: FileManager) throws -> [URL] {
        var taken: Set<String> = []
        var written: [URL] = []
        for session in sessions.sorted(by: { $0.startedAt < $1.startedAt }) {
            let name = fileName(for: session, format: format)
            let data = Data(format.render(session: session).utf8)
            let staged = folder.appending(path: ".EchoLens-\(UUID()).partial")
            try data.write(to: staged, options: .withoutOverwriting)
            defer { try? fileManager.removeItem(at: staged) }
            while true {
                let url = uniqueURL(for: name, in: folder, taken: &taken, fileManager: fileManager)
                // Another export can claim the same name after uniqueURL returns.
                if renamex_np(staged.path, url.path, UInt32(RENAME_EXCL)) != 0 {
                    let code = errno
                    if code == EEXIST { continue }
                    guard code == ENOTSUP else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO) }
                    // Volumes without exclusive rename still support exclusive creation.
                    do { try data.write(to: url, options: .withoutOverwriting) }
                    catch CocoaError.fileWriteFileExists { continue }
                }
                written.append(url)
                break
            }
        }
        return written
    }

    // MARK: - Archive

    private nonisolated static func zip(folder: URL, to archive: URL, fileManager: FileManager) throws {
        // Build next to the destination, then swap in, so a failure never leaves a half-written archive.
        let partial = archive.deletingLastPathComponent().appending(path: ".EchoLens-\(UUID()).partial")
        defer { try? fileManager.removeItem(at: partial) }
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", folder.path, partial.path]
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw ExportError.archiveFailed(error.localizedDescription)
        }
        // Drain the pipe while ditto runs so a full stderr buffer cannot deadlock the export.
        let diagnostics = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let detail = String(data: diagnostics, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw ExportError.archiveFailed(detail?.isEmpty == false ? detail! : L10n.tr("ditto 退出码 %@", "\(process.terminationStatus)"))
        }
        if fileManager.fileExists(atPath: archive.path) {
            _ = try fileManager.replaceItemAt(archive, withItemAt: partial)
        } else {
            try fileManager.moveItem(at: partial, to: archive)
        }
    }
}
