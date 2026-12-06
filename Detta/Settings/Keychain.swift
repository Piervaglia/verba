import Foundation
import Security

/// The API keys, in the keychain. They never go near UserDefaults.
enum Keychain {
    /// The bundle identifier, so a build under another one keeps its keys apart: two apps
    /// sharing a keychain item also share every prompt macOS raises about it.
    static let service = Bundle.main.bundleIdentifier ?? "io.tild.detta"
    private static let previousService = "io.tild.pindrop"
    private static let groqAccount = "groq-api-key"
    private static let elevenLabsAccount = "elevenlabs-api-key"

    static var groqAPIKey: String? {
        get {
            if let value = read(groqAccount) { return value }
            // The app was renamed, so the key is filed under the old bundle identifier. Move it
            // rather than making the user find and paste it again.
            guard let carried = read(groqAccount, from: previousService) else { return nil }
            store(carried, groqAccount)
            SecItemDelete(query(groqAccount, previousService) as CFDictionary)
            return carried
        }
        set { store(newValue, groqAccount) }
    }

    /// ElevenLabs, for the Scribe live engine.
    static var elevenLabsAPIKey: String? {
        get { read(elevenLabsAccount) }
        set { store(newValue, elevenLabsAccount) }
    }

    private static func query(_ account: String, _ service: String = Keychain.service) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private static func read(_ account: String, from service: String = Keychain.service) -> String? {
        var query = query(account, service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Nil or empty deletes the key.
    private static func store(_ value: String?, _ account: String) {
        guard let value, !value.isEmpty else {
            SecItemDelete(query(account) as CFDictionary)
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        guard SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary) == errSecItemNotFound else { return }
        SecItemAdd(query(account).merging(attributes) { _, new in new } as CFDictionary, nil)
    }
}
