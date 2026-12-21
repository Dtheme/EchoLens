import Foundation
import Observation

/// Entries are explicitly saved by the user. No implicit clipboard or capture history.
@MainActor @Observable
final class QuickPhrasebook {
    struct Entry: Identifiable, Equatable, Codable, Sendable {
        let id: UUID
        let original: String
        let source: SpeechLanguage
        let target: SpeechLanguage
        var translation: String

        func matches(_ request: QuickTextTranslation.Request) -> Bool {
            source == request.source && target == request.target && original == request.text
        }
    }

    enum SaveError: LocalizedError, Equatable {
        case tooLong, empty, full, invalidData

        var errorDescription: String? {
            switch self {
            case .tooLong: L10n.tr("原文和译文各限 1,000 字。")
            case .empty: L10n.tr("原文和译文不能为空。")
            case .full: L10n.tr("常用译法已满，请在「设置 → 通用」中移除不再需要的条目。")
            case .invalidData: L10n.tr("无法读取已有的常用译法。为保留原数据，已暂停写入。")
            }
        }
    }

    private static let storageKey = "quickTranslation.savedPhrases.v1"
    static let maximumCount = 200
    private let defaults: UserDefaults
    private(set) var entries: [Entry] = []
    private(set) var readError: SaveError?
    var enabled: Bool {
        didSet { defaults.set(enabled, forKey: "quickTranslation.useSavedPhrases") }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = defaults.object(forKey: "quickTranslation.useSavedPhrases") as? Bool ?? true
        if let data = defaults.data(forKey: Self.storageKey) {
            if let saved = try? JSONDecoder().decode([Entry].self, from: data) {
                entries = saved
            } else {
                readError = .invalidData
            }
        }
    }

    func entry(for request: QuickTextTranslation.Request) -> Entry? {
        entries.first { $0.matches(request) }
    }

    func lookup(_ request: QuickTextTranslation.Request, engine: TranslationEngine) -> QuickTextTranslation.Result? {
        guard enabled, let match = entry(for: request) else { return nil }
        return .init(text: match.translation, source: match.source, target: match.target,
                     engine: engine, isSavedPhrase: true)
    }

    /// Pinned windows, retained drafts and Undo can outlive edits in Settings.
    /// Resolve only explicitly saved results again, without contacting a provider.
    func current(_ value: QuickTextTranslation.Result?, original: String) -> QuickTextTranslation.Result? {
        guard let value, value.isSavedPhrase else { return value }
        return lookup(value.request(for: original), engine: value.engine)
    }

    func save(_ request: QuickTextTranslation.Request, translation: String) throws {
        let text = translation.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !request.text.isEmpty else { throw SaveError.empty }
        for value in [request.text, text] {
            guard value.utf8.count <= 8_000, value.count <= 1_000 else { throw SaveError.tooLong }
        }
        var updated = entries
        let id = entry(for: request)?.id ?? UUID()
        updated.removeAll { $0.id == id }
        guard updated.count < Self.maximumCount else { throw SaveError.full }
        updated.insert(Entry(id: id, original: request.text, source: request.source,
                             target: request.target, translation: text), at: 0)
        try persist(updated)
    }

    func remove(_ id: UUID) throws {
        try persist(entries.filter { $0.id != id })
    }

    private func persist(_ updated: [Entry]) throws {
        if let readError { throw readError }
        if updated.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
        } else {
            defaults.set(try JSONEncoder().encode(updated), forKey: Self.storageKey)
        }
        entries = updated
    }
}
