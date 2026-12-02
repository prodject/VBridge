import Foundation
import Security
import NetworkExtension

enum VKCookieStore {
    private static let service = "app.vbridge.vk-auth"
    private static let account = "vk-cookie"

    struct Stored: Codable, Sendable {
        let cookieHeader: String
        let expiry: Date
        let savedAt: Date
    }

    @discardableResult
    static func save(cookieHeader: String, expiry: Date) -> Bool {
        let stored = Stored(cookieHeader: cookieHeader, expiry: expiry, savedAt: Date())
        guard isValid(stored) else { return false }
        guard let data = try? JSONEncoder().encode(stored) else { return false }

        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        var status = SecItemUpdate(baseQuery() as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(baseQuery().merging(attributes) { _, value in value } as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    static func load() -> Stored? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &out)
        guard status == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(Stored.self, from: data)
    }

    /// Public identifier, not an authentication credential.
    static var authorizationID: String? {
        guard let stored = load(), isValid(stored) else { return nil }
        return String(stored.savedAt.timeIntervalSince1970)
    }

    @discardableResult
    static func delete() -> Bool {
        let oldID = authorizationID
        let status = SecItemDelete(baseQuery() as CFDictionary)
        let removed = status == errSecSuccess || status == errSecItemNotFound
        if removed, let oldID { revokeProviderAuthorization(oldID) }
        return removed
    }

    private static func revokeProviderAuthorization(_ authorizationID: String) {
        NETunnelProviderManager.loadAllFromPreferences { managers, _ in
            for manager in managers ?? [] {
                guard let configuration = manager.protocolConfiguration as? NETunnelProviderProtocol,
                      configuration.providerConfiguration?["vbridgeVKAuthorizationID"] as? String == authorizationID else { continue }
                configuration.providerConfiguration?.removeValue(forKey: "vbridgeVKAuthorizationID")
                manager.protocolConfiguration = configuration
                manager.saveToPreferences { _ in }
                if let session = manager.connection as? NETunnelProviderSession,
                   let data = try? JSONSerialization.data(withJSONObject: ["command": "clear_vk_session", "authorization_id": authorizationID]) {
                    try? session.sendProviderMessage(data) { _ in }
                }
            }
        }
    }

    static func isValid(now: Date = Date()) -> Bool {
        guard let stored = load() else { return false }
        return isValid(stored, now: now)
    }

    static func isValid(_ stored: Stored, now: Date = Date()) -> Bool {
        stored.expiry > now && !stored.cookieHeader.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !stored.cookieHeader.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    static var accountAuthEnabled: Bool {
        UserDefaults.standard.object(forKey: "vkUseAccountAuth") as? Bool ?? isValid()
    }

    static func validHeader(now: Date = Date()) -> String? {
        guard let stored = load(), isValid(stored, now: now) else { return nil }
        return stored.cookieHeader
    }

    static func statusText(now: Date = Date()) -> String {
        guard let stored = load() else { return "VK sign-in required" }
        let date = DateFormatter.localizedString(from: stored.expiry, dateStyle: .medium, timeStyle: .short)
        return stored.expiry > now ? "VK session saved until \(date)" : "VK session expired \(date)"
    }

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }
}

