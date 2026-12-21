import Foundation

enum L10n {
    #if SWIFT_PACKAGE
    static let bundle = Bundle.module
    #else
    static let bundle = Bundle.main
    #endif

    static func tr(_ key: String, _ arguments: String...) -> String {
        let text = bundle.localizedString(forKey: key, value: nil, table: nil)
        return arguments.isEmpty ? text : String(format: text, arguments: arguments)
    }
}
