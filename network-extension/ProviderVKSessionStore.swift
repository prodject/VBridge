import Foundation
import Security

/// Private to the VPN extension; no shared container or keychain group needed.
/// A session is usable only with the authorization ID saved by the app in the
/// current VPN configuration. The cookie itself never enters VPN preferences.
enum ProviderVKSessionStore {
    struct Session: Codable {
        let authorizationID: String
        let cookieHeader: String
        let expiry: Date

        func isValid(for expectedID: String, now: Date = Date()) -> Bool {
            !expectedID.isEmpty && authorizationID == expectedID && expiry > now &&
            !cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !cookieHeader.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
        }
    }

    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.vbridge.provider.vk-auth",
        kSecAttrAccount as String: "restart-session"
    ]

    static func load(authorizationID: String) -> Session? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let session = try? JSONDecoder().decode(Session.self, from: data),
              session.isValid(for: authorizationID) else { return nil }
        return session
    }

    @discardableResult
    static func save(_ session: Session) -> Bool {
        guard session.isValid(for: session.authorizationID),
              let data = try? JSONEncoder().encode(session) else { return false }
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    static func clear() { SecItemDelete(query as CFDictionary) }
}
