import Foundation
import Security

enum ProviderDIONSessionStore {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "app.vbridge.provider.dion-auth",
        kSecAttrAccount as String: "creator"
    ]
    private static let lock = NSLock()

    static func load(authorizationID: String) -> DIONAuthorizationRecord? {
        lock.lock(); defer { lock.unlock() }
        return read(authorizationID)
    }
    private static func read(_ id: String) -> DIONAuthorizationRecord? {
        guard !id.isEmpty else { return nil }
        var q = query
        q[kSecReturnData as String] = true; q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let record = try? JSONDecoder().decode(DIONAuthorizationRecord.self, from: data),
              record.authorizationID == id, record.isValid else { return nil }
        return record
    }
    static func save(_ record: DIONAuthorizationRecord, requireExisting: Bool = false) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if requireExisting && read(record.authorizationID) == nil { return false }
        guard record.isValid, let data = try? JSONEncoder().encode(record) else { return false }
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil)
        }
        return status == errSecSuccess
    }
    static func clear() { lock.lock(); defer { lock.unlock() }; SecItemDelete(query as CFDictionary) }
}

@_cdecl("vbridgeSaveDIONAuthorization")
func vbridgeSaveDIONAuthorization(_ raw: UnsafePointer<CChar>?) -> Int32 {
    guard let raw, let data = String(cString: raw).data(using: .utf8),
          let record = try? JSONDecoder().decode(DIONAuthorizationRecord.self, from: data),
          ProviderDIONSessionStore.save(record, requireExisting: true) else { return 0 }
    return 1
}
