import Foundation
import os
import Security

/// Minimal Keychain wrapper for API keys (generic passwords, service = bundle id).
enum KeychainStore {
    private static let service = "com.echolens.app"
    private static let cache = OSAllocatedUnfairLock<[String: (value: String?, failed: Bool)]>(initialState: [:])

    static func readFailed(_ account: String) -> Bool {
        cache.withLock { $0[account]?.failed == true }
    }

    static func get(
        _ account: String, retryIfFailed: Bool = false,
        lookup: (String) -> (OSStatus, Data?) = readItem
    ) -> String? {
        // Only retry a denied read on explicit user action, never on a view redraw.
        if let cached = cache.withLock({ $0[account] }), !cached.failed || !retryIfFailed {
            return cached.value
        }
        let (status, data) = lookup(account)
        let value = status == errSecSuccess ? data.flatMap { String(data: $0, encoding: .utf8) } : nil
        let failed = status != errSecItemNotFound && value == nil
        return cache.withLock {
            if let existing = $0[account], !existing.failed { return existing.value }
            $0[account] = (value, failed)
            return value
        }
    }

    private static func readItem(_ account: String) -> (OSStatus, Data?) {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: AnyObject?
        let status = SecItemCopyMatching(q as CFDictionary, &out)
        return (status, out as? Data)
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
            cache.withLock { $0[account] = (nil, false) }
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
        cache.withLock { $0[account] = (value, false) }
    }

    private struct WriteError: LocalizedError {
        let status: OSStatus

        var errorDescription: String? {
            L10n.tr("无法更新钥匙串中的 API Key（错误 %@）", String(status))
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
