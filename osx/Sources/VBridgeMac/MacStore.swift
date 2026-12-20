import AppKit
import Combine
import Foundation
import Security
import WireGuardKit

// The Mac app owns storage. Protocol models are staged from the shared schema.
enum MacKeychain {
    static func read(_ account: String, service: String = "com.prodject.vbridge.mac") throws -> Data? {
        var query = query(account, service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw failure("Could not read the Mac Keychain (\(status)).") }
        return data
    }
    static func write(_ data: Data, account: String, service: String = "com.prodject.vbridge.mac") throws {
        let query = query(account, service)
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound { status = SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil) }
        guard status == errSecSuccess else { throw failure("Could not save to the Mac Keychain (\(status)).") }
    }
    static func remove(_ account: String, service: String = "com.prodject.vbridge.mac") -> Bool {
        let status = SecItemDelete(query(account, service) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
    private static func query(_ account: String, _ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
}
func failure(_ message: String) -> NSError {
    NSError(domain: "VBridge.Mac", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
}

enum DIONAuthorizationStore {
    static func load() -> DIONAuthorizationRecord? {
        guard let data = try? MacKeychain.read("creator", service: "app.vbridge.dion-auth"),
              let record = try? JSONDecoder().decode(DIONAuthorizationRecord.self, from: data), record.isWellFormed else { return nil }
        return record
    }
    static func save(_ record: DIONAuthorizationRecord) -> Bool {
        guard record.isValid, let data = try? JSONEncoder().encode(record) else { return false }
        return (try? MacKeychain.write(data, account: "creator", service: "app.vbridge.dion-auth")) != nil
    }
    static func statusText() -> String { load() == nil ? "DION sign-in required" : "DION session saved securely" }
    static func delete() -> Bool {
        let oldID = load()?.authorizationID
        guard MacKeychain.remove("creator", service: "app.vbridge.dion-auth") else { return false }
        if let oldID {
            Task { try? await MacHelperClient().request("dion/logout", body: ["authorization_id": oldID]) }
        }
        return true
    }
}

/// Migrate the old Mac-only secure profile item directly to the atomic library,
/// without an intermediate plaintext preferences copy.
private struct MacLibraryVault: ProfileLibraryVault {
    private let canonical = ProfileLibraryKeychain()
    func read() throws -> Data? {
        if let data = try canonical.read() { return data }
        guard let old = try MacKeychain.read("profiles") else { return nil }
        let profiles = try JSONDecoder().decode([VPNProfile].self, from: old)
        let selected = UserDefaults.standard.string(forKey: "selectedProfileID").flatMap(UUID.init(uuidString:))
        let state = ProfileLibraryState(profiles: profiles, selectedProfileID: profiles.contains { $0.id == selected } ? selected : profiles.first?.id)
        let data = try JSONEncoder().encode(state)
        try canonical.write(data)
        _ = MacKeychain.remove("profiles")
        return data
    }
    func write(_ data: Data) throws { try canonical.write(data) }
}

@MainActor final class MacStore: ObservableObject {
    let library = ProfileStore(repository: ProfileLibraryRepository(vault: MacLibraryVault()))
    let subscriptions = ClientSubscriptionController()
    let multiLinkSelection = MultiLinkSelectionController()
    private var observation: AnyCancellable?
    @Published var error: String?
    var profiles: [VPNProfile] { library.profiles }
    var selected: UUID? {
        get { library.selectedProfileID }
        set {
            library.selectedProfileID = newValue
            library.save()
            if let message = library.persistenceError { error = message }
        }
    }
    var current: VPNProfile? { library.selectedProfile }
    init() {
        error = library.persistenceError
        observation = library.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }
    func save(_ profile: VPNProfile) throws {
        guard !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw failure("Enter a profile name.") }
        guard let endpoint = URLComponents(string: "//" + profile.peerAddr), endpoint.host?.isEmpty == false,
              let port = endpoint.port, (1...65535).contains(port), (1...100).contains(profile.nValue) else {
            throw failure("Enter a valid server address, port and connection count.")
        }
        if profile.transportMode == .srtp || profile.transportMode == .srtpCommunity {
            let configuration = try TunnelConfiguration(fromWgQuickConfig: profile.wgQuickConfig)
            guard configuration.peers.count == 1, !configuration.interface.addresses.isEmpty else {
                throw failure("The SRTP profile needs a WireGuard address and exactly one peer.")
            }
        }
        var state = library.library
        state.profiles.removeAll { $0.id == profile.id }
        state.profiles.append(profile)
        state.selectedProfileID = profile.id
        try library.commit(state)
    }
    func remove(_ id: UUID) throws {
        library.deleteProfile(id)
        if let message = library.persistenceError { throw failure(message) }
    }
    func importText(_ text: String) async throws {
        if ["http", "https"].contains(URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines))?.scheme?.lowercased() ?? "") {
            try await subscriptions.importURL(text, into: library, validate: ClientSubscriptionValidation.validate)
            return
        }
        guard text.utf8.count <= 65536 else { throw failure("Profile is too large (maximum 64 KB).") }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let profile: VPNProfile
        if text.hasPrefix("vkturnproxy://") {
            profile = try MacLinkImport.external(text)
        } else if text.hasPrefix(ConfigParser.csqttScheme) {
            profile = try CSQTTProfileImport.makeProfile(ConfigParser.parseCSQTT(from: text), fallbackName: "CSQTT", existingCalls: current?.vkLink ?? "",
                                                       saveToken: { try CSQTTTokenStore.save($0, for: $1) })
        } else if text.hasPrefix(ConfigParser.wdttScheme) {
            let config = try ConfigParser.parseWDTT(from: text)
            profile = VPNProfile(name: config.profileName ?? "WDTT", transportMode: .wdtt, vkLink: config.vkLink,
                peerAddr: config.peerAddr, listenAddr: "127.0.0.1:\(config.localPort)", nValue: min(config.maxWorkers ?? 18, 18),
                wdttPassword: config.password, wdttClientKey: config.hashes.first ?? "", wdttServerKey: config.hashes.dropFirst().joined(separator: ","))
        } else if text.hasPrefix("{") {
            profile = try JSONDecoder().decode(VPNProfile.self, from: Data(text.utf8))
        } else {
            let c = try ConfigParser.parse(from: text)
            profile = VPNProfile(name: c.name ?? "Imported profile", transportMode: VPNTransportMode(rawValue: c.mode ?? "srtp") ?? .srtp,
                vkLink: c.turn, useDION: c.useDION ?? false, peerAddr: c.peer, listenAddr: c.listen, nValue: c.n,
                credsGroupSize: c.credsGroupSize ?? c.streamsPerCred ?? 12, wgQuickConfig: c.wg, turnHost: c.turnHost ?? "",
                turnPort: c.turnPort ?? "", useUdp: c.udp ?? false, wrapKeyHex: c.wrapKeyHex ?? "",
                wdttPassword: c.wdttPassword ?? "", wdttClientKey: c.wdttClientKey ?? "", wdttServerKey: c.wdttServerKey ?? "",
                wdttFingerprint: c.wdttFingerprint ?? "auto", wdttClientIDMode: c.wdttClientIDMode ?? "default",
                wdttUseVKCallsPreflight: c.wdttUseVKCallsPreflight ?? true, wdttTunnelMTU: c.wdttTunnelMTU,
                dnsMode: VPNDNSMode(rawValue: c.dnsMode ?? "server") ?? .server, dnsPrimary: c.dnsPrimary ?? "", dnsSecondary: c.dnsSecondary ?? "",
                csqttPassword: c.csqttPassword ?? "", csqttWebPort: c.csqttWebPort, csqttClientTag: c.csqttClientTag ?? "",
                csqttDeviceID: c.csqttDeviceID ?? "", csqttExtraThreads: c.csqttExtraThreads ?? 0, csqttUseMasking: c.csqttUseMasking ?? true)
        }
        try Task.checkCancellation()
        var independent = profile
        independent.subId = nil
        independent.subEntryId = nil
        try save(independent)
    }
}
