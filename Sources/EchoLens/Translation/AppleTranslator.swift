import Foundation
import Translation
import os

/// On-device translation via Apple's Translation framework.
/// Uses `TranslationSession(installedSource:target:)` (macOS 26), caching one session per
/// language pair. Throws `TranslatorError.languageNotInstalled` if the pair isn't downloaded.
final class AppleTranslator: Translator {
    let engineID = "apple"

    private struct PairKey: Hashable, Sendable {
        let from: SpeechLanguage
        let to: SpeechLanguage
    }

    /// Serializes session lookup and translation calls for one language pair.
    private actor SessionWorker {
        private let from: SpeechLanguage
        private let to: SpeechLanguage
        private var session: TranslationSession?
        private var lastPreview: (source: String, target: String)?
        private var activeRequest: UUID?
        private var waiting: [(id: UUID, isPreview: Bool, continuation: CheckedContinuation<Void, Error>)] = []

        init(from: SpeechLanguage, to: SpeechLanguage) {
            self.from = from
            self.to = to
        }

        func translate(_ text: String, isPreview: Bool, preserveParagraphs: Bool) async throws -> String {
            let id = UUID()
            return try await withTaskCancellationHandler {
                try await acquire(id, isPreview: isPreview)
                defer { finishRequest() }
                try Task.checkCancellation()
                if !preserveParagraphs, let lastPreview, lastPreview.source == text { return lastPreview.target }
                lastPreview = nil
                let result = try await performTranslation(text, preserveParagraphs: preserveParagraphs)
                // A preview may be canceled by the matching final while the model is finishing.
                if isPreview, !result.isEmpty, text.utf8.count <= 2_048 {
                    lastPreview = (text, result)
                }
                try Task.checkCancellation()
                return result
            } onCancel: {
                Task { await self.cancelRequest(id) }
            }
        }

        // Actor reentrancy would otherwise allow overlapping calls while TranslationSession is suspended.
        private func acquire(_ id: UUID, isPreview: Bool) async throws {
            try Task.checkCancellation()
            if activeRequest == nil {
                activeRequest = id
                return
            }
            try await withCheckedThrowingContinuation { continuation in
                waiting.append((id, isPreview, continuation))
            }
        }

        private func finishRequest() {
            if waiting.isEmpty {
                activeRequest = nil
            } else {
                let next = waiting.remove(at: waiting.firstIndex(where: { !$0.isPreview }) ?? 0)
                activeRequest = next.id
                next.continuation.resume()
            }
        }

        private func cancelRequest(_ id: UUID) {
            if let index = waiting.firstIndex(where: { $0.id == id }) {
                waiting.remove(at: index).continuation.resume(throwing: CancellationError())
            }
        }

        private func performTranslation(_ text: String, preserveParagraphs: Bool) async throws -> String {
            for _ in 0..<2 {
                try Task.checkCancellation()
                let activeSession = try await preparedSession()
                try Task.checkCancellation()
                do {
                    if preserveParagraphs, text.contains(where: \.isNewline) {
                        return try await translateParagraphs(text, using: activeSession)
                    }
                    // The Apple session can stall if canceled while a preview is in flight.
                    let response = try await activeSession.translate(text)
                    return response.targetText
                } catch TranslationError.notInstalled {
                    session = nil
                    try await reportUnavailableSession()
                } catch TranslationError.nothingToTranslate {
                    try Task.checkCancellation()
                    return ""
                } catch TranslationError.alreadyCancelled {
                    session = nil
                    try Task.checkCancellation()
                } catch TranslationError.unsupportedLanguagePairing,
                        TranslationError.unsupportedSourceLanguage,
                        TranslationError.unsupportedTargetLanguage {
                    session = nil
                    try Task.checkCancellation()
                    throw TranslatorError.unsupportedLanguagePair(pairLabel)
                } catch let error as TranslatorError {
                    throw error
                } catch {
                    try Task.checkCancellation()
                    session = nil
                    let code = (error as NSError).code
                    EchoLog.translation.warning("Apple translation failed with error code \(code, privacy: .public)")
                    throw TranslatorError.temporarilyUnavailable(L10n.tr("Apple 翻译暂时不可用，请稍后重试（错误 %@）。", String(code)))
                }
            }
            throw TranslatorError.temporarilyUnavailable(L10n.tr("Apple 翻译会话已结束，请重试。"))
        }

        private func translateParagraphs(_ text: String, using session: TranslationSession) async throws -> String {
            let blocks = text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            var ids: [String: String] = [:]
            var requests: [TranslationSession.Request] = []
            for block in blocks where ids[block] == nil {
                // Keep standalone Latin names in CJK screenshots intact, including their capitalization.
                if to.isEnglish, from.isChinese || from.isJapanese,
                   block.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) { continue }
                let id = String(requests.count)
                ids[block] = id
                requests.append(.init(sourceText: block, clientIdentifier: id))
            }
            guard !requests.isEmpty else { return text }
            let responses = try await session.translations(from: requests)
            try Task.checkCancellation()
            var results: [String: String] = [:]
            for response in responses {
                let source = response.sourceText
                guard let id = response.clientIdentifier, id == ids[source], results[source] == nil else {
                    throw TranslatorError.badResponse(L10n.tr("Apple 翻译返回的段落不匹配"))
                }
                let target = response.targetText.split(whereSeparator: \.isNewline).joined(separator: " ")
                if !target.trimmingCharacters(in: .whitespaces).isEmpty { results[source] = target }
            }
            guard results.count == requests.count else {
                throw TranslatorError.badResponse(L10n.tr("Apple 翻译返回的段落不完整"))
            }
            return blocks.map { results[$0] ?? $0 }.joined(separator: "\n\n")
        }

