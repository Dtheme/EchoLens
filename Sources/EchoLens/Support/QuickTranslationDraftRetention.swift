import Foundation

enum QuickTranslationDraftRetention: Int, CaseIterable, Identifiable, Sendable {
    case clear = 0
    case threeMinutes = 180
    case fiveMinutes = 300
    case tenMinutes = 600

    static let preferenceKey = "quickTranslationDraftRetention"

    static var current: Self {
        Self(rawValue: UserDefaults.standard.integer(forKey: preferenceKey)) ?? .clear
    }

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .clear: L10n.tr("立即清空")
        case .threeMinutes: L10n.tr("保留 3 分钟")
        case .fiveMinutes: L10n.tr("保留 5 分钟")
        case .tenMinutes: L10n.tr("保留 10 分钟")
        }
    }
}
