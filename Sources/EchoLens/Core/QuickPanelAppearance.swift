import Foundation

struct QuickPanelColors: Codable, Equatable, Sendable {
    var background: Int
    var text: Int
    var accent: Int

    var isValid: Bool {
        [background, text, accent].allSatisfy { (0...0xFFFFFF).contains($0) }
    }
}

enum QuickPanelTheme: String, CaseIterable, Codable, Sendable {
    case automatic, ocean, forest, sand, iris, custom

    var title: String {
        switch self {
        case .automatic: L10n.tr("默认")
        case .ocean: L10n.tr("深海")
        case .forest: L10n.tr("松林")
        case .sand: L10n.tr("暖沙")
        case .iris: L10n.tr("鸢尾")
        case .custom: L10n.tr("自定")
        }
    }

    var preset: QuickPanelAppearance.Values {
        switch self {
        case .automatic, .custom:
            .init()
        case .ocean:
            .init(palette: .init(background: 0x142843, text: 0xE9F3FF, accent: 0x89D6FF),
                  opacity: 0.86, cornerRadius: 22, fontSize: 18, borderWidth: 1)
        case .forest:
            .init(palette: .init(background: 0x153731, text: 0xEFF7E5, accent: 0xBEE995),
                  opacity: 0.90, cornerRadius: 16, fontSize: 18, borderWidth: 0.5)
        case .sand:
            .init(palette: .init(background: 0xFFF0D8, text: 0x452F24, accent: 0x97451C),
                  opacity: 0.96, cornerRadius: 10)
        case .iris:
            .init(palette: .init(background: 0xEDE7FF, text: 0x352652, accent: 0x6843AE),
                  opacity: 0.94, cornerRadius: 24, fontSize: 18, borderWidth: 1)
        }
    }
}

struct QuickPanelAppearance: Equatable, Codable, Sendable {
    static let opacityRange = 0.30...1.0
    static let radiusRange = 0.0...26.0
    static let fontRange = 13.0...22.0
    static let borderRange = 0.0...3.0

    struct Values: Equatable, Codable, Sendable {
        var palette: QuickPanelColors?
        var opacity = 0.94
        var cornerRadius = 15.0
        var fontSize = 17.0
        var borderWidth = 0.0

        func colors(dark: Bool) -> QuickPanelColors {
            if let palette { return palette }
            return dark ? QuickPanelColors(background: 0x1A1D1D, text: 0xF0EEE8, accent: 0xA8C8AE)
                        : QuickPanelColors(background: 0xF6F5EF, text: 0x262B27, accent: 0x366B4F)
        }
    }

    private(set) var theme: QuickPanelTheme = .automatic
    private(set) var custom: Values?

    var current: Values {
        get { values(for: theme) }
        set {
            custom = newValue
            theme = .custom
        }
    }

    func values(for option: QuickPanelTheme) -> Values {
        if option == .custom, let custom { return custom }
        return option.preset
    }

    mutating func select(_ option: QuickPanelTheme) {
        if option == .custom && custom == nil { custom = current }
        theme = option
    }

    mutating func setColor(_ key: WritableKeyPath<QuickPanelColors, Int>, to rgb: Int, dark: Bool) {
        guard (0...0xFFFFFF).contains(rgb) else { return }
        var updated = current.colors(dark: dark)
        guard updated[keyPath: key] != rgb else { return }
        updated[keyPath: key] = rgb
        current.palette = updated
    }

    static func load(_ data: Data?) -> Self {
        guard let data, var style = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        if var values = style.custom, values.palette?.isValid != false {
            values.opacity = min(max(values.opacity, opacityRange.lowerBound), opacityRange.upperBound)
            values.cornerRadius = min(max(values.cornerRadius, radiusRange.lowerBound), radiusRange.upperBound)
            values.fontSize = min(max(values.fontSize, fontRange.lowerBound), fontRange.upperBound)
            values.borderWidth = min(max(values.borderWidth, borderRange.lowerBound), borderRange.upperBound)
            style.custom = values
        } else {
            style.custom = nil
            if style.theme == .custom { style.theme = .automatic }
        }
        return style
    }
}
