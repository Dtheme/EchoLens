import Foundation
import os
import Security

/// Minimal Keychain wrapper for API keys (generic passwords, service = bundle id).
enum KeychainStore {
    private static let service = "com.echolens.app"
    private static let cache = OSAllocatedUnfairLock<[String: Optional<String>]>(initialState: [:])

    static func get(_ account: String) -> String? {
        if let cached = cache.withLock({ $0[account] }) {
            return cached
        }
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        let value: String?
        if status == errSecSuccess, let data = out as? Data {
            value = String(data: data, encoding: .utf8)
        } else {
            value = nil
        }
        if status != errSecInteractionNotAllowed {
            cache.withLock {
                if $0.index(forKey: account) == nil {
                    $0.updateValue(value, forKey: account)
                }
            }
        }
        return value
    }

    static func set(_ value: String?, for account: String) throws {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        guard let value, !value.isEmpty else {
            let status = SecItemDelete(base as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw WriteError(status: status)
            }
            cache.withLock { _ = $0.updateValue(nil, forKey: account) }
            return
        }

        let update = [kSecValueData as String: Data(value.utf8)]
        var status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var add = base.merging(update) { _, data in data }
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            status = SecItemAdd(add as CFDictionary, nil)
            if status == errSecDuplicateItem {
                status = SecItemUpdate(base as CFDictionary, update as CFDictionary)
            }
        }
        guard status == errSecSuccess else { throw WriteError(status: status) }
        cache.withLock { _ = $0.updateValue(value, forKey: account) }
    }

    private struct WriteError: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            "无法更新钥匙串中的 API Key（错误 \(status)）"
        }
    }

    /// Keys supplied through the environment are scoped to the provider's default origin.
    static func apiKey(for engine: TranslationEngine, baseURL: String) -> String? {
        guard engine.isCloud else { return nil }
        if let k = get(engine.keychainAccount), !k.isEmpty { return k }
        guard allowsEnvironmentKey(for: engine, baseURL: baseURL) else { return nil }
        let env = ProcessInfo.processInfo.environment
        switch engine {
        case .deepseek: return env["DEEPSEEK_API_KEY"]
        case .kimi: return env["MOONSHOT_API_KEY"]
        case .doubao: return env["DOUBAO_API_KEY"]
        case .openAI, .custom: return env["OPENAI_API_KEY"]
        case .apple: return nil
        }
    }

    static func allowsEnvironmentKey(for engine: TranslationEngine, baseURL: String) -> Bool {
        if engine.usesLiveAudio { return baseURL == engine.defaultBaseURL }
        guard let url = try? CloudTranslator.endpointURL(baseURL: baseURL, path: ""),
              let provider = URL(string: engine.defaultBaseURL),
              let providerHost = provider.host?.lowercased() else { return false }
        return url.scheme?.lowercased() == "https"
            && url.host?.lowercased() == providerHost
            && (url.port ?? 443) == 443
    }
}
