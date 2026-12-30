import Foundation

struct PluginSettingGroup: Codable, Equatable, Sendable {
    let name: String
    var localizedNames: [String: String]?
    let fields: [PluginSetting]

    var title: String { PluginManifest.localized(name, localizedNames) }

    static func valid(_ groups: [Self]) -> Bool {
        let fields = groups.flatMap(\.fields)
        guard groups.count <= 8, fields.count <= 24, Set(fields.map(\.key)).count == fields.count else {
            return false
        }
        return groups.allSatisfy {
            !$0.fields.isEmpty && PluginManifest.validNames($0.name, $0.localizedNames)
        } && fields.allSatisfy(\.isValid)
    }
}

struct PluginSetting: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case toggle, choice }

    struct Option: Codable, Equatable, Sendable {
        let value: String
        let name: String
        var localizedNames: [String: String]?
        var title: String { PluginManifest.localized(name, localizedNames) }
    }

    let key: String
    let type: Kind
    let name: String
    var localizedNames: [String: String]?
    var hint: String?
    var localizedHints: [String: String]?
    let defaultValue: String
    var options: [Option]?

    var id: String { key }
    var title: String { PluginManifest.localized(name, localizedNames) }
    var displayHint: String? { hint.map { PluginManifest.localized($0, localizedHints) } }

    func accepts(_ value: String) -> Bool {
        switch type {
        case .toggle: value == "true" || value == "false"
        case .choice: options?.contains { $0.value == value } == true
        }
    }

    var isValid: Bool {
        guard key.range(of: #"^[a-z][a-zA-Z0-9_]{0,39}\z"#, options: .regularExpression) != nil,
              PluginManifest.validNames(name, localizedNames), accepts(defaultValue) else { return false }
        if let hint {
            guard PluginManifest.validNames(hint, localizedHints, limit: 120) else { return false }
        } else if localizedHints != nil {
            return false
        }
        switch type {
        case .toggle:
            return options == nil
        case .choice:
            guard let options, (2...16).contains(options.count),
                  Set(options.map(\.value)).count == options.count else { return false }
            return options.allSatisfy {
                $0.value.utf8.count <= 64 && PluginManifest.isLine($0.value, limit: 64) &&
                    PluginManifest.validNames($0.name, $0.localizedNames)
            }
        }
    }
}

extension QuickActionPlugin {
    var settingsKey: String { "quickActionSettings.v1." + (external?.token.uuidString ?? id) }
    var fields: [PluginSetting] { settings.flatMap(\.fields) }

    func compatibleValues(for manifest: PluginManifest) -> [String: String] {
        let current = fields
        let next = (manifest.settings ?? []).flatMap(\.fields)
        return values.filter { key, value in
            guard let field = next.first(where: { $0.key == key }),
                  field.type == current.first(where: { $0.key == key })?.type else { return false }
            return field.accepts(value)
        }
    }

    func resolvedSettings(_ overrides: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for field in fields {
            if let value = overrides[field.key], field.accepts(value) {
                result[field.key] = value
            } else {
                result[field.key] = field.defaultValue
            }
        }
        return result
    }
}
