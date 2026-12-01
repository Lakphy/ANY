import Foundation
import Security

/// Abstraction over secret persistence so tests can inject an in-memory store without touching
/// the user's login Keychain.
nonisolated protocol SecretStore: Sendable {
    func string(forAccount account: String) -> String?
    func set(_ value: String?, forAccount account: String)
}

/// Default `SecretStore` backed by the macOS login Keychain.
nonisolated struct KeychainSecretStore: SecretStore {
    static let shared = KeychainSecretStore()

    func string(forAccount account: String) -> String? {
        Keychain.string(forAccount: account)
    }

    func set(_ value: String?, forAccount account: String) {
        Keychain.set(value, forAccount: account)
    }
}

/// Generic-password items in the login keychain, used for secrets such as API keys.
nonisolated enum Keychain {
    private static let service = Bundle.main.bundleIdentifier ?? "com.lakphy.any"

    static func string(forAccount account: String) -> String? {
        var query = baseQuery(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Stores `value`, or deletes the item when it's nil or empty.
    static func set(_ value: String?, forAccount account: String) {
        let query = baseQuery(account)
        guard let value, !value.isEmpty, let data = value.data(using: .utf8) else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let attributes = [kSecValueData as String: data]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil)
        }
    }

    private static func baseQuery(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
