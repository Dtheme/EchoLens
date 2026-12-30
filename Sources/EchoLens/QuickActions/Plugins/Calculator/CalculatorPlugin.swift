import Foundation

extension QuickActionPlugin {
    static var calculator: Self {
        Self(id: "calculator", title: L10n.tr("计算器"),
             subtitle: L10n.tr("直接输入算式，按回车复制数值。"), icon: .calculator,
             settings: [
                PluginSettingGroup(name: L10n.tr("计算结果"), fields: [
                    PluginSetting(key: "precision", type: .choice, name: L10n.tr("最多保留的小数位数"),
                                  defaultValue: "12", options: ["2", "4", "6", "8", "12"].map { .init(value: $0, name: $0) }),
                    PluginSetting(key: "inText", type: .toggle, name: L10n.tr("同时计算原文中的算式"),
                                  hint: L10n.tr("输入「合计 128 × 2」时，译文和数值分行显示。"), defaultValue: "true")
                ])
             ],
             provider: .preview { input, mode, settings in
                 let precision = Int(settings["precision"] ?? "") ?? 12
                 if mode == .translation {
                     guard let preview = QuickCalculator.preview(input, precision: precision),
                           preview.expression == nil || settings["inText"] != "false" else { return nil }
                     return preview.result.output(expression: preview.expression)
                 }
                 return QuickCalculator.evaluate(input, precision: precision).output()
             })
    }
}

private extension QuickCalculator.Result {
    var message: String? {
        switch self {
        case .incomplete: L10n.tr("请补全算式")
        case .divisionByZero: L10n.tr("除数不能为零")
        case .outOfRange: L10n.tr("结果超出范围")
        case .insufficientPrecision: L10n.tr("结果太小，请在计算器设置中增加小数位数")
        case .invalid: L10n.tr("算式有误")
        case .notExpression, .value: nil
        }
    }

    func output(expression: String? = nil) -> QuickPreview? {
        if case .value(let text, let approximate) = self {
            let symbol = approximate ? "≈" : "="
            let prefix = expression.map { $0 + " " + symbol + " " } ?? (approximate ? "≈ " : "")
            let value = QuickValue(text: text, icon: .calculator, description: prefix + text,
                                   displayPrefix: approximate ? "≈ " : "")
            return .value(value, standalone: expression == nil)
        }
        return message.map { .notice($0, warning: self != .incomplete) }
    }
}
