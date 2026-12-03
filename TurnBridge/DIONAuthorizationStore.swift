import Foundation
import Security
import NetworkExtension

enum DIONAuthorizationStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.vbridge.dion-auth",
        kSecAttrAccount as String: "creator"
    ]

    static func load() -> DIONAuthorizationRecord? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let record = try? JSONDecoder().decode(DIONAuthorizationRecord.self, from: data), record.isWellFormed else { return nil }
        return record
    }

    static func save(_ record: DIONAuthorizationRecord) -> Bool {
        let oldID = load()?.authorizationID
        guard record.isValid, let data = try? JSONEncoder().encode(record) else { return false }
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil)
        }
        if status == errSecSuccess, let oldID, oldID != record.authorizationID { revoke(oldID) }
        return status == errSecSuccess
    }

    static func statusText() -> String {
        load() == nil ? "DION sign-in required" : "DION session saved securely"
    }

    static func delete() -> Bool {
        let id = load()?.authorizationID
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { return false }
        if let id { revoke(id) }
        return true
    }

    private static func revoke(_ id: String) {
#if targetEnvironment(macCatalyst)
        do {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:41737/v1/dion/logout")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: ["authorization_id": id])
            URLSession.shared.dataTask(with: request).resume()
        }
#endif
        NETunnelProviderManager.loadAllFromPreferences { managers, _ in
            for manager in managers ?? [] {
                guard let config = manager.protocolConfiguration as? NETunnelProviderProtocol,
                      config.providerConfiguration?["vbridgeDIONAuthorizationID"] as? String == id else { continue }
                config.providerConfiguration?.removeValue(forKey: "vbridgeDIONAuthorizationID")
                manager.protocolConfiguration = config
                manager.saveToPreferences { _ in }
                if let session = manager.connection as? NETunnelProviderSession,
                   let data = try? JSONSerialization.data(withJSONObject: ["command": "clear_dion_session", "authorization_id": id]) {
                    try? session.sendProviderMessage(data) { _ in }
                    session.stopVPNTunnel()
                }
            }
        }
    }
}
