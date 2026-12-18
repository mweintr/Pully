import Foundation
import Security

/// Stores the GitHub token in the login keychain.
enum Keychain {
    private static let service = "Pully GitHub token"
    private static let account = "github.com"

    private static var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    // Read the keychain once per launch, so macOS asks for access at most once.
    private static let lock = NSLock()
    private static var cached: String??

    static func read() -> String? {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        let value = readFromKeychain()
        cached = .some(value)
        return value
    }

    private static func readFromKeychain() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Saves the token, or removes it when `value` is empty.
    static func save(_ value: String) {
        SecItemDelete(baseQuery as CFDictionary)
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            var query = baseQuery
            query[kSecValueData as String] = Data(trimmed.utf8)
            SecItemAdd(query as CFDictionary, nil)
        }
        lock.lock(); defer { lock.unlock() }
        cached = .some(trimmed.isEmpty ? nil : trimmed)
    }
}
