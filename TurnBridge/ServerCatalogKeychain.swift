import Foundation
import Security

/// A single atomic Keychain item keeps each VPS's settings and credentials
/// together. No credential mirror is written to UserDefaults.
struct ServerCatalogKeychain: ServerCatalogVault {
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.prodject.vbridge.server-catalog",
        kSecAttrAccount as String: "catalog.v1"
    ]

    func read() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw failure(status) }
        return data
    }

    func write(_ data: Data) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw failure(status) }
    }

    private func failure(_ status: OSStatus) -> NSError {
        NSError(domain: "ServerCatalogKeychain", code: Int(status), userInfo: [
            NSLocalizedDescriptionKey: "Unable to read or save server settings securely. Unlock the device and try again."
        ])
    }
}