        private func preparedSession() async throws -> TranslationSession {
            if let session {
                return session
            }
            let candidate = TranslationSession(
                installedSource: from.translationLanguage,
                target: to.translationLanguage
            )
            guard await candidate.isReady else {
                try await reportUnavailableSession()
            }
            try Task.checkCancellation()
            session = candidate
            return candidate
        }

        private func reportUnavailableSession() async throws -> Never {
            try Task.checkCancellation()
            let status = await AppleTranslator.status(from: from, to: to)
            try Task.checkCancellation()
            throw status.unavailableError(for: pairLabel)
        }

        private var pairLabel: String {
            "\(from.displayName) → \(to.displayName)"
        }
    }

    private actor WorkerRegistry {
        private var workers: [PairKey: SessionWorker] = [:]

        func worker(for key: PairKey) -> SessionWorker {
            if let existing = workers[key] {
                return existing
            }
            let created = SessionWorker(from: key.from, to: key.to)
            workers[key] = created
            return created
        }

        func removeAll() {
            workers.removeAll()
        }
    }

    private let registry = WorkerRegistry()

    init() {}

    func resetSessions() async {
        await registry.removeAll()
    }

    func translate(_ text: String, from: SpeechLanguage, to: SpeechLanguage,
                   context: [TranslationContextLine]) async throws -> String {
        try await translate(text, from: from, to: to, context: context, options: .default)
    }

    func translate(_ text: String, from: SpeechLanguage, to: SpeechLanguage,
                   context: [TranslationContextLine], options: TranslationOptions) async throws -> String {
        try Task.checkCancellation()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard !from.matchesTranslationLanguage(to) else { return trimmed }

        let worker = await registry.worker(for: PairKey(from: from, to: to))
        return try await worker.translate(trimmed, isPreview: options.isPreview, preserveParagraphs: options.preserveParagraphs)
    }

    enum PairStatus: Sendable {
        case installed, downloadable, unsupported

        func unavailableError(for pair: String) -> TranslatorError {
            switch self {
            case .installed:
                .temporarilyUnavailable(L10n.tr("%@ 语言包已安装，Apple 翻译还没准备好。请稍等片刻再重试。", pair))
            case .downloadable: .languageNotInstalled(pair)
            case .unsupported: .unsupportedLanguagePair(pair)
            }
        }
    }

    /// Availability of a language pair (`LanguageAvailability`).
    static func status(from: SpeechLanguage, to: SpeechLanguage) async -> PairStatus {
        guard !from.matchesTranslationLanguage(to) else { return .unsupported }
        let status = await LanguageAvailability().status(
            from: from.translationLanguage,
            to: to.translationLanguage
        )
        switch status {
        case .installed: return .installed
        case .supported: return .downloadable
        case .unsupported: return .unsupported
        @unknown default: return .unsupported
        }
    }
}
