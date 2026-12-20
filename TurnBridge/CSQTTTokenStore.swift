import Foundation
import Security

/// Link tokens stay in the app's Keychain, outside profile JSON and tunnel preferences.
enum CSQTTTokenStore {
    private static let service = "com.prodject.vbridge.csqtt-token"

    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: id.uuidString]
    }

    static func save(_ token: String, for id: UUID) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query(id) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(id).merging(attributes) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else {
            throw NSError(domain: service, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Unable to save the CSQTT access token securely."
            ])
        }
    }

    static func load(for id: UUID) throws -> String? {
        if let token = try subscriptionToken(for: id) { return token }
        var request = query(id)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let token = String(data: data, encoding: .utf8) else {
            throw NSError(domain: service, code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Unable to read the saved CSQTT access token."
            ])
        }
        return token
    }

    /// Subscription tokens are committed together with their profiles. Keep
    /// this reader schema-light so existing standalone importers need no UI or
    /// profile-library dependency. Regular profile tokens retain their old item.
    private static func subscriptionToken(for id: UUID) throws -> String? {
        let request: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.prodject.vbridge.profile-library",
            kSecAttrAccount as String: "state.v1",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = object["tokens"] as? [String: String] else {
            throw NSError(domain: service, code: Int(status), userInfo: [NSLocalizedDescriptionKey: "Unable to read saved subscription credentials."])
        }
        return tokens[id.uuidString]
    }

    static func delete(for id: UUID) {
        SecItemDelete(query(id) as CFDictionary)
    }
}
