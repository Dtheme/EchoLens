import Foundation
import Network

enum PluginBrowserAction: String, Codable, CaseIterable, Sendable {
    case openURL, googleSearch

    var keyword: String { self == .openURL ? "open" : "google" }
    var phrase: String { self == .openURL ? "打开链接" : "谷歌搜索" }
}

struct PluginBrowserLink: Equatable, Sendable {
    let url: URL
    let title: String
    let action: PluginBrowserAction

    init?(action: PluginBrowserAction, target: String, query: String, settings: [String: String]) {
        guard !query.isEmpty, PluginManifest.isLine(query, limit: PluginProcess.characterLimit),
              !target.contains(where: \.isWhitespace), !target.contains("\\"),
              let components = URLComponents(string: target), let url = components.url,
              let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme),
              Self.validAddress(target, components) else { return nil }
        switch action {
        case .openURL:
            let explicit = query.lowercased().hasPrefix("http://") || query.lowercased().hasPrefix("https://")
            guard explicit || settings["autoHTTPS"] != "false",
                  target.utf8.elementsEqual((explicit ? query : "https://" + query).utf8) else { return nil }
            title = url.absoluteString
        case .googleSearch:
            let term = settings["exact"] == "true" ? "\"" + query + "\"" : query
            guard target.hasPrefix("https://www.google.com/search?"), components.fragment == nil,
                  !target.contains("+"), let items = components.queryItems else { return nil }
            var expected: [URLQueryItem] = []
            if let language = settings["language"], language != "auto" {
                expected.append(URLQueryItem(name: "hl", value: language))
            }
            expected.append(URLQueryItem(name: "q", value: term))
            guard items == expected else { return nil }
            title = term
        }
        self.action = action
        self.url = url
    }

    private static func validAddress(_ target: String, _ components: URLComponents) -> Bool {
        guard components.user == nil, components.password == nil,
              let host = components.encodedHost, let scheme = target.range(of: "://"),
              target.range(of: #"%(?![0-9a-fA-F]{2})"#, options: .regularExpression) == nil else { return false }
        // An empty or overflowing port can also produce a nil URLComponents.port.
        let authority = target[scheme.upperBound...].prefix { !"/?#".contains($0) }
        guard !authority.isEmpty, !authority.hasSuffix(":"),
              components.port.map({ (1...65535).contains($0) }) ?? (components.rangeOfPort == nil) else { return false }
        if host.lowercased() == "localhost" { return true }
        if host.hasPrefix("["), host.hasSuffix("]") {
            return IPv6Address(String(host.dropFirst().dropLast())) != nil
        }
        if host.allSatisfy({ $0.isNumber || $0 == "." }) { return IPv4Address(host) != nil }
        let name = host.hasSuffix(".") ? host.dropLast() : host[...]
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        return name.utf8.count <= 253 && labels.count >= 2 && labels.allSatisfy { label in
            (1...63).contains(label.utf8.count) && !label.hasPrefix("-") && !label.hasSuffix("-") &&
                label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}
