import Foundation

extension DocumentTranslationView {
    struct TranslationSetup: Equatable, Sendable {
        let source: LanguageSelection
        let target: LanguageSelection
        let engine: TranslationEngine
        let config: CloudEngineConfig?
        let glossary: String
    }

    struct QueuedDocument: Identifiable, Sendable {
        let url: URL
        let format: TranslationDocumentFormat
        var exportFormat: TranslationDocumentFormat
        var ast: TranslationDocumentAST?
        var isParsing: Bool = true
        var parseFailure: String?
        var translationFailure: String?
        var completedSegments: Int = 0
        var estimatedRemainingSeconds: Double?
        var resolvedPairLabel: String?
        var translationTarget: SpeechLanguage?
        var isTranslated: Bool = false
        var setup: TranslationSetup?
        var hasUnexportedChanges = false

        var id: URL { url }

        var totalSegments: Int {
            ast?.segments.count ?? 0
        }

        var progressFraction: Double {
            let total = totalSegments
            guard total > 0 else { return 0 }
            return min(1.0, max(0.0, Double(completedSegments) / Double(total)))
        }

        var canExport: Bool {
            totalSegments > 0 && (isTranslated || completedSegments > 0)
        }

        mutating func restoreTranslation(from previous: Self) {
            let chosenFormat = exportFormat
            self = previous
            exportFormat = chosenFormat
        }

        mutating func applyProgress(_ progress: BatchTranslationProgress) {
            // Each callback carries a delta. Cancellation may prevent earlier deltas
            // from arriving, so only count translations present in the exportable AST.
            for update in progress.updates {
                guard ast?.segments.indices.contains(update.segmentID) == true else { continue }
                if ast?.segments[update.segmentID].engineTranslatedText == nil {
                    completedSegments += 1
                }
                if ast?.segments[update.segmentID].engineTranslatedText != update.translation {
                    hasUnexportedChanges = true
                }
                ast?.applyEngineTranslation(update.translation, forSegmentID: update.segmentID)
            }
            if completedSegments == totalSegments {
                estimatedRemainingSeconds = 0
            } else if progress.completedSegments == completedSegments {
                estimatedRemainingSeconds = progress.estimatedRemainingSeconds
            }
        }
    }

    static func closeWarning(for documents: [QueuedDocument], busy: Bool, editing: Bool) -> String? {
        if busy { return L10n.tr("文档任务将停止，尚未导出的译文和修改将丢失。原文件会保留。") }
        guard editing || documents.contains(where: \.hasUnexportedChanges) else { return nil }
        return L10n.tr("尚未导出的译文和修改将丢失。原文件会保留。")
    }

    static func confirmedIndices(for urls: [URL], in documents: [QueuedDocument]) -> [Int]? {
        let indices = urls.compactMap { url in documents.firstIndex { $0.url == url } }
        return !indices.isEmpty && indices.count == urls.count ? indices : nil
    }

    static func append(_ urls: [URL], to documents: inout [QueuedDocument]) -> String? {
        var known = Set(documents.map { $0.url.standardizedFileURL.path })

        var unsupported = 0
        var duplicates = 0
        var overflow = 0
        for url in urls {
            guard url.isFileURL, !url.hasDirectoryPath, ["", "localhost"].contains(url.host?.lowercased() ?? ""),
                  let format = TranslationDocumentFormat(fileExtension: url.pathExtension) else {
                unsupported += 1
                continue
            }
            guard known.insert(url.standardizedFileURL.path).inserted else {
                duplicates += 1
                continue
            }
            guard documents.count < 30 else {
                overflow += 1
                continue
            }
            documents.append(QueuedDocument(url: url, format: format, exportFormat: format.defaultExportFormat))
        }
        var notices: [String] = []
        if unsupported > 0 { notices.append(L10n.tr("%@ 个文件格式不支持", "\(unsupported)")) }
        if duplicates > 0 { notices.append(L10n.tr("已跳过 %@ 个重复文件", "\(duplicates)")) }
        if overflow > 0 { notices.append(L10n.tr("队列上限为 30 个文件，另有 %@ 个未添加", "\(overflow)")) }
        return notices.isEmpty ? nil : notices.joined(separator: L10n.tr("，"))
    }
}
